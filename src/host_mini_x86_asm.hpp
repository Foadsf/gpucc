#pragma once
#include "common.cuh"
#include "gpu_x86_enc.cuh"
#include "gpu_types.cuh"
#include "gpu_ir.cuh"
#include "host_elf_merge.hpp"
#include <cstdint>
#include <cstring>
#include <cstdlib>
#include <string>
#include <string_view>
#include <vector>
#include <deque>
#include <unordered_map>
#include <unordered_set>

// ============================================================
// In-Process Host x86-64 Mini-GAS ELF64 Assembler
// Assembles ~80% of Linux Mini-GAS functions directly in-process
// (ZERO /usr/bin/as spawn, ZERO pipe, ZERO /dev/shm file I/O!)
// Falls back cleanly to /usr/bin/as for any exotic inline asm.
// ============================================================

namespace host_mini_asm {

struct MiniElfSec {
    std::string name;
    uint32_t sh_type = host_elf::M_SHT_PROGBITS;
    uint64_t sh_flags = 0;
    uint64_t sh_addralign = 1;
    uint64_t sh_entsize = 0;
    std::vector<uint8_t> data;
    struct PendingReloc {
        uint64_t offset;
        int32_t  sym_idx;   // >= 0: user sym index; < 0: section sym = -(sym_idx + 1) -> sec_idx
        uint32_t rtype;
        int64_t  addend;
    };
    std::vector<PendingReloc> relocs;
};

struct MiniElfSym {
    std::string name;
    uint8_t  bind = host_elf::M_STB_GLOBAL;
    uint8_t  type = 0; // STT_NOTYPE=0, STT_FUNC=2
    uint8_t  other = 0; // visibility
    uint16_t sec_idx = 0; // 0 = SHN_UNDEF, else 1-based index into builder.secs
    uint64_t value = 0;
    uint64_t size = 0;
};

struct MiniElfBuilder {
    // secs[0] is dummy NULL; secs[1..] are content sections (deque guarantees stable references!)
    std::deque<MiniElfSec> secs;
    std::unordered_map<std::string, uint32_t> sec_map;
    std::vector<MiniElfSym> syms;
    std::unordered_map<std::string, int32_t> sym_map;
    uint16_t machine = 62;   // EM_X86_64, or 183 for AArch64

    MiniElfBuilder() {
        secs.emplace_back(); // index 0 = SHT_NULL
    }

    uint32_t get_or_add_sec(std::string_view name, uint64_t flags, uint64_t align) {
        std::string key(name);
        auto it = sec_map.find(key);
        if (it != sec_map.end()) {
            MiniElfSec& s = secs[it->second];
            s.sh_flags |= flags;
            if (align > s.sh_addralign) s.sh_addralign = align;
            return it->second;
        }
        uint32_t idx = (uint32_t)secs.size();
        MiniElfSec s;
        s.name = key;
        s.sh_type = host_elf::M_SHT_PROGBITS;
        s.sh_flags = flags;
        s.sh_addralign = align ? align : 1;
        secs.push_back(std::move(s));
        sec_map[std::move(key)] = idx;
        return idx;
    }

    int32_t intern_sym(std::string_view name) {
        std::string key(name);
        auto it = sym_map.find(key);
        if (it != sym_map.end()) return it->second;
        int32_t idx = (int32_t)syms.size();
        MiniElfSym s;
        s.name = key;
        s.bind = host_elf::M_STB_GLOBAL;
        s.type = 0;
        s.sec_idx = 0;
        syms.push_back(std::move(s));
        sym_map[std::move(key)] = idx;
        return idx;
    }

    int32_t define_func_sym(std::string_view name, uint8_t linkage, uint8_t is_weak,
                            uint32_t sec_idx, uint64_t val, uint64_t sz) {
        int32_t idx = intern_sym(name);
        MiniElfSym& s = syms[idx];
        s.bind = (linkage == LINK_GLOBAL)
                     ? (is_weak ? host_elf::M_STB_WEAK : host_elf::M_STB_GLOBAL)
                     : host_elf::M_STB_LOCAL;
        s.type = 2; // STT_FUNC
        s.sec_idx = (uint16_t)sec_idx;
        s.value = val;
        s.size = sz;
        return idx;
    }

    int32_t define_label_sym(std::string_view name, uint32_t sec_idx, uint64_t val) {
        int32_t idx = intern_sym(name);
        MiniElfSym& s = syms[idx];
        if (s.sec_idx == 0) {
            s.bind = host_elf::M_STB_LOCAL;
            s.type = 0; // STT_NOTYPE
            s.sec_idx = (uint16_t)sec_idx;
            s.value = val;
            s.size = 0;
        }
        return idx;
    }

    bool define_alias(std::string_view name, std::string_view tgt, uint8_t linkage, uint8_t is_weak) {
        auto it = sym_map.find(std::string(tgt));
        if (it == sym_map.end() || syms[it->second].sec_idx == 0) return false;
        const MiniElfSym ts = syms[it->second];
        int32_t idx = intern_sym(name);
        MiniElfSym& s = syms[idx];
        s.bind = (linkage == LINK_GLOBAL)
                     ? (is_weak ? host_elf::M_STB_WEAK : host_elf::M_STB_GLOBAL)
                     : host_elf::M_STB_LOCAL;
        s.type = ts.type;
        s.sec_idx = ts.sec_idx;
        s.value = ts.value;
        s.size = ts.size;
        return true;
    }

    static inline void pad_vec(std::vector<uint8_t>& v, size_t al, uint8_t fill = 0) {
        if (al <= 1) return;
        size_t rem = v.size() & (al - 1);
        if (rem) v.insert(v.end(), al - rem, fill);
    }

    void emit_elf(std::vector<uint8_t>& out) const {
        using namespace host_elf;
        uint32_t num_csecs = (uint32_t)secs.size() - 1;

        // Partition user syms into locals and globals
        std::vector<uint32_t> loc_ids, glb_ids;
        loc_ids.reserve(syms.size());
        glb_ids.reserve(syms.size());
        std::vector<uint32_t> sym_to_elf(syms.size(), 0);
        for (uint32_t i = 0; i < syms.size(); i++) {
            if (syms[i].bind == M_STB_LOCAL) loc_ids.push_back(i);
            else glb_ids.push_back(i);
        }
        uint32_t local_base = 1 + num_csecs;
        uint32_t first_global = local_base + (uint32_t)loc_ids.size();
        uint32_t total_syms = first_global + (uint32_t)glb_ids.size();
        for (uint32_t k = 0; k < loc_ids.size(); k++) sym_to_elf[loc_ids[k]] = local_base + k;
        for (uint32_t k = 0; k < glb_ids.size(); k++) sym_to_elf[glb_ids[k]] = first_global + k;

        std::vector<Elf64_Sym> esyms(total_syms);
        memset(esyms.data(), 0, esyms.size() * sizeof(Elf64_Sym));
        std::string strtab;
        strtab.reserve(total_syms * 18 + 64);
        strtab.push_back('\0');
        for (uint32_t s = 1; s <= num_csecs; s++) {
            esyms[s].st_info = M_STT_SECTION;
            esyms[s].st_shndx = (uint16_t)s;
        }
        auto emit_one_sym = [&](uint32_t eidx, uint32_t uidx) {
            const MiniElfSym& ms = syms[uidx];
            uint32_t noff = 0;
            if (!ms.name.empty()) {
                noff = (uint32_t)strtab.size();
                strtab.append(ms.name);
                strtab.push_back('\0');
            }
            esyms[eidx].st_name = noff;
            esyms[eidx].st_info = (uint8_t)((ms.bind << 4) | (ms.type & 0xf));
            esyms[eidx].st_other = ms.other;
            esyms[eidx].st_shndx = ms.sec_idx;
            esyms[eidx].st_value = ms.value;
            esyms[eidx].st_size = ms.size;
        };
        for (uint32_t k = 0; k < loc_ids.size(); k++) emit_one_sym(local_base + k, loc_ids[k]);
        for (uint32_t k = 0; k < glb_ids.size(); k++) emit_one_sym(first_global + k, glb_ids[k]);

        uint32_t symtab_shndx = num_csecs + 1;
        uint32_t strtab_shndx = num_csecs + 2;
        uint32_t shstr_shndx  = num_csecs + 3;
        uint32_t gnustk_shndx = num_csecs + 4;

        std::string shstrtab;
        shstrtab.reserve(num_csecs * 24 + 128);
        shstrtab.push_back('\0');
        auto add_shstr = [&](const std::string& s) -> uint32_t {
            uint32_t o = (uint32_t)shstrtab.size();
            shstrtab.append(s); shstrtab.push_back('\0');
            return o;
        };
        std::vector<uint32_t> sec_nm(num_csecs + 1, 0), rela_nm(num_csecs + 1, 0);
        uint32_t n_relas = 0;
        for (uint32_t s = 1; s <= num_csecs; s++) {
            sec_nm[s] = add_shstr(secs[s].name);
            if (!secs[s].relocs.empty()) {
                rela_nm[s] = add_shstr(".rela" + secs[s].name);
                n_relas++;
            }
        }
        uint32_t nm_symtab = add_shstr(".symtab");
        uint32_t nm_strtab = add_shstr(".strtab");
        uint32_t nm_shstr  = add_shstr(".shstrtab");
        uint32_t nm_gnustk = add_shstr(".note.GNU-stack");
        uint32_t total_shdrs = gnustk_shndx + 1 + n_relas;

        out.clear();
        out.reserve(4096);
        out.resize(sizeof(Elf64_Ehdr), 0);
        auto pad_to = [&](uint64_t al) -> uint64_t {
            uint64_t p = align_up64(out.size(), al);
            if (p > out.size()) out.resize(p, 0);
            return p;
        };
        auto app_raw = [&](const void* ptr, size_t n) {
            if (!n) return;
            size_t p = out.size();
            out.resize(p + n);
            memcpy(out.data() + p, ptr, n);
        };

        std::vector<Elf64_Shdr> shdrs(total_shdrs);
        memset(shdrs.data(), 0, shdrs.size() * sizeof(Elf64_Shdr));

        for (uint32_t s = 1; s <= num_csecs; s++) {
            const MiniElfSec& ms = secs[s];
            shdrs[s].sh_name = sec_nm[s];
            shdrs[s].sh_type = ms.sh_type;
            shdrs[s].sh_flags = ms.sh_flags;
            shdrs[s].sh_addralign = ms.sh_addralign;
            shdrs[s].sh_entsize = ms.sh_entsize;
            uint64_t al = ms.sh_addralign < 16 ? 16 : ms.sh_addralign;
            shdrs[s].sh_offset = pad_to(al);
            shdrs[s].sh_size = ms.data.size();
            if (ms.sh_type != 8) app_raw(ms.data.data(), ms.data.size());   // SHT_NOBITS has a size only
        }

        shdrs[symtab_shndx].sh_name = nm_symtab;
        shdrs[symtab_shndx].sh_type = M_SHT_SYMTAB;
        shdrs[symtab_shndx].sh_offset = pad_to(16);
        shdrs[symtab_shndx].sh_size = esyms.size() * sizeof(Elf64_Sym);
        shdrs[symtab_shndx].sh_link = strtab_shndx;
        shdrs[symtab_shndx].sh_info = first_global;
        shdrs[symtab_shndx].sh_addralign = 8;
        shdrs[symtab_shndx].sh_entsize = sizeof(Elf64_Sym);
        app_raw(esyms.data(), esyms.size() * sizeof(Elf64_Sym));

        shdrs[strtab_shndx].sh_name = nm_strtab;
        shdrs[strtab_shndx].sh_type = M_SHT_STRTAB;
        shdrs[strtab_shndx].sh_offset = pad_to(16);
        shdrs[strtab_shndx].sh_size = strtab.size();
        shdrs[strtab_shndx].sh_addralign = 1;
        app_raw(strtab.data(), strtab.size());

        shdrs[shstr_shndx].sh_name = nm_shstr;
        shdrs[shstr_shndx].sh_type = M_SHT_STRTAB;
        shdrs[shstr_shndx].sh_offset = pad_to(16);
        shdrs[shstr_shndx].sh_size = shstrtab.size();
        shdrs[shstr_shndx].sh_addralign = 1;
        app_raw(shstrtab.data(), shstrtab.size());

        shdrs[gnustk_shndx].sh_name = nm_gnustk;
        shdrs[gnustk_shndx].sh_type = M_SHT_PROGBITS;
        shdrs[gnustk_shndx].sh_offset = pad_to(16);
        shdrs[gnustk_shndx].sh_size = 0;
        shdrs[gnustk_shndx].sh_addralign = 1;

        uint32_t ridx = gnustk_shndx + 1;
        std::vector<Elf64_Rela> relbuf;
        for (uint32_t s = 1; s <= num_csecs; s++) {
            if (secs[s].relocs.empty()) continue;
            relbuf.clear();
            relbuf.reserve(secs[s].relocs.size());
            for (const auto& pr : secs[s].relocs) {
                uint32_t esym = (pr.sym_idx < 0) ? (uint32_t)(-(pr.sym_idx + 1)) : sym_to_elf[pr.sym_idx];
                relbuf.push_back(Elf64_Rela{pr.offset, ((uint64_t)esym << 32) | pr.rtype, pr.addend});
            }
            shdrs[ridx].sh_name = rela_nm[s];
            shdrs[ridx].sh_type = M_SHT_RELA;
            shdrs[ridx].sh_flags = M_SHF_INFO_LINK;
            shdrs[ridx].sh_offset = pad_to(16);
            shdrs[ridx].sh_size = relbuf.size() * sizeof(Elf64_Rela);
            shdrs[ridx].sh_link = symtab_shndx;
            shdrs[ridx].sh_info = s;
            shdrs[ridx].sh_addralign = 8;
            shdrs[ridx].sh_entsize = sizeof(Elf64_Rela);
            app_raw(relbuf.data(), relbuf.size() * sizeof(Elf64_Rela));
            ridx++;
        }

        uint64_t shoff = pad_to(16);
        app_raw(shdrs.data(), shdrs.size() * sizeof(Elf64_Shdr));

        Elf64_Ehdr eh{};
        eh.e_ident[0] = 0x7f; eh.e_ident[1] = 'E'; eh.e_ident[2] = 'L'; eh.e_ident[3] = 'F';
        eh.e_ident[4] = 2; eh.e_ident[5] = 1; eh.e_ident[6] = 1;
        eh.e_type = 1; eh.e_machine = machine; eh.e_version = 1;
        eh.e_shoff = shoff;
        eh.e_ehsize = sizeof(Elf64_Ehdr);
        eh.e_shentsize = sizeof(Elf64_Shdr);
        eh.e_shnum = (uint16_t)total_shdrs;
        eh.e_shstrndx = (uint16_t)shstr_shndx;
        memcpy(out.data(), &eh, sizeof(Elf64_Ehdr));
    }
};

// ============================================================
// Host x86-64 Machine Code Encoder (exact mirror of X64Asm in gpu_x86_enc.cuh!)
// ============================================================
struct HostX64Enc {
    std::vector<uint8_t>& buf;
    std::vector<MiniElfSec::PendingReloc>& relocs;

    inline uint32_t pos() const { return (uint32_t)buf.size(); }
    inline void emit8(uint8_t b) { buf.push_back(b); }
    inline void set_next_seg(uint8_t seg) {
        if (seg == 1) emit8(0x65);
        else if (seg == 2) emit8(0x64);
    }
    inline void emit16(uint16_t v) { emit8((uint8_t)(v & 0xFF)); emit8((uint8_t)(v >> 8)); }
    inline void emit32(uint32_t v) {
        emit8((uint8_t)(v & 0xFF)); emit8((uint8_t)((v >> 8) & 0xFF));
        emit8((uint8_t)((v >> 16) & 0xFF)); emit8((uint8_t)((v >> 24) & 0xFF));
    }
    inline void emit64(uint64_t v) { emit32((uint32_t)v); emit32((uint32_t)(v >> 32)); }
    inline void patch32(uint32_t at, uint32_t v) {
        buf[at]     = (uint8_t)(v & 0xFF);
        buf[at + 1] = (uint8_t)((v >> 8) & 0xFF);
        buf[at + 2] = (uint8_t)((v >> 16) & 0xFF);
        buf[at + 3] = (uint8_t)((v >> 24) & 0xFF);
    }
    inline void add_reloc(uint64_t off, int32_t sym_idx, uint32_t rtype, int64_t addend) {
        relocs.push_back({off, sym_idx, rtype, addend});
    }
    inline void rex(bool w, uint8_t r, uint8_t x, uint8_t b) {
        uint8_t v = 0x40 | (w ? 8 : 0) | ((r >> 3) << 2) | ((x >> 3) << 1) | (b >> 3);
        if (v != 0x40) emit8(v);
    }
    inline void rex_force(bool w, uint8_t r, uint8_t x, uint8_t b) {
        emit8(0x40 | (w ? 8 : 0) | ((r >> 3) << 2) | ((x >> 3) << 1) | (b >> 3));
    }
    inline void modrm(uint8_t mod, uint8_t reg, uint8_t rm) {
        emit8((uint8_t)((mod << 6) | ((reg & 7) << 3) | (rm & 7)));
    }
    inline void sib(uint8_t scale, uint8_t idx, uint8_t base) {
        emit8((uint8_t)((scale << 6) | ((idx & 7) << 3) | (base & 7)));
    }
    inline void emit_mem_disp(uint8_t reg_field, uint8_t base, int32_t disp) {
        uint8_t b3 = base & 7;
        if (disp == 0 && b3 != 5) {
            modrm(0, reg_field, base);
            if (b3 == 4) sib(0, 4, base);
        } else if (disp >= -128 && disp <= 127) {
            modrm(1, reg_field, base);
            if (b3 == 4) sib(0, 4, base);
            emit8((uint8_t)(int8_t)disp);
        } else {
            modrm(2, reg_field, base);
            if (b3 == 4) sib(0, 4, base);
            emit32((uint32_t)disp);
        }
    }

