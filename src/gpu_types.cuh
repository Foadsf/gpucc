#pragma once
#include "common.cuh"

// ============================================================
// C99 Type System, Struct/Union/Bitfield & SysV AMD64 ABI Layout
// ============================================================

enum TypeKind : uint8_t {
    TY_VOID = 0,
    TY_BOOL,
    TY_I8,
    TY_U8,
    TY_I16,
    TY_U16,
    TY_I32,
    TY_U32,
    TY_I64,
    TY_U64,
    TY_F32,
    TY_F64,
    TY_F80,     // long double (16-byte LP64 storage, computed via double)
    TY_PTR,
    TY_ARRAY,
    TY_FUNC,
    TY_STRUCT,
    TY_UNION,
    TY_ENUM,
    TY_VA_LIST, // __builtin_va_list (24-byte SysV struct[1] array!)
    TY_I128,    // __int128 (16-byte SysV SYSV_INT+SYSV_INT)
    TY_U128,    // unsigned __int128 / __uint128_t (16-byte SysV SYSV_INT+SYSV_INT)
    TY_COMPLEX, // _Complex: two numbers of type `base`, the real part first
    TY_VEC      // float4 and so on in OpenCL C: array_len times base
};

// Builtin fixed type IDs (always present at the start of every TU's type pool!)
enum BuiltinTypeId : uint32_t {
    TID_VOID    = 0,
    TID_BOOL    = 1,
    TID_I8      = 2,
    TID_U8      = 3,
    TID_I16     = 4,
    TID_U16     = 5,
    TID_I32     = 6,
    TID_U32     = 7,
    TID_I64     = 8,
    TID_U64     = 9,
    TID_F32     = 10,
    TID_F64     = 11,
    TID_F80     = 12,
    TID_VOIDPTR = 13,
    TID_CHARPTR = 14,
    TID_VA_LIST = 15,
    TID_I128    = 16,
    TID_U128    = 17,
    TID_C32     = 18,   // complex float; in the order of TID_F32, TID_F64, TID_F80
    TID_C64     = 19,
    TID_C80     = 20,
    TID_FIRST_CUSTOM = 21
};

static constexpr uint8_t AS_ATOMIC = 3;
// address_space(1), (2) and (3) in OpenCL C
static constexpr uint8_t AS_GLOBAL = 4, AS_CONSTANT = 5, AS_LOCAL = 6;

// The vector types of OpenCL C have fixed numbers behind the other types of every file: 2, 3, 4, 8 and 16 components for
// each type from TID_I8 to TID_F64.
__device__ __forceinline__ uint32_t tu_vec_tid(uint32_t lane, uint32_t n) {
    return TID_FIRST_CUSTOM + (lane - TID_I8) * 5u + (n < 5 ? n - 2u : n == 8 ? 3u : 4u);
}
__device__ __forceinline__ bool tu_vec_length(int64_t n) { return n == 2 || n == 3 || n == 4 || n == 8 || n == 16; }

// Arrays whose size is only known when the program runs. The parser cannot generate code, so it only notes where the
// length is written. The code generator turns that into VLA_SIZED: the size in bytes is in a hidden local variable.
enum VlaKind : uint8_t {
    VLA_NONE = 0,
    VLA_EXPR,   // array_len is the first token of the length
    VLA_SIZED,  // array_len is the number of the variable with the size
    VLA_CONST   // array_len is the length, but the size of an element is variable
};

struct TypeRec {
    uint8_t  kind;
    uint8_t  is_unsigned;
    uint8_t  is_variadic;    // for TY_FUNC
    uint8_t  is_complete;    // for TY_STRUCT / TY_UNION / TY_ARRAY
    uint8_t  is_packed;      // __attribute__((packed))
    uint8_t  is_vla : 4;     // array of variable length: a VlaKind; its size is 0
    uint8_t  addr_space : 4; // 0=normal, 1=__seg_gs, 2=__seg_fs, AS_ATOMIC=_Atomic
    uint16_t align;
    uint32_t size;
    uint32_t base;           // pointee / element / return type
    uint32_t array_len;      // for TY_ARRAY
    uint32_t members_start;  // start in FieldRec[] (structs/unions) or ParamRec[] (funcs)
    uint32_t members_count;
    uint32_t ptr_tid;        // cached pointer-to-this type ID (UINT32_MAX if none) for O(1) tu_make_ptr dedup!
};

struct FieldRec {
    uint64_t name_hash;
    uint32_t name_off;
    uint32_t name_len;
    uint32_t type_id;
    uint32_t offset;         // byte offset in struct/union
    uint8_t  bit_offset;     // bit offset within storage unit (0..63)
    uint8_t  bit_width;      // 0 = normal field, >0 = bitfield width in bits
    uint8_t  is_anon;
    uint8_t  pad;
};

struct FuncParamRec {
    uint64_t name_hash;
    uint32_t name_off;
    uint32_t name_len;
    uint32_t type_id;
};

// Symbol kinds in TU's top-level symbol table
enum SymKind : uint8_t {
    SYM_VAR     = 0,
    SYM_FUNC    = 1,
    SYM_TYPEDEF = 2,
    SYM_ENUMVAL = 3,
    SYM_TAG     = 4   // struct/union/enum tag
};

enum SymLinkage : uint8_t {
    LINK_EXTERN = 0, // external declaration (not yet defined in this TU)
    LINK_GLOBAL = 1, // defined with global linkage
    LINK_STATIC = 2, // defined with internal (static) linkage
    LINK_LOCAL  = 3  // function-local variable
};

enum SymSection : uint8_t {
    SEC_UNDEF  = 0,
    SEC_TEXT   = 1,
    SEC_RODATA = 2,
    SEC_DATA   = 3,
    SEC_BSS    = 4,
    SEC_FIRST_CUSTOM = 5, // 5..68 map to env.custom_secs[sec - 5]
    SEC_REGVAR = 255      // global register variable (`register T x asm("rsp")`), no storage!
};

static constexpr uint32_t MAX_CUSTOM_SECS_TU = 64;
static constexpr uint32_t MAX_CDATA_ITEMS_TU = 512;

struct CustomSecRec {
    uint64_t name_hash;
    uint32_t name_off;   // byte offset in d_src (unquoted)
    uint32_t name_len;
    uint8_t  is_exec;    // SHF_ALLOC | SHF_EXECINSTR
    uint8_t  is_write;   // SHF_WRITE (0 => read-only SHF_ALLOC)
    uint8_t  is_nobits;  // SHT_NOBITS (.bss*)
    uint8_t  is_tls;     // SHF_TLS (.tdata)
    uint32_t align;      // max alignment of items in this section
    uint32_t size;       // computed in k_elf_layout_tus
    uint32_t reloc_cnt;  // computed in k_elf_layout_tus
};

