#pragma once
#include "gpu_x86_enc.cuh"
#include "gpu_types.cuh"

// ============================================================
// AArch64 Machine Code Encoder
// ============================================================
// It has the methods of X64Asm, so emit_one_ir_op() serves both processors: the intermediate code stays the same and keeps
// its names of registers. Only what the calling convention says is different in the intermediate code, see func_codegen.
//
// Registers:  rdi rsi rdx rcx r8 r9 A64_ARG6 A64_ARG7 = x0 ... x7, the arguments;  A64_RESULT = x8, where a large result goes;
//             rax = x9;  r10 r11 = x10 x11;  rbx r12 ... r15 = x19 ... x23, which a function saves;  rbp = x29;  rsp = sp;
//             xmm0 ... = v0 ...;  x12 ... x17 and v16 are only used inside one operation.
// sp is always a multiple of 16: push and pop move it by 16 bytes, and push(RBP) also saves the return address.

enum A64Extra : uint8_t { A64_ARG6 = 16, A64_ARG7 = 17, A64_RESULT = 18, A64_REG = 32 };  // A64_REG + n is x<n>, for asm statements

// Relocations, as RelocRec has only 8 bits for them. a64_elf_reloc() gives the numbers for the file.
enum A64RelocType : uint8_t {
    A64_REL_CALL = 64, A64_REL_PAGE, A64_REL_LO12, A64_REL_GOT_PAGE, A64_REL_GOT_LO12, A64_REL_TLS_PAGE, A64_REL_TLS_LO12
};

__host__ __device__ __forceinline__ uint32_t a64_elf_reloc(uint8_t type) {
    switch (type) {
        case R_X86_64_64:      return 257;  // R_AARCH64_ABS64
        case R_X86_64_32:
        case R_X86_64_32S:     return 258;  // ABS32
        case R_X86_64_PC32:    return 261;  // PREL32
        case A64_REL_CALL:     return 283;  // CALL26
        case A64_REL_PAGE:     return 275;  // ADR_PREL_PG_HI21
        case A64_REL_LO12:     return 277;  // ADD_ABS_LO12_NC
        case A64_REL_GOT_PAGE: return 311;  // ADR_GOT_PAGE
        case A64_REL_GOT_LO12: return 312;  // LD64_GOT_LO12_NC
        case A64_REL_TLS_PAGE: return 541;  // TLSIE_ADR_GOTTPREL_PAGE21
        case A64_REL_TLS_LO12: return 542;  // TLSIE_LD64_GOTTPREL_LO12_NC
    }
    return 0;
}

// The 13 bits N:immr:imms of a logical instruction for this value, or UINT32_MAX if there are none.
__host__ __device__ inline uint32_t a64_bitmask(uint64_t v, bool wide) {
    if (!wide) { v &= 0xFFFFFFFFULL; v |= v << 32; }
    if (v == 0 || v == ~0ULL) return UINT32_MAX;
    uint32_t size = 64;
    while (size > 2) {  // the shortest part that it repeats
        const uint32_t half = size / 2;
        const uint64_t mask = (1ULL << half) - 1;
        if ((v & mask) != ((v >> half) & mask)) break;
        size = half;
    }
    const uint64_t mask = size == 64 ? ~0ULL : (1ULL << size) - 1;
    v &= mask;
    for (uint32_t r = 0; r < size; r++) {  // turned right by r, ones have to be at the end
        const uint64_t t = r == 0 ? v : ((v << r) | (v >> (size - r))) & mask;
        if ((t & (t + 1)) != 0) continue;
        uint32_t ones = 0;
        while (ones < size && ((t >> ones) & 1)) ones++;
        const uint32_t imms = ((~(size * 2 - 1)) & 0x3F) | (ones - 1);
        return ((size == 64 ? 1u : 0u) << 12) | (r << 6) | imms;
    }
    return UINT32_MAX;
}

// Whether one instruction can make this number: movz, movn or a mov from orr.
__host__ __device__ inline bool a64_one_move(uint64_t v, bool wide) {
    const uint64_t all = wide ? ~0ULL : 0xFFFFFFFFULL;
    v &= all;
    for (uint32_t i = 0; i < (wide ? 64u : 32u); i += 16) if ((v & ~(0xFFFFULL << i)) == 0 || (~v & all & ~(0xFFFFULL << i)) == 0) return true;
    return a64_bitmask(v, wide) != UINT32_MAX;
}

// The register that a name in an asm statement means: 0 to 30 for x0 to x30, 31 for sp, 64 + n for v<n>, -1 if it is none.
__device__ inline int a64_register_name(const char* s, uint32_t n) {
    if (n == 2 && s[0] == 's' && s[1] == 'p') return 31;
    if (n == 2 && s[0] == 'l' && s[1] == 'r') return 30;
    if (n == 2 && s[0] == 'f' && s[1] == 'p') return 29;
    if (n < 2 || n > 3 || s[1] < '0' || s[1] > '9' || (n == 3 && (s[1] == '0' || s[2] < '0' || s[2] > '9'))) return -1;
    const int v = n == 2 ? s[1] - '0' : (s[1] - '0') * 10 + (s[2] - '0');
    if (s[0] == 'x' || s[0] == 'w' || s[0] == 'r') return v <= 30 ? v : -1;
    if (s[0] == 'v' || s[0] == 'q' || s[0] == 'd' || s[0] == 's' || s[0] == 'h' || s[0] == 'b') return v <= 31 ? 64 + v : -1;
    return -1;
}