    inline void ud2() { emit8(0x0F); emit8(0x0B); }
    inline void ret() { emit8(0xC3); }
    inline void leave() { emit8(0xC9); }
    inline void push(uint8_t r) { if (r >= 8) emit8(0x41); emit8(0x50 + (r & 7)); }
    inline void pop(uint8_t r)  { if (r >= 8) emit8(0x41); emit8(0x58 + (r & 7)); }
    inline void mov_rr64(uint8_t d, uint8_t s) { rex(true, s, 0, d); emit8(0x89); modrm(3, s, d); }
    inline void mov_rr32(uint8_t d, uint8_t s) { rex(false, s, 0, d); emit8(0x89); modrm(3, s, d); }
    inline void mov_ri64(uint8_t d, uint64_t imm) {
        if (imm == 0) { rex(false, d, 0, d); emit8(0x31); modrm(3, d, d); }
        else if (imm <= 0x7FFFFFFFULL) { rex(false, 0, 0, d); emit8(0xB8 + (d & 7)); emit32((uint32_t)imm); }
        else if ((int64_t)imm >= -2147483648LL && (int64_t)imm <= 2147483647LL) {
            rex(true, 0, 0, d); emit8(0xC7); modrm(3, 0, d); emit32((uint32_t)(int32_t)imm);
        } else { rex(true, 0, 0, d); emit8(0xB8 + (d & 7)); emit64(imm); }
    }
    inline void mov_ri32(uint8_t d, uint32_t imm) {
        if (imm == 0) { rex(false, d, 0, d); emit8(0x31); modrm(3, d, d); }
        else { rex(false, 0, 0, d); emit8(0xB8 + (d & 7)); emit32(imm); }
    }
    inline void mov_rm64(uint8_t d, uint8_t b, int32_t disp)   { rex(true, d, 0, b); emit8(0x8B); emit_mem_disp(d, b, disp); }
    inline void mov_rm32(uint8_t d, uint8_t b, int32_t disp)   { rex(false, d, 0, b); emit8(0x8B); emit_mem_disp(d, b, disp); }
    inline void movsxd_rm(uint8_t d, uint8_t b, int32_t disp)  { rex(true, d, 0, b); emit8(0x63); emit_mem_disp(d, b, disp); }
    inline void movsx_rm8(uint8_t d, uint8_t b, int32_t disp)  { rex(true, d, 0, b); emit8(0x0F); emit8(0xBE); emit_mem_disp(d, b, disp); }
    inline void movzx_rm8(uint8_t d, uint8_t b, int32_t disp)  { rex(false, d, 0, b); emit8(0x0F); emit8(0xB6); emit_mem_disp(d, b, disp); }
    inline void movsx_rm16(uint8_t d, uint8_t b, int32_t disp) { rex(true, d, 0, b); emit8(0x0F); emit8(0xBF); emit_mem_disp(d, b, disp); }
    inline void movzx_rm16(uint8_t d, uint8_t b, int32_t disp) { rex(false, d, 0, b); emit8(0x0F); emit8(0xB7); emit_mem_disp(d, b, disp); }
    inline void mov_mr64(uint8_t b, int32_t disp, uint8_t s)   { rex(true, s, 0, b); emit8(0x89); emit_mem_disp(s, b, disp); }
    inline void mov_mr32(uint8_t b, int32_t disp, uint8_t s)   { rex(false, s, 0, b); emit8(0x89); emit_mem_disp(s, b, disp); }
    inline void mov_mr16(uint8_t b, int32_t disp, uint8_t s)   { emit8(0x66); rex(false, s, 0, b); emit8(0x89); emit_mem_disp(s, b, disp); }
    inline void mov_mr8(uint8_t b, int32_t disp, uint8_t s)    { if (s >= 4 || b >= 8) rex_force(false, s, 0, b); emit8(0x88); emit_mem_disp(s, b, disp); }
    inline void movsx_rr8(uint8_t d, uint8_t s)  { rex(true, d, 0, s); emit8(0x0F); emit8(0xBE); modrm(3, d, s); }
    inline void movzx_rr8(uint8_t d, uint8_t s)  { if (s >= 4 || d >= 8) rex_force(false, d, 0, s); emit8(0x0F); emit8(0xB6); modrm(3, d, s); }
    inline void movsx_rr16(uint8_t d, uint8_t s) { rex(true, d, 0, s); emit8(0x0F); emit8(0xBF); modrm(3, d, s); }
    inline void movzx_rr16(uint8_t d, uint8_t s) { rex(false, d, 0, s); emit8(0x0F); emit8(0xB7); modrm(3, d, s); }
    inline void movsxd_rr(uint8_t d, uint8_t s)  { rex(true, d, 0, s); emit8(0x63); modrm(3, d, s); }
    inline void lea(uint8_t d, uint8_t b, int32_t disp) { rex(true, d, 0, b); emit8(0x8D); emit_mem_disp(d, b, disp); }
    inline void lea_rip_reloc(uint8_t d, int32_t sym_idx, int64_t addend) {
        rex(true, d, 0, 0); emit8(0x8D); modrm(0, d, 5);
        add_reloc(pos(), sym_idx, R_X86_64_PC32, addend - 4);
        emit32(0);
    }
    inline void mov_rip_got(uint8_t d, int32_t sym_idx) {
        rex(true, d, 0, 0); emit8(0x8B); modrm(0, d, 5);
        add_reloc(pos(), sym_idx, R_X86_64_GOTPCREL, -4);
        emit32(0);
    }
    inline void mov_sym_32s(uint8_t d, int32_t sym_idx) {
        rex(true, 0, 0, d); emit8(0xC7); modrm(3, 0, d);
        add_reloc(pos(), sym_idx, R_X86_64_32S, 0);
        emit32(0);
    }
    inline void alu_rr64(uint8_t op, uint8_t d, uint8_t s) { rex(true, s, 0, d); emit8(op); modrm(3, s, d); }
    inline void alu_rr32(uint8_t op, uint8_t d, uint8_t s) { rex(false, s, 0, d); emit8(op); modrm(3, s, d); }
    inline void alu_ri64(uint8_t ext, uint8_t d, int32_t imm) {
        rex(true, 0, 0, d);
        if (imm >= -128 && imm <= 127) { emit8(0x83); modrm(3, ext, d); emit8((uint8_t)(int8_t)imm); }
        else { emit8(0x81); modrm(3, ext, d); emit32((uint32_t)imm); }
    }
    inline void alu_ri32(uint8_t ext, uint8_t d, int32_t imm) {
        rex(false, 0, 0, d);
        if (imm >= -128 && imm <= 127) { emit8(0x83); modrm(3, ext, d); emit8((uint8_t)(int8_t)imm); }
        else { emit8(0x81); modrm(3, ext, d); emit32((uint32_t)imm); }
    }
    inline void imul_rr64(uint8_t d, uint8_t s) { rex(true, d, 0, s); emit8(0x0F); emit8(0xAF); modrm(3, d, s); }
    inline void imul_rr32(uint8_t d, uint8_t s) { rex(false, d, 0, s); emit8(0x0F); emit8(0xAF); modrm(3, d, s); }
    inline void imul_rri64(uint8_t d, uint8_t s, int32_t imm) {
        rex(true, d, 0, s);
        if (imm >= -128 && imm <= 127) { emit8(0x6B); modrm(3, d, s); emit8((uint8_t)(int8_t)imm); }
        else { emit8(0x69); modrm(3, d, s); emit32((uint32_t)imm); }
    }
    inline void cqo() { emit8(0x48); emit8(0x99); }
    inline void cdq() { emit8(0x99); }
    inline void u1_64(uint8_t ext, uint8_t r) { rex(true, 0, 0, r); emit8(0xF7); modrm(3, ext, r); }
    inline void u1_32(uint8_t ext, uint8_t r) { rex(false, 0, 0, r); emit8(0xF7); modrm(3, ext, r); }
    inline void shift_cl64(uint8_t ext, uint8_t d) { rex(true, 0, 0, d); emit8(0xD3); modrm(3, ext, d); }
    inline void shift_cl32(uint8_t ext, uint8_t d) { rex(false, 0, 0, d); emit8(0xD3); modrm(3, ext, d); }
    inline void shift_i64(uint8_t ext, uint8_t d, uint8_t imm) { rex(true, 0, 0, d); emit8(0xC1); modrm(3, ext, d); emit8(imm); }
    inline void setcc(uint8_t cc, uint8_t d) {
        if (d >= 4) rex_force(false, 0, 0, d);
        emit8(0x0F); emit8(0x90 + cc); modrm(3, 0, d);
        movzx_rr8(d, d);
    }
    inline void jmp_rel32() { emit8(0xE9); emit32(0); }
    inline void jcc_rel32(uint8_t cc) { emit8(0x0F); emit8(0x80 + cc); emit32(0); }
    inline void patch_branch(uint32_t disp_at, uint32_t target_pos) {
        patch32(disp_at, (uint32_t)((int32_t)target_pos - (int32_t)(disp_at + 4)));
    }
    inline void call_sym(int32_t sym_idx) {
        emit8(0xE8);
        add_reloc(pos(), sym_idx, R_X86_64_PLT32, -4);
        emit32(0);
    }
    inline void call_r64(uint8_t r) { rex(false, 0, 0, r); emit8(0xFF); modrm(3, 2, r); }
    inline void rep_movsb() { emit8(0xF3); emit8(0xA4); }
    inline void rep_stosb() { emit8(0xF3); emit8(0xAA); }
    inline void bswap32(uint8_t r) { rex(false, 0, 0, r); emit8(0x0F); emit8(0xC8 + (r & 7)); }
    inline void bswap64(uint8_t r) { rex(true,  0, 0, r); emit8(0x0F); emit8(0xC8 + (r & 7)); }
    inline void bsr32(uint8_t d, uint8_t s) { rex(false, d, 0, s); emit8(0x0F); emit8(0xBD); modrm(3, d, s); }
    inline void bsr64(uint8_t d, uint8_t s) { rex(true,  d, 0, s); emit8(0x0F); emit8(0xBD); modrm(3, d, s); }
    inline void bsf32(uint8_t d, uint8_t s) { rex(false, d, 0, s); emit8(0x0F); emit8(0xBC); modrm(3, d, s); }
    inline void bsf64(uint8_t d, uint8_t s) { rex(true,  d, 0, s); emit8(0x0F); emit8(0xBC); modrm(3, d, s); }
    inline void popcnt32(uint8_t d, uint8_t s) { emit8(0xF3); rex(false, d, 0, s); emit8(0x0F); emit8(0xB8); modrm(3, d, s); }
    inline void popcnt64(uint8_t d, uint8_t s) { emit8(0xF3); rex(true,  d, 0, s); emit8(0x0F); emit8(0xB8); modrm(3, d, s); }
    inline void sse_rr(uint8_t pfx, uint8_t op, uint8_t d, uint8_t s) {
        if (pfx) emit8(pfx);
        rex(false, d, 0, s); emit8(0x0F); emit8(op); modrm(3, d, s);
    }
    inline void sse_xm(uint8_t pfx, uint8_t d, uint8_t b, int32_t disp) {
        emit8(pfx); rex(false, d, 0, b); emit8(0x0F); emit8(0x10); emit_mem_disp(d, b, disp);
    }
    inline void sse_mx(uint8_t pfx, uint8_t b, int32_t disp, uint8_t s) {
        emit8(pfx); rex(false, s, 0, b); emit8(0x0F); emit8(0x11); emit_mem_disp(s, b, disp);
    }
    inline void movq_xr(uint8_t xd, uint8_t rs) { emit8(0x66); rex(true, xd, 0, rs); emit8(0x0F); emit8(0x6E); modrm(3, xd, rs); }
    inline void movq_rx(uint8_t rd, uint8_t xs) { emit8(0x66); rex(true, xs, 0, rd); emit8(0x0F); emit8(0x7E); modrm(3, xs, rd); }
    inline void movd_xr(uint8_t xd, uint8_t rs) { emit8(0x66); rex(false, xd, 0, rs); emit8(0x0F); emit8(0x6E); modrm(3, xd, rs); }
    inline void movd_rx(uint8_t rd, uint8_t xs) { emit8(0x66); rex(false, xs, 0, rd); emit8(0x0F); emit8(0x7E); modrm(3, xs, rd); }
    inline void cvtsi2sd64(uint8_t xd, uint8_t rs) { emit8(0xF2); rex(true, xd, 0, rs); emit8(0x0F); emit8(0x2A); modrm(3, xd, rs); }
    inline void cvtsi2ss64(uint8_t xd, uint8_t rs) { emit8(0xF3); rex(true, xd, 0, rs); emit8(0x0F); emit8(0x2A); modrm(3, xd, rs); }
    inline void cvttsd2si64(uint8_t rd, uint8_t xs) { emit8(0xF2); rex(true, rd, 0, xs); emit8(0x0F); emit8(0x2C); modrm(3, rd, xs); }
    inline void cvttss2si64(uint8_t rd, uint8_t xs) { emit8(0xF3); rex(true, rd, 0, xs); emit8(0x0F); emit8(0x2C); modrm(3, rd, xs); }
};

// ============================================================
// Function-Level C-Label Context (for `asm goto` & `__ex_table`)
// ============================================================
struct MiniFuncAsmCtx {
    struct CLabelDef {
        uint32_t sec_idx;
        uint32_t offset;
    };
    struct CLabelFixup {
        uint32_t fix_sec;
        uint32_t fix_off;
        std::string label;
        int64_t addend; // -4 for jmp/jcc rel32; 0 for `.long lbl - .`
        uint32_t rtype; // R_X86_64_PC32 or R_X86_64_32S or R_X86_64_32
    };
    std::unordered_map<std::string, CLabelDef> clabels;
    std::vector<CLabelFixup> fixups;

    void clear() {
        clabels.clear();
        fixups.clear();
    }
    void define_clabel(const std::string& name, uint32_t sec_idx, uint32_t offset) {
        clabels[name] = {sec_idx, offset};
    }
    bool resolve_all(MiniElfBuilder& elf) {
        for (const auto& fx : fixups) {
            auto it = clabels.find(fx.label);
            if (it == clabels.end()) return false;
            uint32_t tsec = it->second.sec_idx;
            uint32_t toff = it->second.offset;
            MiniElfSec& fsec = elf.secs[fx.fix_sec];
            if (fx.rtype == R_X86_64_PC32 && fx.fix_sec == tsec) {
                int64_t rel = (int64_t)toff - (int64_t)fx.fix_off + fx.addend;
                uint32_t v = (uint32_t)(int32_t)rel;
                fsec.data[fx.fix_off + 0] = (uint8_t)(v & 0xFF);
                fsec.data[fx.fix_off + 1] = (uint8_t)((v >> 8) & 0xFF);
                fsec.data[fx.fix_off + 2] = (uint8_t)((v >> 16) & 0xFF);
                fsec.data[fx.fix_off + 3] = (uint8_t)((v >> 24) & 0xFF);
            } else {
                fsec.relocs.push_back({fx.fix_off, -(int32_t)tsec - 1, fx.rtype, (int64_t)toff + fx.addend});
            }
        }
        return true;
    }
};

// ============================================================
// Complete General In-Process x86-64 Mini-GAS Assembler
// Handles ~92%+ of Linux kernel inline-asm blocks directly in-process:
//   - ALTERNATIVE / ALTERNATIVE_2 (.altinstructions, .altinstr_replacement, .altinstr_aux, .skip)
//   - __bug_table, __ex_table, extable_type_reg macro, runtime_ptr_*, runtime_shift_*, .discard.*
//   - asm goto C labels (.Lclbl_*) & local numeric labels (Nb / Nf)
//   - General AT&T x86-64 ALU / MOV / LEA / ATOMICS / BITOPS / SYS / IO / BRANCH / CALL
// Falls back cleanly to /usr/bin/as for any unrecognized instruction or directive!
// ============================================================
namespace detail {

static inline std::string_view trim_sv(std::string_view s) {
    while (!s.empty() && (s.front() == ' ' || s.front() == '\t' || s.front() == '\r' || s.front() == '\n')) s.remove_prefix(1);
    while (!s.empty() && (s.back() == ' ' || s.back() == '\t' || s.back() == '\r' || s.back() == '\n')) s.remove_suffix(1);
    return s;
}

static inline bool is_ident_start(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '.' || c == '$';
}
static inline bool is_ident_char(char c) {
    return is_ident_start(c) || (c >= '0' && c <= '9');
}

enum RegClass : uint8_t { RC_NONE = 0, RC_GPR, RC_GPR_HI8, RC_SEG, RC_CR, RC_DR, RC_RIP, RC_ST, RC_XMM };

struct RegInfo {
    RegClass cls = RC_NONE;
    uint8_t  num = 0;  // 0..15 for GPR/CR/DR, 0..5 for SEG (es,cs,ss,ds,fs,gs), 4..7 for HI8 (ah,ch,dh,bh), 0..7 for ST
    uint8_t  size = 0; // 1, 2, 4, 8
};

static inline RegInfo parse_reg(std::string_view s) {
    s = trim_sv(s);
    if (s.size() < 3 || s[0] != '%') return {};
    s.remove_prefix(1);
    if (s == "rip") return {RC_RIP, 0, 8};
    // x87 stack registers: %st, %st(0)..%st(7)
    if (s == "st") return {RC_ST, 0, 10};
    if (s.size() == 5 && s[0] == 's' && s[1] == 't' && s[2] == '(' && s[4] == ')' && s[3] >= '0' && s[3] <= '7')
        return {RC_ST, (uint8_t)(s[3] - '0'), 10};
    // Segment registers
    if (s.size() >= 4 && s.size() <= 5 && s.substr(0, 3) == "xmm") {
        int v = 0;
        for (char c : s.substr(3)) { if (c < '0' || c > '9') return {}; v = v * 10 + (c - '0'); }
        if (v < 16 && (s.size() == 4 || s[3] != '0')) return {RC_XMM, (uint8_t)v, 16};
        return {};
    }
    if (s == "es") return {RC_SEG, 0, 2};
    if (s == "cs") return {RC_SEG, 1, 2};
    if (s == "ss") return {RC_SEG, 2, 2};
    if (s == "ds") return {RC_SEG, 3, 2};
    if (s == "fs") return {RC_SEG, 4, 2};
    if (s == "gs") return {RC_SEG, 5, 2};
    // CR / DR / DB registers
    if (s.size() == 3 && s[0] == 'c' && s[1] == 'r' && s[2] >= '0' && s[2] <= '8')
        return {RC_CR, (uint8_t)(s[2] - '0'), 8};
    if (s.size() == 3 && s[0] == 'd' && (s[1] == 'b' || s[1] == 'r') && s[2] >= '0' && s[2] <= '7')
        return {RC_DR, (uint8_t)(s[2] - '0'), 8};
    // 64-bit GPRs
    static const char* R64[16] = {"rax","rcx","rdx","rbx","rsp","rbp","rsi","rdi",
                                   "r8","r9","r10","r11","r12","r13","r14","r15"};
    static const char* R32[16] = {"eax","ecx","edx","ebx","esp","ebp","esi","edi",
                                   "r8d","r9d","r10d","r11d","r12d","r13d","r14d","r15d"};
    static const char* R16[16] = {"ax","cx","dx","bx","sp","bp","si","di",
                                   "r8w","r9w","r10w","r11w","r12w","r13w","r14w","r15w"};
    static const char* R8[16]  = {"al","cl","dl","bl","spl","bpl","sil","dil",
                                   "r8b","r9b","r10b","r11b","r12b","r13b","r14b","r15b"};
    for (int i = 0; i < 16; i++) {
        if (s == R64[i]) return {RC_GPR, (uint8_t)i, 8};
        if (s == R32[i]) return {RC_GPR, (uint8_t)i, 4};
        if (s == R16[i]) return {RC_GPR, (uint8_t)i, 2};
        if (s == R8[i])  return {RC_GPR, (uint8_t)i, 1};
    }
    if (s == "ah") return {RC_GPR_HI8, 4, 1};
    if (s == "ch") return {RC_GPR_HI8, 5, 1};
    if (s == "dh") return {RC_GPR_HI8, 6, 1};
    if (s == "bh") return {RC_GPR_HI8, 7, 1};
    return {};
}

// ============================================================
// Expression Value Algebra for GAS Directives & Operands
// ============================================================
enum ValKind : uint8_t {
    VK_ABS = 0,       // pure integer constant `val`
    VK_SEC_OFF,       // section `sec_idx` + `val` (e.g. `1b`, `2b+12`, `998b`)
    VK_SYM_OFF,       // symbol `sym` + `val` (e.g. `boot_cpu_data+49`, `pcpu_hot+8`)
    VK_CLBL_OFF,      // C label `sym` + `val` (e.g. `.Lclbl_360_Efault`)
    VK_PCREL_SEC,     // `sec_idx + val - .` (cross-section PC-rel)
    VK_PCREL_SYM,     // `sym + val - .`
    VK_PCREL_CLBL     // `clbl + val - .`
};

struct AsmVal {
    ValKind  kind = VK_ABS;
    int64_t  val = 0;
    uint32_t sec_idx = 0;
    std::string_view sym;
    bool     unresolved = false; // forward label not yet known on pass 0
    int64_t  def_off = 0;        // of a VK_SYM_OFF that this file defines, in section sec_idx (0: another file)
    uint8_t  how = 0;            // SymHow: what stands after `@`
};
enum SymHow : uint8_t { HOW_PLAIN = 0, HOW_PLT, HOW_GOTPCREL, HOW_GOTTPOFF, HOW_TPOFF, HOW_DTPOFF, HOW_TLSGD, HOW_TLSLD, HOW_TLSDESC, HOW_TLSCALL };

// The names of a whole file, for host_asm_file.hpp.
struct FileSymbols {
    static constexpr uint32_t ABS = 0xffffffffu;
    struct Def { uint32_t sec = 0; uint64_t off = 0; bool operator==(const Def& o) const { return sec == o.sec && off == o.off; } };
    std::unordered_map<std::string, Def> defs;    // where the last pass saw them
    std::unordered_set<std::string> names;        // all labels
    std::unordered_set<std::string> global;       // global and weak: another file may define them as well
    const std::unordered_set<std::string>* elsewhere = nullptr; // local names of the object that this one will be merged into
    const std::unordered_set<std::string>* commons = nullptr;   // .comm: the linker places them
    std::unordered_set<std::string> strong;       // global, not weak: jumps go straight there, as with GNU as without -mshared
    std::vector<uint8_t>* is_long = nullptr;      // by statement: jumps that do not reach with one byte
    std::vector<uint32_t>* jump_at = nullptr;     // by statement: where the last pass had the jump
    mutable bool grown = false;                   // one more pass is needed
};

struct NumLabelLoc {
    uint32_t num;
    uint32_t stmt_idx;
    uint32_t sec_idx;
    uint32_t offset;
};

struct ExprCtx {
    uint32_t cur_stmt = 0;
    uint32_t cur_sec = 0;
    uint32_t cur_off = 0;
    bool     has_labels = false; // false during pass 0 forward-label probes
    const std::vector<NumLabelLoc>* nlabels = nullptr;
    const MiniFuncAsmCtx* fctx = nullptr;
    const FileSymbols* file = nullptr;

    bool lookup_num_label(uint32_t num, bool forward, uint32_t& out_sec, uint32_t& out_off) const {
        if (!nlabels) return false;
        if (!forward) {
            bool found = false;
            for (const auto& l : *nlabels) {
                if (l.num == num && l.stmt_idx <= cur_stmt) {
                    out_sec = l.sec_idx;
                    out_off = l.offset;
                    found = true;
                }
            }
            return found;
        } else {
            for (const auto& l : *nlabels) {
                if (l.num == num && l.stmt_idx > cur_stmt) {
                    out_sec = l.sec_idx;
                    out_off = l.offset;
                    return true;
                }
            }
            return false;
        }
    }
};

struct ExprParser {
    std::string_view s;
    size_t p = 0;
    const ExprCtx& ctx;
    bool ok = true;

    void skip_ws() {
        while (p < s.size() && (s[p] == ' ' || s[p] == '\t')) p++;
    }
    bool match(std::string_view tok) {
        skip_ws();
        if (s.size() - p >= tok.size() && s.substr(p, tok.size()) == tok) {
            p += tok.size();
            return true;
        }
        return false;
    }

    AsmVal parse_expr() { return parse_bitor(); }