struct CustomDataItem {
    uint32_t sym_id;     // symbol index in env.syms
    uint32_t data_off;   // source offset in env.data (UINT32_MAX if nobits/zero)
    uint32_t size;
    uint32_t align;
    uint32_t sec_off;    // packed offset inside custom section (computed in k_elf_layout_tus)
    uint8_t  sec_idx;    // custom section index (0..MAX_CUSTOM_SECS_TU-1)
    uint8_t  pad[3];
};

struct SymRec {
    uint64_t name_hash;
    uint32_t name_off;      // byte offset in d_src (or sym_name_buf if synthetic)
    uint32_t name_len;
    uint32_t type_id;
    uint8_t  kind;          // SymKind
    uint8_t  linkage;       // SymLinkage
    uint8_t  section;       // SymSection (0..4 standard, >=5 custom)
    uint8_t  is_defined;
    uint8_t  is_referenced; // set if referenced in global initializer (keeps static inline alive!)
    uint8_t  is_weak;       // __attribute__((weak)) -> STB_WEAK
    uint8_t  is_alias;      // __attribute__((alias("...")))
    uint8_t  is_inline_asm; // small `static inline` function containing `asm` (inlined at call sites!)
    uint8_t  is_tls;        // __thread: every thread has its own
    uint8_t  align_log2;    // of a variable that has been declared with more alignment than its type has, else 0
    int64_t  val;           // enum value, or byte offset in section, or stack offset
    int32_t  next_hash;     // hash chain link (-1 if end)
    uint32_t asm_name_off;  // optional __asm__("...") override in d_src (0 if none)
    uint32_t asm_name_len;
    uint32_t alias_off;     // optional __attribute__((alias("..."))) target in d_src
    uint32_t alias_len;
    uint32_t body_start;    // token range for small `static inline` asm helpers
    uint32_t body_end;
};

// ============================================================
// Per-TU Environment (Types, Fields, Params, Top-Level Symbols, Data/Rodata/BSS)
// ============================================================
static constexpr uint32_t TU_SYM_HASH_CAP = 16384; // power of 2 (2x fewer collisions on Linux!)

// Compact ~8.6 KB SMEM hot-cache for Decl pass typedef/tag/sym lookups + ConstEval stack (7 blocks/SM + 64KB L1D!)
static constexpr uint32_t DHC_SYM_CAP = 256; // power of 2
static constexpr uint32_t DHC_TAG_CAP = 128; // power of 2

struct DeclHotCache {
    uint64_t sym_h[DHC_SYM_CAP];
    uint32_t sym_meta[DHC_SYM_CAP]; // (len << 8) | kind (0 if empty; kind=0xFF if negative/not-found)
    int32_t  sym_id[DHC_SYM_CAP];
    uint32_t sym_tid[DHC_SYM_CAP];  // cached type_id (for SYM_TYPEDEF / SYM_VAR / SYM_FUNC)

    uint64_t tag_h[DHC_TAG_CAP];
    uint32_t tag_len[DHC_TAG_CAP];  // 0 if empty
    int32_t  tag_id[DHC_TAG_CAP];
    uint32_t tag_tid[DHC_TAG_CAP];  // cached type_id of struct/union/enum tag

    int64_t  ce_vals[64];
    uint8_t  ce_ops[64];
    uint8_t  ce_vct[64];
};

// File-scope asm statements per file
#if defined(GPUCC_PORTABLE)
constexpr uint32_t MAX_TOP_ASMS = 4096u;
#else
constexpr uint32_t MAX_TOP_ASMS = 512u;
#endif

// Counters keep counting when a table is full, so that the error can be reported. Loops over a table must use this.
__host__ __device__ __forceinline__ uint32_t tu_used(uint32_t num, uint32_t max) { return num < max ? num : max; }

struct TuEnv {
    TypeRec*      types;
    uint32_t      num_types;
    uint32_t      max_types;

    FieldRec*     fields;
    uint32_t      num_fields;
    uint32_t      max_fields;

    FuncParamRec* params;
    uint32_t      num_params;
    uint32_t      max_params;

    SymRec*       syms;
    uint32_t      num_syms;
    uint32_t      max_syms;
    int32_t*      sym_hash;     // [TU_SYM_HASH_CAP] for identifiers (vars/funcs/typedefs/enums)
    int32_t*      tag_hash;     // [TU_SYM_HASH_CAP] for struct/union/enum tags

    // TU static data sections (populated in decl pass AND atomically by function threads for strings/static locals!)
    uint8_t*      rodata;
    uint32_t      rodata_size;
    uint32_t      rodata_cap;

    uint8_t*      data;
    uint32_t      data_size;
    uint32_t      data_cap;

    uint32_t      bss_size;
    uint32_t      data_align;       // largest alignment in .rodata, .data and .bss, if above 16

    RelocRec*     data_relocs;
    uint32_t      num_data_relocs;
    uint32_t      max_data_relocs;

    // Synthetic name buffer (for static locals inside functions: "fn$L$N")
    char*         synth_names;
    uint32_t      synth_used;
    uint32_t      synth_cap;

    // 1 during single-threaded per-TU Decl pass (zero atomics/threadfence/volatile!), 0 during parallel codegen
    uint32_t      single_threaded;
    uint32_t      sym_hash_ro;    // 1 during parallel Phase 3B (sym_hash is immutable -> L1D-cached non-volatile reads!)
    uint32_t      compile_flags;

    // Arbitrary ELF custom sections (__attribute__((section("..."))))
    CustomSecRec*   custom_secs;
    uint32_t        num_custom_secs;
    uint32_t        max_custom_secs;
    CustomDataItem* cdata_items;
    uint32_t        num_cdata_items;
    uint32_t        max_cdata_items;