struct A64Asm {
    uint8_t*  buf;
    uint32_t  pos;
    uint32_t  cap;
    RelocRec* relocs;
    uint32_t  num_relocs;
    uint32_t  max_relocs;
    bool      overflow;
    bool      far_jumps;  // a function that may have more than 1 MB, the reach of a conditional jump
    bool      acquire_release;  // the next load or store is one of an _Atomic object

    static constexpr uint8_t  CC_MASK = 15 | CC_FLOAT;
    static constexpr uint32_t FAR_OPS = 32768;
    __host__ __device__ static __forceinline__ A64Asm at(uint8_t* buf, uint32_t pos, uint32_t cap, RelocRec* relocs, uint32_t num_relocs, uint32_t max_relocs, uint32_t ops) {
        return {buf, pos, cap, relocs, num_relocs, max_relocs, false, ops >= FAR_OPS, false};
    }

    static constexpr uint32_t T0 = 16, T1 = 17, T2 = 15, ZR = 31, SP = 31;

    __host__ __device__ __forceinline__ void w(uint32_t v) {
        if (pos + 4 <= cap) {
            buf[pos] = (uint8_t)v; buf[pos + 1] = (uint8_t)(v >> 8); buf[pos + 2] = (uint8_t)(v >> 16); buf[pos + 3] = (uint8_t)(v >> 24);
        } else overflow = true;
        pos += 4;
    }
    __host__ __device__ __forceinline__ uint32_t read(uint32_t at) const {
        return (uint32_t)buf[at] | ((uint32_t)buf[at + 1] << 8) | ((uint32_t)buf[at + 2] << 16) | ((uint32_t)buf[at + 3] << 24);
    }
    __host__ __device__ __forceinline__ void write(uint32_t at, uint32_t v) { const uint32_t p = pos; pos = at; w(v); pos = p; }
    __host__ __device__ __forceinline__ void add_reloc(uint32_t off, uint32_t target_id, int32_t addend, uint8_t type, uint8_t tkind) {
        if (num_relocs < max_relocs) relocs[num_relocs] = {off, target_id, addend, type, tkind};
        else overflow = true;
        num_relocs++;
    }
    __host__ __device__ static __forceinline__ uint32_t x(uint8_t r) {
        static const uint8_t MAP[19] = {9, 3, 2, 19, 31, 29, 1, 0, 4, 5, 10, 11, 20, 21, 22, 23, 6, 7, 8};
        return r >= A64_REG ? r - A64_REG : MAP[r];
    }
    __host__ __device__ static __forceinline__ uint32_t cond(uint8_t cc) {
        //                                o  no  b  ae  e ne be  a  s ns  p np  l ge le  g
        static const uint8_t INT_CC[16] = {6, 7, 3, 2, 0, 1, 9, 8, 4, 5, 6, 7, 11, 10, 13, 12};
        static const uint8_t FP_CC[16]  = {6, 7, 11, 10, 0, 1, 13, 12, 4, 5, 6, 7, 11, 10, 13, 12};
        return (cc & CC_FLOAT) ? FP_CC[cc & 15] : INT_CC[cc & 15];
    }