    AsmVal parse_bitor() {
        AsmVal a = parse_bitxor();
        while (ok) {
            skip_ws();
            if (p < s.size() && s[p] == '|' && (p + 1 >= s.size() || s[p + 1] != '|')) {
                p++;
                AsmVal b = parse_bitxor();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                a.val |= b.val;
                a.unresolved |= b.unresolved;
            } else break;
        }
        return a;
    }
    AsmVal parse_bitxor() {
        AsmVal a = parse_bitand();
        while (ok) {
            skip_ws();
            if (p < s.size() && s[p] == '^') {
                p++;
                AsmVal b = parse_bitand();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                a.val ^= b.val;
                a.unresolved |= b.unresolved;
            } else break;
        }
        return a;
    }
    AsmVal parse_bitand() {
        AsmVal a = parse_cmp();
        while (ok) {
            skip_ws();
            if (p < s.size() && s[p] == '&' && (p + 1 >= s.size() || s[p + 1] != '&')) {
                p++;
                AsmVal b = parse_cmp();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                a.val &= b.val;
                a.unresolved |= b.unresolved;
            } else break;
        }
        return a;
    }
    AsmVal parse_cmp() {
        AsmVal a = parse_shift();
        while (ok) {
            skip_ws();
            int op = 0;
            if (match("==")) op = 1;
            else if (match("!=")) op = 2;
            else if (match("<=")) op = 3;
            else if (match(">=")) op = 4;
            else if (p < s.size() && s[p] == '<' && (p + 1 >= s.size() || s[p + 1] != '<')) { p++; op = 5; }
            else if (p < s.size() && s[p] == '>' && (p + 1 >= s.size() || s[p + 1] != '>')) { p++; op = 6; }
            else break;
            AsmVal b = parse_shift();
            if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
            bool res = false;
            if (op == 1) res = (a.val == b.val);
            else if (op == 2) res = (a.val != b.val);
            else if (op == 3) res = (a.val <= b.val);
            else if (op == 4) res = (a.val >= b.val);
            else if (op == 5) res = (a.val < b.val);
            else if (op == 6) res = (a.val > b.val);
            // GNU GAS comparison semantics: true = -1, false = 0!
            a.val = res ? -1LL : 0LL;
            a.unresolved |= b.unresolved;
        }
        return a;
    }
    AsmVal parse_shift() {
        AsmVal a = parse_add();
        while (ok) {
            skip_ws();
            if (match("<<")) {
                AsmVal b = parse_add();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                a.val = (int64_t)((uint64_t)a.val << (b.val & 63));
                a.unresolved |= b.unresolved;
            } else if (match(">>")) {
                AsmVal b = parse_add();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                a.val >>= (b.val & 63);
                a.unresolved |= b.unresolved;
            } else break;
        }
        return a;
    }
    // All numbers are modulo 2^64.
    static int64_t plus(int64_t a, int64_t b) { return (int64_t)((uint64_t)a + (uint64_t)b); }
    static int64_t minus(int64_t a, int64_t b) { return (int64_t)((uint64_t)a - (uint64_t)b); }
    AsmVal parse_add() {
        AsmVal a = parse_mul();
        while (ok) {
            skip_ws();
            if (p < s.size() && s[p] == '+') {
                p++;
                AsmVal b = parse_mul();
                bool unres = a.unresolved || b.unresolved;
                if (a.kind == VK_ABS && b.kind == VK_ABS) { a.val = plus(a.val, b.val); }
                else if (a.kind != VK_ABS && b.kind == VK_ABS) { a.val = plus(a.val, b.val); }
                else if (a.kind == VK_ABS && b.kind != VK_ABS) { b.val = plus(b.val, a.val); a = std::move(b); }
                else { ok = false; return {}; }
                a.unresolved = unres;
            } else if (p < s.size() && s[p] == '-') {
                p++;
                AsmVal b = parse_mul();
                bool unres = a.unresolved || b.unresolved;
                if (unres && ctx.file) { a = {}; a.unresolved = true; continue; }   // the next pass knows
                if (b.kind != VK_ABS) for (AsmVal* v : {&a, &b}) {   // distances inside the file are known, also of global names
                    if (v->kind == VK_SYM_OFF && v->sec_idx && (v == &b || (b.kind != VK_ABS && a.sec_idx == b.sec_idx))) { v->kind = VK_SEC_OFF; v->val = plus(v->val, v->def_off); }
                }
                if (a.kind == VK_ABS && b.kind == VK_ABS) {
                    a.val = minus(a.val, b.val);
                } else if (a.kind != VK_ABS && b.kind == VK_ABS) {
                    a.val = minus(a.val, b.val);
                } else if (a.kind == VK_SEC_OFF && b.kind == VK_SEC_OFF && a.sec_idx == b.sec_idx) {
                    // Difference of two labels in the SAME section -> pure constant!
                    a.kind = VK_ABS;
                    a.val = minus(a.val, b.val);
                    a.sec_idx = 0;
                } else if (b.kind == VK_SEC_OFF && b.sec_idx == ctx.cur_sec && (ctx.file || b.val == (int64_t)ctx.cur_off)) {
                    // Subtraction of `.` (current section + current offset) -> PC-relative! Another place here differs from `.` by a constant.
                    a.val = plus(a.val, minus((int64_t)ctx.cur_off, b.val));
                    if (a.kind == VK_SEC_OFF)       { a.kind = VK_PCREL_SEC; }
                    else if (a.kind == VK_SYM_OFF)  { a.kind = VK_PCREL_SYM; }
                    else if (a.kind == VK_CLBL_OFF) { a.kind = VK_PCREL_CLBL; }
                    else if (unres) { a = {}; a.kind = VK_ABS; a.val = 0; }
                    else { ok = false; return {}; }
                } else if (unres) {
                    // Forward label not yet resolved during pass 0 -> treat difference as 0 temporarily
                    a = {};
                    a.kind = VK_ABS;
                    a.val = 0;
                    a.unresolved = true;
                } else {
                    ok = false; return {};
                }
                a.unresolved = unres;
            } else break;
        }
        return a;
    }
    AsmVal parse_mul() {
        AsmVal a = parse_unary();
        while (ok) {
            skip_ws();
            if (p < s.size() && (s[p] == '*' || s[p] == '/' || s[p] == '%')) {
                char op = s[p++];
                AsmVal b = parse_unary();
                if (a.kind != VK_ABS || b.kind != VK_ABS) { ok = false; return {}; }
                if (op == '*') a.val = (int64_t)((uint64_t)a.val * (uint64_t)b.val);
                else if (b.val == 0) { ok = false; return {}; }
                else if (b.val == -1) a.val = op == '/' ? minus(0, a.val) : 0;   // the smallest number has no opposite
                else if (op == '/') a.val /= b.val;
                else a.val %= b.val;
                a.unresolved |= b.unresolved;
            } else break;
        }
        return a;
    }
    AsmVal parse_unary() {
        skip_ws();
        if (p < s.size() && s[p] == '+') { p++; return parse_unary(); }
        if (p < s.size() && s[p] == '-') {
            p++;
            AsmVal v = parse_unary();
            if (v.kind != VK_ABS) { ok = false; return {}; }
            v.val = minus(0, v.val);
            return v;
        }
        if (p < s.size() && s[p] == '~') {
            p++;
            AsmVal v = parse_unary();
            if (v.kind != VK_ABS) { ok = false; return {}; }
            v.val = ~v.val;
            return v;
        }
        if (p < s.size() && s[p] == '!') {
            p++;
            AsmVal v = parse_unary();
            if (v.kind != VK_ABS) { ok = false; return {}; }
            v.val = !v.val;
            return v;
        }
        return parse_primary();
    }
    AsmVal parse_primary() {
        skip_ws();
        if (p >= s.size()) { ok = false; return {}; }
        if (s[p] == '(') {
            p++;
            AsmVal v = parse_expr();
            skip_ws();
            if (p >= s.size() || s[p] != ')') { ok = false; return {}; }
            p++;
            return v;
        }
        // Current PC `.` (not followed by ident char)
        if (s[p] == '.' && (p + 1 >= s.size() || !is_ident_char(s[p + 1]))) {
            p++;
            AsmVal v;
            v.kind = VK_SEC_OFF;
            v.sec_idx = ctx.cur_sec;
            v.val = (int64_t)ctx.cur_off;
            return v;
        }
        // Number or numeric label ref (1b, 775f, 0x..., etc.)
        if (s[p] >= '0' && s[p] <= '9') {
            size_t st = p;
            if (s[p] == '0' && p + 1 < s.size() && (s[p + 1] == 'x' || s[p + 1] == 'X')) {
                p += 2;
                uint64_t acc = 0;
                while (p < s.size()) {
                    char c = s[p];
                    if (c >= '0' && c <= '9') acc = (acc << 4) | (uint64_t)(c - '0');
                    else if (c >= 'a' && c <= 'f') acc = (acc << 4) | (uint64_t)(c - 'a' + 10);
                    else if (c >= 'A' && c <= 'F') acc = (acc << 4) | (uint64_t)(c - 'A' + 10);
                    else break;
                    p++;
                }
                AsmVal v; v.val = (int64_t)acc; return v;
            }
            uint64_t dec = 0;
            while (p < s.size() && s[p] >= '0' && s[p] <= '9') {
                dec = dec * 10ULL + (uint64_t)(s[p] - '0');
                p++;
            }
            if (p < s.size() && (s[p] == 'b' || s[p] == 'f') && (p + 1 >= s.size() || !is_ident_char(s[p + 1]))) {
                bool fwd = (s[p] == 'f');
                uint32_t lnum = (uint32_t)dec;
                p++;
                uint32_t lsec = 0, loff = 0;
                if (ctx.lookup_num_label(lnum, fwd, lsec, loff)) {
                    AsmVal v;
                    v.kind = VK_SEC_OFF;
                    v.sec_idx = lsec;
                    v.val = (int64_t)loff;
                    return v;
                }
                if (!ctx.has_labels && fwd) {
                    AsmVal v;
                    v.kind = VK_ABS;
                    v.val = 0;
                    v.unresolved = true;
                    return v;
                }
                ok = false;
                return {};
            }
            if (s[st] == '0' && p > st + 1) {
                uint64_t oct = 0;
                for (size_t k = st; k < p; k++) oct = (oct << 3) | (uint64_t)(s[k] - '0');
                dec = oct;
            }
            AsmVal v; v.val = (int64_t)dec; return v;
        }
        // Identifier / symbol / .Lclbl_*
        if (is_ident_start(s[p])) {
            size_t st = p;
            while (p < s.size() && is_ident_char(s[p])) p++;
            std::string_view nm = s.substr(st, p - st);
            AsmVal v;
            v.kind = (!ctx.file && nm.rfind(".Lclbl_", 0) == 0) ? VK_CLBL_OFF : VK_SYM_OFF;
            v.sym = nm;
            if (p < s.size() && s[p] == '@') {
                static const struct { const char* name; uint8_t how; } HOWS[] = {
                    {"PLT", HOW_PLT}, {"GOTPCREL", HOW_GOTPCREL}, {"GOTTPOFF", HOW_GOTTPOFF}, {"TPOFF", HOW_TPOFF}, {"DTPOFF", HOW_DTPOFF},
                    {"TLSGD", HOW_TLSGD}, {"TLSLD", HOW_TLSLD}, {"TLSDESC", HOW_TLSDESC}, {"TLSCALL", HOW_TLSCALL}};
                size_t q = ++p;
                while (p < s.size() && is_ident_char(s[p])) p++;
                for (const auto& h : HOWS) {
                    std::string_view w = s.substr(q, p - q);
                    bool eq = w.size() == strlen(h.name);
                    for (size_t i = 0; eq && i < w.size(); i++) eq = (w[i] >= 'a' ? w[i] - 32 : w[i]) == h.name[i];
                    if (eq) v.how = h.how;
                }
                if (!v.how) { ok = false; return {}; }
                return v;
            }
            if (ctx.file) {
                const std::string key(nm);
                auto it = ctx.file->defs.find(key);
                if (it != ctx.file->defs.end()) {
                    if (it->second.sec == FileSymbols::ABS) { v = {}; v.val = (int64_t)it->second.off; }
                    else if (ctx.file->global.count(key)) { v.sec_idx = it->second.sec; v.def_off = (int64_t)it->second.off; }
                    else { v.kind = VK_SEC_OFF; v.sec_idx = it->second.sec; v.val = (int64_t)it->second.off; }
                } else if (ctx.file->names.count(key)) { if (!ctx.file->commons->count(key)) { v = {}; v.unresolved = true; } }
                else if (key.compare(0, 2, ".L") == 0 && !(ctx.file->elsewhere && ctx.file->elsewhere->count(key))) ok = false;   // a local label that does not exist
            }
            return v;
        }
        ok = false;
        return {};
    }
};

static inline bool eval_expr(std::string_view s, const ExprCtx& ctx, AsmVal& out) {
    ExprParser ep{s, 0, ctx, true};
    out = ep.parse_expr();
    ep.skip_ws();
    return ep.ok && ep.p == s.size();
}

// ============================================================
// Operand Representation (AT&T syntax)
// ============================================================
enum OpKind : uint8_t { OP_NONE = 0, OP_REG, OP_IMM, OP_MEM, OP_BRANCH };

struct AsmOperand {
    OpKind   kind = OP_NONE;
    RegInfo  reg{};
    AsmVal   imm{};     // for OP_IMM, OP_BRANCH, or displacement of OP_MEM
    bool     has_disp = false;
    bool     is_rip = false;
    bool     is_abs_mem = false; // bare `sym+off` without parens
    bool     is_indirect = false; // `*...`
    int8_t   base = -1;
    int8_t   index = -1;
    uint8_t  scale = 1;
    uint8_t  seg_override = 0; // 0x64=%fs:, 0x65=%gs:
};

static inline bool split_operands(std::string_view ops, std::vector<std::string_view>& out) {
    out.clear();
    ops = trim_sv(ops);
    if (ops.empty()) return true;
    int depth = 0;
    bool in_q = false;
    size_t st = 0;
    for (size_t i = 0; i < ops.size(); i++) {
        char c = ops[i];
        if (c == '"') in_q = !in_q;
        else if (in_q && c == '\\') i++;
        else if (!in_q) {
            if (c == '(') depth++;
            else if (c == ')') { if (--depth < 0) return false; }
            else if (c == ',' && depth == 0) {
                out.push_back(trim_sv(ops.substr(st, i - st)));
                st = i + 1;
            }
        }
    }
    if (depth != 0 || in_q) return false;
    out.push_back(trim_sv(ops.substr(st)));
    return true;
}

static inline bool parse_operand(std::string_view sv, const ExprCtx& ctx, bool is_branch_mn, AsmOperand& out) {
    out = {};
    sv = trim_sv(sv);
    if (sv.empty()) return false;
    if (sv[0] == '*') {
        out.is_indirect = true;
        sv = trim_sv(sv.substr(1));
        if (sv.empty()) return false;
    }
    // Immediate `$expr`
    if (sv[0] == '$') {
        out.kind = OP_IMM;
        return eval_expr(sv.substr(1), ctx, out.imm) && !out.imm.how;
    }
    // Segment override prefix `%gs:...` or `%fs:...`
    if (sv.size() > 4 && sv[0] == '%' && sv[3] == ':') {
        if (sv.substr(0, 4) == "%gs:") { out.seg_override = 0x65; sv = trim_sv(sv.substr(4)); }
        else if (sv.substr(0, 4) == "%fs:") { out.seg_override = 0x64; sv = trim_sv(sv.substr(4)); }
        else return false;
    }
    // Register `%...` (including x87 `%st` / `%st(0..7)`, when no seg_override)
    if (out.seg_override == 0 && !sv.empty() && sv[0] == '%') {
        RegInfo ri = parse_reg(sv);
        if (ri.cls != RC_NONE && ri.cls != RC_RIP) {
            out.kind = OP_REG;
            out.reg = ri;
            return true;
        }
        if (sv.find('(') == std::string_view::npos) return false;
    }
    // Branch/call direct target (e.g., `jmp 6f`, `jnz .Lclbl_...`, `call foo`)
    if (is_branch_mn && !out.is_indirect && out.seg_override == 0 && sv.find('(') == std::string_view::npos) {
        out.kind = OP_BRANCH;
        return eval_expr(sv, ctx, out.imm);
    }
    // Memory operand with parens: `[disp](base[,index[,scale]])`
    // The registers are the last group: `(1+2+4)(%rdi)`, but `(1+2)` alone is a number.
    auto lp = sv.rfind('(');
    if (lp != std::string_view::npos && sv.find('%', lp) == std::string_view::npos) {
        const size_t r = sv.find('%');
        if (r != std::string_view::npos) lp = sv.rfind('(', r);
        else if (sv.find(",", lp) == std::string_view::npos) lp = std::string_view::npos;
    }
    if (lp != std::string_view::npos) {
        if (sv.back() != ')') return false;
        auto disp_sv = trim_sv(sv.substr(0, lp));
        auto inner = trim_sv(sv.substr(lp + 1, sv.size() - lp - 2));
        out.kind = OP_MEM;
        if (!disp_sv.empty()) {
            if (!eval_expr(disp_sv, ctx, out.imm)) return false;
            out.has_disp = true;
        }
        std::vector<std::string_view> parts;
        if (!split_operands(inner, parts) || parts.empty() || parts.size() > 3) return false;
        if (!parts[0].empty()) {
            RegInfo br = parse_reg(parts[0]);
            if (br.cls == RC_RIP) {
                if (parts.size() > 1) return false;
                out.is_rip = true;
                return true;
            }
            if (br.cls != RC_GPR || br.size != 8) return false;
            out.base = (int8_t)br.num;
        }
        if (parts.size() >= 2 && !parts[1].empty()) {
            RegInfo ir = parse_reg(parts[1]);
            if (ir.cls != RC_GPR || ir.size != 8 || ir.num == 4) return false; // %rsp cannot be index
            out.index = (int8_t)ir.num;
        }
        if (parts.size() == 3 && !parts[2].empty()) {
            AsmVal scv;
            if (!eval_expr(parts[2], ctx, scv) || scv.kind != VK_ABS) return false;
            if (scv.val != 1 && scv.val != 2 && scv.val != 4 && scv.val != 8) return false;
            out.scale = (uint8_t)scv.val;
        }
        return (out.base >= 0 || out.index >= 0 || out.has_disp);
    }
    // Bare memory operand (e.g. `testb $16, boot_cpu_data+49`)
    out.kind = OP_MEM;
    out.is_abs_mem = true;
    out.has_disp = true;
    return eval_expr(sv, ctx, out.imm);
}

// ============================================================
// Dual-Mode Emitter (Dry-run byte counter OR Real MiniElfSec writer)
// ============================================================
struct MiniAsOut {
    bool emit = false;
    MiniElfBuilder* elf = nullptr;
    MiniFuncAsmCtx* fctx = nullptr;
    // In dry-run mode, track virtual sections in flat small arrays (ZERO unordered_map allocations!)
    std::vector<uint32_t> dry_sizes;
    std::vector<std::string_view> dry_names;
    std::vector<uint64_t> dry_flags;
    std::vector<uint64_t> dry_aligns;

    uint32_t cur_sec = 0;

    void init_dry(uint32_t root_sec_idx) {
        emit = false;
        dry_sizes.assign(root_sec_idx + 1, 0);
        dry_names.assign(root_sec_idx + 1, std::string_view());
        dry_flags.assign(root_sec_idx + 1, host_elf::M_SHF_ALLOC | host_elf::M_SHF_EXECINSTR);
        dry_aligns.assign(root_sec_idx + 1, 16);
        cur_sec = root_sec_idx;
    }

    uint32_t get_or_add_sec(std::string_view name, uint64_t flags, uint64_t align) {
        if (emit) return elf->get_or_add_sec(name, flags, align);
        for (uint32_t i = 1; i < (uint32_t)dry_names.size(); i++) {
            if (dry_names[i] == name) {
                dry_flags[i] |= flags;
                if (align > dry_aligns[i]) dry_aligns[i] = align;
                return i;
            }
        }
        uint32_t idx = (uint32_t)dry_sizes.size();
        dry_sizes.push_back(0);
        dry_names.push_back(name);
        dry_flags.push_back(flags);
        dry_aligns.push_back(align ? align : 1);
        return idx;
    }