    // GPU-instantiated inline & file-scope GAS assembly pool (used only when has_real_asm != 0)
    char*           asm_text;
    uint32_t        asm_text_used;
    uint32_t        asm_text_cap;
    uint32_t        top_asm_offs[MAX_TOP_ASMS];
    uint32_t        top_asm_lens[MAX_TOP_ASMS];
    uint32_t        num_top_asms;
    uint32_t        has_real_asm;
    DeclHotCache*   hot_cache;      // optional SMEM hot-cache active only during k_arch_d_decl_pass!
    const char*     wave_src;       // always points to current wave's ts.d_src!
    const char*     pch_src;        // points to shared Multi-PCH pch_ts.d_src (for 0x40000000u offsets!)
    uint8_t         pack_align;     // active #pragma pack(N) alignment cap (0 = natural)
    uint8_t         pack_sp;        // #pragma pack(push/pop) stack depth
    uint8_t         pack_stk[8];
    uint32_t        decl_full;      // 1: a struct has too many members, 2: a function too many parameters, 4: an array is too large, 8: too deep, 16: too much asm outside functions, 32: any at all in A to C, 64: too many functions, 128: variable length where C allows none, 256: value for a missing member
};

// ============================================================
// Type Pool & C99 Type Rule Helpers (__device__)
// ============================================================
__device__ inline void tu_init_builtin_types(TuEnv& env) {
    auto set = [&](uint32_t id, uint8_t k, uint8_t u, uint32_t sz, uint16_t al, uint32_t base = 0) {
        TypeRec& t = env.types[id];
        t.kind = k; t.is_unsigned = u; t.is_variadic = 0; t.is_complete = (k != TY_VOID);
        t.is_packed = 0; t.is_vla = 0; t.addr_space = 0; t.align = al; t.size = sz; t.base = base;
        t.array_len = 0; t.members_start = 0; t.members_count = 0; t.ptr_tid = UINT32_MAX;
    };
    set(TID_VOID,    TY_VOID,  0, 0,  1);
    set(TID_BOOL,    TY_BOOL,  1, 1,  1);
    set(TID_I8,      TY_I8,    0, 1,  1);
    set(TID_U8,      TY_U8,    1, 1,  1);
    set(TID_I16,     TY_I16,   0, 2,  2);
    set(TID_U16,     TY_U16,   1, 2,  2);
    set(TID_I32,     TY_I32,   0, 4,  4);
    set(TID_U32,     TY_U32,   1, 4,  4);
    set(TID_I64,     TY_I64,   0, 8,  8);
    set(TID_U64,     TY_U64,   1, 8,  8);
    set(TID_F32,     TY_F32,   0, 4,  4);
    set(TID_F64,     TY_F64,   0, 8,  8);
    set(TID_F80,     TY_F80,   0, 16, 16);
    set(TID_VOIDPTR, TY_PTR,   1, 8,  8, TID_VOID);
    set(TID_CHARPTR, TY_PTR,   1, 8,  8, TID_I8);
    set(TID_VA_LIST, TY_VA_LIST, 0, (env.compile_flags & CF_AARCH64) ? 32 : 24, 8); // __va_list_tag[1] of x86-64, struct __va_list of AArch64
    set(TID_I128,    TY_I128,    0, 16, 16);
    set(TID_U128,    TY_U128,    1, 16, 16);
    for (uint32_t part = TID_F32; part <= TID_F80; part++)
        set(TID_C32 + (part - TID_F32), TY_COMPLEX, 0, 2 * env.types[part].size, env.types[part].align, part);
    env.types[TID_VOID].ptr_tid = TID_VOIDPTR;
    env.types[TID_I8].ptr_tid   = TID_CHARPTR;
    env.num_types = TID_FIRST_CUSTOM;
    if (!(env.compile_flags & CF_OPENCL)) return;
    for (uint32_t lane = TID_I8; lane <= TID_F64; lane++)
        for (uint32_t n = 2; n <= 16; n = n < 4 ? n + 1 : n * 2) {
            const uint32_t size = env.types[lane].size * (n == 3 ? 4 : n);
            set(tu_vec_tid(lane, n), TY_VEC, 0, size, (uint16_t)size, lane);
            env.types[tu_vec_tid(lane, n)].array_len = n;
            env.num_types++;
        }
}

__device__ __forceinline__ uint32_t tu_alloc_type(TuEnv& env, TypeRec tr) {
    tr.ptr_tid = UINT32_MAX;
    uint32_t id = env.single_threaded ? (env.num_types++) : atomicAdd(&env.num_types, 1u);
    if (id < env.max_types) {
        env.types[id] = tr;
        return id;
    }
    return TID_I32;
}

__device__ __forceinline__ uint32_t tu_make_ptr(TuEnv& env, uint32_t base) {
    if (base == TID_VOID) return TID_VOIDPTR;
    if (base == TID_I8)   return TID_CHARPTR;
    if (base < env.max_types) {
        uint32_t cached = env.single_threaded ? env.types[base].ptr_tid
                                              : *((const volatile uint32_t*)&env.types[base].ptr_tid);
        if (cached != UINT32_MAX && cached < env.max_types) return cached;
    }
    TypeRec t{};
    t.kind = TY_PTR; t.is_unsigned = 1; t.is_complete = 1; t.size = 8; t.align = 8; t.base = base;
    uint32_t id = tu_alloc_type(env, t);
    if (base < env.max_types && id != TID_I32) {
        if (env.single_threaded) {
            env.types[base].ptr_tid = id;
        } else {
            __threadfence();
            uint32_t prev = atomicCAS(&env.types[base].ptr_tid, UINT32_MAX, id);
            if (prev != UINT32_MAX && prev < env.max_types) return prev;
        }
    }
    return id;
}

__device__ __forceinline__ uint32_t tu_make_addr_space(TuEnv& env, uint32_t tid, uint8_t as) {
    if (as == 0 || tid >= env.max_types) return tid;
    if (env.types[tid].addr_space == as) return tid;
    TypeRec tr = env.types[tid];
    tr.addr_space = as;
    tr.ptr_tid = UINT32_MAX;
    return tu_alloc_type(env, tr);
}

// The type of the value of an _Atomic object
static __device__ __noinline__ uint32_t tu_plain_type(TuEnv& env, uint32_t tid) {
    if (tid >= env.max_types || env.types[tid].addr_space != AS_ATOMIC) return tid;
    switch (env.types[tid].kind) {
        case TY_BOOL: return TID_BOOL; case TY_I8:  return TID_I8;  case TY_U8:  return TID_U8;
        case TY_I16:  return TID_I16;  case TY_U16: return TID_U16; case TY_I32: return TID_I32; case TY_U32: return TID_U32;
        case TY_I64:  return TID_I64;  case TY_U64: return TID_U64; case TY_F32: return TID_F32; case TY_F64: return TID_F64;
        case TY_F80:  return TID_F80;  case TY_PTR: return tu_make_ptr(env, env.types[tid].base);
        default:      return tid;
    }
}

