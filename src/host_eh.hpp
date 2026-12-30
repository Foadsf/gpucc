#pragma once
// Tables for exceptions: from a finished object file it makes .eh_frame (how to leave each function) and, for functions
// with destructors or `catch`, .gcc_except_table, both as every other compiler for x86-64 Linux has them.
//
// Every function that gpucc makes has the same frame:
//     push rbp; mov rbp, rsp; [sub rsp, N]; [mov [rbp - x], rbx; ... r12; r13; r14; r15]
// and keeps it until it returns. The C++ front end gives two more things (see gpu_cxx_throw.cuh):
//   * marks: `__gpucc_eh_mark(n);` becomes a relocation R_X86_64_NONE with the addend n at that place, and no code
//   * for each function with marks, an array in the section .gpucc_eh, whose elements have 8 bytes:
//       function, regions, actions, types
//       for each region: mark | mark of the landing pad << 32, action     a region ends where the next one starts
//       for each action: number of the type | next action << 32           both count from 1; type 0 is a cleanup
//       for each type:   its type_info, or 0 for `catch (...)`
//     A landing pad 0 is none; NO_ENTRY makes the personality routine call std::terminate.
#include "host_elf_merge.hpp"
#include <map>

namespace host_eh {
using namespace host_elf;
constexpr uint32_t NO_ENTRY = 0xffffffffu, RELOC_64 = 1, RELOC_PC32 = 2;

struct Section { std::string name; Elf64_Shdr h; std::vector<uint8_t> data; };
struct Writer {
    std::vector<uint8_t> b;
    void u8(uint32_t v) { b.push_back((uint8_t)v); }
    void u32(uint32_t v) { for (int i = 0; i < 4; i++) u8(v >> (8 * i)); }
    void u64(uint64_t v) { u32((uint32_t)v); u32((uint32_t)(v >> 32)); }
    void uleb(uint64_t v) { do { const uint8_t c = v & 127; v >>= 7; u8(c | (v ? 128 : 0)); } while (v); }
    void sleb(int64_t v) { for (;;) { const uint8_t c = v & 127; v >>= 7; const bool end = (v == 0 && !(c & 64)) || (v == -1 && (c & 64)); u8(c | (end ? 0 : 128)); if (end) return; } }
    void align(size_t n) { while (b.size() % n) u8(0); }
};
static inline size_t uleb_size(uint64_t v) { size_t n = 1; while (v >>= 7) n++; return n; }

struct Saved { uint8_t reg; int32_t at; };      // DWARF number, offset from rbp
struct Function { uint32_t sec; uint64_t off, size; uint32_t body; std::vector<Saved> saved; int64_t lsda = -1; };

// The frame at the start of a function; false if it is not one of gpucc's
static inline bool read_frame(const std::vector<uint8_t>& t, Function& f) {
    const uint8_t* p = t.data() + f.off;
    const uint64_t n = f.size;
    if (n < 4 || p[0] != 0x55 || p[1] != 0x48 || p[2] != 0x89 || p[3] != 0xe5) return false;
    uint64_t at = 4;
    if (at + 7 <= n && p[at] == 0x48 && p[at + 1] == 0x81 && p[at + 2] == 0xec) at += 7;
    static const struct { uint8_t rex, modrm, dwarf; } R[] = {{0x48, 0x5d, 3}, {0x4c, 0x65, 12}, {0x4c, 0x6d, 13}, {0x4c, 0x75, 14}, {0x4c, 0x7d, 15}};
    for (const auto& r : R) {   // mov [rbp + disp], reg
        if (at + 4 > n || p[at] != r.rex || p[at + 1] != 0x89) break;
        if (p[at + 2] == r.modrm) { f.saved.push_back({r.dwarf, (int8_t)p[at + 3]}); at += 4; }
        else if (p[at + 2] == r.modrm + 0x40 && at + 7 <= n) { int32_t d; memcpy(&d, p + at + 3, 4); f.saved.push_back({r.dwarf, d}); at += 7; }
        else break;
    }
    f.body = (uint32_t)at;
    return true;
}

// Returns false, and says why, if the object is not as expected. `out` is the new object.
static inline bool add_tables(const uint8_t* obj, size_t size, std::vector<uint8_t>& out, std::string& why) {
    auto bad = [&](const char* s) { why = s; return false; };
    if (size < sizeof(Elf64_Ehdr) || memcmp(obj, "\177ELF", 4) != 0) return bad("not an ELF file");
    Elf64_Ehdr eh;
    memcpy(&eh, obj, sizeof eh);
    if (eh.e_shoff > size || (uint64_t)eh.e_shnum * sizeof(Elf64_Shdr) > size - eh.e_shoff || eh.e_shstrndx >= eh.e_shnum) return bad("bad section headers");
    std::vector<Section> secs(eh.e_shnum);
    for (uint32_t i = 0; i < eh.e_shnum; i++) {
        memcpy(&secs[i].h, obj + eh.e_shoff + i * sizeof(Elf64_Shdr), sizeof(Elf64_Shdr));
        const Elf64_Shdr& h = secs[i].h;
        if (h.sh_type == M_SHT_NOBITS || h.sh_type == 0) continue;
        if (h.sh_offset > size || h.sh_size > size - h.sh_offset) return bad("a section is outside of the file");
        secs[i].data.assign(obj + h.sh_offset, obj + h.sh_offset + h.sh_size);
    }
    const std::vector<uint8_t> names = secs[eh.e_shstrndx].data;
    if (names.empty() || names.back() != 0) return bad("bad section names");
    uint32_t symtab = 0, table = 0;
    for (uint32_t i = 0; i < secs.size(); i++) {
        if (secs[i].h.sh_name >= names.size()) return bad("bad section name");
        secs[i].name = (const char*)names.data() + secs[i].h.sh_name;
        if (secs[i].h.sh_type == M_SHT_SYMTAB) symtab = i;
        if (secs[i].name == ".gpucc_eh") table = i;
    }
    if (!symtab || secs[symtab].h.sh_link >= secs.size()) return bad("no symbols");
    const uint32_t strtab = secs[symtab].h.sh_link;
    std::vector<Elf64_Sym> syms(secs[symtab].data.size() / sizeof(Elf64_Sym));
    if (!syms.empty()) memcpy(syms.data(), secs[symtab].data.data(), syms.size() * sizeof(Elf64_Sym));
    auto relocs_of = [&](uint32_t s) { std::vector<Elf64_Rela> r(secs[s].data.size() / sizeof(Elf64_Rela)); if (!r.empty()) memcpy(r.data(), secs[s].data.data(), r.size() * sizeof(Elf64_Rela)); return r; };
    auto set_relocs = [&](uint32_t s, const std::vector<Elf64_Rela>& r) { secs[s].data.resize(r.size() * sizeof(Elf64_Rela)); if (!r.empty()) memcpy(secs[s].data.data(), r.data(), secs[s].data.size()); };

    // New symbols go behind the local ones: all numbers of the others move
    const uint32_t old_local = secs[symtab].h.sh_info;
    if (old_local > syms.size()) return bad("bad symbol table");
    std::vector<Elf64_Sym> added;
    std::map<uint32_t, uint32_t> section_symbol;   // section -> number; from 1 << 31 on: one of `added`
    for (uint32_t i = 0; i < old_local; i++) if ((syms[i].st_info & 15) == M_STT_SECTION) section_symbol.emplace(syms[i].st_shndx, i);
    auto of_section = [&](uint32_t s) {
        auto it = section_symbol.find(s);
        if (it != section_symbol.end()) return it->second;
        Elf64_Sym y{};
        y.st_info = M_STT_SECTION; y.st_shndx = (uint16_t)s;
        added.push_back(y);
        return section_symbol[s] = (1u << 31) + (uint32_t)added.size() - 1;
    };

    // Functions
    std::vector<Function> funcs;
    for (const Elf64_Sym& y : syms) {
        if ((y.st_info & 15) != 2 || !y.st_shndx || y.st_shndx >= secs.size()) continue;
        const Section& s = secs[y.st_shndx];
        if ((s.h.sh_flags & M_SHF_EXECINSTR) && y.st_value < s.data.size()) funcs.push_back({y.st_shndx, y.st_value, 0, 0, {}});
    }
    std::sort(funcs.begin(), funcs.end(), [](const Function& a, const Function& b) { return a.sec != b.sec ? a.sec < b.sec : a.off < b.off; });
    funcs.erase(std::unique(funcs.begin(), funcs.end(), [](const Function& a, const Function& b) { return a.sec == b.sec && a.off == b.off; }), funcs.end());
    for (size_t i = 0; i < funcs.size(); i++) funcs[i].size = (i + 1 < funcs.size() && funcs[i + 1].sec == funcs[i].sec ? funcs[i + 1].off : secs[funcs[i].sec].data.size()) - funcs[i].off;
    funcs.erase(std::remove_if(funcs.begin(), funcs.end(), [&](Function& f) { return !read_frame(secs[f.sec].data, f); }), funcs.end());
    auto function_at = [&](uint32_t sec, uint64_t off) -> Function* {
        auto it = std::upper_bound(funcs.begin(), funcs.end(), std::make_pair(sec, off), [](const std::pair<uint32_t, uint64_t>& k, const Function& f) { return k.first != f.sec ? k.first < f.sec : k.second < f.off; });
        if (it == funcs.begin()) return nullptr;
        --it;
        return it->sec == sec && off < it->off + it->size ? &*it : nullptr;
    };

    // Marks: taken out of the relocations of the code
    std::unordered_multimap<uint32_t, std::pair<uint32_t, uint64_t>> marks;   // the code for one place may be there twice
    for (uint32_t i = 0; i < secs.size(); i++) {
        if (secs[i].h.sh_type != M_SHT_RELA || secs[i].h.sh_info >= secs.size() || !(secs[secs[i].h.sh_info].h.sh_flags & M_SHF_EXECINSTR)) continue;
        std::vector<Elf64_Rela> r = relocs_of(i), kept;
        for (const Elf64_Rela& x : r) if ((uint32_t)x.r_info == 0 && x.r_addend) marks.insert({(uint32_t)x.r_addend, {secs[i].h.sh_info, x.r_offset}}); else kept.push_back(x);
        if (kept.size() != r.size()) set_relocs(i, kept);
    }

    // The tables of the front end become .gcc_except_table
    Writer lsda;
    std::vector<Elf64_Rela> lsda_relocs, slot_relocs;
    std::map<std::pair<uint32_t, int64_t>, uint32_t> slots;   // (symbol, addend) -> offset in the section with addresses
    auto slot = [&](uint32_t sym, int64_t addend) {
        auto it = slots.find({sym, addend});
        if (it != slots.end()) return it->second;
        const uint32_t off = (uint32_t)slots.size() * 8;
        slots[{sym, addend}] = off;
        slot_relocs.push_back({off, ((uint64_t)sym << 32) | RELOC_64, addend});
        return off;
    };
    const uint32_t slot_sec = (uint32_t)secs.size(), frame_sec = slot_sec + 2;
    if (table) {
        std::map<uint64_t, Elf64_Rela> at;
        for (uint32_t i = 0; i < secs.size(); i++) if (secs[i].h.sh_type == M_SHT_RELA && secs[i].h.sh_info == table) { for (const Elf64_Rela& x : relocs_of(i)) at[x.r_offset] = x; secs[i].data.clear(); secs[i].h.sh_type = 0; }
        const std::vector<uint8_t> t = secs[table].data;
        const uint64_t n = t.size() / 8;
        auto word = [&](uint64_t i) { uint64_t v = 0; if (i < n) memcpy(&v, t.data() + i * 8, 8); return v; };
        for (uint64_t i = 0; i < n;) {
            const uint64_t regions = word(i + 1), actions = word(i + 2), types = word(i + 3);
            auto fr = at.find(i * 8);
            if (fr == at.end()) { i++; continue; }   // between two arrays
            if (regions > n || actions > n || types > n || i + 4 + regions * 2 + actions + types > n) return bad("bad table");
            const uint32_t fsym = (uint32_t)(fr->second.r_info >> 32);
            if (fsym >= syms.size()) return bad("bad symbol");
            Function* f = function_at(syms[fsym].st_shndx, syms[fsym].st_value + (uint64_t)fr->second.r_addend);
            if (!f) return bad("the code of a function with exceptions is missing");
            struct Region { uint64_t from, pad; uint32_t action; bool none; };
            std::vector<Region> rs;
            for (uint64_t k = 0; k < regions; k++) {
                const uint64_t w = word(i + 4 + 2 * k);
                const uint32_t pad = (uint32_t)(w >> 32);
                const auto places = marks.equal_range((uint32_t)w);
                if (places.first == places.second) continue;   // code that cannot be reached was left out
                Region r{0, 0, (uint32_t)word(i + 5 + 2 * k), pad == NO_ENTRY};
                if (pad && !r.none) {
                    auto pm = marks.find(pad);
                    if (pm == marks.end() || marks.count(pad) != 1 || pm->second.first != f->sec || function_at(f->sec, pm->second.second) != f) return bad("a landing pad is missing");
                    r.pad = pm->second.second - f->off;
                }
                for (auto m = places.first; m != places.second; ++m) {
                    if (m->second.first != f->sec || function_at(f->sec, m->second.second) != f) return bad("a region is outside of its function");
                    r.from = m->second.second - f->off;
                    rs.push_back(r);
                }
            }
            std::stable_sort(rs.begin(), rs.end(), [](const Region& a, const Region& b) { return a.from < b.from; });
            rs.erase(std::unique(rs.begin(), rs.end(), [](const Region& a, const Region& b) { return a.pad == b.pad && a.action == b.action && a.none == b.none; }), rs.end());
            const uint64_t act = i + 4 + 2 * regions, typ = act + actions;
            // actions: the number of the type, and the way to the next one
            Writer acts;
            std::vector<uint32_t> where(actions + 1);
            for (uint64_t k = 0; k < actions; k++) {
                const uint64_t w = word(act + k);
                const uint32_t next = (uint32_t)(w >> 32);
                if (next > k) return bad("bad actions");
                where[k + 1] = (uint32_t)acts.b.size() + 1;
                acts.sleb((int32_t)(uint32_t)w);
                acts.sleb(next ? (int64_t)where[next] - 1 - (int64_t)acts.b.size() : 0);
            }
            Writer sites;
            for (size_t k = 0; k < rs.size(); k++) {
                const uint64_t end = k + 1 < rs.size() ? rs[k + 1].from : f->size;
                if (rs[k].none || end == rs[k].from) continue;
                if (rs[k].action > actions) return bad("bad action");
                sites.uleb(rs[k].from); sites.uleb(end - rs[k].from); sites.uleb(rs[k].pad); sites.uleb(rs[k].pad && rs[k].action ? where[rs[k].action] : 0);
            }
            lsda.align(4);
            f->lsda = (int64_t)lsda.b.size();
            lsda.u8(0xff);
            lsda.u8(types ? 0x9b : 0xff);
            const uint64_t after = 1 + uleb_size(sites.b.size()) + sites.b.size() + acts.b.size();
            if (types) {   // the distance to the end of the types, which are aligned
                uint64_t dist = after + types * 4;
                for (;;) {
                    const uint64_t start = lsda.b.size() + uleb_size(dist);
                    const uint64_t want = ((start + after + 3) & ~3ull) + types * 4 - start;
                    if (want <= dist) { if (uleb_size(want) == uleb_size(dist)) dist = want; break; }
                    dist = want;
                }
                lsda.uleb(dist);
            }
            lsda.u8(0x01); lsda.uleb(sites.b.size());
            lsda.b.insert(lsda.b.end(), sites.b.begin(), sites.b.end());
            lsda.b.insert(lsda.b.end(), acts.b.begin(), acts.b.end());
            if (types) lsda.align(4);
            for (uint64_t k = types; k > 0; k--) {
                auto tr = at.find((typ + k - 1) * 8);
                if (tr != at.end()) lsda_relocs.push_back({lsda.b.size(), ((uint64_t)of_section(slot_sec) << 32) | RELOC_PC32, (int64_t)slot((uint32_t)(tr->second.r_info >> 32), tr->second.r_addend)});
                lsda.u32(0);
            }
            i = typ + types;
        }
        secs[table].data = lsda.b;
        secs[table].name = ".gcc_except_table";
        secs[table].h.sh_type = M_SHT_PROGBITS; secs[table].h.sh_flags = M_SHF_ALLOC; secs[table].h.sh_addralign = 4;
    }
    if (funcs.empty() && !table) { out.assign(obj, obj + size); return true; }

    // .eh_frame: one description of how a function starts for each kind, then one for each function
    Writer fr;
    std::vector<Elf64_Rela> frame_relocs;
    uint32_t personality = 0;
    auto cie = [&](bool tables) {
        const uint32_t at = (uint32_t)fr.b.size();
        fr.u32(0); fr.u32(0); fr.u8(1);
        for (const char* s = tables ? "zPLR" : "zR"; ; s++) { fr.u8((uint8_t)*s); if (!*s) break; }
        fr.uleb(1); fr.sleb(-8); fr.u8(16);
        if (tables) {
            fr.uleb(7);
            fr.u8(0x9b);
            frame_relocs.push_back({fr.b.size(), ((uint64_t)of_section(slot_sec) << 32) | RELOC_PC32, (int64_t)slot(personality, 0)});
            fr.u32(0); fr.u8(0x1b); fr.u8(0x1b);
        } else { fr.uleb(1); fr.u8(0x1b); }
        fr.u8(0x0c); fr.uleb(7); fr.uleb(8);   // the frame is at rsp + 8
        fr.u8(0x80 | 16); fr.uleb(1);          // the return address is 8 below it
        fr.align(8);
        const uint32_t len = (uint32_t)fr.b.size() - at - 4;
        memcpy(&fr.b[at], &len, 4);
        return at;
    };
    int64_t cies[2] = {-1, -1};
    bool any_lsda = false;
    for (const Function& f : funcs) any_lsda = any_lsda || f.lsda >= 0;
    std::vector<uint8_t>& strings = secs[strtab].data;
    Elf64_Sym routine{};
    if (any_lsda) {   // __gxx_personality_v0, the last of the symbols unless it is there already
        for (uint32_t i = old_local; i < syms.size() && !personality; i++) if (syms[i].st_name < strings.size() && !strcmp((const char*)&strings[syms[i].st_name], "__gxx_personality_v0")) personality = i;
        if (!personality) {
            static const char n[] = "__gxx_personality_v0";
            routine.st_name = (uint32_t)strings.size();
            routine.st_info = M_STB_GLOBAL << 4;
            strings.insert(strings.end(), n, n + sizeof n);
            personality = (uint32_t)syms.size();
            syms.push_back(routine);
        }
    }
    for (const Function& f : funcs) {
        const bool tables = f.lsda >= 0;
        if (cies[tables] < 0) cies[tables] = cie(tables);
        const uint32_t at = (uint32_t)fr.b.size();
        fr.u32(0);
        fr.u32(at + 4 - (uint32_t)cies[tables]);
        frame_relocs.push_back({fr.b.size(), ((uint64_t)of_section(f.sec) << 32) | RELOC_PC32, (int64_t)f.off});
        fr.u32(0); fr.u32((uint32_t)f.size);
        fr.uleb(tables ? 4 : 0);
        if (tables) { frame_relocs.push_back({fr.b.size(), ((uint64_t)of_section(table) << 32) | RELOC_PC32, f.lsda}); fr.u32(0); }
        fr.u8(0x40 | 1); fr.u8(0x0e); fr.uleb(16); fr.u8(0x80 | 6); fr.uleb(2);   // behind push rbp
        fr.u8(0x40 | 3); fr.u8(0x0d); fr.uleb(6);                                  // behind mov rbp, rsp
        if (!f.saved.empty()) {
            const uint32_t d = f.body - 4;
            if (d < 64) fr.u8(0x40 | d); else { fr.u8(2); fr.u8(d); }
            for (const Saved& s : f.saved) { fr.u8(0x80 | s.reg); fr.uleb((uint64_t)(16 - s.at) / 8); }
        }
        fr.align(8);
        const uint32_t len = (uint32_t)fr.b.size() - at - 4;
        memcpy(&fr.b[at], &len, 4);
    }

    auto add = [&](const char* name, uint32_t type, uint64_t flags, uint64_t align, std::vector<uint8_t> data) {
        Section s;
        s.name = name; s.h = Elf64_Shdr{}; s.h.sh_type = type; s.h.sh_flags = flags; s.h.sh_addralign = align; s.data = std::move(data);
        secs.push_back(std::move(s));
    };
    auto add_relocs = [&](const char* name, uint32_t target, const std::vector<Elf64_Rela>& r) {
        add(name, M_SHT_RELA, M_SHF_INFO_LINK, 8, {});
        secs.back().h.sh_link = symtab; secs.back().h.sh_info = target; secs.back().h.sh_entsize = sizeof(Elf64_Rela);
        set_relocs((uint32_t)secs.size() - 1, r);
    };
    add(".data.rel.eh", M_SHT_PROGBITS, M_SHF_ALLOC | M_SHF_WRITE, 8, std::vector<uint8_t>(slots.size() * 8));
    add_relocs(".rela.data.rel.eh", slot_sec, slot_relocs);
    add(".eh_frame", M_SHT_PROGBITS, M_SHF_ALLOC, 8, fr.b);
    add_relocs(".rela.eh_frame", frame_sec, frame_relocs);
    if (!lsda_relocs.empty()) add_relocs(".rela.gcc_except_table", table, lsda_relocs);

    // The symbols: local ones, new local ones, the others; without those of the front end's tables
    std::vector<uint32_t> to(syms.size());
    std::vector<Elf64_Sym> all;
    for (uint32_t i = 0; i < old_local; i++) if (!table || syms[i].st_shndx != table || (syms[i].st_info & 15) == M_STT_SECTION) { to[i] = (uint32_t)all.size(); all.push_back(syms[i]); }
    const uint32_t first_added = (uint32_t)all.size();
    all.insert(all.end(), added.begin(), added.end());
    const uint32_t locals = (uint32_t)all.size();
    for (uint32_t i = old_local; i < syms.size(); i++) { to[i] = (uint32_t)all.size(); all.push_back(syms[i]); }
    for (uint32_t i = 0; i < secs.size(); i++) {
        if (secs[i].h.sh_type != M_SHT_RELA) continue;
        std::vector<Elf64_Rela> r = relocs_of(i);
        for (Elf64_Rela& x : r) {
            const uint32_t s = (uint32_t)(x.r_info >> 32);
            if (!(s >> 31) && s >= to.size()) return bad("bad symbol in a relocation");
            x.r_info = ((uint64_t)(s >> 31 ? first_added + (s & 0x7fffffffu) : to[s]) << 32) | (uint32_t)x.r_info;
        }
        set_relocs(i, r);
    }
    secs[symtab].data.resize(all.size() * sizeof(Elf64_Sym));
    memcpy(secs[symtab].data.data(), all.data(), secs[symtab].data.size());
    secs[symtab].h.sh_info = locals;

    // The new file
    if (secs.size() >= 0xff00) return bad("too many sections");
    std::vector<uint8_t> ns(1, 0);
    for (Section& s : secs) { s.h.sh_name = (uint32_t)(s.name.empty() || s.h.sh_type == 0 ? 0 : ns.size()); if (s.h.sh_name) ns.insert(ns.end(), s.name.c_str(), s.name.c_str() + s.name.size() + 1); }
    secs[eh.e_shstrndx].data = ns;
    out.assign(sizeof(Elf64_Ehdr), 0);
    for (Section& s : secs) {
        if (s.h.sh_type == 0) { s.h = Elf64_Shdr{}; continue; }
        out.resize((size_t)align_up64(out.size(), s.h.sh_addralign ? s.h.sh_addralign : 1));
        s.h.sh_offset = out.size();
        if (s.h.sh_type == M_SHT_NOBITS) continue;
        s.h.sh_size = s.data.size();
        out.insert(out.end(), s.data.begin(), s.data.end());
    }
    out.resize((size_t)align_up64(out.size(), 8));
    eh.e_shoff = out.size(); eh.e_shnum = (uint16_t)secs.size();
    for (const Section& s : secs) out.insert(out.end(), (const uint8_t*)&s.h, (const uint8_t*)&s.h + sizeof s.h);
    memcpy(out.data(), &eh, sizeof eh);
    return true;
}
static inline bool rewrite(const uint8_t* obj, size_t size, std::vector<uint8_t>& out) {
    std::string why;
    if (add_tables(obj, size, out, why)) return true;
    fprintf(stderr, "gpucc: internal error: cannot make the tables for exceptions: %s\n", why.c_str());
    return false;
}
}  // namespace host_eh