    // ---- Numbers and addresses ----
    __host__ __device__ __forceinline__ void num(uint32_t d, uint64_t v) {
        uint32_t zeros = 0, ones = 0;
        for (int i = 0; i < 4; i++) { const uint32_t h = (uint32_t)(v >> (16 * i)) & 0xFFFF; zeros += h == 0; ones += h == 0xFFFF; }
        const bool neg = ones > zeros;
        if (zeros < 3 && ones < 3) {
            const uint32_t m = a64_bitmask(v, true);
            if (m != UINT32_MAX) { w(0xB2000000 | (m << 10) | (ZR << 5) | d); return; }  // orr d, xzr, #v
        }
        bool first = true;
        for (uint32_t i = 0; i < 4; i++) {
            const uint32_t h = (uint32_t)(v >> (16 * i)) & 0xFFFF;
            if (h == (neg ? 0xFFFFu : 0u)) continue;
            if (first) w((neg ? 0x92800000 : 0xD2800000) | (i << 21) | ((neg ? h ^ 0xFFFF : h) << 5) | d);
            else w(0xF2800000 | (i << 21) | (h << 5) | d);
            first = false;
        }
        if (first) w((neg ? 0x92800000 : 0xD2800000) | d);
    }
    // d = n + v, where both may be sp. Uses `t` for large numbers.
    __host__ __device__ __forceinline__ void plus(uint32_t d, uint32_t n, int64_t v, uint32_t t) {
        const uint64_t u = v < 0 ? 0 - (uint64_t)v : (uint64_t)v;
        const uint32_t op = v < 0 ? 0xD1000000 : 0x91000000;
        if (u < 4096) { w(op | ((uint32_t)u << 10) | (n << 5) | d); return; }
        if (u < (1u << 24)) {
            w(op | (1u << 22) | ((uint32_t)(u >> 12) << 10) | (n << 5) | d);
            if (u & 4095) w(op | ((uint32_t)(u & 4095) << 10) | (d << 5) | d);
            return;
        }
        num(t, u);
        w((v < 0 ? 0xCB206000 : 0x8B206000) | (t << 16) | (n << 5) | d);  // with uxtx, which allows sp
    }
    // The same as mem() with ldar or stlr, which only know whole registers and no offsets.
    __host__ __device__ __noinline__ void mem_ordered(uint32_t op, uint32_t size, uint32_t t, uint32_t n, int32_t disp) {
        acquire_release = false;
        if (disp != 0) { plus(T0, n, disp, T0); n = T0; }
        const uint32_t sz = size << 30, kind = (op >> 22) & 3, wide = size == 3 ? 0x80400000u : 0u;
        const bool real = (op & 0x04000000) != 0;
        const uint32_t r = real ? T1 : t;
        if (kind == 0) {
            if (real) w(0x1E260000 | wide | (t << 5) | T1);                // fmov T1, t
            w(sz | 0x089FFC00 | (n << 5) | r);                             // stlr
            return;
        }
        w(sz | 0x08DFFC00 | (n << 5) | r);                                 // ldar
        if (real) w(0x1E270000 | wide | (T1 << 5) | t);                    // fmov t, T1
        else if (kind == 2) w(0x93400000 | ((8u << size) - 1) << 10 | (t << 5) | t);  // sxtb, sxth, sxtw
    }
    // A load or store of 1 << size bytes. `op` is the form with a scaled, unsigned offset.
    __host__ __device__ __forceinline__ void mem(uint32_t op, uint32_t size, uint32_t t, uint8_t base, int32_t disp) {
        const uint32_t n = x(base);
        if (acquire_release) { mem_ordered(op, size, t, n, disp); return; }
        if (disp >= 0 && (disp & ((1 << size) - 1)) == 0 && (disp >> size) < 4096) { w(op | ((uint32_t)(disp >> size) << 10) | (n << 5) | t); return; }
        if (disp >= -256 && disp < 256) { w((op & ~0x01000000u) | (((uint32_t)disp & 0x1FF) << 12) | (n << 5) | t); return; }
        plus(T0, n, disp, T0);
        w(op | (T0 << 5) | t);
    }

    // ---- Basic control / stack ----
    __host__ __device__ __forceinline__ void emit8(uint8_t) { overflow = true; }   // no machine code of x86 here
    __host__ __device__ __forceinline__ void set_next_seg(uint8_t seg) { if (seg == AS_ATOMIC) acquire_release = true; else overflow = true; }
    __host__ __device__ __forceinline__ void ud2() { w(0x00000000); }
    __host__ __device__ __forceinline__ void ret() { w(0xD65F03C0); }
    __host__ __device__ __forceinline__ void leave() { w(0x910003BF); w(0xA8C17BFD); }  // mov sp, x29; ldp x29, x30, [sp], #16
    __host__ __device__ __forceinline__ void push(uint8_t r) {
        if (r == RBP) w(0xA9BF7BFD);                 // stp x29, x30, [sp, #-16]!
        else w(0xF81F0FE0 | x(r));                   // str r, [sp, #-16]!
    }
    __host__ __device__ __forceinline__ void pop(uint8_t r) { w(0xF84107E0 | x(r)); }  // ldr r, [sp], #16
    __host__ __device__ __forceinline__ void frame(uint32_t size) { if (size != 0) plus(SP, SP, -(int64_t)size, T0); }