__device__ __forceinline__ uint32_t tu_make_array(TuEnv& env, uint32_t elem, uint32_t len, bool complete) {
    const TypeRec& et = env.types[elem];
    TypeRec t{};
    t.kind = TY_ARRAY; t.is_complete = complete ? 1 : 0;
    t.align = et.align ? et.align : 1;
    t.size  = complete ? (et.size * len) : 0;
    // Sizes have 32 bits. Lengths just below 2^32 are negative ones, which mark failed compile-time checks.
    if (complete && (uint64_t)et.size * len > 0x7FFFFFFFull && len < 0xFFFF0000u) { env.decl_full |= 4u; t.size = 0; }
    t.base  = elem;
    t.array_len = len;
    return tu_alloc_type(env, t);
}

static __device__ __noinline__ uint32_t tu_make_vla(TuEnv& env, uint32_t elem, uint8_t kind, uint32_t value) {
    TypeRec t{};
    t.kind = TY_ARRAY; t.is_complete = 1; t.is_vla = kind;
    t.align = env.types[elem].align ? env.types[elem].align : 1;
    t.base = elem; t.array_len = value;
    return tu_alloc_type(env, t);
}

// Does the type contain an array whose size has not been calculated yet?
static __device__ __noinline__ bool tu_has_unsized(const TuEnv& env, uint32_t tid) {
    for (int i = 0; i < 64 && tid < env.max_types; i++) {
        const TypeRec& t = env.types[tid];
        if (t.kind != TY_PTR && t.kind != TY_ARRAY) return false;
        if (t.is_vla == VLA_EXPR || t.is_vla == VLA_CONST) return true;
        tid = t.base;
    }
    return false;
}

__device__ __forceinline__ bool ty_is_int(const TypeRec& t) {
    return (t.kind >= TY_BOOL && t.kind <= TY_U64) || t.kind == TY_ENUM;
}
__device__ __forceinline__ bool ty_is_float(const TypeRec& t) {
    return t.kind == TY_F32 || t.kind == TY_F64 || t.kind == TY_F80;
}
// Integers of 128 bits and complex numbers. The code computes with their address, as with that of a struct, so ty_is_int
// and ty_is_float leave them out.
__device__ __forceinline__ bool ty_is_wide(const TypeRec& t) { return t.kind == TY_I128 || t.kind == TY_U128; }
__device__ __forceinline__ bool ty_is_complex(const TypeRec& t) { return t.kind == TY_COMPLEX; }
__device__ __forceinline__ bool ty_is_pair(const TypeRec& t) { return ty_is_wide(t) || ty_is_complex(t); }
__device__ __forceinline__ bool ty_is_arith(const TypeRec& t) {
    return ty_is_int(t) || ty_is_float(t) || ty_is_pair(t);
}
__device__ __forceinline__ bool ty_is_ptr(const TypeRec& t) {
    return t.kind == TY_PTR;
}
__device__ __forceinline__ bool ty_is_scalar(const TypeRec& t) {
    return ty_is_arith(t) || t.kind == TY_PTR;
}
__device__ __forceinline__ bool ty_is_agg(const TypeRec& t) {
    return t.kind == TY_STRUCT || t.kind == TY_UNION || ty_is_pair(t);
}

// C99 Integer Promotion
__device__ __forceinline__ uint32_t ty_int_promote(const TuEnv& env, uint32_t tid) {
    uint8_t k = env.types[tid].kind;
    if (k == TY_BOOL || k == TY_I8 || k == TY_U8 || k == TY_I16 || k == TY_U16) return TID_I32;
    if (k == TY_ENUM) return env.types[tid].is_unsigned ? TID_U32 : TID_I32;
    return tid;
}

// C99 Usual Arithmetic Conversions of real types
__device__ __forceinline__ uint32_t ty_usual_real(const TuEnv& env, uint32_t t1, uint32_t t2) {
    uint8_t k1 = env.types[t1].kind, k2 = env.types[t2].kind;
    if (k1 == TY_F80 || k2 == TY_F80) return TID_F80;
    if (k1 == TY_F64 || k2 == TY_F64) return TID_F64;
    if (k1 == TY_F32 || k2 == TY_F32) return TID_F32;
    if (k1 == TY_U128 || k2 == TY_U128) return TID_U128;
    if (k1 == TY_I128 || k2 == TY_I128) return TID_I128;
    t1 = ty_int_promote(env, t1);
    t2 = ty_int_promote(env, t2);
    k1 = env.types[t1].kind; k2 = env.types[t2].kind;
    if (k1 == TY_U64 || k2 == TY_U64) return TID_U64;
    if (k1 == TY_I64 || k2 == TY_I64) return TID_I64;
    if (k1 == TY_U32 || k2 == TY_U32) return TID_U32;
    return TID_I32;
}

// C99 Usual Arithmetic Conversions
__device__ __forceinline__ uint32_t ty_usual_arith(const TuEnv& env, uint32_t t1, uint32_t t2) {
    if (ty_is_complex(env.types[t1]) || ty_is_complex(env.types[t2])) {
        const uint32_t a = ty_is_complex(env.types[t1]) ? env.types[t1].base : t1, b = ty_is_complex(env.types[t2]) ? env.types[t2].base : t2;
        return TID_C32 + (ty_usual_real(env, a, b) - TID_F32);  // one of them is a floating-point type
    }
    return ty_usual_real(env, t1, t2);
}

// Array/Function decay to pointer
__device__ __forceinline__ uint32_t ty_decay(TuEnv& env, uint32_t tid) {
    uint8_t k = env.types[tid].kind;
    if (k == TY_ARRAY) return tu_make_ptr(env, env.types[tid].base);
    if (k == TY_FUNC)  return tu_make_ptr(env, tid);
    if (k == TY_VA_LIST) return TID_VOIDPTR;
    return tid;
}

// ============================================================
// SysV AMD64 ABI Struct Passing/Return Classifier
// ============================================================
enum SysvEightbyte : uint8_t {
    SYSV_NO_CLASS = 0,
    SYSV_INT      = 1,
    SYSV_SSE      = 2,
    SYSV_MEM      = 3
};

struct SysvClass {
    uint8_t lo; // bytes [0..7]
    uint8_t hi; // bytes [8..15]
    uint8_t n_eightbytes; // 0 if MEM, otherwise how many are passed
};