    uint32_t pos() const {
        return emit ? (uint32_t)elf->secs[cur_sec].data.size() : dry_sizes[cur_sec];
    }
    uint64_t cur_flags() const {
        return emit ? elf->secs[cur_sec].sh_flags : dry_flags[cur_sec];
    }
    void set_align(uint64_t al) {
        if (emit) { if (al > elf->secs[cur_sec].sh_addralign) elf->secs[cur_sec].sh_addralign = al; }
        else      { if (al > dry_aligns[cur_sec]) dry_aligns[cur_sec] = al; }
    }
    void emit8(uint8_t b) {
        if (emit) elf->secs[cur_sec].data.push_back(b);
        else dry_sizes[cur_sec]++;
    }
    void emit16(uint16_t v) { emit8((uint8_t)(v & 0xFF)); emit8((uint8_t)(v >> 8)); }
    void emit32(uint32_t v) {
        emit8((uint8_t)(v & 0xFF)); emit8((uint8_t)((v >> 8) & 0xFF));
        emit8((uint8_t)((v >> 16) & 0xFF)); emit8((uint8_t)((v >> 24) & 0xFF));
    }
    void emit64(uint64_t v) { emit32((uint32_t)v); emit32((uint32_t)(v >> 32)); }
    void emit_fill(size_t n, uint8_t fill) {
        if (n == 0) return;
        if (emit) {
            auto& d = elf->secs[cur_sec].data;
            d.insert(d.end(), n, fill);
        } else {
            dry_sizes[cur_sec] += (uint32_t)n;
        }
    }
    void add_reloc_sec(uint64_t off, uint32_t target_sec, uint32_t rtype, int64_t addend) {
        if (emit) elf->secs[cur_sec].relocs.push_back({off, -(int32_t)target_sec - 1, rtype, addend});
    }
    void add_reloc_sym(uint64_t off, std::string_view sym, uint32_t rtype, int64_t addend) {
        if (emit) {
            int32_t sid = elf->intern_sym(sym);
            elf->secs[cur_sec].relocs.push_back({off, sid, rtype, addend});
        }
    }
    void add_clbl_fixup(uint32_t off, std::string_view lbl, int64_t addend, uint32_t rtype) {
        if (emit && fctx) fctx->fixups.push_back({cur_sec, off, std::string(lbl), addend, rtype});
    }
    void rex(bool w, uint8_t r, uint8_t x, uint8_t b, bool force = false) {
        uint8_t v = 0x40 | (w ? 8 : 0) | ((r >> 3) << 2) | ((x >> 3) << 1) | (b >> 3);
        if (force || v != 0x40) emit8(v);
    }
    void modrm(uint8_t mod, uint8_t reg, uint8_t rm) {
        emit8((uint8_t)((mod << 6) | ((reg & 7) << 3) | (rm & 7)));
    }
    void sib(uint8_t sc_bits, uint8_t idx, uint8_t base) {
        emit8((uint8_t)((sc_bits << 6) | ((idx & 7) << 3) | (base & 7)));
    }
};

// Emit ModRM + optional SIB + displacement/relocation for OP_MEM (or OP_REG as r/m!)
// `imm_after` = number of immediate bytes that will follow the displacement (needed for RIP-relative addend `-4 - imm_after`!)
static inline bool emit_modrm_rm(MiniAsOut& out, uint8_t reg_field, const AsmOperand& rm, int imm_after = 0) {
    if (rm.kind == OP_REG) {
        out.modrm(3, reg_field, rm.reg.num);
        return true;
    }
    if (rm.kind != OP_MEM) return false;
    // What stands after `@` picks the relocation.
    uint32_t pc_type = R_X86_64_PC32, abs_type = R_X86_64_32S;
    if (rm.has_disp && rm.imm.how) {
        switch (rm.imm.how) {
            case HOW_GOTPCREL: pc_type = 9; abs_type = 0; break;
            case HOW_GOTTPOFF: pc_type = 22; abs_type = 0; break;
            case HOW_TLSGD:    pc_type = 19; abs_type = 0; break;
            case HOW_TLSLD:    pc_type = 20; abs_type = 0; break;
            case HOW_TLSDESC:  pc_type = 34; abs_type = 0; break;
            case HOW_TPOFF:    pc_type = 0; abs_type = 23; break;
            case HOW_DTPOFF:   pc_type = 0; abs_type = 21; break;
            default: return false;
        }
        if (!(rm.is_rip ? pc_type : abs_type)) return false;
    }
    if (rm.is_rip) {
        out.modrm(0, reg_field, 5);
        uint32_t roff = out.pos();
        if (!rm.has_disp || rm.imm.kind == VK_ABS) {
            out.emit32((uint32_t)(int32_t)(rm.has_disp ? rm.imm.val : 0));
        } else if (rm.imm.kind == VK_SYM_OFF) {
            out.add_reloc_sym(roff, rm.imm.sym, pc_type, rm.imm.val - 4 - imm_after);
            out.emit32(0);
        } else if (rm.imm.kind == VK_SEC_OFF) {
            if (rm.imm.sec_idx == out.cur_sec) {
                int64_t rel = rm.imm.val - (int64_t)(roff + 4 + imm_after);
                out.emit32((uint32_t)(int32_t)rel);
            } else {
                out.add_reloc_sec(roff, rm.imm.sec_idx, R_X86_64_PC32, rm.imm.val - 4 - imm_after);
                out.emit32(0);
            }
        } else if (rm.imm.kind == VK_CLBL_OFF) {
            out.add_clbl_fixup(roff, rm.imm.sym, rm.imm.val - 4 - imm_after, R_X86_64_PC32);
            out.emit32(0);
        } else return false;
        return true;
    }
    if (rm.is_abs_mem) {
        // ModRM(0, reg, 4) + SIB(0, 4, 5) + disp32 (32-bit sign-extended absolute address)
        out.modrm(0, reg_field, 4);
        out.sib(0, 4, 5);
        uint32_t roff = out.pos();
        if (rm.imm.kind == VK_ABS) {
            out.emit32((uint32_t)(int32_t)rm.imm.val);
        } else if (rm.imm.kind == VK_SYM_OFF) {
            out.add_reloc_sym(roff, rm.imm.sym, abs_type, rm.imm.val);
            out.emit32(0);
        } else if (rm.imm.kind == VK_SEC_OFF) {
            out.add_reloc_sec(roff, rm.imm.sec_idx, R_X86_64_32S, rm.imm.val);
            out.emit32(0);
        } else return false;
        return true;
    }
    // Base + optional index*scale + optional disp
    bool sym_disp = (rm.has_disp && rm.imm.kind != VK_ABS);
    int64_t disp = (rm.has_disp && rm.imm.kind == VK_ABS) ? rm.imm.val : 0;
    if (!sym_disp && (disp < -2147483648LL || disp > 2147483647LL)) return false;

    uint8_t sc_bits = (rm.scale == 8) ? 3 : (rm.scale == 4) ? 2 : (rm.scale == 2) ? 1 : 0;
    if (rm.base < 0) {
        // Only index*scale + disp32 -> ModRM(0, reg, 4) + SIB(sc, idx, 5) + disp32
        if (rm.index < 0) return false;
        out.modrm(0, reg_field, 4);
        out.sib(sc_bits, (uint8_t)rm.index, 5);
        uint32_t roff = out.pos();
        if (sym_disp && rm.imm.kind == VK_SYM_OFF) { out.add_reloc_sym(roff, rm.imm.sym, abs_type, rm.imm.val); out.emit32(0); }
        else if (sym_disp && rm.imm.kind == VK_SEC_OFF) { out.add_reloc_sec(roff, rm.imm.sec_idx, R_X86_64_32S, rm.imm.val); out.emit32(0); }
        else if (!sym_disp) out.emit32((uint32_t)(int32_t)disp);
        else return false;
        return true;
    }

    uint8_t b = (uint8_t)rm.base;
    uint8_t b3 = b & 7;
    bool need_sib = (rm.index >= 0 || b3 == 4);
    uint8_t mod;
    if (!sym_disp && disp == 0 && b3 != 5) mod = 0;
    else if (!sym_disp && disp >= -128 && disp <= 127) mod = 1;
    else mod = 2;

    if (need_sib) {
        out.modrm(mod, reg_field, 4);
        out.sib(sc_bits, rm.index >= 0 ? (uint8_t)rm.index : 4, b);
    } else {
        out.modrm(mod, reg_field, b);
    }
    if (mod == 1) out.emit8((uint8_t)(int8_t)disp);
    else if (mod == 2) {
        uint32_t roff = out.pos();
        if (sym_disp && rm.imm.kind == VK_SYM_OFF) { out.add_reloc_sym(roff, rm.imm.sym, abs_type, rm.imm.val); out.emit32(0); }
        else if (sym_disp && rm.imm.kind == VK_SEC_OFF) { out.add_reloc_sec(roff, rm.imm.sec_idx, R_X86_64_32S, rm.imm.val); out.emit32(0); }
        else if (!sym_disp) out.emit32((uint32_t)(int32_t)disp);
        else return false;
    }
    return true;
}

// An immediate of `size` bytes in an instruction for `sz` bytes. Addresses need the linker.
static inline bool emit_imm(MiniAsOut& out, const AsmVal& v, int size, uint8_t sz) {
    if (v.kind != VK_ABS) {
        const uint32_t t = size == 1 ? 14 : size == 2 ? 12 : size == 8 ? (uint32_t)R_X86_64_64 : sz == 8 ? (uint32_t)R_X86_64_32S : (uint32_t)R_X86_64_32;
        if (v.kind == VK_SEC_OFF) out.add_reloc_sec(out.pos(), v.sec_idx, t, v.val);
        else if (v.kind == VK_SYM_OFF) out.add_reloc_sym(out.pos(), v.sym, t, v.val);
        else return false;
    }
    const uint64_t n = v.kind == VK_ABS ? (uint64_t)v.val : 0;
    if (size == 1) out.emit8((uint8_t)n); else if (size == 2) out.emit16((uint16_t)n); else if (size == 4) out.emit32((uint32_t)n); else out.emit64(n);
    return true;
}

static inline void emit_rex_for_rm(MiniAsOut& out, uint8_t sz, uint8_t reg_field, const AsmOperand& rm,
                                   bool force_if_byte_reg = false, bool is_reg_byte = false) {
    uint8_t x = (rm.kind == OP_MEM && rm.index >= 0) ? (uint8_t)rm.index : 0;
    uint8_t b = (rm.kind == OP_REG) ? rm.reg.num : ((rm.kind == OP_MEM && rm.base >= 0) ? (uint8_t)rm.base : 0);
    bool force = false;
    if (force_if_byte_reg) {
        if (is_reg_byte && reg_field >= 4) force = true;
        if (rm.kind == OP_REG && rm.reg.size == 1 && rm.reg.cls == RC_GPR && rm.reg.num >= 4) force = true;
    }
    out.rex(sz == 8, reg_field, x, b, force);
}

static inline bool has_hi8_conflict(const AsmOperand& a, const AsmOperand& b) {
    bool a_hi = (a.kind == OP_REG && a.reg.cls == RC_GPR_HI8);
    bool b_hi = (b.kind == OP_REG && b.reg.cls == RC_GPR_HI8);
    if (!a_hi && !b_hi) return false;
    // HI8 cannot be combined with REX prefix!
    auto needs_rex = [](const AsmOperand& op) {
        if (op.kind == OP_REG) return op.reg.num >= 8 || (op.reg.cls == RC_GPR && op.reg.size == 1 && op.reg.num >= 4);
        if (op.kind == OP_MEM) return op.base >= 8 || op.index >= 8;
        return false;
    };
    return needs_rex(a) || needs_rex(b);
}

// ============================================================
// Parsed Statement List
// ============================================================
struct AsmStmt {
    bool is_num_label = false;
    bool is_str_label = false;
    uint32_t label_num = 0;
    std::string_view label_str;
    uint8_t prefixes = 0; // bit0=lock(0xF0), bit1=rep/repz(0xF3), bit2=repne(0xF2)
    std::string_view mn;
    std::string_view ops;
    uint32_t line = 0;
};

static inline bool parse_asm_statements(std::string_view raw, std::string& scratch_cleaned, std::vector<AsmStmt>& stmts) {
    stmts.clear();
    // 1. Comments between /* and */ go, and a character such as 'a' or '\n becomes its number. Most blocks have neither: no copy.
    std::string_view src = raw;
    if (raw.find("/*") != std::string_view::npos || raw.find('\'') != std::string_view::npos) {
        scratch_cleaned.clear();
        scratch_cleaned.reserve(raw.size() + 16);
        bool in_q = false;
        for (size_t i = 0; i < raw.size(); ) {
            if (!in_q && raw[i] == '#') {
                while (i < raw.size() && raw[i] != '\n') i++;
                continue;
            }
            if (!in_q && i + 1 < raw.size() && raw[i] == '/' && raw[i + 1] == '*') {
                i += 2;
                while (i + 1 < raw.size() && !(raw[i] == '*' && raw[i + 1] == '/')) { if (raw[i] == '\n') scratch_cleaned.push_back('\n'); i++; }
                if (i + 1 >= raw.size()) return false;
                i += 2;
                scratch_cleaned.push_back(' ');
                continue;
            }
            if (!in_q && raw[i] == '\'') {
                if (++i >= raw.size() || raw[i] == '\n') return false;
                unsigned char c = (unsigned char)raw[i++];
                if (c == '\\') {
                    if (i >= raw.size()) return false;
                    c = (unsigned char)raw[i++];
                    switch (c) {
                        case 'b': c = 8; break;   case 't': c = 9; break;    case 'n': c = 10; break;
                        case 'f': c = 12; break;  case 'r': c = 13; break;
                        case '\\': case '"': case '\'': break;
                        default: return false;
                    }
                }
                if (i < raw.size() && raw[i] == '\'') i++;
                scratch_cleaned += std::to_string((unsigned)c);
                continue;
            }
            if (raw[i] == '"') in_q = !in_q;
            else if (in_q && raw[i] == '\\' && i + 1 < raw.size()) scratch_cleaned.push_back(raw[i++]);
            scratch_cleaned.push_back(raw[i++]);
        }
        src = scratch_cleaned;
    }

    // 2. Process line by line
    bool in_extable_macro = false;
    uint8_t pending_pfx = 0;
    size_t pos = 0;
    uint32_t line_no = 0;
    while (pos < src.size()) {
        size_t nl = src.find('\n', pos);
        std::string_view line = (nl == std::string_view::npos) ? src.substr(pos) : src.substr(pos, nl - pos);
        pos = (nl == std::string_view::npos) ? src.size() : nl + 1;
        line_no++;

        // Strip `#` comments outside quotes
        bool q = false;
        for (size_t i = 0; i < line.size(); i++) {
            if (line[i] == '"') q = !q;
            else if (q && line[i] == '\\') i++;
            else if (!q && line[i] == '#') { line = line.substr(0, i); break; }
        }
        line = trim_sv(line);
        if (line.empty()) continue;

        // Handle known Linux `extable_type_reg` macro definition cleanly
        if (in_extable_macro) {
            if (line == ".endm") in_extable_macro = false;
            continue;
        }
        if (line.rfind(".macro ", 0) == 0 || line.rfind(".macro\t", 0) == 0) {
            auto rest = trim_sv(line.substr(6));
            if (rest.rfind("extable_type_reg", 0) == 0) {
                in_extable_macro = true;
                continue;
            }
            return false; // unknown macro -> fall back to /usr/bin/as
        }

        // Split statement on `;` outside double quotes
        size_t sp = 0;
        while (sp < line.size()) {
            bool iq = false;
            size_t sc = sp;
            while (sc < line.size()) {
                if (line[sc] == '"') iq = !iq;
                else if (iq && line[sc] == '\\' && sc + 1 < line.size()) sc++;
                else if (!iq && line[sc] == ';') break;
                sc++;
            }
            std::string_view part = trim_sv(line.substr(sp, sc - sp));
            sp = (sc < line.size()) ? sc + 1 : line.size();
            if (part.empty()) continue;

            // Peel leading labels `N:` or `.L...:` (note: don't confuse `%gs:...` with label!)
            while (!part.empty()) {
                if (part[0] == '%') break;
                size_t col = std::string_view::npos;
                for (size_t k = 0; k < part.size(); k++) {
                    char c = part[k];
                    if (c == ':') { col = k; break; }
                    if (c == ' ' || c == '\t' || c == '"' || c == ',' || c == '(') break;
                }
                if (col == std::string_view::npos || col == 0) break;
                std::string_view lbl = part.substr(0, col);
                bool all_digits = true;
                uint32_t lnum = 0;
                for (char c : lbl) {
                    if (c < '0' || c > '9') { all_digits = false; break; }
                    lnum = lnum * 10u + (uint32_t)(c - '0');
                }
                AsmStmt ls;
                ls.line = line_no;
                if (all_digits) {
                    ls.is_num_label = true;
                    ls.label_num = lnum;
                } else {
                    if (lbl.empty() || !is_ident_start(lbl[0])) return false;
                    for (char c : lbl) if (!is_ident_char(c)) return false;
                    ls.is_str_label = true;
                    ls.label_str = lbl;
                }
                stmts.push_back(ls);
                part = trim_sv(part.substr(col + 1));
            }
            if (part.empty()) continue;

            // Peel standalone or inline prefixes `lock`, `rep`, `repz`/`repe`, `repnz`/`repne`
            while (!part.empty()) {
                size_t ws = 0;
                while (ws < part.size() && part[ws] != ' ' && part[ws] != '\t') ws++;
                std::string_view tok = part.substr(0, ws);
                uint8_t pbit = 0;
                if (tok == "lock") pbit = 1;
                else if (tok == "rep" || tok == "repz" || tok == "repe") pbit = 2;
                else if (tok == "repne" || tok == "repnz") pbit = 4;
                if (!pbit) break;
                pending_pfx |= pbit;
                part = trim_sv(part.substr(ws));
            }
            if (part.empty()) continue; // e.g. `rep; movsb` -> prefix attaches to next statement!

            // Split mnemonic and operands
            size_t ws = 0;
            while (ws < part.size() && part[ws] != ' ' && part[ws] != '\t') ws++;
            AsmStmt st;
            st.line = line_no;
            st.prefixes = pending_pfx;
            pending_pfx = 0;
            st.mn = part.substr(0, ws);
            st.ops = trim_sv(part.substr(ws));
            stmts.push_back(st);
        }
    }
    if (in_extable_macro || pending_pfx != 0) return false;
    return true;
}

static inline int parse_cc_suffix(std::string_view cc) {
    if (cc == "o") return 0x0;
    if (cc == "no") return 0x1;
    if (cc == "b" || cc == "c" || cc == "nae") return 0x2;
    if (cc == "ae" || cc == "nb" || cc == "nc") return 0x3;
    if (cc == "e" || cc == "z") return 0x4;
    if (cc == "ne" || cc == "nz") return 0x5;
    if (cc == "be" || cc == "na") return 0x6;
    if (cc == "a" || cc == "nbe") return 0x7;
    if (cc == "s") return 0x8;
    if (cc == "ns") return 0x9;
    if (cc == "p" || cc == "pe") return 0xA;
    if (cc == "np" || cc == "po") return 0xB;
    if (cc == "l" || cc == "nge") return 0xC;
    if (cc == "ge" || cc == "nl") return 0xD;
    if (cc == "le" || cc == "ng") return 0xE;
    if (cc == "g" || cc == "nle") return 0xF;
    return -1;
}

static inline bool split_mn_size(std::string_view mn, std::string_view base, uint8_t& out_sz) {
    if (mn == base) { out_sz = 0; return true; }
    if (mn.size() == base.size() + 1 && mn.substr(0, base.size()) == base) {
        char sfx = mn.back();
        if (sfx == 'b') { out_sz = 1; return true; }
        if (sfx == 'w') { out_sz = 2; return true; }
        if (sfx == 'l') { out_sz = 4; return true; }
        if (sfx == 'q') { out_sz = 8; return true; }
    }
    return false;
}

// ============================================================
// Emit a single parsed directive or x86-64 instruction
// ============================================================
// Padding that is run through in as few instructions as possible
static inline void emit_long_nops(MiniAsOut& out, uint32_t n) {
    static const uint8_t N[11][11] = {{0x90}, {0x66,0x90}, {0x0F,0x1F,0x00}, {0x0F,0x1F,0x40,0}, {0x0F,0x1F,0x44,0,0}, {0x66,0x0F,0x1F,0x44,0,0}, {0x0F,0x1F,0x80,0,0,0,0},
        {0x0F,0x1F,0x84,0,0,0,0,0}, {0x66,0x0F,0x1F,0x84,0,0,0,0,0}, {0x66,0x2E,0x0F,0x1F,0x84,0,0,0,0,0}, {0x66,0x66,0x2E,0x0F,0x1F,0x84,0,0,0,0,0}};
    while (n) {
        const uint32_t k = n < 11 ? n : 11;
        for (uint32_t i = 0; i < k; i++) out.emit8(N[k - 1][i]);
        n -= k;
    }
}

static inline bool emit_directive(
    const AsmStmt& st, const ExprCtx& ctx, MiniAsOut& out, std::vector<uint32_t>& sec_stack,
    bool* out_saw_skip = nullptr)
{
    std::string_view mn = st.mn;
    std::string_view ops = st.ops;

    if (mn == ".purgem") {
        return trim_sv(ops) == "extable_type_reg";
    }
    if (mn == ".popsection") {
        if (sec_stack.size() <= 1) return false;
        sec_stack.pop_back();
        out.cur_sec = sec_stack.back();
        return true;
    }
    if (mn == ".pushsection") {
        // Syntax: .pushsection name [,"flags"[,@type]]
        std::vector<std::string_view> parts;
        if (!split_operands(ops, parts) || parts.empty()) return false;
        std::string_view name = parts[0];
        if (name.size() >= 2 && name.front() == '"' && name.back() == '"')
            name = name.substr(1, name.size() - 2);
        if (name.empty()) return false;
        uint64_t flags = 0;
        if (parts.size() >= 2) {
            std::string_view fs = parts[1];
            if (fs.size() >= 2 && fs.front() == '"' && fs.back() == '"')
                fs = fs.substr(1, fs.size() - 2);
            for (char c : fs) {
                if (c == 'a') flags |= host_elf::M_SHF_ALLOC;
                else if (c == 'w') flags |= host_elf::M_SHF_WRITE;
                else if (c == 'x') flags |= host_elf::M_SHF_EXECINSTR;
                else return false;
            }
        }
        uint32_t sidx = out.get_or_add_sec(name, flags, 1);
        sec_stack.push_back(sidx);
        out.cur_sec = sidx;
        return true;
    }
    if (mn == ".balign" || mn == ".align" || mn == ".p2align") {
        std::vector<std::string_view> parts;
        if (!split_operands(ops, parts) || parts.empty() || parts.size() > 3) return false;
        AsmVal av, most;
        most.val = INT32_MAX;
        if (parts.size() == 3 && (!eval_expr(parts[2], ctx, most) || most.kind != VK_ABS)) return false;
        if (!eval_expr(parts[0], ctx, av) || av.kind != VK_ABS || av.val < 0) return false;
        uint64_t al = (mn == ".p2align") ? (1ULL << (uint64_t)av.val) : (uint64_t)av.val;
        if (al == 0) al = 1;
        if ((al & (al - 1)) != 0) return false; // power-of-2 align
        uint8_t fill = (out.cur_flags() & host_elf::M_SHF_EXECINSTR) ? 0x90 : 0x00;
        if (parts.size() >= 2 && !parts[1].empty()) {
            AsmVal fv;
            if (!eval_expr(parts[1], ctx, fv) || fv.kind != VK_ABS) return false;
            fill = (uint8_t)(fv.val & 0xFF);
        }
        out.set_align(al);
        uint32_t rem = out.pos() & (uint32_t)(al - 1);
        if (rem && (int64_t)(al - rem) <= most.val) {
            if (ctx.file && fill == 0x90 && (parts.size() < 2 || parts[1].empty())) emit_long_nops(out, (uint32_t)(al - rem));
            else out.emit_fill((size_t)(al - rem), fill);
        }
        return true;
    }
    if (mn == ".org") {
        AsmVal v;
        if (!eval_expr(ops, ctx, v)) return false;
        if (v.unresolved) return true;
        uint32_t target = 0;
        if (v.kind == VK_SEC_OFF && v.sec_idx == out.cur_sec && v.val >= 0) target = (uint32_t)v.val;
        else if (v.kind == VK_ABS && v.val >= 0) target = (uint32_t)v.val;
        else return false;
        uint32_t cur = out.pos();
        if (target < cur) return false;
        out.emit_fill(target - cur, 0);
        return true;
    }
    if (mn == ".skip" || mn == ".space") {
        if (out_saw_skip) *out_saw_skip = true;
        std::vector<std::string_view> parts;
        if (!split_operands(ops, parts) || parts.empty() || parts.size() > 2) return false;
        AsmVal cnt;
        if (!eval_expr(parts[0], ctx, cnt)) return false;
        uint8_t fill = 0;
        if (parts.size() == 2) {
            AsmVal fv;
            if (!eval_expr(parts[1], ctx, fv) || fv.kind != VK_ABS) return false;
            fill = (uint8_t)(fv.val & 0xFF);
        }
        if (cnt.unresolved) return true; // pass 0: emit 0 bytes until forward labels are known
        if (cnt.kind != VK_ABS || cnt.val < 0 || cnt.val > 4096) return false;
        out.emit_fill((size_t)cnt.val, fill);
        return true;
    }
    if (mn == ".float" || mn == ".single" || mn == ".double") {
        std::vector<std::string_view> parts;
        if (!split_operands(ops, parts)) return false;
        for (std::string_view p : parts) {
            if (p.size() > 2 && p[0] == '0' && ((p[1] | 32) == 'f' || (p[1] | 32) == 'd')) p.remove_prefix(2);
            const std::string text(p);
            char* end = nullptr;
            if (text.empty() || !strchr("+-.0123456789", text[0]) || text.find_first_of("xX") != std::string::npos) return false;
            if (mn == ".double") {
                const double d = strtod(text.c_str(), &end);
                uint64_t u; memcpy(&u, &d, 8); out.emit64(u);
            } else {
                const float f = strtof(text.c_str(), &end);
                uint32_t u; memcpy(&u, &f, 4); out.emit32(u);
            }
            if (*end) return false;
        }
        return true;
    }
    if (mn == ".byte" || mn == ".word" || mn == ".2byte" || mn == ".short" || mn == ".value" || mn == ".hword" || mn == ".int" ||
        mn == ".long" || mn == ".4byte" || mn == ".quad" || mn == ".8byte")
    {
        int width = (mn == ".byte") ? 1 : (mn == ".word" || mn == ".2byte" || mn == ".short" || mn == ".value" || mn == ".hword") ? 2 :
                    (mn == ".long" || mn == ".int" || mn == ".4byte") ? 4 : 8;
        std::vector<std::string_view> parts;
        if (!split_operands(ops, parts) || parts.empty()) return false;
        for (auto sv : parts) {
            ExprCtx ectx = ctx;
            ectx.cur_off = out.pos();
            AsmVal v;
            if (!eval_expr(sv, ectx, v) || v.how) return false;
            uint32_t roff = out.pos();
            if (v.kind == VK_ABS) {
                if (width == 1) out.emit8((uint8_t)(v.val & 0xFF));
                else if (width == 2) out.emit16((uint16_t)(v.val & 0xFFFF));
                else if (width == 4) out.emit32((uint32_t)(v.val & 0xFFFFFFFFULL));
                else out.emit64((uint64_t)v.val);
            } else if (width == 4 && v.kind == VK_PCREL_SEC) {
                out.add_reloc_sec(roff, v.sec_idx, R_X86_64_PC32, v.val);
                out.emit32(0);
            } else if (width == 4 && v.kind == VK_PCREL_SYM) {
                out.add_reloc_sym(roff, v.sym, R_X86_64_PC32, v.val);
                out.emit32(0);
            } else if (width == 4 && v.kind == VK_PCREL_CLBL) {
                out.add_clbl_fixup(roff, v.sym, v.val, R_X86_64_PC32);
                out.emit32(0);
            } else if (width == 4 && v.kind == VK_SEC_OFF) {
                out.add_reloc_sec(roff, v.sec_idx, R_X86_64_32, v.val);
                out.emit32(0);
            } else if (width == 4 && v.kind == VK_SYM_OFF) {
                out.add_reloc_sym(roff, v.sym, R_X86_64_32, v.val);
                out.emit32(0);
            } else if (width == 8 && v.kind == VK_SEC_OFF) {
                out.add_reloc_sec(roff, v.sec_idx, R_X86_64_64, v.val);
                out.emit64(0);
            } else if (width == 8 && v.kind == VK_SYM_OFF) {
                out.add_reloc_sym(roff, v.sym, R_X86_64_64, v.val);
                out.emit64(0);
            } else {
                return false;
            }
        }
        return true;
    }
    return false;
}

// The rest of what compilers and C libraries write: SSE, x87, and the general instructions with two sizes or three operands.
// Returns 1: encoded, 0: another instruction, nothing written, -1: known, but not with these operands.
struct SseOp { const char* name; uint8_t pfx, load, store; uint8_t kind; };
enum : uint8_t { SSE_XX = 0, SSE_IMM, SSE_SHIFT, SSE_TO_GPR, SSE_FROM_GPR, SSE_MASK, SSE_XX38, SSE_IMM3A };
static inline const SseOp* find_sse(std::string_view mn) {
    static const SseOp T[] = {
        {"movaps",0,0x28,0x29,0}, {"movapd",0x66,0x28,0x29,0}, {"movups",0,0x10,0x11,0}, {"movupd",0x66,0x10,0x11,0},
        {"movss",0xF3,0x10,0x11,0}, {"movsd",0xF2,0x10,0x11,0}, {"movdqa",0x66,0x6F,0x7F,0}, {"movdqu",0xF3,0x6F,0x7F,0},
        {"movlps",0,0x12,0x13,0}, {"movlpd",0x66,0x12,0x13,0}, {"movhps",0,0x16,0x17,0}, {"movhpd",0x66,0x16,0x17,0},
        {"movhlps",0,0x12,0,0}, {"movlhps",0,0x16,0,0}, {"movntps",0,0,0x2B,0}, {"movntpd",0x66,0,0x2B,0}, {"movntdq",0x66,0,0xE7,0},
        {"addps",0,0x58,0,0}, {"addpd",0x66,0x58,0,0}, {"addss",0xF3,0x58,0,0}, {"addsd",0xF2,0x58,0,0},
        {"mulps",0,0x59,0,0}, {"mulpd",0x66,0x59,0,0}, {"mulss",0xF3,0x59,0,0}, {"mulsd",0xF2,0x59,0,0},
        {"subps",0,0x5C,0,0}, {"subpd",0x66,0x5C,0,0}, {"subss",0xF3,0x5C,0,0}, {"subsd",0xF2,0x5C,0,0},
        {"minps",0,0x5D,0,0}, {"minpd",0x66,0x5D,0,0}, {"minss",0xF3,0x5D,0,0}, {"minsd",0xF2,0x5D,0,0},
        {"divps",0,0x5E,0,0}, {"divpd",0x66,0x5E,0,0}, {"divss",0xF3,0x5E,0,0}, {"divsd",0xF2,0x5E,0,0},
        {"maxps",0,0x5F,0,0}, {"maxpd",0x66,0x5F,0,0}, {"maxss",0xF3,0x5F,0,0}, {"maxsd",0xF2,0x5F,0,0},
        {"sqrtps",0,0x51,0,0}, {"sqrtpd",0x66,0x51,0,0}, {"sqrtss",0xF3,0x51,0,0}, {"sqrtsd",0xF2,0x51,0,0},
        {"andps",0,0x54,0,0}, {"andpd",0x66,0x54,0,0}, {"andnps",0,0x55,0,0}, {"andnpd",0x66,0x55,0,0},
        {"orps",0,0x56,0,0}, {"orpd",0x66,0x56,0,0}, {"xorps",0,0x57,0,0}, {"xorpd",0x66,0x57,0,0},
        {"ucomiss",0,0x2E,0,0}, {"ucomisd",0x66,0x2E,0,0}, {"comiss",0,0x2F,0,0}, {"comisd",0x66,0x2F,0,0},
        {"cvtss2sd",0xF3,0x5A,0,0}, {"cvtsd2ss",0xF2,0x5A,0,0}, {"cvtps2pd",0,0x5A,0,0}, {"cvtpd2ps",0x66,0x5A,0,0},
        {"cvtdq2ps",0,0x5B,0,0}, {"cvtps2dq",0x66,0x5B,0,0}, {"cvttps2dq",0xF3,0x5B,0,0}, {"cvtdq2pd",0xF3,0xE6,0,0}, {"cvttpd2dq",0x66,0xE6,0,0},
        {"unpcklps",0,0x14,0,0}, {"unpckhps",0,0x15,0,0}, {"unpcklpd",0x66,0x14,0,0}, {"unpckhpd",0x66,0x15,0,0},
        {"pxor",0x66,0xEF,0,0}, {"por",0x66,0xEB,0,0}, {"pand",0x66,0xDB,0,0}, {"pandn",0x66,0xDF,0,0},
        {"paddb",0x66,0xFC,0,0}, {"paddw",0x66,0xFD,0,0}, {"paddd",0x66,0xFE,0,0}, {"paddq",0x66,0xD4,0,0},
        {"psubb",0x66,0xF8,0,0}, {"psubw",0x66,0xF9,0,0}, {"psubd",0x66,0xFA,0,0}, {"psubq",0x66,0xFB,0,0},
        {"pcmpeqb",0x66,0x74,0,0}, {"pcmpeqw",0x66,0x75,0,0}, {"pcmpeqd",0x66,0x76,0,0},
        {"pcmpgtb",0x66,0x64,0,0}, {"pcmpgtw",0x66,0x65,0,0}, {"pcmpgtd",0x66,0x66,0,0},
        {"punpcklbw",0x66,0x60,0,0}, {"punpcklwd",0x66,0x61,0,0}, {"punpckldq",0x66,0x62,0,0}, {"punpcklqdq",0x66,0x6C,0,0},
        {"punpckhbw",0x66,0x68,0,0}, {"punpckhwd",0x66,0x69,0,0}, {"punpckhdq",0x66,0x6A,0,0}, {"punpckhqdq",0x66,0x6D,0,0},
        {"pminub",0x66,0xDA,0,0}, {"pmaxub",0x66,0xDE,0,0}, {"pmuludq",0x66,0xF4,0,0}, {"pmullw",0x66,0xD5,0,0}, {"pmaddwd",0x66,0xF5,0,0}, {"psadbw",0x66,0xF6,0,0},
        {"packsswb",0x66,0x63,0,0}, {"packuswb",0x66,0x67,0,0}, {"packssdw",0x66,0x6B,0,0}, {"pminsw",0x66,0xEA,0,0}, {"pmaxsw",0x66,0xEE,0,0}, {"pavgb",0x66,0xE0,0,0}, {"pavgw",0x66,0xE3,0,0},
        {"paddsb",0x66,0xEC,0,0}, {"paddsw",0x66,0xED,0,0}, {"paddusb",0x66,0xDC,0,0}, {"paddusw",0x66,0xDD,0,0}, {"psubsb",0x66,0xE8,0,0}, {"psubsw",0x66,0xE9,0,0}, {"psubusb",0x66,0xD8,0,0}, {"psubusw",0x66,0xD9,0,0},
        {"pmulhw",0x66,0xE5,0,0}, {"pmulhuw",0x66,0xE4,0,0}, {"rcpps",0,0x53,0,0}, {"rcpss",0xF3,0x53,0,0}, {"rsqrtps",0,0x52,0,0}, {"rsqrtss",0xF3,0x52,0,0}, {"haddps",0xF2,0x7C,0,0}, {"haddpd",0x66,0x7C,0,0},
        {"pmulld",0x66,0x40,0,SSE_XX38}, {"pminsd",0x66,0x39,0,SSE_XX38}, {"pmaxsd",0x66,0x3D,0,SSE_XX38}, {"pcmpeqq",0x66,0x29,0,SSE_XX38}, {"pcmpgtq",0x66,0x37,0,SSE_XX38}, {"ptest",0x66,0x17,0,SSE_XX38},
        {"pshufb",0x66,0x00,0,SSE_XX38}, {"aesenc",0x66,0xDC,0,SSE_XX38}, {"aesenclast",0x66,0xDD,0,SSE_XX38}, {"aesdec",0x66,0xDE,0,SSE_XX38}, {"aesdeclast",0x66,0xDF,0,SSE_XX38},
        {"pshufd",0x66,0x70,0,SSE_IMM}, {"pshuflw",0xF2,0x70,0,SSE_IMM}, {"pshufhw",0xF3,0x70,0,SSE_IMM}, {"shufps",0,0xC6,0,SSE_IMM}, {"shufpd",0x66,0xC6,0,SSE_IMM},
        {"cmpss",0xF3,0xC2,0,SSE_IMM}, {"cmpsd",0xF2,0xC2,0,SSE_IMM}, {"cmpps",0,0xC2,0,SSE_IMM}, {"cmppd",0x66,0xC2,0,SSE_IMM},
        {"roundss",0x66,0x0A,0,SSE_IMM3A}, {"roundsd",0x66,0x0B,0,SSE_IMM3A}, {"roundps",0x66,0x08,0,SSE_IMM3A}, {"roundpd",0x66,0x09,0,SSE_IMM3A}, {"palignr",0x66,0x0F,0,SSE_IMM3A},
        {"psrlw",0x66,0xD1,0x71,SSE_SHIFT}, {"psrld",0x66,0xD2,0x72,SSE_SHIFT}, {"psrlq",0x66,0xD3,0x73,SSE_SHIFT},
        {"psraw",0x66,0xE1,0x71,SSE_SHIFT}, {"psrad",0x66,0xE2,0x72,SSE_SHIFT},
        {"psllw",0x66,0xF1,0x71,SSE_SHIFT}, {"pslld",0x66,0xF2,0x72,SSE_SHIFT}, {"psllq",0x66,0xF3,0x73,SSE_SHIFT},
        {"psrldq",0x66,0,0x73,SSE_SHIFT}, {"pslldq",0x66,0,0x73,SSE_SHIFT},
        {"cvttss2si",0xF3,0x2C,0,SSE_TO_GPR}, {"cvttsd2si",0xF2,0x2C,0,SSE_TO_GPR}, {"cvtss2si",0xF3,0x2D,0,SSE_TO_GPR}, {"cvtsd2si",0xF2,0x2D,0,SSE_TO_GPR},
        {"cvtsi2ss",0xF3,0x2A,0,SSE_FROM_GPR}, {"cvtsi2sd",0xF2,0x2A,0,SSE_FROM_GPR},
        {"pmovmskb",0x66,0xD7,0,SSE_MASK}, {"movmskps",0,0x50,0,SSE_MASK}, {"movmskpd",0x66,0x50,0,SSE_MASK},
    };
    static const std::unordered_map<std::string_view, const SseOp*> M = [] { std::unordered_map<std::string_view, const SseOp*> m; for (const SseOp& o : T) m[o.name] = &o; return m; }();
    auto it = M.find(mn);
    if (it != M.end()) return it->second;
    if (mn.size() > 6 && (mn.back() == 'l' || mn.back() == 'q')) {   // cvtsi2sdq
        it = M.find(mn.substr(0, mn.size() - 1));
        if (it != M.end() && (it->second->kind == SSE_TO_GPR || it->second->kind == SSE_FROM_GPR)) return it->second;
    }
    return nullptr;
}

static inline bool emit_insn(const AsmStmt& st, const ExprCtx& ctx, MiniAsOut& out);

static inline int emit_more(const AsmStmt& st, const ExprCtx& ctx, MiniAsOut& out) {
    const std::string_view mn = st.mn, ops_sv = st.ops;
    if (ops_sv.empty()) {
        static const struct { const char* name; uint8_t n, b[4]; } Z[] = {
            {"syscall",2,{0x0F,0x05}}, {"std",1,{0xFD}}, {"cld",1,{0xFC}}, {"cltq",2,{0x48,0x98}}, {"cwtl",1,{0x98}}, {"cwtd",2,{0x66,0x99}}, {"cbtw",2,{0x66,0x98}},
            {"endbr64",4,{0xF3,0x0F,0x1E,0xFA}}, {"sahf",1,{0x9E}}, {"lahf",1,{0x9F}}, {"cmpsb",1,{0xA6}}, {"cmpsl",1,{0xA7}}, {"cmpsq",2,{0x48,0xA7}},
            {"scasb",1,{0xAE}}, {"scasl",1,{0xAF}}, {"scasq",2,{0x48,0xAF}}, {"lodsb",1,{0xAC}}, {"lodsl",1,{0xAD}}, {"lodsq",2,{0x48,0xAD}},
            {"stc",1,{0xF9}}, {"clc",1,{0xF8}}, {"cmc",1,{0xF5}},
            {"fld1",2,{0xD9,0xE8}}, {"fldl2t",2,{0xD9,0xE9}}, {"fldl2e",2,{0xD9,0xEA}}, {"fldpi",2,{0xD9,0xEB}}, {"fldlg2",2,{0xD9,0xEC}}, {"fldln2",2,{0xD9,0xED}}, {"fldz",2,{0xD9,0xEE}},
            {"fchs",2,{0xD9,0xE0}}, {"fabs",2,{0xD9,0xE1}}, {"fxam",2,{0xD9,0xE5}}, {"f2xm1",2,{0xD9,0xF0}}, {"fyl2x",2,{0xD9,0xF1}}, {"fptan",2,{0xD9,0xF2}}, {"fpatan",2,{0xD9,0xF3}},
            {"fprem1",2,{0xD9,0xF5}}, {"fdecstp",2,{0xD9,0xF6}}, {"fincstp",2,{0xD9,0xF7}}, {"fprem",2,{0xD9,0xF8}}, {"fyl2xp1",2,{0xD9,0xF9}}, {"fsqrt",2,{0xD9,0xFA}},
            {"frndint",2,{0xD9,0xFC}}, {"fscale",2,{0xD9,0xFD}}, {"fsin",2,{0xD9,0xFE}}, {"fcos",2,{0xD9,0xFF}}, {"fnop",2,{0xD9,0xD0}},
            {"faddp",2,{0xDE,0xC1}}, {"fmulp",2,{0xDE,0xC9}}, {"fsubp",2,{0xDE,0xE1}}, {"fsubrp",2,{0xDE,0xE9}}, {"fdivp",2,{0xDE,0xF1}}, {"fdivrp",2,{0xDE,0xF9}}, {"fxch",2,{0xD9,0xC9}}, {"fcompp",2,{0xDE,0xD9}}, {"fucompp",2,{0xDA,0xE9}}, {"fucom",2,{0xDD,0xE1}}, {"fucomp",2,{0xDD,0xE9}}, {"fcom",2,{0xD8,0xD1}}, {"fcomp",2,{0xD8,0xD9}}, {"ftst",2,{0xD9,0xE4}}};
        for (const auto& z : Z) if (mn == z.name) { for (int i = 0; i < z.n; i++) out.emit8(z.b[i]); return 1; }
        return 0;
    }

    // Prefixes that are written like an instruction
    if (mn == "notrack" || mn == "bnd" || mn == "data16" || mn == "rex64") {
        AsmStmt rest = st;
        const size_t sp = ops_sv.find_first_of(" \t");
        rest.prefixes = 0;
        rest.mn = ops_sv.substr(0, sp);
        rest.ops = sp == std::string_view::npos ? std::string_view() : trim_sv(ops_sv.substr(sp));
        out.emit8(mn == "notrack" ? 0x3E : mn == "bnd" ? 0xF2 : mn == "data16" ? 0x66 : 0x48);
        return emit_insn(rest, ctx, out) ? 1 : -1;
    }

    std::vector<std::string_view> p;
    if (!split_operands(ops_sv, p) || p.empty() || p.size() > 3) return 0;
    AsmOperand op[3];
    const size_t n = p.size();
    auto parse = [&] {
        for (size_t i = 0; i < n; i++) if (!parse_operand(p[i], ctx, false, op[i])) return false;
        for (size_t i = 0; i < n; i++) if (op[i].seg_override) { out.emit8(op[i].seg_override); break; }
        return true;
    };
    auto gpr = [](const AsmOperand& o) { return o.kind == OP_REG && (o.reg.cls == RC_GPR || o.reg.cls == RC_GPR_HI8); };
    auto xmm = [](const AsmOperand& o) { return o.kind == OP_REG && o.reg.cls == RC_XMM; };
    auto mem = [](const AsmOperand& o) { return o.kind == OP_MEM && !o.is_indirect; };
    // [prefix] [rex] 0F op modrm
    auto two = [&](uint8_t pfx, uint8_t esc, uint8_t code, bool w, uint8_t reg, const AsmOperand& rm, int imm) {
        if (pfx) out.emit8(pfx);
        emit_rex_for_rm(out, w ? 8 : 4, reg, rm);
        out.emit8(0x0F);
        if (esc) out.emit8(esc);
        out.emit8(code);
        return emit_modrm_rm(out, reg, rm, imm) ? 1 : -1;
    };

    if (ops_sv.find("%xmm") != std::string_view::npos || mn.substr(0, 3) == "cvt") {
        if ((mn == "movq" || mn == "movd") && n == 2) {
            if (!parse()) return -1;
            const bool to = xmm(op[1]);
            const AsmOperand &x = to ? op[1] : op[0], &o = to ? op[0] : op[1];
            if (!xmm(x)) return -1;
            if (gpr(o)) return o.reg.size < 4 || (mn == "movq" && o.reg.size != 8) ? -1 : two(0x66, 0, to ? 0x6E : 0x7E, o.reg.size == 8, x.reg.num, o, 0);
            if (mn == "movd") return mem(o) ? two(0x66, 0, to ? 0x6E : 0x7E, false, x.reg.num, o, 0) : -1;
            if (!mem(o) && !xmm(o)) return -1;
            return to ? two(0xF3, 0, 0x7E, false, x.reg.num, o, 0) : two(0x66, 0, 0xD6, false, x.reg.num, o, 0);
        }
        const SseOp* s = find_sse(mn);
        if (!s || !parse()) return s ? -1 : 0;
        const AsmOperand &a = op[0], &b = op[1];
        switch (s->kind) {
        case SSE_XX: case SSE_XX38:
            if (n != 2 || (xmm(a) && xmm(b) && mn[0] == 'm' && mn.size() == 6 && (mn[3] == 'l' || mn[3] == 'h') && mn[4] == 'p') || (mem(a) && mn.size() == 7 && mn[0] == 'm' && mn.substr(5) == "ps")) return -1;
            if (s->load || s->kind == SSE_XX38) if (xmm(b) && (xmm(a) || mem(a))) return two(s->pfx, s->kind == SSE_XX38 ? 0x38 : 0, s->load, false, b.reg.num, a, 0);
            return s->store && xmm(a) && mem(b) ? two(s->pfx, 0, s->store, false, a.reg.num, b, 0) : -1;
        case SSE_IMM: case SSE_IMM3A:
            if (n != 3 || a.kind != OP_IMM || a.imm.kind != VK_ABS || !xmm(op[2]) || !(xmm(b) || mem(b))) return -1;
            if (two(s->pfx, s->kind == SSE_IMM3A ? 0x3A : 0, s->load, false, op[2].reg.num, b, 1) < 0) return -1;
            out.emit8((uint8_t)a.imm.val);
            return 1;
        case SSE_SHIFT:
            if (n != 2 || !xmm(b)) return -1;
            if (a.kind != OP_IMM) return s->load && (xmm(a) || mem(a)) ? two(0x66, 0, s->load, false, b.reg.num, a, 0) : -1;
            if (a.imm.kind != VK_ABS) return -1;
            if (two(0x66, 0, s->store, false, (uint8_t)(mn == "psrldq" ? 3 : mn == "pslldq" ? 7 : mn[2] == 'l' ? 2 + 4 : mn[3] == 'a' ? 4 : 2), b, 1) < 0) return -1;
            out.emit8((uint8_t)a.imm.val);
            return 1;
        case SSE_TO_GPR: {
            if (n != 2 || !gpr(b) || b.reg.size < 4 || !(xmm(a) || mem(a)) || (mn != s->name && (b.reg.size == 8) != (mn.back() == 'q'))) return -1;
            return two(s->pfx, 0, s->load, b.reg.size == 8, b.reg.num, a, 0);
        }
        case SSE_FROM_GPR: {
            if (n != 2 || !xmm(b) || !(gpr(a) || mem(a))) return -1;
            const bool sfx = mn.size() == 9;
            if (gpr(a) && (a.reg.size < 4 || (sfx && (a.reg.size == 8) != (mn.back() == 'q')))) return -1;
            return two(s->pfx, 0, s->load, gpr(a) ? a.reg.size == 8 : sfx && mn.back() == 'q', b.reg.num, a, 0);
        }
        case SSE_MASK:
            return n == 2 && xmm(a) && gpr(b) && b.reg.size >= 4 ? two(s->pfx, 0, s->load, false, b.reg.num, a, 0) : -1;
        }
        return -1;
    }

    // Widening moves: movzbl, movslq, and movzx/movsx or movzb, whose sizes come from the registers
    if (n == 2 && mn.size() >= 5 && mn.substr(0, 3) == "mov" && (mn[3] == 'z' || mn[3] == 's') && mn != "movsd" && mn != "movss") {
        auto size_of = [](char c) { return c == 'b' ? 1 : c == 'w' ? 2 : c == 'l' ? 4 : c == 'q' ? 8 : 0; };
        int from = 0, to = 0;
        if (mn[4] != 'x') { from = size_of(mn[4]); if (!from) return 0; }
        if (mn.size() == 6) { to = size_of(mn[5]); if (!to) return 0; }
        if (mn.size() > 6 || !parse() || !gpr(op[1]) || !(gpr(op[0]) || mem(op[0]))) return -1;
        if (!from) from = gpr(op[0]) ? op[0].reg.size : 0;
        if (!to) to = op[1].reg.size;
        if (!from || from >= to || to != op[1].reg.size || (gpr(op[0]) && op[0].reg.size != from)) return -1;
        if (op[0].kind == OP_REG && op[0].reg.cls == RC_GPR_HI8 && (to == 8 || op[1].reg.num >= 8)) return -1;
        if (to == 2) out.emit8(0x66);
        if (from == 4) {
            if (mn[3] == 'z') return -1;
            emit_rex_for_rm(out, 8, op[1].reg.num, op[0]); out.emit8(0x63);
        } else {
            emit_rex_for_rm(out, (uint8_t)to, op[1].reg.num, op[0], from == 1);
            out.emit8(0x0F);
            out.emit8((uint8_t)((mn[3] == 'z' ? 0xB6 : 0xBE) + (from == 2)));
        }
        return emit_modrm_rm(out, op[1].reg.num, op[0]) ? 1 : -1;
    }
    if (n == 2 && mn.size() > 4 && mn.substr(0, 4) == "cmov") {
        int cc = parse_cc_suffix(mn.substr(4));
        if (cc < 0) cc = parse_cc_suffix(mn.substr(4, mn.size() - 5));
        if (cc < 0) return 0;
        if (!parse() || !gpr(op[1]) || op[1].reg.size < 2 || !(gpr(op[0]) || mem(op[0])) || (gpr(op[0]) && op[0].reg.size != op[1].reg.size)) return -1;
        return two(op[1].reg.size == 2 ? 0x66 : 0, 0, (uint8_t)(0x40 + cc), op[1].reg.size == 8, op[1].reg.num, op[0], 0);
    }
    if (n == 1 && mn.size() > 3 && mn.substr(0, 3) == "set") {
        const int cc = parse_cc_suffix(mn.substr(3));
        if (cc < 0) return 0;
        if (!parse() || !((gpr(op[0]) && op[0].reg.size == 1) || mem(op[0]))) return -1;
        emit_rex_for_rm(out, 1, 0, op[0], true);
        out.emit8(0x0F); out.emit8((uint8_t)(0x90 + cc));
        return emit_modrm_rm(out, 0, op[0]) ? 1 : -1;
    }
    uint8_t sz = 0;
    if (n >= 2 && split_mn_size(mn, "imul", sz)) {
        if (!parse() || !gpr(op[n - 1])) return -1;
        const AsmOperand& d = op[n - 1];
        if ((sz && sz != d.reg.size) || d.reg.size < 2) return -1;
        sz = d.reg.size;
        if (op[0].kind != OP_IMM) return n == 2 && (gpr(op[0]) || mem(op[0])) && !(gpr(op[0]) && op[0].reg.size != sz) ? two(sz == 2 ? 0x66 : 0, 0, 0xAF, sz == 8, d.reg.num, op[0], 0) : -1;
        const AsmOperand& r = op[n - 2].kind == OP_IMM ? d : op[1];
        const int64_t v = op[0].imm.val;
        if (!(gpr(r) || mem(r)) || (gpr(r) && r.reg.size != sz) || (sz == 8 && v != (int32_t)v)) return -1;
        const int64_t v2 = sz == 2 ? (int16_t)v : sz == 4 ? (int32_t)v : v;
        const bool b = op[0].imm.kind == VK_ABS && v2 >= -128 && v2 <= 127;
        if (sz == 2) out.emit8(0x66);
        emit_rex_for_rm(out, sz, d.reg.num, r);
        out.emit8(b ? 0x6B : 0x69);
        if (!emit_modrm_rm(out, d.reg.num, r, b ? 1 : sz == 2 ? 2 : 4)) return -1;
        return emit_imm(out, op[0].imm, b ? 1 : sz == 2 ? 2 : 4, sz) ? 1 : -1;
    }
    // Rotations, and shifts by one that do not say so
    int ext = -1;
    static const struct { const char* name; int ext; } SH[] = {{"rol", 0}, {"ror", 1}, {"rcl", 2}, {"rcr", 3}, {"shl", 4}, {"sal", 4}, {"shr", 5}, {"sar", 7}};
    for (const auto& s : SH) if (ext < 0 && split_mn_size(mn, s.name, sz)) ext = s.ext;
    if (ext >= 0 && (n == 1 || (ext < 4 && n == 2))) {
        if (!parse()) return -1;
        const AsmOperand& d = op[n - 1];
        if (!gpr(d) && !mem(d)) return -1;
        if (!sz && gpr(d)) sz = d.reg.size;
        if (!sz) return -1;
        const bool one = n == 1 || (op[0].kind == OP_IMM && op[0].imm.kind == VK_ABS && op[0].imm.val == 1), cl = n == 2 && gpr(op[0]) && op[0].reg.size == 1 && op[0].reg.num == 1;
        if (!one && !cl && !(op[0].kind == OP_IMM && op[0].imm.kind == VK_ABS)) return -1;
        if (sz == 2) out.emit8(0x66);
        emit_rex_for_rm(out, sz, 0, d, sz == 1);
        out.emit8((uint8_t)((one ? 0xD0 : cl ? 0xD2 : 0xC0) + (sz != 1)));
        if (!emit_modrm_rm(out, (uint8_t)ext, d, one || cl ? 0 : 1)) return -1;
        if (!one && !cl) out.emit8((uint8_t)op[0].imm.val);
        return 1;
    }
    if (n == 3 && (split_mn_size(mn, "shld", sz) || split_mn_size(mn, "shrd", sz))) {
        const uint8_t base = mn[2] == 'l' ? 0xA4 : 0xAC;
        if (!parse() || !gpr(op[1]) || op[1].reg.size < 2 || !(gpr(op[2]) || mem(op[2]))) return -1;
        const bool cl = gpr(op[0]) && op[0].reg.size == 1 && op[0].reg.num == 1;
        if (!cl && !(op[0].kind == OP_IMM && op[0].imm.kind == VK_ABS)) return -1;
        sz = op[1].reg.size;
        if (two(sz == 2 ? 0x66 : 0, 0, (uint8_t)(base + cl), sz == 8, op[1].reg.num, op[2], cl ? 0 : 1) < 0) return -1;
        if (!cl) out.emit8((uint8_t)op[0].imm.val);
        return 1;
    }
    if (n == 1 && split_mn_size(mn, "bswap", sz)) {
        if (!parse() || !gpr(op[0]) || op[0].reg.size < 4) return -1;
        out.rex(op[0].reg.size == 8, 0, 0, op[0].reg.num);
        out.emit8(0x0F); out.emit8((uint8_t)(0xC8 + (op[0].reg.num & 7)));
        return 1;
    }
    if (n == 1 && mn == "int") {
        if (!parse() || op[0].kind != OP_IMM || op[0].imm.kind != VK_ABS) return -1;
        out.emit8(0xCD); out.emit8((uint8_t)op[0].imm.val);
        return 1;
    }
    if (n == 1 && mn == "stmxcsr") { if (!parse() || !mem(op[0])) return -1; return two(0, 0, 0xAE, false, 3, op[0], 0); }
    // x87 with one operand
    if (mn[0] == 'f' && n == 1) {
        static const struct { const char* name; uint8_t code, ext; } M[] = {{"fldcw",0xD9,5}, {"fnstenv",0xD9,6}, {"fldenv",0xD9,4}, {"fldt",0xDB,5}, {"fstpt",0xDB,7}, {"fildll",0xDF,5}, {"fildq",0xDF,5},
            {"fistpll",0xDF,7}, {"fistpq",0xDF,7}, {"fsts",0xD9,2}, {"fstl",0xDD,2}, {"filds",0xDF,0}, {"fistps",0xDF,3}, {"faddl",0xDC,0}, {"fadds",0xD8,0}, {"fmuls",0xD8,1}, {"fsubl",0xDC,4}, {"fsubs",0xD8,4}, {"fdivs",0xD8,6},
            {"fsubrl",0xDC,5}, {"fsubrs",0xD8,5}, {"fdivrl",0xDC,7}, {"fdivrs",0xD8,7}, {"fistl",0xDB,2}, {"fists",0xDF,2}, {"fisttpll",0xDD,1}, {"fisttpq",0xDD,1}, {"fisttpl",0xDB,1}, {"fisttps",0xDF,1},
            {"fiaddl",0xDA,0}, {"fimull",0xDA,1}, {"fisubl",0xDA,4}, {"fisubrl",0xDA,5}, {"fidivl",0xDA,6}, {"fidivrl",0xDA,7}, {"fiadds",0xDE,0}, {"fimuls",0xDE,1}, {"fisubs",0xDE,4}, {"fisubrs",0xDE,5}, {"fidivs",0xDE,6}, {"fidivrs",0xDE,7}};
        static const struct { const char* name; uint8_t a, b; } R[] = {{"fld",0xD9,0xC0}, {"fxch",0xD9,0xC8}, {"fst",0xDD,0xD0}, {"fstp",0xDD,0xD8}, {"ffree",0xDD,0xC0}, {"fucomi",0xDB,0xE8}, {"fucomip",0xDF,0xE8}, {"fcomi",0xDB,0xF0}, {"fcomip",0xDF,0xF0}};
        for (const auto& m : M) if (mn == m.name) {
            if (!parse() || !mem(op[0])) return -1;
            emit_rex_for_rm(out, 4, 0, op[0]); out.emit8(m.code);
            return emit_modrm_rm(out, m.ext, op[0]) ? 1 : -1;
        }
        for (const auto& r : R) if (mn == r.name) {
            if (!parse() || op[0].kind != OP_REG || op[0].reg.cls != RC_ST) return -1;
            out.emit8(r.a); out.emit8((uint8_t)(r.b + op[0].reg.num));
            return 1;
        }
        if ((mn == "fnstsw" || mn == "fstsw") && trim_sv(p[0]) == "%ax") { if (mn == "fstsw") out.emit8(0x9B); out.emit8(0xDF); out.emit8(0xE0); return 1; }
        if (mn == "fstcw" || mn == "fstsw") {
            if (!parse() || !mem(op[0])) return -1;
            out.emit8(0x9B);
            emit_rex_for_rm(out, 4, 0, op[0]); out.emit8(mn == "fstcw" ? 0xD9 : 0xDD);
            return emit_modrm_rm(out, 7, op[0]) ? 1 : -1;
        }
    }
    if (mn[0] == 'f' && n <= 2) {
        static const struct { const char* name; uint8_t base; } A[] = {{"fadd",0xC0}, {"fmul",0xC8}, {"fcom",0xD0}, {"fcomp",0xD8}, {"fsub",0xE0}, {"fsubr",0xE8}, {"fdiv",0xF0}, {"fdivr",0xF8}};
        static const struct { const char* name; uint8_t a, b; } C[] = {{"fucomi",0xDB,0xE8}, {"fucomip",0xDF,0xE8}, {"fcomi",0xDB,0xF0}, {"fcomip",0xDF,0xF0}, {"fcmovb",0xDA,0xC0}, {"fcmove",0xDA,0xC8}, {"fcmovbe",0xDA,0xD0},
            {"fcmovu",0xDA,0xD8}, {"fcmovnb",0xDB,0xC0}, {"fcmovne",0xDB,0xC8}, {"fcmovnbe",0xDB,0xD0}, {"fcmovnu",0xDB,0xD8}};
        for (size_t i = 0; i < n; i++) if (trim_sv(p[i]).substr(0, 3) != "%st") return 0;
        if (!parse()) return -1;
        const uint8_t from = op[0].reg.num, to = n == 2 ? op[1].reg.num : 0;
        for (const auto& c : C) if (n == 2 && mn == c.name) { if (to) return -1; out.emit8(c.a); out.emit8((uint8_t)(c.b + from)); return 1; }
        for (const auto& a : A) {
            if (mn == a.name) {
                if ((from && to) || (n == 2 && (a.base == 0xD0 || a.base == 0xD8))) return -1;
                out.emit8(to ? 0xDC : 0xD8); out.emit8((uint8_t)(a.base + (to ? to : from)));   // DC E0 is the fsub of AT&T syntax, though not Intel's
                return 1;
            }
            if (n == 1 && mn.size() == strlen(a.name) + 1 && mn.back() == 'p' && mn.substr(0, mn.size() - 1) == a.name && a.base != 0xD0 && a.base != 0xD8) {
                out.emit8(0xDE); out.emit8((uint8_t)(a.base + from));
                return 1;
            }
        }
    }
    return 0;
}

static inline bool emit_insn(const AsmStmt& st, const ExprCtx& ctx, MiniAsOut& out) {
    std::string_view mn = st.mn;
    std::string_view ops_sv = st.ops;

    // Linux macro invocation: `extable_type_reg reg=%reg, type=<expr>`
    if (mn == "extable_type_reg") {
        std::vector<std::string_view> parts;
        if (!split_operands(ops_sv, parts) || parts.size() != 2) return false;
        int regnr = -1;
        int64_t type_v = 0;
        bool got_r = false, got_t = false;
        for (auto p : parts) {
            auto eq = p.find('=');
            if (eq == std::string_view::npos) return false;
            auto k = trim_sv(p.substr(0, eq));
            auto v = trim_sv(p.substr(eq + 1));
            if (k == "reg") {
                RegInfo ri = parse_reg(v);
                if (ri.cls != RC_GPR || (ri.size != 4 && ri.size != 8)) return false;
                regnr = ri.num;
                got_r = true;
            } else if (k == "type") {
                AsmVal tv;
                if (!eval_expr(v, ctx, tv) || tv.kind != VK_ABS) return false;
                type_v = tv.val;
                got_t = true;
            } else return false;
        }
        if (!got_r || !got_t) return false;
        out.emit32((uint32_t)(int32_t)(type_v + ((int64_t)regnr << 8)));
        return true;
    }

    // Emit explicit lock / rep / repne prefixes (for 16-bit string ops, GNU as places 0x66 before 0xF3)
    bool is_str16 = (ops_sv.empty() && (mn == "movsw" || mn == "stosw" || mn == "insw" || mn == "outsw"));
    if (is_str16) out.emit8(0x66);
    if (st.prefixes & 1) out.emit8(0xF0);
    if (st.prefixes & 2) out.emit8(0xF3);
    if (st.prefixes & 4) out.emit8(0xF2);
    if (const int r = emit_more(st, ctx, out)) return r > 0;

    // --------------------------------------------------------
    // 1. Zero-operand instructions
    // --------------------------------------------------------
    if (ops_sv.empty()) {
        if (mn == "nop")    { out.emit8(0x90); return true; }
        if (mn == "pause")  { out.emit8(0xF3); out.emit8(0x90); return true; }
        if (mn == "sti")    { out.emit8(0xFB); return true; }
        if (mn == "cli")    { out.emit8(0xFA); return true; }
        if (mn == "hlt")    { out.emit8(0xF4); return true; }
        if (mn == "int3")   { out.emit8(0xCC); return true; }
        if (mn == "ret" || mn == "retq") { out.emit8(0xC3); return true; }
        if (mn == "leave")  { out.emit8(0xC9); return true; }
        if (mn == "pushf" || mn == "pushfq") { out.emit8(0x9C); return true; }
        if (mn == "popf"  || mn == "popfq")  { out.emit8(0x9D); return true; }
        if (mn == "iretq")  { out.emit8(0x48); out.emit8(0xCF); return true; }
        if (mn == "cqto")   { out.emit8(0x48); out.emit8(0x99); return true; }
        if (mn == "cltd")   { out.emit8(0x99); return true; }
        if (mn == "fwait")  { out.emit8(0x9B); return true; }
        if (mn == "fninit") { out.emit8(0xDB); out.emit8(0xE3); return true; }
        if (mn == "fnclex") { out.emit8(0xDB); out.emit8(0xE2); return true; }
        if (mn == "emms")   { out.emit8(0x0F); out.emit8(0x77); return true; }
        if (mn == "ud2")    { out.emit8(0x0F); out.emit8(0x0B); return true; }
        if (mn == "wbinvd") { out.emit8(0x0F); out.emit8(0x09); return true; }
        if (mn == "wrmsr")  { out.emit8(0x0F); out.emit8(0x30); return true; }
        if (mn == "rdtsc")  { out.emit8(0x0F); out.emit8(0x31); return true; }
        if (mn == "rdmsr")  { out.emit8(0x0F); out.emit8(0x32); return true; }
        if (mn == "rdpmc")  { out.emit8(0x0F); out.emit8(0x33); return true; }
        if (mn == "cpuid")  { out.emit8(0x0F); out.emit8(0xA2); return true; }
        if (mn == "lfence") { out.emit8(0x0F); out.emit8(0xAE); out.emit8(0xE8); return true; }
        if (mn == "mfence") { out.emit8(0x0F); out.emit8(0xAE); out.emit8(0xF0); return true; }
        if (mn == "sfence") { out.emit8(0x0F); out.emit8(0xAE); out.emit8(0xF8); return true; }
        if (mn == "clac")   { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xCA); return true; }
        if (mn == "stac")   { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xCB); return true; }
        if (mn == "xgetbv") { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xD0); return true; }
        if (mn == "xsetbv") { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xD1); return true; }
        if (mn == "swapgs") { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xF8); return true; }
        if (mn == "rdtscp") { out.emit8(0x0F); out.emit8(0x01); out.emit8(0xF9); return true; }
        // String / IO string instructions
        if (mn == "movsb")  { out.emit8(0xA4); return true; }
        if (mn == "movsw")  { out.emit8(0xA5); return true; }
        if (mn == "movsl")  { out.emit8(0xA5); return true; }
        if (mn == "movsq")  { out.emit8(0x48); out.emit8(0xA5); return true; }
        if (mn == "stosb")  { out.emit8(0xAA); return true; }
        if (mn == "stosw")  { out.emit8(0xAB); return true; }
        if (mn == "stosl")  { out.emit8(0xAB); return true; }
        if (mn == "stosq")  { out.emit8(0x48); out.emit8(0xAB); return true; }
        if (mn == "insb")   { out.emit8(0x6C); return true; }
        if (mn == "insw")   { out.emit8(0x6D); return true; }
        if (mn == "insl")   { out.emit8(0x6D); return true; }
        if (mn == "outsb")  { out.emit8(0x6E); return true; }
        if (mn == "outsw")  { out.emit8(0x6F); return true; }
        if (mn == "outsl")  { out.emit8(0x6F); return true; }
        return false;
    }

    // Split operands
    std::vector<std::string_view> op_svs;
    if (!split_operands(ops_sv, op_svs) || op_svs.empty() || op_svs.size() > 3) return false;

    bool is_br = (mn == "jmp" || mn == "jmpq" || mn == "call" || mn == "callq" ||
                  (mn.size() >= 2 && mn[0] == 'j' && parse_cc_suffix(mn.substr(1)) >= 0));

    AsmOperand op[3];
    for (size_t i = 0; i < op_svs.size(); i++) {
        if (!parse_operand(op_svs[i], ctx, is_br && op_svs.size() == 1, op[i])) return false;
    }
    // Emit segment override prefix if any memory operand has one
    for (size_t i = 0; i < op_svs.size(); i++) {
        if (op[i].seg_override) { out.emit8(op[i].seg_override); break; }
    }

    // --------------------------------------------------------
    // 2. Branches & Calls (jmp, jcc, call)
    // --------------------------------------------------------
    if (is_br && op_svs.size() == 1) {
        if (op[0].is_indirect) {
            if (mn == "call" || mn == "callq") {
                if (op[0].kind == OP_REG && op[0].reg.cls == RC_GPR && op[0].reg.size == 8) {
                    out.rex(false, 0, 0, op[0].reg.num); out.emit8(0xFF); out.modrm(3, 2, op[0].reg.num); return true;
                }
                if (op[0].kind == OP_MEM) {
                    emit_rex_for_rm(out, 4, 0, op[0]); out.emit8(0xFF); return emit_modrm_rm(out, 2, op[0]);
                }
            }
            if (mn == "jmp" || mn == "jmpq") {
                if (op[0].kind == OP_REG && op[0].reg.cls == RC_GPR && op[0].reg.size == 8) {
                    out.rex(false, 0, 0, op[0].reg.num); out.emit8(0xFF); out.modrm(3, 4, op[0].reg.num); return true;
                }
                if (op[0].kind == OP_MEM) {
                    emit_rex_for_rm(out, 4, 0, op[0]); out.emit8(0xFF); return emit_modrm_rm(out, 4, op[0]);
                }
            }
            return false;
        }
        if (op[0].kind != OP_BRANCH || op[0].imm.how > HOW_PLT) return false;
        uint32_t rtype = R_X86_64_PC32;
        if (ctx.file) {
            AsmVal& t = op[0].imm;
            // A jump, unlike a call, goes straight to a global name of this file, as GNU as has it.
            if (mn[0] == 'j' && t.kind == VK_SYM_OFF && !t.how && t.sec_idx == out.cur_sec && ctx.file->strong.count(std::string(t.sym))) { t.kind = VK_SEC_OFF; t.val += t.def_off; }
            if (mn[0] == 'j' && !(*ctx.file->is_long)[ctx.cur_stmt] && (t.unresolved || (t.kind == VK_SEC_OFF && t.sec_idx == out.cur_sec))) {
                // The target is where the pass before saw it, so it is measured from where that pass saw the jump.
                const uint32_t was = (*ctx.file->jump_at)[ctx.cur_stmt];
                (*ctx.file->jump_at)[ctx.cur_stmt] = out.pos();
                const int64_t rel = t.unresolved ? 0 : t.val - (int64_t)(out.pos() + 2), old = t.unresolved || !ctx.has_labels ? 0 : t.val - (int64_t)(was + 2);
                if (old >= -128 && old <= 127) {
                    if (rel != (int8_t)rel) ctx.file->grown = true;   // things still move
                    out.emit8(mn == "jmp" || mn == "jmpq" ? 0xEB : (uint8_t)(0x70 + parse_cc_suffix(mn.substr(1))));
                    out.emit8((uint8_t)(int8_t)rel);
                    return true;
                }
                (*ctx.file->is_long)[ctx.cur_stmt] = 1;
                ctx.file->grown = true;
            }
            rtype = R_X86_64_PLT32;
        }
        if (mn == "call" || mn == "callq") {
            out.emit8(0xE8);
            rtype = R_X86_64_PLT32;
        } else if (mn == "jmp" || mn == "jmpq") {
            out.emit8(0xE9);
        } else {
            int cc = parse_cc_suffix(mn.substr(1));
            if (cc < 0) return false;
            out.emit8(0x0F);
            out.emit8((uint8_t)(0x80 + cc));
        }
        uint32_t roff = out.pos();
        const AsmVal& v = op[0].imm;
        if (v.unresolved) {
            out.emit32(0);
            return true;
        }
        if (v.kind == VK_SEC_OFF) {
            if (v.sec_idx == out.cur_sec) {
                int64_t rel = v.val - (int64_t)(roff + 4);
                out.emit32((uint32_t)(int32_t)rel);
            } else {
                out.add_reloc_sec(roff, v.sec_idx, R_X86_64_PC32, v.val - 4);
                out.emit32(0);
            }
            return true;
        }
        if (v.kind == VK_CLBL_OFF) {
            out.add_clbl_fixup(roff, v.sym, v.val - 4, R_X86_64_PC32);
            out.emit32(0);
            return true;
        }
        if (v.kind == VK_SYM_OFF) {
            out.add_reloc_sym(roff, v.sym, rtype, v.val - 4);
            out.emit32(0);
            return true;
        }
        return false;
    }

    // --------------------------------------------------------
    // 3. Single-operand instructions
    // --------------------------------------------------------
    if (op_svs.size() == 1) {
        const AsmOperand& a = op[0];
        // push / pop
        if (mn == "push" || mn == "pushq" || (mn == "pushw" && a.kind == OP_REG && a.reg.size == 2)) {
            if (a.kind == OP_REG && a.reg.cls == RC_GPR && (a.reg.size == 8 || (a.reg.size == 2 && mn.back() != 'q'))) {
                if (a.reg.size == 2) out.emit8(0x66);
                if (a.reg.num >= 8) out.emit8(0x41);
                out.emit8((uint8_t)(0x50 + (a.reg.num & 7)));
                return true;
            }
            if (a.kind == OP_MEM) {
                emit_rex_for_rm(out, 4, 0, a); out.emit8(0xFF); return emit_modrm_rm(out, 6, a);
            }
            if (a.kind == OP_IMM) {
                if (a.imm.kind == VK_ABS && !a.imm.unresolved && a.imm.val >= -128 && a.imm.val <= 127) {
                    out.emit8(0x6A); out.emit8((uint8_t)(int8_t)a.imm.val); return true;
                }
                if (a.imm.kind == VK_ABS && a.imm.val != (int32_t)a.imm.val) return false;
                out.emit8(0x68);
                uint32_t roff = out.pos();
                if (a.imm.unresolved) { out.emit32(0); return true; }
                if (a.imm.kind == VK_ABS) { out.emit32((uint32_t)(int32_t)a.imm.val); return true; }
                if (a.imm.kind == VK_SEC_OFF) { out.add_reloc_sec(roff, a.imm.sec_idx, R_X86_64_32S, a.imm.val); out.emit32(0); return true; }
                if (a.imm.kind == VK_SYM_OFF) { out.add_reloc_sym(roff, a.imm.sym, R_X86_64_32S, a.imm.val); out.emit32(0); return true; }
                return false;
            }
            return false;
        }
        if (mn == "pop" || mn == "popq" || (mn == "popw" && a.kind == OP_REG && a.reg.size == 2)) {
            if (a.kind == OP_REG && a.reg.cls == RC_GPR && (a.reg.size == 8 || (a.reg.size == 2 && mn.back() != 'q'))) {
                if (a.reg.size == 2) out.emit8(0x66);
                if (a.reg.num >= 8) out.emit8(0x41);
                out.emit8((uint8_t)(0x58 + (a.reg.num & 7)));
                return true;
            }
            if (a.kind == OP_MEM) {
                emit_rex_for_rm(out, 4, 0, a); out.emit8(0x8F); return emit_modrm_rm(out, 0, a);
            }
            return false;
        }

        // inc / dec
        uint8_t sz = 0;
        if (split_mn_size(mn, "inc", sz) || split_mn_size(mn, "dec", sz)) {
            uint8_t ext = (mn[0] == 'i') ? 0 : 1;
            if (sz == 0 && a.kind == OP_REG) sz = a.reg.size;
            if (sz == 0) return false;
            if (sz == 2) out.emit8(0x66);
            emit_rex_for_rm(out, sz, 0, a, sz == 1);
            out.emit8(sz == 1 ? 0xFE : 0xFF);
            return emit_modrm_rm(out, ext, a);
        }
        // not / neg / mul / imul / div / idiv
        int u_ext = -1;
        if (split_mn_size(mn, "not", sz)) u_ext = 2;
        else if (split_mn_size(mn, "neg", sz)) u_ext = 3;
        else if (split_mn_size(mn, "mul", sz)) u_ext = 4;
        else if (split_mn_size(mn, "imul", sz)) u_ext = 5;
        else if (split_mn_size(mn, "div", sz)) u_ext = 6;
        else if (split_mn_size(mn, "idiv", sz)) u_ext = 7;
        if (u_ext >= 0) {
            if (sz == 0 && a.kind == OP_REG) sz = a.reg.size;
            if (sz == 0) return false;
            if (sz == 2) out.emit8(0x66);
            emit_rex_for_rm(out, sz, 0, a, sz == 1);
            out.emit8(sz == 1 ? 0xF6 : 0xF7);
            return emit_modrm_rm(out, (uint8_t)u_ext, a);
        }

        // cmpxchg16b mem
        if (mn == "cmpxchg16b" && a.kind == OP_MEM) {
            emit_rex_for_rm(out, 8, 0, a);
            out.emit8(0x0F); out.emit8(0xC7);
            return emit_modrm_rm(out, 1, a);
        }
        // System descriptor / TLB / cache / prefetch
        if (mn == "sgdt" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x01); return emit_modrm_rm(out, 0, a); }
        if (mn == "sidt" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x01); return emit_modrm_rm(out, 1, a); }
        if (mn == "lgdt" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x01); return emit_modrm_rm(out, 2, a); }
        if (mn == "lidt" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x01); return emit_modrm_rm(out, 3, a); }
        if (mn == "invlpg" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x01); return emit_modrm_rm(out, 7, a); }
        if (mn == "clflush" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 7, a); }
        if (mn == "fxsave"   && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 0, a); }
        if (mn == "fxsaveq"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 8, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 0, a); }
        if (mn == "fxrstor"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 1, a); }
        if (mn == "fxrstorq" && a.kind == OP_MEM) { emit_rex_for_rm(out, 8, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 1, a); }
        if (mn == "ldmxcsr"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0xAE); return emit_modrm_rm(out, 2, a); }
        if (mn == "fnstcw"   && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xD9); return emit_modrm_rm(out, 7, a); }
        if (mn == "fnstsw"   && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDD); return emit_modrm_rm(out, 7, a); }
        if (mn == "prefetchnta" && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x18); return emit_modrm_rm(out, 0, a); }
        if (mn == "prefetcht0"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x18); return emit_modrm_rm(out, 1, a); }
        if (mn == "prefetcht1"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x18); return emit_modrm_rm(out, 2, a); }
        if (mn == "prefetcht2"  && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x18); return emit_modrm_rm(out, 3, a); }
        if (mn == "prefetchw"   && a.kind == OP_MEM) { emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x0D); return emit_modrm_rm(out, 1, a); }

        if (mn == "lldt" && (a.kind == OP_REG || a.kind == OP_MEM)) {
            emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x00); return emit_modrm_rm(out, 2, a);
        }
        if (mn == "ltr" && (a.kind == OP_REG || a.kind == OP_MEM)) {
            emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x00); return emit_modrm_rm(out, 3, a);
        }
        if (mn == "verw" && (a.kind == OP_REG || a.kind == OP_MEM)) {
            emit_rex_for_rm(out, 4, 0, a); out.emit8(0x0F); out.emit8(0x00); return emit_modrm_rm(out, 5, a);
        }
        if ((mn == "sldt" || mn == "str") && (a.kind == OP_REG || a.kind == OP_MEM)) {
            uint8_t ext = (mn == "sldt") ? 0 : 1;
            if (a.kind == OP_REG && a.reg.size == 2) out.emit8(0x66);
            emit_rex_for_rm(out, 4, 0, a);
            out.emit8(0x0F); out.emit8(0x00);
            return emit_modrm_rm(out, ext, a);
        }
        // rdfsbase / rdgsbase / wrfsbase / wrgsbase
        if ((mn == "rdfsbase" || mn == "rdgsbase" || mn == "wrfsbase" || mn == "wrgsbase") &&
            a.kind == OP_REG && a.reg.cls == RC_GPR && (a.reg.size == 4 || a.reg.size == 8)) {
            uint8_t ext = (mn == "rdfsbase") ? 0 : (mn == "rdgsbase") ? 1 : (mn == "wrfsbase") ? 2 : 3;
            out.emit8(0xF3);
            out.rex(a.reg.size == 8, 0, 0, a.reg.num);
            out.emit8(0x0F); out.emit8(0xAE);
            out.modrm(3, ext, a.reg.num);
            return true;
        }
        // rdrand / rdseed
        if ((mn == "rdrand" || mn == "rdseed") && a.kind == OP_REG && a.reg.cls == RC_GPR && a.reg.size >= 2) {
            uint8_t ext = (mn == "rdrand") ? 6 : 7;
            if (a.reg.size == 2) out.emit8(0x66);
            out.rex(a.reg.size == 8, 0, 0, a.reg.num);
            out.emit8(0x0F); out.emit8(0xC7);
            out.modrm(3, ext, a.reg.num);
            return true;
        }
        // ljmpl *mem (far indirect jump: FF /5)
        if ((mn == "ljmp" || mn == "ljmpl") && a.is_indirect && a.kind == OP_MEM) {
            emit_rex_for_rm(out, 4, 0, a);
            out.emit8(0xFF);
            return emit_modrm_rm(out, 5, a);
        }
        // tpause %r32 (WAITPKG: 66 [REX] 0F AE /6)
        if (mn == "tpause" && a.kind == OP_REG && a.reg.cls == RC_GPR && a.reg.size == 4) {
            out.emit8(0x66);
            out.rex(false, 0, 0, a.reg.num);
            out.emit8(0x0F); out.emit8(0xAE);
            out.modrm(3, 6, a.reg.num);
            return true;
        }
        // x87 memory ops: fildl (DB /0), fistpl (DB /3), fldl (DD /0), fstpl (DD /3),
        //                 fdivl (DC /6), fmull (DC /1), flds (D9 /0), fstps (D9 /3)
        if (a.kind == OP_MEM && !a.is_indirect) {
            if (mn == "fildl")  { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDB); return emit_modrm_rm(out, 0, a); }
            if (mn == "fistpl") { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDB); return emit_modrm_rm(out, 3, a); }
            if (mn == "fldl")   { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDD); return emit_modrm_rm(out, 0, a); }
            if (mn == "fstpl")  { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDD); return emit_modrm_rm(out, 3, a); }
            if (mn == "fmull")  { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDC); return emit_modrm_rm(out, 1, a); }
            if (mn == "fdivl")  { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xDC); return emit_modrm_rm(out, 6, a); }
            if (mn == "flds")   { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xD9); return emit_modrm_rm(out, 0, a); }
            if (mn == "fstps")  { emit_rex_for_rm(out, 4, 0, a); out.emit8(0xD9); return emit_modrm_rm(out, 3, a); }
        }
        return false;
    }

    // --------------------------------------------------------
    // 4. Two-operand instructions (AT&T: op[0]=src, op[1]=dst)
    // --------------------------------------------------------
    if (op_svs.size() == 2) {
        const AsmOperand& src = op[0];
        const AsmOperand& dst = op[1];
        if (has_hi8_conflict(src, dst)) return false;

        // MOV family (including CR, DR, SEG, movabs, normal GPR/MEM/IMM)
        uint8_t sz = 0;
        if (split_mn_size(mn, "movabs", sz)) {
            const bool load = src.kind == OP_MEM;
            const AsmOperand &r = load ? dst : src, &m = load ? src : dst;
            if (src.kind != OP_IMM) {
                if (r.kind != OP_REG || r.reg.cls != RC_GPR || r.reg.num != 0 || m.kind != OP_MEM || !m.is_abs_mem || m.imm.how || (sz && sz != r.reg.size)) return false;
                if (r.reg.size == 2) out.emit8(0x66);
                if (r.reg.size == 8) out.emit8(0x48);
                out.emit8((uint8_t)((load ? 0xA0 : 0xA2) + (r.reg.size != 1)));
                return emit_imm(out, m.imm, 8, 8);
            }
            if (dst.kind != OP_REG || dst.reg.size != 8 || (sz && sz != 8)) return false;
        }
        if (mn == "movabs" || mn == "movabsq" || split_mn_size(mn, "mov", sz)) {
            if (mn == "movabs" || mn == "movabsq") sz = 8;
            // Control / Debug registers
            if (src.kind == OP_REG && src.reg.cls == RC_GPR && dst.kind == OP_REG && dst.reg.cls == RC_CR) {
                out.rex(false, dst.reg.num, 0, src.reg.num); out.emit8(0x0F); out.emit8(0x22); out.modrm(3, dst.reg.num, src.reg.num); return true;
            }
            if (src.kind == OP_REG && src.reg.cls == RC_CR && dst.kind == OP_REG && dst.reg.cls == RC_GPR) {
                out.rex(false, src.reg.num, 0, dst.reg.num); out.emit8(0x0F); out.emit8(0x20); out.modrm(3, src.reg.num, dst.reg.num); return true;
            }
            if (src.kind == OP_REG && src.reg.cls == RC_GPR && dst.kind == OP_REG && dst.reg.cls == RC_DR) {
                out.rex(false, dst.reg.num, 0, src.reg.num); out.emit8(0x0F); out.emit8(0x23); out.modrm(3, dst.reg.num, src.reg.num); return true;
            }
            if (src.kind == OP_REG && src.reg.cls == RC_DR && dst.kind == OP_REG && dst.reg.cls == RC_GPR) {
                out.rex(false, src.reg.num, 0, dst.reg.num); out.emit8(0x0F); out.emit8(0x21); out.modrm(3, src.reg.num, dst.reg.num); return true;
            }
            // Segment registers: `mov %r, %seg` (8E) and `mov %seg, %r` (8C)
            if (dst.kind == OP_REG && dst.reg.cls == RC_SEG && (src.kind == OP_REG || src.kind == OP_MEM)) {
                emit_rex_for_rm(out, 4, 0, src);
                out.emit8(0x8E);
                return emit_modrm_rm(out, dst.reg.num, src);
            }
            if (src.kind == OP_REG && src.reg.cls == RC_SEG && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                uint8_t dsz = sz ? sz : (dst.kind == OP_REG ? dst.reg.size : 2);
                if (dsz == 2 && dst.kind == OP_REG) out.emit8(0x66);
                emit_rex_for_rm(out, dsz == 8 ? 8 : 4, 0, dst);
                out.emit8(0x8C);
                return emit_modrm_rm(out, src.reg.num, dst);
            }
            // Infer size from GPR operand(s)
            if (sz == 0) {
                if (src.kind == OP_REG) sz = src.reg.size;
                else if (dst.kind == OP_REG) sz = dst.reg.size;
            }
            if (sz == 0) return false;
            // mov reg, r/m
            if (src.kind == OP_REG && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, src.reg.num, dst, sz == 1, src.reg.cls == RC_GPR);
                out.emit8(sz == 1 ? 0x88 : 0x89);
                return emit_modrm_rm(out, src.reg.num, dst);
            }
            // mov mem, reg
            if (src.kind == OP_MEM && dst.kind == OP_REG) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, dst.reg.num, src, sz == 1, dst.reg.cls == RC_GPR);
                out.emit8(sz == 1 ? 0x8A : 0x8B);
                return emit_modrm_rm(out, dst.reg.num, src);
            }
            // mov imm, reg / mem
            if (src.kind == OP_IMM && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (dst.kind == OP_REG && sz == 8 &&
                    (mn == "movabs" || mn == "movabsq" ||
                     (src.imm.kind == VK_ABS && (src.imm.val > 2147483647LL || src.imm.val < -2147483648LL))))
                {
                    out.rex(true, 0, 0, dst.reg.num);
                    out.emit8((uint8_t)(0xB8 + (dst.reg.num & 7)));
                    return emit_imm(out, src.imm, 8, 8);
                }
                if (sz == 8 && src.imm.kind == VK_ABS && src.imm.val != (int32_t)src.imm.val) return false;
                if (dst.kind == OP_REG && sz <= 4) {
                    if (sz == 2) out.emit8(0x66);
                    out.rex(false, 0, 0, dst.reg.num, sz == 1 && dst.reg.cls == RC_GPR && dst.reg.num >= 4);
                    out.emit8((uint8_t)((sz == 1 ? 0xB0 : 0xB8) + (dst.reg.num & 7)));
                    return emit_imm(out, src.imm, sz, sz);
                }
                int imm_sz = (sz == 8) ? 4 : sz;
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst, sz == 1);
                out.emit8(sz == 1 ? 0xC6 : 0xC7);
                if (!emit_modrm_rm(out, 0, dst, imm_sz)) return false;
                return emit_imm(out, src.imm, imm_sz, sz);
            }
            return false;
        }

        // movnti reg, mem
        if ((mn == "movnti" || mn == "movntil" || mn == "movntiq") && src.kind == OP_REG && dst.kind == OP_MEM) {
            uint8_t nsz = (mn == "movntil") ? 4 : (mn == "movntiq") ? 8 : src.reg.size;
            if (nsz != 4 && nsz != 8) return false;
            emit_rex_for_rm(out, nsz, src.reg.num, dst);
            out.emit8(0x0F); out.emit8(0xC3);
            return emit_modrm_rm(out, src.reg.num, dst);
        }

        // LEA mem, reg
        if ((mn == "lea" || mn == "leaq" || mn == "leal" || mn == "leaw") && src.kind == OP_MEM && dst.kind == OP_REG) {
            uint8_t lsz = (mn == "leal") ? 4 : (mn == "leaq") ? 8 : (mn == "leaw") ? 2 : dst.reg.size;
            if (lsz < 2) return false;
            if (lsz == 2) out.emit8(0x66);
            emit_rex_for_rm(out, lsz, dst.reg.num, src);
            out.emit8(0x8D);
            return emit_modrm_rm(out, dst.reg.num, src);
        }

        // Standard 8-group ALU: add(0), or(1), adc(2), sbb(3), and(4), sub(5), xor(6), cmp(7)
        int alu_grp = -1;
        if (split_mn_size(mn, "add", sz)) alu_grp = 0;
        else if (split_mn_size(mn, "or", sz)) alu_grp = 1;
        else if (split_mn_size(mn, "adc", sz)) alu_grp = 2;
        else if (split_mn_size(mn, "sbb", sz)) alu_grp = 3;
        else if (split_mn_size(mn, "and", sz)) alu_grp = 4;
        else if (split_mn_size(mn, "sub", sz)) alu_grp = 5;
        else if (split_mn_size(mn, "xor", sz)) alu_grp = 6;
        else if (split_mn_size(mn, "cmp", sz)) alu_grp = 7;
        if (alu_grp >= 0) {
            if (sz == 0) {
                if (src.kind == OP_REG) sz = src.reg.size;
                else if (dst.kind == OP_REG) sz = dst.reg.size;
            }
            if (sz == 0) return false;
            if (src.kind == OP_REG && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, src.reg.num, dst, sz == 1, src.reg.cls == RC_GPR);
                out.emit8((uint8_t)((alu_grp << 3) | (sz == 1 ? 0x00 : 0x01)));
                return emit_modrm_rm(out, src.reg.num, dst);
            }
            if (src.kind == OP_MEM && dst.kind == OP_REG) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, dst.reg.num, src, sz == 1, dst.reg.cls == RC_GPR);
                out.emit8((uint8_t)((alu_grp << 3) | (sz == 1 ? 0x02 : 0x03)));
                return emit_modrm_rm(out, dst.reg.num, src);
            }
            if (src.kind == OP_IMM && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (src.imm.kind != VK_ABS) {
                    if (sz == 2) out.emit8(0x66);
                    emit_rex_for_rm(out, sz, 0, dst, sz == 1);
                    const int isz = sz == 8 ? 4 : sz;
                    if (dst.kind == OP_REG && dst.reg.num == 0 && dst.reg.cls == RC_GPR) out.emit8((uint8_t)((alu_grp << 3) | (sz == 1 ? 0x04 : 0x05)));
                    else { out.emit8(sz == 1 ? 0x80 : 0x81); if (!emit_modrm_rm(out, (uint8_t)alu_grp, dst, isz)) return false; }
                    return emit_imm(out, src.imm, isz, sz);
                }
                int64_t v = src.imm.val;
                if (sz == 8 && v != (int32_t)v) return false;   // there is no 64-bit form
                if (sz == 4) v = (int32_t)v;
                else if (sz == 2) v = (int16_t)v;
                if (sz == 1) {
                    emit_rex_for_rm(out, 1, 0, dst, true);
                    if (dst.kind == OP_REG && dst.reg.num == 0 && dst.reg.cls == RC_GPR) {
                        out.emit8((uint8_t)((alu_grp << 3) | 0x04));
                        out.emit8((uint8_t)v);
                        return true;
                    }
                    out.emit8(0x80);
                    if (!emit_modrm_rm(out, (uint8_t)alu_grp, dst, 1)) return false;
                    out.emit8((uint8_t)v);
                    return true;
                }
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst);
                if (v >= -128 && v <= 127) {
                    out.emit8(0x83);
                    if (!emit_modrm_rm(out, (uint8_t)alu_grp, dst, 1)) return false;
                    out.emit8((uint8_t)(int8_t)v);
                    return true;
                }
                int imm_sz = (sz == 2) ? 2 : 4;
                if (dst.kind == OP_REG && dst.reg.num == 0) {
                    out.emit8((uint8_t)((alu_grp << 3) | 0x05));
                    if (imm_sz == 2) out.emit16((uint16_t)v); else out.emit32((uint32_t)v);
                    return true;
                }
                out.emit8(0x81);
                if (!emit_modrm_rm(out, (uint8_t)alu_grp, dst, imm_sz)) return false;
                if (imm_sz == 2) out.emit16((uint16_t)v); else out.emit32((uint32_t)v);
                return true;
            }
            return false;
        }

        // TEST
        if (split_mn_size(mn, "test", sz)) {
            if (sz == 0) {
                if (src.kind == OP_REG) sz = src.reg.size;
                else if (dst.kind == OP_REG) sz = dst.reg.size;
            }
            if (sz == 0) return false;
            if (src.kind == OP_MEM && dst.kind == OP_REG) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, dst.reg.num, src, sz == 1, dst.reg.cls == RC_GPR);
                out.emit8(sz == 1 ? 0x84 : 0x85);
                return emit_modrm_rm(out, dst.reg.num, src);
            }
            if (src.kind == OP_REG && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, src.reg.num, dst, sz == 1, src.reg.cls == RC_GPR);
                out.emit8(sz == 1 ? 0x84 : 0x85);
                return emit_modrm_rm(out, src.reg.num, dst);
            }
            if (src.kind == OP_IMM && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
                if (src.imm.kind == VK_ABS && sz == 8 && src.imm.val != (int32_t)src.imm.val) return false;
                int imm_sz = (sz == 8) ? 4 : sz;
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst, sz == 1);
                if (dst.kind == OP_REG && dst.reg.num == 0 && dst.reg.cls == RC_GPR) {
                    out.emit8(sz == 1 ? 0xA8 : 0xA9);
                } else {
                    out.emit8(sz == 1 ? 0xF6 : 0xF7);
                    if (!emit_modrm_rm(out, 0, dst, imm_sz)) return false;
                }
                return emit_imm(out, src.imm, imm_sz, sz);
            }
            return false;
        }

        // Shifts: shl/sal(4), shr(5), sar(7)
        int sh_ext = -1;
        if (split_mn_size(mn, "shl", sz) || split_mn_size(mn, "sal", sz)) sh_ext = 4;
        else if (split_mn_size(mn, "shr", sz)) sh_ext = 5;
        else if (split_mn_size(mn, "sar", sz)) sh_ext = 7;
        if (sh_ext >= 0 && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
            if (sz == 0 && dst.kind == OP_REG) sz = dst.reg.size;
            if (sz == 0) return false;
            if (src.kind == OP_REG && src.reg.cls == RC_GPR && src.reg.size == 1 && src.reg.num == 1) { // %cl
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst, sz == 1);
                out.emit8(sz == 1 ? 0xD2 : 0xD3);
                return emit_modrm_rm(out, (uint8_t)sh_ext, dst);
            }
            if (src.kind == OP_IMM && src.imm.kind == VK_ABS) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst, sz == 1);
                if (src.imm.val == 1) {
                    out.emit8(sz == 1 ? 0xD0 : 0xD1);
                    return emit_modrm_rm(out, (uint8_t)sh_ext, dst);
                }
                out.emit8(sz == 1 ? 0xC0 : 0xC1);
                if (!emit_modrm_rm(out, (uint8_t)sh_ext, dst, 1)) return false;
                out.emit8((uint8_t)(src.imm.val & 0xFF));
                return true;
            }
            return false;
        }

        // XCHG
        if (split_mn_size(mn, "xchg", sz)) {
            if (sz == 0) {
                if (src.kind == OP_REG) sz = src.reg.size;
                else if (dst.kind == OP_REG) sz = dst.reg.size;
            }
            if (sz == 0) return false;
            const AsmOperand* reg_op = nullptr;
            const AsmOperand* rm_op = nullptr;
            if (src.kind == OP_REG) { reg_op = &src; rm_op = &dst; }
            else if (dst.kind == OP_REG) { reg_op = &dst; rm_op = &src; }
            if (reg_op && (rm_op->kind == OP_REG || rm_op->kind == OP_MEM)) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, reg_op->reg.num, *rm_op, sz == 1, reg_op->reg.cls == RC_GPR);
                out.emit8(sz == 1 ? 0x86 : 0x87);
                return emit_modrm_rm(out, reg_op->reg.num, *rm_op);
            }
            return false;
        }

        // CMPXCHG / XADD: src=reg, dst=r/m
        if ((split_mn_size(mn, "cmpxchg", sz) || split_mn_size(mn, "xadd", sz)) &&
            src.kind == OP_REG && (dst.kind == OP_REG || dst.kind == OP_MEM))
        {
            if (sz == 0) sz = src.reg.size;
            uint8_t op2 = (mn[0] == 'c') ? (sz == 1 ? 0xB0 : 0xB1) : (sz == 1 ? 0xC0 : 0xC1);
            if (sz == 2) out.emit8(0x66);
            emit_rex_for_rm(out, sz, src.reg.num, dst, sz == 1, src.reg.cls == RC_GPR);
            out.emit8(0x0F); out.emit8(op2);
            return emit_modrm_rm(out, src.reg.num, dst);
        }

        // BSF / BSR / POPCNT / TZCNT / LZCNT: src=r/m, dst=reg
        bool is_bsf = split_mn_size(mn, "bsf", sz);
        bool is_bsr = !is_bsf && split_mn_size(mn, "bsr", sz);
        bool is_popcnt = !is_bsf && !is_bsr && split_mn_size(mn, "popcnt", sz);
        bool is_tzcnt  = !is_bsf && !is_bsr && !is_popcnt && split_mn_size(mn, "tzcnt", sz);
        bool is_lzcnt  = !is_bsf && !is_bsr && !is_popcnt && !is_tzcnt && split_mn_size(mn, "lzcnt", sz);
        if ((is_bsf || is_bsr || is_popcnt || is_tzcnt || is_lzcnt) &&
            (src.kind == OP_REG || src.kind == OP_MEM) && dst.kind == OP_REG)
        {
            if (sz == 0) sz = dst.reg.size;
            if (sz < 2) return false;
            if (is_popcnt || is_tzcnt || is_lzcnt) out.emit8(0xF3);
            if (sz == 2) out.emit8(0x66);
            emit_rex_for_rm(out, sz, dst.reg.num, src);
            out.emit8(0x0F);
            out.emit8(is_bsf ? 0xBC : is_bsr ? 0xBD : is_popcnt ? 0xB8 : is_tzcnt ? 0xBC : 0xBD);
            return emit_modrm_rm(out, dst.reg.num, src);
        }

        // BT / BTS / BTR / BTC
        int bt_kind = -1;
        if (split_mn_size(mn, "bt", sz)) bt_kind = 0;
        else if (split_mn_size(mn, "bts", sz)) bt_kind = 1;
        else if (split_mn_size(mn, "btr", sz)) bt_kind = 2;
        else if (split_mn_size(mn, "btc", sz)) bt_kind = 3;
        if (bt_kind >= 0 && (dst.kind == OP_REG || dst.kind == OP_MEM)) {
            if (sz == 0 && (dst.kind == OP_REG || src.kind == OP_REG)) sz = dst.kind == OP_REG ? dst.reg.size : src.reg.size;
            if (sz < 2) return false;
            if (src.kind == OP_REG) {
                static const uint8_t BT_OP[4] = {0xA3, 0xAB, 0xB3, 0xBB};
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, src.reg.num, dst);
                out.emit8(0x0F); out.emit8(BT_OP[bt_kind]);
                return emit_modrm_rm(out, src.reg.num, dst);
            }
            if (src.kind == OP_IMM && src.imm.kind == VK_ABS && src.imm.val >= 0 && src.imm.val <= 255) {
                if (sz == 2) out.emit8(0x66);
                emit_rex_for_rm(out, sz, 0, dst);
                out.emit8(0x0F); out.emit8(0xBA);
                if (!emit_modrm_rm(out, (uint8_t)(4 + bt_kind), dst, 1)) return false;
                out.emit8((uint8_t)(src.imm.val & 0xFF));
                return true;
            }
            return false;
        }

        // LAR r/m, reg
        if (mn == "lar" && (src.kind == OP_REG || src.kind == OP_MEM) && dst.kind == OP_REG && dst.reg.size >= 2) {
            if (dst.reg.size == 2) out.emit8(0x66);
            emit_rex_for_rm(out, dst.reg.size, dst.reg.num, src);
            out.emit8(0x0F); out.emit8(0x02);
            return emit_modrm_rm(out, dst.reg.num, src);
        }

        // INVPCID m128, r64
        if (mn == "invpcid" && src.kind == OP_MEM && dst.kind == OP_REG && dst.reg.size == 8) {
            out.emit8(0x66);
            emit_rex_for_rm(out, 4, dst.reg.num, src);
            out.emit8(0x0F); out.emit8(0x38); out.emit8(0x82);
            return emit_modrm_rm(out, dst.reg.num, src);
        }

        // x87 stack-pop binary ops: `fsubp %st, %st(i)` etc. (GNU AT&T exact encoding!)
        if (src.kind == OP_REG && src.reg.cls == RC_ST && src.reg.num == 0 &&
            dst.kind == OP_REG && dst.reg.cls == RC_ST)
        {
            if (mn == "faddp")  { out.emit8(0xDE); out.emit8((uint8_t)(0xC0 + dst.reg.num)); return true; }
            if (mn == "fmulp")  { out.emit8(0xDE); out.emit8((uint8_t)(0xC8 + dst.reg.num)); return true; }
            if (mn == "fsubp")  { out.emit8(0xDE); out.emit8((uint8_t)(0xE0 + dst.reg.num)); return true; }
            if (mn == "fsubrp") { out.emit8(0xDE); out.emit8((uint8_t)(0xE8 + dst.reg.num)); return true; }
            if (mn == "fdivp")  { out.emit8(0xDE); out.emit8((uint8_t)(0xF0 + dst.reg.num)); return true; }
            if (mn == "fdivrp") { out.emit8(0xDE); out.emit8((uint8_t)(0xF8 + dst.reg.num)); return true; }
        }

        // Port I/O: inb/inw/inl & outb/outw/outl
        if (split_mn_size(mn, "out", sz) && src.kind == OP_REG && src.reg.num == 0) {
            if (sz == 0) sz = src.reg.size;
            if (sz == 2) out.emit8(0x66);
            if (dst.kind == OP_IMM && dst.imm.kind == VK_ABS && dst.imm.val >= 0 && dst.imm.val <= 255) {
                out.emit8(sz == 1 ? 0xE6 : 0xE7);
                out.emit8((uint8_t)dst.imm.val);
                return true;
            }
            if (dst.kind == OP_REG && dst.reg.num == 2 && dst.reg.size == 2) { // %dx
                out.emit8(sz == 1 ? 0xEE : 0xEF);
                return true;
            }
            return false;
        }
        if (split_mn_size(mn, "in", sz) && dst.kind == OP_REG && dst.reg.num == 0) {
            if (sz == 0) sz = dst.reg.size;
            if (sz == 2) out.emit8(0x66);
            if (src.kind == OP_IMM && src.imm.kind == VK_ABS && src.imm.val >= 0 && src.imm.val <= 255) {
                out.emit8(sz == 1 ? 0xE4 : 0xE5);
                out.emit8((uint8_t)src.imm.val);
                return true;
            }
            if (src.kind == OP_REG && src.reg.num == 2 && src.reg.size == 2) { // %dx
                out.emit8(sz == 1 ? 0xEC : 0xED);
                return true;
            }
            return false;
        }
    }

    return false;
}

} // namespace detail