    // ---- Data movement ----
    __host__ __device__ __forceinline__ void mov_rr64(uint8_t d, uint8_t s) {
        if (d == RSP || s == RSP) w(0x91000000 | (x(s) << 5) | x(d));
        else w(0xAA0003E0 | (x(s) << 16) | x(d));
    }
    __host__ __device__ __forceinline__ void mov_rr32(uint8_t d, uint8_t s) { w(0x2A0003E0 | (x(s) << 16) | x(d)); }
    __host__ __device__ __forceinline__ void mov_ri64(uint8_t d, uint64_t v) { num(x(d), v); }
    __host__ __device__ __forceinline__ void mov_ri32(uint8_t d, uint32_t v) {
        if ((v >> 16) == 0xFFFF) w(0x12800000 | ((~v & 0xFFFF) << 5) | x(d)); else num(x(d), v);
    }
    __host__ __device__ __forceinline__ void mov_rm64(uint8_t d, uint8_t b, int32_t o) {
        if (d == RSP) { mem(0xF9400000, 3, T1, b, o); w(0x91000000 | (T1 << 5) | SP); }
        else mem(0xF9400000, 3, x(d), b, o);
    }
    __host__ __device__ __forceinline__ void mov_rm32(uint8_t d, uint8_t b, int32_t o)   { mem(0xB9400000, 2, x(d), b, o); }
    __host__ __device__ __forceinline__ void movsxd_rm(uint8_t d, uint8_t b, int32_t o)  { mem(0xB9800000, 2, x(d), b, o); }
    __host__ __device__ __forceinline__ void movsx_rm8(uint8_t d, uint8_t b, int32_t o)  { mem(0x39800000, 0, x(d), b, o); }
    __host__ __device__ __forceinline__ void movzx_rm8(uint8_t d, uint8_t b, int32_t o)  { mem(0x39400000, 0, x(d), b, o); }
    __host__ __device__ __forceinline__ void movsx_rm16(uint8_t d, uint8_t b, int32_t o) { mem(0x79800000, 1, x(d), b, o); }
    __host__ __device__ __forceinline__ void movzx_rm16(uint8_t d, uint8_t b, int32_t o) { mem(0x79400000, 1, x(d), b, o); }
    __host__ __device__ __forceinline__ void mov_mr64(uint8_t b, int32_t o, uint8_t s) {
        if (s == RSP) { w(0x91000000 | (SP << 5) | T1); mem(0xF9000000, 3, T1, b, o); }
        else mem(0xF9000000, 3, x(s), b, o);
    }
    __host__ __device__ __forceinline__ void mov_mr32(uint8_t b, int32_t o, uint8_t s) { mem(0xB9000000, 2, x(s), b, o); }
    __host__ __device__ __forceinline__ void mov_mr16(uint8_t b, int32_t o, uint8_t s) { mem(0x79000000, 1, x(s), b, o); }
    __host__ __device__ __forceinline__ void mov_mr8(uint8_t b, int32_t o, uint8_t s)  { mem(0x39000000, 0, x(s), b, o); }
    __host__ __device__ __forceinline__ void movsx_rr8(uint8_t d, uint8_t s)  { w(0x93401C00 | (x(s) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void movzx_rr8(uint8_t d, uint8_t s)  { w(0x53001C00 | (x(s) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void movsx_rr16(uint8_t d, uint8_t s) { w(0x93403C00 | (x(s) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void movzx_rr16(uint8_t d, uint8_t s) { w(0x53003C00 | (x(s) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void movsxd_rr(uint8_t d, uint8_t s)  { w(0x93407C00 | (x(s) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void lea(uint8_t d, uint8_t b, int32_t o, uint32_t = 0) { plus(x(d), x(b), o, T0); }
    __host__ __device__ __forceinline__ void lea_rip_reloc(uint8_t d, uint32_t target, int32_t addend, uint8_t tkind) {
        add_reloc(pos, target, addend, A64_REL_PAGE, tkind);
        w(0x90000000 | x(d));                         // adrp
        add_reloc(pos, target, addend, A64_REL_LO12, tkind);
        w(0x91000000 | (x(d) << 5) | x(d));           // add
    }
    __host__ __device__ __forceinline__ void mov_rip_got(uint8_t d, uint32_t sym_id, bool tls = false) {
        add_reloc(pos, sym_id, 0, tls ? A64_REL_TLS_PAGE : A64_REL_GOT_PAGE, REL_SYM);
        w(0x90000000 | x(d));
        add_reloc(pos, sym_id, 0, tls ? A64_REL_TLS_LO12 : A64_REL_GOT_LO12, REL_SYM);
        w(0xF9400000 | (x(d) << 5) | x(d));
        if (!tls) return;
        w(0xD53BD040 | T0);                           // mrs x16, tpidr_el0
        w(0x8B000000 | (T0 << 16) | (x(d) << 5) | x(d));
    }
    __host__ __device__ __forceinline__ void mov_sym_32s(uint8_t d, uint32_t sym_id) { lea_rip_reloc(d, sym_id, 0, REL_SYM); }

    // ---- Integer arithmetic ----
    __host__ __device__ __forceinline__ void rrr(uint32_t op, uint32_t d, uint32_t n, uint32_t m) { w(op | (m << 16) | (n << 5) | d); }
    __host__ __device__ __forceinline__ void rr(uint32_t op, uint8_t d, uint8_t s) { rrr(op, x(d), x(d), x(s)); }
    __host__ __device__ __forceinline__ void add_rr64(uint8_t d, uint8_t s) { if (d == RSP) rrr(0x8B206000, SP, SP, x(s)); else rr(0x8B000000, d, s); }
    __host__ __device__ __forceinline__ void sub_rr64(uint8_t d, uint8_t s) { if (d == RSP) rrr(0xCB206000, SP, SP, x(s)); else rr(0xCB000000, d, s); }
    __host__ __device__ __forceinline__ void and_rr64(uint8_t d, uint8_t s) { rr(0x8A000000, d, s); }
    __host__ __device__ __forceinline__ void or_rr64(uint8_t d, uint8_t s)  { rr(0xAA000000, d, s); }
    __host__ __device__ __forceinline__ void xor_rr64(uint8_t d, uint8_t s) { rr(0xCA000000, d, s); }
    __host__ __device__ __forceinline__ void cmp_rr64(uint8_t d, uint8_t s) { rrr(0xEB000000, ZR, x(d), x(s)); }
    __host__ __device__ __forceinline__ void test_rr64(uint8_t d, uint8_t s){ rrr(0xEA000000, ZR, x(d), x(s)); }
    __host__ __device__ __forceinline__ void add_rr32(uint8_t d, uint8_t s) { rr(0x0B000000, d, s); }
    __host__ __device__ __forceinline__ void sub_rr32(uint8_t d, uint8_t s) { rr(0x4B000000, d, s); }
    __host__ __device__ __forceinline__ void and_rr32(uint8_t d, uint8_t s) { rr(0x0A000000, d, s); }
    __host__ __device__ __forceinline__ void or_rr32(uint8_t d, uint8_t s)  { rr(0x2A000000, d, s); }
    __host__ __device__ __forceinline__ void xor_rr32(uint8_t d, uint8_t s) { rr(0x4A000000, d, s); }
    __host__ __device__ __forceinline__ void cmp_rr32(uint8_t d, uint8_t s) { rrr(0x6B000000, ZR, x(d), x(s)); }
    __host__ __device__ __forceinline__ void test_rr32(uint8_t d, uint8_t s){ rrr(0x6A000000, ZR, x(d), x(s)); }

    __host__ __device__ __forceinline__ void add32(uint8_t d, int32_t v) {
        const uint32_t u = v < 0 ? 0u - (uint32_t)v : (uint32_t)v;
        if (u < 4096) w((v < 0 ? 0x51000000 : 0x11000000) | (u << 10) | (x(d) << 5) | x(d));
        else { num(T0, (uint32_t)v); rrr(0x0B000000, x(d), x(d), T0); }
    }
    __host__ __device__ __forceinline__ void logic(uint32_t imm_op, uint32_t reg_op, bool wide, uint8_t d, int32_t v) {
        const uint64_t u = wide ? (uint64_t)(int64_t)v : (uint64_t)(uint32_t)v;
        const uint32_t m = a64_bitmask(u, wide);
        const uint32_t n = d == RSP ? T1 : x(d);
        if (d == RSP) w(0x91000000 | (SP << 5) | T1);
        if (m != UINT32_MAX) w(imm_op | (m << 10) | (n << 5) | n);
        else { num(T0, u); rrr(reg_op, n, n, T0); }
        if (d == RSP) w(0x91000000 | (T1 << 5) | SP);
    }
    __host__ __device__ __forceinline__ void add_ri64(uint8_t d, int32_t v) { plus(x(d), x(d), v, T0); }
    __host__ __device__ __forceinline__ void sub_ri64(uint8_t d, int32_t v) { plus(x(d), x(d), -(int64_t)v, T0); }
    __host__ __device__ __forceinline__ void and_ri64(uint8_t d, int32_t v) { logic(0x92000000, 0x8A000000, true, d, v); }
    __host__ __device__ __forceinline__ void or_ri64(uint8_t d, int32_t v)  { logic(0xB2000000, 0xAA000000, true, d, v); }
    __host__ __device__ __forceinline__ void xor_ri64(uint8_t d, int32_t v) { logic(0xD2000000, 0xCA000000, true, d, v); }
    __host__ __device__ __forceinline__ void add_ri32(uint8_t d, int32_t v) { add32(d, v); }
    __host__ __device__ __forceinline__ void sub_ri32(uint8_t d, int32_t v) { add32(d, (int32_t)(0u - (uint32_t)v)); }
    __host__ __device__ __forceinline__ void and_ri32(uint8_t d, int32_t v) { logic(0x12000000, 0x0A000000, false, d, v); }
    __host__ __device__ __forceinline__ void or_ri32(uint8_t d, int32_t v)  { logic(0x32000000, 0x2A000000, false, d, v); }
    __host__ __device__ __forceinline__ void xor_ri32(uint8_t d, int32_t v) { logic(0x52000000, 0x4A000000, false, d, v); }
    __host__ __device__ __forceinline__ void cmp_ri64(uint8_t d, int32_t v) {
        if (v >= 0 && v < 4096) w(0xF100001F | ((uint32_t)v << 10) | (x(d) << 5));
        else if (v < 0 && v > -4096) w(0xB100001F | ((uint32_t)-v << 10) | (x(d) << 5));  // cmn
        else { num(T0, (uint64_t)(int64_t)v); rrr(0xEB000000, ZR, x(d), T0); }
    }
    __host__ __device__ __forceinline__ void cmp_ri32(uint8_t d, int32_t v) {
        if (v >= 0 && v < 4096) w(0x7100001F | ((uint32_t)v << 10) | (x(d) << 5));
        else if (v < 0 && v > -4096) w(0x3100001F | ((uint32_t)-v << 10) | (x(d) << 5));
        else { num(T0, (uint32_t)v); rrr(0x6B000000, ZR, x(d), T0); }
    }
    __host__ __device__ __forceinline__ void imul_rr64(uint8_t d, uint8_t s) { rr(0x9B007C00, d, s); }
    __host__ __device__ __forceinline__ void imul_rr32(uint8_t d, uint8_t s) { rr(0x1B007C00, d, s); }
    __host__ __device__ __forceinline__ void imul_rri64(uint8_t d, uint8_t s, int32_t v) { num(T0, (uint64_t)(int64_t)v); rrr(0x9B007C00, x(d), x(s), T0); }
    __host__ __device__ __forceinline__ void cqo() { w(0x9340FC00 | (63u << 16) | (x(RAX) << 5) | x(RDX)); }
    __host__ __device__ __forceinline__ void cdq() { w(0x131F7C00 | (x(RAX) << 5) | x(RDX)); }
    // A division has its number in rax. Only quotients of 64 bits or less are asked for, so the other half in rdx says nothing new.
    __host__ __device__ __forceinline__ void divide(uint32_t op, uint32_t msub, uint8_t r) {
        rrr(op, T0, x(RAX), x(r));
        w(msub | (x(r) << 16) | (x(RAX) << 10) | (T0 << 5) | x(RDX));
        w((msub & 0x80000000 ? 0xAA0003E0 : 0x2A0003E0) | (T0 << 16) | x(RAX));
    }
    __host__ __device__ __forceinline__ void idiv64(uint8_t r) { divide(0x9AC00C00, 0x9B008000, r); }
    __host__ __device__ __forceinline__ void div64(uint8_t r)  { divide(0x9AC00800, 0x9B008000, r); }
    __host__ __device__ __forceinline__ void idiv32(uint8_t r) { divide(0x1AC00C00, 0x1B008000, r); }
    __host__ __device__ __forceinline__ void div32(uint8_t r)  { divide(0x1AC00800, 0x1B008000, r); }
    __host__ __device__ __forceinline__ void mul64(uint8_t r) {  // rdx:rax = rax * r
        rrr(0x9BC07C00, T0, x(RAX), x(r));
        rrr(0x9B007C00, x(RAX), x(RAX), x(r));
        w(0xAA0003E0 | (T0 << 16) | x(RDX));
    }
    __host__ __device__ __forceinline__ void neg64(uint8_t r) { rrr(0xCB000000, x(r), ZR, x(r)); }
    __host__ __device__ __forceinline__ void not64(uint8_t r) { rrr(0xAA200000, x(r), ZR, x(r)); }
    __host__ __device__ __forceinline__ void neg32(uint8_t r) { rrr(0x4B000000, x(r), ZR, x(r)); }
    __host__ __device__ __forceinline__ void not32(uint8_t r) { rrr(0x2A200000, x(r), ZR, x(r)); }
    __host__ __device__ __forceinline__ void shl_cl64(uint8_t d) { rr(0x9AC02000, d, RCX); }
    __host__ __device__ __forceinline__ void shr_cl64(uint8_t d) { rr(0x9AC02400, d, RCX); }
    __host__ __device__ __forceinline__ void sar_cl64(uint8_t d) { rr(0x9AC02800, d, RCX); }
    __host__ __device__ __forceinline__ void shl_cl32(uint8_t d) { rr(0x1AC02000, d, RCX); }
    __host__ __device__ __forceinline__ void shr_cl32(uint8_t d) { rr(0x1AC02400, d, RCX); }
    __host__ __device__ __forceinline__ void sar_cl32(uint8_t d) { rr(0x1AC02800, d, RCX); }
    __host__ __device__ __forceinline__ void shl_i64(uint8_t d, uint8_t i) { i &= 63; w(0xD3400000 | (((64u - i) & 63) << 16) | ((63u - i) << 10) | (x(d) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void shr_i64(uint8_t d, uint8_t i) { i &= 63; w(0xD340FC00 | ((uint32_t)i << 16) | (x(d) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void sar_i64(uint8_t d, uint8_t i) { i &= 63; w(0x9340FC00 | ((uint32_t)i << 16) | (x(d) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void setcc(uint8_t cc, uint8_t d) { w(0x1A9F07E0 | ((cond(cc) ^ 1) << 12) | x(d)); }

    // ---- Branches & Calls ----
    __host__ __device__ __forceinline__ void jmp_rel32(int32_t = 0) { w(0x14000000); }
    __host__ __device__ __forceinline__ void jcc_rel32(uint8_t cc, int32_t = 0) {
        if (far_jumps) { w(0x54000040 | (cond(cc) ^ 1)); w(0x14000000); }  // the opposite condition jumps over a jump
        else w(0x54000000 | cond(cc));
    }
    __host__ __device__ __forceinline__ void lea_label(uint8_t r) {
        w(0x10000000 | x(r));                                              // adr, with the distance if it is not far
        if (far_jumps) { w(0xD2800000 | T0); w(0xF2A00000 | T0); w(0x8B30C000 | (x(r) << 5) | x(r)); }  // movz, movk, add with sxtw
    }
    // Writes the distance into the jump or label address at `at`. Returns false if it is too far.
    __host__ __device__ __forceinline__ bool link(JumpKind op, uint32_t at, uint32_t target) {
        int32_t rel = (int32_t)target - (int32_t)at;
        if (op == JUMP_IF && far_jumps) { at += 4; rel -= 4; op = JUMP_ALWAYS; }
        if (op == JUMP_ALWAYS) { write(at, read(at) | (((uint32_t)rel >> 2) & 0x3FFFFFF)); return rel >= -(1 << 27) && rel < (1 << 27); }
        if (op == JUMP_IF) { write(at, read(at) | ((((uint32_t)rel >> 2) & 0x7FFFF) << 5)); return rel >= -(1 << 20) && rel < (1 << 20); }
        if (far_jumps) {
            write(at + 4, read(at + 4) | (((uint32_t)rel & 0xFFFF) << 5));
            write(at + 8, read(at + 8) | (((uint32_t)rel >> 16) << 5));
            return true;
        }
        write(at, read(at) | (((uint32_t)rel & 3) << 29) | ((((uint32_t)rel >> 2) & 0x7FFFF) << 5));
        return rel >= -(1 << 20) && rel < (1 << 20);
    }

    // See X64Asm::locked. Load and store with a monitor, for every ARMv8 processor.
    __host__ __device__ __forceinline__ void locked(uint8_t kind, uint8_t size) {
        if (kind == 3) { w(0xD5033BBF); return; }                          // dmb ish
        const uint32_t sz = (size == 1 ? 0u : size == 2 ? 1u : size == 4 ? 2u : 3u) << 30;
        const uint32_t wide = size == 8 ? 0x80000000u : 0u;
        const uint32_t ldaxr = sz | 0x085FFC00 | (x(RCX) << 5), stlxr = sz | 0x0800FC00 | (x(RCX) << 5);
        w(ldaxr | T0);
        if (kind == 0) { w(stlxr | (T1 << 16) | x(RDX)); w(0x35000000 | (0x7FFFEu << 5) | T1); }
        else if (kind == 1) {
            rrr(0x0B000000 | wide, T2, T0, x(RDX));
            w(stlxr | (T1 << 16) | T2);
            w(0x35000000 | (0x7FFFDu << 5) | T1);
        } else {
            rrr(0x6B200000 | wide | ((size == 1 ? 0u : size == 2 ? 1u : size == 4 ? 2u : 3u) << 13), ZR, T0, x(RAX));  // cmp, rax extended
            w(0x54000061);                                                 // b.ne to the end
            w(stlxr | (T1 << 16) | x(RDX));
            w(0x35000000 | (0x7FFFCu << 5) | T1);
        }
        w(0x2A0003E0 | wide | (T0 << 16) | x(kind == 2 ? RAX : RDX));
    }
    __host__ __device__ __forceinline__ void eh_mark(uint32_t n) { add_reloc(pos, 0, (int32_t)n, R_X86_64_NONE, REL_MARK); }
    __host__ __device__ __forceinline__ void land(uint32_t minus_frame) { plus(SP, x(RBP), (int32_t)minus_frame, T0); }
    __host__ __device__ __forceinline__ void call_sym(uint32_t sym_id) { add_reloc(pos, sym_id, 0, A64_REL_CALL, REL_SYM); w(0x94000000); }
    __host__ __device__ __forceinline__ void call_r64(uint8_t r) { w(0xD63F0000 | (x(r) << 5)); }

    // rcx bytes to [rdi], from [rsi] or all like al. They change these registers as on x86, and also the flags.
    __host__ __device__ __forceinline__ void block(bool copy) {
        const uint32_t to = x(RDI), from = x(RSI), n = x(RCX);
        if (copy) {                                                        // less than 8 bytes ahead, a copy repeats what it has written
            rrr(0xCB000000, T0, to, from);
            w(0xF100201F | (T0 << 5));                                     // cmp x16, #8
            w(0x54000003 | (7u << 5));                                     // b.lo to cbz
        }
        w(0xF1002000 | (n << 5) | n);                                      // subs n, n, #8
        w(0x54000003 | ((copy ? 4u : 3u) << 5));                           // b.lo to adds
        if (copy) w(0xF8408400 | (from << 5) | T0);                        // ldr x16, [from], #8
        w(0xF8008400 | (to << 5) | T0);                                    // str x16, [to], #8
        w(0x14000000 | (copy ? 0x3FFFFFCu : 0x3FFFFFDu));                  // b to subs
        w(0xB1002000 | (n << 5) | n);                                      // adds n, n, #8
        w(0xB4000000 | ((copy ? 5u : 4u) << 5) | n);                       // cbz n to the end
        if (copy) w(0x38401400 | (from << 5) | T0);                        // ldrb w16, [from], #1
        w(0x38001400 | (to << 5) | T0);                                    // strb w16, [to], #1
        w(0xF1000400 | (n << 5) | n);                                      // subs n, n, #1
        w(0x54000001 | ((copy ? 0x7FFFDu : 0x7FFFEu) << 5));               // b.ne to the next byte
    }
    __host__ __device__ __forceinline__ void rep_movsb() { block(true); }
    __host__ __device__ __forceinline__ void rep_stosb() {
        w(0x53001C00 | (x(RAX) << 5) | T0);                                // uxtb w16, al
        num(T1, 0x0101010101010101ULL);
        rrr(0x9B007C00, T0, T0, T1);
        block(false);
    }

    // ---- Bits ----
    __host__ __device__ __forceinline__ void bswap32(uint8_t r) { w(0x5AC00800 | (x(r) << 5) | x(r)); }
    __host__ __device__ __forceinline__ void bswap64(uint8_t r) { w(0xDAC00C00 | (x(r) << 5) | x(r)); }
    __host__ __device__ __forceinline__ void bsr32(uint8_t d, uint8_t s) { w(0x5AC01000 | (x(s) << 5) | x(d)); w(0x52001000 | (x(d) << 5) | x(d)); }  // clz, eor 31
    __host__ __device__ __forceinline__ void bsr64(uint8_t d, uint8_t s) { w(0xDAC01000 | (x(s) << 5) | x(d)); w(0xD2401400 | (x(d) << 5) | x(d)); }  // clz, eor 63
    __host__ __device__ __forceinline__ void bsf32(uint8_t d, uint8_t s) { w(0x5AC00000 | (x(s) << 5) | x(d)); w(0x5AC01000 | (x(d) << 5) | x(d)); }  // rbit, clz
    __host__ __device__ __forceinline__ void bsf64(uint8_t d, uint8_t s) { w(0xDAC00000 | (x(s) << 5) | x(d)); w(0xDAC01000 | (x(d) << 5) | x(d)); }
    __host__ __device__ __forceinline__ void popcnt(uint32_t fmov, uint8_t d, uint8_t s) {
        w(fmov | (x(s) << 5) | 16); w(0x0E205A10); w(0x0E31BA10); w(0x1E260200 | x(d));  // fmov, cnt v16.8b, addv b16, fmov
    }
    __host__ __device__ __forceinline__ void popcnt32(uint8_t d, uint8_t s) { popcnt(0x1E270000, d, s); }
    __host__ __device__ __forceinline__ void popcnt64(uint8_t d, uint8_t s) { popcnt(0x9E670000, d, s); }

    // ---- Floating point ----
    __host__ __device__ __forceinline__ void f2(uint32_t op, uint8_t d, uint8_t s) { w(op | ((uint32_t)s << 5) | d); }
    __host__ __device__ __forceinline__ void f3(uint32_t op, uint8_t d, uint8_t s) { w(op | ((uint32_t)s << 16) | ((uint32_t)d << 5) | d); }
    __host__ __device__ __forceinline__ void movsd_rr(uint8_t d, uint8_t s) { f2(0x1E604000, d, s); }
    __host__ __device__ __forceinline__ void movss_rr(uint8_t d, uint8_t s) { f2(0x1E204000, d, s); }
    __host__ __device__ __forceinline__ void movsd_xm(uint8_t d, uint8_t b, int32_t o) { mem(0xFD400000, 3, d, b, o); }
    __host__ __device__ __forceinline__ void movsd_mx(uint8_t b, int32_t o, uint8_t s) { mem(0xFD000000, 3, s, b, o); }
    __host__ __device__ __forceinline__ void movss_xm(uint8_t d, uint8_t b, int32_t o) { mem(0xBD400000, 2, d, b, o); }
    __host__ __device__ __forceinline__ void movss_mx(uint8_t b, int32_t o, uint8_t s) { mem(0xBD000000, 2, s, b, o); }
    __host__ __device__ __forceinline__ void movq_xr(uint8_t d, uint8_t s) { w(0x9E670000 | (x(s) << 5) | d); }
    __host__ __device__ __forceinline__ void movq_rx(uint8_t d, uint8_t s) { w(0x9E660000 | ((uint32_t)s << 5) | x(d)); }
    __host__ __device__ __forceinline__ void movd_xr(uint8_t d, uint8_t s) { w(0x1E270000 | (x(s) << 5) | d); }
    __host__ __device__ __forceinline__ void movd_rx(uint8_t d, uint8_t s) { w(0x1E260000 | ((uint32_t)s << 5) | x(d)); }
    __host__ __device__ __forceinline__ void addsd(uint8_t d, uint8_t s) { f3(0x1E602800, d, s); }
    __host__ __device__ __forceinline__ void subsd(uint8_t d, uint8_t s) { f3(0x1E603800, d, s); }
    __host__ __device__ __forceinline__ void mulsd(uint8_t d, uint8_t s) { f3(0x1E600800, d, s); }
    __host__ __device__ __forceinline__ void divsd(uint8_t d, uint8_t s) { f3(0x1E601800, d, s); }
    __host__ __device__ __forceinline__ void addss(uint8_t d, uint8_t s) { f3(0x1E202800, d, s); }
    __host__ __device__ __forceinline__ void subss(uint8_t d, uint8_t s) { f3(0x1E203800, d, s); }
    __host__ __device__ __forceinline__ void mulss(uint8_t d, uint8_t s) { f3(0x1E200800, d, s); }
    __host__ __device__ __forceinline__ void divss(uint8_t d, uint8_t s) { f3(0x1E201800, d, s); }
    __host__ __device__ __forceinline__ void ucomisd(uint8_t d, uint8_t s) { w(0x1E602000 | ((uint32_t)s << 16) | ((uint32_t)d << 5)); }
    __host__ __device__ __forceinline__ void ucomiss(uint8_t d, uint8_t s) { w(0x1E202000 | ((uint32_t)s << 16) | ((uint32_t)d << 5)); }
    __host__ __device__ __forceinline__ void pxor_xx(uint8_t d, uint8_t s) {
        if (d == s) w(0x2F00E400 | d);                                     // movi d, #0
        else w(0x6E201C00 | ((uint32_t)s << 16) | ((uint32_t)d << 5) | d); // eor d.16b
    }
    __host__ __device__ __forceinline__ void cvtss2sd(uint8_t d, uint8_t s) { f2(0x1E22C000, d, s); }
    __host__ __device__ __forceinline__ void cvtsd2ss(uint8_t d, uint8_t s) { f2(0x1E624000, d, s); }
    __host__ __device__ __forceinline__ void cvtsi2sd64(uint8_t d, uint8_t s) { w(0x9E620000 | (x(s) << 5) | d); }
    __host__ __device__ __forceinline__ void cvtsi2ss64(uint8_t d, uint8_t s) { w(0x9E220000 | (x(s) << 5) | d); }
    __host__ __device__ __forceinline__ void cvttsd2si64(uint8_t d, uint8_t s) { w(0x9E780000 | ((uint32_t)s << 5) | x(d)); }
    __host__ __device__ __forceinline__ void cvttss2si64(uint8_t d, uint8_t s) { w(0x9E380000 | ((uint32_t)s << 5) | x(d)); }
};