__device__ inline void sysv_merge_field(const TuEnv& env, uint32_t tid, uint32_t base_off, uint8_t cls[2], int depth = 0) {
    if (depth > 8 || tid >= env.max_types) return;
    const TypeRec& t = env.types[tid];
    if (t.kind == TY_STRUCT || t.kind == TY_UNION) {
        for (uint32_t i = 0; i < t.members_count && t.members_start + i < env.max_fields; i++) {
            const FieldRec& f = env.fields[t.members_start + i];
            sysv_merge_field(env, f.type_id, base_off + f.offset, cls, depth + 1);
        }
        return;
    }
    if (t.kind == TY_ARRAY) {
        const TypeRec& et = env.types[t.base];
        for (uint32_t i = 0; i < t.array_len && i < 16; i++) {
            sysv_merge_field(env, t.base, base_off + i * et.size, cls, depth + 1);
        }
        return;
    }
    if (ty_is_complex(t)) {
        sysv_merge_field(env, t.base, base_off, cls, depth + 1);
        sysv_merge_field(env, t.base, base_off + t.size / 2, cls, depth + 1);
        return;
    }
    uint8_t c = (t.kind == TY_F32 || t.kind == TY_F64) ? SYSV_SSE : SYSV_INT;
    if (t.kind == TY_F80) c = SYSV_MEM;
    uint32_t eb = base_off / 8;
    if (ty_is_wide(t)) sysv_merge_field(env, TID_U64, base_off + 8, cls, depth + 1);
    if (eb < 2) {
        if (cls[eb] == SYSV_NO_CLASS) cls[eb] = c;
        else if (cls[eb] != c) {
            if (cls[eb] == SYSV_MEM || c == SYSV_MEM) cls[eb] = SYSV_MEM;
            else cls[eb] = SYSV_INT;
        }
    }
}

__device__ inline SysvClass classify_sysv_agg(const TuEnv& env, uint32_t tid) {
    const TypeRec& t = env.types[tid];
    if (t.size == 0) return {SYSV_NO_CLASS, SYSV_NO_CLASS, 0};
    if (t.size > 16) return {SYSV_MEM, SYSV_MEM, 0};
    uint8_t cls[2] = {SYSV_NO_CLASS, SYSV_NO_CLASS};
    sysv_merge_field(env, tid, 0, cls);
    if (cls[0] == SYSV_MEM || cls[1] == SYSV_MEM) return {SYSV_MEM, SYSV_MEM, 0};
    if (cls[0] == SYSV_NO_CLASS) cls[0] = SYSV_INT;
    // eight bytes of padding, as in struct { _Alignas(16) long x; }, are not passed
    const uint8_t n = (t.size > 8 && cls[1] != SYSV_NO_CLASS) ? 2 : 1;
    return {cls[0], cls[1], n};
}

// ============================================================
// AArch64: where an argument or a result goes (AAPCS64)
// ============================================================
struct A64Place {
    enum Kind : uint8_t { NOTHING, INT_REGS, FP_REGS, STACK } kind;
    uint8_t reg, n;      // the first register, and how many
    uint8_t part;        // bytes in each register
    bool    by_address;  // a large object: what is passed is the address of a copy
    int32_t at;          // place on the stack
};

// The type of the members if all are floating-point numbers of the same type, 0 if not
__device__ inline uint32_t a64_same_float(const TuEnv& env, uint32_t tid, uint32_t seen = 0, int depth = 0) {
    constexpr uint32_t NO = UINT32_MAX;
    if (depth > 8 || tid >= env.max_types) return NO;
    const TypeRec& t = env.types[tid];
    if (t.kind == TY_STRUCT || t.kind == TY_UNION) {
        for (uint32_t i = 0; i < t.members_count && t.members_start + i < env.max_fields; i++) {
            seen = a64_same_float(env, env.fields[t.members_start + i].type_id, seen, depth + 1);
            if (seen == NO) return NO;
        }
        return seen;
    }
    if (t.kind == TY_ARRAY || ty_is_complex(t)) return a64_same_float(env, t.base, seen, depth + 1);
    if (t.kind != TY_F32 && t.kind != TY_F64) return NO;
    return seen == 0 || seen == t.kind ? t.kind : NO;
}

// `ints` and `floats` are the registers in use, `stack` the bytes on the stack.
__device__ inline A64Place a64_place(const TuEnv& env, uint32_t tid, int& ints, int& floats, int32_t& stack) {
    const TypeRec& t = env.types[tid];
    A64Place p{A64Place::NOTHING, 0, 1, 8, false, 0};
    uint32_t size = 8, align = 8;
    bool fp = ty_is_float(t);
    if (fp) p.part = t.kind == TY_F32 ? 4 : 8;
    else if (ty_is_agg(t)) {
        if (t.size == 0) return p;
        const uint32_t kind = a64_same_float(env, tid), part = kind == TY_F32 ? 4 : 8;
        if ((kind == TY_F32 || kind == TY_F64) && t.size <= 4 * part) {
            fp = true;
            p.part = (uint8_t)part;
            p.n = (uint8_t)(t.size / part);
            size = (t.size + 7) & ~7u;
        } else if (t.size <= 16) {
            p.n = (uint8_t)((t.size + 7) / 8);
            size = p.n * 8u;
            if (t.align >= 16) { align = 16; ints = (ints + 1) & ~1; }
        } else p.by_address = true;
    }
    int& used = fp ? floats : ints;
    if (used + p.n <= 8) {
        p.kind = fp ? A64Place::FP_REGS : A64Place::INT_REGS;
        p.reg = (uint8_t)used;
        used += p.n;
    } else {
        used = 8;  // smaller ones that follow do not fill the gap
        p.kind = A64Place::STACK;
        stack = (int32_t)(((uint32_t)stack + align - 1) & ~(align - 1));
        p.at = stack;
        p.n = (uint8_t)(size / 8);
        stack += (int32_t)size;
    }
    return p;
}

// ============================================================
// Struct / Union Field Lookup (including recursive anonymous structs/unions!)
// ============================================================
__device__ __forceinline__ const char* tu_str_ptr(const TuEnv& env, const char* d_src, uint32_t off) {
    if (off & 0x80000000u) return env.synth_names + (off & 0x3FFFFFFFu);
    if (off & 0x40000000u) return env.pch_src + (off & 0x3FFFFFFFu);
    return (env.wave_src ? env.wave_src : d_src) + off;
}

// The place of a name in the text `src`, as records of `env` keep it. A function of a shared header is compiled with the
// records of a file that includes it, so names from its body need the mark of the header's text.
__device__ __forceinline__ uint32_t tu_name_off(const TuEnv& env, const char* src, uint32_t off) {
    return env.pch_src && src == env.pch_src && env.wave_src && env.wave_src != src && !(off & 0xC0000000u) ? off | 0x40000000u : off;
}