// Returns true if the inline asm block is fully assembled in-process.
// If `emit` is true, writes machine bytes & relocs into `elf` (starting in `cur_sec_idx`) and records C-label fixups in `fctx`.
// If `emit` is false, performs a fast dry-run capability check!
static inline bool match_or_emit_inline_asm(
    std::string_view raw,
    bool emit,
    uint32_t cur_sec_idx,
    HostX64Enc* enc,
    MiniElfBuilder* elf,
    MiniFuncAsmCtx* fctx = nullptr)
{
    (void)enc;
    using namespace detail;

    if (raw.empty()) return true;
    std::string scratch_cleaned;
    std::vector<AsmStmt> stmts;
    stmts.reserve(16);
    if (!parse_asm_statements(raw, scratch_cleaned, stmts)) return false;
    if (stmts.empty()) return true;

    // Multi-pass layout (1 pass for normal blocks, 2-3 passes if `.skip` with forward labels!)
    std::vector<NumLabelLoc> nlabels;
    nlabels.reserve(16);
    std::vector<uint32_t> sec_stack;
    sec_stack.reserve(8);

    MiniAsOut dry;
    bool saw_skip = false;
    std::vector<uint32_t> prev_sizes;
    for (int pass = 0; pass < 3; pass++) {
        std::vector<NumLabelLoc> next_labels;
        next_labels.reserve(16);
        dry.init_dry(cur_sec_idx);
        if (emit && elf) {
            // Seed exact starting section offsets from real elf so `.balign` aligns identically!
            dry.dry_sizes.resize(elf->secs.size(), 0);
            dry.dry_names.resize(elf->secs.size(), std::string_view());
            dry.dry_flags.resize(elf->secs.size(), 0);
            dry.dry_aligns.resize(elf->secs.size(), 1);
            for (size_t s = 1; s < elf->secs.size(); s++) {
                dry.dry_sizes[s] = (uint32_t)elf->secs[s].data.size();
                dry.dry_names[s] = elf->secs[s].name;
                dry.dry_flags[s] = elf->secs[s].sh_flags;
                dry.dry_aligns[s] = elf->secs[s].sh_addralign;
            }
        }
        sec_stack.clear();
        sec_stack.push_back(cur_sec_idx);
        dry.cur_sec = cur_sec_idx;
        saw_skip = false;

        for (uint32_t si = 0; si < (uint32_t)stmts.size(); si++) {
            const AsmStmt& st = stmts[si];
            if (st.is_num_label) {
                next_labels.push_back({st.label_num, si, dry.cur_sec, dry.pos()});
                continue;
            }
            if (st.is_str_label) continue;
            ExprCtx ectx{si, dry.cur_sec, dry.pos(), pass > 0, pass > 0 ? &nlabels : &next_labels, fctx};
            if (st.mn[0] == '.') {
                if (!emit_directive(st, ectx, dry, sec_stack, &saw_skip)) return false;
            } else {
                if (!emit_insn(st, ectx, dry)) return false;
            }
        }
        if (sec_stack.size() != 1) return false;
        nlabels = std::move(next_labels);
        if (pass == 0 && !saw_skip) {
            // Re-verify forward numeric refs if any existed on pass 0
            bool has_fwd = false;
            for (const auto& st : stmts) {
                if (!st.is_num_label && !st.is_str_label &&
                    (st.ops.find("f") != std::string_view::npos || st.ops.find("b") != std::string_view::npos)) {
                    has_fwd = true; break;
                }
            }
            if (!has_fwd) break;
        }
        if (pass > 0 && dry.dry_sizes == prev_sizes) break;
        prev_sizes = dry.dry_sizes;
    }

    if (!emit) return true;

    // Final Emit Pass into real `elf`
    MiniAsOut real_out;
    real_out.emit = true;
    real_out.elf = elf;
    real_out.fctx = fctx;
    real_out.cur_sec = cur_sec_idx;
    sec_stack.clear();
    sec_stack.push_back(cur_sec_idx);

    for (uint32_t si = 0; si < (uint32_t)stmts.size(); si++) {
        const AsmStmt& st = stmts[si];
        if (st.is_num_label) continue;
        if (st.is_str_label) {
            if (!st.label_str.empty() && st.label_str[0] == '.') {
                if (fctx) fctx->define_clabel(std::string(st.label_str), real_out.cur_sec, real_out.pos());
            } else if (!st.label_str.empty()) {
                elf->define_label_sym(st.label_str, real_out.cur_sec, real_out.pos());
            }
            continue;
        }
        ExprCtx ectx{si, real_out.cur_sec, real_out.pos(), true, &nlabels, fctx};
        if (st.mn[0] == '.') {
            if (!emit_directive(st, ectx, real_out, sec_stack)) return false;
        } else {
            if (!emit_insn(st, ectx, real_out)) return false;
        }
    }
    return sec_stack.size() == 1;
}

} // namespace host_mini_asm