__device__ inline bool tu_find_field(
    const TuEnv& env, const char* src, uint32_t agg_tid,
    uint64_t name_hash, const char* name, uint32_t name_len,
    FieldRec& out_field, uint32_t& out_extra_offset, int depth = 0)
{
    if (depth > 8 || agg_tid >= env.max_types) return false;
    const TypeRec& t = env.types[agg_tid];
    if (t.kind != TY_STRUCT && t.kind != TY_UNION) return false;
    for (uint32_t i = 0; i < t.members_count && t.members_start + i < env.max_fields; i++) {
        const FieldRec& f = env.fields[t.members_start + i];
        if (!f.is_anon && f.name_hash == name_hash && f.name_len == name_len &&
            dev_streq(tu_str_ptr(env, src, f.name_off), f.name_len, name, name_len)) {
            out_field = f;
            out_extra_offset = 0;
            return true;
        }
        if (f.is_anon) {
            FieldRec sub{};
            uint32_t sub_off = 0;
            if (tu_find_field(env, src, f.type_id, name_hash, name, name_len, sub, sub_off, depth + 1)) {
                out_field = sub;
                out_extra_offset = f.offset + sub_off;
                return true;
            }
        }
    }
    return false;
}

// ============================================================
// Top-Level Symbol Table Lookup & Insert
// ============================================================
// Read-only / single-threaded fast lookup (full L1D caching, zero volatile!)
__device__ __forceinline__ int32_t tu_find_sym_ro(
    const TuEnv& env, const char* src, const int32_t* htab,
    uint64_t h, const char* name, uint32_t len)
{
    int32_t idx = htab[(uint32_t)(h & (TU_SYM_HASH_CAP - 1))];
    int steps = 0;
    while (idx >= 0 && (uint32_t)idx < env.max_syms && steps++ < 4096) {
        const SymRec& s = env.syms[idx];
        if (s.name_hash == h && s.name_len == len &&
            dev_streq(tu_str_ptr(env, src, s.name_off), s.name_len, name, len)) {
            return idx;
        }
        idx = s.next_hash;
    }
    return -1;
}

__device__ __forceinline__ void tu_hot_update_sym(
    TuEnv& env, uint64_t h, uint32_t len, int32_t sid, uint8_t kind, uint32_t tid)
{
    DeclHotCache* hc = env.hot_cache;
    if (env.single_threaded && hc && len > 0) {
        uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
        hc->sym_h[cs]    = h;
        hc->sym_meta[cs] = (len << 8) | (uint32_t)kind;
        hc->sym_id[cs]   = sid;
        hc->sym_tid[cs]  = tid;
    }
}

__device__ inline int32_t tu_find_sym(
    const TuEnv& env, const char* src, const int32_t* htab,
    uint64_t h, const char* name, uint32_t len)
{
    if (env.single_threaded) {
        DeclHotCache* hc = env.hot_cache;
        if (hc && len > 0) {
            if (htab == env.sym_hash) {
                uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
                uint32_t meta = hc->sym_meta[cs];
                if (hc->sym_h[cs] == h && (meta >> 8) == len) return hc->sym_id[cs];
                int32_t res = tu_find_sym_ro(env, src, htab, h, name, len);
                hc->sym_h[cs]    = h;
                hc->sym_meta[cs] = (len << 8) | (res >= 0 ? (uint32_t)env.syms[res].kind : 0xFFu);
                hc->sym_id[cs]   = res;
                hc->sym_tid[cs]  = (res >= 0) ? env.syms[res].type_id : 0u;
                return res;
            } else if (htab == env.tag_hash) {
                uint32_t cs = (uint32_t)(h & (DHC_TAG_CAP - 1u));
                if (hc->tag_h[cs] == h && hc->tag_len[cs] == len) return hc->tag_id[cs];
                int32_t res = tu_find_sym_ro(env, src, htab, h, name, len);
                hc->tag_h[cs]   = h;
                hc->tag_len[cs] = len;
                hc->tag_id[cs]  = res;
                hc->tag_tid[cs] = (res >= 0) ? env.syms[res].type_id : 0u;
                return res;
            }
        }
        return tu_find_sym_ro(env, src, htab, h, name, len);
    }
    if (env.sym_hash_ro && htab == env.sym_hash) {
        return tu_find_sym_ro(env, src, htab, h, name, len);
    }
    // Fast L1-cached lookup first: symbols inserted in Decl pass are immutable and never deleted!
    // Only fall back to volatile (L1-bypass) if not found (rare implicit extern added concurrently during ParseIR).
    int32_t ro_hit = tu_find_sym_ro(env, src, htab, h, name, len);
    if (ro_hit >= 0) return ro_hit;
    int32_t idx = *((const volatile int32_t*)&htab[(uint32_t)(h & (TU_SYM_HASH_CAP - 1))]);
    int steps = 0;
    while (idx >= 0 && (uint32_t)idx < env.max_syms && steps++ < 4096) {
        const SymRec& s = env.syms[idx];
        if (s.name_hash == h && s.name_len == len &&
            dev_streq(tu_str_ptr(env, src, s.name_off), s.name_len, name, len)) {
            return idx;
        }
        idx = *((const volatile int32_t*)&s.next_hash);
    }
    return -1;
}

// Zero-GDDR6-load typedef lookup on SMEM hot-cache hit!
__device__ __forceinline__ bool tu_lookup_typedef_tid(
    const TuEnv& env, const char* src, uint64_t h, const char* name, uint32_t len, uint32_t& out_tid)
{
    if (env.single_threaded) {
        DeclHotCache* hc = env.hot_cache;
        if (hc && len > 0) {
            uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
            uint32_t meta = hc->sym_meta[cs];
            if (hc->sym_h[cs] == h && (meta >> 8) == len) {
                if ((meta & 0xFFu) == SYM_TYPEDEF) {
                    out_tid = hc->sym_tid[cs];
                    return true;
                }
                return false;
            }
            int32_t res = tu_find_sym_ro(env, src, env.sym_hash, h, name, len);
            uint32_t kd = (res >= 0) ? (uint32_t)env.syms[res].kind : 0xFFu;
            uint32_t td = (res >= 0) ? env.syms[res].type_id : 0u;
            hc->sym_h[cs]    = h;
            hc->sym_meta[cs] = (len << 8) | kd;
            hc->sym_id[cs]   = res;
            hc->sym_tid[cs]  = td;
            if (kd == SYM_TYPEDEF) { out_tid = td; return true; }
            return false;
        }
    }
    int32_t sid = tu_find_sym(env, src, env.sym_hash, h, name, len);
    if (sid >= 0 && env.syms[sid].kind == SYM_TYPEDEF) {
        out_tid = env.syms[sid].type_id;
        return true;
    }
    return false;
}

// Zero-GDDR6-load struct/union/enum tag lookup on SMEM hot-cache hit!
__device__ __forceinline__ bool tu_lookup_tag_tid(
    const TuEnv& env, const char* src, uint64_t h, const char* name, uint32_t len, uint32_t& out_tid)
{
    if (env.single_threaded) {
        DeclHotCache* hc = env.hot_cache;
        if (hc && len > 0) {
            uint32_t cs = (uint32_t)(h & (DHC_TAG_CAP - 1u));
            if (hc->tag_h[cs] == h && hc->tag_len[cs] == len) {
                if (hc->tag_id[cs] >= 0) {
                    out_tid = hc->tag_tid[cs];
                    return true;
                }
                return false;
            }
            int32_t res = tu_find_sym_ro(env, src, env.tag_hash, h, name, len);
            uint32_t td = (res >= 0) ? env.syms[res].type_id : 0u;
            hc->tag_h[cs]   = h;
            hc->tag_len[cs] = len;
            hc->tag_id[cs]  = res;
            hc->tag_tid[cs] = td;
            if (res >= 0) { out_tid = td; return true; }
            return false;
        }
    }
    int32_t sid = tu_find_sym(env, src, env.tag_hash, h, name, len);
    if (sid >= 0) {
        out_tid = env.syms[sid].type_id;
        return true;
    }
    return false;
}

__device__ inline int32_t tu_add_sym(
    TuEnv& env, int32_t* htab, const SymRec& rec)
{
    if (env.single_threaded) {
        uint32_t idx = env.num_syms++;
        if (idx >= env.max_syms) return -1;
        uint32_t slot = (uint32_t)(rec.name_hash & (TU_SYM_HASH_CAP - 1));
        env.syms[idx] = rec;
        env.syms[idx].next_hash = htab[slot];
        htab[slot] = (int32_t)idx;
        DeclHotCache* hc = env.hot_cache;
        if (hc && rec.name_len > 0) {
            if (htab == env.sym_hash) {
                uint32_t cs = (uint32_t)(rec.name_hash & (DHC_SYM_CAP - 1u));
                hc->sym_h[cs]    = rec.name_hash;
                hc->sym_meta[cs] = (rec.name_len << 8) | (uint32_t)rec.kind;
                hc->sym_id[cs]   = (int32_t)idx;
                hc->sym_tid[cs]  = rec.type_id;
            } else if (htab == env.tag_hash) {
                uint32_t cs = (uint32_t)(rec.name_hash & (DHC_TAG_CAP - 1u));
                hc->tag_h[cs]   = rec.name_hash;
                hc->tag_len[cs] = rec.name_len;
                hc->tag_id[cs]  = (int32_t)idx;
                hc->tag_tid[cs] = rec.type_id;
            }
        }
        return (int32_t)idx;
    }
    uint32_t idx = atomicAdd(&env.num_syms, 1u);
    if (idx >= env.max_syms) return -1;
    env.syms[idx] = rec;
    env.syms[idx].next_hash = -1;
    uint32_t slot = (uint32_t)(rec.name_hash & (TU_SYM_HASH_CAP - 1));
    // Proper lock-free CAS prepend with threadfence so readers NEVER see uninitialized next_hash!
    int32_t old = *((volatile int32_t*)&htab[slot]);
    for (int tries = 0; tries < 64; tries++) {
        env.syms[idx].next_hash = old;
        __threadfence();
        int32_t prev = atomicCAS(&htab[slot], old, (int32_t)idx);
        if (prev == old) break;
        old = prev;
    }
    return (int32_t)idx;
}

// Do n bytes at `off` fit below `cap`? Unlike off + n <= cap this cannot wrap around.
__device__ __forceinline__ bool span_fits(uint32_t off, uint32_t n, uint32_t cap) {
    return n <= cap && off <= cap - n;
}
// Offset of an array element. One that is out of reach becomes FAR_OFF, which no span_fits accepts, even with
// the offset of a member added.
static constexpr uint32_t FAR_OFF = 0x80000000u;
__device__ __forceinline__ uint32_t elem_off(uint32_t base, uint32_t idx, uint32_t esz) {
    uint64_t o = (uint64_t)base + (uint64_t)idx * esz;
    return o < FAR_OFF ? (uint32_t)o : FAR_OFF;
}

// Allocate aligned bytes in TU's .rodata / .data / .bss (aligns BOTH start offset AND size!)
// If they do not fit, *size_ptr ends up above cap, which report_errors() turns into a message.
__device__ inline uint32_t tu_alloc_aligned(uint32_t* size_ptr, uint32_t cap, uint32_t bytes, uint32_t align, bool single_threaded) {
    if (align == 0) align = 1u;
    if (bytes > cap || align > cap) {
        if (single_threaded) *size_ptr = cap + 1u; else atomicMax(size_ptr, cap + 1u);
        return 0;
    }
    uint32_t padded = (bytes + align - 1u) & ~(align - 1u);
    if (padded == 0) padded = align;
    if (single_threaded) {
        uint32_t off = (*size_ptr + align - 1u) & ~(align - 1u);
        if (!span_fits(off, padded, cap)) { *size_ptr = cap + 1u; return 0; }
        *size_ptr = off + padded;
        return off;
    }
    if (align <= 1u) {
        uint32_t off = atomicAdd(size_ptr, padded);
        return span_fits(off, padded, cap) ? off : 0;
    }
    uint32_t old = *size_ptr;
    while (true) {
        uint32_t off = (old + align - 1u) & ~(align - 1u);
        uint32_t nxt = off + padded;
        if (!span_fits(off, padded, cap)) { atomicMax(size_ptr, cap + 1u); return 0; }
        uint32_t prev = atomicCAS(size_ptr, old, nxt);
        if (prev == old) return off;
        old = prev;
    }
}

__device__ __forceinline__ void tu_note_align(TuEnv& env, uint32_t align) { if (align > 16u && align > env.data_align) atomicMax(&env.data_align, align); }

__device__ inline uint32_t tu_alloc_rodata(TuEnv& env, uint32_t bytes, uint32_t align) {
    tu_note_align(env, align);
    return tu_alloc_aligned(&env.rodata_size, env.rodata_cap, bytes, align, env.single_threaded != 0);
}

__device__ inline uint32_t tu_alloc_data(TuEnv& env, uint32_t bytes, uint32_t align) {
    tu_note_align(env, align);
    return tu_alloc_aligned(&env.data_size, env.data_cap, bytes, align, env.single_threaded != 0);
}

__device__ inline uint32_t tu_alloc_bss(TuEnv& env, uint32_t bytes, uint32_t align) {
    tu_note_align(env, align);
    return tu_alloc_aligned(&env.bss_size, 0x7FFFFFFFu, bytes, align, env.single_threaded != 0);
}

__device__ inline uint32_t tu_alloc_asm_text(TuEnv& env, uint32_t bytes) {
    if (!env.asm_text || bytes == 0) return UINT32_MAX;
    uint32_t off = env.single_threaded ? (env.asm_text_used += bytes, env.asm_text_used - bytes)
                                       : atomicAdd(&env.asm_text_used, bytes);
    if (off + bytes > env.asm_text_cap) return UINT32_MAX;
    return off;
}

__device__ inline uint32_t tu_alloc_synth(TuEnv& env, uint32_t bytes) {
    if (!env.synth_names || bytes == 0) return UINT32_MAX;
    uint32_t off = env.single_threaded ? (env.synth_used += bytes, env.synth_used - bytes)
                                       : atomicAdd(&env.synth_used, bytes);
    if (off + bytes > env.synth_cap) return UINT32_MAX;
    return off;
}

// Register or find custom ELF section (__attribute__((section("...")))) -> returns SymSection (1..4 or >=5)
__device__ inline uint8_t tu_get_or_add_custom_sec(
    TuEnv& env, const char* src, uint32_t name_off, uint32_t name_len,
    bool is_exec, bool is_const, bool is_nobits, uint32_t align)
{
    if (name_len == 0) return is_exec ? SEC_TEXT : (is_nobits ? SEC_BSS : SEC_DATA);
    const char* nm = tu_str_ptr(env, src, name_off);
    if (name_len == 5 && dev_streq_cstr(nm, 5, ".text")) return SEC_TEXT;
    if (name_len == 7 && dev_streq_cstr(nm, 7, ".rodata")) return SEC_RODATA;
    if (name_len == 5 && dev_streq_cstr(nm, 5, ".data")) return SEC_DATA;
    if (name_len == 4 && dev_streq_cstr(nm, 4, ".bss")) return SEC_BSS;
    if (!env.custom_secs || env.max_custom_secs == 0) return is_exec ? SEC_TEXT : SEC_DATA;

    uint64_t h = fnv1a_hash(nm, name_len);
    // Determine write flag: writable unless exec or const-without-.data-prefix
    bool force_write = (name_len == 6 && dev_streq_cstr(nm, 6, ".tdata")) ||
                       (name_len >= 5 && dev_streq_cstr(nm, 5, ".data")) ||
                       (name_len >= 4 && dev_streq_cstr(nm, 4, ".bss")) ||
                       (name_len >= 10 && dev_streq_cstr(nm, 10, ".init.data")) ||
                       (name_len >= 11 && dev_streq_cstr(nm, 11, ".init.setup")) ||
                       (name_len >= 8 && dev_streq_cstr(nm, 8, ".discard"));
    bool force_nobits = is_nobits && (name_len >= 4 && dev_streq_cstr(nm, 4, ".bss"));
    bool want_write = !is_exec && (force_write || !is_const);

    uint32_t cur_n = env.single_threaded ? env.num_custom_secs : *((volatile uint32_t*)&env.num_custom_secs);
    for (uint32_t i = 0; i < cur_n && i < env.max_custom_secs; i++) {
        CustomSecRec& cs = env.custom_secs[i];
        const char* cnm = tu_str_ptr(env, src, cs.name_off);
        if (cs.name_hash == h && cs.name_len == name_len && dev_streq(cnm, cs.name_len, nm, name_len)) {
            if (is_exec) cs.is_exec = 1;
            if (want_write) cs.is_write = 1;
            if (!force_nobits) cs.is_nobits = 0;
            if (align > cs.align) cs.align = align;
            return (uint8_t)(SEC_FIRST_CUSTOM + i);
        }
    }
    uint32_t idx = env.single_threaded ? (env.num_custom_secs++) : atomicAdd(&env.num_custom_secs, 1u);
    if (idx >= env.max_custom_secs) return is_exec ? SEC_TEXT : SEC_DATA;
    CustomSecRec& cs = env.custom_secs[idx];
    cs.name_hash = h;
    cs.name_off  = name_off;
    cs.name_len  = name_len;
    cs.is_exec   = is_exec ? 1 : 0;
    cs.is_write  = want_write ? 1 : 0;
    cs.is_nobits = force_nobits ? 1 : 0;
    cs.is_tls    = (name_len == 6 && dev_streq_cstr(nm, 6, ".tdata")) ? 1 : 0;
    cs.align     = align ? align : 1;
    cs.size      = 0;
    cs.reloc_cnt = 0;
    return (uint8_t)(SEC_FIRST_CUSTOM + idx);
}

// Structural type compatibility check (for C11 _Generic and __builtin_types_compatible_p)
__device__ inline bool ty_are_compatible(const TuEnv& env, uint32_t t1, uint32_t t2, int depth = 0) {
    if (t1 == t2) return true;
    if (depth > 8 || t1 >= env.max_types || t2 >= env.max_types) return false;
    const TypeRec& a = env.types[t1];
    const TypeRec& b = env.types[t2];
    if (a.kind == TY_ENUM && b.kind == (a.is_unsigned ? TY_U32 : TY_I32)) return true;
    if (b.kind == TY_ENUM && a.kind == (b.is_unsigned ? TY_U32 : TY_I32)) return true;
    if (a.kind != b.kind) return false;
    if (a.kind == TY_PTR) return ty_are_compatible(env, a.base, b.base, depth + 1);
    if (a.kind == TY_ARRAY) {
        if (a.is_complete && b.is_complete && a.array_len != b.array_len) return false;
        return ty_are_compatible(env, a.base, b.base, depth + 1);
    }
    if (a.kind == TY_STRUCT || a.kind == TY_UNION) return t1 == t2;
    if (a.kind == TY_FUNC) return ty_are_compatible(env, a.base, b.base, depth + 1) && a.members_count == b.members_count;
    return a.size == b.size && a.is_unsigned == b.is_unsigned;
}
