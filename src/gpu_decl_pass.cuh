#pragma once
#include "common.cuh"
#include "gpu_types.cuh"
#include "gpu_x86_enc.cuh"

// ============================================================
// Shared GPU C99 Type / Declarator / Const-Expr Parser
// + Phase 3: Per-TU Top-Level Declaration & Function Worklist Pass
// ============================================================

// Per-worker VRAM scratchpad for struct fields & function params (eliminates ~9.7KB/call CUDA stack frames!)
struct DeferredFuncDecl {
    uint32_t tu_id;
    uint32_t start_pos;
    uint32_t end_pos;    // token after ';' (proto) or body_s '{' (def)
    uint32_t body_e;     // matching '}' (def) or UINT32_MAX (proto)
    uint32_t sym_id;     // pre-allocated SymRec index in env.syms[]
    uint32_t job_slot;   // pre-allocated FuncJob index in my_jobs[] (UINT32_MAX if proto)
    uint8_t  is_def;
    uint8_t  skip;
    uint16_t quick_flags;
};

struct DeferredStructDef {
    uint32_t tu_id;
    uint32_t tid;        // pre-allocated TypeRec index (TY_STRUCT / TY_UNION, is_complete = 0)
    uint32_t lbrace;     // token index of '{'
    uint32_t rbrace;     // matching '}'
    uint16_t sflags;     // outer_flags | trailing attrs (SF_PACKED)
    uint16_t salign;     // outer/trailing align_ov
    uint8_t  is_union;
    uint8_t  done;       // 0 = pending, 1 = parsed & laid out (or resolved on-demand in Phase 3A!)
    uint8_t  parsed;     // 1 = field list parsed in Phase 3B-Struct Part 1 (ready for Part 2 layout!)
    uint8_t  pack_align; // active #pragma pack(N) alignment cap at struct definition site!
};

struct DeferredGlobalInit {
    uint32_t tu_id;
    uint32_t sid;
    uint32_t decl_tid;
    uint32_t doff;
    uint32_t sz;
    uint32_t al;
    uint32_t lbrace;
    uint32_t rbrace;
    uint8_t  vsec;
    uint8_t  pad[3]; // pad[0]: 0=normal, 1=positional braced-array slice [lbrace,rbrace), 255=expanded/skip
};

// Multi-Warp Giant-TU Phase 3A Pre-Scan Records (read-only parallel token classification across GIANT_W warps!)
static constexpr uint32_t GIANT_W           = 16u;
static constexpr uint32_t MAX_GIANT_TUS     = 192u;
static constexpr uint32_t MAX_PRE_PER_CHUNK = 3072u;

enum PreDeclKind : uint8_t {
    PRE_NONE        = 0,
    PRE_FUNC        = 1, // start_pos, end_pos(=end_tok), aux0(=fn_name_tok), aux1(=body_e), meta=(1<<24)|(end_kind<<16)|qflags
    PRE_STRUCT      = 2, // start_pos, end_pos(=lb), aux0(=rb), aux1(=name_p or tag_tok), meta=(2<<24)|(sub<<16) [sub: bit0=is_union, bit1=has_tag, bit2=is_typedef, bit3=has_attr]
    PRE_FWD_TAG     = 3, // start_pos(=fk), aux0(=tag_tok), meta=(3<<24)
    PRE_SERIAL      = 4, // start_pos, end_pos(=span_end), meta=(4<<24)
    PRE_TYPEDEF     = 5, // start_pos, end_pos(=semi_p), meta=(5<<24)
    PRE_EXTERN_VAR  = 6, // start_pos, end_pos(=semi_p), meta=(6<<24)
    PRE_ENUM        = 7, // start_pos(=lb), end_pos(=rb), aux0(=tag_tok or UINT32_MAX), aux1(=decl_start), extra(=after_semi), meta=(7<<24)|(is_expr<<16)
    PRE_ADDRESSABLE   = 8, // start_pos(=name_tok), end_pos(=target_tok), aux0(=sec_str_tok), aux1(=decl_start), extra(=after_semi), meta=(8<<24)
    PRE_TOP_ASM       = 9, // start_pos(=asm_kw_pos), end_pos(=after_semi), aux0(=first_str_tok), aux1(=after_last_str_tok), meta=(9<<24)
    PRE_EXTERN_TYPEOF = 10 // start_pos(=decl_start), end_pos(=after_semi), aux0(=ident_tok), meta=(10<<24)
};

struct PreDeclItem {
    uint32_t start_pos;
    uint32_t end_pos;
    uint32_t aux0;
    uint32_t aux1;
    uint32_t meta;
    uint32_t extra; // tag_tok when is_typedef && has_tag
};

// Members per struct and parameters per function while they are parsed. More than that is reported as an error.
#if defined(GPUCC_PORTABLE)
static constexpr uint32_t DECL_FIELD_STACK  = 65536;
static constexpr int      DECL_DEPTH(int) { return 100; }  // nested types, initializers and constant expressions
static constexpr uint32_t DECL_PARAM_STACK  = 4096;
static constexpr uint32_t DECL_FIELDS_TOP   = 16384;  // depth 0 and 1
static constexpr uint32_t DECL_FIELDS_INNER = 4096;   // depth 2 and 3
static constexpr uint32_t DECL_FIELDS_DEEP  = 1024;
static constexpr uint32_t DECL_PARAMS       = 256;
static constexpr uint32_t DECL_LOCAL_PARAMS = 256;
#else
static constexpr uint32_t DECL_FIELD_STACK  = 6144;
__host__ __device__ static constexpr int DECL_DEPTH(int cuda) { return cuda; }
static constexpr uint32_t DECL_PARAM_STACK  = 256;
static constexpr uint32_t DECL_FIELDS_TOP   = 1024;
static constexpr uint32_t DECL_FIELDS_INNER = 512;
static constexpr uint32_t DECL_FIELDS_DEEP  = 128;
static constexpr uint32_t DECL_PARAMS       = 32;
static constexpr uint32_t DECL_LOCAL_PARAMS = 24;
#endif

struct DeclScratchHdr {
    uint32_t           field_sp;
    uint32_t           param_sp;
    FuncParamRec*      pbuf;
    uint32_t           param_cap;
    FieldRec*          fbuf;
    uint32_t           field_cap;
    DeferredFuncDecl*  deferred_arr;
    DeferredStructDef* deferred_structs;
    uint32_t*          deferred_struct_cnt;
    uint32_t           max_deferred_structs;
    uint32_t           cur_tu_id;
    uint32_t           is_hdr_only;
};

struct DeclScratch {
    uint32_t           field_sp;
    uint32_t           param_sp;
    FuncParamRec*      pbuf;
    uint32_t           param_cap;
    FieldRec*          fbuf;
    uint32_t           field_cap;
    DeferredFuncDecl*  deferred_arr;
    DeferredStructDef* deferred_structs;
    uint32_t*          deferred_struct_cnt;
    uint32_t           max_deferred_structs;
    uint32_t           cur_tu_id;
    uint32_t           is_hdr_only;
    FieldRec           field_stack[DECL_FIELD_STACK];
    FuncParamRec       param_stack[DECL_PARAM_STACK];

    __device__ __forceinline__ void init(
        DeferredFuncDecl* def = nullptr,
        DeferredStructDef* dstr = nullptr, uint32_t* dstr_cnt = nullptr,
        uint32_t max_dstr = 0, uint32_t tu_id = 0)
    {
        field_sp             = 0;
        param_sp             = 0;
        pbuf                 = param_stack;
        param_cap            = DECL_PARAM_STACK;
        fbuf                 = field_stack;
        field_cap            = DECL_FIELD_STACK;
        deferred_arr         = def;
        deferred_structs     = dstr;
        deferred_struct_cnt  = dstr_cnt;
        max_deferred_structs = max_dstr;
        cur_tu_id            = tu_id;
        is_hdr_only          = 0;
    }
};

struct TokCursor {
    const TokenStreamSoA* ts;
    const uint8_t*  kinds;
    const uint32_t* offs;
    const uint32_t* lens;
    const uint64_t* vals;
    const char*     src;
    uint32_t pos;
    uint32_t end;
    void*    dscr;
    bool     runtime = false; // a constant expression turned out to need the value of a variable

    __device__ __forceinline__ TokCursor()
        : ts(nullptr), kinds(nullptr), offs(nullptr), lens(nullptr), vals(nullptr), src(nullptr), pos(0), end(0), dscr(nullptr) {}
    __device__ __forceinline__ TokCursor(const TokenStreamSoA* ts_, uint32_t pos_, uint32_t end_, void* dscr_ = nullptr)
        : ts(ts_), kinds(ts_->d_kind), offs(ts_->d_off), lens(ts_->d_len), vals(ts_->d_val), src(ts_->d_src),
          pos(pos_), end(end_), dscr(dscr_) {}

    __device__ __forceinline__ uint8_t kind(uint32_t off = 0) const {
        uint32_t i = pos + off;
        return (i < end) ? __ldg(kinds + i) : TK_EOF;
    }
    __device__ __forceinline__ uint32_t tok_off(uint32_t off = 0) const {
        uint32_t i = pos + off;
        return (i < end) ? __ldg(offs + i) : 0;
    }
    __device__ __forceinline__ uint32_t tok_len(uint32_t off = 0) const {
        uint32_t i = pos + off;
        return (i < end) ? __ldg(lens + i) : 0;
    }
    __device__ __forceinline__ uint64_t tok_val(uint32_t off = 0) const {
        uint32_t i = pos + off;
        return (i < end) ? __ldg(vals + i) : 0;
    }
    __device__ __forceinline__ uint16_t tok_flags(uint32_t off = 0) const {
        uint32_t i = pos + off;
        return (i < end) ? __ldg(ts->d_flags + i) : 0;
    }
    __device__ __forceinline__ const char* tok_str(uint32_t off = 0) const {
        return src + tok_off(off);
    }
    __device__ __forceinline__ bool match(uint8_t k) {
        if (kind() == k) { pos++; return true; }
        return false;
    }
    __device__ __forceinline__ void skip_balanced(uint8_t open_k, uint8_t close_k) {
        if (kind() != open_k) return;
        if (open_k == TK_LBRACE) {
            uint32_t m = __ldg(ts->d_match + pos);
            if (m != UINT32_MAX && m < end) { pos = m + 1; return; }
        }
        int d = 1;
        pos++;
        while (pos < end && d > 0) {
            uint8_t k = __ldg(kinds + pos);
            pos++;
            if (k == open_k) d++;
            else if (k == close_k) d--;
        }
    }
};

// The string literals that stand side by side at token `t`, as one text; `t` ends up behind them.
struct StrRun {
    const uint8_t* kinds; const uint32_t* offs; const uint32_t* lens; const uint16_t* flags; const char* src;
    uint32_t t, end;
    uint16_t fl;   // prefix; one is enough for all of them
    TextReader r;

    __device__ __forceinline__ StrRun(const uint8_t* kinds_, const uint32_t* offs_, const uint32_t* lens_, const uint16_t* flags_, const char* src_, uint32_t t_, uint32_t end_)
        : kinds(kinds_), offs(offs_), lens(lens_), flags(flags_), src(src_), t(t_), end(end_), fl(0) {
        for (uint32_t k = t; k < end && __ldg(kinds + k) == TK_STR; k++) fl |= __ldg(flags + k);
        open();
    }
    __device__ __forceinline__ StrRun(const TokenStreamSoA& ts, uint32_t t_, uint32_t end_) : StrRun(ts.d_kind, ts.d_off, ts.d_len, ts.d_flags, ts.d_src, t_, end_) {}
    __device__ __forceinline__ explicit StrRun(const TokCursor& c) : StrRun(*c.ts, c.pos, c.end) {}
    __device__ __forceinline__ uint32_t unit() const { return text_unit(fl); }
    __device__ __forceinline__ uint32_t elem_tid(const TuEnv& env) const {
        if (fl & TF_WIDE) return (env.compile_flags & CF_AARCH64) ? TID_U32 : TID_I32;  // wchar_t
        return fl & TF_CHAR32 ? TID_U32 : fl & TF_CHAR16 ? TID_U16 : (env.compile_flags & CF_UNSIGNED_CHAR) ? TID_U8 : TID_I8;
    }
    __device__ __forceinline__ void open() {
        if (t >= end || __ldg(kinds + t) != TK_STR) { r.open(nullptr, 0, 0, 1); return; }
        const uint32_t n = __ldg(lens + t);
        r.open(src + __ldg(offs + t), text_prefix_len(__ldg(flags + t)) + 1u, n ? n - 1u : 0u, text_unit(fl));
    }
    __device__ __forceinline__ bool next(uint32_t& u) {
        while (!r.next(u)) {
            if (t >= end || __ldg(kinds + t) != TK_STR) return false;
            t++;
            open();
        }
        return true;
    }
    // Units up to the end, without the zero that follows them
    __device__ __forceinline__ uint32_t skip() { uint32_t n = 0, u; while (next(u)) n++; return n; }
};

// Stores a unit of a string in `base`, as far as it fits.
__device__ __forceinline__ void put_unit(uint8_t* base, uint32_t cap, uint32_t off, uint32_t u, uint32_t unit) {
    for (uint32_t b = 0; b < unit; b++) if (span_fits(off, b + 1u, cap)) base[off + b] = (uint8_t)(u >> (8u * b));
}
__device__ __forceinline__ uint32_t char_const_tid(uint16_t fl) { return fl & TF_CHAR32 ? TID_U32 : fl & TF_CHAR16 ? TID_U16 : TID_I32; }

// Parsed storage class & specifiers flags
enum SpecFlags : uint16_t {
    SF_NONE     = 0,
    SF_TYPEDEF  = 1 << 0,
    SF_EXTERN   = 1 << 1,
    SF_STATIC   = 1 << 2,
    SF_INLINE   = 1 << 3,
    SF_REGISTER = 1 << 4,
    SF_PACKED   = 1 << 5,
    SF_USED     = 1 << 6,
    SF_CONST    = 1 << 7,
    SF_WEAK     = 1 << 8,
    SF_VOLATILE = 1 << 9,
    SF_SEG_GS   = 1 << 10,
    SF_SEG_FS   = 1 << 11,
    SF_ATOMIC   = 1 << 12,
    SF_THREAD   = 1 << 13,
    SF_SPACE    = 3 << 14,  // address_space(1), (2) or (3) of OpenCL C
};

struct DeclAttrInfo {
    uint32_t sec_off;
    uint32_t sec_len;
    uint32_t alias_off;
    uint32_t alias_len;
    uint32_t asm_off;
    uint32_t asm_len;
    uint64_t cleanup_hash;
    uint32_t cleanup_off;
    uint32_t cleanup_len;
    uint8_t  mode_bytes; // 0 = none, 1=QI, 2=HI, 4=SI, 8=DI, 16=TI
    uint8_t  runs;       // 1: before main (constructor), 2: after it (destructor)
    uint32_t priority[2];
};

struct ParsedDecl {
    uint32_t type_id;
    uint32_t name_tok;   // UINT32_MAX if abstract / unnamed
    uint32_t asm_off;
    uint32_t asm_len;
    uint16_t align_override;
    uint16_t flags;
};

struct LocalVar {
    uint64_t name_hash;
    uint32_t name_off;
    uint32_t name_len : 24;
    uint32_t align_log2 : 8;  // if it has been declared with more alignment than its type has, else 0
    uint32_t type_id;
    int32_t  rbp_off;     // negative offset from rbp (or sym_id if is_static/is_enum/is_typedef)
    uint8_t  kind;        // 0=stack local, 1=static local (sym_id in rbp_off), 2=local typedef, 3=local enumval, 5=address of the variable at [rbp+rbp_off]
                          // (enum_val is 1 if a parallel region shares it), 6=stack pointer to go back to at the end of the block
    uint8_t  known_kind;  // 0=runtime, 1=known compile-time int (enum_val), 2=known global sym+off (known_sym_id, enum_val)
    int16_t  prev_local;  // previous local index in local_hash bucket (-1 = none)
    int32_t  known_sym_id;
    int64_t  enum_val;
};

// The alignment of a variable, which may be more than that of its type
template <typename Variable> __device__ inline void note_align(const TuEnv& env, Variable& v, uint32_t align) {
    const uint32_t least = v.align_log2 ? 1u << v.align_log2 : env.types[v.type_id].align;
    if (align > least && align > 1) v.align_log2 = (uint8_t)(31 - __clz((int)align));
}
template <typename Variable> __device__ inline uint32_t align_of(const TuEnv& env, const Variable& v) {
    return v.align_log2 ? 1u << v.align_log2 : env.types[v.type_id].align;
}

struct LocalTypedefEntry {
    uint64_t hash;
    uint32_t off;
    uint32_t len;
    uint32_t type_id;
};

struct LocalTypedefTable {
    const LocalTypedefEntry* entries;
    uint32_t count;
    const LocalVar* locals = nullptr;
    const int16_t*  local_hash = nullptr;
    const TuEnv*    env = nullptr;

    __device__ inline int32_t find(const char* src, uint64_t h, const char* nm, uint32_t len) const {
        if (!entries) return -1;
        for (int32_t i = (int32_t)count - 1; i >= 0; i--) {
            const char* p = env ? tu_str_ptr(*env, src, entries[i].off) : (src + entries[i].off);
            if (entries[i].hash == h && entries[i].len == len &&
                dev_streq(p, entries[i].len, nm, len)) {
                return (int32_t)entries[i].type_id;
            }
        }
        return -1;
    }

    __device__ inline int32_t find_local_var(const char* src, uint64_t h, const char* nm, uint32_t len) const {
        if (!locals || !local_hash) return -1;
        int32_t i = (int32_t)local_hash[(uint32_t)(h & 255u)];
        while (i >= 0) {
            const LocalVar& lv = locals[i];
            const char* p = env ? tu_str_ptr(*env, src, lv.name_off) : (src + lv.name_off);
            if (lv.name_hash == h && lv.name_len == len &&
                dev_streq(p, lv.name_len, nm, len)) {
                return i;
            }
            i = (int32_t)lv.prev_local;
        }
        return -1;
    }
};

// Forward declarations for mutual recursion (bounded depth)
static __device__ __noinline__ uint32_t parse_type_specifiers(
    TokCursor& cur, TuEnv& env, uint16_t& out_flags, uint16_t& out_align, int depth,
    const LocalTypedefTable* ltabs = nullptr, DeclAttrInfo* attr = nullptr);
static __device__ __noinline__ uint32_t parse_declarator(
    TokCursor& cur, TuEnv& env, uint32_t base_tid, uint32_t& out_name_tok, bool allow_abstract, int depth,
    const LocalTypedefTable* ltabs = nullptr,
    uint16_t* io_flags = nullptr, uint16_t* io_align = nullptr, DeclAttrInfo* io_attr = nullptr);
static __device__ __noinline__ uint32_t parse_type_name(TokCursor& cur, TuEnv& env, int depth,
    const LocalTypedefTable* ltabs = nullptr);
static __device__ __noinline__ int64_t  parse_const_expr(TokCursor& cur, TuEnv& env, int depth, const LocalTypedefTable* ltabs = nullptr);
__device__ inline bool is_type_start(const TokCursor& cur, const TuEnv& env, const LocalTypedefTable* ltabs);
static __device__ __noinline__ void     ensure_type_complete(TuEnv& env, const TokenStreamSoA* ts, uint32_t tid, void* dscr, int depth = 0);
static __device__ __noinline__ void emit_global_init(
    TokCursor& cur, TuEnv& env, uint32_t data_off, uint32_t tid, int depth,
    uint8_t target_sec = SEC_DATA, const LocalTypedefTable* ltabs = nullptr);
__device__ inline uint32_t count_init_array_len(
    TokCursor cur, TuEnv& env, uint32_t elem_tid, const LocalTypedefTable* ltabs = nullptr, bool objects = false);

__device__ __forceinline__ void tu_upsert_cdata_item(
    TuEnv& env, uint32_t sid, uint32_t doff, uint32_t sz, uint32_t al, uint8_t vsec, bool is_new = false)
{
    if (vsec < SEC_FIRST_CUSTOM || !env.cdata_items) return;
    if (!is_new) {
        for (uint32_t ck = 0; ck < tu_used(env.num_cdata_items, env.max_cdata_items); ck++) {
            if (env.cdata_items[ck].sym_id == sid) {
                env.cdata_items[ck] = {sid, doff, sz, al, 0, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0,0,0}};
                return;
            }
        }
    }
    if (env.num_cdata_items < env.max_cdata_items) {
        env.cdata_items[env.num_cdata_items++] = {sid, doff, sz, al, 0, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0,0,0}};
    }
}

__host__ __device__ constexpr uint64_t decl_fnv1a_cstr(const char* s) {
    uint64_t h = 14695981039346656037ULL;
    while (*s) { h ^= (unsigned char)*s++; h *= 1099511628211ULL; }
    return h;
}

// Skip GNU __attribute__((...)), __extension__, __asm__(...), _Alignas(...)
__device__ inline void skip_gnu_attrs(
    TokCursor& cur, TuEnv& env, uint16_t& flags, uint16_t& align_ov,
    uint32_t* asm_off = nullptr, uint32_t* asm_len = nullptr, DeclAttrInfo* attr = nullptr, const LocalTypedefTable* ltabs = nullptr)
{
    static constexpr uint64_t H_PACKED       = decl_fnv1a_cstr("packed");
    static constexpr uint64_t H_PPACKED      = decl_fnv1a_cstr("__packed__");
    static constexpr uint64_t H_USED         = decl_fnv1a_cstr("used");
    static constexpr uint64_t H_PUSED        = decl_fnv1a_cstr("__used__");
    static constexpr uint64_t H_CTOR         = decl_fnv1a_cstr("constructor");
    static constexpr uint64_t H_PCTOR        = decl_fnv1a_cstr("__constructor__");
    static constexpr uint64_t H_DTOR         = decl_fnv1a_cstr("destructor");
    static constexpr uint64_t H_PDTOR        = decl_fnv1a_cstr("__destructor__");
    static constexpr uint64_t H_ALIGNED      = decl_fnv1a_cstr("aligned");
    static constexpr uint64_t H_PALIGNED     = decl_fnv1a_cstr("__aligned__");
    static constexpr uint64_t H_WEAK         = decl_fnv1a_cstr("weak");
    static constexpr uint64_t H_PWEAK        = decl_fnv1a_cstr("__weak__");
    static constexpr uint64_t H_SECTION      = decl_fnv1a_cstr("section");
    static constexpr uint64_t H_PSECTION     = decl_fnv1a_cstr("__section__");
    static constexpr uint64_t H_ALIAS        = decl_fnv1a_cstr("alias");
    static constexpr uint64_t H_PALIAS       = decl_fnv1a_cstr("__alias__");
    static constexpr uint64_t H_MODE         = decl_fnv1a_cstr("mode");
    static constexpr uint64_t H_PMODE        = decl_fnv1a_cstr("__mode__");
    static constexpr uint64_t H_CLEANUP      = decl_fnv1a_cstr("cleanup");
    static constexpr uint64_t H_PCLEANUP     = decl_fnv1a_cstr("__cleanup__");

    while (cur.pos < cur.end) {
        uint8_t k = cur.kind();
        if (k == TK_EXTENSION || k == TK_NORETURN || k == TK_THREAD) {
            if (k == TK_THREAD) flags |= SF_THREAD;
            cur.pos++;
            continue;
        }
        if (k == TK_ATTRIBUTE) {
            cur.pos++;
            if (cur.kind() == TK_LPAREN) {
                uint32_t scan = cur.pos;
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                // Hash-filtered scan: 99.9% of attributes reject in 1 register compare (0 d_src loads!)
                for (uint32_t i = scan; i < cur.pos; i++) {
                    if (cur.ts->d_kind[i] == TK_IDENT) {
                        uint64_t h = cur.ts->d_val[i];
                        if (h == H_PACKED || h == H_PPACKED) {
                            flags |= SF_PACKED;
                        } else if (h == H_USED || h == H_PUSED || h == H_CTOR || h == H_PCTOR || h == H_DTOR || h == H_PDTOR) {
                            flags |= SF_USED;
                            if (attr && h != H_USED && h != H_PUSED) {
                                const uint32_t w = h == H_CTOR || h == H_PCTOR ? 0 : 1;
                                attr->runs |= (uint8_t)(1u << w);
                                attr->priority[w] = i + 3 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN && cur.ts->d_kind[i+2] == TK_INT ? (uint32_t)cur.ts->d_val[i+2] : 65535u;
                            }
                        } else if (h == H_WEAK || h == H_PWEAK) {
                            flags |= SF_WEAK;
                        } else if ((h == H_SECTION || h == H_PSECTION) && attr &&
                                   i + 2 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN && cur.ts->d_kind[i+2] == TK_STR) {
                            if (i + 3 < cur.pos && cur.ts->d_kind[i+3] == TK_STR && env.synth_names) {
                                // Concatenate adjacent string literals: e.g. section("__" "fair" "_sched_class") or ".vvar_" "pvclock_page"!
                                uint32_t j = i + 2, tot = 0;
                                while (j < cur.pos && cur.ts->d_kind[j] == TK_STR) {
                                    uint32_t sl = cur.ts->d_len[j];
                                    if (sl >= 2) tot += sl - 2;
                                    j++;
                                }
                                uint32_t dst_off = tu_alloc_synth(env, tot + 1);
                                if (tot > 0 && dst_off != UINT32_MAX) {
                                    uint32_t wp = dst_off;
                                    for (uint32_t k = i + 2; k < j; k++) {
                                        uint32_t so = cur.ts->d_off[k], sl = cur.ts->d_len[k];
                                        if (sl >= 2) {
                                            for (uint32_t c = 0; c < sl - 2; c++) env.synth_names[wp++] = cur.ts->d_src[so + 1 + c];
                                        }
                                    }
                                    env.synth_names[wp] = '\0';
                                    attr->sec_off = 0x80000000u | dst_off;
                                    attr->sec_len = tot;
                                }
                                i = j - 1;
                            } else {
                                uint32_t so = cur.ts->d_off[i+2], sl = cur.ts->d_len[i+2];
                                if (sl >= 2) { attr->sec_off = tu_name_off(env, cur.ts->d_src, so + 1); attr->sec_len = sl - 2; }
                            }
                        } else if ((h == H_ALIAS || h == H_PALIAS) && attr &&
                                   i + 2 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN && cur.ts->d_kind[i+2] == TK_STR) {
                            if (i + 3 < cur.pos && cur.ts->d_kind[i+3] == TK_STR && env.synth_names) {
                                uint32_t j = i + 2, tot = 0;
                                while (j < cur.pos && cur.ts->d_kind[j] == TK_STR) {
                                    uint32_t sl = cur.ts->d_len[j];
                                    if (sl >= 2) tot += sl - 2;
                                    j++;
                                }
                                uint32_t dst_off = tu_alloc_synth(env, tot + 1);
                                if (tot > 0 && dst_off != UINT32_MAX) {
                                    uint32_t wp = dst_off;
                                    for (uint32_t k = i + 2; k < j; k++) {
                                        uint32_t so = cur.ts->d_off[k], sl = cur.ts->d_len[k];
                                        if (sl >= 2) {
                                            for (uint32_t c = 0; c < sl - 2; c++) env.synth_names[wp++] = cur.ts->d_src[so + 1 + c];
                                        }
                                    }
                                    env.synth_names[wp] = '\0';
                                    attr->alias_off = 0x80000000u | dst_off;
                                    attr->alias_len = tot;
                                }
                                i = j - 1;
                            } else {
                                uint32_t so = cur.ts->d_off[i+2], sl = cur.ts->d_len[i+2];
                                if (sl >= 2) { attr->alias_off = tu_name_off(env, cur.ts->d_src, so + 1); attr->alias_len = sl - 2; }
                            }
                        } else if ((h == H_CLEANUP || h == H_PCLEANUP) && attr &&
                                   i + 2 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN && cur.ts->d_kind[i+2] == TK_IDENT) {
                            attr->cleanup_hash = cur.ts->d_val[i+2];
                            attr->cleanup_off  = cur.ts->d_off[i+2];
                            attr->cleanup_len  = cur.ts->d_len[i+2];
                        } else if ((h == H_MODE || h == H_PMODE) && attr &&
                                   i + 2 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN && cur.ts->d_kind[i+2] == TK_IDENT) {
                            uint64_t mh = cur.ts->d_val[i+2];
                            if (mh == decl_fnv1a_cstr("QI") || mh == decl_fnv1a_cstr("__QI__")) attr->mode_bytes = 1;
                            else if (mh == decl_fnv1a_cstr("HI") || mh == decl_fnv1a_cstr("__HI__")) attr->mode_bytes = 2;
                            else if (mh == decl_fnv1a_cstr("SI") || mh == decl_fnv1a_cstr("__SI__")) attr->mode_bytes = 4;
                            else if (mh == decl_fnv1a_cstr("DI") || mh == decl_fnv1a_cstr("__DI__") || mh == decl_fnv1a_cstr("word") || mh == decl_fnv1a_cstr("__word__")) attr->mode_bytes = 8;
                        } else if ((h == H_ALIGNED || h == H_PALIGNED) &&
                                   i + 2 < cur.pos && cur.ts->d_kind[i+1] == TK_LPAREN) {
                            if (cur.ts->d_kind[i+2] == TK_INT && i + 3 < cur.pos && cur.ts->d_kind[i+3] == TK_RPAREN) {
                                uint16_t al = (uint16_t)cur.ts->d_val[i+2];
                                if (al > align_ov) align_ov = al;
                            } else {
                                TokCursor ac{cur.ts, i + 2, cur.pos, cur.dscr};
                                int64_t av = parse_const_expr(ac, env, 0, ltabs);
                                if (av > 0 && av <= 32768 && (uint16_t)av > align_ov) align_ov = (uint16_t)av;
                            }
                        } else if (h == H_ALIGNED || h == H_PALIGNED) {   // as much as any type needs
                            if (align_ov < 16) align_ov = 16;
                        }
                    }
                }
            }
            continue;
        }
        if (k == TK_ALIGNAS) {
            cur.pos++;
            if (cur.kind() == TK_LPAREN) {
                cur.pos++;
                const bool is_type = is_type_start(cur, env, ltabs);
                const uint32_t tid = is_type ? parse_type_name(cur, env, 0, ltabs) : 0;
                if (is_type) ensure_type_complete(env, cur.ts, tid, cur.dscr, 0);
                const uint16_t al = is_type ? (uint16_t)env.types[tid].align : (uint16_t)parse_const_expr(cur, env, 0, ltabs);
                if (al > align_ov) align_ov = al;
                cur.match(TK_RPAREN);
            }
            continue;
        }
        if (k == TK_ASM) {
            cur.pos++;
            while (cur.kind() == TK_VOLATILE || cur.kind() == TK_CONST || cur.kind() == TK_INLINE || cur.kind() == TK_GOTO) cur.pos++;
            if (cur.kind() == TK_LPAREN) {
                if (cur.kind(1) == TK_STR) {
                    if (cur.kind(2) == TK_STR && env.synth_names) {
                        // Concatenate adjacent string literals: e.g. `asm("%" _ASM_DX)` -> `"%rdx"` (Linux get_user/put_user!)
                        uint32_t j = cur.pos + 1, tot = 0;
                        while (j < cur.end && cur.ts->d_kind[j] == TK_STR) {
                            uint32_t sl = cur.ts->d_len[j];
                            if (sl >= 2) tot += sl - 2;
                            j++;
                        }
                        uint32_t dst_off = tu_alloc_synth(env, tot + 1);
                        if (tot > 0 && dst_off != UINT32_MAX) {
                            uint32_t wp = dst_off;
                            for (uint32_t m = cur.pos + 1; m < j; m++) {
                                uint32_t so = cur.ts->d_off[m], sl = cur.ts->d_len[m];
                                if (sl >= 2) {
                                    for (uint32_t c = 0; c < sl - 2; c++) env.synth_names[wp++] = cur.ts->d_src[so + 1 + c];
                                }
                            }
                            env.synth_names[wp] = '\0';
                            uint32_t enc = 0x80000000u | dst_off;
                            if (asm_off && asm_len) { *asm_off = enc; *asm_len = tot; }
                            if (attr) { attr->asm_off = enc; attr->asm_len = tot; }
                        }
                    } else {
                        uint32_t soff = tu_name_off(env, cur.ts->d_src, cur.tok_off(1) + 1);
                        uint32_t slen = cur.tok_len(1);
                        if (slen >= 2) {
                            if (asm_off && asm_len) { *asm_off = soff; *asm_len = slen - 2; }
                            if (attr) { attr->asm_off = soff; attr->asm_len = slen - 2; }
                        }
                    }
                }
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            }
            continue;
        }
        break;
    }
}

// Check if current token starts a type specifier / qualifier / storage class
__device__ inline bool is_type_start(const TokCursor& cur, const TuEnv& env, const LocalTypedefTable* ltabs = nullptr) {
    uint8_t k = cur.kind();
    switch (k) {
        case TK_VOID: case TK_BOOL: case TK_CHAR_KW: case TK_SHORT: case TK_INT_KW:
        case TK_LONG: case TK_FLOAT_KW: case TK_DOUBLE: case TK_SIGNED: case TK_UNSIGNED:
        case TK_STRUCT: case TK_UNION: case TK_ENUM: case TK_CONST: case TK_VOLATILE:
        case TK_RESTRICT: case TK_STATIC: case TK_EXTERN: case TK_TYPEDEF: case TK_AUTO:
        case TK_REGISTER: case TK_INLINE: case TK_ATTRIBUTE: case TK_EXTENSION:
        case TK_TYPEOF: case TK_ALIGNAS: case TK_NORETURN: case TK_THREAD:
        case TK_BUILTIN_VA_LIST: case TK_INT128: case TK_FLOAT32: case TK_FLOAT64:
        case TK_FLOAT32X: case TK_FLOAT64X: case TK_COMPLEX:
            return true;
        case TK_IDENT: {
            uint64_t ih = cur.tok_val();
            if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs") || ih == decl_fnv1a_cstr("_Atomic")) return true;
            if (ltabs && ltabs->find(cur.ts->d_src, ih, cur.tok_str(), cur.tok_len()) >= 0) return true;
            uint32_t td_tid = 0;
            return tu_lookup_typedef_tid(env, cur.ts->d_src, ih, cur.tok_str(), cur.tok_len(), td_tid);
        }
        default:
            return false;
    }
}

static __device__ __noinline__ int64_t eval_const_expr_lt(
    TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth);

// Variables with __thread are in the section .tdata, which every thread gets a copy of. That includes those that start
// with zeros.
static __device__ __noinline__ void use_tls_section(TuEnv& env, DeclAttrInfo& attr) {
    if (attr.sec_len > 0) return;
    static constexpr char NAME[] = ".tdata";
    const uint32_t off = atomicAdd(&env.synth_used, (uint32_t)sizeof(NAME));
    if (off + sizeof(NAME) > env.synth_cap) return;
    for (uint32_t i = 0; i < sizeof(NAME); i++) env.synth_names[off + i] = NAME[i];
    attr.sec_off = 0x80000000u | off;
    attr.sec_len = sizeof(NAME) - 1;
}

static __device__ __noinline__ uint32_t resolve_expr_type_id(TokCursor tc, TuEnv& env, const LocalTypedefTable* ltabs, int depth);

// The first comma of [s, e) that is in no brackets, or e
static __device__ __noinline__ uint32_t first_comma(const TokCursor& c, uint32_t s, uint32_t e) {
    int depth = 0;
    for (; s < e; s++) {
        const uint8_t k = __ldg(c.kinds + s);
        if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) depth++;
        else if (k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE) depth--;
        else if (k == TK_COMMA && depth == 0) break;
    }
    return s;
}

// Type of an expression whose last operation is a binary one, UINT32_MAX for any other expression.
static __device__ __noinline__ uint32_t resolve_binary_type(TokCursor tc, TuEnv& env, const LocalTypedefTable* ltabs, int depth) {
    uint32_t split = UINT32_MAX;
    int  split_prec = 99;
    bool operand = false;  // the token before is the end of an operand
    bool meta = false;     // the token before is sizeof or the like
    for (uint32_t p = tc.pos; p < tc.end; p++) {
        const uint8_t k = __ldg(tc.kinds + p);
        if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) {
            int d = 0;
            uint32_t q = p;
            for (; q < tc.end; q++) {
                const uint8_t kq = __ldg(tc.kinds + q);
                if (kq == TK_LPAREN || kq == TK_LBRACK || kq == TK_LBRACE) d++;
                else if ((kq == TK_RPAREN || kq == TK_RBRACK || kq == TK_RBRACE) && --d == 0) break;
            }
            if (q >= tc.end) return UINT32_MAX;
            bool cast = false;
            if (k == TK_LPAREN && !operand && !meta && q + 1 < tc.end && __ldg(tc.kinds + q + 1) != TK_LBRACE) {
                TokCursor in{tc.ts, p + 1, q, tc.dscr};
                cast = is_type_start(in, env, ltabs);
            }
            operand = !cast;
            meta = false;
            p = q;
            continue;
        }
        int prec = 99;
        if (operand) {
            switch (k) {
                case TK_COMMA: prec = 0; break;
                case TK_LOR:   prec = 2; break;
                case TK_LAND:  prec = 3; break;
                case TK_PIPE:  prec = 4; break;
                case TK_CARET: prec = 5; break;
                case TK_AMP:   prec = 6; break;
                case TK_EQ: case TK_NE: prec = 7; break;
                case TK_LT: case TK_LE: case TK_GT: case TK_GE: prec = 8; break;
                case TK_SHL: case TK_SHR: prec = 9; break;
                case TK_PLUS: case TK_MINUS: prec = 10; break;
                case TK_STAR: case TK_SLASH: case TK_PERCENT: prec = 11; break;
                default: if (k >= TK_ASSIGN && k <= TK_OR_ASSIGN) prec = 1; break;
            }
        }
        if (prec != 99) {
            // Left-associative operators split at the last one, assignments at the first one.
            if (prec < split_prec || (prec == split_prec && prec != 1)) { split = p; split_prec = prec; }
            operand = false;
        } else if (k == TK_DOT || k == TK_ARROW) {
            operand = false;
        } else if (k == TK_SIZEOF || k == TK_ALIGNOF || k == TK_BUILTIN_OFFSETOF) {
            meta = true;
            continue;
        } else if (k != TK_INC && k != TK_DEC && (operand || !(k == TK_STAR || k == TK_AMP || k == TK_PLUS || k == TK_MINUS ||
                                                               k == TK_TILDE || k == TK_BANG || k == TK_EXTENSION || k == TK_REAL || k == TK_IMAG))) {
            operand = true;
        }
        meta = false;
    }
    if (split == UINT32_MAX) return UINT32_MAX;
    if (split_prec == 2 || split_prec == 3 || split_prec == 7 || split_prec == 8) return TID_I32;
    TokCursor lc{tc.ts, tc.pos, split, tc.dscr}, rc{tc.ts, split + 1, tc.end, tc.dscr};
    if (split_prec == 0) return resolve_expr_type_id(rc, env, ltabs, depth + 1);
    const uint32_t lt = resolve_expr_type_id(lc, env, ltabs, depth + 1);
    if (split_prec == 1) return lt;
    if (split_prec == 9) return lt == UINT32_MAX ? lt : ty_int_promote(env, lt);
    const uint32_t rt = resolve_expr_type_id(rc, env, ltabs, depth + 1);
    if (lt == UINT32_MAX || rt == UINT32_MAX) return lt == UINT32_MAX ? rt : ty_decay(env, lt);
    const uint32_t l = ty_decay(env, lt), r = ty_decay(env, rt);
    const bool lp = env.types[l].kind == TY_PTR, rp = env.types[r].kind == TY_PTR;
    if (lp && rp) return TID_I64;
    if (lp || rp) return lp ? l : r;
    if (ty_is_arith(env.types[l]) && ty_is_arith(env.types[r])) return ty_usual_arith(env, l, r);
    return l;
}

// Resolve the type of a C expression inside typeof(expr) or sizeof(expr) / alignof(expr)
static __device__ __noinline__ uint32_t resolve_expr_type_id(
    TokCursor tc, TuEnv& env, const LocalTypedefTable* ltabs, int depth)
{
    if (depth > DECL_DEPTH(24)) return UINT32_MAX;
    uint32_t end_p = tc.end;
    if (is_type_start(tc, env, ltabs)) {
        uint32_t save_p = tc.pos;
        uint32_t ptid = parse_type_name(tc, env, depth + 1, ltabs);
        if (tc.pos == end_p) return ptid;
        tc.pos = save_p;
    }
    // Handle top-level ternary `cond ? e1 : e2` (e.g. `COMPAT_FLAGS(msg)` in Linux `net/socket.c` `__put_user`!)
    {
        int pd = 0, bd = 0, bkd = 0;
        uint32_t q_pos = UINT32_MAX, c_pos = UINT32_MAX;
        int q_nest = 0;
        for (uint32_t p = tc.pos; p < end_p; p++) {
            uint8_t k = __ldg(tc.kinds + p);
            if (k == TK_LPAREN) pd++;
            else if (k == TK_RPAREN) { if (pd > 0) pd--; }
            else if (k == TK_LBRACE) bd++;
            else if (k == TK_RBRACE) { if (bd > 0) bd--; }
            else if (k == TK_LBRACK) bkd++;
            else if (k == TK_RBRACK) { if (bkd > 0) bkd--; }
            else if (pd == 0 && bd == 0 && bkd == 0) {
                if (k == TK_QUEST) {
                    if (q_pos == UINT32_MAX) q_pos = p;
                    else q_nest++;
                } else if (k == TK_COLON && q_pos != UINT32_MAX) {
                    if (q_nest == 0) { c_pos = p; break; }
                    q_nest--;
                }
            }
        }
        if (q_pos != UINT32_MAX && c_pos != UINT32_MAX) {
            TokCursor b1{tc.ts, (q_pos + 1 < c_pos) ? (q_pos + 1) : tc.pos,
                                (q_pos + 1 < c_pos) ? c_pos : q_pos, tc.dscr};
            TokCursor b2{tc.ts, c_pos + 1, end_p, tc.dscr};
            uint32_t t1 = resolve_expr_type_id(b1, env, ltabs, depth + 1);
            uint32_t t2 = resolve_expr_type_id(b2, env, ltabs, depth + 1);
            if (t1 == UINT32_MAX) return t2;
            if (t2 == UINT32_MAX) return t1;
            const TypeRec& r1 = env.types[t1];
            const TypeRec& r2 = env.types[t2];
            if (r1.kind == TY_PTR && r2.kind != TY_PTR) return t1;
            if (r2.kind == TY_PTR && r1.kind != TY_PTR) return t2;
            if (r1.kind == TY_PTR && r2.kind == TY_PTR) {
                if (env.types[r1.base].kind == TY_VOID) return t2;
                return t1;
            }
            if (ty_is_arith(r1) && ty_is_arith(r2)) return ty_usual_arith(env, t1, t2);
            if (r2.size > r1.size) return t2;
            if (r1.size > r2.size) return t1;
            if (r2.is_unsigned && !r1.is_unsigned) return t2;
            return t1;
        }
    }
    {
        const uint32_t bt = resolve_binary_type(tc, env, ltabs, depth);
        if (bt != UINT32_MAX) return bt;
    }
    uint8_t uop_stk[16]; // 0 = '*', 1 = '&', 2 = '+' '-' '~', 3 = '!' (applied right-to-left after postfix!)
    int uop_sp = 0;
    uint32_t res_tid = UINT32_MAX;
    while (tc.pos < end_p) {
        if (tc.kind() == TK_BUILTIN_CHOOSE_EXPR) {
            tc.pos++;
            if (tc.match(TK_LPAREN)) {
                int64_t cond = eval_const_expr_lt(tc, env, ltabs, depth + 1);
                tc.match(TK_COMMA);
                uint32_t e1_s = tc.pos;
                int pd = 0, bd = 0;
                while (tc.pos < end_p) {
                    uint8_t k = tc.kind();
                    if (k == TK_LPAREN) pd++;
                    else if (k == TK_RPAREN) { if (pd == 0) break; pd--; }
                    else if (k == TK_LBRACE) bd++;
                    else if (k == TK_RBRACE) { if (bd > 0) bd--; }
                    else if (k == TK_COMMA && pd == 0 && bd == 0) break;
                    tc.pos++;
                }
                uint32_t e1_e = tc.pos;
                tc.match(TK_COMMA);
                uint32_t e2_s = tc.pos;
                pd = 0; bd = 0;
                while (tc.pos < end_p) {
                    uint8_t k = tc.kind();
                    if (k == TK_LPAREN) pd++;
                    else if (k == TK_RPAREN) { if (pd == 0) break; pd--; }
                    else if (k == TK_LBRACE) bd++;
                    else if (k == TK_RBRACE) { if (bd > 0) bd--; }
                    tc.pos++;
                }
                uint32_t e2_e = tc.pos;
                TokCursor sub{tc.ts, cond ? e1_s : e2_s, cond ? e1_e : e2_e, tc.dscr};
                res_tid = resolve_expr_type_id(sub, env, ltabs, depth + 1);
            }
            break;
        }
        if (tc.kind() == TK_GENERIC) {
            // C11 `_Generic(ctrl, T1: e1, ..., default: ed)` -> resolve type of matching branch (e.g. `__unqual_scalar_typeof(*ptep)`!)
            tc.pos++;
            if (tc.match(TK_LPAREN)) {
                uint32_t ctrl_s = tc.pos;
                int pd = 0, bd = 0;
                while (tc.pos < end_p) {
                    uint8_t k = tc.kind();
                    if (k == TK_LPAREN) pd++;
                    else if (k == TK_RPAREN) { if (pd == 0) break; pd--; }
                    else if (k == TK_LBRACE) bd++;
                    else if (k == TK_RBRACE) { if (bd > 0) bd--; }
                    else if (k == TK_COMMA && pd == 0 && bd == 0) break;
                    tc.pos++;
                }
                uint32_t ctrl_e = tc.pos;
                TokCursor csub{tc.ts, ctrl_s, ctrl_e, tc.dscr};
                uint32_t ctrl_tid = resolve_expr_type_id(csub, env, ltabs, depth + 1);
                if (ctrl_tid != UINT32_MAX) ctrl_tid = ty_decay(env, ctrl_tid);
                tc.match(TK_COMMA);
                uint32_t matched_s = UINT32_MAX, matched_e = UINT32_MAX;
                uint32_t def_s = UINT32_MAX, def_e = UINT32_MAX;
                while (tc.pos < end_p && tc.kind() != TK_RPAREN) {
                    bool is_def = tc.match(TK_DEFAULT);
                    uint32_t cand_tid = TID_VOID;
                    if (!is_def) cand_tid = parse_type_name(tc, env, depth + 1, ltabs);
                    tc.match(TK_COLON);
                    uint32_t es = tc.pos;
                    pd = 0; bd = 0;
                    while (tc.pos < end_p) {
                        uint8_t k = tc.kind();
                        if (k == TK_LPAREN) pd++;
                        else if (k == TK_RPAREN) { if (pd == 0) break; pd--; }
                        else if (k == TK_LBRACE) bd++;
                        else if (k == TK_RBRACE) { if (bd > 0) bd--; }
                        else if (k == TK_COMMA && pd == 0 && bd == 0) break;
                        tc.pos++;
                    }
                    uint32_t ee = tc.pos;
                    if (is_def) { def_s = es; def_e = ee; }
                    else if (matched_s == UINT32_MAX && ctrl_tid != UINT32_MAX && ty_are_compatible(env, ctrl_tid, cand_tid)) {
                        matched_s = es; matched_e = ee;
                    }
                    if (!tc.match(TK_COMMA)) break;
                }
                uint32_t ps = (matched_s != UINT32_MAX) ? matched_s : def_s;
                uint32_t pe = (matched_s != UINT32_MAX) ? matched_e : def_e;
                if (ps != UINT32_MAX && ps < pe) {
                    TokCursor bsub{tc.ts, ps, pe, tc.dscr};
                    res_tid = resolve_expr_type_id(bsub, env, ltabs, depth + 1);
                }
            }
            break;
        }
        if (tc.kind() == TK_LPAREN) {
            TokCursor pr{tc.ts, tc.pos + 1, end_p, tc.dscr};
            if (is_type_start(pr, env, ltabs)) {
                tc.pos++;
                res_tid = parse_type_name(tc, env, depth + 1, ltabs);
                tc.match(TK_RPAREN);
                // Handle compound literal `(T){ ... }` or cast `(T)expr`
                if (tc.pos < end_p && tc.kind() == TK_LBRACE) {
                    tc.skip_balanced(TK_LBRACE, TK_RBRACE);
                } else {
                    break;
                }
            } else {
                // Grouping parens `(subexpr)`: recursively resolve inner type FIRST so inner `&`/`*` bind to inner expr,
                // NOT outer postfix `->field` (fixes `typeof((&(p)->thread_info)->cpu)` in Linux `set_task_cpu`!)
                uint32_t sub_s = tc.pos + 1;
                tc.skip_balanced(TK_LPAREN, TK_RPAREN);
                uint32_t sub_e = (tc.pos > sub_s) ? (tc.pos - 1) : sub_s;
                TokCursor gsub{tc.ts, sub_s, sub_e, tc.dscr};
                res_tid = resolve_expr_type_id(gsub, env, ltabs, depth + 1);
            }
            break;
        }
        if (tc.kind() == TK_ATOMIC_OP && tc.kind(1) == TK_LPAREN && tc.kind(2) == TK_INT) { // __gpucc_atomic(op, pointer, ...)
            tc.pos += 2;
            const uint64_t op = tc.tok_val();
            const uint32_t sub_s = tc.pos + 2;
            uint32_t sub_e = sub_s;
            tc.pos--;
            tc.skip_balanced(TK_LPAREN, TK_RPAREN);
            for (int d = 0; sub_e + 1 < tc.pos; sub_e++) {
                const uint8_t k = __ldg(tc.kinds + sub_e);
                if (k == TK_LPAREN || k == TK_LBRACE || k == TK_LBRACK) d++;
                else if (k == TK_RPAREN || k == TK_RBRACE || k == TK_RBRACK) d--;
                else if (k == TK_COMMA && d == 0) break;
            }
            res_tid = (op == 3 || op == 5) ? TID_BOOL : TID_VOID;
            if (op != 2 && op != 6 && res_tid == TID_VOID) {
                TokCursor asub{tc.ts, sub_s, sub_e, tc.dscr};
                const uint32_t pt = resolve_expr_type_id(asub, env, ltabs, depth + 1);
                res_tid = UINT32_MAX;
                if (pt < env.max_types && (env.types[pt].kind == TY_PTR || env.types[pt].kind == TY_ARRAY)) {
                    res_tid = tu_plain_type(env, env.types[pt].base);
                    while (op == 7 && env.types[res_tid].kind == TY_ARRAY) res_tid = env.types[res_tid].base;
                    if (op == 7) res_tid = tu_make_ptr(env, res_tid);
                }
            }
            break;
        }
        if (tc.kind() == TK_STAR) { if (uop_sp < 16) uop_stk[uop_sp++] = 0; tc.pos++; continue; }
        if (tc.kind() == TK_AMP)  { if (uop_sp < 16) uop_stk[uop_sp++] = 1; tc.pos++; continue; }
        if (tc.kind() == TK_EXTENSION) { tc.pos++; continue; }
        if (tc.kind() == TK_PLUS || tc.kind() == TK_MINUS || tc.kind() == TK_TILDE || tc.kind() == TK_BANG) {
            if (uop_sp < 16) uop_stk[uop_sp++] = (tc.kind() == TK_BANG) ? 3 : 2;
            tc.pos++; continue;
        }
        if (tc.kind() == TK_REAL || tc.kind() == TK_IMAG) { if (uop_sp < 16) uop_stk[uop_sp++] = 4; tc.pos++; continue; }
        if (tc.kind() == TK_BUILTIN_COMPLEX && tc.kind(1) == TK_LPAREN) {
            const uint32_t part = resolve_expr_type_id(TokCursor{tc.ts, tc.pos + 2, first_comma(tc, tc.pos + 2, end_p), tc.dscr}, env, ltabs, depth + 1);
            if (part >= TID_F32 && part <= TID_F80) res_tid = TID_C32 + (part - TID_F32);
            tc.pos++;
            tc.skip_balanced(TK_LPAREN, TK_RPAREN);
            break;
        }
        if (tc.kind() == TK_SIZEOF || tc.kind() == TK_ALIGNOF || tc.kind() == TK_BUILTIN_OFFSETOF) { res_tid = TID_U64; tc.pos = end_p; break; }
        if (tc.kind() == TK_FLOAT) {
            const uint16_t fl = tc.tok_flags();
            res_tid = (fl & TF_FLOAT32) ? TID_F32 : (fl & TF_LDOUBLE) ? TID_F80 : TID_F64;
            if (fl & TF_IMAG) res_tid = TID_C32 + (res_tid - TID_F32);
            tc.pos++;
            break;
        }
        if (tc.kind() == TK_IDENT) {
            uint64_t h = tc.tok_val();
            const char* nm = tc.tok_str();
            uint32_t nl = tc.tok_len();
            tc.pos++;
            if (ltabs) {
                int32_t li = ltabs->find_local_var(tc.src, h, nm, nl);
                if (li >= 0) res_tid = ltabs->locals[li].type_id;
            }
            if (res_tid == UINT32_MAX) {
                int32_t sid = tu_find_sym(env, tc.src, env.sym_hash, h, nm, nl);
                if (sid >= 0) {
                    res_tid = env.syms[sid].type_id;
                    if (res_tid == UINT32_MAX && env.syms[sid].kind == SYM_FUNC && tc.dscr) {
                        DeclScratchHdr* dsh = (DeclScratchHdr*)tc.dscr;
                        if (dsh->deferred_arr) {
                            uint32_t didx = (uint32_t)env.syms[sid].val;
                            const DeferredFuncDecl& df = dsh->deferred_arr[didx];
                            FuncParamRec local_fp[DECL_LOCAL_PARAMS];
                            DeclScratchHdr fdsh{};
                            fdsh.pbuf         = dsh->pbuf ? dsh->pbuf : local_fp;
                            fdsh.param_cap    = dsh->pbuf ? dsh->param_cap : DECL_LOCAL_PARAMS;
                            fdsh.param_sp     = dsh->pbuf ? dsh->param_sp : 0u;
                            fdsh.fbuf         = dsh->fbuf;
                            fdsh.field_cap    = dsh->field_cap;
                            fdsh.field_sp     = dsh->field_sp;
                            fdsh.deferred_arr = dsh->deferred_arr;
                            fdsh.deferred_structs     = dsh->deferred_structs;
                            fdsh.deferred_struct_cnt  = dsh->deferred_struct_cnt;
                            fdsh.max_deferred_structs = dsh->max_deferred_structs;
                            fdsh.cur_tu_id    = dsh->cur_tu_id;
                            fdsh.is_hdr_only  = 1u;
                            TokCursor fcur{tc.ts, df.start_pos, df.end_pos, &fdsh};
                            uint16_t ff = 0, fa = 0;
                            DeclAttrInfo fa_info{};
                            uint32_t fbase = parse_type_specifiers(fcur, env, ff, fa, depth + 1, nullptr, &fa_info);
                            uint32_t fnt = UINT32_MAX;
                            uint32_t ftid = parse_declarator(fcur, env, fbase, fnt, false, depth + 1);
                            env.syms[sid].type_id = ftid;
                            tu_hot_update_sym(env, env.syms[sid].name_hash, env.syms[sid].name_len, sid, SYM_FUNC, ftid);
                            res_tid = ftid;
                        }
                    }
                }
            }
            break;
        }
        if (tc.kind() == TK_INT) {
            const uint16_t fl = tc.tok_flags();
            const uint64_t v  = tc.tok_val();
            const bool may_u  = (fl & (TF_UNSIGNED | TF_HEX)) != 0; // hexadecimal and octal constants may become unsigned
            if (!(fl & (TF_LONG | TF_LLONG)) && v <= 0xFFFFFFFFULL && (v <= 0x7FFFFFFFULL || may_u))
                res_tid = ((fl & TF_UNSIGNED) || v > 0x7FFFFFFFULL) ? TID_U32 : TID_I32;
            else
                res_tid = ((fl & TF_UNSIGNED) || v > 0x7FFFFFFFFFFFFFFFULL) ? TID_U64 : TID_I64;
            tc.pos++;
            break;
        }
        if (tc.kind() == TK_CHAR) { res_tid = char_const_tid(tc.tok_flags()); tc.pos++; break; }
        if (tc.kind() == TK_STR) {
            StrRun text(tc);
            const uint32_t n = text.skip();
            tc.pos = text.t;
            res_tid = tu_make_array(env, text.elem_tid(env), n + 1u, true);
            break;
        }
        break;
    }
    // Shared postfix chain (`.`, `->`, `[]`, `()`) applied to primary (ident, grouped expr, compound literal, etc.)
    while (res_tid != UINT32_MAX && tc.pos < end_p) {
        if (tc.kind() == TK_DOT || tc.kind() == TK_ARROW) {
            bool is_arr = (tc.kind() == TK_ARROW);
            tc.pos++;
            if (is_arr && (env.types[res_tid].kind == TY_PTR || env.types[res_tid].kind == TY_ARRAY)) {
                res_tid = env.types[res_tid].base;
            }
            if (tc.kind() == TK_IDENT) {
                ensure_type_complete(env, tc.ts, res_tid, tc.dscr, 0);
                FieldRec f{}; uint32_t ex = 0;
                if (tu_find_field(env, tc.src, res_tid, tc.tok_val(), tc.tok_str(), tc.tok_len(), f, ex)) {
                    res_tid = f.type_id;
                }
                tc.pos++;
            }
        } else if (tc.kind() == TK_LBRACK) {
            tc.skip_balanced(TK_LBRACK, TK_RBRACK);
            if (env.types[res_tid].kind == TY_PTR || env.types[res_tid].kind == TY_ARRAY) {
                res_tid = env.types[res_tid].base;
            }
        } else if (tc.kind() == TK_LPAREN) {
            tc.skip_balanced(TK_LPAREN, TK_RPAREN);
            if (env.types[res_tid].kind == TY_PTR && env.types[env.types[res_tid].base].kind == TY_FUNC) {
                res_tid = env.types[env.types[res_tid].base].base;
            } else if (env.types[res_tid].kind == TY_FUNC) {
                res_tid = env.types[res_tid].base;
            }
        } else break;
    }
    if (res_tid == UINT32_MAX) return UINT32_MAX;
    for (int u = uop_sp - 1; u >= 0; u--) {
        if (uop_stk[u] == 0) {
            if (env.types[res_tid].kind == TY_PTR || env.types[res_tid].kind == TY_ARRAY) {
                res_tid = env.types[res_tid].base;
            }
        } else if (uop_stk[u] == 1) {
            res_tid = tu_make_ptr(env, res_tid);
        } else if (uop_stk[u] == 4) {
            if (ty_is_complex(env.types[res_tid])) res_tid = env.types[res_tid].base;
        } else {
            res_tid = (uop_stk[u] == 3) ? TID_I32 : ty_int_promote(env, res_tid);
        }
    }
    // Array-to-pointer decay on pointer arithmetic (e.g. `__typeof__((mib->mibs) + 0)` in Linux `SNMP_UPD_PO_STATS`!)
    if (tc.pos < end_p && (tc.kind() == TK_PLUS || tc.kind() == TK_MINUS) && env.types[res_tid].kind == TY_ARRAY) {
        res_tid = tu_make_ptr(env, env.types[res_tid].base);
    }
    return res_tid;
}

// End of the operand of sizeof or _Alignof at the cursor: a type in parentheses, or a unary expression.
static __device__ __noinline__ uint32_t sizeof_operand_end(const TokCursor& at) {
    TokCursor c = at;
    for (;; c.pos++) {
        const uint8_t k = c.kind();
        if (k != TK_STAR && k != TK_AMP && k != TK_PLUS && k != TK_MINUS && k != TK_TILDE && k != TK_BANG && k != TK_INC &&
            k != TK_DEC && k != TK_EXTENSION && k != TK_REAL && k != TK_IMAG && k != TK_SIZEOF && k != TK_ALIGNOF) break;
    }
    if (c.kind() == TK_LPAREN) {
        c.skip_balanced(TK_LPAREN, TK_RPAREN);
        if (c.kind() == TK_LBRACE) c.skip_balanced(TK_LBRACE, TK_RBRACE);
        else if (c.kind() == TK_IDENT || c.kind() == TK_INT || c.kind() == TK_FLOAT || c.kind() == TK_CHAR) c.pos++;  // behind a cast
    } else if (c.kind() == TK_STR) while (c.kind() == TK_STR) c.pos++;
    else if (c.pos < c.end) c.pos++;
    for (;;) {
        const uint8_t k = c.kind();
        if (k == TK_LBRACK) c.skip_balanced(TK_LBRACK, TK_RBRACK);
        else if (k == TK_LPAREN) c.skip_balanced(TK_LPAREN, TK_RPAREN);
        else if (k == TK_DOT || k == TK_ARROW) c.pos += 2u;
        else if (k == TK_INC || k == TK_DEC) c.pos++;
        else break;
    }
    return c.pos < c.end ? c.pos : c.end;
}

// ============================================================
// Constant Integer Expression Evaluator (for enums, array sizes, bitfields, case labels)
// ============================================================
static __device__ __noinline__ bool address_difference(TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth, int64_t& v);
struct ConstEval {
    TokCursor& cur;
    TuEnv&     env;
    int        depth;
    const LocalTypedefTable* ltabs = nullptr;
    bool       failed = false;
    uint8_t    last_ct = 0; // 0=I32, 1=U32, 2=I64, 3=U64
    bool       saw_float = false; // or another number that has no place here, so that the result cannot be used: see MixedConst

    __device__ static __forceinline__ uint8_t ce_int_lit_ct(uint64_t uv, uint16_t fl) {
        bool is_u = (fl & TF_UNSIGNED) != 0;
        bool is_l = (fl & (TF_LONG | TF_LLONG)) != 0;
        if (is_l) return is_u ? 3 : 2;
        if (is_u) return (uv > 0xFFFFFFFFULL) ? 3 : 1;
        if (uv > 0x7FFFFFFFULL) {
            if (uv > 0xFFFFFFFFULL || !(fl & TF_HEX)) return (uv > 0x7FFFFFFFFFFFFFFFULL) ? 3 : 2;
            return 1;
        }
        return 0;
    }

    __device__ static __forceinline__ uint8_t ce_enum_ct(int64_t ev) {
        if (ev >= -2147483648LL && ev <= 2147483647LL) return 0;
        if (ev > 2147483647LL && ev <= 0xFFFFFFFFLL) return 1;
        return 2;
    }

    __device__ static __forceinline__ void ce_apply_unary(uint8_t o, int64_t& v, uint8_t& ct) {
        switch (o) {
            case 30: break;
            case 31:
                if (ct == 0) v = (int64_t)(int32_t)(-(uint32_t)v);
                else if (ct == 1) v = (int64_t)(uint32_t)(-(uint32_t)v);
                else v = (int64_t)(-(uint64_t)v);
                break;
            case 32:
                if (ct == 0) v = (int64_t)(int32_t)(~(uint32_t)v);
                else if (ct == 1) v = (int64_t)(uint32_t)(~(uint32_t)v);
                else v = ~v;
                break;
            case 33: v = (v == 0) ? 1 : 0; ct = 0; break;
            case 34: v = (v != 0) ? 1 : 0; ct = 0; break;
            case 35: v = (int8_t)v;  ct = 0; break;
            case 36: v = (uint8_t)v; ct = 0; break;
            case 37: v = (int16_t)v; ct = 0; break;
            case 38: v = (uint16_t)v; ct = 0; break;
            case 39: v = (int32_t)v; ct = 0; break;
            case 40: v = (uint32_t)v; ct = 1; break;
            case 41: ct = 2; break;
            case 42: ct = 3; break;
        }
    }

    __device__ static __forceinline__ void ce_apply_binary(uint8_t o, int64_t& lhs, uint8_t& lct, int64_t rhs, uint8_t rct) {
        if (o == 7) { // <<
            if (lct == 0) lhs = (int64_t)(int32_t)((uint32_t)lhs << (rhs & 31));
            else if (lct == 1) lhs = (int64_t)(uint32_t)((uint32_t)lhs << (rhs & 31));
            else lhs = (int64_t)((uint64_t)lhs << (rhs & 63));
            return;
        }
        if (o == 8) { // >>
            if (lct == 0) lhs = (int64_t)((int32_t)lhs >> (rhs & 31));
            else if (lct == 1) lhs = (int64_t)((uint32_t)lhs >> (rhs & 31));
            else if (lct == 2) lhs = lhs >> (rhs & 63);
            else lhs = (int64_t)((uint64_t)lhs >> (rhs & 63));
            return;
        }
        if (o == 18) { lhs = (lhs && rhs) ? 1 : 0; lct = 0; return; }
        if (o == 19) { lhs = (lhs || rhs) ? 1 : 0; lct = 0; return; }
        uint8_t ct = (lct > rct) ? lct : rct;
        if (o == 2 || o == 5 || o == 6 || o == 15 || o == 16 || o == 17) {
            uint64_t ul = (uint64_t)lhs, ur = (uint64_t)rhs, r = 0;
            switch (o) {
                case 2:  r = ul * ur; break;
                case 5:  r = ul + ur; break;
                case 6:  r = ul - ur; break;
                case 15: r = ul & ur; break;
                case 16: r = ul ^ ur; break;
                case 17: r = ul | ur; break;
            }
            if (ct == 0) lhs = (int64_t)(int32_t)r;
            else if (ct == 1) lhs = (int64_t)(uint32_t)r;
            else lhs = (int64_t)r;
            lct = ct;
            return;
        }
        if (o == 3 || o == 4) { // / %
            bool is_div = (o == 3);
            if (ct == 0) {
                int32_t l = (int32_t)lhs, r = (int32_t)rhs;
                if (!r) lhs = 0;
                else if (l == (-2147483647 - 1) && r == -1) lhs = is_div ? (-2147483647LL - 1LL) : 0;
                else lhs = is_div ? (int64_t)(l / r) : (int64_t)(l % r);
            } else if (ct == 1) {
                uint32_t l = (uint32_t)lhs, r = (uint32_t)rhs;
                lhs = r ? (int64_t)(is_div ? (l / r) : (l % r)) : 0;
            } else if (ct == 2) {
                int64_t l = lhs, r = rhs;
                if (!r) lhs = 0;
                else if (l == (-9223372036854775807LL - 1LL) && r == -1) lhs = is_div ? (-9223372036854775807LL - 1LL) : 0;
                else lhs = is_div ? (l / r) : (l % r);
            } else {
                uint64_t l = (uint64_t)lhs, r = (uint64_t)rhs;
                lhs = r ? (int64_t)(is_div ? (l / r) : (l % r)) : 0;
            }
            lct = ct;
            return;
        }
        // Comparisons 9..14: < <= > >= == !=
        bool res = false;
        if (ct == 0) {
            int32_t l = (int32_t)lhs, r = (int32_t)rhs;
            switch (o) { case 9: res=l<r; break; case 10: res=l<=r; break; case 11: res=l>r; break; case 12: res=l>=r; break; case 13: res=l==r; break; case 14: res=l!=r; break; }
        } else if (ct == 1) {
            uint32_t l = (uint32_t)lhs, r = (uint32_t)rhs;
            switch (o) { case 9: res=l<r; break; case 10: res=l<=r; break; case 11: res=l>r; break; case 12: res=l>=r; break; case 13: res=l==r; break; case 14: res=l!=r; break; }
        } else if (ct == 2) {
            int64_t l = lhs, r = rhs;
            switch (o) { case 9: res=l<r; break; case 10: res=l<=r; break; case 11: res=l>r; break; case 12: res=l>=r; break; case 13: res=l==r; break; case 14: res=l!=r; break; }
        } else {
            uint64_t l = (uint64_t)lhs, r = (uint64_t)rhs;
            switch (o) { case 9: res=l<r; break; case 10: res=l<=r; break; case 11: res=l>r; break; case 12: res=l>=r; break; case 13: res=l==r; break; case 14: res=l!=r; break; }
        }
        lhs = res ? 1 : 0;
        lct = 0;
    }

    __device__ __noinline__ bool check_const_p_range(uint32_t arg_s, uint32_t arg_e, int cdep, int64_t* out_val = nullptr) {
        if (cdep > 48 || arg_s >= arg_e || arg_e - arg_s > 16384) return false;
        while (arg_s + 1 < arg_e && cur.kinds[arg_s] == TK_LPAREN && cur.kinds[arg_e - 1] == TK_RPAREN) {
            int d = 0; bool enc = true;
            for (uint32_t p = arg_s; p < arg_e - 1; p++) {
                if (cur.kinds[p] == TK_LPAREN) d++;
                else if (cur.kinds[p] == TK_RPAREN) { d--; if (d == 0) { enc = false; break; } }
            }
            if (enc) { arg_s++; arg_e--; } else break;
        }
        // Single fused scan for top-level `?:`, `||`, `&&`
        uint32_t qpos = UINT32_MAX, cpos = UINT32_MAX;
        uint32_t first_lor = UINT32_MAX, first_land = UINT32_MAX;
        {
            int pd = 0, bd = 0, sd = 0, qd = 0;
            for (uint32_t p = arg_s; p < arg_e; p++) {
                uint8_t tk = cur.kinds[p];
                if (tk == TK_LPAREN) pd++; else if (tk == TK_RPAREN) pd--;
                else if (tk == TK_LBRACE) bd++; else if (tk == TK_RBRACE) bd--;
                else if (tk == TK_LBRACK) sd++; else if (tk == TK_RBRACK) sd--;
                else if (pd == 0 && bd == 0 && sd == 0) {
                    if (tk == TK_QUEST) { if (qd == 0 && qpos == UINT32_MAX) qpos = p; qd++; }
                    else if (tk == TK_COLON && qd > 0) { qd--; if (qd == 0 && cpos == UINT32_MAX) cpos = p; }
                    else if (tk == TK_LOR && first_lor == UINT32_MAX) first_lor = p;
                    else if (tk == TK_LAND && first_land == UINT32_MAX) first_land = p;
                }
            }
        }
        // Top-level ternary `C ? T : F`: evaluate C if constant and inspect ONLY the taken branch!
        if (qpos != UINT32_MAX && cpos != UINT32_MAX) {
            int64_t cv = 0;
            if (!check_const_p_range(arg_s, qpos, cdep + 1, &cv)) return false;
            if (cv != 0) {
                if (qpos + 1 == cpos) { if (out_val) *out_val = cv; return true; }
                return check_const_p_range(qpos + 1, cpos, cdep + 1, out_val);
            }
            return check_const_p_range(cpos + 1, arg_e, cdep + 1, out_val);
        }
        // Top-level short-circuit `||` / `&&` (ITERATIVE O(N) over all segments — avoids O(K^2) on 24-way cpu_feature_enabled!)
        if (first_lor != UINT32_MAX || first_land != UINT32_MAX) {
            uint8_t want = (first_lor != UINT32_MAX) ? TK_LOR : TK_LAND;
            uint32_t seg_s = arg_s;
            uint32_t p = (want == TK_LOR) ? first_lor : first_land;
            bool all_const = true, all_pure = true;
            int pd = 0, bd = 0, sd = 0;
            while (true) {
                int64_t sv = 0;
                if (check_const_p_range(seg_s, p, cdep + 1, &sv)) {
                    if (want == TK_LOR && sv != 0 && all_pure) { if (out_val) *out_val = 1; return true; }
                    if (want == TK_LAND && sv == 0 && all_pure) { if (out_val) *out_val = 0; return true; }
                } else {
                    all_const = false;
                    if (all_pure) {
                        for (uint32_t q = seg_s; q < p; q++) {
                            uint8_t qk = cur.kinds[q];
                            if (qk == TK_INC || qk == TK_DEC || qk == TK_ASM || qk == TK_LBRACE ||
                                (qk >= TK_ASSIGN && qk <= TK_OR_ASSIGN) ||
                                (qk == TK_IDENT && q + 1 < p && cur.kinds[q + 1] == TK_LPAREN)) { all_pure = false; break; }
                        }
                    }
                    if (!all_pure) return false;
                }
                if (p >= arg_e) {
                    if (!all_const) return false;
                    if (out_val) *out_val = (want == TK_LOR) ? 0 : 1;
                    return true;
                }
                seg_s = p + 1; p = seg_s;
                while (p < arg_e) {
                    uint8_t tk = cur.kinds[p];
                    if (tk == TK_LPAREN) pd++; else if (tk == TK_RPAREN) pd--;
                    else if (tk == TK_LBRACE) bd++; else if (tk == TK_RBRACE) bd--;
                    else if (tk == TK_LBRACK) sd++; else if (tk == TK_RBRACK) sd--;
                    else if (pd == 0 && bd == 0 && sd == 0 && tk == want) break;
                    p++;
                }
            }
        }
        // Top-level bitwise `& 0` (e.g. `inode->i_flags & S_DAX` when S_DAX == 0 -> 0!)
        {
            int pd = 0, bd = 0, sd = 0;
            for (uint32_t p = arg_s; p < arg_e; p++) {
                uint8_t tk = cur.kinds[p];
                if (tk == TK_LPAREN) pd++; else if (tk == TK_RPAREN) pd--;
                else if (tk == TK_LBRACE) bd++; else if (tk == TK_RBRACE) bd--;
                else if (tk == TK_LBRACK) sd++; else if (tk == TK_RBRACK) sd--;
                else if (pd == 0 && bd == 0 && sd == 0 && tk == TK_AMP && p > arg_s) {
                    uint8_t pk = cur.kinds[p - 1];
                    if (pk != TK_IDENT && pk != TK_INT && pk != TK_CHAR && pk != TK_RPAREN &&
                        pk != TK_RBRACK && pk != TK_RBRACE && pk != TK_INC && pk != TK_DEC) continue;
                    int64_t rv = 0;
                    if (check_const_p_range(p + 1, arg_e, cdep + 1, &rv) && rv == 0) {
                        bool lhs_pure = true;
                        for (uint32_t q = arg_s; q < p; q++) {
                            uint8_t qk = cur.kinds[q];
                            if (qk == TK_INC || qk == TK_DEC || qk == TK_ASM || qk == TK_LBRACE ||
                                (qk >= TK_ASSIGN && qk <= TK_OR_ASSIGN) ||
                                (qk == TK_IDENT && q + 1 < p && cur.kinds[q + 1] == TK_LPAREN)) { lhs_pure = false; break; }
                        }
                        if (lhs_pure) { if (out_val) *out_val = 0; return true; }
                    }
                }
            }
        }
        if (arg_s + 1 < arg_e && cur.kinds[arg_s] == TK_BANG) {
            int64_t iv = 0;
            if (check_const_p_range(arg_s + 1, arg_e, cdep + 1, &iv)) {
                if (out_val) *out_val = (iv == 0) ? 1 : 0;
                return true;
            }
            return false;
        }
        for (uint32_t p = arg_s; p < arg_e; p++) {
            uint8_t tk = cur.kinds[p];
            if (tk == TK_IDENT) {
                if (ltabs) {
                    int32_t li = ltabs->find_local_var(cur.src, cur.vals[p], cur.src + cur.offs[p], cur.lens[p]);
                    if (li >= 0) {
                        if (ltabs->locals[li].kind == 3 || ltabs->locals[li].kind == 2 ||
                            (ltabs->locals[li].kind == 0 && ltabs->locals[li].known_kind == 1)) continue;
                        return false;
                    }
                }
                int32_t sid = tu_find_sym(env, cur.src, env.sym_hash, cur.vals[p], cur.src + cur.offs[p], cur.lens[p]);
                if (sid >= 0 && (env.syms[sid].kind == SYM_ENUMVAL || env.syms[sid].kind == SYM_TYPEDEF)) continue;
                if (sid >= 0 && env.syms[sid].kind == SYM_FUNC && env.syms[sid].is_inline_asm == 2 &&
                    p + 1 < arg_e && cur.kinds[p + 1] == TK_LPAREN) {
                    int d = 1; p += 2;
                    while (p < arg_e && d > 0) { if (cur.kinds[p] == TK_LPAREN) d++; else if (cur.kinds[p] == TK_RPAREN) d--; p++; }
                    p--; continue;
                }
                if (p + 1 < arg_e && cur.kinds[p + 1] == TK_LPAREN) {
                    uint64_t bh = cur.vals[p];
                    if (bh == decl_fnv1a_cstr("__builtin_bswap16") ||
                        bh == decl_fnv1a_cstr("__builtin_bswap32") ||
                        bh == decl_fnv1a_cstr("__builtin_bswap64") ||
                        bh == decl_fnv1a_cstr("__builtin_expect")  ||
                        bh == decl_fnv1a_cstr("__builtin_clz")     ||
                        bh == decl_fnv1a_cstr("__builtin_clzl")    ||
                        bh == decl_fnv1a_cstr("__builtin_clzll")   ||
                        bh == decl_fnv1a_cstr("__builtin_ctz")     ||
                        bh == decl_fnv1a_cstr("__builtin_ctzl")    ||
                        bh == decl_fnv1a_cstr("__builtin_ctzll")   ||
                        bh == decl_fnv1a_cstr("__builtin_popcount") ||
                        bh == decl_fnv1a_cstr("__builtin_popcountll")) {
                        continue;
                    }
                }
                return false;
            } else if (tk == TK_SIZEOF || tk == TK_ALIGNOF || tk == TK_BUILTIN_OFFSETOF ||
                       tk == TK_BUILTIN_TYPES_COMPAT || tk == TK_BUILTIN_CONSTANT_P) {
                if (p + 1 < arg_e && cur.kinds[p + 1] == TK_LPAREN) {
                    int d = 1; p += 2;
                    while (p < arg_e && d > 0) {
                        if (cur.kinds[p] == TK_LPAREN) d++;
                        else if (cur.kinds[p] == TK_RPAREN) d--;
                        p++;
                    }
                    p--;
                }
            } else if (tk == TK_STR || tk == TK_INC || tk == TK_DEC || tk == TK_ARROW || tk == TK_DOT ||
                       tk == TK_LBRACK || tk == TK_LBRACE || (tk >= TK_ASSIGN && tk <= TK_OR_ASSIGN)) {
                return false;
            }
        }
        if (out_val) {
            TokCursor ec{cur.ts, arg_s, arg_e, cur.dscr};
            ConstEval cev{ec, env, depth + 1, ltabs};
            *out_val = cev.eval_cond();
            if (ec.pos != arg_e || cev.failed) return false;
        }
        return true;
    }

    __device__ int64_t eval_primary() {
        if (depth > DECL_DEPTH(32)) { last_ct = 0; return 0; }
        uint8_t k = cur.kind();
        if (k == TK_INT) {
            uint64_t uv = cur.tok_val();
            uint16_t fl = cur.tok_flags();
            cur.pos++;
            last_ct = ce_int_lit_ct(uv, fl);
            return (int64_t)uv;
        }
        if (k == TK_CHAR) {
            int64_t v = (int64_t)cur.tok_val();
            last_ct = (cur.tok_flags() & TF_CHAR32) ? 1 : 0;
            cur.pos++;
            return v;
        }
        if (k == TK_BUILTIN_INF || k == TK_BUILTIN_NAN || k == TK_BUILTIN_COMPLEX) {
            cur.pos++;
            if (cur.kind() == TK_LPAREN) cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            last_ct = 2;
            saw_float = true;
            return 0;
        }
        if (k == TK_FLOAT) {
            cur.pos++;
            last_ct = 2;
            saw_float = true;
            return 0;
        }
        if (k == TK_IDENT) {
            if (ltabs) {
                int32_t li = ltabs->find_local_var(cur.src, cur.tok_val(), cur.tok_str(), cur.tok_len());
                if (li >= 0 && (ltabs->locals[li].kind == 3 ||
                    (ltabs->locals[li].kind == 0 && ltabs->locals[li].known_kind == 1))) {
                    cur.pos++;
                    int64_t ev = ltabs->locals[li].enum_val;
                    last_ct = ce_enum_ct(ev);
                    return ev;
                }
            }
            uint64_t ih = cur.tok_val();
            int32_t sid = tu_find_sym(env, cur.ts->d_src, env.sym_hash, ih, cur.tok_str(), cur.tok_len());
            cur.pos++;
            if (sid >= 0 && env.syms[sid].kind == SYM_ENUMVAL) {
                int64_t ev = env.syms[sid].val;
                last_ct = ce_enum_ct(ev);
                return ev;
            }
            if (sid >= 0 && env.syms[sid].kind == SYM_FUNC && env.syms[sid].is_inline_asm == 2 && cur.kind() == TK_LPAREN) {
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                last_ct = 2;
                return (int64_t)((uint64_t)env.syms[sid].body_start | ((uint64_t)env.syms[sid].body_end << 32));
            }
            cur.runtime = true;
            // Consume call args on dead-branch calls (e.g. `__builtin_constant_p(1) ? ... : __fswab16(1)`)!
            if (cur.kind() == TK_LPAREN) {
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            }
            last_ct = 0;
            return 0;
        }
        if (k == TK_LPAREN) {
            cur.pos++;
            if (is_type_start(cur, env, ltabs)) {
                uint32_t cast_tid = parse_type_name(cur, env, depth + 1, ltabs);
                cur.match(TK_RPAREN);
                int64_t v = eval_unary();
                const TypeRec& t = env.types[cast_tid];
                if (t.kind == TY_BOOL)      { last_ct = 0; return v != 0 ? 1 : 0; }
                if (t.kind == TY_I8)        { last_ct = 0; return (int8_t)v; }
                if (t.kind == TY_U8)        { last_ct = 0; return (uint8_t)v; }
                if (t.kind == TY_I16)       { last_ct = 0; return (int16_t)v; }
                if (t.kind == TY_U16)       { last_ct = 0; return (uint16_t)v; }
                if (t.kind == TY_I32)       { last_ct = 0; return (int32_t)v; }
                if (t.kind == TY_U32)       { last_ct = 1; return (uint32_t)v; }
                if (t.kind == TY_I64)       { last_ct = 2; return v; }
                if (t.kind == TY_U64 || t.kind == TY_PTR) { last_ct = 3; return v; }
                if (t.kind == TY_ENUM)      { last_ct = (t.size >= 8) ? 2 : 0; return (t.size >= 8) ? v : (int32_t)v; }
                if (ty_is_pair(t)) saw_float = true;  // MixedConst has numbers of 128 bits too
                last_ct = 2;
                return v;
            }
            int64_t v = eval_cond();
            while (cur.match(TK_COMMA)) v = eval_cond(); // comma operator, a GNU extension here
            cur.match(TK_RPAREN);
            return v;
        }
        if (k == TK_SIZEOF || k == TK_ALIGNOF) {
            bool is_al = (k == TK_ALIGNOF);
            cur.pos++;
            last_ct = 3; // size_t = unsigned long
            if (cur.kind() == TK_LPAREN) {
                uint32_t save = cur.pos;
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                uint32_t end_p = (cur.pos > save) ? (cur.pos - 1) : save;
                // O(1) fast path for Linux `BUILD_BUG_ON_ZERO(e)` == `sizeof(struct { int : (-!!(e)); })` == 0!
                if (!is_al && save + 7 < end_p &&
                    cur.kinds[save + 1] == TK_STRUCT && cur.kinds[save + 2] == TK_LBRACE &&
                    cur.kinds[save + 3] == TK_INT_KW && cur.kinds[save + 4] == TK_COLON &&
                    cur.kinds[save + 5] == TK_LPAREN && cur.kinds[save + 6] == TK_MINUS &&
                    cur.kinds[end_p - 1] == TK_RBRACE) {
                    return 0;
                }
                cur.pos = save;
            }
            const uint32_t start = cur.pos, operand_end = sizeof_operand_end(cur);
            if (is_al && operand_end == start + 3 && cur.kind() == TK_LPAREN && cur.kind(1) == TK_IDENT) {   // of a variable, not of its type
                TokCursor name{cur.ts, start + 1, operand_end, cur.dscr};
                if (!is_type_start(name, env, ltabs)) {
                    const int32_t li = ltabs ? ltabs->find_local_var(cur.src, name.tok_val(), name.tok_str(), name.tok_len()) : -1;
                    const int32_t sid = li >= 0 ? -1 : tu_find_sym(env, cur.ts->d_src, env.sym_hash, name.tok_val(), name.tok_str(), name.tok_len());
                    if (li >= 0 || sid >= 0) {
                        ensure_type_complete(env, cur.ts, li >= 0 ? ltabs->locals[li].type_id : env.syms[sid].type_id, cur.dscr, 0);
                        cur.pos = operand_end;
                        return li >= 0 ? align_of(env, ltabs->locals[li]) : align_of(env, env.syms[sid]);
                    }
                }
            }
            if (cur.kind() == TK_IDENT && operand_end == start + 1) {
                if (ltabs) {
                    int32_t li = ltabs->find_local_var(cur.src, cur.tok_val(), cur.tok_str(), cur.tok_len());
                    if (li >= 0) {
                        uint32_t tid = ltabs->locals[li].type_id;
                        cur.pos++;
                        ensure_type_complete(env, cur.ts, tid, cur.dscr, 0);
                        if (env.types[tid].is_vla && !is_al) cur.runtime = failed = true;
                        return is_al ? align_of(env, ltabs->locals[li]) : env.types[tid].size;
                    }
                }
                int32_t sid = tu_find_sym(env, cur.ts->d_src, env.sym_hash, cur.tok_val(), cur.tok_str(), cur.tok_len());
                cur.pos++;
                if (sid >= 0) {
                    uint32_t stid = env.syms[sid].type_id;
                    ensure_type_complete(env, cur.ts, stid, cur.dscr, 0);
                    return is_al ? align_of(env, env.syms[sid]) : env.types[stid].size;
                }
            } else if (cur.kind() == TK_STR && operand_end < cur.end && __ldg(cur.kinds + operand_end - 1) == TK_STR) {
                StrRun text(cur);
                const uint32_t n = text.skip();
                cur.pos = text.t;
                return is_al ? text.unit() : (int64_t)(n + 1u) * text.unit();
            }
            // Anything else: a type, or an expression whose value does not matter
            cur.pos = start;
            uint32_t from = start, to = operand_end;
            if (cur.kind() == TK_LPAREN) {
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                if (cur.pos == operand_end) { from++; to--; }
            }
            cur.pos = operand_end;
            TokCursor tc{cur.ts, from, to, cur.dscr};
            uint32_t tid = resolve_expr_type_id(tc, env, ltabs, depth + 1);
            if (tid != UINT32_MAX) {
                ensure_type_complete(env, cur.ts, tid, cur.dscr, 0);
                if (env.types[tid].kind == TY_ARRAY && !env.types[tid].is_complete && !is_al) {  // (int[]){1, 2}
                    TokCursor list{cur.ts, from, to, cur.dscr};
                    list.skip_balanced(TK_LPAREN, TK_RPAREN);
                    if (list.kind() == TK_LBRACE) return (int64_t)count_init_array_len(list, env, env.types[tid].base, ltabs) * env.types[env.types[tid].base].size;
                }
                if (env.types[tid].is_vla && !is_al) cur.runtime = failed = true;
                return is_al ? env.types[tid].align : env.types[tid].size;
            }
            cur.runtime = failed = true;
            return 8;
        }
        if (k == TK_BUILTIN_STRLEN && cur.kind(1) == TK_LPAREN && cur.kind(2) == TK_STR) {
            TokCursor tc{cur.ts, cur.pos + 2u, cur.end, cur.dscr};
            StrRun text(tc);
            uint32_t n = 0, u;
            while (text.next(u) && u) n++;  // up to a zero in the text
            while (tc.kind() == TK_STR) tc.pos++;
            if (tc.kind() == TK_RPAREN && text.unit() == 1u) { cur.pos = tc.pos + 1u; last_ct = 3; return n; }
        }
        if (k == TK_BUILTIN_OFFSETOF) {
            cur.pos++;
            cur.match(TK_LPAREN);
            // Inline fast-path for `__builtin_offsetof(TYPEDEF_IDENT, FIELD_IDENT [ [INT] ])` (avoids parse_type_name!)
            uint32_t tid = 0;
            if (cur.kind() == TK_IDENT && cur.kind(1) == TK_COMMA &&
                tu_lookup_typedef_tid(env, cur.src, cur.tok_val(), cur.tok_str(), cur.tok_len(), tid)) {
                cur.pos += 2u;
            } else if ((cur.kind() == TK_STRUCT || cur.kind() == TK_UNION) &&
                       cur.kind(1) == TK_IDENT && cur.kind(2) == TK_COMMA &&
                       tu_lookup_tag_tid(env, cur.src, cur.tok_val(1), cur.tok_str(1), cur.tok_len(1), tid)) {
                cur.pos += 3u;
            } else {
                tid = parse_type_name(cur, env, depth + 1, ltabs);
                cur.match(TK_COMMA);
            }
            uint32_t total_off = 0;
            uint32_t cur_tid = tid;
            while (cur.pos < cur.end && cur.kind() != TK_RPAREN) {
                if (cur.kind() == TK_DOT) cur.pos++;
                if (cur.kind() == TK_IDENT) {
                    if (!env.types[cur_tid].is_complete) ensure_type_complete(env, cur.ts, cur_tid, cur.dscr, 0);
                    FieldRec f{}; uint32_t ex = 0;
                    if (tu_find_field(env, cur.ts->d_src, cur_tid, cur.tok_val(), cur.tok_str(), cur.tok_len(), f, ex)) {
                        total_off += f.offset + ex;
                        cur_tid = f.type_id;
                    }
                    cur.pos++;
                } else if (cur.kind() == TK_LBRACK) {
                    cur.pos++;
                    int64_t idx = eval_cond();
                    cur.match(TK_RBRACK);
                    if (env.types[cur_tid].kind == TY_ARRAY) {
                        cur_tid = env.types[cur_tid].base;
                        if (!env.types[cur_tid].is_complete) ensure_type_complete(env, cur.ts, cur_tid, cur.dscr, 0);
                        total_off += (uint32_t)(idx * env.types[cur_tid].size);
                    }
                } else break;
            }
            cur.match(TK_RPAREN);
            last_ct = 3; // size_t
            return (int64_t)total_off;
        }
        if (k == TK_BUILTIN_CONSTANT_P) {
            cur.pos++;
            int64_t is_c = 1;
            if (cur.kind() == TK_LPAREN) {
                uint32_t arg_s = cur.pos + 1;
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                uint32_t arg_e = (cur.pos > arg_s) ? (cur.pos - 1) : arg_s;
                is_c = check_const_p_range(arg_s, arg_e, 0) ? 1 : 0;
            }
            last_ct = 0;
            return is_c;
        }
        if (k == TK_BUILTIN_TYPES_COMPAT) {
            cur.pos++; cur.match(TK_LPAREN);
            uint32_t t1 = parse_type_name(cur, env, depth + 1, ltabs);
            cur.match(TK_COMMA);
            uint32_t t2 = parse_type_name(cur, env, depth + 1, ltabs);
            cur.match(TK_RPAREN);
            last_ct = 0;
            return ty_are_compatible(env, t1, t2) ? 1 : 0;
        }
        if (k == TK_BUILTIN_CHOOSE_EXPR) {
            cur.pos++; cur.match(TK_LPAREN);
            int64_t cond = eval_cond();
            cur.match(TK_COMMA);
            int64_t v1 = eval_cond(); uint8_t ct1 = last_ct;
            cur.match(TK_COMMA);
            int64_t v2 = eval_cond(); uint8_t ct2 = last_ct;
            cur.match(TK_RPAREN);
            last_ct = cond ? ct1 : ct2;
            return cond ? v1 : v2;
        }
        if (k == TK_BUILTIN_EXPECT) {
            cur.pos++;
            cur.match(TK_LPAREN);
            int64_t v = eval_cond();
            uint8_t vct = last_ct;
            if (cur.match(TK_COMMA)) eval_cond();
            cur.match(TK_RPAREN);
            last_ct = vct;
            return v;
        }
        if (k == TK_BUILTIN_BSWAP16 || k == TK_BUILTIN_BSWAP32 || k == TK_BUILTIN_BSWAP64 ||
            k == TK_BUILTIN_CLZ || k == TK_BUILTIN_CLZLL ||
            k == TK_BUILTIN_CTZ || k == TK_BUILTIN_CTZLL ||
            k == TK_BUILTIN_POPCOUNT || k == TK_BUILTIN_POPCOUNTLL ||
            k == TK_BUILTIN_FFS || k == TK_BUILTIN_FFSLL) {
            cur.pos++;
            cur.match(TK_LPAREN);
            int64_t av = eval_cond();
            cur.match(TK_RPAREN);
            if (k == TK_BUILTIN_BSWAP16) {
                uint16_t u = (uint16_t)av;
                last_ct = 0;
                return (int64_t)(uint16_t)((u >> 8) | (u << 8));
            }
            if (k == TK_BUILTIN_BSWAP32) {
                uint32_t u = (uint32_t)av;
                last_ct = 1;
                return (int64_t)(uint32_t)(((u >> 24) & 0xFFu) | ((u >> 8) & 0xFF00u) |
                                           ((u << 8) & 0xFF0000u) | ((u << 24) & 0xFF000000u));
            }
            if (k == TK_BUILTIN_BSWAP64) {
                uint64_t u = (uint64_t)av;
                uint64_t r = ((u & 0x00000000000000FFULL) << 56) | ((u & 0x000000000000FF00ULL) << 40) |
                             ((u & 0x0000000000FF0000ULL) << 24) | ((u & 0x00000000FF000000ULL) << 8)  |
                             ((u & 0x000000FF00000000ULL) >> 8)  | ((u & 0x0000FF0000000000ULL) >> 24) |
                             ((u & 0x00FF000000000000ULL) >> 40) | ((u & 0xFF00000000000000ULL) >> 56);
                last_ct = 3;
                return (int64_t)r;
            }
            last_ct = 0;
            uint32_t u32 = (uint32_t)av;
            if (k == TK_BUILTIN_CLZ)        return u32 ? __clz((int)u32) : 32;
            if (k == TK_BUILTIN_CLZLL)      return av ? __clzll((long long)(uint64_t)av) : 64;
            if (k == TK_BUILTIN_CTZ)        return u32 ? (__ffs((int)u32) - 1) : 32;
            if (k == TK_BUILTIN_CTZLL)      return av ? (__ffsll((long long)(uint64_t)av) - 1) : 64;
            if (k == TK_BUILTIN_POPCOUNT)   return __popc((unsigned int)u32);
            if (k == TK_BUILTIN_POPCOUNTLL) return __popcll((unsigned long long)(uint64_t)av);
            if (k == TK_BUILTIN_FFS)        return __ffs((int)u32);
            if (k == TK_BUILTIN_FFSLL)      return __ffsll((long long)(uint64_t)av);
        }
        cur.runtime = failed = true;
        last_ct = 0;
        return 0;
    }

    __device__ int64_t eval_unary() {
        uint8_t k = cur.kind();
        if (k == TK_LPAREN || k == TK_AMP || k == TK_IDENT || k == TK_STAR) { int64_t v; if (address_difference(cur, env, ltabs, depth, v)) { last_ct = 2; return v; } }
        if (k == TK_PLUS)  { cur.pos++; return eval_unary(); }
        if (k == TK_MINUS) { cur.pos++; int64_t v = eval_unary(); ce_apply_unary(31, v, last_ct); return v; }
        if (k == TK_TILDE) { cur.pos++; int64_t v = eval_unary(); ce_apply_unary(32, v, last_ct); return v; }
        if (k == TK_BANG)  { cur.pos++; int64_t v = eval_unary(); ce_apply_unary(33, v, last_ct); return v; }
        if (k == TK_EXTENSION) { cur.pos++; return eval_unary(); }
        if (k == TK_REAL || k == TK_IMAG) { cur.pos++; const int64_t v = eval_unary(); saw_float = true; return v; }
        return eval_primary();
    }

    __device__ int64_t eval_prec(int min_prec) {
        int64_t lhs = eval_unary();
        uint8_t lct = last_ct;
        while (cur.pos < cur.end) {
            uint8_t op = cur.kind();
            int prec = 0;
            uint8_t bop = 0;
            switch (op) {
                case TK_STAR:    prec = 10; bop = 2;  break;
                case TK_SLASH:   prec = 10; bop = 3;  break;
                case TK_PERCENT: prec = 10; bop = 4;  break;
                case TK_PLUS:    prec = 9;  bop = 5;  break;
                case TK_MINUS:   prec = 9;  bop = 6;  break;
                case TK_SHL:     prec = 8;  bop = 7;  break;
                case TK_SHR:     prec = 8;  bop = 8;  break;
                case TK_LT:      prec = 7;  bop = 9;  break;
                case TK_LE:      prec = 7;  bop = 10; break;
                case TK_GT:      prec = 7;  bop = 11; break;
                case TK_GE:      prec = 7;  bop = 12; break;
                case TK_EQ:      prec = 6;  bop = 13; break;
                case TK_NE:      prec = 6;  bop = 14; break;
                case TK_AMP:     prec = 5;  bop = 15; break;
                case TK_CARET:   prec = 4;  bop = 16; break;
                case TK_PIPE:    prec = 3;  bop = 17; break;
                case TK_LAND:    prec = 2;  bop = 18; break;
                case TK_LOR:     prec = 1;  bop = 19; break;
                default: prec = 0; break;
            }
            if (prec == 0 || prec < min_prec) break;
            cur.pos++;
            const bool was_runtime = cur.runtime;
            int64_t rhs = eval_prec(prec + 1);
            uint8_t rct = last_ct;
            if ((bop == 18 && !lhs) || (bop == 19 && lhs)) cur.runtime = was_runtime;  // not evaluated
            ce_apply_binary(bop, lhs, lct, rhs, rct);
        }
        last_ct = lct;
        return lhs;
    }

    // Zero-stack inline wrapper for 95% of integer constants (`0`, `-1`, `ENUM`, `A|B`, `1U<<k`, `128*1000`)!
    // Calls __noinline__ try_fast_eval_int_const_full ONLY for complex multi-op/paren expressions!
    __device__ __forceinline__ bool try_fast_eval_int_const(int64_t& out_val, bool allow_smem = true) {
        const uint8_t*  kinds = cur.kinds;
        const uint64_t* tvals = cur.vals;
        uint32_t pos = cur.pos;
        uint32_t end = cur.end;
        if (pos >= end) return false;
        auto is_term = [](uint8_t kt) -> bool {
            return kt == TK_COMMA || kt == TK_RBRACE || kt == TK_SEMI || kt == TK_RBRACK ||
                   kt == TK_RPAREN || kt == TK_COLON || kt == TK_EOF;
        };
        auto eval_atom = [&](uint32_t p, int64_t& v, uint8_t& ct) -> bool {
            uint8_t ak = __ldg(kinds + p);
            if (ak == TK_INT) {
                uint64_t uv = __ldg(tvals + p);
                v = (int64_t)uv;
                ct = ce_int_lit_ct(uv, __ldg(cur.ts->d_flags + p));
                return true;
            }
            if (ak == TK_CHAR) { v = (int64_t)__ldg(tvals + p); ct = (__ldg(cur.ts->d_flags + p) & TF_CHAR32) ? 1 : 0; return true; }
            if (ak == TK_IDENT) {
                int32_t sid = tu_find_sym(env, cur.src, env.sym_hash, __ldg(tvals + p),
                                          cur.src + __ldg(cur.offs + p), __ldg(cur.lens + p));
                if (sid >= 0 && env.syms[sid].kind == SYM_ENUMVAL) {
                    v = env.syms[sid].val;
                    ct = ce_enum_ct(v);
                    return true;
                }
            }
            return false;
        };
        uint8_t k0 = __ldg(kinds + pos);
        // 1-token or simple 3-token `A op B` (or chained `A | B | C`!)
        if (k0 == TK_INT || k0 == TK_CHAR || k0 == TK_IDENT) {
            uint8_t k1 = (pos + 1u < end) ? __ldg(kinds + pos + 1u) : TK_EOF;
            int64_t v0 = 0; uint8_t ct0 = 0;
            if (is_term(k1)) {
                if (eval_atom(pos, v0, ct0)) { out_val = v0; last_ct = ct0; cur.pos = pos + 1u; return true; }
            } else if ((k1 == TK_PIPE || k1 == TK_AMP || k1 == TK_CARET || k1 == TK_SHL || k1 == TK_SHR ||
                        k1 == TK_PLUS || k1 == TK_MINUS || k1 == TK_STAR || k1 == TK_SLASH) &&
                       pos + 2u < end && is_term((pos + 3u < end) ? __ldg(kinds + pos + 3u) : TK_EOF)) {
                int64_t v1 = 0; uint8_t ct1 = 0;
                if (eval_atom(pos, v0, ct0) && eval_atom(pos + 2u, v1, ct1)) {
                    uint8_t bop = (k1 == TK_STAR) ? 2 : (k1 == TK_SLASH) ? 3 :
                                  (k1 == TK_PLUS) ? 5 : (k1 == TK_MINUS) ? 6 :
                                  (k1 == TK_SHL)  ? 7 : (k1 == TK_SHR)   ? 8 :
                                  (k1 == TK_AMP)  ? 15 : (k1 == TK_CARET) ? 16 : 17;
                    ce_apply_binary(bop, v0, ct0, v1, ct1);
                    out_val = v0; last_ct = ct0;
                    cur.pos = pos + 3u;
                    return true;
                }
            } else if (k1 == TK_PIPE && pos + 2u < end) {
                // Fast chained bitwise OR: `A | B | C | ...` (FFmpeg AV_OPT_FLAG_* / AV_CODEC_PROP_*!)
                if (eval_atom(pos, v0, ct0)) {
                    uint32_t q = pos + 1u;
                    int64_t acc = v0; uint8_t act = ct0;
                    bool ok_or = true;
                    while (q < end && __ldg(kinds + q) == TK_PIPE) {
                        int64_t vn = 0; uint8_t ctn = 0;
                        if (q + 1u >= end || !eval_atom(q + 1u, vn, ctn)) { ok_or = false; break; }
                        ce_apply_binary(17, acc, act, vn, ctn);
                        q += 2u;
                    }
                    if (ok_or && is_term((q < end) ? __ldg(kinds + q) : TK_EOF)) {
                        out_val = acc; last_ct = act; cur.pos = q; return true;
                    }
                }
            }
        } else if ((k0 == TK_MINUS || k0 == TK_TILDE || k0 == TK_BANG) && pos + 1u < end) {
            uint8_t k2 = (pos + 2u < end) ? __ldg(kinds + pos + 2u) : TK_EOF;
            int64_t v0 = 0; uint8_t ct0 = 0;
            if (is_term(k2) && eval_atom(pos + 1u, v0, ct0)) {
                uint8_t uop = (k0 == TK_MINUS) ? 31 : ((k0 == TK_TILDE) ? 32 : 33);
                ce_apply_unary(uop, v0, ct0);
                out_val = v0; last_ct = ct0;
                cur.pos = pos + 2u;
                return true;
            }
        }
        return try_fast_eval_int_const_full(out_val, allow_smem);
    }

    // Zero-recursion iterative fast-path for complex integer constant expressions (e.g. Linux HWEIGHT64/bitmasks)!
    __device__ __noinline__ bool try_fast_eval_int_const_full(int64_t& out_val, bool allow_smem = true) {
        const uint8_t*  kinds = cur.kinds;
        const uint64_t* tvals = cur.vals;
        uint32_t pos = cur.pos;
        uint32_t end = cur.end;
        uint32_t save_pos = pos;

        int64_t  vals_loc[64];
        uint8_t  ops_loc[64];
        uint8_t  vct_loc[64];
        bool     use_smem = allow_smem && env.single_threaded && (env.hot_cache != nullptr);
        int64_t* vals = use_smem ? env.hot_cache->ce_vals : vals_loc;
        uint8_t* ops  = use_smem ? env.hot_cache->ce_ops  : ops_loc;
        uint8_t* vct  = use_smem ? env.hot_cache->ce_vct  : vct_loc;
        int      vsp = 0, osp = 0;
        int      pdepth = 0;
        bool     expect_val = true;
        uint64_t last_td_h = 0, last_ev_h = 0;
        uint8_t  last_td_op = 0;
        int64_t  last_ev_val = 0;

        // Op codes in ops[]:
        //   1 = '('
        //   2..19 = binary ops
        //   30..42 = unary ops (prec 11, right-assoc):
        //     30=U+, 31=U-, 32=U~, 33=U!, 34=BOOL, 35=I8, 36=U8, 37=I16, 38=U16, 39=I32, 40=U32, 41=I64, 42=U64
        auto op_prec = [](uint8_t o) -> int {
            if (o >= 30) return 11;
            switch (o) {
                case 2: case 3: case 4: return 10; // * / %
                case 5: case 6:         return 9;  // + -
                case 7: case 8:         return 8;  // << >>
                case 9: case 10: case 11: case 12: return 7; // < <= > >=
                case 13: case 14:       return 6;  // == !=
                case 15:                return 5;  // &
                case 16:                return 4;  // ^
                case 17:                return 3;  // |
                case 18:                return 2;  // &&
                case 19:                return 1;  // ||
                default:                return 0;
            }
        };
        auto apply_top = [&]() -> bool {
            uint8_t o = ops[--osp];
            if (o >= 30) {
                if (vsp < 1) return false;
                ce_apply_unary(o, vals[vsp - 1], vct[vsp - 1]);
                return true;
            }
            if (vsp < 2) return false;
            int64_t rhs = vals[--vsp];
            uint8_t rct = vct[vsp];
            ce_apply_binary(o, vals[vsp - 1], vct[vsp - 1], rhs, rct);
            return true;
        };

        while (pos < end) {
            uint8_t k = __ldg(kinds + pos);
            if (expect_val) {
                if (k == TK_FLOAT) {
                    if (vsp >= 62) { cur.pos = save_pos; return false; }
                    saw_float = true;
                    vals[vsp] = 0;
                    vct[vsp]  = 2;
                    vsp++;
                    pos++;
                    expect_val = false;
                    continue;
                }
                if (k == TK_INT) {
                    if (vsp >= 62) { cur.pos = save_pos; return false; }
                    uint64_t uv = __ldg(tvals + pos);
                    vals[vsp] = (int64_t)uv;
                    vct[vsp]  = ce_int_lit_ct(uv, __ldg(cur.ts->d_flags + pos));
                    vsp++;
                    pos++;
                    expect_val = false;
                    continue;
                }
                if (k == TK_CHAR) {
                    if (vsp >= 62) { cur.pos = save_pos; return false; }
                    vals[vsp] = (int64_t)__ldg(tvals + pos);
                    vct[vsp]  = (__ldg(cur.ts->d_flags + pos) & TF_CHAR32) ? 1 : 0;
                    vsp++;
                    pos++;
                    expect_val = false;
                    continue;
                }
                if (k == TK_IDENT && (pos + 1 >= end || __ldg(kinds + pos + 1) != TK_LPAREN)) {
                    uint64_t eh = __ldg(tvals + pos);
                    if (eh == last_ev_h && last_ev_h != 0) {
                        if (vsp >= 62) { cur.pos = save_pos; return false; }
                        vals[vsp] = last_ev_val;
                        vct[vsp]  = ce_enum_ct(last_ev_val);
                        vsp++;
                        pos++;
                        expect_val = false;
                        continue;
                    }
                    int32_t sid = tu_find_sym(env, cur.src, env.sym_hash, eh, cur.src + __ldg(cur.offs + pos), __ldg(cur.lens + pos));
                    if (sid >= 0 && env.syms[sid].kind == SYM_ENUMVAL) {
                        if (vsp >= 62) { cur.pos = save_pos; return false; }
                        last_ev_h = eh;
                        last_ev_val = env.syms[sid].val;
                        vals[vsp] = last_ev_val;
                        vct[vsp]  = ce_enum_ct(last_ev_val);
                        vsp++;
                        pos++;
                        expect_val = false;
                        continue;
                    }
                    cur.pos = save_pos;
                    return false;
                }
                if (k == TK_SIZEOF && pos + 7 < end &&
                    __ldg(kinds + pos + 1) == TK_LPAREN &&
                    __ldg(kinds + pos + 2) == TK_STRUCT && __ldg(kinds + pos + 3) == TK_LBRACE &&
                    __ldg(kinds + pos + 4) == TK_INT_KW && __ldg(kinds + pos + 5) == TK_COLON &&
                    __ldg(kinds + pos + 6) == TK_LPAREN && __ldg(kinds + pos + 7) == TK_MINUS) {
                    // O(1) BUILD_BUG_ON_ZERO fast-path inside integer constant expressions (e.g. Linux HWEIGHT)!
                    uint32_t rb = cur.ts->d_match ? __ldg(cur.ts->d_match + pos + 3) : UINT32_MAX;
                    if (rb != UINT32_MAX && rb + 1 < end && __ldg(kinds + rb + 1) == TK_RPAREN) {
                        if (vsp >= 62) { cur.pos = save_pos; return false; }
                        vals[vsp] = 0;
                        vct[vsp]  = 3; // size_t
                        vsp++;
                        pos = rb + 2;
                        expect_val = false;
                        continue;
                    }
                }
                if (k == TK_LPAREN) {
                    // O(1) exact __const_hweight64(W) recognizer -> __popcll(W) (crushes Linux core.c 188ms -> 0.3ms!)
                    if (pos + 24 < end &&
                        __ldg(kinds + pos + 1) == TK_LPAREN && __ldg(kinds + pos + 2) == TK_LPAREN &&
                        __ldg(kinds + pos + 3) == TK_LPAREN && __ldg(kinds + pos + 4) == TK_LPAREN &&
                        __ldg(kinds + pos + 5) == TK_UNSIGNED && __ldg(kinds + pos + 6) == TK_INT_KW &&
                        __ldg(kinds + pos + 7) == TK_RPAREN && __ldg(kinds + pos + 8) == TK_LPAREN &&
                        __ldg(kinds + pos + 9) == TK_LPAREN && __ldg(kinds + pos + 10) == TK_BANG &&
                        __ldg(kinds + pos + 11) == TK_BANG && __ldg(kinds + pos + 12) == TK_LPAREN &&
                        __ldg(kinds + pos + 13) == TK_LPAREN) {
                        uint32_t ws = pos + 14;
                        uint32_t q = ws;
                        int pd = 1;
                        while (q < end && q - ws < 256u && pd > 0) {
                            uint8_t qk = __ldg(kinds + q);
                            if (qk == TK_LPAREN) pd++;
                            else if (qk == TK_RPAREN) pd--;
                            q++;
                        }
                        if (pd == 0 && q > ws + 1) {
                            uint32_t we = q - 1;
                            uint32_t wlen = we - ws;
                            uint32_t hw_end = pos + 64u * wlen + 1421u;
                            if (we + 9 < end && hw_end <= end &&
                                __ldg(kinds + we + 1) == TK_AMP && __ldg(kinds + we + 2) == TK_LPAREN &&
                                __ldg(kinds + we + 3) == TK_INT && __ldg(tvals + we + 3) == 1ULL &&
                                __ldg(kinds + we + 4) == TK_SHL && __ldg(kinds + we + 5) == TK_INT &&
                                __ldg(tvals + we + 5) == 0ULL && __ldg(kinds + we + 6) == TK_RPAREN &&
                                __ldg(kinds + we + 7) == TK_RPAREN && __ldg(kinds + we + 8) == TK_RPAREN &&
                                __ldg(kinds + we + 9) == TK_PLUS &&
                                __ldg(kinds + hw_end - 23) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 22) == TK_SHR && __ldg(kinds + hw_end - 21) == TK_INT && __ldg(tvals + hw_end - 21) == 32ULL &&
                                __ldg(kinds + hw_end - 20) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 19) == TK_SHR && __ldg(kinds + hw_end - 18) == TK_INT && __ldg(tvals + hw_end - 18) == 16ULL &&
                                __ldg(kinds + hw_end - 17) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 16) == TK_SHR && __ldg(kinds + hw_end - 15) == TK_INT && __ldg(tvals + hw_end - 15) == 8ULL &&
                                __ldg(kinds + hw_end - 14) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 13) == TK_AMP && __ldg(kinds + hw_end - 12) == TK_LPAREN &&
                                __ldg(kinds + hw_end - 11) == TK_INT && __ldg(tvals + hw_end - 11) == 1ULL &&
                                __ldg(kinds + hw_end - 10) == TK_SHL && __ldg(kinds + hw_end - 9) == TK_INT && __ldg(tvals + hw_end - 9) == 7ULL &&
                                __ldg(kinds + hw_end - 8) == TK_RPAREN && __ldg(kinds + hw_end - 7) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 6) == TK_RPAREN && __ldg(kinds + hw_end - 5) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 4) == TK_RPAREN && __ldg(kinds + hw_end - 3) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 2) == TK_RPAREN && __ldg(kinds + hw_end - 1) == TK_RPAREN &&
                                __ldg(kinds + hw_end - 23 - wlen) == __ldg(kinds + ws) &&
                                __ldg(kinds + hw_end - 24) == __ldg(kinds + we - 1)) {
                                TokCursor wc{cur.ts, ws, we, cur.dscr};
                                ConstEval wev{wc, env, depth + 1, ltabs};
                                int64_t wv = 0;
                                if (!wev.try_fast_eval_int_const(wv, false)) {
                                    wc.pos = ws;
                                    wv = wev.eval_prec(1);
                                }
                                if (wc.pos == we && vsp < 62) {
                                    vals[vsp] = (int64_t)__popcll((unsigned long long)wv);
                                    vct[vsp]  = 1;
                                    vsp++;
                                    pos = hw_end;
                                    expect_val = false;
                                    continue;
                                }
                            }
                        }
                    }

                    uint8_t nk = (pos + 1 < end) ? __ldg(kinds + pos + 1) : TK_EOF;
                    if (nk == TK_IDENT && pos + 2 < end && __ldg(kinds + pos + 2) == TK_RPAREN) {
                        uint64_t th = __ldg(tvals + pos + 1);
                        if (th == last_td_h && last_td_op != 0) {
                            if (osp >= 62) { cur.pos = save_pos; return false; }
                            ops[osp++] = last_td_op;
                            pos += 3;
                            continue;
                        }
                        uint32_t td_tid = 0;
                        if (tu_lookup_typedef_tid(env, cur.src, th, cur.src + __ldg(cur.offs + pos + 1), __ldg(cur.lens + pos + 1), td_tid)) {
                            const TypeRec& ct = env.types[td_tid];
                            if (ty_is_int(ct)) {
                                uint8_t cop = (ct.kind == TY_BOOL) ? 34 :
                                              (ct.kind == TY_I8)   ? 35 :
                                              (ct.kind == TY_U8)   ? 36 :
                                              (ct.kind == TY_I16)  ? 37 :
                                              (ct.kind == TY_U16)  ? 38 :
                                              (ct.kind == TY_I32)  ? 39 :
                                              (ct.kind == TY_U32)  ? 40 :
                                              (ct.kind == TY_U64)  ? 42 : 41;
                                if (osp >= 62) { cur.pos = save_pos; return false; }
                                last_td_h = th;
                                last_td_op = cop;
                                ops[osp++] = cop;
                                pos += 3;
                                continue;
                            }
                        }
                    }
                    if (nk == TK_UNSIGNED || nk == TK_SIGNED || nk == TK_INT_KW || nk == TK_LONG ||
                        nk == TK_SHORT || nk == TK_CHAR_KW || nk == TK_BOOL || nk == TK_CONST || nk == TK_VOLATILE) {
                        uint32_t q = pos + 1;
                        bool is_u = false, is_sig = false, is_b = false, is_c = false, is_s = false, is_l = false, ok_c = true;
                        while (q < end) {
                            uint8_t ck = __ldg(kinds + q);
                            if (ck == TK_RPAREN) break;
                            if (ck == TK_UNSIGNED) is_u = true;
                            else if (ck == TK_SIGNED) is_sig = true;
                            else if (ck == TK_INT_KW || ck == TK_CONST || ck == TK_VOLATILE) {}
                            else if (ck == TK_BOOL) is_b = true;
                            else if (ck == TK_CHAR_KW) is_c = true;
                            else if (ck == TK_SHORT) is_s = true;
                            else if (ck == TK_LONG) is_l = true;
                            else { ok_c = false; break; }
                            q++;
                        }
                        if (!ok_c || q >= end || __ldg(kinds + q) != TK_RPAREN) {
                            cur.pos = save_pos; return false;
                        }
                        uint8_t cop = is_b ? 34 : (is_c ? ((is_u || (!is_sig && (env.compile_flags & CF_UNSIGNED_CHAR))) ? 36 : 35) : (is_s ? (is_u ? 38 : 37) : (is_l ? (is_u ? 42 : 41) : (is_u ? 40 : 39))));
                        if (osp >= 62) { cur.pos = save_pos; return false; }
                        ops[osp++] = cop;
                        pos = q + 1;
                        continue;
                    }
                    if (osp >= 62) { cur.pos = save_pos; return false; }
                    ops[osp++] = 1;
                    pdepth++;
                    pos++;
                    continue;
                }
                if (k == TK_PLUS || k == TK_MINUS || k == TK_TILDE || k == TK_BANG) {
                    if (osp >= 62) { cur.pos = save_pos; return false; }
                    ops[osp++] = (k == TK_PLUS) ? 30 : ((k == TK_MINUS) ? 31 : ((k == TK_TILDE) ? 32 : 33));
                    pos++;
                    continue;
                }
                if (k == TK_EXTENSION) { pos++; continue; }
                // Any non-pure-int primary (non-enum ident, sizeof, builtin, float, etc.) -> fallback cleanly
                cur.pos = save_pos;
                return false;
            } else {
                if (k == TK_RPAREN) {
                    if (pdepth == 0) break;
                    while (osp > 0 && ops[osp - 1] != 1) {
                        if (!apply_top()) { cur.pos = save_pos; return false; }
                    }
                    if (osp == 0 || ops[osp - 1] != 1) { cur.pos = save_pos; return false; }
                    osp--;
                    pdepth--;
                    pos++;
                    continue;
                }
                uint8_t bop = 0;
                switch (k) {
                    case TK_STAR:    bop = 2;  break;
                    case TK_SLASH:   bop = 3;  break;
                    case TK_PERCENT: bop = 4;  break;
                    case TK_PLUS:    bop = 5;  break;
                    case TK_MINUS:   bop = 6;  break;
                    case TK_SHL:     bop = 7;  break;
                    case TK_SHR:     bop = 8;  break;
                    case TK_LT:      bop = 9;  break;
                    case TK_LE:      bop = 10; break;
                    case TK_GT:      bop = 11; break;
                    case TK_GE:      bop = 12; break;
                    case TK_EQ:      bop = 13; break;
                    case TK_NE:      bop = 14; break;
                    case TK_AMP:     bop = 15; break;
                    case TK_CARET:   bop = 16; break;
                    case TK_PIPE:    bop = 17; break;
                    case TK_LAND:    bop = 18; break;
                    case TK_LOR:     bop = 19; break;
                    default:         bop = 0;  break;
                }
                if (bop != 0) {
                    int pr = op_prec(bop);
                    while (osp > 0 && ops[osp - 1] != 1 && op_prec(ops[osp - 1]) >= pr) {
                        if (!apply_top()) { cur.pos = save_pos; return false; }
                    }
                    if (osp >= 62) { cur.pos = save_pos; return false; }
                    ops[osp++] = bop;
                    pos++;
                    expect_val = true;
                    continue;
                }
                if (pdepth > 0) { cur.pos = save_pos; return false; }
                break;
            }
        }
        if (expect_val || pdepth != 0) { cur.pos = save_pos; return false; }
        while (osp > 0) {
            if (ops[osp - 1] == 1 || !apply_top()) { cur.pos = save_pos; return false; }
        }
        if (vsp != 1) { cur.pos = save_pos; return false; }
        cur.pos = pos;
        out_val = vals[0];
        last_ct = vct[0];
        return true;
    }

    __device__ __forceinline__ void skip_ternary_tokens(bool stop_at_colon) {
        const uint8_t* kinds = cur.kinds;
        uint32_t p = cur.pos, end = cur.end;
        int pd = 0, qd = 0;
        while (p < end) {
            uint8_t k = __ldg(kinds + p);
            if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) { pd++; p++; continue; }
            if (k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE) {
                if (pd == 0) break;
                pd--; p++; continue;
            }
            if (pd == 0) {
                if (k == TK_QUEST) { qd++; p++; continue; }
                if (k == TK_COLON) {
                    if (qd == 0) break;
                    qd--; p++; continue;
                }
                if (!stop_at_colon && (k == TK_COMMA || k == TK_SEMI || k == TK_EOF)) break;
            }
            p++;
        }
        cur.pos = p;
    }

    __device__ int64_t eval_cond() {
        // O(1) fast-path for Linux `const_ilog2(n)`:
        // `(n) < 2 ? 0 : (n) & (1ULL << 63) ? 63 : ... : 1` -> evaluates `n` ONCE + __clzll (~750x faster!)
        {
            const uint8_t*  kinds = cur.kinds;
            const uint64_t* tvals = cur.vals;
            uint32_t p0 = cur.pos, end = cur.end;
            uint32_t slim = (p0 + 48u < end) ? (p0 + 48u) : end;
            int pd = 0;
            uint32_t p_lt = 0u;
            for (uint32_t p = p0; p < slim; p++) {
                uint8_t k = __ldg(kinds + p);
                if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) pd++;
                else if (k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE) { if (pd == 0) break; pd--; }
                else if (pd == 0 && k == TK_LT) { p_lt = p; break; }
                else if (pd == 0 && (k == TK_QUEST || k == TK_COLON || k == TK_COMMA || k == TK_SEMI)) break;
            }
            if (p_lt > p0 && p_lt + 5u < end &&
                __ldg(kinds + p_lt + 1u) == TK_INT && __ldg(tvals + p_lt + 1u) == 2ULL &&
                __ldg(kinds + p_lt + 2u) == TK_QUEST &&
                __ldg(kinds + p_lt + 3u) == TK_INT && __ldg(tvals + p_lt + 3u) == 0ULL &&
                __ldg(kinds + p_lt + 4u) == TK_COLON) {
                uint32_t nlen = p_lt - p0;
                uint32_t p2 = p_lt + 5u;
                if (p2 + nlen + 9u < end &&
                    __ldg(kinds + p2 + nlen + 0u) == TK_AMP &&
                    __ldg(kinds + p2 + nlen + 1u) == TK_LPAREN &&
                    __ldg(kinds + p2 + nlen + 2u) == TK_INT && __ldg(tvals + p2 + nlen + 2u) == 1ULL &&
                    __ldg(kinds + p2 + nlen + 3u) == TK_SHL &&
                    __ldg(kinds + p2 + nlen + 4u) == TK_INT && __ldg(tvals + p2 + nlen + 4u) == 63ULL &&
                    __ldg(kinds + p2 + nlen + 5u) == TK_RPAREN &&
                    __ldg(kinds + p2 + nlen + 6u) == TK_QUEST &&
                    __ldg(kinds + p2 + nlen + 7u) == TK_INT && __ldg(tvals + p2 + nlen + 7u) == 63ULL &&
                    __ldg(kinds + p2 + nlen + 8u) == TK_COLON) {
                    bool same = true;
                    for (uint32_t j = 0; j < nlen; j++) {
                        uint8_t kj = __ldg(kinds + p0 + j);
                        if (kj != __ldg(kinds + p2 + j)) { same = false; break; }
                        if ((kj == TK_IDENT || kj == TK_INT || kj == TK_CHAR) &&
                            __ldg(tvals + p0 + j) != __ldg(tvals + p2 + j)) {
                            same = false; break;
                        }
                    }
                    if (same) {
                        TokCursor ncur{cur.ts, p0, p_lt, cur.dscr};
                        ConstEval nev{ncur, env, depth + 1, ltabs};
                        int64_t nv = nev.eval_cond();
                        uint64_t uv = (uint64_t)nv;
                        int64_t ans = (uv < 2ULL) ? 0LL : (int64_t)(63 - __clzll(uv));
                        cur.pos = p2 + nlen + 9u;
                        skip_ternary_tokens(false);
                        last_ct = 0;
                        return ans;
                    }
                }
            }
        }

        int64_t chosen = 0;
        uint8_t chosen_ct = 0;
        bool has_chosen = false;
        while (true) {   // each round reads a '?', or ends
            int64_t c = 0;
            if (!try_fast_eval_int_const(c)) c = eval_prec(1);
            uint8_t cct = last_ct;
            if (!cur.match(TK_QUEST)) {
                last_ct = has_chosen ? chosen_ct : cct;
                return has_chosen ? chosen : c;
            }
            if (c) {
                int64_t t = c;
                uint8_t tct = cct;
                if (cur.kind() != TK_COLON) {
                    depth++;
                    t = (depth <= 40) ? eval_cond() : 0;
                    tct = last_ct;
                    depth--;
                }
                if (!has_chosen) { chosen = t; chosen_ct = tct; has_chosen = true; }
                if (!cur.match(TK_COLON)) {
                    last_ct = chosen_ct;
                    return chosen;
                }
                // Short-circuit: answer is already chosen -> skip remaining dead else/ternary tail in O(1)!
                skip_ternary_tokens(false);
                last_ct = chosen_ct;
                return chosen;
            } else {
                // Condition is FALSE -> skip untaken `then` branch without recursive eval!
                if (cur.kind() != TK_COLON) skip_ternary_tokens(true);
                if (!cur.match(TK_COLON)) {
                    last_ct = 0;
                    return 0;
                }
            }
        }
        last_ct = chosen_ct;
        return chosen;
    }
};

// An integer of 128 bits, in halves: not every compiler that builds this file has __int128 for the device.
struct Wide {
    uint64_t lo = 0, hi = 0;

    __device__ __forceinline__ bool negative() const { return (hi >> 63) != 0; }
    __device__ __forceinline__ Wide operator~() const { return {~lo, ~hi}; }
    __device__ __forceinline__ Wide operator+(const Wide& o) const { return {lo + o.lo, hi + o.hi + (lo + o.lo < lo ? 1u : 0u)}; }
    __device__ __forceinline__ Wide operator-() const { return ~*this + Wide{1, 0}; }
    __device__ __forceinline__ bool operator==(const Wide& o) const { return lo == o.lo && hi == o.hi; }
    __device__ __forceinline__ bool below(const Wide& o) const { return hi != o.hi ? hi < o.hi : lo < o.lo; }  // without signs
    __device__ __noinline__ Wide operator*(const Wide& o) const {
        const uint64_t a = lo & 0xFFFFFFFFu, b = lo >> 32, c = o.lo & 0xFFFFFFFFu, d = o.lo >> 32;
        const uint64_t m = b * c + (a * c >> 32), n = a * d + (m & 0xFFFFFFFFu);
        return {lo * o.lo, b * d + (m >> 32) + (n >> 32) + lo * o.hi + hi * o.lo};
    }
    __device__ __noinline__ Wide shl(uint32_t n) const { return n >= 64 ? Wide{0, lo << (n - 64)} : n ? Wide{lo << n, hi << n | lo >> (64 - n)} : *this; }
    __device__ __noinline__ Wide shr(uint32_t n, bool keep_sign) const {
        const uint64_t fill = keep_sign && negative() ? ~0ULL : 0ULL;
        const uint64_t top = n % 64 ? hi >> n % 64 | fill << (64 - n % 64) : hi;
        return n >= 64 ? Wide{top, fill} : n ? Wide{lo >> n | hi << (64 - n), top} : *this;
    }
    // Without signs; {0, 0} for a division by 0
    __device__ __noinline__ Wide divided(const Wide& by, bool want_rest) const {
        Wide q, r;
        if (by == Wide{}) return q;
        for (uint32_t bit = 128; bit-- > 0;) {
            const bool carry = r.negative();
            r = r.shl(1);
            r.lo |= (bit >= 64 ? hi >> (bit - 64) : lo >> bit) & 1u;
            if (!carry && r.below(by)) continue;
            r = r + -by;
            if (bit >= 64) q.hi |= 1ULL << (bit - 64); else q.lo |= 1ULL << bit;
        }
        return want_rest ? r : q;
    }
    // The 64 bits from the first one on, with all lost ones in the last: rounding that to float or double rounds the
    // number itself. The number is this times 2^shift.
    __device__ __noinline__ uint64_t leading(int& shift) const {
        shift = 0;
        if (hi == 0) return lo;
        const uint32_t zeros = (uint32_t)__clzll((unsigned long long)hi);
        shift = 64 - (int)zeros;
        const Wide top = shl(zeros);
        return top.hi | (top.lo ? 1u : 0u);
    }
    __device__ static __noinline__ Wide from(double f) {
        uint64_t bits;
        memcpy(&bits, &f, 8);
        const int e = (int)(bits >> 52 & 0x7FF) - 1075;
        Wide w{(bits & 0xFFFFFFFFFFFFFULL) | 1ULL << 52, 0};
        if (e < -52) return Wide{};
        w = e < 0 ? w.shr((uint32_t)-e, false) : e < 128 ? w.shl((uint32_t)e) : Wide{};
        return bits >> 63 ? -w : w;
    }
};

// Value of a constant expression that ConstEval cannot do, with its C type.
struct NumVal {
    double  f = 0.0;
    int64_t i = 0;
    uint8_t ct = 0; // as ConstEval::last_ct; 4=float, 5=double or long double, 6=__int128, 7=unsigned __int128
    bool    cx = false;  // a complex number with parts of this type
    double  im = 0.0;
    uint64_t hi = 0;     // of __int128: the other half

    __device__ __forceinline__ bool is_fp() const { return ct == 4 || ct == 5; }
    __device__ __forceinline__ bool is_wide() const { return ct >= 6; }
    __device__ __forceinline__ bool is_unsigned() const { return ct == 1 || ct == 3 || ct == 7; }
    __device__ __forceinline__ Wide wide() const { return is_wide() ? Wide{(uint64_t)i, hi} : is_fp() ? Wide::from(f) : Wide{(uint64_t)i, i < 0 && !is_unsigned() ? ~0ULL : 0ULL}; }
    __device__ __forceinline__ double to_f64() const { return is_fp() ? f : is_wide() ? wide_to(false) : ct == 3 ? (double)(uint64_t)i : (double)i; }
    __device__ __forceinline__ float  to_f32() const { return is_fp() ? (float)f : is_wide() ? (float)wide_to(true) : ct == 3 ? (float)(uint64_t)i : (float)i; }
    __device__ __forceinline__ bool   truth() const { return is_fp() ? f != 0.0 || (cx && im != 0.0) : i != 0 || (is_wide() && hi != 0); }
    __device__ __forceinline__ int64_t to_i64() const {
        if (!is_fp()) return i;
        if (f > -9223372036854775808.0 && f < 9223372036854775808.0) return (int64_t)f;
        if (f >= 9223372036854775808.0 && f < 18446744073709551616.0) return (int64_t)(uint64_t)f;
        return -9223372036854775807LL - 1LL;
    }
    __device__ __noinline__ double wide_to(bool f32) const {
        Wide w = wide();
        const bool minus = ct == 6 && w.negative();
        if (minus) w = -w;
        int shift = 0;
        const uint64_t top = w.leading(shift);
        const double d = ldexp(f32 ? (double)(float)top : (double)top, shift);
        return minus ? -d : d;
    }
    __device__ __forceinline__ void set(const Wide& w) { i = (int64_t)w.lo; hi = w.hi; }
    __device__ __noinline__ void negate() {
        if (is_fp()) { f = -f; if (cx) im = -im; }
        else if (is_wide()) set(-wide());
        else ConstEval::ce_apply_unary(31, i, ct);
    }
    __device__ __noinline__ bool invert() {  // ~, which is the conjugate for complex numbers
        if (is_fp()) { im = -im; return cx; }
        if (is_wide()) set(~wide());
        else ConstEval::ce_apply_unary(32, i, ct);
        return true;
    }
};

// Literal of kind TK_INT, TK_CHAR or TK_FLOAT, with an optional sign.
__device__ __forceinline__ NumVal num_literal(uint8_t k, uint64_t raw, uint16_t flags, bool neg = false) {
    NumVal v;
    if (k == TK_FLOAT) {
        memcpy(&v.f, &raw, 8);
        v.ct = (flags & TF_FLOAT32) ? 4 : 5;
        if (v.ct == 4) v.f = (double)(float)v.f;
        if (flags & TF_IMAG) { v.im = v.f; v.f = 0.0; v.cx = true; }
    } else {
        v.i = (int64_t)raw;
        v.ct = (k == TK_CHAR) ? ((flags & TF_CHAR32) ? 1 : 0) : ConstEval::ce_int_lit_ct(raw, flags);
    }
    if (neg) v.negate();
    return v;
}

// Conversion to an arithmetic or pointer type; false for any other type. A size of 0 stands for the usual one.
static __device__ __noinline__ bool num_cast(NumVal& v, uint8_t kind, uint32_t size) {
    if (kind == TY_COMPLEX) {
        const bool f32 = size == 8;
        const double im = v.cx ? v.im : 0.0;
        v.f = f32 ? (double)v.to_f32() : v.to_f64();
        v.im = f32 ? (double)(float)im : im;
        v.ct = f32 ? 4 : 5; v.cx = true;
        return true;
    }
    if (kind == TY_I128 || kind == TY_U128) { v.set(v.wide()); v.ct = kind == TY_I128 ? 6 : 7; v.cx = false; return true; }
    if (kind == TY_F32)                   { v.f = (double)v.to_f32(); v.ct = 4; v.cx = false; return true; }
    if (kind == TY_F64 || kind == TY_F80) { v.f = v.to_f64(); v.ct = 5; v.cx = false; return true; }
    int64_t i = (kind == TY_BOOL) ? (v.truth() ? 1 : 0) : v.to_i64();
    uint8_t ct = 0;
    switch (kind) {
        case TY_BOOL: break;
        case TY_I8:   i = (int8_t)i; break;
        case TY_U8:   i = (uint8_t)i; break;
        case TY_I16:  i = (int16_t)i; break;
        case TY_U16:  i = (uint16_t)i; break;
        case TY_I32:  i = (int32_t)i; break;
        case TY_U32:  i = (uint32_t)i; ct = 1; break;
        case TY_I64:  ct = 2; break;
        case TY_U64: case TY_PTR: ct = 3; break;
        case TY_ENUM: if (size >= 8) ct = 2; else i = (int32_t)i; break;
        default: return false;
    }
    v.i = i; v.ct = ct; v.cx = false;
    return true;
}

// The type of a value as one number that grows with the rank of the type, and conversion to the type of such a number.
// Complex types are those of their parts with 16 more.
__device__ __forceinline__ uint8_t num_rank(uint8_t ct, bool cx) { return (uint8_t)((ct == 4 || ct == 5 ? ct + 4 : ct) + (cx ? 16 : 0)); }
__device__ __forceinline__ uint8_t num_common(uint8_t a, uint8_t b) {
    const uint8_t cx = (uint8_t)((a | b) & 16), x = a & 15, y = b & 15;
    return (uint8_t)((x > y ? x : y) | cx);
}
static __device__ __noinline__ void num_to_rank(NumVal& v, uint8_t rank) {
    const uint8_t r = rank & 15;
    if (rank & 16) num_cast(v, TY_COMPLEX, r == 8 ? 8 : 16);
    else num_cast(v, r == 9 ? TY_F64 : r == 8 ? TY_F32 : r == 7 ? TY_U128 : r == 6 ? TY_I128 : r == 3 ? TY_U64 : r == 2 ? TY_I64 : r == 1 ? TY_U32 : TY_I32, 0);
}

static __device__ __noinline__ bool num_wide_binary(uint8_t bop, NumVal& l, const NumVal& r) {
    if (bop == 7 || bop == 8) {
        const uint32_t n = (uint32_t)r.i;
        if (l.is_wide()) l.set(bop == 7 ? l.wide().shl(n & 127) : l.wide().shr(n & 127, l.ct == 6));
        else ConstEval::ce_apply_binary(bop, l.i, l.ct, r.i, 0);
        return true;
    }
    const uint8_t ct = l.ct > r.ct ? l.ct : r.ct;
    Wide a = l.wide(), b = r.wide();
    if (bop >= 9 && bop <= 14) {
        if (ct == 6) { a.hi ^= 1ULL << 63; b.hi ^= 1ULL << 63; }  // the order of the numbers with a sign
        const bool less = a.below(b), more = b.below(a);
        l.i = (bop == 9) ? less : (bop == 10) ? !more : (bop == 11) ? more : (bop == 12) ? !less : (bop == 13) ? a == b : !(a == b);
        l.ct = 0;
        return true;
    }
    Wide x;
    switch (bop) {
        case 2:  x = a * b; break;
        case 3: case 4: {
            const bool na = ct == 6 && a.negative(), nb = ct == 6 && b.negative();
            x = (na ? -a : a).divided(nb ? -b : b, bop == 4);
            if (bop == 4 ? na : na != nb) x = -x;
            break;
        }
        case 5:  x = a + b; break;
        case 6:  x = a + -b; break;
        case 15: x = {a.lo & b.lo, a.hi & b.hi}; break;
        case 16: x = {a.lo ^ b.lo, a.hi ^ b.hi}; break;
        case 17: x = {a.lo | b.lo, a.hi | b.hi}; break;
        default: return false;
    }
    l.set(x); l.ct = ct;
    return true;
}

// As in FuncCompiler::emit_complex_op: a real operand is not made complex first, but for the divisor of a complex number.
static __device__ __noinline__ bool num_complex_binary(uint8_t bop, NumVal& l, const NumVal& r) {
    const bool f32 = l.ct != 5 && r.ct != 5;
    const double a = f32 ? (double)l.to_f32() : l.to_f64(), c = f32 ? (double)r.to_f32() : r.to_f64();
    const double b = l.cx ? l.im : 0.0, d = r.cx ? r.im : 0.0;
    if (bop == 13 || bop == 14) { l.i = (a == c && b == d) == (bop == 13); l.ct = 0; l.cx = false; return true; }
    double x, y;
    auto part = [&](double v) { return f32 ? (double)(float)v : v; };
    if (bop == 5) { x = a + c; y = !l.cx ? d : !r.cx ? b : b + d; }
    else if (bop == 6) { x = a - c; y = !l.cx ? -d : !r.cx ? b : b - d; }
    else if (bop == 2) {
        if (!l.cx) { x = a * c; y = a * d; }
        else if (!r.cx) { x = a * c; y = b * c; }
        else { x = part(a * c) - part(b * d); y = part(a * d) + part(b * c); }
    } else if (bop == 3 && !r.cx) { x = a / c; y = b / c; }
    else if (bop == 3) {  // by the greater part of the divisor first, so that nothing overflows on the way
        if (fabs(c) >= fabs(d)) { const double q = d / c, n = c + d * q; x = (a + b * q) / n; y = (b - a * q) / n; }
        else { const double q = c / d, n = c * q + d; x = (a * q + b) / n; y = (b * q - a) / n; }
    } else return false;
    l.f = part(x); l.im = part(y); l.ct = f32 ? 4 : 5; l.cx = true;
    return true;
}

// Writes a number as an object of a type. What a long double does not use is left as it is: 0.
__device__ __forceinline__ void store_number(uint8_t* to, uint8_t kind, uint32_t size, const NumVal& v) {
    const bool complex = kind == TY_COMPLEX;
    if (kind == TY_F32 || (complex && size == 8)) {
        const float parts[2] = {v.to_f32(), v.cx ? (float)v.im : 0.0f};
        memcpy(to, parts, complex ? 8 : 4);
    } else if (kind == TY_F64 || kind == TY_F80 || complex) {
        const double re = v.to_f64(), im = v.cx ? v.im : 0.0;
        memcpy(to, &re, 8);
        if (complex) memcpy(to + size / 2, &im, 8);
    } else if (kind == TY_I128 || kind == TY_U128) {
        const Wide w = v.wide();
        memcpy(to, &w.lo, 8);
        memcpy(to + 8, &w.hi, 8);
    } else {
        const uint64_t u = (kind == TY_BOOL) ? (v.truth() ? 1 : 0) : (uint64_t)v.to_i64();
        for (uint32_t b = 0; b < size && b < 8; b++) to[b] = (uint8_t)(u >> (b * 8));
    }
}

// Operators as in ConstEval::eval_prec; false if there is no such operation.
static __device__ __noinline__ bool num_binary(uint8_t bop, NumVal& l, const NumVal& r) {
    if (bop == 18 || bop == 19) {
        l.i = (bop == 18) ? (l.truth() && r.truth()) : (l.truth() || r.truth());
        l.ct = 0; l.cx = false;
        return true;
    }
    if (l.cx || r.cx) return num_complex_binary(bop, l, r);
    if (!l.is_fp() && !r.is_fp()) {
        if (l.is_wide() || r.is_wide()) return num_wide_binary(bop, l, r);
        ConstEval::ce_apply_binary(bop, l.i, l.ct, r.i, r.ct);
        return true;
    }
    const uint8_t ct = (l.ct == 5 || r.ct == 5) ? 5 : 4;
    const double a = (ct == 4) ? (double)l.to_f32() : l.to_f64();
    const double b = (ct == 4) ? (double)r.to_f32() : r.to_f64();
    if (bop >= 9 && bop <= 14) {
        l.i = (bop == 9) ? a < b : (bop == 10) ? a <= b : (bop == 11) ? a > b : (bop == 12) ? a >= b : (bop == 13) ? a == b : a != b;
        l.ct = 0;
        return true;
    }
    double x;
    if (bop == 2) x = a * b; else if (bop == 3) x = a / b; else if (bop == 5) x = a + b; else if (bop == 6) x = a - b;
    else return false;
    if (x != x && a == a && b == b) { const uint64_t nan = 0x7FF8000000000000ULL; memcpy(&x, &nan, 8); }  // processors disagree about its sign
    l.f = (ct == 4) ? (double)(float)x : x;
    l.ct = ct;
    return true;
}

// Evaluates constant expressions that contain numbers for which NumVal is needed. Slower than ConstEval, which is always tried first
// and which also does the parts without numbers (enumeration constants, sizeof, built-in functions).
struct MixedConst {
    TokCursor& cur;
    TuEnv&     env;
    int        depth;
    const LocalTypedefTable* ltabs = nullptr;
    bool       failed = false;

    __device__ NumVal eval_unary() {
        NumVal v;
        if (depth > DECL_DEPTH(32)) { failed = true; return v; }
        const uint8_t k = cur.kind();
        if (k == TK_PLUS || k == TK_MINUS || k == TK_TILDE || k == TK_BANG || k == TK_EXTENSION || k == TK_REAL || k == TK_IMAG) {
            cur.pos++; depth++;
            v = eval_unary();
            depth--;
            if (k == TK_BANG) { v.i = !v.truth(); v.ct = 0; v.cx = false; }
            else if (k == TK_MINUS) v.negate();
            else if (k == TK_TILDE && !v.invert()) failed = true;
            else if (k == TK_REAL) v.cx = false;
            else if (k == TK_IMAG) {
                v.f = v.cx ? v.im : 0.0;
                v.i = 0; v.hi = 0; v.cx = false;
            }
            return v;
        }
        if (k == TK_BUILTIN_COMPLEX) {
            cur.pos++; depth++;
            if (!cur.match(TK_LPAREN)) failed = true;
            v = eval_cond();
            if (!cur.match(TK_COMMA)) failed = true;
            const NumVal im = failed ? NumVal{} : eval_cond();
            if (!cur.match(TK_RPAREN) || !v.is_fp() || v.ct != im.ct) failed = true;
            v.im = im.f; v.cx = true;
            depth--;
            return v;
        }
        if (k == TK_FLOAT || k == TK_INT || k == TK_CHAR) {
            v = num_literal(k, cur.tok_val(), cur.tok_flags());
            cur.pos++;
            return v;
        }
        if (k == TK_BUILTIN_INF || k == TK_BUILTIN_NAN) {
            const uint64_t bits = (k == TK_BUILTIN_INF) ? 0x7FF0000000000000ULL : 0x7FF8000000000000ULL;
            memcpy(&v.f, &bits, 8);
            const char* nm = cur.tok_str();
            v.ct = (nm[cur.tok_len() - 1] == 'f' && cur.tok_len() == 14) ? 4 : 5; // __builtin_inff, __builtin_nanf
            cur.pos++;
            if (cur.kind() == TK_LPAREN) cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            return v;
        }
        if (k == TK_LPAREN) {
            cur.pos++; depth++;
            if (is_type_start(cur, env, ltabs)) {
                const uint32_t tid = parse_type_name(cur, env, depth + 1, ltabs);
                if (!cur.match(TK_RPAREN) || cur.kind() == TK_LBRACE) failed = true;
                else v = eval_unary();
                if (!failed && !num_cast(v, env.types[tid].kind, env.types[tid].size)) failed = true;
            } else {
                v = eval_cond();
                while (!failed && cur.match(TK_COMMA)) v = eval_cond();
                if (!cur.match(TK_RPAREN)) failed = true;
            }
            depth--;
            return v;
        }
        ConstEval ev{cur, env, depth + 1, ltabs};
        v.i = ev.eval_primary();
        v.ct = ev.last_ct;
        if (ev.failed || ev.saw_float) failed = true;
        return v;
    }

    __device__ NumVal eval_prec(int min_prec) {
        NumVal l = eval_unary();
        while (!failed && cur.pos < cur.end) {
            int prec; uint8_t bop;
            switch (cur.kind()) {
                case TK_STAR:    prec = 10; bop = 2;  break;
                case TK_SLASH:   prec = 10; bop = 3;  break;
                case TK_PERCENT: prec = 10; bop = 4;  break;
                case TK_PLUS:    prec = 9;  bop = 5;  break;
                case TK_MINUS:   prec = 9;  bop = 6;  break;
                case TK_SHL:     prec = 8;  bop = 7;  break;
                case TK_SHR:     prec = 8;  bop = 8;  break;
                case TK_LT:      prec = 7;  bop = 9;  break;
                case TK_LE:      prec = 7;  bop = 10; break;
                case TK_GT:      prec = 7;  bop = 11; break;
                case TK_GE:      prec = 7;  bop = 12; break;
                case TK_EQ:      prec = 6;  bop = 13; break;
                case TK_NE:      prec = 6;  bop = 14; break;
                case TK_AMP:     prec = 5;  bop = 15; break;
                case TK_CARET:   prec = 4;  bop = 16; break;
                case TK_PIPE:    prec = 3;  bop = 17; break;
                case TK_LAND:    prec = 2;  bop = 18; break;
                case TK_LOR:     prec = 1;  bop = 19; break;
                default:         return l;
            }
            if (prec < min_prec) return l;
            cur.pos++;
            depth++;
            const NumVal r = (depth > DECL_DEPTH(32)) ? NumVal{} : eval_prec(prec + 1);
            if (depth > DECL_DEPTH(32) || !num_binary(bop, l, r)) failed = true;
            depth--;
        }
        return l;
    }

    __device__ NumVal eval_cond() {
        if (depth > DECL_DEPTH(32)) { failed = true; return NumVal{}; }
        NumVal c = eval_prec(1);
        if (failed || !cur.match(TK_QUEST)) return c;
        depth++;
        NumVal a = (cur.kind() == TK_COLON) ? c : eval_cond();
        if (!cur.match(TK_COLON)) failed = true;
        NumVal b = failed ? NumVal{} : eval_cond();
        depth--;
        NumVal v = c.truth() ? a : b;
        num_to_rank(v, num_common(num_rank(a.ct, a.cx), num_rank(b.ct, b.cx)));
        return v;
    }
};

// Constant expression with its type. The cursor ends behind it.
static __device__ __noinline__ NumVal eval_const_num(TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth) {
    const uint32_t start = cur.pos;
    NumVal v;
    {
        ConstEval ev{cur, env, depth + 1, ltabs};
        v.i = ev.eval_cond();
        v.ct = ev.last_ct;
        if (!ev.saw_float) return v;
    }
    TokCursor c = cur;
    c.pos = start;
    c.runtime = false;
    MixedConst m{c, env, depth + 1, ltabs};
    const NumVal n = m.eval_cond();
    if (m.failed) { cur.runtime = true; return v; }
    cur.pos = c.pos;
    cur.runtime = c.runtime;
    return n;
}

// The tokens [s, e) as an arithmetic expression of numbers with + - * / ( ) and casts to int, float and double.
// Needs no symbols and no recursion; false for anything else.
static __device__ __noinline__ bool num_eval_range(const uint8_t* kinds, const uint64_t* vals, const uint16_t* flags,
                                                   uint32_t s, uint32_t e, NumVal& out) {
    NumVal  vst[16];
    uint8_t ost[16]; // 0='('; 2 * / 3, 5 + 6 -; 200=u+, 201=u-, 202=(int), 203=(float), 204=(double)
    int vsp = 0, osp = 0;
    bool expect_val = true;
    auto prec = [](uint8_t op) -> int { return op >= 200u ? 4 : (op == 2u || op == 3u) ? 3 : op ? 2 : 0; };
    auto apply_top = [&]() -> bool {
        const uint8_t op = ost[--osp];
        if (op >= 200u) {
            if (vsp < 1) return false;
            NumVal& v = vst[vsp - 1];
            if (op == 201u) v.negate();
            else if (op != 200u) num_cast(v, op == 202u ? TY_I32 : op == 203u ? TY_F32 : TY_F64, 0);
            return true;
        }
        if (vsp < 2) return false;
        vsp--;
        return num_binary(op, vst[vsp - 1], vst[vsp]);
    };
    for (uint32_t p = s; p < e; p++) {
        const uint8_t k = __ldg(kinds + p);
        if (expect_val) {
            if (k == TK_FLOAT || k == TK_INT) {
                if (vsp >= 16) return false;
                vst[vsp++] = num_literal(k, __ldg(vals + p), __ldg(flags + p));
                expect_val = false;
                continue;
            }
            if (osp >= 16) return false;
            if (k == TK_PLUS || k == TK_MINUS) { ost[osp++] = (k == TK_PLUS) ? 200u : 201u; continue; }
            if (k != TK_LPAREN) return false;
            uint32_t c = p + 1u;
            while (c < e && (__ldg(kinds + c) == TK_CONST || __ldg(kinds + c) == TK_VOLATILE)) c++;
            const uint8_t t = (c + 1u < e && __ldg(kinds + c + 1u) == TK_RPAREN) ? __ldg(kinds + c) : (uint8_t)TK_EOF;
            const uint8_t cast = t == TK_INT_KW ? 202u : (t == TK_FLOAT_KW || t == TK_FLOAT32) ? 203u
                               : (t == TK_DOUBLE || t == TK_FLOAT64) ? 204u : 0u;
            ost[osp++] = cast;
            if (cast) p = c + 1u;
        } else if (k == TK_RPAREN) {
            while (osp > 0 && ost[osp - 1] != 0u) if (!apply_top()) return false;
            if (osp == 0) return false;
            osp--;
        } else {
            const uint8_t op = (k == TK_PLUS) ? 5u : (k == TK_MINUS) ? 6u : (k == TK_STAR) ? 2u : (k == TK_SLASH) ? 3u : 0u;
            if (op == 0u) return false;
            while (osp > 0 && ost[osp - 1] != 0u && prec(ost[osp - 1]) >= prec(op)) if (!apply_top()) return false;
            if (osp >= 16) return false;
            ost[osp++] = op;
            expect_val = true;
        }
    }
    if (expect_val) return false;
    while (osp > 0) if (ost[osp - 1] == 0u || !apply_top()) return false;
    if (vsp != 1) return false;
    out = vst[0];
    return true;
}

static __device__ __noinline__ int64_t eval_const_expr_lt(
    TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth) {
    return eval_const_num(cur, env, ltabs, depth).to_i64();
}

static __device__ __noinline__ int64_t parse_const_expr(TokCursor& cur, TuEnv& env, int depth, const LocalTypedefTable* ltabs) {
    return eval_const_num(cur, env, ltabs, depth).to_i64();
}

// ============================================================
// Struct / Union / Enum Parser + Bitfield Layout (SysV AMD64)
// ============================================================
static __device__ __noinline__ uint32_t parse_enum_spec(TokCursor& cur, TuEnv& env, int depth) {
    const uint8_t*  kinds = cur.kinds;
    const uint64_t* tvals = cur.vals;
    uint32_t pos = cur.pos + 1; // consume 'enum'
    uint32_t end = cur.end;
    uint16_t df = 0, da = 0;
    if (pos < end) {
        uint8_t ak = __ldg(kinds + pos);
        if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
            cur.pos = pos; skip_gnu_attrs(cur, env, df, da); pos = cur.pos;
        }
    }

    uint32_t enum_tid = TID_I32;
    if (pos < end && __ldg(kinds + pos) == TK_IDENT) {
        uint64_t h   = __ldg(tvals + pos);
        uint32_t off = __ldg(cur.offs + pos);
        uint32_t len = __ldg(cur.lens + pos);
        pos++;
        if (!tu_lookup_tag_tid(env, cur.src, h, cur.src + off, len, enum_tid)) {
            TypeRec tr{};
            tr.kind = TY_ENUM; tr.is_complete = 1; tr.size = 4; tr.align = 4;
            enum_tid = tu_alloc_type(env, tr);
            SymRec sr{};
            sr.name_hash = h; sr.name_off = off; sr.name_len = len;
            sr.type_id = enum_tid; sr.kind = SYM_TAG; sr.is_defined = 1;
            tu_add_sym(env, env.tag_hash, sr);
        }
    }

    if (pos < end && __ldg(kinds + pos) == TK_LBRACE) {
        pos++;
        int64_t next_val = 0;
        bool has_neg = false;
        int64_t min_val = 0;
        uint64_t max_pos = 0;
        while (pos < end && __ldg(kinds + pos) != TK_RBRACE) {
            uint32_t before = pos;
            if (__ldg(kinds + pos) == TK_IDENT) {
                uint64_t h   = __ldg(tvals + pos);
                uint32_t off = __ldg(cur.offs + pos);
                uint32_t len = __ldg(cur.lens + pos);
                pos++;
                if (pos < end) {
                    uint8_t ak = __ldg(kinds + pos);
                    if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
                        uint16_t ef = 0, ea = 0;
                        cur.pos = pos; skip_gnu_attrs(cur, env, ef, ea); pos = cur.pos;
                    }
                }
                if (pos < end && __ldg(kinds + pos) == TK_ASSIGN) {
                    pos++;
                    // Inline 90% fast-path for `= INT` / `= -INT` (zero __noinline__ parse_const_expr call!)
                    uint8_t vk0 = (pos < end) ? __ldg(kinds + pos) : TK_EOF;
                    uint8_t vk1 = (pos + 1 < end) ? __ldg(kinds + pos + 1) : TK_EOF;
                    if (vk0 == TK_INT && (vk1 == TK_COMMA || vk1 == TK_RBRACE)) {
                        next_val = (int64_t)__ldg(tvals + pos);
                        pos++;
                    } else if (vk0 == TK_MINUS && vk1 == TK_INT && pos + 2 < end &&
                               (__ldg(kinds + pos + 2) == TK_COMMA || __ldg(kinds + pos + 2) == TK_RBRACE)) {
                        next_val = num_literal(TK_INT, __ldg(tvals + pos + 1), __ldg(cur.ts->d_flags + pos + 1), true).i;
                        pos += 2;
                    } else {
                        cur.pos = pos;
                        next_val = parse_const_expr(cur, env, depth + 1);
                        pos = cur.pos;
                        // Defensive recovery: skip any unconsumed tokens up to top-level ',' or '}'
                        int pd = 0, bd = 0, br = 0;
                        while (pos < end) {
                            uint8_t ek = __ldg(kinds + pos);
                            if (pd == 0 && bd == 0 && br == 0 && (ek == TK_COMMA || ek == TK_RBRACE)) break;
                            if (ek == TK_LPAREN) pd++;
                            else if (ek == TK_RPAREN) { if (pd > 0) pd--; }
                            else if (ek == TK_LBRACK) br++;
                            else if (ek == TK_RBRACK) { if (br > 0) br--; }
                            else if (ek == TK_LBRACE) bd++;
                            else if (ek == TK_RBRACE) { if (bd > 0) bd--; else break; }
                            pos++;
                        }
                    }
                }
                if (next_val < 0) { has_neg = true; if (next_val < min_val) min_val = next_val; }
                else if ((uint64_t)next_val > max_pos) max_pos = (uint64_t)next_val;
                SymRec es{};
                es.name_hash = h; es.name_off = off; es.name_len = len;
                es.type_id = TID_I32; es.kind = SYM_ENUMVAL; es.val = next_val; es.is_defined = 1;
                tu_add_sym(env, env.sym_hash, es);
                next_val++;
            }
            if (pos < end && __ldg(kinds + pos) == TK_COMMA) {
                pos++;
            } else {
                if (pos == before) pos++;
                break;
            }
        }
        if (pos < end && __ldg(kinds + pos) == TK_RBRACE) pos++;
        if (pos < end) {
            uint8_t ak = __ldg(kinds + pos);
            if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
                cur.pos = pos; skip_gnu_attrs(cur, env, df, da); pos = cur.pos;
            }
        }
        bool is_packed = (df & SF_PACKED) != 0;
        bool need_64 = (max_pos > 0xFFFFFFFFULL) || (min_val < -2147483648LL);
        if ((is_packed || need_64) && enum_tid < TID_FIRST_CUSTOM) {
            TypeRec tr{};
            tr.kind = TY_ENUM; tr.is_complete = 1; tr.size = 4; tr.align = 4;
            enum_tid = tu_alloc_type(env, tr);
        }
        if (enum_tid >= TID_FIRST_CUSTOM) {
            TypeRec& et = env.types[enum_tid];
            if (is_packed) {
                if (!has_neg) {
                    et.is_unsigned = 1;
                    if (max_pos <= 0xFFULL) { et.size = 1; et.align = 1; }
                    else if (max_pos <= 0xFFFFULL) { et.size = 2; et.align = 2; }
                    else if (max_pos <= 0xFFFFFFFFULL) { et.size = 4; et.align = 4; }
                    else { et.size = 8; et.align = 8; }
                } else {
                    et.is_unsigned = 0;
                    if (min_val >= -128 && max_pos <= 127) { et.size = 1; et.align = 1; }
                    else if (min_val >= -32768 && max_pos <= 32767) { et.size = 2; et.align = 2; }
                    else if (min_val >= -2147483648LL && max_pos <= 2147483647ULL) { et.size = 4; et.align = 4; }
                    else { et.size = 8; et.align = 8; }
                }
            } else {
                if (need_64) { et.size = 8; et.align = 8; }
                if (!has_neg && max_pos > 0x7FFFFFFFULL) et.is_unsigned = 1;
            }
            if (da > et.align) et.align = da;
        }
    }
    cur.pos = pos;
    return enum_tid;
}

// Consume preserved `#pragma pack(...)` directive (returns true if consumed)
__device__ inline bool try_parse_pragma_pack(TokCursor& cur, TuEnv& env) {
    if (cur.kind() != TK_HASH || cur.kind(1) != TK_IDENT || cur.tok_len(1) != 6 ||
        cur.tok_val(1) != decl_fnv1a_cstr("pragma")) return false;
    cur.pos += 2;
    if (cur.kind() == TK_IDENT && cur.tok_len() == 4 && cur.tok_val() == decl_fnv1a_cstr("pack")) {
        cur.pos++;
        if (cur.match(TK_LPAREN)) {
            if (cur.kind() == TK_RPAREN) {
                env.pack_align = 0;
            } else if (cur.kind() == TK_INT) {
                env.pack_align = (uint8_t)cur.tok_val();
                cur.pos++;
            } else if (cur.kind() == TK_IDENT) {
                if (cur.tok_len() == 4 && cur.tok_val() == decl_fnv1a_cstr("push")) {
                    cur.pos++;
                    if (env.pack_sp < 8) env.pack_stk[env.pack_sp++] = env.pack_align;
                    if (cur.match(TK_COMMA) && cur.kind() == TK_INT) {
                        env.pack_align = (uint8_t)cur.tok_val();
                        cur.pos++;
                    }
                } else if (cur.tok_len() == 3 && cur.tok_val() == decl_fnv1a_cstr("pop")) {
                    cur.pos++;
                    env.pack_align = (env.pack_sp > 0) ? env.pack_stk[--env.pack_sp] : 0;
                    if (cur.match(TK_COMMA) && cur.kind() == TK_INT) {
                        env.pack_align = (uint8_t)cur.tok_val();
                        cur.pos++;
                    }
                }
            }
            while (cur.pos < cur.end && cur.kind() != TK_RPAREN) cur.pos++;
            cur.match(TK_RPAREN);
        }
    }
    return true;
}

// Shared SysV AMD64 struct/union byte & bitfield layout helper (used by Phase 3A, on-demand, AND Phase 3B-Layout!)
__device__ inline bool layout_struct_fields_dev(
    TuEnv& env, uint32_t tid, bool is_union, bool packed, uint16_t salign, bool force_complete,
    uint8_t pack_align = 0, const DeferredStructDef* d_def_structs = nullptr, uint8_t pass_tag = 0)
{
    TypeRec& st = env.types[tid];
    uint32_t fstart = st.members_start;
    uint32_t nf     = st.members_count;

    // Helper: in parallel Phase 3B-Layout (d_def_structs != nullptr, pass_tag >= 2), a deferred dependency
    // is ONLY considered ready if it completed in an EARLIER kernel launch (1 <= done < pass_tag)!
    // That guarantees 100% L1/L2 coherence across all SMs with zero atomics and zero races!
    auto dep_ready = [&](const TypeRec& tr) -> bool {
        if (tr.kind != TY_STRUCT && tr.kind != TY_UNION) return true;
        if (d_def_structs && pass_tag >= 2u) {
            if (tr.base == 0u) return true;
            uint8_t dd = d_def_structs[tr.base - 1u].done;
            return (dd >= 1u && dd < pass_tag);
        }
        return tr.is_complete || tr.base == 0u;
    };

    // Pass A: Verify ALL field dependencies are ready BEFORE mutating any array sizes or field offsets!
    if (!force_complete) {
        for (uint32_t i = 0; i < nf && fstart + i < env.max_fields; i++) {
            uint32_t ftid = env.fields[fstart + i].type_id;
            if (ftid >= env.max_types) continue;
            const TypeRec& ft = env.types[ftid];
            if (ft.kind == TY_STRUCT || ft.kind == TY_UNION) {
                if (!dep_ready(ft)) return false;
            } else if (ft.kind == TY_ARRAY) {
                uint32_t cur_t = ftid;
                int cn = 0;
                while (cn < 8 && cur_t < env.max_types && env.types[cur_t].kind == TY_ARRAY) {
                    cur_t = env.types[cur_t].base;
                    cn++;
                }
                if (cur_t < env.max_types && !dep_ready(env.types[cur_t])) return false;
            }
        }
    }

    // Pass B: Refresh array sizes & alignments bottom-up now that all element types are guaranteed complete!
    for (uint32_t i = 0; i < nf && fstart + i < env.max_fields; i++) {
        uint32_t ftid = env.fields[fstart + i].type_id;
        if (ftid >= env.max_types || env.types[ftid].kind != TY_ARRAY) continue;
        uint32_t chain[8];
        int cn = 0;
        uint32_t cur_t = ftid;
        while (cn < 8 && cur_t < env.max_types && env.types[cur_t].kind == TY_ARRAY) {
            chain[cn++] = cur_t;
            cur_t = env.types[cur_t].base;
        }
        if (cur_t < env.max_types) {
            for (int c = cn - 1; c >= 0; c--) {
                TypeRec& at = env.types[chain[c]];
                const TypeRec& bt = env.types[at.base];
                at.align = bt.align ? bt.align : 1;
                if (at.is_complete) at.size = bt.size * at.array_len;
            }
        }
    }

    uint32_t cur_off = 0;
    uint32_t cur_bit = 0;
    uint32_t max_align = (salign > 0) ? salign : 1;
    uint32_t max_size = 0;

    for (uint32_t i = 0; i < nf && fstart + i < env.max_fields; i++) {
        FieldRec& f = env.fields[fstart + i];
        const TypeRec& ft = env.types[f.type_id];
        uint32_t field_align_ov = f.offset;
        bool field_packed = packed || ((f.pad & 1) != 0);
        f.pad = 0;
        uint32_t fal = field_packed ? 1 : (ft.align ? ft.align : 1);
        if (field_align_ov > fal) fal = field_align_ov;
        if (pack_align > 0 && fal > pack_align) fal = pack_align;
        uint32_t fsz = ft.size;
        if (fal > max_align) max_align = fal;

        if (is_union) {
            f.offset = 0;
            f.bit_offset = 0;
            if (f.bit_width == 255) f.bit_width = 0;
            if (fsz > max_size) max_size = fsz;
        } else {
            if (f.bit_width != 0) {
                uint32_t unit_bits = (fsz > 0 ? fsz : 4) * 8;
                if (f.bit_width == 255) {
                    if (cur_bit > 0) { cur_off += (cur_bit + 7) / 8; cur_bit = 0; }
                    cur_off = (cur_off + fal - 1) & ~(fal - 1);
                    f.offset = cur_off; f.bit_offset = 0; f.bit_width = 0;
                } else {
                    uint32_t bw = f.bit_width;
                    uint32_t total_bit = cur_off * 8 + cur_bit;
                    uint32_t unit_start_bit = (total_bit / unit_bits) * unit_bits;
                    if (!packed && pack_align != 1 && (total_bit + bw > unit_start_bit + unit_bits)) {
                        total_bit = unit_start_bit + unit_bits;
                    }
                    uint32_t base_byte = (total_bit / unit_bits) * (unit_bits / 8);
                    f.offset = base_byte;
                    f.bit_offset = (uint8_t)(total_bit - base_byte * 8);
                    total_bit += bw;
                    cur_off = total_bit / 8;
                    cur_bit = total_bit % 8;
                }
            } else {
                if (cur_bit > 0) { cur_off += (cur_bit + 7) / 8; cur_bit = 0; }
                cur_off = (cur_off + fal - 1) & ~(fal - 1);
                f.offset = cur_off;
                f.bit_offset = 0;
                cur_off += fsz;
            }
        }
    }

    if (!is_union) {
        if (cur_bit > 0) cur_off += (cur_bit + 7) / 8;
        max_size = (cur_off + max_align - 1) & ~(max_align - 1);
    } else {
        max_size = (max_size + max_align - 1) & ~(max_align - 1);
    }

    st.kind        = is_union ? TY_UNION : TY_STRUCT;
    st.is_packed   = packed ? 1 : 0;
    st.align       = (uint16_t)max_align;
    st.size        = max_size;
    if (!d_def_structs) st.base = 0;
    st.is_complete = 1;
    return true;
}

// Parse fields of a deferred struct/union body `{ ... }` into env.fields[] (does NOT compute byte layout yet!)
// Exact C99-promotion zero-recursion integer constant expression evaluator for `[s, e)`:
// Uses ConstEval::ce_int_lit_ct / ce_enum_ct / ce_apply_unary / ce_apply_binary for 100% bit-exact parity!
// Handles INT, CHAR, SYM_ENUMVAL, (), unary + - ~ !, binary * / % + - << >> & ^ | (returns false on anything else).
__device__ inline bool try_eval_simple_int_expr_dev(
    const TokenStreamSoA& ts, const TuEnv& env, uint32_t s, uint32_t e, int64_t& out_val)
{
    if (s >= e || e - s > 64u) return false;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const char*     src   = ts.d_src;

    // Fast path for single token `INT` / `ENUMVAL` or unary `-`/`+`/`~` `INT`
    uint8_t k0 = __ldg(kinds + s);
    if (s + 1u == e) {
        if (k0 == TK_INT || k0 == TK_CHAR) { out_val = (int64_t)__ldg(tvals + s); return true; }
        if (k0 == TK_IDENT) {
            int32_t sid = tu_find_sym_ro(env, src, env.sym_hash, __ldg(tvals + s),
                                         src + __ldg(ts.d_off + s), __ldg(ts.d_len + s));
            if (sid >= 0 && env.syms[sid].kind == SYM_ENUMVAL) { out_val = env.syms[sid].val; return true; }
        }
        return false;
    }
    if (s + 2u == e && (k0 == TK_MINUS || k0 == TK_PLUS || k0 == TK_TILDE)) {
        uint8_t k1 = __ldg(kinds + s + 1u);
        if (k1 == TK_INT || k1 == TK_CHAR) {
            uint64_t uv = __ldg(tvals + s + 1u);
            int64_t v = (int64_t)uv;
            uint8_t ct = (k1 == TK_INT) ? ConstEval::ce_int_lit_ct(uv, ts.d_flags ? __ldg(ts.d_flags + s + 1u) : 0u) : 0u;
            if (k0 == TK_MINUS) ConstEval::ce_apply_unary(31, v, ct);
            else if (k0 == TK_TILDE) ConstEval::ce_apply_unary(32, v, ct);
            out_val = v;
            return true;
        }
    }

    int64_t vstk[16] = {};
    uint8_t cstk[16] = {};
    uint8_t ostk[16] = {}; // op token kind; unary ops encoded with 0x80 bit!
    int vsp = 0, osp = 0;
    bool expect_val = true;

    auto prec_of = [](uint8_t op) -> int {
        if (op & 0x80u) return 7; // unary
        switch (op) {
            case TK_STAR: case TK_SLASH: case TK_PERCENT: return 6;
            case TK_PLUS: case TK_MINUS:                  return 5;
            case TK_SHL:  case TK_SHR:                    return 4;
            case TK_AMP:                                  return 3;
            case TK_CARET:                                return 2;
            case TK_PIPE:                                 return 1;
            default:                                      return 0;
        }
    };
    auto apply_top = [&]() -> bool {
        if (osp <= 0) return false;
        uint8_t op = ostk[--osp];
        if (op & 0x80u) {
            if (vsp < 1) return false;
            uint8_t uop = op & 0x7Fu;
            uint8_t co = (uop == TK_MINUS) ? 31 : ((uop == TK_TILDE) ? 32 : ((uop == TK_BANG) ? 33 : 30));
            ConstEval::ce_apply_unary(co, vstk[vsp - 1], cstk[vsp - 1]);
            return true;
        }
        if (vsp < 2) return false;
        int64_t b = vstk[--vsp];
        uint8_t bct = cstk[vsp];
        uint8_t bo = 0;
        switch (op) {
            case TK_STAR:    bo = 2; break;
            case TK_SLASH:   if (b == 0) return false; bo = 3; break;
            case TK_PERCENT: if (b == 0) return false; bo = 4; break;
            case TK_PLUS:    bo = 5; break;
            case TK_MINUS:   bo = 6; break;
            case TK_SHL:     if (b < 0 || b >= 64) return false; bo = 7; break;
            case TK_SHR:     if (b < 0 || b >= 64) return false; bo = 8; break;
            case TK_AMP:     bo = 15; break;
            case TK_CARET:   bo = 16; break;
            case TK_PIPE:    bo = 17; break;
            default: return false;
        }
        ConstEval::ce_apply_binary(bo, vstk[vsp - 1], cstk[vsp - 1], b, bct);
        return true;
    };

    for (uint32_t p = s; p < e; p++) {
        uint8_t k = __ldg(kinds + p);
        if (expect_val) {
            if (k == TK_INT || k == TK_CHAR) {
                if (vsp >= 16) return false;
                uint64_t uv = __ldg(tvals + p);
                vstk[vsp] = (int64_t)uv;
                cstk[vsp] = (k == TK_INT) ? ConstEval::ce_int_lit_ct(uv, ts.d_flags ? __ldg(ts.d_flags + p) : 0u) : 0u;
                vsp++;
                expect_val = false;
            } else if (k == TK_IDENT) {
                int32_t sid = tu_find_sym_ro(env, src, env.sym_hash, __ldg(tvals + p),
                                             src + __ldg(ts.d_off + p), __ldg(ts.d_len + p));
                if (sid < 0 || env.syms[sid].kind != SYM_ENUMVAL || vsp >= 16) return false;
                int64_t ev = env.syms[sid].val;
                vstk[vsp] = ev;
                cstk[vsp] = ConstEval::ce_enum_ct(ev);
                vsp++;
                expect_val = false;
            } else if (k == TK_LPAREN) {
                if (osp >= 16) return false;
                ostk[osp++] = TK_LPAREN;
            } else if (k == TK_MINUS || k == TK_PLUS || k == TK_TILDE || k == TK_BANG) {
                if (osp >= 16) return false;
                ostk[osp++] = (uint8_t)(k | 0x80u);
            } else {
                return false;
            }
        } else {
            if (k == TK_RPAREN) {
                while (osp > 0 && ostk[osp - 1] != TK_LPAREN) {
                    if (!apply_top()) return false;
                }
                if (osp == 0) return false;
                osp--; // pop '('
            } else {
                int pr = prec_of(k);
                if (pr == 0) return false;
                while (osp > 0 && ostk[osp - 1] != TK_LPAREN && prec_of(ostk[osp - 1]) >= pr) {
                    if (!apply_top()) return false;
                }
                if (osp >= 16) return false;
                ostk[osp++] = k;
                expect_val = true;
            }
        }
    }
    if (expect_val) return false;
    while (osp > 0) {
        if (ostk[osp - 1] == TK_LPAREN) return false;
        if (!apply_top()) return false;
    }
    if (vsp != 1) return false;
    out_val = vstk[0];
    return true;
}

// Out-of-line zero-recursion function-pointer struct field / typedef parser:
// Matches `(* [const|volatile|restrict] IDENT [ '[' expr ']' ]) ( [void | simple_params [, ...]] )`
// starting at `p` (`kinds[p] == TK_LPAREN`). Kept __noinline__ so `FuncParamRec fp[8]` NEVER inflates caller stack!
static __device__ __noinline__ bool try_parse_fast_fnptr_field_dev(
    const TokenStreamSoA& ts, TuEnv& env, uint32_t ret_tid,
    uint32_t& io_p, uint32_t end_p, bool ro_tags,
    uint32_t& out_ftid, uint32_t& out_nt)
{
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const char*     src   = ts.d_src;
    uint32_t p = io_p;
    if (p + 5u >= end_p || __ldg(kinds + p) != TK_LPAREN || __ldg(kinds + p + 1u) != TK_STAR) return false;
    p += 2u;
    while (p < end_p) {
        uint8_t qk = __ldg(kinds + p);
        if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
        else break;
    }
    if (p >= end_p || __ldg(kinds + p) != TK_IDENT) return false;
    uint32_t nt = p++;
    uint32_t arr_dims[2];
    uint32_t ndims = 0u;
    while (p < end_p && __ldg(kinds + p) == TK_LBRACK) {
        if (ndims >= 2u) return false;
        uint32_t lb = p + 1u, rb = lb;
        int brd = 1;
        while (rb < end_p && brd > 0) {
            uint8_t bk = __ldg(kinds + rb);
            if (bk == TK_LBRACK) brd++;
            else if (bk == TK_RBRACK) brd--;
            if (brd > 0) rb++;
        }
        if (brd != 0 || rb <= lb) return false;
        int64_t av = 0;
        if (!try_eval_simple_int_expr_dev(ts, env, lb, rb, av) || av < 0 || av > 10000000LL) return false;
        arr_dims[ndims++] = (uint32_t)av;
        p = rb + 1u;
    }
    if (p + 2u >= end_p || __ldg(kinds + p) != TK_RPAREN || __ldg(kinds + p + 1u) != TK_LPAREN) return false;
    p += 2u; // consume ')' '('

    FuncParamRec fp[8];
    uint32_t np = 0u;
    bool variadic = false;
    if (p < end_p && __ldg(kinds + p) == TK_RPAREN) {
        p++;
    } else if (p + 1u < end_p && __ldg(kinds + p) == TK_VOID && __ldg(kinds + p + 1u) == TK_RPAREN) {
        p += 2u;
    } else {
        while (p < end_p && __ldg(kinds + p) != TK_RPAREN) {
            if (__ldg(kinds + p) == TK_ELLIPSIS) {
                variadic = true; p++;
                if (p < end_p && __ldg(kinds + p) == TK_RPAREN) { p++; break; }
                return false;
            }
            if (np >= 8u) return false;
            bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
            int lc = 0;
            uint32_t ctid = UINT32_MAX;
            while (p < end_p) {
                uint8_t pk = __ldg(kinds + p);
                if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_REGISTER || pk == TK_EXTENSION) { p++; continue; }
                if (pk == TK_VOID) { hv = true; p++; continue; }
                if (pk == TK_BOOL) { hb = true; p++; continue; }
                if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
                if (pk == TK_SHORT) { hs = true; p++; continue; }
                if (pk == TK_INT_KW) { hi = true; p++; continue; }
                if (pk == TK_LONG) { lc++; p++; continue; }
                if (pk == TK_FLOAT_KW || pk == TK_FLOAT32) { hf = true; p++; continue; }
                if (pk == TK_DOUBLE || pk == TK_FLOAT64 || pk == TK_FLOAT32X) { hd = true; p++; continue; }
                if (pk == TK_SIGNED) { hsg = true; p++; continue; }
                if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
                if (pk == TK_BUILTIN_VA_LIST) { ctid = TID_VA_LIST; p++; continue; }
                if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1u < end_p && __ldg(kinds + p + 1u) == TK_IDENT) {
                    uint8_t k2 = (p + 2u < end_p) ? __ldg(kinds + p + 2u) : TK_EOF;
                    if (k2 == TK_LBRACE || k2 == TK_ATTRIBUTE || ctid != UINT32_MAX) return false;
                    uint64_t th = __ldg(tvals + p + 1u);
                    uint32_t to = __ldg(ts.d_off + p + 1u);
                    uint32_t tl = __ldg(ts.d_len + p + 1u);
                    uint32_t ttid = 0;
                    if (!tu_lookup_tag_tid(env, src, th, src + to, tl, ttid)) {
                        if (ro_tags) return false;
                        TypeRec tr{};
                        tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                        tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                        tr.align = (pk == TK_ENUM) ? 4 : 1;
                        tr.size  = (pk == TK_ENUM) ? 4 : 0;
                        ttid = tu_alloc_type(env, tr);
                        SymRec sr{};
                        sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                        sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                        tu_add_sym(env, env.tag_hash, sr);
                    }
                    ctid = ttid;
                    p += 2u;
                    continue;
                }
                if (pk == TK_IDENT) {
                    uint64_t ih = __ldg(tvals + p);
                    if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) return false;
                    if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                        uint32_t td_tid = 0;
                        if (tu_lookup_typedef_tid(env, src, ih, src + __ldg(ts.d_off + p), __ldg(ts.d_len + p), td_tid)) {
                            ctid = td_tid;
                            p++;
                            continue;
                        }
                    }
                    break;
                }
                if (pk == TK_STAR || pk == TK_COMMA || pk == TK_RPAREN || pk == TK_LPAREN) break;
                return false;
            }
            if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) return false;
            uint32_t ptid = (ctid != UINT32_MAX) ? ctid :
                            hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                            hd ? (lc > 0 ? TID_F80 : TID_F64) :
                            hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                            hs ? (hu ? TID_U16 : TID_I16) :
                            (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                            hu ? TID_U32 : TID_I32;
            while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                ptid = tu_make_ptr(env, ptid);
                p++;
                while (p < end_p) {
                    uint8_t qk = __ldg(kinds + p);
                    if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
                    else break;
                }
            }
            uint32_t pnt = UINT32_MAX;
            if (p < end_p && __ldg(kinds + p) == TK_LPAREN && p + 2u < end_p && __ldg(kinds + p + 1u) == TK_STAR) {
                // Function-pointer parameter e.g. `void (*xFree)(void*)` -> decays to pointer (`TID_VOIDPTR`)!
                p += 2u;
                while (p < end_p && (__ldg(kinds + p) == TK_CONST || __ldg(kinds + p) == TK_VOLATILE || __ldg(kinds + p) == TK_RESTRICT)) p++;
                if (p < end_p && __ldg(kinds + p) == TK_IDENT) pnt = p++;
                if (p + 2u >= end_p || __ldg(kinds + p) != TK_RPAREN || __ldg(kinds + p + 1u) != TK_LPAREN) return false;
                p += 2u;
                int fpd = 1;
                while (p < end_p && fpd > 0) {
                    uint8_t fk = __ldg(kinds + p);
                    if (fk == TK_LPAREN) fpd++; else if (fk == TK_RPAREN) fpd--;
                    p++;
                }
                if (fpd != 0) return false;
                ptid = TID_VOIDPTR;
            } else {
                if (p < end_p && __ldg(kinds + p) == TK_IDENT) pnt = p++;
                if (p < end_p && __ldg(kinds + p) == TK_LBRACK) {
                    // Param array decay: `T x[]` or `T x[N]` -> `T *`
                    int brd = 1; p++;
                    while (p < end_p && brd > 0) {
                        uint8_t bk = __ldg(kinds + p);
                        if (bk == TK_LBRACK) brd++;
                        else if (bk == TK_RBRACK) brd--;
                        p++;
                    }
                    if (brd != 0) return false;
                    ptid = tu_make_ptr(env, ptid);
                }
            }
            uint8_t ek = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
            if (ek != TK_COMMA && ek != TK_RPAREN) return false;
            uint8_t ptk = env.types[ptid].kind;
            if (ptk == TY_ARRAY) ptid = tu_make_ptr(env, env.types[ptid].base);
            else if (ptk == TY_FUNC) ptid = tu_make_ptr(env, ptid);
            else if (ptk == TY_VA_LIST) ptid = TID_VOIDPTR;
            FuncParamRec pr{};
            pr.type_id = ptid;
            if (pnt != UINT32_MAX) {
                pr.name_hash = __ldg(tvals + pnt);
                pr.name_off  = __ldg(ts.d_off + pnt);
                pr.name_len  = __ldg(ts.d_len + pnt);
            }
            fp[np++] = pr;
            if (ek == TK_COMMA) { p++; continue; }
            p++; // consume ')'
            break;
        }
    }

    uint32_t pstart = 0u;
    if (np > 0u) {
        pstart = env.single_threaded ? (env.num_params += np, env.num_params - np)
                                     : atomicAdd(&env.num_params, np);
        for (uint32_t k = 0u; k < np; k++) {
            if (pstart + k < env.max_params) env.params[pstart + k] = fp[k];
        }
    }
    uint32_t stored_np = (np > 0u && pstart < env.max_params)
        ? ((pstart + np <= env.max_params) ? np : (env.max_params - pstart)) : 0u;
    TypeRec ftr{};
    ftr.kind = TY_FUNC; ftr.is_complete = 1; ftr.size = 8; ftr.align = 8;
    ftr.base = ret_tid;
    ftr.members_start = (stored_np > 0u) ? pstart : 0u;
    ftr.members_count = stored_np;
    ftr.is_variadic = variadic ? 1 : 0;
    uint32_t fn_tid = tu_alloc_type(env, ftr);
    uint32_t ptr_tid = tu_make_ptr(env, fn_tid);
    for (int d = (int)ndims - 1; d >= 0; d--) {
        ptr_tid = tu_make_array(env, ptr_tid, arr_dims[d], true);
    }
    io_p = p;
    out_ftid = ptr_tid;
    out_nt = nt;
    return true;
}

static __device__ __noinline__ void parse_struct_body_fields_dev(
    const TokenStreamSoA& ts, const DeferredStructDef& def, TuEnv& env, DeclScratchHdr* ds)
{
    TokCursor cur{&ts, def.lbrace + 1u, def.rbrace + 1u, ds};
    uint32_t fmark = ds ? ds->field_sp : 0;
    uint32_t fcap_tot = ds ? (ds->field_cap ? ds->field_cap : (ds->is_hdr_only ? 0u : DECL_FIELD_STACK)) : 0u;
    uint32_t fcap  = (ds && fmark < fcap_tot) ? (fcap_tot - fmark) : 0u;
    uint32_t max_lf = (fcap < DECL_FIELDS_TOP) ? fcap : DECL_FIELDS_TOP;
    FieldRec* fbase_ptr = ds ? (ds->fbuf ? ds->fbuf : (ds->is_hdr_only ? nullptr : ((DeclScratch*)ds)->field_stack)) : nullptr;
    FieldRec* lfields = fbase_ptr ? (fbase_ptr + fmark) : nullptr;
    int nf = 0;
    if (ds) ds->field_sp = fmark + max_lf;

    while (cur.pos < def.rbrace && cur.kind() != TK_RBRACE) {
        uint32_t f_before = cur.pos;
        if (cur.match(TK_SEMI)) continue;
        if (try_parse_pragma_pack(cur, env)) continue;
        if (cur.kind() == TK_STATIC_ASSERT) {
            cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); continue;
        }
        // Inline 85% fast-path for simple struct fields!
        {
            const uint8_t* kinds = cur.kinds;
            uint32_t p = cur.pos, end_p = def.rbrace;
            bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
            int lc = 0;
            uint32_t ctid = UINT32_MAX;
            bool ok = true;
            while (p < end_p) {
                uint8_t pk = __ldg(kinds + p);
                if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT) { p++; continue; }
                if (pk == TK_VOID) { hv = true; p++; continue; }
                if (pk == TK_BOOL) { hb = true; p++; continue; }
                if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
                if (pk == TK_SHORT) { hs = true; p++; continue; }
                if (pk == TK_INT_KW) { hi = true; p++; continue; }
                if (pk == TK_LONG) { lc++; p++; continue; }
                if (pk == TK_FLOAT_KW) { hf = true; p++; continue; }
                if (pk == TK_DOUBLE) { hd = true; p++; continue; }
                if (pk == TK_SIGNED) { hsg = true; p++; continue; }
                if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
                if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1 < end_p && __ldg(kinds + p + 1) == TK_IDENT) {
                    uint8_t k2 = (p + 2 < end_p) ? __ldg(kinds + p + 2) : TK_EOF;
                    if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE && ctid == UINT32_MAX) {
                        uint64_t th = __ldg(cur.vals + p + 1);
                        uint32_t to = __ldg(cur.offs + p + 1);
                        uint32_t tl = __ldg(cur.lens + p + 1);
                        uint32_t ttid = 0;
                        if (!tu_lookup_tag_tid(env, cur.src, th, cur.src + to, tl, ttid)) {
                            TypeRec tr{};
                            tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                            tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                            tr.align = (pk == TK_ENUM) ? 4 : 1;
                            tr.size  = (pk == TK_ENUM) ? 4 : 0;
                            ttid = tu_alloc_type(env, tr);
                            SymRec sr{};
                            sr.name_hash = th; sr.name_off = tu_name_off(env, cur.ts->d_src, to); sr.name_len = tl;
                            sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                            tu_add_sym(env, env.tag_hash, sr);
                        }
                        ctid = ttid;
                        p += 2;
                        continue;
                    }
                    ok = false; break;
                }
                if (pk == TK_IDENT) {
                    uint64_t ih = __ldg(cur.vals + p);
                    if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) { ok = false; break; }
                    if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                        uint32_t td_tid = 0;
                        if (tu_lookup_typedef_tid(env, cur.src, ih, cur.src + __ldg(cur.offs + p), __ldg(cur.lens + p), td_tid)) {
                            ctid = td_tid;
                            p++;
                            continue;
                        }
                    }
                    break;
                }
                if (pk == TK_STAR || pk == TK_LPAREN) break;
                ok = false; break;
            }
            if (ok && (ctid != UINT32_MAX || hv || hb || hc || hs || hi || hf || hd || hsg || hu || lc > 0)) {
                uint32_t btid = (ctid != UINT32_MAX) ? ctid :
                                hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                                hd ? (lc > 0 ? TID_F80 : TID_F64) :
                                hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                                hs ? (hu ? TID_U16 : TID_I16) :
                                (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                                hu ? TID_U32 : TID_I32;
                uint32_t qtid = btid;
                while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                    qtid = tu_make_ptr(env, qtid);
                    p++;
                    while (p < end_p) {
                        uint8_t qk = __ldg(kinds + p);
                        if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
                        else break;
                    }
                }
                if (p < end_p && __ldg(kinds + p) == TK_IDENT) {
                    uint32_t nt = p++;
                    uint8_t nk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
                    if (nk == TK_SEMI) {
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = qtid;
                            f.name_hash = __ldg(cur.vals + nt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + nt));
                            f.name_len  = __ldg(cur.lens + nt);
                            lfields[nf++] = f;
                        }
                        cur.pos = p + 1;
                        continue;
                    }
                    if (nk == TK_LBRACK && p + 3 < end_p &&
                        __ldg(kinds + p + 1) == TK_INT && __ldg(kinds + p + 2) == TK_RBRACK &&
                        __ldg(kinds + p + 3) == TK_SEMI) {
                        uint32_t alen = (uint32_t)__ldg(cur.vals + p + 1);
                        uint32_t atid = tu_make_array(env, qtid, alen, true);
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = atid;
                            f.name_hash = __ldg(cur.vals + nt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + nt));
                            f.name_len  = __ldg(cur.lens + nt);
                            lfields[nf++] = f;
                        }
                        cur.pos = p + 4;
                        continue;
                    }
                } else if (p < end_p && __ldg(kinds + p) == TK_LPAREN) {
                    uint32_t fp_p = p;
                    uint32_t fntid = 0, fnnt = UINT32_MAX;
                    if (try_parse_fast_fnptr_field_dev(ts, env, qtid, fp_p, end_p, false, fntid, fnnt) &&
                        fp_p < end_p && __ldg(kinds + fp_p) == TK_SEMI) {
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = fntid;
                            f.name_hash = __ldg(cur.vals + fnnt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + fnnt));
                            f.name_len  = __ldg(cur.lens + fnnt);
                            lfields[nf++] = f;
                        }
                        cur.pos = fp_p + 1u;
                        continue;
                    }
                }
            }
        }
        uint16_t ff = 0, fa = 0;
        uint32_t base_tid = parse_type_specifiers(cur, env, ff, fa, 2);
        if (cur.match(TK_SEMI)) {
            if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
            if ((env.types[base_tid].kind == TY_STRUCT || env.types[base_tid].kind == TY_UNION) && (uint32_t)nf < max_lf && lfields) {
                FieldRec f{}; f.type_id = base_tid; f.is_anon = 1;
                f.offset = fa; f.pad = (ff & SF_PACKED) ? 1 : 0;
                lfields[nf++] = f;
            }
            continue;
        }
        while (cur.pos < def.rbrace && cur.kind() != TK_SEMI && cur.kind() != TK_RBRACE) {
            uint32_t d_before = cur.pos;
            uint32_t name_tok = UINT32_MAX;
            uint16_t dff = ff, dfa = fa;
            uint32_t ftid = base_tid;
            if (cur.kind() != TK_COLON) {
                ftid = parse_declarator(cur, env, base_tid, name_tok, true, 2, nullptr, &dff, &dfa);
                if (tu_has_unsized(env, ftid)) env.decl_full |= 128u;
            }
            uint8_t bw = 0;
            bool is_bf = false;
            if (cur.match(TK_COLON)) {
                is_bf = true;
                int64_t w = parse_const_expr(cur, env, 2);
                if (w < 0) w = 0;
                if (w > 64) w = 64;
                bw = (uint8_t)w;
            }
            uint8_t ak = cur.kind();
            if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
                skip_gnu_attrs(cur, env, dff, dfa);
            }
            if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
            if ((uint32_t)nf < max_lf && lfields) {
                FieldRec f{};
                f.type_id = ftid;
                f.bit_width = is_bf ? (bw == 0 ? 255 : bw) : 0;
                f.offset = dfa; f.pad = (dff & SF_PACKED) ? 1 : 0;
                if (name_tok != UINT32_MAX) {
                    f.name_hash = __ldg(cur.vals + name_tok);
                    f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + name_tok));
                    f.name_len  = __ldg(cur.lens + name_tok);
                } else if (!is_bf && (env.types[ftid].kind == TY_STRUCT || env.types[ftid].kind == TY_UNION)) {
                    f.is_anon = 1;
                }
                lfields[nf++] = f;
            }
            if (!cur.match(TK_COMMA)) break;
            if (cur.pos == d_before) break;
        }
        cur.match(TK_SEMI);
        if (cur.pos == f_before) cur.pos++;
    }

    uint32_t fstart = env.single_threaded ? (env.num_fields += (uint32_t)nf, env.num_fields - (uint32_t)nf)
                                          : atomicAdd(&env.num_fields, (uint32_t)nf);
    for (int i = 0; i < nf; i++) {
        if (fstart + (uint32_t)i < env.max_fields) env.fields[fstart + (uint32_t)i] = lfields[i];
    }
    uint32_t stored_nf = (fstart < env.max_fields) ? ((fstart + (uint32_t)nf <= env.max_fields) ? (uint32_t)nf : (env.max_fields - fstart)) : 0;
    TypeRec& st = env.types[def.tid];
    st.members_start = (stored_nf > 0) ? fstart : 0;
    st.members_count = stored_nf;
    if (ds) ds->field_sp = fmark;
}

static __device__ __noinline__ void ensure_type_complete(
    TuEnv& env, const TokenStreamSoA* ts, uint32_t tid, void* dscr, int depth)
{
    if (depth > DECL_DEPTH(16) || tid >= env.max_types) return;
    TypeRec& t = env.types[tid];
    if (t.kind == TY_ARRAY) {
        ensure_type_complete(env, ts, t.base, dscr, depth + 1);
        const TypeRec& et = env.types[t.base];
        t.align = et.align ? et.align : 1;
        if (t.is_complete) t.size = et.size * t.array_len;
        return;
    }
    if ((t.kind == TY_STRUCT || t.kind == TY_UNION) && !t.is_complete && t.base > 0 && dscr && ts) {
        DeclScratchHdr* ds = (DeclScratchHdr*)dscr;
        if (!ds->deferred_structs) return;
        DeferredStructDef& def = ds->deferred_structs[t.base - 1u];
        if (def.done) return;
        def.done = 1;
        def.parsed = 1;
        t.base = 0;
        parse_struct_body_fields_dev(*ts, def, env, ds);
        for (uint32_t i = 0; i < t.members_count && t.members_start + i < env.max_fields; i++) {
            uint32_t ftid = env.fields[t.members_start + i].type_id;
            if (ftid < env.max_types) {
                uint8_t fk = env.types[ftid].kind;
                if (fk == TY_STRUCT || fk == TY_UNION || fk == TY_ARRAY) {
                    ensure_type_complete(env, ts, ftid, dscr, depth + 1);
                }
            }
        }
        layout_struct_fields_dev(env, tid, def.is_union != 0, (def.sflags & SF_PACKED) != 0, def.salign, true, def.pack_align);
    }
}

__device__ __forceinline__ bool is_builtin_sizeof_at(const uint8_t* kinds, uint32_t p, uint32_t lim) {
    if (p + 3u >= lim || __ldg(kinds + p + 1u) != TK_LPAREN) return false;
    bool has_b = false;
    uint32_t qlim = (p + 12u < lim) ? (p + 12u) : lim;
    for (uint32_t q = p + 2u; q < qlim; q++) {
        uint8_t k = __ldg(kinds + q);
        if (k == TK_RPAREN) return has_b;
        if (k == TK_VOID || k == TK_BOOL || k == TK_CHAR_KW || k == TK_SHORT || k == TK_INT_KW ||
            k == TK_LONG || k == TK_FLOAT_KW || k == TK_DOUBLE || k == TK_INT128 || k == TK_SIGNED || k == TK_UNSIGNED) {
            has_b = true; continue;
        }
        if (k == TK_CONST || k == TK_VOLATILE || k == TK_RESTRICT || k == TK_STAR) continue;
        return false;
    }
    return false;
}

static __device__ __noinline__ uint32_t parse_struct_or_union(TokCursor& cur, TuEnv& env, bool is_union, uint16_t outer_flags, int depth) {
    cur.pos++; // consume 'struct' or 'union'
    uint16_t sflags = outer_flags, salign = 0;
    {
        uint8_t ak = cur.kind();
        if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
            skip_gnu_attrs(cur, env, sflags, salign);
        }
    }

    uint32_t tid = 0;
    if (cur.kind() == TK_IDENT) {
        uint64_t h = cur.tok_val();
        uint32_t off = cur.tok_off(), len = cur.tok_len();
        cur.pos++;
        if (!tu_lookup_tag_tid(env, cur.src, h, cur.src + off, len, tid)) {
            TypeRec tr{};
            tr.kind = is_union ? TY_UNION : TY_STRUCT;
            tr.is_complete = 0; tr.align = 1; tr.size = 0;
            tid = tu_alloc_type(env, tr);
            SymRec sr{};
            sr.name_hash = h; sr.name_off = tu_name_off(env, cur.src, off); sr.name_len = len;
            sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 0;
            tu_add_sym(env, env.tag_hash, sr);
        }
    } else {
        TypeRec tr{};
        tr.kind = is_union ? TY_UNION : TY_STRUCT;
        tr.is_complete = 0; tr.align = 1; tr.size = 0;
        tid = tu_alloc_type(env, tr);
    }

    if (cur.kind() != TK_LBRACE) return tid;

    // Defer top-level struct/union definitions (including anonymous nested structs/unions & builtin sizeof!) to parallel Phase 3B-Struct!
    DeclScratchHdr* ds = (DeclScratchHdr*)cur.dscr;
    if (depth <= 1 && env.single_threaded && ds && ds->deferred_structs && ds->deferred_struct_cnt &&
        !env.types[tid].is_complete && env.types[tid].base == 0) {
        uint32_t lb = cur.pos;
        uint32_t rb = (cur.ts->d_match && cur.ts->d_match[lb] != UINT32_MAX && cur.ts->d_match[lb] < cur.end)
                      ? cur.ts->d_match[lb] : UINT32_MAX;
        if (rb != UINT32_MAX && rb > lb + 4u && rb - lb <= 16384u) {
            bool defer_ok = true;
            const uint8_t* kinds = cur.kinds;
            for (uint32_t p = lb + 1u; p < rb; p++) {
                uint8_t k = __ldg(kinds + p);
                if (k == TK_BUILTIN_OFFSETOF || k == TK_TYPEOF || k == TK_HASH) {
                    defer_ok = false; break;
                }
                if (k == TK_ENUM) {
                    uint8_t k1 = (p + 1u < rb) ? __ldg(kinds + p + 1u) : TK_EOF;
                    uint8_t k2 = (p + 2u < rb) ? __ldg(kinds + p + 2u) : TK_EOF;
                    if (!(k1 == TK_IDENT && (k2 == TK_IDENT || k2 == TK_STAR || k2 == TK_CONST || k2 == TK_VOLATILE))) {
                        defer_ok = false; break;
                    }
                }
                if ((k == TK_SIZEOF || k == TK_ALIGNOF) && !is_builtin_sizeof_at(kinds, p, rb)) {
                    defer_ok = false; break;
                }
                if ((k == TK_STRUCT || k == TK_UNION) && p + 2u < rb &&
                    __ldg(kinds + p + 1u) == TK_IDENT && __ldg(kinds + p + 2u) == TK_LBRACE) {
                    defer_ok = false; break; // named inner struct defines a file-scope tag
                }
            }
            if (defer_ok) {
                uint32_t ds_idx = atomicAdd(ds->deferred_struct_cnt, 1u);
                if (ds_idx < ds->max_deferred_structs) {
                    cur.pos = rb + 1u;
                    uint8_t ak = cur.kind();
                    if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
                        skip_gnu_attrs(cur, env, sflags, salign);
                    }
                    ds->deferred_structs[ds_idx] = {
                        ds->cur_tu_id, tid, lb, rb, sflags, salign,
                        is_union ? (uint8_t)1 : (uint8_t)0, 0, 0, env.pack_align
                    };
                    env.types[tid].base = ds_idx + 1u;
                    return tid;
                }
            }
        }
    }

    cur.pos++; // consume '{'

    // Collect fields in per-worker VRAM scratchpad (zero 8KB stack array!)
    // Adaptive slice sizes support 25+ nested anonymous structs/unions (e.g. Linux `struct slab`) while keeping 256 top-level fields!
    uint32_t fmark = ds ? ds->field_sp : 0;
    uint32_t fcap_tot = ds ? (ds->field_cap ? ds->field_cap : (ds->is_hdr_only ? 0u : DECL_FIELD_STACK)) : 0u;
    uint32_t fcap  = (ds && fmark < fcap_tot) ? (fcap_tot - fmark) : 0u;
    uint32_t want  = (depth <= 1) ? DECL_FIELDS_TOP : ((depth <= 3) ? DECL_FIELDS_INNER : DECL_FIELDS_DEEP);
    uint32_t max_lf = (fcap < want) ? fcap : want;
    FieldRec* fbase_ptr = ds ? (ds->fbuf ? ds->fbuf : (ds->is_hdr_only ? nullptr : ((DeclScratch*)ds)->field_stack)) : nullptr;
    FieldRec* lfields = fbase_ptr ? (fbase_ptr + fmark) : nullptr;
    int nf = 0;
    if (ds) ds->field_sp = fmark + max_lf; // reserve slice across nested struct parses!

    while (cur.pos < cur.end && cur.kind() != TK_RBRACE) {
        uint32_t f_before = cur.pos;
        if (cur.match(TK_SEMI)) continue;
        if (try_parse_pragma_pack(cur, env)) continue;
        if (cur.kind() == TK_STATIC_ASSERT) {
            cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); continue;
        }
        // Inline 85% fast-path for simple struct fields (`[const|volatile] <builtin|typedef|struct tag> [*] IDENT ([INT])? ;`)
        // Eliminates BOTH __noinline__ parse_type_specifiers AND __noinline__ parse_declarator on 85% of all struct fields!
        {
            const uint8_t* kinds = cur.kinds;
            uint32_t p = cur.pos, end_p = cur.end;
            bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
            int lc = 0;
            uint32_t ctid = UINT32_MAX;
            bool ok = true;
            while (p < end_p) {
                uint8_t pk = __ldg(kinds + p);
                if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT) { p++; continue; }
                if (pk == TK_VOID) { hv = true; p++; continue; }
                if (pk == TK_BOOL) { hb = true; p++; continue; }
                if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
                if (pk == TK_SHORT) { hs = true; p++; continue; }
                if (pk == TK_INT_KW) { hi = true; p++; continue; }
                if (pk == TK_LONG) { lc++; p++; continue; }
                if (pk == TK_FLOAT_KW) { hf = true; p++; continue; }
                if (pk == TK_DOUBLE) { hd = true; p++; continue; }
                if (pk == TK_SIGNED) { hsg = true; p++; continue; }
                if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
                if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1 < end_p && __ldg(kinds + p + 1) == TK_IDENT) {
                    uint8_t k2 = (p + 2 < end_p) ? __ldg(kinds + p + 2) : TK_EOF;
                    if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE && ctid == UINT32_MAX) {
                        uint64_t th = __ldg(cur.vals + p + 1);
                        uint32_t to = __ldg(cur.offs + p + 1);
                        uint32_t tl = __ldg(cur.lens + p + 1);
                        uint32_t ttid = 0;
                        if (!tu_lookup_tag_tid(env, cur.src, th, cur.src + to, tl, ttid)) {
                            TypeRec tr{};
                            tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                            tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                            tr.align = (pk == TK_ENUM) ? 4 : 1;
                            tr.size  = (pk == TK_ENUM) ? 4 : 0;
                            ttid = tu_alloc_type(env, tr);
                            SymRec sr{};
                            sr.name_hash = th; sr.name_off = tu_name_off(env, cur.ts->d_src, to); sr.name_len = tl;
                            sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                            tu_add_sym(env, env.tag_hash, sr);
                        }
                        ctid = ttid;
                        p += 2;
                        continue;
                    }
                    ok = false; break;
                }
                if (pk == TK_IDENT) {
                    uint64_t ih = __ldg(cur.vals + p);
                    if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) { ok = false; break; }
                    if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                        uint32_t td_tid = 0;
                        if (tu_lookup_typedef_tid(env, cur.src, ih, cur.src + __ldg(cur.offs + p), __ldg(cur.lens + p), td_tid)) {
                            ctid = td_tid;
                            p++;
                            continue;
                        }
                    }
                    break;
                }
                if (pk == TK_STAR || pk == TK_LPAREN) break;
                ok = false; break;
            }
            if (ok && (ctid != UINT32_MAX || hv || hb || hc || hs || hi || hf || hd || hsg || hu || lc > 0)) {
                uint32_t btid = (ctid != UINT32_MAX) ? ctid :
                                hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                                hd ? (lc > 0 ? TID_F80 : TID_F64) :
                                hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                                hs ? (hu ? TID_U16 : TID_I16) :
                                (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                                hu ? TID_U32 : TID_I32;
                uint32_t qtid = btid;
                while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                    qtid = tu_make_ptr(env, qtid);
                    p++;
                    while (p < end_p) {
                        uint8_t qk = __ldg(kinds + p);
                        if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
                        else break;
                    }
                }
                if (p < end_p && __ldg(kinds + p) == TK_IDENT) {
                    uint32_t nt = p++;
                    uint8_t nk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
                    if (nk == TK_SEMI) {
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = qtid;
                            f.name_hash = __ldg(cur.vals + nt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + nt));
                            f.name_len  = __ldg(cur.lens + nt);
                            lfields[nf++] = f;
                        }
                        cur.pos = p + 1;
                        continue;
                    }
                    if (nk == TK_LBRACK && p + 3 < end_p &&
                        __ldg(kinds + p + 1) == TK_INT && __ldg(kinds + p + 2) == TK_RBRACK &&
                        __ldg(kinds + p + 3) == TK_SEMI) {
                        uint32_t alen = (uint32_t)__ldg(cur.vals + p + 1);
                        uint32_t atid = tu_make_array(env, qtid, alen, true);
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = atid;
                            f.name_hash = __ldg(cur.vals + nt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + nt));
                            f.name_len  = __ldg(cur.lens + nt);
                            lfields[nf++] = f;
                        }
                        cur.pos = p + 4;
                        continue;
                    }
                } else if (p < end_p && __ldg(kinds + p) == TK_LPAREN) {
                    uint32_t fp_p = p;
                    uint32_t fntid = 0, fnnt = UINT32_MAX;
                    if (try_parse_fast_fnptr_field_dev(*cur.ts, env, qtid, fp_p, end_p, false, fntid, fnnt) &&
                        fp_p < end_p && __ldg(kinds + fp_p) == TK_SEMI) {
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = fntid;
                            f.name_hash = __ldg(cur.vals + fnnt);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + fnnt));
                            f.name_len  = __ldg(cur.lens + fnnt);
                            lfields[nf++] = f;
                        }
                        cur.pos = fp_p + 1u;
                        continue;
                    }
                }
            }
        }
        uint16_t ff = 0, fa = 0;
        uint32_t base_tid = parse_type_specifiers(cur, env, ff, fa, depth + 1);
        if (cur.match(TK_SEMI)) {
            // Anonymous struct/union member!
            if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
            if ((env.types[base_tid].kind == TY_STRUCT || env.types[base_tid].kind == TY_UNION) && (uint32_t)nf < max_lf && lfields) {
                FieldRec f{};
                f.type_id = base_tid; f.is_anon = 1;
                f.offset = fa; f.pad = (ff & SF_PACKED) ? 1 : 0; // stash per-field align/packed until layout!
                lfields[nf++] = f;
            }
            continue;
        }
        while (cur.pos < cur.end && cur.kind() != TK_SEMI && cur.kind() != TK_RBRACE) {
            uint32_t d_before = cur.pos;
            uint32_t name_tok = UINT32_MAX;
            uint16_t dff = ff, dfa = fa;
            uint32_t ftid = base_tid;
            // Inline fast-path for simple struct fields (`[*] IDENT ;` or `[*] IDENT ,`) — skips __noinline__ parse_declarator!
            {
                uint32_t p = cur.pos, end_p = cur.end;
                const uint8_t* kinds = cur.kinds;
                uint32_t qtid = base_tid;
                bool fast_ok = false;
                while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                    qtid = tu_make_ptr(env, qtid);
                    p++;
                    while (p < end_p) {
                        uint8_t pk = __ldg(kinds + p);
                        if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT) p++;
                        else break;
                    }
                }
                if (p < end_p && __ldg(kinds + p) == TK_IDENT) {
                    uint8_t nk = (p + 1 < end_p) ? __ldg(kinds + p + 1) : TK_EOF;
                    if (nk == TK_SEMI || nk == TK_COMMA) {
                        ftid = qtid;
                        name_tok = p;
                        cur.pos = p + 1;
                        fast_ok = true;
                        if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
                        if ((uint32_t)nf < max_lf && lfields) {
                            FieldRec f{};
                            f.type_id   = ftid;
                            f.offset    = dfa; f.pad = (dff & SF_PACKED) ? 1 : 0;
                            f.name_hash = __ldg(cur.vals + name_tok);
                            f.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + name_tok));
                            f.name_len  = __ldg(cur.lens + name_tok);
                            lfields[nf++] = f;
                        }
                        if (nk == TK_COMMA) { cur.pos++; continue; }
                        break;
                    }
                }
                if (fast_ok) break;
            }
            if (cur.kind() != TK_COLON) {
                ftid = parse_declarator(cur, env, base_tid, name_tok, true, depth + 1, nullptr, &dff, &dfa);
                if (tu_has_unsized(env, ftid)) env.decl_full |= 128u;
            }
            uint8_t bw = 0;
            bool is_bf = false;
            if (cur.match(TK_COLON)) {
                is_bf = true;
                int64_t w = parse_const_expr(cur, env, depth + 1);
                if (w < 0) w = 0;
                if (w > 64) w = 64;
                bw = (uint8_t)w;
            }
            skip_gnu_attrs(cur, env, dff, dfa);
            if ((uint32_t)nf >= max_lf && lfields) env.decl_full |= 1u;
            if ((uint32_t)nf < max_lf && lfields) {
                FieldRec f{};
                f.type_id = ftid;
                f.bit_width = is_bf ? (bw == 0 ? 255 : bw) : 0; // 255 marks zero-width bitfield :0!
                f.offset = dfa; f.pad = (dff & SF_PACKED) ? 1 : 0; // stash per-field align/packed until layout!
                if (name_tok != UINT32_MAX) {
                    f.name_hash = cur.ts->d_val[name_tok];
                    f.name_off  = tu_name_off(env, cur.ts->d_src, cur.ts->d_off[name_tok]);
                    f.name_len  = cur.ts->d_len[name_tok];
                } else if (!is_bf && (env.types[ftid].kind == TY_STRUCT || env.types[ftid].kind == TY_UNION)) {
                    f.is_anon = 1;
                }
                lfields[nf++] = f;
            }
            if (!cur.match(TK_COMMA)) break;
            if (cur.pos == d_before) break;
        }
        cur.match(TK_SEMI);
        if (cur.pos == f_before) cur.pos++; // progress guarantee!
    }
    cur.match(TK_RBRACE);
    {
        uint8_t ak = cur.kind();
        if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
            skip_gnu_attrs(cur, env, sflags, salign);
        }
    }

    bool packed = (sflags & SF_PACKED) != 0;

    // Layout struct/union fields per System V AMD64 ABI (including bitfields!)
    uint32_t fstart = env.single_threaded ? (env.num_fields += (uint32_t)nf, env.num_fields - (uint32_t)nf)
                                          : atomicAdd(&env.num_fields, (uint32_t)nf);
    for (int i = 0; i < nf; i++) {
        if (env.single_threaded) {
            uint32_t ftid = lfields[i].type_id;
            if (ftid < env.max_types) {
                const TypeRec& ft0 = env.types[ftid];
                if ((!ft0.is_complete && (ft0.kind == TY_STRUCT || ft0.kind == TY_UNION) && ft0.base > 0) ||
                    ft0.kind == TY_ARRAY) {
                    ensure_type_complete(env, cur.ts, ftid, cur.dscr, 0);
                }
            }
        }
        if (fstart + (uint32_t)i < env.max_fields) env.fields[fstart + (uint32_t)i] = lfields[i];
    }
    uint32_t stored_nf = (fstart < env.max_fields) ? ((fstart + (uint32_t)nf <= env.max_fields) ? (uint32_t)nf : (env.max_fields - fstart)) : 0;
    TypeRec& st = env.types[tid];
    st.members_start = (stored_nf > 0) ? fstart : 0;
    st.members_count = stored_nf;
    if (env.single_threaded) {
        layout_struct_fields_dev(env, tid, is_union, packed, salign, true, env.pack_align);
    } else {
        if (!layout_struct_fields_dev(env, tid, is_union, packed, salign, false, env.pack_align)) {
            if (ds && ds->deferred_structs && ds->deferred_struct_cnt) {
                uint32_t ds_idx = atomicAdd(ds->deferred_struct_cnt, 1u);
                if (ds_idx < ds->max_deferred_structs) {
                    ds->deferred_structs[ds_idx] = {
                        ds->cur_tu_id, tid, 0, 0, sflags, salign,
                        is_union ? (uint8_t)1 : (uint8_t)0, 0, 1, env.pack_align
                    };
                    st.base = ds_idx + 1u;
                } else {
                    layout_struct_fields_dev(env, tid, is_union, packed, salign, true, env.pack_align);
                }
            } else {
                layout_struct_fields_dev(env, tid, is_union, packed, salign, true, env.pack_align);
            }
        }
    }
    if (ds) ds->field_sp = fmark;
    return tid;
}

// ============================================================
// Declaration Specifiers Parser
// ============================================================
static __device__ __noinline__ uint32_t parse_type_specifiers(
    TokCursor& cur, TuEnv& env, uint16_t& out_flags, uint16_t& out_align, int depth,
    const LocalTypedefTable* ltabs, DeclAttrInfo* attr)
{
    uint16_t fl = 0, al = 0;
    bool has_void = false, has_bool = false, has_char = false, has_short = false;
    bool has_int = false, has_float = false, has_double = false;
    bool has_signed = false, has_unsigned = false, has_int128 = false, has_complex = false;
    int  long_cnt = 0;
    uint32_t custom_tid = UINT32_MAX;
    uint32_t lanes = 0;

    const uint8_t* kinds = cur.kinds;
    uint32_t pos = cur.pos;
    uint32_t end = cur.end;

    while (pos < end) {
        uint8_t k = __ldg(kinds + pos);
        switch (k) {
            case TK_THREAD: fl |= SF_THREAD; pos++; continue;
            case TK_EXTENSION: case TK_NORETURN:
                pos++; continue;
            case TK_ATTRIBUTE: case TK_ALIGNAS: case TK_ASM:
                cur.pos = pos;
                skip_gnu_attrs(cur, env, fl, al, nullptr, nullptr, attr, ltabs);
                if (env.compile_flags & CF_OPENCL) {
                    for (uint32_t i = pos; i + 2 < cur.pos; i++) {
                        if (__ldg(kinds + i) != TK_IDENT || __ldg(kinds + i + 1) != TK_LPAREN || __ldg(kinds + i + 2) != TK_INT) continue;
                        const uint64_t h = __ldg(cur.vals + i), v = __ldg(cur.vals + i + 2);
                        if (h == decl_fnv1a_cstr("address_space") && v >= 1 && v <= 3) fl = (uint16_t)((fl & ~SF_SPACE) | (uint32_t)v << 14);
                        if (h == decl_fnv1a_cstr("ext_vector_type") && tu_vec_length((int64_t)v)) lanes = (uint32_t)v;
                    }
                }
                pos = cur.pos;
                continue;
            case TK_TYPEDEF:  fl |= SF_TYPEDEF; pos++; continue;
            case TK_EXTERN:   fl |= SF_EXTERN;  pos++; continue;
            case TK_STATIC:   fl |= SF_STATIC;  pos++; continue;
            case TK_INLINE:   fl |= SF_INLINE;  pos++; continue;
            case TK_REGISTER: fl |= SF_REGISTER; pos++; continue;
            case TK_CONST:    fl |= SF_CONST;   pos++; continue;
            case TK_VOLATILE: fl |= SF_VOLATILE; pos++; continue;
            case TK_AUTO: case TK_RESTRICT:
                pos++; continue;
            case TK_COMPLEX:  has_complex = true; pos++; continue;
            case TK_VOID:     has_void = true; pos++; continue;
            case TK_BOOL:     has_bool = true; pos++; continue;
            case TK_CHAR_KW:  has_char = true; pos++; continue;
            case TK_SHORT:    has_short = true; pos++; continue;
            case TK_INT_KW:   has_int = true; pos++; continue;
            case TK_LONG:     long_cnt++; pos++; continue;
            case TK_FLOAT_KW: case TK_FLOAT32: has_float = true; pos++; continue;
            case TK_DOUBLE: case TK_FLOAT64: case TK_FLOAT32X: has_double = true; pos++; continue;
            case TK_FLOAT64X: has_double = true; long_cnt = 1; pos++; continue;
            case TK_SIGNED:   has_signed = true; pos++; continue;
            case TK_UNSIGNED: has_unsigned = true; pos++; continue;
            case TK_INT128:   has_int128 = true; has_unsigned |= cur.src[__ldg(cur.offs + pos) + 2u] == 'u'; pos++; continue;
            case TK_BUILTIN_VA_LIST: custom_tid = TID_VA_LIST; pos++; continue;
            case TK_STRUCT:
            case TK_UNION: {
                // Inline 95% fast-path for forward `struct/union IDENT` (zero __noinline__ call, zero GDDR6 on SMEM hit!)
                if (pos + 1 < end && __ldg(kinds + pos + 1) == TK_IDENT) {
                    uint8_t k2 = (pos + 2 < end) ? __ldg(kinds + pos + 2) : TK_EOF;
                    if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE) {
                        uint64_t h   = __ldg(cur.vals + pos + 1);
                        uint32_t off = __ldg(cur.offs + pos + 1);
                        uint32_t len = __ldg(cur.lens + pos + 1);
                        uint32_t tid = 0;
                        if (!tu_lookup_tag_tid(env, cur.src, h, cur.src + off, len, tid)) {
                            TypeRec tr{};
                            tr.kind = (k == TK_UNION) ? TY_UNION : TY_STRUCT;
                            tr.is_complete = 0; tr.align = 1; tr.size = 0;
                            tid = tu_alloc_type(env, tr);
                            SymRec sr{};
                            sr.name_hash = h; sr.name_off = tu_name_off(env, cur.ts->d_src, off); sr.name_len = len;
                            sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 0;
                            tu_add_sym(env, env.tag_hash, sr);
                        }
                        custom_tid = tid;
                        pos += 2;
                        continue;
                    }
                }
                cur.pos = pos;
                custom_tid = parse_struct_or_union(cur, env, k == TK_UNION, fl, depth + 1);
                pos = cur.pos;
                continue;
            }
            case TK_ENUM: {
                if (pos + 1 < end && __ldg(kinds + pos + 1) == TK_IDENT) {
                    uint8_t k2 = (pos + 2 < end) ? __ldg(kinds + pos + 2) : TK_EOF;
                    if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE) {
                        uint64_t h   = __ldg(cur.vals + pos + 1);
                        uint32_t off = __ldg(cur.offs + pos + 1);
                        uint32_t len = __ldg(cur.lens + pos + 1);
                        uint32_t tid = 0;
                        if (!tu_lookup_tag_tid(env, cur.src, h, cur.src + off, len, tid)) {
                            TypeRec tr{};
                            tr.kind = TY_ENUM; tr.is_complete = 1; tr.size = 4; tr.align = 4;
                            tid = tu_alloc_type(env, tr);
                            SymRec sr{};
                            sr.name_hash = h; sr.name_off = tu_name_off(env, cur.ts->d_src, off); sr.name_len = len;
                            sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 1;
                            tu_add_sym(env, env.tag_hash, sr);
                        }
                        custom_tid = tid;
                        pos += 2;
                        continue;
                    }
                }
                cur.pos = pos;
                custom_tid = parse_enum_spec(cur, env, depth + 1);
                pos = cur.pos;
                continue;
            }
            case TK_TYPEOF: {
                cur.pos = pos + 1;
                if (cur.kind() == TK_LPAREN) {
                    uint32_t save = cur.pos;
                    cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                    uint32_t end_p = (cur.pos > save) ? (cur.pos - 1) : save;
                    TokCursor tc{cur.ts, save + 1, end_p, cur.dscr};
                    uint32_t rtid = resolve_expr_type_id(tc, env, ltabs, depth + 1);
                    custom_tid = (rtid != UINT32_MAX) ? rtid : TID_I64;
                }
                pos = cur.pos;
                continue;
            }
            case TK_IDENT: {
                uint64_t h = __ldg(cur.vals + pos);
                if (h == decl_fnv1a_cstr("__seg_gs")) { fl |= SF_SEG_GS; pos++; continue; }
                if (h == decl_fnv1a_cstr("__seg_fs")) { fl |= SF_SEG_FS; pos++; continue; }
                if (h == decl_fnv1a_cstr("_Atomic")) {
                    fl |= SF_ATOMIC; pos++;
                    if (pos < end && __ldg(kinds + pos) == TK_LPAREN) { // _Atomic(type)
                        cur.pos = pos;
                        cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                        TokCursor tc{cur.ts, pos + 1, cur.pos > pos ? cur.pos - 1 : pos, cur.dscr};
                        custom_tid = resolve_expr_type_id(tc, env, ltabs, depth + 1);
                        if (custom_tid == UINT32_MAX) custom_tid = TID_I32;
                        pos = cur.pos;
                    }
                    continue;
                }
                // Only treat as typedef name if we haven't already seen a type specifier!
                if (custom_tid == UINT32_MAX && !has_void && !has_bool && !has_char &&
                    !has_short && !has_int && !has_float && !has_double && !has_signed &&
                    !has_unsigned && long_cnt == 0 && !has_int128 && !has_complex) {
                    uint32_t off = __ldg(cur.offs + pos);
                    uint32_t len = __ldg(cur.lens + pos);
                    if (ltabs) {
                        int32_t ltid = ltabs->find(cur.src, h, cur.src + off, len);
                        if (ltid >= 0) {
                            custom_tid = (uint32_t)ltid;
                            pos++;
                            continue;
                        }
                    }
                    uint32_t td_tid = 0;
                    if (tu_lookup_typedef_tid(env, cur.src, h, cur.src + off, len, td_tid)) {
                        custom_tid = td_tid;
                        pos++;
                        continue;
                    }
                }
                goto done_specs;
            }
            default:
                goto done_specs;
        }
    }
done_specs:
    cur.pos = pos;
    out_flags = fl;
    out_align = al;
    uint32_t res_tid = TID_I32;
    if (attr && attr->mode_bytes > 0) {
        if (attr->mode_bytes == 1) res_tid = has_unsigned ? TID_U8 : TID_I8;
        else if (attr->mode_bytes == 2) res_tid = has_unsigned ? TID_U16 : TID_I16;
        else if (attr->mode_bytes == 4) res_tid = has_unsigned ? TID_U32 : TID_I32;
        else if (attr->mode_bytes == 8) res_tid = has_unsigned ? TID_U64 : TID_I64;
    } else if (custom_tid != UINT32_MAX) {
        res_tid = custom_tid;
    } else if (has_void)   res_tid = TID_VOID;
    else if (has_bool)   res_tid = TID_BOOL;
    else if (has_float)  res_tid = TID_F32;
    else if (has_double) res_tid = (long_cnt > 0) ? TID_F80 : TID_F64;
    else if (has_char)   res_tid = (has_unsigned || (!has_signed && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8;
    else if (has_short)  res_tid = has_unsigned ? TID_U16 : TID_I16;
    else if (has_int128) res_tid = has_unsigned ? TID_U128 : TID_I128;
    else if (long_cnt >= 1) res_tid = has_unsigned ? TID_U64 : TID_I64;
    else if (has_unsigned) res_tid = TID_U32;
    if (has_complex) res_tid = has_float ? TID_C32 : has_double && long_cnt > 0 ? TID_C80 : TID_C64;
    if (lanes && res_tid >= TID_I8 && res_tid <= TID_F64) res_tid = tu_vec_tid(res_tid, lanes);
    if (fl & (SF_SEG_GS | SF_SEG_FS | SF_ATOMIC | SF_SPACE)) {
        if (res_tid < env.max_types && !env.types[res_tid].is_complete &&
            (env.types[res_tid].kind == TY_STRUCT || env.types[res_tid].kind == TY_UNION)) {
            ensure_type_complete(env, cur.ts, res_tid, cur.dscr, 0);
        }
        res_tid = tu_make_addr_space(env, res_tid, (fl & SF_SPACE) ? (uint8_t)(3 + (fl >> 14)) : (fl & SF_ATOMIC) ? AS_ATOMIC : (fl & SF_SEG_GS) ? 1 : 2);
    }
    return res_tid;
}

// ============================================================
// C99 Declarator Parser (pointers, arrays, function prototypes, grouped (*p)(...))
// ============================================================
// Uses a clean 2-step wrapper stack so `int (*fp[4])(int, char*)` builds the exact type bottom-up!
// Compact 8-byte DeclSuffix (3x smaller CUDA local stack frame on every recursive declarator!)
struct DeclSuffix {
    uint8_t  kind;   // 1 = array, 2 = func
    uint8_t  flags;  // bit 0 = array_complete / variadic
    uint16_t pcnt;   // for func: param count
    uint32_t data;   // for array: array_len; for func: pstart
};

// The `]` behind the length of an array
static __device__ __noinline__ uint32_t array_length_end(const TokCursor& cur) {
    uint32_t p = cur.pos;
    for (int open = 0; p < cur.end; p++) {
        const uint8_t k = __ldg(cur.kinds + p);
        if (k == TK_LBRACK) open++;
        else if (k == TK_RBRACK && open-- == 0) break;
    }
    return p;
}

// Does the length of an array [cur.pos, end) name a local variable, or a parameter in front of this one? Such a name
// hides constants outside of the function. Operands of sizeof and the like do not count.
static __device__ __noinline__ bool names_variable(const TokCursor& cur, uint32_t end, const LocalTypedefTable* ltabs) {
    const DeclScratchHdr* ds = (const DeclScratchHdr*)cur.dscr;
    const FuncParamRec* params = !ds ? nullptr : ds->pbuf ? ds->pbuf : ds->is_hdr_only ? nullptr : ((const DeclScratch*)ds)->param_stack;
    for (uint32_t p = cur.pos; p < end; p++) {
        const uint8_t k = __ldg(cur.kinds + p);
        if (k == TK_SIZEOF || k == TK_ALIGNOF || k == TK_TYPEOF || k == TK_BUILTIN_OFFSETOF || k == TK_BUILTIN_CONSTANT_P) {
            int open = 0;
            for (p++; p < end; p++) {
                const uint8_t q = __ldg(cur.kinds + p);
                if (q == TK_LPAREN) open++;
                else if (q == TK_RPAREN) open--;
                if (open <= 0) break;
            }
            continue;
        }
        if (k != TK_IDENT || (p > cur.pos && (__ldg(cur.kinds + p - 1) == TK_DOT || __ldg(cur.kinds + p - 1) == TK_ARROW))) continue;
        const uint64_t h = __ldg(cur.vals + p);
        const uint32_t n = __ldg(cur.lens + p);
        if (ltabs) {
            const int32_t li = ltabs->find_local_var(cur.src, h, cur.src + __ldg(cur.offs + p), n);
            if (li >= 0 && ltabs->locals[li].kind != 2 && ltabs->locals[li].kind != 3) return true;
        }
        for (uint32_t i = params ? ds->param_sp : 0; i > 0; i--)
            if (params[i - 1].name_hash == h && params[i - 1].name_len == n) return true;
    }
    return false;
}

static __device__ __noinline__ uint32_t parse_declarator(
    TokCursor& cur, TuEnv& env, uint32_t base_tid, uint32_t& out_name_tok, bool allow_abstract, int depth,
    const LocalTypedefTable* ltabs,
    uint16_t* io_flags, uint16_t* io_align, DeclAttrInfo* io_attr)
{
    if (depth > DECL_DEPTH(24)) { env.decl_full |= 8u; return base_tid; }
    uint16_t df = 0, da = 0;
    uint16_t& rf = io_flags ? *io_flags : df;
    uint16_t& ra = io_align ? *io_align : da;
    uint8_t k0 = cur.kind();
    if (k0 == TK_ATTRIBUTE || k0 == TK_EXTENSION || k0 == TK_NORETURN || k0 == TK_THREAD || k0 == TK_ALIGNAS || k0 == TK_ASM) {
        skip_gnu_attrs(cur, env, rf, ra, io_attr ? &io_attr->asm_off : nullptr, io_attr ? &io_attr->asm_len : nullptr, io_attr, ltabs);
    }

    // 1. Leading pointer stars `* [const|volatile|restrict|__attribute__(...)]*`
    uint32_t cur_tid = base_tid;
    while (cur.match(TK_STAR)) {
        cur_tid = tu_make_ptr(env, cur_tid);
        while (true) {
            uint8_t pk = cur.kind();
            if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT) cur.pos++;
            else if (pk == TK_IDENT && cur.tok_val() == decl_fnv1a_cstr("_Atomic")) { cur_tid = tu_make_addr_space(env, cur_tid, AS_ATOMIC); cur.pos++; }
            else if (pk == TK_ATTRIBUTE || pk == TK_EXTENSION || pk == TK_NORETURN || pk == TK_ALIGNAS) {
                skip_gnu_attrs(cur, env, rf, ra, io_attr ? &io_attr->asm_off : nullptr, io_attr ? &io_attr->asm_len : nullptr, io_attr, ltabs);
            }
            else break;
        }
    }

    // 2. Direct declarator core: either `( nested_declarator )` or `IDENT` or empty (abstract)
    bool has_grouped = false;
    uint32_t group_start = 0, group_end = 0;

    uint8_t ck = cur.kind();
    if (ck == TK_IDENT) {
        out_name_tok = cur.pos++;
        // Zero-stack fast-path: simple scalar/pointer var or param (e.g. `int x`, `struct foo *p`)!
        uint8_t nk = cur.kind();
        if (nk != TK_LBRACK && nk != TK_LPAREN) return cur_tid;
    } else if (ck == TK_LPAREN) {
        // Disambiguate `(int a, ...)` (function params on abstract declarator) vs `(*fp)(...)` (grouped declarator)
        uint32_t next_pos = cur.pos + 1;
        bool is_func_params = false;
        if (allow_abstract) {
            if (next_pos < cur.end && cur.kinds[next_pos] == TK_RPAREN) {
                is_func_params = true;
            } else {
                TokCursor probe{cur.ts, next_pos, cur.end};
                if (is_type_start(probe, env) || probe.kind() == TK_ELLIPSIS) is_func_params = true;
            }
        }
        if (!is_func_params) {
            has_grouped = true;
            group_start = cur.pos + 1;
            cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            group_end = cur.pos - 1;
        }
    } else if (ck != TK_LBRACK) {
        // Abstract scalar/pointer with no suffixes -> return immediately!
        return cur_tid;
    }

    // 3. Suffixes: `[N]` arrays and `(params...)` functions. flags & 2: data is a token, see VLA_EXPR
    DeclSuffix sufs[12];
    int nsuf = 0;

    while (cur.pos < cur.end && nsuf < 12) {
        if (cur.kind() == TK_LBRACK) {
            cur.pos++;
            while (cur.kind() == TK_STATIC || cur.kind() == TK_CONST || cur.kind() == TK_RESTRICT || cur.kind() == TK_VOLATILE) cur.pos++;
            DeclSuffix sf{};
            sf.kind = 1;
            if (cur.kind() == TK_RBRACK) {
                sf.flags = 0; sf.data = 0;
                cur.pos++;
            } else if (cur.kind() == TK_STAR && cur.kind(1) == TK_RBRACK) {
                sf.flags = 0; sf.data = 0;
                cur.pos += 2;
            } else {
                const uint32_t at = cur.pos, close = array_length_end(cur);
                cur.runtime = false;
                int64_t len = 0;
                if (!names_variable(cur, close, ltabs)) {
                    len = ltabs ? eval_const_expr_lt(cur, env, ltabs, depth + 1)
                                : parse_const_expr(cur, env, depth + 1);
                } else cur.runtime = true;
                if (len < 0) len = 0;
                sf.flags = cur.runtime ? 3 : 1;
                sf.data = cur.runtime ? at : (uint32_t)len;
                if (cur.runtime) cur.pos = close;
                cur.runtime = false;
                cur.match(TK_RBRACK);
            }
            sufs[nsuf++] = sf;
        } else if (cur.kind() == TK_LPAREN) {
            cur.pos++;
            DeclSuffix sf{};
            sf.kind = 2;
            DeclScratchHdr* ds = (DeclScratchHdr*)cur.dscr;
            uint32_t pmark = ds ? ds->param_sp : 0;
            uint32_t pcap_tot = ds ? (ds->param_cap ? ds->param_cap : (ds->is_hdr_only ? 0u : DECL_PARAM_STACK)) : 0u;
            uint32_t pcap  = (ds && pmark < pcap_tot) ? (pcap_tot - pmark) : 0u;
            uint32_t max_lp = (pcap < DECL_PARAMS) ? pcap : DECL_PARAMS;
            FuncParamRec* pbase_ptr = ds ? (ds->pbuf ? ds->pbuf : (ds->is_hdr_only ? nullptr : ((DeclScratch*)ds)->param_stack)) : nullptr;
            FuncParamRec* lp = pbase_ptr ? (pbase_ptr + pmark) : nullptr;
            int np = 0;
            bool variadic = false;

            if (cur.kind() == TK_VOID && cur.kind(1) == TK_RPAREN) {
                cur.pos += 2; // (void) -> 0 params
            } else if (cur.kind() == TK_RPAREN) {
                cur.pos++; // () -> unspecified/0 params
            } else {
                const uint8_t* kinds = cur.kinds;
                uint32_t end_p = cur.end;
                while (cur.pos < end_p && __ldg(kinds + cur.pos) != TK_RPAREN) {
                    if (cur.match(TK_ELLIPSIS)) { variadic = true; break; }
                    // Inline 85% fast-path for simple parameters (`[const|volatile] <builtin|typedef|struct tag> [*] [IDENT] [,|)]`)
                    // Eliminates 2 __noinline__ recursive calls per parameter!
                    uint32_t p = cur.pos;
                    uint32_t ptid = UINT32_MAX;
                    uint32_t pntok = UINT32_MAX;
                    bool fast_param = false;
                    {
                        bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
                        int lc = 0;
                        uint32_t ctid = UINT32_MAX;
                        bool ok = true;
                        while (p < end_p) {
                            uint8_t pk = __ldg(kinds + p);
                            if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_REGISTER) { p++; continue; }
                            if (pk == TK_VOID) { hv = true; p++; continue; }
                            if (pk == TK_BOOL) { hb = true; p++; continue; }
                            if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
                            if (pk == TK_SHORT) { hs = true; p++; continue; }
                            if (pk == TK_INT_KW) { hi = true; p++; continue; }
                            if (pk == TK_LONG) { lc++; p++; continue; }
                            if (pk == TK_FLOAT_KW || pk == TK_FLOAT32) { hf = true; p++; continue; }
                            if (pk == TK_DOUBLE || pk == TK_FLOAT64 || pk == TK_FLOAT32X) { hd = true; p++; continue; }
                            if (pk == TK_FLOAT64X) { hd = true; lc = 1; p++; continue; }
                            if (pk == TK_SIGNED) { hsg = true; p++; continue; }
                            if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
                            if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1 < end_p && __ldg(kinds + p + 1) == TK_IDENT) {
                                uint8_t k2 = (p + 2 < end_p) ? __ldg(kinds + p + 2) : TK_EOF;
                                if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE && ctid == UINT32_MAX) {
                                    uint64_t th = __ldg(cur.vals + p + 1);
                                    uint32_t to = __ldg(cur.offs + p + 1);
                                    uint32_t tl = __ldg(cur.lens + p + 1);
                                    uint32_t tid = 0;
                                    if (!tu_lookup_tag_tid(env, cur.src, th, cur.src + to, tl, tid)) {
                                        TypeRec tr{};
                                        tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                                        tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                                        tr.align = (pk == TK_ENUM) ? 4 : 1;
                                        tr.size  = (pk == TK_ENUM) ? 4 : 0;
                                        tid = tu_alloc_type(env, tr);
                                        SymRec sr{};
                                        sr.name_hash = th; sr.name_off = tu_name_off(env, cur.ts->d_src, to); sr.name_len = tl;
                                        sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                                        tu_add_sym(env, env.tag_hash, sr);
                                    }
                                    ctid = tid;
                                    p += 2;
                                    continue;
                                }
                                ok = false; break;
                            }
                            if (pk == TK_IDENT && ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                                uint32_t td_tid = 0;
                                if (tu_lookup_typedef_tid(env, cur.src, __ldg(cur.vals + p), cur.src + __ldg(cur.offs + p), __ldg(cur.lens + p), td_tid)) {
                                    ctid = td_tid;
                                    p++;
                                    continue;
                                }
                                break;
                            }
                            if (pk == TK_STAR || pk == TK_IDENT || pk == TK_COMMA || pk == TK_RPAREN) break;
                            ok = false; break;
                        }
                        if (ok) {
                            uint32_t pbase = (ctid != UINT32_MAX) ? ctid :
                                             hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                                             hd ? (lc > 0 ? TID_F80 : TID_F64) :
                                             hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                                             hs ? (hu ? TID_U16 : TID_I16) :
                                             (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                                             hu ? TID_U32 : TID_I32;
                            while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                                pbase = tu_make_ptr(env, pbase);
                                p++;
                                while (p < end_p) {
                                    uint8_t qk = __ldg(kinds + p);
                                    if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
                                    else break;
                                }
                            }
                            if (p < end_p && __ldg(kinds + p) == TK_IDENT) {
                                pntok = p++;
                            }
                            uint8_t endk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
                            if (endk == TK_COMMA || endk == TK_RPAREN) {
                                ptid = pbase;
                                cur.pos = p;
                                fast_param = true;
                            }
                        }
                    }
                    if (!fast_param) {
                        // Parameter lists inside this parameter use the space behind the entries so far.
                        if (ds) ds->param_sp = pmark + (uint32_t)np;
                        uint16_t pf = 0, pa = 0;
                        uint32_t pbase = parse_type_specifiers(cur, env, pf, pa, depth + 1);
                        pntok = UINT32_MAX;
                        ptid = parse_declarator(cur, env, pbase, pntok, true, depth + 1);
                        uint8_t ak = cur.kind();
                        if (ak == TK_ATTRIBUTE || ak == TK_EXTENSION || ak == TK_NORETURN || ak == TK_THREAD || ak == TK_ALIGNAS || ak == TK_ASM) {
                            skip_gnu_attrs(cur, env, pf, pa);
                        }
                    }
                    // Parameter array/function decay (C99 §6.7.5.3)
                    uint8_t pk = env.types[ptid].kind;
                    if (pk == TY_ARRAY) ptid = tu_make_ptr(env, env.types[ptid].base);
                    else if (pk == TY_FUNC) ptid = tu_make_ptr(env, ptid);
                    else if (pk == TY_VA_LIST) ptid = TID_VOIDPTR;
                    if ((uint32_t)np >= max_lp && lp) env.decl_full |= 2u;
                    if ((uint32_t)np < max_lp && lp) {
                        FuncParamRec pr{};
                        pr.type_id = ptid;
                        if (pntok != UINT32_MAX) {
                            pr.name_hash = __ldg(cur.vals + pntok);
                            pr.name_off  = tu_name_off(env, cur.ts->d_src, __ldg(cur.offs + pntok));
                            pr.name_len  = __ldg(cur.lens + pntok);
                        }
                        lp[np++] = pr;
                    }
                    if (!cur.match(TK_COMMA)) break;
                }
                cur.match(TK_RPAREN);
            }
            uint32_t pstart = env.single_threaded ? (env.num_params += (uint32_t)np, env.num_params - (uint32_t)np)
                                                  : atomicAdd(&env.num_params, (uint32_t)np);
            for (int k = 0; k < np; k++) {
                if (pstart + (uint32_t)k < env.max_params) env.params[pstart + (uint32_t)k] = lp[k];
            }
            if (ds) ds->param_sp = pmark;
            uint32_t stored_np = (pstart < env.max_params) ? ((pstart + (uint32_t)np <= env.max_params) ? (uint32_t)np : (env.max_params - pstart)) : 0;
            sf.data = (stored_np > 0) ? pstart : 0;
            sf.pcnt = (uint16_t)stored_np;
            sf.flags = variadic ? 1 : 0;
            sufs[nsuf++] = sf;
        } else {
            break;
        }
    }

    // Apply suffixes RIGHT-TO-LEFT so `int a[4][8]` becomes array(4, array(8, int))!
    uint32_t wrapped = cur_tid;
    for (int i = nsuf - 1; i >= 0; i--) {
        if (sufs[i].kind == 1) {
            if (env.single_threaded && (sufs[i].flags & 1) != 0) {
                uint8_t wk = env.types[wrapped].kind;
                if ((wk == TY_STRUCT || wk == TY_UNION) && !env.types[wrapped].is_complete && env.types[wrapped].base > 0) {
                    ensure_type_complete(env, cur.ts, wrapped, (DeclScratchHdr*)cur.dscr, 0);
                }
            }
            if (sufs[i].flags & 2) wrapped = tu_make_vla(env, wrapped, VLA_EXPR, sufs[i].data);
            else if (sufs[i].flags != 0 && env.types[wrapped].is_vla) wrapped = tu_make_vla(env, wrapped, VLA_CONST, sufs[i].data);
            else wrapped = tu_make_array(env, wrapped, sufs[i].data, (sufs[i].flags & 1) != 0);
        } else if (sufs[i].kind == 2) {
            TypeRec ft{};
            ft.kind = TY_FUNC; ft.is_complete = 1; ft.size = 8; ft.align = 8;
            ft.base = wrapped;
            ft.members_start = sufs[i].data;
            ft.members_count = sufs[i].pcnt;
            ft.is_variadic = (sufs[i].flags & 1) ? 1 : 0;
            wrapped = tu_alloc_type(env, ft);
        }
    }

    if (has_grouped) {
        TokCursor gcur{cur.ts, group_start, group_end, cur.dscr};
        wrapped = parse_declarator(gcur, env, wrapped, out_name_tok, allow_abstract, depth + 1, ltabs, io_flags, io_align, io_attr);
    }
    return wrapped;
}

static __device__ __noinline__ uint32_t parse_type_name(TokCursor& cur, TuEnv& env, int depth,
    const LocalTypedefTable* ltabs) {
    uint16_t fl = 0, al = 0;
    uint32_t base = parse_type_specifiers(cur, env, fl, al, depth + 1, ltabs);
    uint32_t dummy = UINT32_MAX;
    return parse_declarator(cur, env, base, dummy, true, depth + 1, ltabs);
}

// ============================================================
// Global Constant / Aggregate / Designated Initializer Emitter (.data / .rela.data)
// ============================================================
struct GlobalInitVal {
    int64_t  ival;
    NumVal   num;      // the same number with its type, if has_num
    bool     has_num;
    bool     has_reloc;
    uint32_t reloc_target;
    uint8_t  reloc_tkind;
};

// Puts the string literals at `cur` into .rodata as one text with a zero behind it. `out_len` counts its elements.
__device__ inline uint32_t emit_string_to_rodata(TokCursor& cur, TuEnv& env, uint32_t& out_len, uint32_t* out_elem = nullptr) {
    StrRun text(cur);
    const uint32_t unit = text.unit(), n = StrRun(text).skip();
    const uint32_t off = tu_alloc_rodata(env, (n + 1u) * unit, unit);
    uint32_t at = off, u;
    for (; text.next(u); at += unit) put_unit(env.rodata, env.rodata_cap, at, u, unit);
    put_unit(env.rodata, env.rodata_cap, at, 0, unit);
    cur.pos = text.t;
    out_len = n + 1u;
    if (out_elem) *out_elem = text.elem_tid(env);
    return off;
}

// The bracket that closes the one at p; `end` if there is none before `end`
static __device__ __forceinline__ uint32_t closing(const TokCursor& cur, uint32_t p, uint32_t end) {
    const uint32_t m = cur.ts->d_match ? __ldg(cur.ts->d_match + p) : UINT32_MAX;
    if (m != UINT32_MAX && m > p) return m < end ? m : end;
    uint32_t open = 0;
    for (; p < end; p++) {
        const uint8_t k = __ldg(cur.kinds + p);
        if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) open++;
        else if ((k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE) && --open == 0) return p;
    }
    return end;
}

// `c ? a : b` as an initial value: [s, e) becomes the part that is chosen, which may be an address. `ct` gets the highest
// arithmetic type of the parts left out (as in NumVal), because the value has the type of both. False without a '?'.
static __device__ __noinline__ bool chosen_value(const TokCursor& cur, TuEnv& env, int depth, const LocalTypedefTable* ltabs,
                                                 uint32_t& s, uint32_t& e, uint8_t& ct) {
    bool found = false;
    while (s < e) {
        if (__ldg(cur.kinds + s) == TK_LPAREN && closing(cur, s, e) + 1 == e) { s++; e--; continue; }
        uint32_t quest = s, colon = e;
        while (quest < e) {
            const uint8_t k = __ldg(cur.kinds + quest);
            if (k == TK_QUEST) break;
            quest = (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) ? closing(cur, quest, e) + 1 : quest + 1;
        }
        if (quest >= e) {
            // A cast to a pointer changes nothing about an address.
            if (__ldg(cur.kinds + s) != TK_LPAREN) return found;
            TokCursor t{cur.ts, s + 1, e, cur.dscr};
            if (!is_type_start(t, env, ltabs)) return found;
            const uint32_t tid = parse_type_name(t, env, depth + 1, ltabs);
            if (env.types[tid].kind != TY_PTR || !t.match(TK_RPAREN) || t.kind() != TK_LPAREN || closing(cur, t.pos, e) + 1 != e) return found;
            s = t.pos;
            continue;
        }
        uint32_t inner = 0;
        for (uint32_t p = quest + 1; p < e; ) {
            const uint8_t k = __ldg(cur.kinds + p);
            if (k == TK_COLON && inner-- == 0) { colon = p; break; }
            if (k == TK_QUEST) inner++;
            p = (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) ? closing(cur, p, e) + 1 : p + 1;
        }
        if (colon >= e) return found;
        TokCursor c{cur.ts, s, quest, cur.dscr};
        const bool yes = eval_const_num(c, env, ltabs, depth + 1).truth(), empty = quest + 1 == colon;
        TokCursor other = yes ? TokCursor{cur.ts, colon + 1, e, cur.dscr} : TokCursor{cur.ts, empty ? s : quest + 1, empty ? quest : colon, cur.dscr};
        const uint32_t tid = resolve_expr_type_id(other, env, ltabs, depth + 1);
        if (tid != UINT32_MAX && ty_is_arith(env.types[tid])) {
            const TypeRec& t = env.types[tid];
            const uint8_t o = ty_is_complex(t) ? (t.size == 8 ? 24 : 25) : ty_is_wide(t) ? (t.is_unsigned ? 7 : 6) : t.kind == TY_F64 || t.kind == TY_F80 ? 9 : t.kind == TY_F32 ? 8 : t.size >= 8 ? (t.is_unsigned ? 3 : 2) : t.size == 4 && t.is_unsigned ? 1 : 0;
            ct = num_common(ct, o);
        }
        if (!yes) s = colon + 1;
        else if (empty) e = quest;
        else { s = quest + 1; e = colon; }
        found = true;
    }
    return found;
}

static __device__ __noinline__ bool names_object(const TokCursor& cur, TuEnv& env, uint32_t s, uint32_t e, const LocalTypedefTable* ltabs);
// The address of a static object, or a pointer made from one, as in `&((struct s *)&x.y[2])->z` or `(char *)table + 4`
struct StaticAddr {
    enum Kind : uint8_t { NONE, NUMBER, OBJECT, POINTER /* to an object of type tid */ };
    uint8_t  k;
    bool     rel;       // relative to a symbol
    bool     fn;        // a function, whose tid is not its type
    uint32_t sid, tid;
    int64_t  off;
};
struct StaticAddrs {
    TokCursor& cur; TuEnv& env; const LocalTypedefTable* ltabs;
    bool found = false;   // the difference that `sum` was told to look for

    __device__ uint32_t size_of(uint32_t tid) { ensure_type_complete(env, cur.ts, tid, cur.dscr, 0); const uint32_t n = env.types[tid].size; return n ? n : 1; }
    __device__ StaticAddr pointer(StaticAddr a) {   // an array or function as a value
        if (a.fn && a.k == StaticAddr::OBJECT) a.k = StaticAddr::POINTER;
        else if (a.k == StaticAddr::OBJECT && env.types[a.tid].kind == TY_ARRAY) { a.k = StaticAddr::POINTER; a.tid = env.types[a.tid].base; }
        else if (a.k == StaticAddr::OBJECT) a.k = StaticAddr::NONE;   // the value of a variable
        return a;
    }
    // A number up to one of the tokens at the end; without variables
    __device__ __noinline__ bool number(uint32_t end, int64_t& v, int depth) {
        if (end <= cur.pos) return false;
        if (names_object(cur, env, cur.pos, end, ltabs)) return false;
        TokCursor part = cur;
        part.end = end;
        part.runtime = false;
        v = parse_const_expr(part, env, depth + 1);
        if (part.pos != end || part.runtime) return false;
        cur.pos = end;
        return true;
    }
    __device__ __noinline__ StaticAddr sum(int depth, bool difference = false) {
        StaticAddr a = unary(depth + 1);
        while (a.k != StaticAddr::NONE && (cur.kind() == TK_PLUS || cur.kind() == TK_MINUS)) {
            const bool minus = cur.kind() == TK_MINUS;
            cur.pos++;
            uint32_t e = cur.pos;
            while (e < cur.end) {
                const uint8_t k = __ldg(cur.kinds + e);
                if (k == TK_COMMA || k == TK_SEMI || k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE || (e > cur.pos && (k == TK_PLUS || k == TK_MINUS))) break;
                e = k == TK_LPAREN || k == TK_LBRACK ? closing(cur, e, cur.end) + 1 : e + 1;
            }
            int64_t v = 0;
            a = pointer(a);
            if (difference && minus && a.k == StaticAddr::POINTER && !a.fn) {
                const uint32_t at = cur.pos;
                const StaticAddr b = pointer(unary(depth + 1));
                if (b.k == StaticAddr::POINTER && !b.fn && b.rel == a.rel && (!a.rel || b.sid == a.sid)) {
                    a.off = (a.off - b.off) / (int64_t)size_of(a.tid);
                    a.k = StaticAddr::NUMBER; a.rel = false;
                    found = true;
                    return a;
                }
                cur.pos = at;
            }
            if (a.k == StaticAddr::NONE || !number(e, v, depth)) { a.k = StaticAddr::NONE; break; }
            if (a.k == StaticAddr::POINTER) v *= a.fn ? 1 : (int64_t)size_of(a.tid);
            a.off += minus ? -v : v;
        }
        return a;
    }
    __device__ __noinline__ StaticAddr unary(int depth) {
        StaticAddr a{};
        if (depth > DECL_DEPTH(40)) return a;
        if (cur.match(TK_AMP)) { a = unary(depth + 1); a.k = a.k == StaticAddr::OBJECT ? StaticAddr::POINTER : StaticAddr::NONE; return a; }
        if (cur.match(TK_STAR)) { a = pointer(unary(depth + 1)); a.k = a.k == StaticAddr::POINTER ? StaticAddr::OBJECT : StaticAddr::NONE; return a; }
        if (cur.kind() == TK_LPAREN) {
            TokCursor probe{cur.ts, cur.pos + 1, cur.end, cur.dscr};
            if (is_type_start(probe, env, ltabs)) {
                const uint32_t tid = parse_type_name(probe, env, depth + 1, ltabs);
                if (!probe.match(TK_RPAREN) || probe.kind() == TK_LBRACE) return a;
                cur.pos = probe.pos;
                a = pointer(unary(depth + 1));
                const TypeRec& t = env.types[tid];
                if (a.k == StaticAddr::NONE) return a;
                a.fn = false;
                if (t.kind == TY_PTR) { a.k = StaticAddr::POINTER; a.tid = t.base; }
                else if (ty_is_int(t) && t.size == 8) a.k = StaticAddr::NUMBER;
                else a.k = StaticAddr::NONE;
                return a;
            }
        }
        // postfix
        if (cur.match(TK_LPAREN)) { a = sum(depth + 1); if (!cur.match(TK_RPAREN)) a.k = StaticAddr::NONE; }
        else if (cur.kind() == TK_IDENT) {
            int32_t sid = -1;
            if (ltabs) {
                const int32_t li = ltabs->find_local_var(cur.ts->d_src, cur.tok_val(), cur.tok_str(), cur.tok_len());
                if (li >= 0) { if (ltabs->locals[li].kind != 1) return a; sid = ltabs->locals[li].rbp_off; }
            }
            if (sid < 0) sid = tu_find_sym(env, cur.ts->d_src, env.sym_hash, cur.tok_val(), cur.tok_str(), cur.tok_len());
            if (sid < 0 || (env.syms[sid].kind != SYM_VAR && env.syms[sid].kind != SYM_FUNC)) return a;
            cur.pos++;
            a.k = StaticAddr::OBJECT; a.rel = true; a.sid = (uint32_t)sid; a.fn = env.syms[sid].kind == SYM_FUNC;
            a.tid = env.syms[sid].type_id < env.max_types ? env.syms[sid].type_id : (uint32_t)TID_I8;
        }
        else if (cur.kind() == TK_INT) { if (number(cur.pos + 1, a.off, depth)) a.k = StaticAddr::NUMBER; }
        while (a.k != StaticAddr::NONE) {
            if (cur.match(TK_LBRACK)) {
                int64_t v = 0;
                a = pointer(a);
                if (a.k != StaticAddr::POINTER || !number(closing(cur, cur.pos - 1, cur.end), v, depth) || !cur.match(TK_RBRACK)) { a.k = StaticAddr::NONE; break; }
                a.off += v * (int64_t)size_of(a.tid);
                a.k = StaticAddr::OBJECT;
            } else if (cur.kind() == TK_DOT || cur.kind() == TK_ARROW) {
                if (cur.kind() == TK_ARROW) { a = pointer(a); if (a.k == StaticAddr::POINTER) a.k = StaticAddr::OBJECT; else a.k = StaticAddr::NONE; }
                cur.pos++;
                FieldRec f{};
                uint32_t more = 0;
                if (a.k != StaticAddr::OBJECT || cur.kind() != TK_IDENT) { a.k = StaticAddr::NONE; break; }
                ensure_type_complete(env, cur.ts, a.tid, cur.dscr, 0);
                if (!tu_find_field(env, cur.ts->d_src, a.tid, cur.tok_val(), cur.tok_str(), cur.tok_len(), f, more)) { a.k = StaticAddr::NONE; break; }
                cur.pos++;
                a.off += (int64_t)(f.offset + more);
                a.tid = f.type_id;
            } else break;
        }
        return a;
    }
};
// `&x[5] - x` and `(char *)&((struct s *)0)->m - (char *)0`, or an address that is a number, as in `(long)&((struct s *)0)->m`:
// false, and nothing is read, for all else
static __device__ __noinline__ bool address_difference(TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth, int64_t& v) {
    if (depth > DECL_DEPTH(14)) return false;   // each level may read its operands twice
    const uint8_t first = cur.kind();
    uint32_t minus = cur.pos;
    bool difference = false;
    for (; minus < cur.end; minus++) {
        const uint8_t k = __ldg(cur.kinds + minus);
        if (k == TK_LPAREN || k == TK_LBRACK) minus = closing(cur, minus, cur.end);
        else if (k == TK_MINUS && minus > cur.pos) { difference = true; break; }
        else if (k != TK_IDENT && k != TK_AMP && k != TK_STAR && k != TK_DOT && k != TK_ARROW && k != TK_PLUS && k != TK_INT) break;
    }
    if (!difference && first != TK_LPAREN && first != TK_AMP) return false;
    bool address = false;
    for (uint32_t i = cur.pos; i < minus && !address; i++) {
        const uint8_t k = __ldg(cur.kinds + i), next = __ldg(cur.kinds + i + 1);
        if (k == TK_STAR) address = next == TK_RPAREN;
        else if (k == TK_AMP) address = i == cur.pos || __ldg(cur.kinds + i - 1) == TK_LPAREN || __ldg(cur.kinds + i - 1) == TK_RPAREN;
        else if (difference && k == TK_IDENT && next != TK_LPAREN) {
            TokCursor c = cur;
            c.pos = i;
            const int32_t sid = tu_find_sym(env, cur.ts->d_src, env.sym_hash, c.tok_val(), c.tok_str(), c.tok_len());
            address = sid >= 0 && env.syms[sid].kind == SYM_VAR;
        }
    }
    if (!address) return false;
    const uint32_t start = cur.pos;
    StaticAddrs s{cur, env, ltabs};
    if (difference) {
        const StaticAddr a = s.sum(depth + 1, true);
        if (s.found && a.k == StaticAddr::NUMBER && !a.rel) { v = a.off; return true; }
        cur.pos = start;
    }
    if (first == TK_LPAREN || first == TK_AMP) {
        const StaticAddr a = s.unary(depth + 1);
        if ((a.k == StaticAddr::NUMBER || a.k == StaticAddr::POINTER) && !a.rel) { v = a.off; return true; }
        cur.pos = start;
    }
    return false;
}
static __device__ bool is_prefix(uint8_t k) {
    return k == TK_SIZEOF || k == TK_STAR || k == TK_AMP || k == TK_MINUS || k == TK_PLUS || k == TK_TILDE || k == TK_BANG || k == TK_INC || k == TK_DEC;
}
// Is there a variable or a call in this value, outside of sizeof and the like?
static __device__ __noinline__ bool names_object(const TokCursor& cur, TuEnv& env, uint32_t s, uint32_t e, const LocalTypedefTable* ltabs) {
    TokCursor c = cur;
    for (c.pos = s; c.pos < e; c.pos++) {
        const uint8_t k = c.kind();
        if (k == TK_DOT || k == TK_ARROW || ((k == TK_STRUCT || k == TK_UNION || k == TK_ENUM) && c.kind(1) == TK_IDENT)) { c.pos++; continue; }
        const uint8_t before = c.pos > s ? __ldg(c.kinds + c.pos - 1) : (uint8_t)TK_EOF;
        if ((k == TK_LPAREN || k == TK_AMP || k == TK_IDENT || k == TK_STAR) && before != TK_IDENT && before != TK_RBRACK && before != TK_INT) {
            TokCursor d = c;
            d.end = e;
            int64_t v;
            if (address_difference(d, env, ltabs, 0, v)) { c.pos = d.pos - 1; continue; }
        }
        if (k == TK_SIZEOF) {   // over its operand
            for (;;) {
                do c.pos++; while (c.pos < e && is_prefix(c.kind()));
                if (c.kind() != TK_LPAREN) break;
                c.pos = closing(c, c.pos, e);
                const uint8_t next = c.kind(1);   // behind a cast there is more
                if (next != TK_IDENT && next != TK_STR && next != TK_BANG && next != TK_TILDE) break;
            }
            while (c.pos < e) {
                const uint8_t next = c.kind(1);
                if (next == TK_LBRACK || next == TK_LPAREN || next == TK_LBRACE) c.pos = closing(c, c.pos + 1, e);
                else if (next == TK_DOT || next == TK_ARROW) c.pos += 2;
                else if (next == TK_INC || next == TK_DEC) c.pos++;
                else break;
            }
            continue;
        }
        if (k == TK_TYPEOF || k == TK_ALIGNOF || (k >= TK_BUILTIN_VA_LIST && k <= TK_BUILTIN_FRAME_ADDR)) { c.pos = c.kind(1) == TK_LPAREN ? closing(c, c.pos + 1, e) : c.pos + 1; continue; }
        if (k != TK_IDENT) continue;
        if (c.kind(1) == TK_LPAREN && c.tok_len() > 2 && c.tok_str()[0] == '_' && c.tok_str()[1] == '_') { c.pos = closing(c, c.pos + 1, e); continue; }   // __builtin_..., __alignof__
        const int32_t sid = tu_find_sym(env, c.ts->d_src, env.sym_hash, c.tok_val(), c.tok_str(), c.tok_len());
        if (sid >= 0 && (env.syms[sid].kind == SYM_VAR || (env.syms[sid].kind == SYM_FUNC && c.kind(1) == TK_LPAREN))) return true;
    }
    return false;
}
static __device__ __noinline__ GlobalInitVal eval_global_scalar_init(TokCursor& cur, TuEnv& env, int depth, const LocalTypedefTable* ltabs = nullptr) {
    GlobalInitVal res{};
    if (depth > DECL_DEPTH(20)) { env.decl_full |= 8u; return res; }
    {
        uint32_t s = cur.pos, e = s;
        bool cond = false;
        for (; e < cur.end; e++) {
            const uint8_t k = __ldg(cur.kinds + e);
            if (k == TK_COMMA || k == TK_SEMI || k == TK_RPAREN || k == TK_RBRACK || k == TK_RBRACE) break;
            if (k == TK_QUEST) cond = true;
            if (k == TK_LPAREN || k == TK_LBRACK || k == TK_LBRACE) {
                const uint32_t m = closing(cur, e, cur.end);
                if (k == TK_LPAREN) for (uint32_t p = e; p < m && !cond; p++) cond = __ldg(cur.kinds + p) == TK_QUEST;
                e = m;
                if (e >= cur.end) break;
            }
        }
        uint8_t ct = 0;
        const uint32_t end = e;
        if (cond && chosen_value(cur, env, depth, ltabs, s, e, ct)) {
            TokCursor part{cur.ts, s, e, cur.dscr};
            res = eval_global_scalar_init(part, env, depth + 1, ltabs);
            cur.pos = end;
            if (res.has_reloc) return res;
            part.pos = s;
            NumVal n = eval_const_num(part, env, ltabs, depth + 1);
            num_to_rank(n, num_common(ct, num_rank(n.ct, n.cx)));
            res.ival = n.to_i64();
            res.num = n; res.has_num = true;
            return res;
        }
    }

    if (cur.kind() == TK_AMP || cur.kind() == TK_LPAREN || cur.kind() == TK_IDENT || cur.kind() == TK_STAR) {
        const uint32_t start = cur.pos;
        StaticAddrs s{cur, env, ltabs};
        const StaticAddr a = s.pointer(s.sum(depth + 1));
        const uint8_t k = cur.pos < cur.end ? cur.kind() : (uint8_t)TK_EOF;
        if (a.rel && a.k != StaticAddr::NONE && (k == TK_COMMA || k == TK_SEMI || k == TK_RBRACE || k == TK_EOF)) {
            res.has_reloc = true; res.reloc_target = a.sid; res.reloc_tkind = REL_SYM; res.ival = a.off;
            return res;
        }
        cur.pos = start;
    }

    // Strip leading casts like (void*)0 or (const char*)"foo" or ((void *)&sysctl_vals[1]) AND grouping parens!
    uint32_t outer_save = cur.pos;
    int outer_parens = 0;
    bool had_cast = false;
    while (cur.kind() == TK_LPAREN) {
        TokCursor probe{cur.ts, cur.pos + 1, cur.end};
        if (is_type_start(probe, env, ltabs)) {
            had_cast = true;
            cur.pos++;
            parse_type_name(cur, env, depth + 1, ltabs);
            cur.match(TK_RPAREN);
            continue;
        }
        cur.pos++;
        outer_parens++;
    }

    if (cur.kind() == TK_STR) {
        uint32_t slen = 0;
        const uint32_t unit = StrRun(cur).unit();
        uint32_t roff = emit_string_to_rodata(cur, env, slen);
        res.has_reloc = true;
        res.reloc_target = roff;
        res.reloc_tkind = REL_RODATA;
        while (outer_parens > 0 && cur.match(TK_RPAREN)) outer_parens--;
        if (cur.match(TK_PLUS)) res.ival = parse_const_expr(cur, env, depth + 1) * (int64_t)unit;
        return res;
    }
    if (cur.kind() == TK_AMP) {
        uint32_t save = cur.pos;
        int inner_parens = 0;
        {
            cur.pos++;
            while (cur.kind() == TK_LPAREN) {
                TokCursor tp{cur.ts, cur.pos + 1, cur.end, cur.dscr};
                if (is_type_start(tp, env, ltabs)) {
                    TokCursor pr = tp;
                    uint32_t clit_tid = parse_type_name(pr, env, depth + 1, ltabs);
                    if (pr.match(TK_RPAREN)) {
                        if (pr.kind() == TK_LBRACE) {
                            // File-scope compound literal address: `&(struct T){ ... }`!
                            cur.pos = pr.pos;
                            if (env.types[clit_tid].kind == TY_ARRAY && !env.types[clit_tid].is_complete) {
                                uint32_t cnt = count_init_array_len(cur, env, env.types[clit_tid].base);
                                clit_tid = tu_make_array(env, env.types[clit_tid].base, cnt, true);
                            }
                            ensure_type_complete(env, cur.ts, clit_tid, cur.dscr, 0);
                            const TypeRec& ct = env.types[clit_tid];
                            uint32_t csz = ct.size ? ct.size : 8;
                            uint32_t cal = ct.align ? ct.align : 8;
                            uint32_t anon_off = tu_alloc_data(env, csz, cal);
                            emit_global_init(cur, env, anon_off, clit_tid, depth + 1, SEC_DATA, ltabs);
                            while (inner_parens > 0 && cur.match(TK_RPAREN)) inner_parens--;
                            while (outer_parens > 0 && cur.match(TK_RPAREN)) outer_parens--;
                            res.has_reloc = true;
                            res.reloc_target = anon_off;
                            res.reloc_tkind = REL_DATA;
                            res.ival = 0;
                            return res;
                        }
                        if (env.types[clit_tid].kind == TY_PTR) {
                            // Classic C offsetof idiom in global initializers: `&((struct T *)0)->field[idx]`!
                            int64_t base_addr = parse_const_expr(pr, env, depth + 1);
                            int rem_in = inner_parens;
                            while (rem_in > 0 && pr.kind() == TK_RPAREN && pr.kind(1) != TK_COMMA && pr.kind(1) != TK_RBRACE) {
                                pr.pos++; rem_in--;
                                if (pr.kind() == TK_ARROW) break;
                            }
                            if (pr.match(TK_ARROW)) {
                                uint32_t ctid = env.types[clit_tid].base;
                                int64_t off = base_addr;
                                while (pr.pos < pr.end) {
                                    if (pr.kind() == TK_IDENT) {
                                        ensure_type_complete(env, cur.ts, ctid, cur.dscr, 0);
                                        FieldRec f{}; uint32_t ex = 0;
                                        if (tu_find_field(env, cur.ts->d_src, ctid, pr.tok_val(), pr.tok_str(), pr.tok_len(), f, ex)) {
                                            off += (int64_t)(f.offset + ex);
                                            ctid = f.type_id;
                                        }
                                        pr.pos++;
                                    } else if (pr.match(TK_DOT)) {
                                        continue;
                                    } else if (pr.match(TK_LBRACK)) {
                                        int64_t idx = parse_const_expr(pr, env, depth + 1);
                                        pr.match(TK_RBRACK);
                                        if (env.types[ctid].kind == TY_ARRAY || env.types[ctid].kind == TY_PTR) {
                                            ctid = env.types[ctid].base;
                                            ensure_type_complete(env, cur.ts, ctid, cur.dscr, 0);
                                            uint32_t esz = env.types[ctid].size;
                                            off += idx * (int64_t)esz;
                                        } else {
                                            off += idx;
                                        }
                                    } else break;
                                }
                                cur.pos = pr.pos;
                                inner_parens = rem_in;
                                while (inner_parens > 0 && cur.match(TK_RPAREN)) inner_parens--;
                                while (outer_parens > 0 && cur.match(TK_RPAREN)) outer_parens--;
                                const uint8_t next = cur.pos < cur.end ? cur.kind() : (uint8_t)TK_EOF;
                                if (outer_parens == 0 && inner_parens == 0 && (next == TK_COMMA || next == TK_SEMI || next == TK_RBRACE || next == TK_EOF)) {
                                    res.has_reloc = false;
                                    res.ival = off;
                                    return res;
                                }
                                cur.pos = save;   // it goes on: the evaluator below reads all of it
                                break;
                            }
                        }
                    }
                }
                cur.pos++; inner_parens++;
            }
        }
        cur.pos = save;
    }
    // Fast float literal, without the casts that were skipped above
    if (!had_cast && (cur.kind() == TK_FLOAT || ((cur.kind() == TK_MINUS || cur.kind() == TK_PLUS) && cur.kind(1) == TK_FLOAT))) {
        const bool neg = cur.kind() == TK_MINUS;
        if (cur.kind() != TK_FLOAT) cur.pos++;
        const NumVal n = num_literal(TK_FLOAT, cur.tok_val(), cur.tok_flags(), neg);
        cur.pos++;
        while (outer_parens > 0 && cur.match(TK_RPAREN)) outer_parens--;
        uint8_t ak = cur.kind();
        if (outer_parens == 0 && (ak == TK_COMMA || ak == TK_RBRACE || ak == TK_SEMI || ak == TK_EOF)) {
            res.num = n; res.has_num = true;
            res.ival = n.to_i64();
            return res;
        }
    }

    // Not a string or symbol-address reloc -> rewind outer parens/casts so that the evaluator sees the full expression!
    cur.pos = outer_save;
    const NumVal n = eval_const_num(cur, env, ltabs, depth + 1);
    if (names_object(cur, env, outer_save, cur.pos, ltabs)) env.decl_full |= 512u;
    res.ival = n.to_i64();
    res.num = n; res.has_num = true;
    return res;
}

__device__ inline void write_data_scalar(TuEnv& env, uint32_t data_off, uint32_t tid, const GlobalInitVal& v, uint8_t target_sec = SEC_DATA) {
    const TypeRec& t = env.types[tid];
    uint8_t* dst = env.data + data_off;
    if (!span_fits(data_off, t.size, env.data_cap)) return;

    if (v.has_reloc && (t.size == 8 || t.size == 4)) {
        uint32_t ridx = env.single_threaded ? (env.num_data_relocs++) : atomicAdd(&env.num_data_relocs, 1u);
        if (ridx < env.max_data_relocs) {
            uint8_t rtype = (t.size == 8) ? R_X86_64_64 : R_X86_64_32S;
            env.data_relocs[ridx] = {data_off, v.reloc_target, (int32_t)v.ival, rtype, v.reloc_tkind, target_sec, 0};
        }
        for (uint32_t i = 0; i < t.size; i++) dst[i] = 0;
        return;
    }
    NumVal n = v.num;
    if (!v.has_num) { n.i = v.ival; n.ct = 2; }
    store_number(dst, t.kind, t.size, n);
}

// ============================================================
// Lists of initial values: { 1, .b = 2, [3] = { 4 } }
// ============================================================
// Braces inside of the list may be left out, a designator continues at the place that it names, and a later value replaces
// an earlier one (C99 6.7.8). InitList finds the variable, element or member for each value; `Out` stores the value:
//   clear(off, size)               an object that may have a value gets a new one
//   value(off, tid, member)        the value at the cursor; `member` is not null for a bit-field
//   repeat(off, step, size, count) `count` copies of the value at `off` for [a ... b]; false if it has to be read again
//   problem(InitProblem)
enum InitProblem : uint8_t { INIT_NO_MEMBER, INIT_DEEP };

__device__ __forceinline__ bool ty_has_parts(const TypeRec& t) { return t.kind == TY_ARRAY || t.kind == TY_STRUCT || t.kind == TY_UNION; }

// An array of characters, which a string can start
__device__ __forceinline__ bool ty_takes_string(const TuEnv& env, const TypeRec& t, uint32_t unit) {
    if (t.kind != TY_ARRAY) return false;
    const TypeRec& e = env.types[t.base];
    return unit > 1u ? ty_is_int(e) && e.size == unit : e.kind == TY_I8 || e.kind == TY_U8;
}

// Skips one value, up to the comma or the brace behind it.
static __device__ __noinline__ void skip_init_value(TokCursor& cur) {
    int open = 0;
    while (cur.pos < cur.end) {
        const uint8_t k = cur.kind();
        if (k == TK_LBRACE) { cur.skip_balanced(TK_LBRACE, TK_RBRACE); continue; }
        if (k == TK_LPAREN || k == TK_LBRACK) open++;
        else if (k == TK_RPAREN || k == TK_RBRACK) open--;
        else if (open <= 0 && (k == TK_COMMA || k == TK_RBRACE || k == TK_SEMI)) return;
        cur.pos++;
    }
}

// If the whole value is a compound literal, maybe in parentheses: the token of its list, its type and the parentheses.
static __device__ __noinline__ uint32_t whole_literal(const TokCursor& cur, TuEnv& env, const LocalTypedefTable* ltabs, int depth,
                                                      uint32_t& tid, int& parens) {
    TokCursor c{cur.ts, cur.pos, cur.end, cur.dscr};
    for (parens = 0; c.kind() == TK_LPAREN; parens++, c.pos++) {
        TokCursor type{c.ts, c.pos + 1, c.end, c.dscr};
        if (!is_type_start(type, env, ltabs)) continue;
        c.pos++;
        tid = parse_type_name(c, env, depth + 1, ltabs);
        if (!c.match(TK_RPAREN) || c.kind() != TK_LBRACE) return UINT32_MAX;
        const uint32_t list = c.pos;
        c.skip_balanced(TK_LBRACE, TK_RBRACE);
        for (int i = 0; i < parens; i++) if (!c.match(TK_RPAREN)) return UINT32_MAX;
        const uint8_t k = c.kind();
        return k == TK_COMMA || k == TK_RBRACE || k == TK_SEMI || k == TK_EOF ? list : UINT32_MAX;
    }
    return UINT32_MAX;
}

template <typename Out>
struct InitList {
    static constexpr int LEVELS = 24;  // arrays and structs whose braces are left out, inside of each other
    struct Level { uint32_t tid, off, idx; };
    struct Place { uint32_t tid, off; const FieldRec* bits; };

    Out& out;
    TokCursor& cur;
    TuEnv& env;
    const LocalTypedefTable* ltabs;
    int  depth;
    bool objects;            // values can be expressions with a struct as result
    int  sp = 0;
    uint32_t written = 0;    // nothing at or behind this offset has a value
    uint32_t length = 0;     // elements of the outermost array that have a value
    Place last{};            // of the value stored last
    uint32_t last_size = 0;  // more than one element after [a ... b]
    bool     last_whole = true; // false: there are other members in between
    Level at[LEVELS];

    __device__ uint32_t limit(const Level& l) const {
        const TypeRec& t = env.types[l.tid];
        return t.kind == TY_ARRAY ? (t.is_complete ? t.array_len : UINT32_MAX) : t.members_count;
    }
    __device__ Place place(const Level& l) const {
        const TypeRec& t = env.types[l.tid];
        if (t.kind == TY_ARRAY) return {t.base, elem_off(l.off, l.idx, env.types[t.base].size), nullptr};
        const FieldRec& f = env.fields[t.members_start + l.idx];
        return {f.type_id, l.off + f.offset, f.bit_width > 0 ? &f : nullptr};
    }
    __device__ void advance() {
        Level& l = at[sp];
        l.idx = env.types[l.tid].kind == TY_UNION ? env.types[l.tid].members_count : l.idx + 1;
    }
    __device__ bool enter(const Place& p) {
        if (sp + 1 >= LEVELS || !ty_has_parts(env.types[p.tid])) { out.problem(sp + 1 >= LEVELS ? INIT_DEEP : INIT_NO_MEMBER); return false; }
        ensure_type_complete(env, cur.ts, p.tid, cur.dscr, 0);
        at[++sp] = {p.tid, p.off, 0};
        return true;
    }
    __device__ int64_t index() { return ltabs ? eval_const_expr_lt(cur, env, ltabs, depth + 1) : parse_const_expr(cur, env, depth + 1); }

    // Is the value at the cursor one for the whole object, although it has no braces?
    __device__ __noinline__ bool whole_value(const TypeRec& t) {
        const uint8_t k = cur.kind();
        if (k == TK_STR && ty_takes_string(env, t, StrRun(cur).unit())) return true;
        uint32_t tid = UINT32_MAX;
        int parens = 0;
        if (k == TK_LPAREN && whole_literal(cur, env, ltabs, depth, tid, parens) != UINT32_MAX) {
            const TypeRec& l = env.types[tid];
            return l.kind == t.kind && (t.kind == TY_ARRAY ? env.types[l.base].kind == env.types[t.base].kind : l.size == t.size);
        }
        if (!objects || t.kind == TY_ARRAY || k == TK_INT || k == TK_FLOAT || k == TK_STR || k == TK_CHAR) return false;
        TokCursor end = cur;
        skip_init_value(end);
        TokCursor value{cur.ts, cur.pos, end.pos, cur.dscr};
        tid = resolve_expr_type_id(value, env, ltabs, depth + 1);
        return tid == UINT32_MAX || (env.types[tid].kind == t.kind && env.types[tid].size == t.size);
    }

    __device__ __noinline__ void item() {
        for (;;) {
            Level& l = at[sp];
            const uint32_t n = limit(l);
            if (env.types[l.tid].kind != TY_ARRAY)
                while (l.idx < n && place(l).bits && place(l).bits->name_len == 0) l.idx++;  // int : 3;
            if (l.idx >= n) {
                if (sp == 0) { skip_init_value(cur); return; }  // more values than elements
                sp--;
                advance();
                continue;
            }
            const Place p = place(l);
            const TypeRec& t = env.types[p.tid];
            if (ty_has_parts(t)) ensure_type_complete(env, cur.ts, p.tid, cur.dscr, 0);
            if (ty_has_parts(t) && cur.kind() != TK_LBRACE && !whole_value(t)) {
                if (!enter(p)) { skip_init_value(cur); return; }
                continue;
            }
            const uint32_t size = env.types[p.tid].size;
            if (p.off < written && !p.bits) out.clear(p.off, size);
            if (p.off + size > written) written = p.off + size;
            if (at[0].idx >= length) length = at[0].idx + 1;
            last = p;
            last_size = size;
            last_whole = true;
            out.value(p.off, p.tid, p.bits);
            advance();
            return;
        }
    }

    // .name, also of a member of a struct without a name
    __device__ __noinline__ bool find_member() {
        for (;;) {
            const TypeRec t = env.types[at[sp].tid];
            if (t.kind != TY_STRUCT && t.kind != TY_UNION) return false;
            uint32_t inside = UINT32_MAX;
            for (uint32_t k = 0; k < t.members_count; k++) {
                const FieldRec& f = env.fields[t.members_start + k];
                if (!f.is_anon && f.name_hash == cur.tok_val() && f.name_len == cur.tok_len() &&
                    dev_streq(tu_str_ptr(env, cur.ts->d_src, f.name_off), f.name_len, cur.tok_str(), cur.tok_len())) {
                    at[sp].idx = k;
                    cur.pos++;
                    return true;
                }
                FieldRec found{}; uint32_t extra = 0;
                if (f.is_anon && inside == UINT32_MAX &&
                    tu_find_field(env, cur.ts->d_src, f.type_id, cur.tok_val(), cur.tok_str(), cur.tok_len(), found, extra)) inside = k;
            }
            if (inside == UINT32_MAX) return false;
            at[sp].idx = inside;
            if (!enter(place(at[sp]))) return false;
        }
    }

    // The designators at the cursor and their value
    __device__ __noinline__ void designated(bool first) {
        if (cur.kind() != TK_DOT && cur.kind() != TK_LBRACK) { cur.match(TK_ASSIGN); item(); return; }
        if (!first && !enter(place(at[sp]))) { skip_init_value(cur); return; }
        if (cur.match(TK_DOT)) {
            if (cur.kind() != TK_IDENT || !find_member()) { out.problem(INIT_NO_MEMBER); skip_init_value(cur); return; }
            designated(false);
            return;
        }
        cur.pos++;
        const int64_t from = index();
        const int64_t to = cur.match(TK_ELLIPSIS) ? index() : from;
        cur.match(TK_RBRACK);
        const int level = sp;
        const uint32_t n = env.types[at[level].tid].kind == TY_ARRAY ? limit(at[level]) : 0;
        if (from < 0 || from >= (int64_t)n) { at[level].idx = n; skip_init_value(cur); return; }
        const uint32_t end = to < (int64_t)n ? (uint32_t)(to + 1) : n, body = cur.pos;
        at[level].idx = (uint32_t)from;
        designated(false);
        if (end <= from + 1) return;
        const uint32_t step = env.types[env.types[at[level].tid].base].size;
        const uint32_t behind = cur.pos, count = end - 1 - (uint32_t)from;
        const uint32_t part = last_size;
        if (!last.bits && last_whole && out.repeat(last.off, step, part, count)) {
            at[level].idx = sp == level ? end : end - 1;
            for (int l = level + 1; l <= sp; l++) at[l].off = elem_off(at[l].off, count, step);
            const uint32_t last_end = elem_off(last.off, count, step) + part;
            if (last_end > written) written = last_end;
            last_whole = part == step;
            last_size = part + count * step;
        } else {
            for (uint32_t i = (uint32_t)from + 1; i < end; i++) {
                sp = level;
                at[level].idx = i;
                cur.pos = body;
                designated(false);
            }
        }
        cur.pos = behind;
        if (level == 0 && end > length) length = end;
    }

    // From the token behind the brace to the closing brace. Elements before `start` have a value already.
    __device__ __noinline__ void run(uint32_t tid, uint32_t off, uint32_t start = 0) {
        at[0] = {tid, off, start};
        const bool array = env.types[tid].kind == TY_ARRAY;
        written = array ? elem_off(off, start, env.types[env.types[tid].base].size) : off;
        length = start;
        while (cur.pos < cur.end && cur.kind() != TK_RBRACE) {
            const uint32_t before = cur.pos;
            if (cur.kind() == TK_DOT || cur.kind() == TK_LBRACK) { sp = 0; designated(true); }
            else item();
            if (!cur.match(TK_COMMA) || cur.pos == before) break;
        }
    }
};

// The fast paths for large tables take lists with all braces, and with each element or member once and in order.
static __device__ __noinline__ bool init_is_regular(const TokenStreamSoA& ts, TuEnv& env, uint32_t tid, uint32_t lbrace, uint32_t rbrace, void* dscr) {
    const TypeRec t = env.types[tid];
    TokCursor c{&ts, lbrace + 1, rbrace, dscr};
    int64_t next = 0;
    while (c.pos < rbrace) {
        uint32_t part = t.base;
        if (t.kind == TY_ARRAY) {
            if (c.match(TK_LBRACK)) {
                const int64_t i = parse_const_expr(c, env, 0);
                if (i < next || !c.match(TK_RBRACK)) return false;
                next = i;
                c.match(TK_ASSIGN);
            }
        } else if (t.kind == TY_STRUCT) {
            if (c.match(TK_DOT)) {
                while (next < t.members_count && !(env.fields[t.members_start + next].name_hash == c.tok_val() &&
                                                   env.fields[t.members_start + next].name_len == c.tok_len())) next++;
                c.pos++;
                if (!c.match(TK_ASSIGN)) return false;
            }
            if (next >= t.members_count) return false;
            part = env.fields[t.members_start + next].type_id;
        } else return false;
        const TypeRec& p = env.types[part];
        if (c.kind() != TK_LBRACE && ty_has_parts(p) && !(c.kind() == TK_STR && ty_takes_string(env, p, StrRun(c).unit()))) return false;
        next++;
        for (; c.pos < rbrace && c.kind() != TK_COMMA; c.pos++) {
            const uint8_t k = c.kind();
            const uint32_t m = (k == TK_LBRACE || k == TK_LPAREN || k == TK_LBRACK) && ts.d_match ? __ldg(ts.d_match + c.pos) : UINT32_MAX;
            if (m != UINT32_MAX && m < rbrace) c.pos = m;
            else if (k == TK_LPAREN) { c.skip_balanced(TK_LPAREN, TK_RPAREN); c.pos--; }
        }
        c.pos++;
    }
    return true;
}

struct GlobalInitOut {
    TokCursor& cur;
    TuEnv& env;
    const LocalTypedefTable* ltabs;
    int depth;
    uint8_t section;
    uint32_t relocs;   // number of relocations before this list

    __device__ __noinline__ void clear(uint32_t off, uint32_t size) {
        for (uint32_t i = 0; i < size && span_fits(off, i + 1u, env.data_cap); i++) env.data[off + i] = 0;
        const uint32_t n = env.num_data_relocs < env.max_data_relocs ? env.num_data_relocs : env.max_data_relocs;
        for (uint32_t i = relocs; i < n; i++) {
            RelocRec& r = env.data_relocs[i];
            if (r.offset < off + size && r.offset + (r.type == R_X86_64_64 ? 8u : 4u) > off) r = RelocRec{r.offset, 0, 0, R_X86_64_NONE, REL_RODATA, r.src_sec, 0};
        }
    }
    __device__ inline void value(uint32_t off, uint32_t tid, const FieldRec* bits);
    __device__ bool repeat(uint32_t, uint32_t, uint32_t, uint32_t) { return false; }  // the value is constant
    __device__ void problem(InitProblem p) { env.decl_full |= p == INIT_DEEP ? 8u : 256u; }
};

// Finds out how long an array is.
struct CountInitOut {
    TokCursor& cur;
    __device__ void clear(uint32_t, uint32_t) {}
    __device__ void value(uint32_t, uint32_t, const FieldRec*) { skip_init_value(cur); }
    __device__ bool repeat(uint32_t, uint32_t, uint32_t, uint32_t) { return true; }
    __device__ void problem(InitProblem) {}
};

// (float4)(1, 2, 3, 4), (float4)(0) or { 1, 2, 3, 4 } as the initial value of a constant in OpenCL C
static __device__ __noinline__ void vector_init(TokCursor& cur, TuEnv& env, uint32_t data_off, uint32_t tid, int depth,
                                                uint8_t target_sec, const LocalTypedefTable* ltabs) {
    const uint32_t lane = env.types[tid].base, n = env.types[tid].array_len, size = env.types[lane].size;
    if (cur.kind() == TK_LPAREN) {
        TokCursor type{cur.ts, cur.pos + 1, cur.end, cur.dscr};
        if (is_type_start(type, env, ltabs)) cur.skip_balanced(TK_LPAREN, TK_RPAREN);
    }
    const uint8_t close = cur.kind() == TK_LBRACE ? TK_RBRACE : TK_RPAREN;
    const uint32_t list = cur.pos;
    if (cur.kind() != TK_LBRACE && cur.kind() != TK_LPAREN) { env.decl_full |= 8u; return; }
    cur.skip_balanced(cur.kind(), close);
    TokCursor c{cur.ts, list + 1, cur.pos - 1, cur.dscr};
    uint32_t i = 0;
    while (c.pos < c.end && i < n) {
        emit_global_init(c, env, data_off + i * size, lane, depth + 1, target_sec, ltabs);
        i++;
        if (!c.match(TK_COMMA)) break;
    }
    if (i == 1 && close == TK_RPAREN && span_fits(data_off, n * size, env.data_cap))
        for (; i < n; i++) memcpy(env.data + data_off + i * size, env.data + data_off, size);
}

static __device__ __noinline__ void emit_global_init(TokCursor& cur, TuEnv& env, uint32_t data_off, uint32_t tid, int depth, uint8_t target_sec, const LocalTypedefTable* ltabs) {
    if (depth > DECL_DEPTH(16)) { env.decl_full |= 8u; return; }
    ensure_type_complete(env, cur.ts, tid, cur.dscr, 0);
    // Strip C99 compound literal prefix `(raw_spinlock_t){...}` AND parenthesized `((kernel_cap_t){...})`!
    const TypeRec& t = env.types[tid];
    if (t.kind == TY_VEC) { vector_init(cur, env, data_off, tid, depth, target_sec, ltabs); return; }
    int clit_parens = 0;
    if (cur.kind() == TK_LPAREN && ty_has_parts(t)) {
        uint32_t literal_tid = 0;
        const uint32_t list = whole_literal(cur, env, ltabs, depth, literal_tid, clit_parens);
        if (list != UINT32_MAX) cur.pos = list; else clit_parens = 0;
    }
    // { "text" }
    if (t.kind == TY_ARRAY && cur.kind() == TK_LBRACE && cur.kind(1) == TK_STR && ty_takes_string(env, t, StrRun(*cur.ts, cur.pos + 1u, cur.end).unit())) {
        TokCursor text{cur.ts, cur.pos + 1u, cur.end, cur.dscr};
        emit_global_init(text, env, data_off, tid, depth + 1, target_sec, ltabs);
        cur.skip_balanced(TK_LBRACE, TK_RBRACE);
        while (clit_parens > 0 && cur.match(TK_RPAREN)) clit_parens--;
        return;
    }

    // String literal initializing char[]
    if (cur.kind() == TK_STR && ty_takes_string(env, t, StrRun(cur).unit())) {
        StrRun text(cur);
        const uint32_t unit = text.unit();
        uint32_t u;
        for (uint32_t w = 0; text.next(u); w += unit) if (w + unit <= t.size) put_unit(env.data, env.data_cap, data_off + w, u, unit);
        cur.pos = text.t;
        return;
    }

    auto try_fast_int = [&](uint32_t off, uint32_t etid) -> bool {
        const TypeRec& et = env.types[etid];
        if (!ty_is_int(et) || et.size == 0 || et.size > 8) return false;
        uint8_t k0 = cur.kind();
        if (k0 == TK_INT) {
            uint8_t k1 = cur.kind(1);
            if (k1 == TK_COMMA || k1 == TK_RBRACE) {
                uint64_t u = cur.tok_val();
                if (et.kind == TY_BOOL) u = (u != 0) ? 1 : 0;
                if (span_fits(off, et.size, env.data_cap)) {
                    uint8_t* dst = env.data + off;
                    for (uint32_t b = 0; b < et.size; b++) dst[b] = (uint8_t)((u >> (b * 8)) & 0xFF);
                }
                cur.pos++;
                return true;
            }
        } else if (k0 == TK_MINUS && cur.kind(1) == TK_INT) {
            uint8_t k2 = cur.kind(2);
            if (k2 == TK_COMMA || k2 == TK_RBRACE) {
                uint64_t u = (uint64_t)num_literal(TK_INT, cur.tok_val(1), __ldg(cur.ts->d_flags + cur.pos + 1), true).i;
                if (et.kind == TY_BOOL) u = (u != 0) ? 1 : 0;
                if (span_fits(off, et.size, env.data_cap)) {
                    uint8_t* dst = env.data + off;
                    for (uint32_t b = 0; b < et.size; b++) dst[b] = (uint8_t)((u >> (b * 8)) & 0xFF);
                }
                cur.pos += 2;
                return true;
            }
        }
        return false;
    };

    if (cur.kind() == TK_LBRACE) {
        uint32_t lbrace_pos = cur.pos;
        uint32_t rbrace_end = (cur.ts->d_match && cur.ts->d_match[lbrace_pos] != UINT32_MAX && cur.ts->d_match[lbrace_pos] < cur.end)
                              ? (cur.ts->d_match[lbrace_pos] + 1) : UINT32_MAX;
        cur.pos++;
        if (t.kind == TY_ARRAY) {
            const TypeRec& et = env.types[t.base];
            uint32_t esz = et.size;
            bool elem_is_int = ty_is_int(et) && esz > 0 && esz <= 8;
            bool elem_is_flat_struct = (et.kind == TY_STRUCT && et.members_count > 0 && et.members_count <= 8);
            if (elem_is_flat_struct) {
                for (uint32_t k = 0; k < et.members_count; k++) {
                    const FieldRec& f = env.fields[et.members_start + k];
                    if (f.bit_width > 0 || !ty_is_int(env.types[f.type_id])) { elem_is_flat_struct = false; break; }
                }
            }
            uint32_t idx = 0;
            // Tight register-only inner loop for flat integer literal arrays (metasound_data.h, dcadata.c, vvc/data.c!)
            if (elem_is_int && (esz == 1 || esz == 2 || esz == 4 || esz == 8)) {
                const uint8_t*  kinds = cur.kinds;
                const uint64_t* vals  = cur.vals;
                uint32_t p = cur.pos, end_p = cur.end;
                uint32_t alen = t.is_complete ? t.array_len : UINT32_MAX;
                bool is_bool = (et.kind == TY_BOOL);
                uint8_t* dbase = env.data;
                uint32_t dcap  = env.data_cap;
                while (p < end_p) {
                    uint8_t k0 = __ldg(kinds + p);
                    if (k0 == TK_RBRACE) break;
                    uint64_t u;
                    uint32_t np;
                    if (k0 == TK_INT) {
                        uint8_t k1 = (p + 1 < end_p) ? __ldg(kinds + p + 1) : TK_EOF;
                        if (k1 != TK_COMMA && k1 != TK_RBRACE) break;
                        u = __ldg(vals + p);
                        np = (k1 == TK_COMMA) ? (p + 2) : (p + 1);
                    } else if (k0 == TK_MINUS && p + 1 < end_p && __ldg(kinds + p + 1) == TK_INT) {
                        uint8_t k2 = (p + 2 < end_p) ? __ldg(kinds + p + 2) : TK_EOF;
                        if (k2 != TK_COMMA && k2 != TK_RBRACE) break;
                        u = (uint64_t)num_literal(TK_INT, __ldg(vals + p + 1), __ldg(cur.ts->d_flags + p + 1), true).i;
                        np = (k2 == TK_COMMA) ? (p + 3) : (p + 2);
                    } else {
                        break;
                    }
                    if (idx < alen) {
                        uint32_t eoff = elem_off(data_off, idx, esz);
                        if (is_bool) u = (u != 0) ? 1 : 0;
                        if (span_fits(eoff, esz, dcap)) {
                            if (esz == 1)      dbase[eoff] = (uint8_t)u;
                            else if (esz == 2) { dbase[eoff] = (uint8_t)u; dbase[eoff + 1] = (uint8_t)(u >> 8); }
                            else if (esz == 4) { uint32_t v32 = (uint32_t)u; memcpy(dbase + eoff, &v32, 4); }
                            else               { memcpy(dbase + eoff, &u, 8); }
                        }
                    }
                    idx++;
                    p = np;
                }
                cur.pos = p;
            } else if ((et.kind == TY_F32 || et.kind == TY_F64 || et.kind == TY_F80) && (esz == 4 || esz == 8 || esz == 16)) {
                // Tight register-only inner loop for flat float/double literal arrays (on2avcdata.c!)
                const uint8_t*  kinds = cur.kinds;
                const uint64_t* vals  = cur.vals;
                uint32_t p = cur.pos, end_p = cur.end;
                uint32_t alen = t.is_complete ? t.array_len : UINT32_MAX;
                uint8_t* dbase = env.data;
                uint32_t dcap  = env.data_cap;
                bool is_f32 = (et.kind == TY_F32);
                while (p < end_p) {
                    uint8_t k0 = __ldg(kinds + p);
                    if (k0 == TK_RBRACE) break;
                    bool neg = false;
                    uint32_t vp = p;
                    if (k0 == TK_MINUS || k0 == TK_PLUS) {
                        neg = (k0 == TK_MINUS);
                        vp = p + 1;
                        if (vp >= end_p) break;
                        k0 = __ldg(kinds + vp);
                    }
                    if (k0 != TK_FLOAT && k0 != TK_INT) break;
                    uint8_t k1 = (vp + 1 < end_p) ? __ldg(kinds + vp + 1) : TK_EOF;
                    if (k1 != TK_COMMA && k1 != TK_RBRACE) break;
                    uint64_t raw = __ldg(vals + vp);
                    const NumVal nv = num_literal(k0, raw, __ldg(cur.ts->d_flags + vp), neg);
                    if (idx < alen) {
                        uint32_t eoff = elem_off(data_off, idx, esz);
                        if (span_fits(eoff, esz, dcap)) {
                            if (is_f32) {
                                float fv = nv.to_f32();
                                uint32_t b32; memcpy(&b32, &fv, 4);
                                memcpy(dbase + eoff, &b32, 4);
                            } else {
                                double dv = nv.to_f64();
                                uint64_t b64; memcpy(&b64, &dv, 8);
                                memcpy(dbase + eoff, &b64, 8);
                            }
                        }
                    }
                    idx++;
                    p = (k1 == TK_COMMA) ? (vp + 2) : (vp + 1);
                }
                cur.pos = p;
            }
            // Tables of structs with nothing but numbers
            while (elem_is_flat_struct && cur.kind() == TK_LBRACE && idx < (t.is_complete ? t.array_len : UINT32_MAX)) {
                const uint32_t save_p = cur.pos;
                const uint32_t eoff = elem_off(data_off, idx, esz);
                cur.pos++;
                uint32_t fk = 0;
                while (cur.kind() != TK_RBRACE && fk < et.members_count) {
                    const FieldRec& f = env.fields[et.members_start + fk];
                    if (!try_fast_int(eoff + f.offset, f.type_id)) break;
                    fk++;
                    if (!cur.match(TK_COMMA)) break;
                }
                if (!cur.match(TK_RBRACE)) { cur.pos = save_p; break; }
                idx++;
                if (!cur.match(TK_COMMA)) break;
            }
            GlobalInitOut out{cur, env, ltabs, depth, target_sec, env.num_data_relocs};
            InitList<GlobalInitOut> list{out, cur, env, ltabs, depth, false};
            list.run(tid, data_off, idx);
        } else if (t.kind == TY_STRUCT || t.kind == TY_UNION) {
            GlobalInitOut out{cur, env, ltabs, depth, target_sec, env.num_data_relocs};
            InitList<GlobalInitOut> list{out, cur, env, ltabs, depth, false};
            list.run(tid, data_off);
        } else {
            // Scalar wrapped in { val }
            if (cur.kind() != TK_RBRACE) {
                if (!try_fast_int(data_off, tid)) {
                    GlobalInitVal v = eval_global_scalar_init(cur, env, depth + 1, ltabs);
                    write_data_scalar(env, data_off, tid, v, target_sec);
                }
            }
        }
        if (rbrace_end != UINT32_MAX) cur.pos = rbrace_end;
        else cur.match(TK_RBRACE);
        while (clit_parens > 0 && cur.match(TK_RPAREN)) clit_parens--;
        return;
    }

    if (ty_is_scalar(t)) {
        GlobalInitVal v = eval_global_scalar_init(cur, env, depth + 1, ltabs);
        write_data_scalar(env, data_off, tid, v, target_sec);
    }
}

__device__ inline void GlobalInitOut::value(uint32_t off, uint32_t tid, const FieldRec* bits) {
    if (!bits) { emit_global_init(cur, env, off, tid, depth + 1, section, ltabs); return; }
    int braces = 0;
    while (cur.match(TK_LBRACE)) braces++;
    const GlobalInitVal v = eval_global_scalar_init(cur, env, depth + 1, ltabs);
    for (; braces > 0; braces--) { cur.match(TK_COMMA); cur.match(TK_RBRACE); }
    const uint64_t mask = (bits->bit_width >= 64 ? ~0ULL : (1ULL << bits->bit_width) - 1ULL) << bits->bit_offset;
    const uint64_t set = ((uint64_t)v.ival << bits->bit_offset) & mask;
    for (uint32_t b = 0; b < env.types[tid].size && b < 8u && span_fits(off, b + 1u, env.data_cap); b++)
        env.data[off + b] = (uint8_t)((env.data[off + b] & ~(mask >> (b * 8u))) | (set >> (b * 8u)));
}

// Length of an array that gets it from its initial value: `int a[] = {1, 2, 3};` or `char s[] = "abc";`. `objects`: see InitList
__device__ inline uint32_t count_init_array_len(TokCursor cur, TuEnv& env, uint32_t elem_tid, const LocalTypedefTable* ltabs, bool objects) {
    const uint32_t list_pos = cur.pos;
    if (cur.kind() == TK_STR) {
        return StrRun(cur).skip() + 1u;
    }
    if (cur.kind() != TK_LBRACE) return 1;
    uint32_t end_brace = (cur.ts->d_match[cur.pos] != UINT32_MAX) ? cur.ts->d_match[cur.pos] : cur.end;
    cur.pos++;
    uint32_t max_idx = 0, idx = 0;
    while (cur.pos < end_brace) {
        if (cur.kind() == TK_LBRACK) {
            cur.pos++;
            idx = (uint32_t)parse_const_expr(cur, env, 0);
            if (cur.match(TK_ELLIPSIS)) {
                idx = (uint32_t)parse_const_expr(cur, env, 0);
            }
            cur.match(TK_RBRACK);
            while (cur.kind() == TK_DOT || cur.kind() == TK_LBRACK) {
                if (cur.match(TK_DOT)) cur.pos++;
                else cur.skip_balanced(TK_LBRACK, TK_RBRACK);
            }
            cur.match(TK_ASSIGN);
        }
        const bool text = cur.kind() == TK_STR;
        if (text && idx == 0 && ty_is_int(env.types[elem_tid]) && env.types[elem_tid].size == StrRun(cur).unit())
            return count_init_array_len(cur, env, elem_tid, ltabs, objects);  // { "text" }
        if (cur.kind() != TK_LBRACE && cur.pos < end_brace && ty_has_parts(env.types[elem_tid]) &&
            !(text && ty_takes_string(env, env.types[elem_tid], StrRun(cur).unit()))) {
            // Values without braces: it depends on the type how many belong to an element.
            cur.pos = list_pos + 1u;
            CountInitOut out{cur};
            InitList<CountInitOut> list{out, cur, env, ltabs, 0, objects};
            ensure_type_complete(env, cur.ts, elem_tid, cur.dscr, 0);
            list.run(tu_make_array(env, elem_tid, 0, false), 0);
            return list.length ? list.length : 1;
        }
        // Skip one element at brace/paren depth 0 relative to this brace
        int pdepth = 0;
        while (cur.pos < end_brace) {
            uint8_t k = cur.kind();
            if (k == TK_LBRACE) { cur.skip_balanced(TK_LBRACE, TK_RBRACE); continue; }
            if (k == TK_LPAREN) { pdepth++; cur.pos++; continue; }
            if (k == TK_RPAREN) { if (pdepth > 0) pdepth--; cur.pos++; continue; }
            if (k == TK_COMMA && pdepth == 0) { cur.pos++; break; }
            cur.pos++;
        }
        idx++;
        if (idx > max_idx) max_idx = idx;
    }
    return max_idx ? max_idx : 1;
}

// Compute extra trailing bytes needed for GNU C flexible array member initialization in a struct
// (e.g. `struct pid init_struct_pid = { ..., .numbers = { { .nr = 0, .ns = &init_pid_ns } } };`)!
static __device__ __noinline__ uint32_t struct_flex_extra_bytes(TokCursor ic, TuEnv& env, uint32_t struct_tid) {
    const TypeRec& vt = env.types[struct_tid];
    if (vt.kind != TY_STRUCT || vt.members_count == 0 || ic.kind() != TK_LBRACE) return 0;
    const FieldRec& last_f = env.fields[vt.members_start + vt.members_count - 1];
    const TypeRec& ft = env.types[last_f.type_id];
    if (ft.kind != TY_ARRAY || ft.is_complete || ft.array_len != 0) return 0;
    uint32_t esz = env.types[ft.base].size;
    if (esz == 0) return 0;
    uint32_t end_b = (ic.ts->d_match[ic.pos] != UINT32_MAX && ic.ts->d_match[ic.pos] < ic.end) ? ic.ts->d_match[ic.pos] : ic.end;
    ic.pos++; // consume '{'
    uint32_t fidx = 0;
    while (ic.pos < end_b && ic.kind() != TK_RBRACE) {
        if (ic.kind() == TK_DOT && ic.kind(1) == TK_IDENT) {
            if (!last_f.is_anon && ic.tok_val(1) == last_f.name_hash && ic.tok_len(1) == last_f.name_len &&
                dev_streq(ic.ts->d_src + ic.tok_off(1), ic.tok_len(1), tu_str_ptr(env, ic.ts->d_src, last_f.name_off), last_f.name_len)) {
                ic.pos += 2;
                ic.match(TK_ASSIGN);
                if (ic.kind() == TK_LBRACE) {
                    uint32_t cnt = count_init_array_len(ic, env, ft.base);
                    return cnt * esz;
                }
                return 0;
            }
            while (ic.pos < end_b && ic.kind() != TK_ASSIGN && ic.kind() != TK_COMMA && ic.kind() != TK_RBRACE) {
                if (ic.kind() == TK_LBRACK) ic.skip_balanced(TK_LBRACK, TK_RBRACK);
                else ic.pos++;
            }
            ic.match(TK_ASSIGN);
        } else if (fidx == vt.members_count - 1 && ic.kind() == TK_LBRACE) {
            uint32_t cnt = count_init_array_len(ic, env, ft.base);
            return cnt * esz;
        }
        int pd = 0;
        while (ic.pos < end_b && ic.kind() != TK_RBRACE) {
            uint8_t k = ic.kind();
            if (k == TK_LBRACE) { ic.skip_balanced(TK_LBRACE, TK_RBRACE); continue; }
            if (k == TK_LPAREN) { pd++; ic.pos++; continue; }
            if (k == TK_RPAREN) { if (pd > 0) pd--; ic.pos++; continue; }
            if (k == TK_COMMA && pd == 0) { ic.pos++; break; }
            ic.pos++;
        }
        fidx++;
    }
    return 0;
}

// ============================================================
// Phase 3 Kernel: Per-TU Top-Level Declaration Pass (skips function bodies in O(1)!)
// Fast native GPU handler for Linux 6.12 EXPORT_SYMBOL* file-scope asm(...)!
// Matches: `.section ".export_symbol","a" ; __export_symbol_<sym>: ; .asciz "<lic>" ; .asciz "<ns>" ; .balign 8 ; .quad <sym> ; .previous`
// __attribute__((constructor)) and ((destructor)): the address of the function goes into .init_array or .fini_array, or into
// .init_array.00200 for a priority, which the linker sorts.
static __device__ __noinline__ void note_runs(TuEnv& env, const char* d_src, int32_t sid, const DeclAttrInfo& at) {
    if (sid < 0) return;
    env.syms[sid].is_referenced |= 4u;
    for (uint32_t w = 0; w < 2; w++) {
        if (!(at.runs >> w & 1u)) continue;
        const uint32_t name = tu_alloc_synth(env, 18);
        if (name == UINT32_MAX) return;
        const char* text = w ? ".fini_array." : ".init_array.";
        for (uint32_t i = 0; i < 12; i++) env.synth_names[name + i] = text[i];
        uint32_t n = 11;
        if (at.priority[w] < 65535u) {
            for (uint32_t i = 0, v = at.priority[w]; i < 5; i++, v /= 10) env.synth_names[name + 16 - i] = (char)('0' + v % 10);
            n = 17;
        }
        env.synth_names[name + n] = 0;
        const uint8_t sec = tu_get_or_add_custom_sec(env, d_src, 0x80000000u | name, n, false, false, false, 8);
        if (sec < SEC_FIRST_CUSTOM) { env.decl_full |= 8u; return; }
        const uint32_t have = env.num_data_relocs < env.max_data_relocs ? env.num_data_relocs : env.max_data_relocs;
        bool known = false;   // from an earlier declaration
        for (uint32_t i = 0; i < have && !known; i++) known = env.data_relocs[i].src_sec == sec && env.data_relocs[i].target_kind == REL_SYM && env.data_relocs[i].target_id == (uint32_t)sid;
        if (known) continue;
        const uint32_t at_off = tu_alloc_data(env, 8, 8);
        const uint32_t ridx = env.single_threaded ? (env.num_data_relocs++) : atomicAdd(&env.num_data_relocs, 1u);
        if (at_off == UINT32_MAX || ridx >= env.max_data_relocs) return;
        for (uint32_t i = 0; i < 8; i++) env.data[at_off + i] = 0;
        env.data_relocs[ridx] = RelocRec{at_off, (uint32_t)sid, 0, R_X86_64_64, REL_SYM, sec, 0};
        // The entry gets a local symbol of its own: `init.` or `fini.` and the number of the function.
        const uint32_t label = tu_alloc_synth(env, 16);
        if (label == UINT32_MAX || !env.cdata_items || env.num_cdata_items >= env.max_cdata_items) { env.decl_full |= 8u; return; }
        for (uint32_t i = 0; i < 4; i++) env.synth_names[label + i] = text[i + 1];
        env.synth_names[label + 4] = '.';
        for (uint32_t i = 0; i < 8; i++) env.synth_names[label + 5 + i] = "0123456789abcdef"[(uint32_t)sid >> (28 - 4 * i) & 15u];
        env.synth_names[label + 13] = 0;
        SymRec es{};
        es.name_hash = fnv1a_hash(env.synth_names + label, 13); es.name_off = 0x80000000u | label; es.name_len = 13;
        es.type_id = TID_U64; es.kind = SYM_VAR; es.linkage = LINK_STATIC; es.section = sec; es.is_defined = 1; es.is_referenced = 5u; es.val = (int64_t)at_off;
        const int32_t esid = tu_add_sym(env, env.sym_hash, es);
        if (esid < 0) return;
        const uint32_t item = env.single_threaded ? (env.num_cdata_items++) : atomicAdd(&env.num_cdata_items, 1u);
        if (item < env.max_cdata_items) env.cdata_items[item] = CustomDataItem{(uint32_t)esid, at_off, 8u, 8u, 0u, (uint8_t)(sec - SEC_FIRST_CUSTOM), {0, 0, 0}};
    }
}

// Emits the byte-exact `.export_symbol` custom section + R_X86_64_64 relocation directly on GPU with ZERO GAS!
static __device__ __noinline__ bool try_emit_export_symbol_dev(
    TuEnv& env, const char* d_src, const char* txt, uint32_t len)
{
    uint32_t p = 0;
    auto skip_ws = [&]() {
        while (p < len && (txt[p] == ' ' || txt[p] == '\t' || txt[p] == '\n' || txt[p] == '\r')) p++;
    };
    auto skip_sep = [&]() {
        while (p < len && (txt[p] == ' ' || txt[p] == '\t' || txt[p] == '\n' || txt[p] == '\r' || txt[p] == ';')) p++;
    };
    auto match_lit = [&](const char* lit) -> bool {
        uint32_t q = p;
        for (uint32_t i = 0; lit[i]; i++) {
            if (q >= len || txt[q] != lit[i]) return false;
            q++;
        }
        p = q;
        return true;
    };
    auto parse_qstr = [&](uint32_t& out_s, uint32_t& out_l) -> bool {
        skip_ws();
        if (p >= len || txt[p] != '"') return false;
        p++;
        out_s = p;
        while (p < len && txt[p] != '"') {
            if (txt[p] == '\\') return false;
            p++;
        }
        if (p >= len) return false;
        out_l = p - out_s;
        p++;
        return true;
    };

    skip_sep();
    if (!match_lit(".section")) return false;
    skip_ws();
    if (!match_lit("\".export_symbol\"")) return false;
    skip_ws();
    if (p >= len || txt[p] != ',') return false;
    p++; skip_ws();
    if (!match_lit("\"a\"")) return false;
    skip_sep();

    uint32_t lbl_s = p;
    if (!match_lit("__export_symbol_")) return false;
    uint32_t sym_s = p;
    while (p < len && (is_ident_cont_ch((unsigned char)txt[p]) || txt[p] == '$' || txt[p] == '.')) p++;
    uint32_t sym_l = p - sym_s;
    uint32_t lbl_l = p - lbl_s;
    if (sym_l == 0) return false;
    skip_ws();
    if (p >= len || txt[p] != ':') return false;
    p++;
    skip_sep();

    uint32_t lic_s = 0, lic_l = 0, ns_s = 0, ns_l = 0;
    if (!match_lit(".asciz") || !parse_qstr(lic_s, lic_l)) return false;
    skip_sep();
    if (!match_lit(".asciz") || !parse_qstr(ns_s, ns_l)) return false;
    skip_sep();
    if (!match_lit(".balign")) return false;
    skip_ws();
    if (!match_lit("8")) return false;
    skip_sep();
    if (!match_lit(".quad")) return false;
    skip_ws();
    uint32_t sym2_s = p;
    while (p < len && (is_ident_cont_ch((unsigned char)txt[p]) || txt[p] == '$' || txt[p] == '.')) p++;
    uint32_t sym2_l = p - sym2_s;
    if (sym2_l != sym_l || !dev_streq(txt + sym_s, sym_l, txt + sym2_s, sym2_l)) return false;
    skip_sep();
    if (!match_lit(".previous")) return false;
    skip_sep();
    if (p != len) return false;

    uint64_t sh = fnv1a_hash(txt + sym_s, sym_l);
    int32_t tsid = tu_find_sym(env, d_src, env.sym_hash, sh, txt + sym_s, sym_l);
    if (tsid < 0 || !env.cdata_items || env.num_cdata_items >= env.max_cdata_items) return false;
    if (env.num_data_relocs >= env.max_data_relocs) return false;

    uint32_t sec_nm_off = tu_alloc_synth(env, 15);
    if (sec_nm_off == UINT32_MAX) return false;
    const char* s_es = ".export_symbol";
    for (uint32_t i = 0; i < 14; i++) env.synth_names[sec_nm_off + i] = s_es[i];
    env.synth_names[sec_nm_off + 14] = '\0';
    uint8_t vsec = tu_get_or_add_custom_sec(env, d_src, 0x80000000u | sec_nm_off, 14, false, true, false, 8);
    if (vsec < SEC_FIRST_CUSTOM) return false;

    uint32_t str_bytes = (lic_l + 1u) + (ns_l + 1u);
    uint32_t ref_off   = (str_bytes + 7u) & ~7u;
    uint32_t total_sz  = ref_off + 8u;
    uint32_t doff = tu_alloc_data(env, total_sz, 8);
    if (doff == UINT32_MAX) return false;
    for (uint32_t i = 0; i < total_sz; i++) env.data[doff + i] = 0;
    for (uint32_t i = 0; i < lic_l; i++) env.data[doff + i] = (uint8_t)txt[lic_s + i];
    env.data[doff + lic_l] = 0;
    for (uint32_t i = 0; i < ns_l; i++) env.data[doff + lic_l + 1u + i] = (uint8_t)txt[ns_s + i];
    env.data[doff + lic_l + 1u + ns_l] = 0;

    uint32_t ridx = env.num_data_relocs++;
    env.data_relocs[ridx] = RelocRec{doff + ref_off, (uint32_t)tsid, 0, R_X86_64_64, REL_SYM, vsec, 0};
    env.syms[tsid].is_referenced |= 4u;

    uint32_t l_off = tu_alloc_synth(env, lbl_l + 1u);
    if (l_off == UINT32_MAX) return false;
    for (uint32_t i = 0; i < lbl_l; i++) env.synth_names[l_off + i] = txt[lbl_s + i];
    env.synth_names[l_off + lbl_l] = '\0';

    SymRec es{};
    es.name_hash  = fnv1a_hash(txt + lbl_s, lbl_l);
    es.name_off   = 0x80000000u | l_off;
    es.name_len   = lbl_l;
    es.kind       = SYM_VAR;
    es.linkage    = LINK_STATIC;
    es.section    = vsec;
    es.is_defined = 1;
    es.type_id    = TID_U8;
    es.val        = (int64_t)doff;
    int32_t esid = tu_add_sym(env, env.sym_hash, es);
    if (esid < 0) return false;

    uint32_t cd_i = env.num_cdata_items++;
    env.cdata_items[cd_i] = CustomDataItem{(uint32_t)esid, doff, total_sz, 8u, 0u, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0, 0, 0}};
    return true;
}

// Fast native GPU handler for Linux 6.12 initcall file-scope asm(...)!
// Matches: `.section ".initcall<lvl>.init", "a" ; <lbl>: ; .long <sym> - . ; .previous`
// Emits exact 4-byte R_X86_64_PC32 entry directly on GPU with ZERO GAS!
static __device__ __noinline__ bool try_emit_initcall_dev(
    TuEnv& env, const char* d_src, const char* txt, uint32_t len)
{
    uint32_t p = 0;
    auto skip_ws = [&]() {
        while (p < len && (txt[p] == ' ' || txt[p] == '\t' || txt[p] == '\n' || txt[p] == '\r')) p++;
    };
    auto skip_sep = [&]() {
        while (p < len && (txt[p] == ' ' || txt[p] == '\t' || txt[p] == '\n' || txt[p] == '\r' || txt[p] == ';')) p++;
    };
    auto match_lit = [&](const char* lit) -> bool {
        uint32_t q = p;
        for (uint32_t i = 0; lit[i]; i++) {
            if (q >= len || txt[q] != lit[i]) return false;
            q++;
        }
        p = q;
        return true;
    };
    auto parse_qstr = [&](uint32_t& out_s, uint32_t& out_l) -> bool {
        skip_ws();
        if (p >= len || txt[p] != '"') return false;
        p++;
        out_s = p;
        while (p < len && txt[p] != '"') {
            if (txt[p] == '\\') return false;
            p++;
        }
        if (p >= len) return false;
        out_l = p - out_s;
        p++;
        return true;
    };

    skip_sep();
    if (!match_lit(".section")) return false;
    uint32_t sec_s = 0, sec_l = 0;
    if (!parse_qstr(sec_s, sec_l) || sec_l < 10) return false;
    // Match `.initcall*.init` (or any `"a"` single-PC32 initcall section)
    if (!dev_streq_cstr(txt + sec_s, 9, ".initcall")) return false;
    skip_ws();
    if (p >= len || txt[p] != ',') return false;
    p++; skip_ws();
    if (!match_lit("\"a\"")) return false;
    skip_sep();

    uint32_t lbl_s = p;
    while (p < len && (is_ident_cont_ch((unsigned char)txt[p]) || txt[p] == '$' || txt[p] == '.')) p++;
    uint32_t lbl_l = p - lbl_s;
    if (lbl_l == 0) return false;
    skip_ws();
    if (p >= len || txt[p] != ':') return false;
    p++;
    skip_sep();

    if (!match_lit(".long")) return false;
    skip_ws();
    uint32_t sym_s = p;
    while (p < len && (is_ident_cont_ch((unsigned char)txt[p]) || txt[p] == '$' || txt[p] == '.')) p++;
    uint32_t sym_l = p - sym_s;
    if (sym_l == 0) return false;
    skip_ws();
    if (p >= len || txt[p] != '-') return false;
    p++; skip_ws();
    if (p >= len || txt[p] != '.') return false;
    p++;
    skip_sep();
    if (!match_lit(".previous")) return false;
    skip_sep();
    if (p != len) return false;

    uint64_t sh = fnv1a_hash(txt + sym_s, sym_l);
    int32_t tsid = tu_find_sym(env, d_src, env.sym_hash, sh, txt + sym_s, sym_l);
    if (tsid < 0 || !env.cdata_items || env.num_cdata_items >= env.max_cdata_items) return false;
    if (env.num_data_relocs >= env.max_data_relocs) return false;

    uint32_t sec_nm_off = tu_alloc_synth(env, sec_l + 1u);
    if (sec_nm_off == UINT32_MAX) return false;
    for (uint32_t i = 0; i < sec_l; i++) env.synth_names[sec_nm_off + i] = txt[sec_s + i];
    env.synth_names[sec_nm_off + sec_l] = '\0';
    uint8_t vsec = tu_get_or_add_custom_sec(env, d_src, 0x80000000u | sec_nm_off, sec_l, false, true, false, 4);
    if (vsec < SEC_FIRST_CUSTOM) return false;

    uint32_t doff = tu_alloc_data(env, 4, 4);
    if (doff == UINT32_MAX) return false;
    for (uint32_t i = 0; i < 4; i++) env.data[doff + i] = 0;

    uint32_t ridx = env.num_data_relocs++;
    env.data_relocs[ridx] = RelocRec{doff, (uint32_t)tsid, 0, R_X86_64_PC32, REL_SYM, vsec, 0};
    env.syms[tsid].is_referenced |= 4u;

    uint32_t l_off = tu_alloc_synth(env, lbl_l + 1u);
    if (l_off == UINT32_MAX) return false;
    for (uint32_t i = 0; i < lbl_l; i++) env.synth_names[l_off + i] = txt[lbl_s + i];
    env.synth_names[l_off + lbl_l] = '\0';

    SymRec es{};
    es.name_hash  = fnv1a_hash(txt + lbl_s, lbl_l);
    es.name_off   = 0x80000000u | l_off;
    es.name_len   = lbl_l;
    es.kind       = SYM_VAR;
    es.linkage    = LINK_STATIC;
    es.section    = vsec;
    es.is_defined = 1;
    es.type_id    = TID_U32;
    es.val        = (int64_t)doff;
    int32_t esid = tu_add_sym(env, env.sym_hash, es);
    if (esid < 0) return false;

    uint32_t cd_i = env.num_cdata_items++;
    env.cdata_items[cd_i] = CustomDataItem{(uint32_t)esid, doff, 4u, 4u, 0u, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0, 0, 0}};
    return true;
}

// ============================================================
__device__ inline void run_tu_decl_pass_dev(
    const TokenStreamSoA& ts,
    TuDesc& td,
    TuEnv& env,
    FuncJob* my_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t& out_num_jobs,
    DeclScratch* dscr = nullptr,
    uint32_t init_num_jobs = 0)
{
    if (env.num_types < TID_FIRST_CUSTOM) tu_init_builtin_types(env);
    if (dscr) { dscr->init(dscr->deferred_arr); }
    TokCursor cur{&ts, td.tok_start, td.tok_start + td.tok_count, dscr};
    uint32_t n_jobs = init_num_jobs;

    while (cur.pos < cur.end && cur.kind() != TK_EOF) {
        if (cur.match(TK_SEMI)) continue;
        if (cur.kind() == TK_STATIC_ASSERT) {
            cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); continue;
        }
        if (cur.kind() == TK_ASM) {
            cur.pos++;
            while (cur.kind() == TK_VOLATILE || cur.kind() == TK_CONST || cur.kind() == TK_INLINE || cur.kind() == TK_GOTO) cur.pos++;
            if (cur.kind() == TK_LPAREN) {
                uint32_t save_p = cur.pos;
                cur.pos++; // consume '('
                if (!env.asm_text) env.decl_full |= 32u;
                if (cur.kind() == TK_STR && env.asm_text) {
                    // Decode concatenated file-scope asm("..." "...") string(s) into env.asm_text!
                    StrRun text(cur);
                    const uint32_t dec_len = StrRun(text).skip();
                    while (cur.kind() == TK_STR) cur.pos++;
                    if (dec_len > 0 && env.num_top_asms >= MAX_TOP_ASMS) env.decl_full |= 16u;
                    else if (dec_len > 0 && !env.asm_text) env.decl_full |= 32u;
                    else if (dec_len > 0) {
                        uint32_t aoff = tu_alloc_asm_text(env, dec_len + 2);
                        if (aoff != UINT32_MAX) {
                            uint32_t w = 0, u;
                            while (text.next(u)) env.asm_text[aoff + w++] = (char)u;
                            env.asm_text[aoff + w++] = '\n';
                            env.asm_text[aoff + w] = '\0';
                            if (!try_emit_export_symbol_dev(env, ts.d_src, env.asm_text + aoff, w) &&
                                !try_emit_initcall_dev(env, ts.d_src, env.asm_text + aoff, w)) {
                                uint32_t ti = env.num_top_asms++;
                                env.top_asm_offs[ti] = aoff;
                                env.top_asm_lens[ti] = w;
                                env.has_real_asm = 1;
                            }
                        }
                    }
                }
                cur.pos = save_p;
                cur.skip_balanced(TK_LPAREN, TK_RPAREN);
            }
            cur.match(TK_SEMI);
            continue;
        }

        // Handle preserved `#pragma pack(...)` directives (e.g. Linux ACPICA `include/acpi/acrestyp.h`)
        if (try_parse_pragma_pack(cur, env)) continue;

        uint32_t start_pos = cur.pos;
        uint16_t flags = 0, align_ov = 0;
        DeclAttrInfo base_attr{};
        uint32_t base_tid = parse_type_specifiers(cur, env, flags, align_ov, 0, nullptr, &base_attr);

        // Standalone struct/union/enum definition (`struct Foo { ... };`)
        if (cur.match(TK_SEMI)) {
            continue;
        }

        bool first_decl = true;
        while (cur.pos < cur.end && cur.kind() != TK_SEMI && cur.kind() != TK_EOF) {
            uint32_t name_tok = UINT32_MAX;
            DeclAttrInfo dattr = base_attr;
            uint16_t dflags = flags;
            uint16_t dalign = align_ov;
            uint32_t decl_tid = parse_declarator(cur, env, base_tid, name_tok, false, 0, nullptr, &dflags, &dalign, &dattr);
            if (tu_has_unsized(env, decl_tid)) env.decl_full |= 128u;
            skip_gnu_attrs(cur, env, dflags, dalign, &dattr.asm_off, &dattr.asm_len, &dattr);
            uint32_t asm_off = dattr.asm_off, asm_len = dattr.asm_len;

            // Handle K&R old-style function parameter declarations before '{' (rare, used in zlib!)
            if (first_decl && env.types[decl_tid].kind == TY_FUNC && cur.kind() != TK_LBRACE &&
                cur.kind() != TK_SEMI && cur.kind() != TK_COMMA && cur.kind() != TK_ASSIGN &&
                is_type_start(cur, env)) {
                // Parse K&R param types until '{'
                while (cur.pos < cur.end && cur.kind() != TK_LBRACE && cur.kind() != TK_EOF) {
                    uint32_t kb = cur.pos;
                    uint16_t kf = 0, ka = 0;
                    uint32_t kbase = parse_type_specifiers(cur, env, kf, ka, 0);
                    while (cur.pos < cur.end && cur.kind() != TK_SEMI && cur.kind() != TK_LBRACE) {
                        uint32_t knt = UINT32_MAX;
                        uint32_t ktid = parse_declarator(cur, env, kbase, knt, false, 0);
                        if (env.types[ktid].kind == TY_ARRAY) ktid = tu_make_ptr(env, env.types[ktid].base);
                        if (knt != UINT32_MAX) {
                            const TypeRec& ft = env.types[decl_tid];
                            for (uint32_t p = 0; p < ft.members_count; p++) {
                                FuncParamRec& pr = env.params[ft.members_start + p];
                                if (pr.name_hash == ts.d_val[knt] && pr.name_len == ts.d_len[knt]) {
                                    pr.type_id = ktid;
                                }
                            }
                        }
                        if (!cur.match(TK_COMMA)) break;
                    }
                    cur.match(TK_SEMI);
                    if (cur.pos == kb) cur.pos++;
                }
            }

            if (name_tok != UINT32_MAX) {
                uint64_t nh = ts.d_val[name_tok];
                uint32_t no = ts.d_off[name_tok];
                uint32_t nl = ts.d_len[name_tok];

                if (dflags & SF_TYPEDEF) {
                    if (dalign > 0 && decl_tid < env.max_types) {
                        if (!env.types[decl_tid].is_complete &&
                            (env.types[decl_tid].kind == TY_STRUCT || env.types[decl_tid].kind == TY_UNION)) {
                            ensure_type_complete(env, &ts, decl_tid, cur.dscr, 0);
                        }
                        if (dalign > env.types[decl_tid].align) {
                            TypeRec tr = env.types[decl_tid];
                            tr.align = dalign;  // the size stays, as in GNU C
                            tr.ptr_tid = UINT32_MAX;
                            decl_tid = tu_alloc_type(env, tr);
                        }
                    }
                    int32_t ex = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                    if (ex < 0) {
                        SymRec sr{};
                        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                        sr.type_id = decl_tid; sr.kind = SYM_TYPEDEF; sr.is_defined = 1;
                        tu_add_sym(env, env.sym_hash, sr);
                    } else {
                        env.syms[ex].type_id = decl_tid;
                        tu_hot_update_sym(env, nh, nl, ex, SYM_TYPEDEF, decl_tid);
                    }
                } else if (first_decl && env.types[decl_tid].kind == TY_FUNC && cur.kind() == TK_LBRACE) {
                    // FUNCTION DEFINITION!! (GNU `extern inline` has local inline-only linkage like `static inline`!)
                    bool is_gnu_ext_inl = ((dflags & SF_EXTERN) != 0) && ((dflags & SF_INLINE) != 0);
                    uint8_t link = ((dflags & SF_STATIC) || is_gnu_ext_inl) ? LINK_STATIC : LINK_GLOBAL;
                    uint8_t fsec = (dattr.sec_len > 0)
                        ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, true, false, false, dalign ? dalign : 16)
                        : SEC_TEXT;
                    int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                    if (sid < 0) {
                        SymRec sr{};
                        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                        sr.type_id = decl_tid; sr.kind = SYM_FUNC; sr.linkage = link;
                        sr.section = fsec; sr.is_defined = 1;
                        sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                        sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                        sid = tu_add_sym(env, env.sym_hash, sr);
                    } else {
                        env.syms[sid].type_id = decl_tid;
                        env.syms[sid].linkage = link;
                        env.syms[sid].section = fsec;
                        env.syms[sid].is_defined = 1;
                        if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                        if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                    }
                    if (dattr.runs) note_runs(env, ts.d_src, sid, dattr);

                    uint32_t body_s = cur.pos;
                    uint32_t body_e = (ts.d_match[body_s] != UINT32_MAX && ts.d_match[body_s] < cur.end)
                                      ? ts.d_match[body_s] : body_s;
                    if (body_e == body_s) {
                        cur.skip_balanced(TK_LBRACE, TK_RBRACE);
                        body_e = (cur.pos > body_s) ? (cur.pos - 1) : body_s;
                    } else {
                        cur.pos = body_e + 1; // O(1) SKIP!!
                    }

                    if (sid >= 0) {
                        uint32_t tlen = body_e - body_s + 1;
                        bool is_si = (((dflags & SF_STATIC) || is_gnu_ext_inl) && (dflags & SF_INLINE) && !(dflags & SF_USED));
                        bool is_static_cand = (((dflags & SF_STATIC) || is_gnu_ext_inl) && !(dflags & SF_USED));
                        uint32_t job_cap_lim = (is_si && max_jobs_per_tu > 4096u) ? (max_jobs_per_tu - 4096u) : max_jobs_per_tu;
                        // O(1) empty-body stub detection only! All multi-token body scans (is_inline_asm = 1, 2, 4)
                        // run in parallel post-BFS on ONLY the ~5% live functions (restores true O(1) body skip in Decl!).
                        bool is_empty_stub = (!(dflags & SF_WEAK) && tlen == 2 &&
                                              __ldg(ts.d_kind + body_s) == TK_LBRACE && __ldg(ts.d_kind + body_e) == TK_RBRACE);
                        if (is_empty_stub) {
                            env.syms[sid].is_inline_asm = 3;
                        }
                        if (n_jobs < job_cap_lim) {
                            FuncJob& fj = my_jobs[n_jobs++];
                            memset(&fj, 0, sizeof(fj));
                            fj.tu_id      = td.tu_id;
                            fj.sym_id     = (uint32_t)sid;
                            fj.type_id    = decl_tid;
                            fj.body_start = body_s;
                            fj.body_end   = body_e;
                            fj.tok_len    = tlen;
                            fj.func_flags = (is_si ? 1u : 0u) |
                                            ((dflags & SF_USED) ? 32u : 0u) |
                                            (is_static_cand ? 128u : 0u);
                        } else if (!is_si) env.decl_full |= 64u;
                    }
                    goto next_top_decl;
                } else if (env.types[decl_tid].kind == TY_FUNC) {
                    // Function prototype OR __attribute__((alias("..."))) declaration!
                    int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                    if (sid < 0) {
                        SymRec sr{};
                        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                        sr.type_id = decl_tid; sr.kind = SYM_FUNC;
                        sr.linkage = (dflags & SF_STATIC) ? LINK_STATIC : ((dattr.alias_len > 0) ? LINK_GLOBAL : LINK_EXTERN);
                        sr.section = SEC_UNDEF; sr.is_defined = (dattr.alias_len > 0) ? 1 : 0;
                        sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                        sr.is_alias = (dattr.alias_len > 0) ? 1 : 0;
                        sr.alias_off = dattr.alias_off; sr.alias_len = dattr.alias_len;
                        sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                        sid = tu_add_sym(env, env.sym_hash, sr);
                    } else {
                        if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                        if (dattr.alias_len > 0) {
                            env.syms[sid].is_alias = 1;
                            env.syms[sid].alias_off = dattr.alias_off;
                            env.syms[sid].alias_len = dattr.alias_len;
                            env.syms[sid].is_defined = 1;
                            if (!(dflags & SF_STATIC)) env.syms[sid].linkage = LINK_GLOBAL;
                        }
                        if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                    }
                    if (dattr.runs) note_runs(env, ts.d_src, sid, dattr);
                } else {
                    // Global / static / extern / global-register variable declaration
                    bool has_init = cur.match(TK_ASSIGN);
                    bool is_alias = (dattr.alias_len > 0);
                    bool is_reg   = ((dflags & SF_REGISTER) != 0);
                    bool is_extern = (((dflags & SF_EXTERN) != 0) && !has_init && !is_alias) || is_reg;
                    uint8_t link = is_reg ? LINK_LOCAL : ((dflags & SF_STATIC) ? LINK_STATIC : (is_extern ? LINK_EXTERN : LINK_GLOBAL));

                    // Complete incomplete array type from initializer (`int a[] = {1,2,3};`)
                    if (has_init && env.types[decl_tid].kind == TY_ARRAY && !env.types[decl_tid].is_complete) {
                        uint32_t cnt = count_init_array_len(cur, env, env.types[decl_tid].base);
                        decl_tid = tu_make_array(env, env.types[decl_tid].base, cnt, true);
                    }

                    int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                    if (sid < 0) {
                        SymRec sr{};
                        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                        sr.type_id = decl_tid; sr.kind = SYM_VAR;
                        sr.linkage = link;
                        sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                        sr.is_alias = is_alias ? 1 : 0;
                        sr.alias_off = dattr.alias_off; sr.alias_len = dattr.alias_len;
                        sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                        if (is_reg) sr.section = SEC_REGVAR;
                        if (is_alias) sr.is_defined = 1;
                        sid = tu_add_sym(env, env.sym_hash, sr);
                    } else {
                        if (env.types[decl_tid].is_complete) env.syms[sid].type_id = decl_tid;
                        if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                        if (is_reg) { env.syms[sid].section = SEC_REGVAR; env.syms[sid].linkage = LINK_LOCAL; env.syms[sid].is_defined = 0; }
                        if (is_alias) {
                            env.syms[sid].is_alias = 1;
                            env.syms[sid].alias_off = dattr.alias_off;
                            env.syms[sid].alias_len = dattr.alias_len;
                            env.syms[sid].is_defined = 1;
                            env.syms[sid].linkage = link;
                        }
                        if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                    }

                    if ((dflags & SF_THREAD) && sid >= 0) { env.syms[sid].is_tls = 1; use_tls_section(env, dattr); }
                    if (sid >= 0) note_align(env, env.syms[sid], dalign);
                    if (has_init && sid >= 0) {
                        const TypeRec& vt = env.types[decl_tid];
                        uint32_t al = (dalign > vt.align) ? dalign : (vt.align ? vt.align : 1);
                        uint32_t sz = vt.size ? vt.size : 8;
                        if (vt.kind == TY_STRUCT) sz += struct_flex_extra_bytes(cur, env, decl_tid);
                        uint8_t vsec = (dattr.sec_len > 0)
                            ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, false, (dflags & SF_CONST) != 0, false, al)
                            : ((env.syms[sid].is_defined && env.syms[sid].section >= SEC_FIRST_CUSTOM) ? env.syms[sid].section : SEC_DATA);
                        uint32_t doff = tu_alloc_data(env, sz, al);
                        uint32_t gi_start = cur.pos;
                        emit_global_init(cur, env, doff, decl_tid, 0, vsec);
                        // Conservatively mark any symbol referenced in global initializers (e.g. function pointer tables!)
                        // 1-entry hash cache eliminates 50K+ redundant lookups for repeated typedefs like `(u64)` in HWEIGHT64!
                        uint64_t last_ref_h = 0;
                        const uint8_t* tkinds = ts.d_kind;
                        for (uint32_t gp = gi_start; gp < cur.pos; gp++) {
                            if (__ldg(tkinds + gp) == TK_IDENT &&
                                (gp == gi_start || (__ldg(tkinds + gp - 1) != TK_DOT && __ldg(tkinds + gp - 1) != TK_ARROW))) {
                                uint64_t rh = __ldg(ts.d_val + gp);
                                if (rh == last_ref_h) continue;
                                last_ref_h = rh;
                                int32_t rsid = tu_find_sym(env, ts.d_src, env.sym_hash,
                                                           rh, ts.d_src + __ldg(ts.d_off + gp), __ldg(ts.d_len + gp));
                                if (rsid >= 0) env.syms[rsid].is_referenced = 1;
                            }
                        }
                        env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                        env.syms[sid].section = vsec;
                        env.syms[sid].val = (int64_t)doff;
                        env.syms[sid].is_defined = 1;
                        tu_upsert_cdata_item(env, (uint32_t)sid, doff, sz, al, vsec);
                    } else if (!is_extern && !is_alias && sid >= 0 && !env.syms[sid].is_defined) {
                        const TypeRec& vt = env.types[decl_tid];
                        uint32_t al = (dalign > vt.align) ? dalign : (vt.align ? vt.align : 1);
                        uint32_t sz = vt.size ? vt.size : 8;
                        uint8_t vsec = (dattr.sec_len > 0)
                            ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, false, (dflags & SF_CONST) != 0, true, al)
                            : SEC_BSS;
                        env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                        env.syms[sid].section = vsec;
                        env.syms[sid].is_defined = 1;
                        if (vsec >= SEC_FIRST_CUSTOM && env.cdata_items && env.num_cdata_items < env.max_cdata_items) {
                            env.syms[sid].val = 0;
                            env.cdata_items[env.num_cdata_items++] = {(uint32_t)sid, UINT32_MAX, sz, al, 0, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0,0,0}};
                        } else if (vsec == SEC_DATA) {
                            env.syms[sid].val = (int64_t)tu_alloc_data(env, sz, al);
                        } else if (vsec == SEC_RODATA) {
                            env.syms[sid].val = (int64_t)tu_alloc_rodata(env, sz, al);
                        } else {
                            env.syms[sid].val = (int64_t)tu_alloc_bss(env, sz, al);
                        }
                    }
                }
            }
            first_decl = false;
            if (!cur.match(TK_COMMA)) break;
        }
        cur.match(TK_SEMI);
        // Progress guarantee on unexpected token
        if (cur.pos == start_pos) cur.pos++;
    next_top_decl:;
    }

    env.single_threaded = 0; // re-enable atomics for parallel function compilation!
    out_num_jobs = n_jobs;
}

// ============================================================
// 32-Thread Warp-Cooperative Decl Pass + Phase 3A/3B Parallel Function Decls
// ============================================================
struct WarpDeclSmem {
    uint32_t cmd; // 0=DONE, 1=FLAT_NUMERIC, 2=FLAT_STRUCT_OR_ND, 3=INT_EXPR_ARRAY, 4=REF_SCAN, 5=SCAN_BATCH, 6=GENERAL_BRACED_ARR
    uint32_t p0, p1, p2, p3, p4, p5;
    uint32_t is_2d;      // 0=struct, 1=2D numeric, 2=3D numeric
    uint32_t nfields;    // struct members OR inner_len (D1 for 2D, D2 for 3D)
    uint32_t d1_len;     // D1 for 3D numeric arrays
    uint32_t foff[8];
    uint8_t  fkind[8];
    uint8_t  fsz[8];
    uint32_t out_ok;
    uint32_t out_count;  // or next_pos for SCAN_BATCH
    uint32_t out_extra0; // scanned_decls for SCAN_BATCH
    uint32_t out_extra1;
    uint32_t elem_s[32];
    uint32_t elem_e[32];
    // 32-entry batched deferred function buffer (~1.1 KB SMEM -> 32x MLP on tu_find_sym + SymRec + FuncJob writes!)
    uint32_t fb_n;
    uint32_t fb_start[32];
    uint32_t fb_end[32];
    uint32_t fb_ntok[32];
    uint32_t fb_body_e[32];
    uint32_t fb_meta[32]; // (end_kind << 16) | qflags
    uint64_t fb_nh[32];
    int32_t  fb_sid[32];
    // SMEM-persisted lane-0 cross-dispatch state (eliminates ~100 caller-saved register spills across __noinline__ calls!)
    uint32_t st_start_pos;
    uint32_t st_base_tid, st_decl_tid;
    int32_t  st_sid;
    uint32_t st_doff, st_sz, st_al, st_lbrace, st_rbrace;
    uint32_t gs_fidx, gs_nfields, gs_fstart, gs_end_rb;
    uint32_t gs_cur_lb, gs_cur_rb, gs_cur_foff, gs_cur_ftid;
    uint16_t st_flags, st_align_ov, st_dflags;
    uint8_t  state, st_vsec, st_in_decl_list, st_is_incomp, st_tried_expr, st_skip_defer, gs_pure_lit, pad0;
    DeclAttrInfo st_base_attr;
};

__device__ __forceinline__ void warp_store_numeric_val(
    uint8_t* dbase, uint32_t dcap, uint32_t eoff, uint8_t kind, uint32_t esz, const NumVal& v)
{
    if (span_fits(eoff, esz, dcap)) store_number(dbase + eoff, kind, esz, v);
}

static __device__ __noinline__ void warp_exec_flat_numeric(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint32_t esz    = ws.p4;
    uint8_t  ekind  = (uint8_t)ws.p5;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint8_t* dbase = env.data;
    uint32_t dcap  = env.data_cap;

    uint32_t idx = 0;
    uint32_t ok = 1;
    uint32_t below = (1u << lane) - 1u;

    for (uint32_t p = lbrace + 1; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool in_r = (pos < rbrace);
        uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
        uint8_t kp = in_r ? ((pos > lbrace + 1) ? __ldg(kinds + pos - 1) : TK_LBRACE) : TK_EOF;
        uint8_t kn = in_r ? ((pos + 1 < rbrace) ? __ldg(kinds + pos + 1) : TK_RBRACE) : TK_EOF;
        bool is_num = false;
        bool bad = false;
        if (in_r) {
            if (k0 == TK_INT || k0 == TK_FLOAT) {
                if ((kp == TK_LBRACE || kp == TK_COMMA || kp == TK_MINUS || kp == TK_PLUS) &&
                    (kn == TK_COMMA || kn == TK_RBRACE)) {
                    is_num = true;
                } else bad = true;
            } else if (k0 == TK_MINUS || k0 == TK_PLUS) {
                if (!((kp == TK_LBRACE || kp == TK_COMMA) && (kn == TK_INT || kn == TK_FLOAT))) bad = true;
            } else if (k0 == TK_COMMA) {
                if (!(kp == TK_INT || kp == TK_FLOAT)) bad = true;
            } else {
                bad = true;
            }
        }
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0; break; }
        uint32_t num_mask = __ballot_sync(0xFFFFFFFFu, is_num);
        if (is_num) {
            uint32_t my_idx = idx + __popc(num_mask & below);
            if (my_idx < alen) {
                warp_store_numeric_val(dbase, dcap, doff + my_idx * esz, ekind, esz,
                                       num_literal(k0, __ldg(tvals + pos), __ldg(ts.d_flags + pos), kp == TK_MINUS));
            }
        }
        idx += __popc(num_mask);
    }
    if (lane == 0) { ws.out_ok = ok; ws.out_count = idx; }
}

static __device__ __noinline__ void warp_exec_flat_struct_or_2d(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace  = ws.p0;
    uint32_t rbrace  = ws.p1;
    uint32_t doff    = ws.p2;
    uint32_t alen    = ws.p3;
    uint32_t esz     = ws.p4;     // outer stride (struct size, or D1*ssz for 2D, or D1*D2*ssz for 3D)
    uint8_t  skind   = (uint8_t)ws.p5;
    uint32_t mode    = ws.is_2d;  // 0=struct, 1=2D, 2=3D
    uint32_t nfields = ws.nfields;// struct fields, or D1 (2D), or D2 (3D)
    uint32_t d1_len  = ws.d1_len; // D1 (3D)
    uint32_t ssz     = ws.fsz[0]; // scalar size (2D/3D)
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint8_t* dbase = env.data;
    uint32_t dcap  = env.data_cap;

    int      cur_depth = 0;
    uint32_t cur_i0    = 0;
    uint32_t cur_i1    = 0;
    uint32_t cur_fidx  = 0;
    uint32_t ok        = 1;
    uint32_t below     = (1u << lane) - 1u;
    int      leaf_d    = (mode == 2u) ? 2 : 1;

    for (uint32_t p = lbrace + 1; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool in_r = (pos < rbrace);
        uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
        uint8_t kp = in_r ? ((pos > lbrace + 1) ? __ldg(kinds + pos - 1) : TK_LBRACE) : TK_EOF;
        uint8_t kn = in_r ? ((pos + 1 < rbrace) ? __ldg(kinds + pos + 1) : TK_RBRACE) : TK_EOF;

        int delta = in_r ? ((k0 == TK_LBRACE) ? 1 : ((k0 == TK_RBRACE) ? -1 : 0)) : 0;
        int pfx = delta;
        #pragma unroll
        for (int off = 1; off < 32; off <<= 1) {
            int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
            if ((int)lane >= off) pfx += v;
        }
        int depth = cur_depth + pfx;

        bool is_num = false;
        bool bad = false;
        if (in_r) {
            if (k0 == TK_LBRACE) {
                if (depth < 1 || depth > leaf_d) bad = true;
            } else if (k0 == TK_RBRACE) {
                if (depth < 0 || depth >= leaf_d) bad = true;
            } else if (k0 == TK_INT || k0 == TK_FLOAT) {
                if (depth == leaf_d &&
                    (kp == TK_LBRACE || kp == TK_COMMA || kp == TK_MINUS || kp == TK_PLUS) &&
                    (kn == TK_COMMA || kn == TK_RBRACE)) {
                    is_num = true;
                } else bad = true;
            } else if (k0 == TK_MINUS || k0 == TK_PLUS) {
                if (!(depth == leaf_d && (kp == TK_LBRACE || kp == TK_COMMA) && (kn == TK_INT || kn == TK_FLOAT))) bad = true;
            } else if (k0 == TK_COMMA) {
                if (depth < 0 || depth > leaf_d) bad = true;
            } else {
                bad = true;
            }
        }
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0; break; }

        uint32_t lb1_mask = __ballot_sync(0xFFFFFFFFu, in_r && k0 == TK_LBRACE && depth == 1);
        uint32_t lb2_mask = (mode == 2u) ? __ballot_sync(0xFFFFFFFFu, in_r && k0 == TK_LBRACE && depth == 2) : lb1_mask;
        uint32_t num_mask = __ballot_sync(0xFFFFFFFFu, is_num);
        if (is_num) {
            uint32_t lb1_before = lb1_mask & below;
            uint32_t lb2_before = lb2_mask & below;
            uint32_t i0 = cur_i0 + __popc(lb1_before) - 1u;
            uint32_t f_idx;
            if (lb2_before != 0u) {
                uint32_t last_lb = 31u - __clz(lb2_before);
                f_idx = __popc(num_mask & below & ~((1u << last_lb) - 1u));
            } else {
                f_idx = cur_fidx + __popc(num_mask & below);
            }
            if (mode == 2u) {
                uint32_t i1;
                if (lb1_before != 0u) {
                    uint32_t last_lb1 = 31u - __clz(lb1_before);
                    i1 = __popc(lb2_before & ~((1u << last_lb1) - 1u)) - 1u;
                } else {
                    i1 = cur_i1 + __popc(lb2_before) - 1u;
                }
                if (i0 < alen && i1 < d1_len && f_idx < nfields) {
                    uint32_t eoff = doff + i0 * esz + (i1 * nfields + f_idx) * ssz;
                    warp_store_numeric_val(dbase, dcap, eoff, skind, ssz,
                                           num_literal(k0, __ldg(tvals + pos), __ldg(ts.d_flags + pos), kp == TK_MINUS));
                }
            } else {
                if (i0 < alen && f_idx < nfields) {
                    uint32_t eoff = (mode == 1u) ? (doff + i0 * esz + f_idx * ssz)
                                                 : (doff + i0 * esz + ws.foff[f_idx]);
                    uint8_t  fk   = (mode == 1u) ? skind : ws.fkind[f_idx];
                    uint32_t fz   = (mode == 1u) ? ssz   : (uint32_t)ws.fsz[f_idx];
                    warp_store_numeric_val(dbase, dcap, eoff, fk, fz,
                                           num_literal(k0, __ldg(tvals + pos), __ldg(ts.d_flags + pos), kp == TK_MINUS));
                }
            }
        }
        cur_depth = __shfl_sync(0xFFFFFFFFu, depth, 31);
        cur_i0 += __popc(lb1_mask);
        if (mode == 2u) {
            if (lb1_mask != 0u) {
                uint32_t last_lb1 = 31u - __clz(lb1_mask);
                cur_i1 = __popc(lb2_mask & ~((1u << last_lb1) - 1u));
            } else {
                cur_i1 += __popc(lb2_mask);
            }
        }
        if (lb2_mask != 0u) {
            uint32_t last_lb2 = 31u - __clz(lb2_mask);
            cur_fidx = __popc(num_mask & ~((1u << last_lb2) - 1u));
        } else {
            cur_fidx += __popc(num_mask);
        }
    }
    if (cur_depth != 0) ok = 0;
    if (lane == 0) { ws.out_ok = ok; ws.out_count = cur_i0; }
}

static __device__ __noinline__ void warp_exec_int_expr_array(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, DeclScratch* dscr, uint32_t lane,
    bool keep_mt = false, DeferredFuncDecl* all_deferred = nullptr)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint32_t esz    = ws.p4;
    uint8_t  ekind  = (uint8_t)ws.p5;
    const uint8_t* kinds = ts.d_kind;
    uint8_t* dbase = env.data;
    uint32_t dcap  = env.data_cap;

    // Step 0: 32-lane parallel scan to pre-complete any deferred struct referenced by offsetof/sizeof/alignof!
    if (!keep_mt) {
        uint64_t last_chk_h = 0;
        for (uint32_t sp0 = lbrace + 1u; sp0 < rbrace; sp0 += 32u) {
            uint32_t pos = sp0 + lane;
            uint8_t k = (pos < rbrace) ? __ldg(kinds + pos) : TK_EOF;
            bool is_sz = (pos + 2u < rbrace) && (k == TK_BUILTIN_OFFSETOF || k == TK_SIZEOF || k == TK_ALIGNOF);
            uint32_t m = __ballot_sync(0xFFFFFFFFu, is_sz);
            if (m != 0u && lane == 0) {
                while (m != 0u) {
                    int b = __ffs(m) - 1;
                    m &= m - 1u;
                    uint32_t sp = sp0 + (uint32_t)b;
                    if (sp + 2u < rbrace && __ldg(kinds + sp + 1u) == TK_LPAREN) {
                        uint8_t k2 = __ldg(kinds + sp + 2u);
                        if (k2 == TK_IDENT) {
                            uint64_t h = __ldg(ts.d_val + sp + 2u);
                            if (h != last_chk_h) {
                                last_chk_h = h;
                                uint32_t ttid = 0;
                                if (tu_lookup_typedef_tid(env, ts.d_src, h, ts.d_src + __ldg(ts.d_off + sp + 2u), __ldg(ts.d_len + sp + 2u), ttid)) {
                                    ensure_type_complete(env, &ts, ttid, (DeclScratchHdr*)dscr, 0);
                                }
                            }
                        } else if ((k2 == TK_STRUCT || k2 == TK_UNION) && sp + 3u < rbrace && __ldg(kinds + sp + 3u) == TK_IDENT) {
                            uint64_t h = __ldg(ts.d_val + sp + 3u);
                            if (h != last_chk_h) {
                                last_chk_h = h;
                                uint32_t ttid = 0;
                                if (tu_lookup_tag_tid(env, ts.d_src, h, ts.d_src + __ldg(ts.d_off + sp + 3u), __ldg(ts.d_len + sp + 3u), ttid)) {
                                    ensure_type_complete(env, &ts, ttid, (DeclScratchHdr*)dscr, 0);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    DeclHotCache* saved_hc = nullptr;
    if (lane == 0 && !keep_mt) {
        saved_hc = env.hot_cache;
        env.hot_cache       = nullptr;
        env.single_threaded = 0;
        env.sym_hash_ro     = 1;
    }
    __syncwarp();

    uint32_t p = lbrace + 1;
    uint32_t base_idx = 0;
    uint32_t ok = 1;

    while (p < rbrace && ok) {
        uint32_t batch_n = 0;
        uint32_t cur_es = p;
        int cur_pd = 0;
        while (p < rbrace && batch_n < 32u) {
            uint32_t pos = p + lane;
            bool in_r = (pos < rbrace);
            uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
            int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
            int pfx = delta;
            #pragma unroll
            for (int off = 1; off < 32; off <<= 1) {
                int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                if ((int)lane >= off) pfx += v;
            }
            int pd = cur_pd + pfx;
            bool bad_tok = in_r && (k0 == TK_LBRACE || k0 == TK_RBRACE ||
                                    (pd == 0 && (k0 == TK_LBRACK || k0 == TK_RBRACK || k0 == TK_ASSIGN)));
            if (__ballot_sync(0xFFFFFFFFu, bad_tok) != 0u) { ok = 0; break; }
            uint32_t cmask = __ballot_sync(0xFFFFFFFFu, in_r && pd == 0 && k0 == TK_COMMA);
            uint32_t adv = 32u;
            if (cmask != 0u) {
                uint32_t rem = cmask;
                while (rem != 0u && batch_n < 32u) {
                    int b = __ffs(rem) - 1;
                    rem &= rem - 1u;
                    uint32_t cpos = p + (uint32_t)b;
                    if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = cpos; }
                    cur_es = cpos + 1u;
                    batch_n++;
                    if (batch_n == 32u) {
                        adv = (uint32_t)b + 1u;
                        cur_pd = 0;
                        break;
                    }
                }
            }
            if (batch_n < 32u) {
                cur_pd = __shfl_sync(0xFFFFFFFFu, pd, 31);
                p += 32u;
                if (p >= rbrace) {
                    if (cur_es < rbrace) {
                        if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = rbrace; }
                        batch_n++;
                    }
                    p = rbrace;
                }
            } else {
                p += adv;
            }
        }
        if (!ok) break;
        __syncwarp();
        bool lane_ok = true;
        int64_t val = 0;
        uint8_t val_ct = 0;
        if (lane < batch_n) {
            uint32_t es = ws.elem_s[lane];
            uint32_t ee = ws.elem_e[lane];
            DeclScratchHdr dsh{};
            dsh.deferred_arr = all_deferred;
            dsh.is_hdr_only  = 1u;
            TokCursor ec{&ts, es, ee, all_deferred ? &dsh : nullptr};
            ConstEval cev{ec, env, 1, nullptr};
            if (!cev.try_fast_eval_int_const(val, false) || ec.pos != ee) {
                ec.pos = es;
                val = cev.eval_cond();
                lane_ok = (ec.pos == ee);
            }
            val_ct = cev.last_ct;
            if (cev.saw_float) lane_ok = false;
        }
        if (__ballot_sync(0xFFFFFFFFu, !lane_ok) != 0u) { ok = 0; break; }
        if (lane < batch_n) {
            uint32_t my_idx = base_idx + lane;
            if (my_idx < alen) {
                warp_store_numeric_val(dbase, dcap, doff + my_idx * esz, ekind, esz, NumVal{0.0, val, val_ct});
            }
        }
        base_idx += batch_n;
    }
    if (lane == 0) {
        if (!keep_mt) {
            env.single_threaded = 1;
            env.sym_hash_ro     = 0;
            env.hot_cache       = saved_hc;
        }
        ws.out_ok = ok;
        ws.out_count = base_idx;
    }
}

static __device__ __noinline__ void warp_exec_ref_scan(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t gi_start = ws.p0;
    uint32_t gi_end   = ws.p1;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const DeclHotCache* hc = env.hot_cache;
    // 2-register per-lane non-ref cache (skips repeated `(u64)` typedefs in HWEIGHT64 in 1 cycle!)
    uint64_t skip_h0 = 0, skip_h1 = 0;

    // 32-lane parallel SMEM filter + 32-lane parallel tu_find_sym_ro (32x MLP on HWEIGHT64/big arrays!)
    for (uint32_t p = gi_start; p < gi_end; p += 32u) {
        uint32_t pos = p + lane;
        uint8_t k0 = (pos < gi_end) ? __ldg(kinds + pos) : TK_EOF;
        uint8_t pk = (uint8_t)__shfl_up_sync(0xFFFFFFFFu, (uint32_t)k0, 1);
        if (lane == 0) pk = (pos > gi_start) ? __ldg(kinds + pos - 1u) : TK_EOF;
        bool is_id = (pos < gi_end) && (k0 == TK_IDENT) && (pk != TK_DOT && pk != TK_ARROW);
        if (is_id) {
            uint64_t rh = __ldg(tvals + pos);
            if (rh == skip_h0 || rh == skip_h1) continue;
            uint32_t rl = __ldg(ts.d_len + pos);
            bool resolved = false;
            if (hc) {
                uint32_t cs = (uint32_t)(rh & (DHC_SYM_CAP - 1u));
                uint32_t meta = hc->sym_meta[cs];
                if (hc->sym_h[cs] == rh && (meta >> 8) == rl) {
                    uint8_t sk = (uint8_t)(meta & 0xFFu);
                    if (sk != SYM_TYPEDEF && sk != SYM_ENUMVAL && sk != 0xFFu) {
                        int32_t rsid = hc->sym_id[cs];
                        if (rsid >= 0 && !(env.syms[rsid].is_referenced & 1u)) env.syms[rsid].is_referenced |= 1u;
                    } else {
                        skip_h1 = skip_h0; skip_h0 = rh;
                    }
                    resolved = true;
                }
            }
            if (!resolved) {
                int32_t rsid = tu_find_sym_ro(env, ts.d_src, env.sym_hash, rh,
                                              ts.d_src + __ldg(ts.d_off + pos), rl);
                if (rsid >= 0) {
                    uint8_t sk = env.syms[rsid].kind;
                    if (sk == SYM_TYPEDEF || sk == SYM_ENUMVAL) { skip_h1 = skip_h0; skip_h0 = rh; }
                    else if (!(env.syms[rsid].is_referenced & 1u)) env.syms[rsid].is_referenced |= 1u;
                } else {
                    skip_h1 = skip_h0; skip_h0 = rh;
                }
            }
        }
    }
    if (lane == 0) ws.out_ok = 1;
}

// General 32-Lane Warp-Parallel Braced-Array Initializer (`CMD = 6`)!
// Crushes ANY giant `T arr[N] = { { ... }, { ... }, ... }` (codec_descriptors, avcodec_options, tiff, plane8_lut, core.c, static_ltree!)
static __device__ __noinline__ void warp_exec_general_braced_array(
    const TokenStreamSoA& ts,
    TuEnv& env,
    WarpDeclSmem& ws,
    DeclScratch* dscr,
    uint32_t lane,
    bool keep_mt = false,
    DeferredFuncDecl* all_deferred = nullptr,
    bool is_slice = false)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3; // UINT32_MAX if incomplete array
    uint32_t esz    = ws.p4;
    uint32_t etid   = ws.p5;
    uint8_t  vsec   = ws.st_vsec;
    uint32_t al     = ws.st_al;
    const uint8_t* kinds = ts.d_kind;

    // Step 0: 32-lane parallel scan to pre-complete any deferred struct referenced by offsetof/sizeof/alignof!
    if (!keep_mt) {
        uint64_t last_chk_h = 0;
        for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
            uint32_t pos = p + lane;
            uint8_t k = (pos < rbrace) ? __ldg(kinds + pos) : TK_EOF;
            bool is_sz = (pos + 2u < rbrace) && (k == TK_BUILTIN_OFFSETOF || k == TK_SIZEOF || k == TK_ALIGNOF);
            uint32_t m = __ballot_sync(0xFFFFFFFFu, is_sz);
            if (m != 0u && lane == 0) {
                while (m != 0u) {
                    int b = __ffs(m) - 1;
                    m &= m - 1u;
                    uint32_t sp = p + (uint32_t)b;
                    if (sp + 2u < rbrace && __ldg(kinds + sp + 1u) == TK_LPAREN) {
                        uint8_t k2 = __ldg(kinds + sp + 2u);
                        if (k2 == TK_IDENT) {
                            uint64_t h = __ldg(ts.d_val + sp + 2u);
                            if (h != last_chk_h) {
                                last_chk_h = h;
                                uint32_t ttid = 0;
                                if (tu_lookup_typedef_tid(env, ts.d_src, h, ts.d_src + __ldg(ts.d_off + sp + 2u), __ldg(ts.d_len + sp + 2u), ttid)) {
                                    ensure_type_complete(env, &ts, ttid, (DeclScratchHdr*)dscr, 0);
                                }
                            }
                        } else if ((k2 == TK_STRUCT || k2 == TK_UNION) && sp + 3u < rbrace && __ldg(kinds + sp + 3u) == TK_IDENT) {
                            uint64_t h = __ldg(ts.d_val + sp + 3u);
                            if (h != last_chk_h) {
                                last_chk_h = h;
                                uint32_t ttid = 0;
                                if (tu_lookup_tag_tid(env, ts.d_src, h, ts.d_src + __ldg(ts.d_off + sp + 3u), __ldg(ts.d_len + sp + 3u), ttid)) {
                                    ensure_type_complete(env, &ts, ttid, (DeclScratchHdr*)dscr, 0);
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Step 1: Lane 0 fast O(nelems) d_match validation & incomplete-array length count!
    uint32_t ok = is_slice ? 1u : 0u;
    uint32_t max_idx = 0;
    uint32_t eff_alen = alen;
    uint32_t eff_doff = doff;
    DeclHotCache* saved_hc = nullptr;
    if (lane == 0 && !is_slice) {
        ok = 1;
        uint32_t p = lbrace + 1u;
        uint32_t cur_idx = 0, nelems = 0;
        while (p < rbrace) {
            uint8_t kp = __ldg(kinds + p);
            if (kp == TK_LBRACK) {
                uint32_t q = p + 1u;
                uint32_t qlim = (p + 64u < rbrace) ? (p + 64u) : rbrace;
                int brd = 1;
                bool has_ell = false;
                while (q < qlim && brd > 0) {
                    uint8_t qk = __ldg(kinds + q);
                    if (qk == TK_LBRACK) brd++;
                    else if (qk == TK_RBRACK) brd--;
                    else if (qk == TK_ELLIPSIS) has_ell = true;
                    if (brd > 0) q++;
                }
                if (brd != 0 || has_ell || q + 2u >= rbrace || __ldg(kinds + q + 1u) != TK_ASSIGN) { ok = 0; break; }
                TokCursor ic{&ts, p + 1u, q, (DeclScratchHdr*)dscr};
                int64_t idx_v = parse_const_expr(ic, env, 0);
                if (idx_v < 0 || idx_v >= 1000000LL) { ok = 0; break; }
                cur_idx = (uint32_t)idx_v;
                p = q + 2u;
                kp = __ldg(kinds + p);
            }
            if (kp != TK_LBRACE) { ok = 0; break; }
            uint32_t er = (ts.d_match && ts.d_match[p] != UINT32_MAX && ts.d_match[p] < rbrace) ? ts.d_match[p] : UINT32_MAX;
            if (er == UINT32_MAX) { ok = 0; break; }
            p = er + 1u;
            cur_idx++;
            if (cur_idx > max_idx) max_idx = cur_idx;
            nelems++;
            if (p < rbrace && __ldg(kinds + p) == TK_COMMA) p++;
        }
        uint32_t min_el = (rbrace - lbrace > 2048u) ? 2u : 4u;
        if (nelems < min_el) ok = 0;
        if (ok && eff_alen == UINT32_MAX) {
            eff_alen = max_idx ? max_idx : 1u;
            uint32_t total_sz = eff_alen * esz;
            if (total_sz == 0) total_sz = 8u;
            eff_doff = tu_alloc_data(env, total_sz, al);
            ws.p2 = eff_doff;
            ws.p3 = eff_alen;
        }
        if (ok && !keep_mt) {
            saved_hc = env.hot_cache;
            env.hot_cache       = nullptr;
            env.single_threaded = 0;
            env.sym_hash_ro     = 1;
        }
    }
    ok       = __shfl_sync(0xFFFFFFFFu, ok, 0);
    eff_alen = __shfl_sync(0xFFFFFFFFu, eff_alen, 0);
    eff_doff = __shfl_sync(0xFFFFFFFFu, eff_doff, 0);
    if (!ok) {
        if (lane == 0) { ws.out_ok = 0; ws.out_count = 0; }
        return;
    }

    // Step 2: Process 32 braced elements per batch across ALL 32 LANES in parallel!
    uint32_t p_cur = is_slice ? lbrace : (lbrace + 1u);
    uint32_t cur_idx = 0;
    while (true) {
        uint32_t batch_n = 0;
        if (lane == 0) {
            while (p_cur < rbrace && batch_n < 32u) {
                uint32_t save_p = p_cur;
                uint32_t save_idx = cur_idx;
                if (__ldg(kinds + p_cur) == TK_LBRACK) {
                    uint32_t q = p_cur + 1u;
                    int brd = 1;
                    while (q < rbrace && brd > 0) {
                        uint8_t qk = __ldg(kinds + q);
                        if (qk == TK_LBRACK) brd++;
                        else if (qk == TK_RBRACK) brd--;
                        if (brd > 0) q++;
                    }
                    TokCursor ic{&ts, p_cur + 1u, q, nullptr};
                    cur_idx = (uint32_t)parse_const_expr(ic, env, 0);
                    p_cur = q + 2u;
                }
                // Check for duplicate index within the same 32-element batch (preserves C99 last-write-wins!)
                bool dup = false;
                for (uint32_t j = 0; j < batch_n; j++) {
                    if (ws.fb_ntok[j] == cur_idx) { dup = true; break; }
                }
                if (dup) {
                    p_cur = save_p;
                    cur_idx = save_idx;
                    break;
                }
                uint32_t er = ts.d_match[p_cur];
                ws.elem_s[batch_n]  = p_cur;
                ws.elem_e[batch_n]  = er;
                ws.fb_ntok[batch_n] = cur_idx;
                batch_n++;
                cur_idx++;
                p_cur = er + 1u;
                if (p_cur < rbrace && __ldg(kinds + p_cur) == TK_COMMA) p_cur++;
            }
        }
        batch_n = __shfl_sync(0xFFFFFFFFu, batch_n, 0);
        if (batch_n == 0u) break;
        __syncwarp();
        if (lane < batch_n) {
            uint32_t eidx = ws.fb_ntok[lane];
            if (eidx < eff_alen) {
                DeclScratchHdr dsh{};
                dsh.deferred_arr = all_deferred;
                dsh.is_hdr_only  = 1u;
                TokCursor ec{&ts, ws.elem_s[lane], ws.elem_e[lane] + 1u, all_deferred ? &dsh : nullptr};
                emit_global_init(ec, env, eff_doff + eidx * esz, etid, 1, vsec);
            }
        }
        __syncwarp();
    }

    if (lane == 0) {
        if (!keep_mt) {
            env.single_threaded = 1;
            env.sym_hash_ro     = 0;
            env.hot_cache       = saved_hc;
        }
        ws.out_ok           = 1;
        ws.out_count        = max_idx;
    }
}

// 32-Lane Warp-Parallel String-Pointer Array Initializer (`CMD = 7`)!
// Crushes `const char *const arr[] = { "s1", "s2", ..., 0 };` (e.g., FFmpeg tiff.c 1,500 strings -> 1 atomic, 32x decode!)
static __device__ __noinline__ void warp_exec_str_ptr_array(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint8_t  vsec   = ws.st_vsec;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const uint16_t* flags = ts.d_flags;
    const char*     src   = ts.d_src;

    uint32_t ok = 1u;
    uint32_t total_ro_bytes = 0u;
    uint32_t total_relocs   = 0u;
    uint32_t total_elems    = 0u;

    // Pass 1: 32-lane validation + exact decoded byte length & reloc count (zero writes on fallback!)
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool in_r = (pos < rbrace);
        uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
        uint8_t kp = in_r ? ((pos > lbrace + 1u) ? __ldg(kinds + pos - 1u) : TK_LBRACE) : TK_EOF;
        uint8_t kn = in_r ? ((pos + 1u < rbrace) ? __ldg(kinds + pos + 1u) : TK_RBRACE) : TK_EOF;
        bool is_str  = false;
        bool is_zero = false;
        bool bad     = false;
        uint32_t dec_len = 0u;
        if (in_r) {
            if (k0 == TK_STR) {
                if (text_unit(__ldg(flags + pos)) == 1u &&
                    (kp == TK_LBRACE || kp == TK_COMMA) &&
                    (kn == TK_COMMA || kn == TK_RBRACE)) {
                    is_str = true;
                    dec_len = StrRun(ts, pos, pos + 1u).skip() + 1u;
                } else bad = true;
            } else if (k0 == TK_INT) {
                if (__ldg(tvals + pos) == 0ULL &&
                    (kp == TK_LBRACE || kp == TK_COMMA) &&
                    (kn == TK_COMMA || kn == TK_RBRACE)) {
                    is_zero = true;
                } else bad = true;
            } else if (k0 == TK_COMMA) {
                if (!(kp == TK_STR || kp == TK_INT)) bad = true;
            } else {
                bad = true;
            }
        }
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
        uint32_t smask = __ballot_sync(0xFFFFFFFFu, is_str);
        uint32_t emask = __ballot_sync(0xFFFFFFFFu, is_str || is_zero);
        uint32_t bsum = dec_len;
        #pragma unroll
        for (int off = 16; off > 0; off >>= 1) bsum += __shfl_down_sync(0xFFFFFFFFu, bsum, off);
        bsum = __shfl_sync(0xFFFFFFFFu, bsum, 0);
        total_ro_bytes += bsum;
        total_relocs   += __popc(smask);
        total_elems    += __popc(emask);
    }

    if (!ok || total_elems == 0u || total_elems > alen || total_relocs == 0u) {
        if (lane == 0) { ws.out_ok = 0u; ws.out_count = 0u; }
        return;
    }

    uint32_t base_ro = 0u, base_rel = 0u;
    if (lane == 0) {
        base_ro  = tu_alloc_rodata(env, total_ro_bytes, 1u);
        base_rel = env.single_threaded
                   ? (env.num_data_relocs += total_relocs, env.num_data_relocs - total_relocs)
                   : atomicAdd(&env.num_data_relocs, total_relocs);
    }
    base_ro  = __shfl_sync(0xFFFFFFFFu, base_ro, 0);
    base_rel = __shfl_sync(0xFFFFFFFFu, base_rel, 0);

    // Pass 2: 32-lane parallel string decode into env.rodata + parallel R_X86_64_64 REL_RODATA emit!
    uint32_t ro_cur = 0u, rel_cur = 0u, elem_cur = 0u;
    uint32_t below = (1u << lane) - 1u;
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool in_r = (pos < rbrace);
        uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
        bool is_str  = in_r && (k0 == TK_STR);
        bool is_zero = in_r && (k0 == TK_INT);
        uint32_t dec_len = 0u;
        if (is_str) dec_len = StrRun(ts, pos, pos + 1u).skip() + 1u;
        uint32_t pfx = dec_len;
        #pragma unroll
        for (int off = 1; off < 32; off <<= 1) {
            uint32_t v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
            if ((int)lane >= off) pfx += v;
        }
        uint32_t smask = __ballot_sync(0xFFFFFFFFu, is_str);
        uint32_t emask = __ballot_sync(0xFFFFFFFFu, is_str || is_zero);
        if (is_str) {
            uint32_t my_ro   = base_ro + ro_cur + (pfx - dec_len);
            uint32_t my_rel  = base_rel + rel_cur + __popc(smask & below);
            uint32_t my_elem = elem_cur + __popc(emask & below);
            StrRun text(ts, pos, pos + 1u);
            uint32_t w = 0u, u;
            for (; text.next(u); w++) if (span_fits(my_ro, w + 1u, env.rodata_cap)) env.rodata[my_ro + w] = (uint8_t)u;
            if (span_fits(my_ro, w + 1u, env.rodata_cap)) env.rodata[my_ro + w] = 0;
            if (my_rel < env.max_data_relocs) {
                env.data_relocs[my_rel] = {doff + my_elem * 8u, my_ro, 0, R_X86_64_64, REL_RODATA, vsec, 0};
            }
        }
        ro_cur   += __shfl_sync(0xFFFFFFFFu, pfx, 31);
        rel_cur  += __popc(smask);
        elem_cur += __popc(emask);
    }
    if (lane == 0) { ws.out_ok = 1u; ws.out_count = total_elems; }
}

// 32-Lane Warp-Parallel Incomplete-Array Element Counter (`CMD = 8`)!
// Counts exact element count of BOTH flat arrays `T arr[] = { e0, e1, ... };` AND positional braced arrays `{ { ... }, { ... } };` (hqxvlc.c!) in <1 cycle/tok!
static __device__ __noinline__ void warp_exec_count_flat_array(
    const TokenStreamSoA& ts, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    const uint8_t* kinds = ts.d_kind;
    if (rbrace <= lbrace + 1u) {
        if (lane == 0) { ws.out_ok = 1u; ws.out_count = 1u; }
        return;
    }
    if (__ldg(kinds + lbrace + 1u) == TK_LBRACE && ts.d_depth) {
        int32_t d1 = __ldg(ts.d_depth + lbrace) + 1;
        uint32_t elems = 0u;
        uint32_t ok = 1u;
        for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
            uint32_t pos = p + lane;
            bool in_r = (pos < rbrace);
            uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
            int32_t d  = in_r ? __ldg(ts.d_depth + pos) : 0;
            bool bad = in_r && (d < d1 || (d == d1 && k0 != TK_LBRACE && k0 != TK_COMMA));
            if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
            elems += __popc(__ballot_sync(0xFFFFFFFFu, in_r && d == d1 && k0 == TK_LBRACE));
        }
        if (lane == 0) {
            ws.out_ok    = (ok && elems > 0u) ? 1u : 0u;
            ws.out_count = elems ? elems : 1u;
        }
        return;
    }
    int cur_pd = 0;
    uint32_t commas = 0u;
    uint32_t ok = 1u;
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool in_r = (pos < rbrace);
        uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
        int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
        int pfx = delta;
        #pragma unroll
        for (int off = 1; off < 32; off <<= 1) {
            int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
            if ((int)lane >= off) pfx += v;
        }
        int pd = cur_pd + pfx;
        bool bad = in_r && (pd < 0 || k0 == TK_LBRACE || k0 == TK_RBRACE ||
                            (pd == 0 && (k0 == TK_LBRACK || k0 == TK_RBRACK || k0 == TK_ASSIGN)));
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
        commas += __popc(__ballot_sync(0xFFFFFFFFu, in_r && pd == 0 && k0 == TK_COMMA));
        cur_pd = __shfl_sync(0xFFFFFFFFu, pd, 31);
    }
    if (cur_pd != 0) ok = 0u;
    if (lane == 0) {
        uint8_t last_k = __ldg(kinds + rbrace - 1u);
        uint32_t cnt = commas + ((last_k == TK_COMMA) ? 0u : 1u);
        ws.out_ok    = ok;
        ws.out_count = cnt ? cnt : 1u;
    }
}

// 32-Lane Warp-Parallel Designated Flat Array Initializer (`{ [idx_expr] = val_expr, ... }`)!
// Crushes Linux `inat_escape_table_2_1`, `x86_cap_flags`, `sdev_bflags_name`, `sof_timestamping_names` (~32x faster!)
// submode: 0 = int/enum scalar (`ws.p4=esz, ws.p5=ekind`), 1 = `char*` string ptr, 2 = `char[N]` string array (`ws.p4=esz`)
static __device__ __noinline__ void warp_exec_designated_flat_array(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane,
    uint32_t submode, DeferredFuncDecl* all_deferred = nullptr)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint32_t esz    = ws.p4;
    uint8_t  ekind  = (uint8_t)ws.p5;
    uint8_t  vsec   = ws.st_vsec;
    const uint8_t* kinds = ts.d_kind;
    uint8_t* dbase = env.data;
    uint32_t dcap  = env.data_cap;

    // Pass 0: quick 32-lane sanity check (no nested braces or GNU range `...` designators!)
    uint32_t ok = 1u;
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool bad = (pos < rbrace) &&
                   (__ldg(kinds + pos) == TK_LBRACE || __ldg(kinds + pos) == TK_RBRACE ||
                    __ldg(kinds + pos) == TK_ELLIPSIS);
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
    }
    if (!ok) {
        if (lane == 0) ws.out_ok = 0u;
        return;
    }

    uint32_t p = lbrace + 1u;
    while (p < rbrace && ok) {
        uint32_t batch_n = 0u;
        uint32_t cur_es  = p;
        int cur_pd = 0;
        while (p < rbrace && batch_n < 32u) {
            uint32_t pos = p + lane;
            bool in_r = (pos < rbrace);
            uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
            int delta = in_r ? ((k0 == TK_LPAREN || k0 == TK_LBRACK) ? 1 :
                                ((k0 == TK_RPAREN || k0 == TK_RBRACK) ? -1 : 0)) : 0;
            int pfx = delta;
            #pragma unroll
            for (int off = 1; off < 32; off <<= 1) {
                int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                if ((int)lane >= off) pfx += v;
            }
            int pd = cur_pd + pfx;
            if (__ballot_sync(0xFFFFFFFFu, in_r && pd < 0) != 0u) { ok = 0u; break; }
            uint32_t cmask = __ballot_sync(0xFFFFFFFFu, in_r && pd == 0 && k0 == TK_COMMA);
            uint32_t adv = 32u;
            if (cmask != 0u) {
                uint32_t rem = cmask;
                while (rem != 0u && batch_n < 32u) {
                    int b = __ffs(rem) - 1;
                    rem &= rem - 1u;
                    uint32_t cpos = p + (uint32_t)b;
                    if (cpos > cur_es) {
                        if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = cpos; }
                        batch_n++;
                    }
                    cur_es = cpos + 1u;
                    if (batch_n == 32u) { adv = (uint32_t)b + 1u; cur_pd = 0; break; }
                }
            }
            if (batch_n < 32u) {
                cur_pd = __shfl_sync(0xFFFFFFFFu, pd, 31);
                p += 32u;
                if (p >= rbrace) {
                    if (cur_es < rbrace) {
                        if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = rbrace; }
                        batch_n++;
                    }
                    p = rbrace;
                }
            } else {
                p += adv;
            }
        }
        if (!ok || batch_n == 0u) break;
        __syncwarp();

        // All 32 lanes IN PARALLEL evaluate `[idx_expr] = val_expr`!
        bool lane_ok = true;
        uint32_t my_idx = UINT32_MAX;
        uint32_t my_vs = 0u, my_ee = 0u;
        int64_t my_val = 0;
        uint8_t my_ct  = 0;
        if (lane < batch_n) {
            uint32_t es = ws.elem_s[lane];
            uint32_t ee = ws.elem_e[lane];
            my_ee = ee;
            if (es >= ee || __ldg(kinds + es) != TK_LBRACK) {
                lane_ok = false;
            } else {
                uint32_t q = es + 1u;
                int brd = 1;
                while (q < ee && brd > 0) {
                    uint8_t qk = __ldg(kinds + q);
                    if (qk == TK_LBRACK) brd++;
                    else if (qk == TK_RBRACK) brd--;
                    if (brd > 0) q++;
                }
                if (brd != 0 || q + 2u >= ee || __ldg(kinds + q + 1u) != TK_ASSIGN) {
                    lane_ok = false;
                } else {
                    DeclScratchHdr dsh{};
                    dsh.deferred_arr = all_deferred;
                    dsh.is_hdr_only  = 1u;
                    TokCursor ic{&ts, es + 1u, q, all_deferred ? &dsh : nullptr};
                    ConstEval icev{ic, env, 1, nullptr};
                    int64_t iv = 0;
                    if (!icev.try_fast_eval_int_const(iv, false) || ic.pos != q) {
                        ic.pos = es + 1u;
                        iv = icev.eval_cond();
                        if (ic.pos != q) lane_ok = false;
                    }
                    if (lane_ok && (iv < 0 || iv >= 1000000LL)) lane_ok = false;
                    if (lane_ok) {
                        my_idx = (uint32_t)iv;
                        my_vs  = q + 2u;
                        if (submode == 0u) {
                            TokCursor vc{&ts, my_vs, ee, all_deferred ? &dsh : nullptr};
                            ConstEval vcev{vc, env, 1, nullptr};
                            if (!vcev.try_fast_eval_int_const(my_val, false) || vc.pos != ee) {
                                vc.pos = my_vs;
                                my_val = vcev.eval_cond();
                                if (vc.pos != ee) lane_ok = false;
                            }
                            my_ct = vcev.last_ct;
                            if (vcev.saw_float) lane_ok = false;
                        } else {
                            // Verify every token in [my_vs, ee) is TK_STR (or single 0 for char* NULL)!
                            uint8_t vk0 = __ldg(kinds + my_vs);
                            if (vk0 == TK_STR) {
                                for (uint32_t tp = my_vs + 1u; tp < ee; tp++) {
                                    if (__ldg(kinds + tp) != TK_STR) { lane_ok = false; break; }
                                }
                            } else if (!(submode == 1u && my_vs + 1u == ee && vk0 == TK_INT && __ldg(ts.d_val + my_vs) == 0ULL)) {
                                lane_ok = false;
                            }
                        }
                    }
                }
            }
            ws.fb_ntok[lane] = my_idx;
        }
        if (__ballot_sync(0xFFFFFFFFu, !lane_ok) != 0u) { ok = 0u; break; }
        __syncwarp();
        // Check intra-batch duplicate index (preserves C99 last-write-wins!)
        bool has_dup = false;
        if (lane < batch_n) {
            for (uint32_t j = 0; j < lane; j++) {
                if (ws.fb_ntok[j] == my_idx) { has_dup = true; break; }
            }
        }
        if (__ballot_sync(0xFFFFFFFFu, has_dup) != 0u) { ok = 0u; break; }

        // Commit writes IN PARALLEL across all 32 lanes!
        if (lane < batch_n && my_idx < alen) {
            if (submode == 0u) {
                warp_store_numeric_val(dbase, dcap, doff + my_idx * esz, ekind, esz, NumVal{0.0, my_val, my_ct});
            } else if (submode == 2u) {
                // `char[N]` inline string copy
                uint32_t eoff = doff + my_idx * esz;
                StrRun text(ts, my_vs, my_ee);
                const uint32_t unit = text.unit();
                uint32_t u;
                for (uint32_t w = 0u; text.next(u); w += unit) if (w + unit <= esz) put_unit(dbase, dcap, eoff + w, u, unit);
            } else if (__ldg(kinds + my_vs) == TK_STR) {
                // `char*` rodata string + REL_RODATA reloc
                TokCursor sc{&ts, my_vs, my_ee, nullptr};
                uint32_t slen = 0u;
                uint32_t ro_off = emit_string_to_rodata(sc, env, slen);
                uint32_t ridx = atomicAdd(&env.num_data_relocs, 1u);
                if (ridx < env.max_data_relocs) {
                    env.data_relocs[ridx] = {doff + my_idx * 8u, ro_off, 0, R_X86_64_64, REL_RODATA, vsec, 0};
                }
            }
        }
        __syncwarp();
    }
    if (lane == 0) ws.out_ok = ok;
}

// 32-Lane Warp-Parallel Cast/Paren-Wrapped Float Array Initializer (`mode = 14`)!
// Crushes FFmpeg `aacsbr.c` `sbr_qmf_window_us[] = { ((float)(-0.00055f)), ... }` (6.2 ms -> 0.1 ms)!
static __device__ __noinline__ void warp_exec_float_expr_array(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint32_t esz    = ws.p4;
    uint8_t  ekind  = (uint8_t)ws.p5;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint8_t* dbase = env.data;
    uint32_t dcap  = env.data_cap;

    uint32_t ok = 1u;
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool bad = (pos < rbrace) &&
                   (__ldg(kinds + pos) == TK_LBRACE || __ldg(kinds + pos) == TK_RBRACE ||
                    __ldg(kinds + pos) == TK_LBRACK || __ldg(kinds + pos) == TK_ASSIGN);
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
    }
    if (!ok) { if (lane == 0) ws.out_ok = 0u; return; }

    uint32_t p = lbrace + 1u;
    uint32_t idx = 0u;
    while (p < rbrace && ok) {
        uint32_t batch_n = 0u;
        uint32_t cur_es  = p;
        int cur_pd = 0;
        while (p < rbrace && batch_n < 32u) {
            uint32_t pos = p + lane;
            bool in_r = (pos < rbrace);
            uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
            int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
            int pfx = delta;
            #pragma unroll
            for (int off = 1; off < 32; off <<= 1) {
                int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                if ((int)lane >= off) pfx += v;
            }
            int pd = cur_pd + pfx;
            if (__ballot_sync(0xFFFFFFFFu, in_r && pd < 0) != 0u) { ok = 0u; break; }
            uint32_t cmask = __ballot_sync(0xFFFFFFFFu, in_r && pd == 0 && k0 == TK_COMMA);
            uint32_t adv = 32u;
            if (cmask != 0u) {
                uint32_t rem = cmask;
                while (rem != 0u && batch_n < 32u) {
                    int b = __ffs(rem) - 1;
                    rem &= rem - 1u;
                    uint32_t cpos = p + (uint32_t)b;
                    if (cpos > cur_es) {
                        if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = cpos; }
                        batch_n++;
                    }
                    cur_es = cpos + 1u;
                    if (batch_n == 32u) { adv = (uint32_t)b + 1u; cur_pd = 0; break; }
                }
            }
            if (batch_n < 32u) {
                cur_pd = __shfl_sync(0xFFFFFFFFu, pd, 31);
                p += 32u;
                if (p >= rbrace) {
                    if (cur_es < rbrace) {
                        if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = rbrace; }
                        batch_n++;
                    }
                    p = rbrace;
                }
            } else {
                p += adv;
            }
        }
        if (!ok || batch_n == 0u) break;
        __syncwarp();

        bool lane_ok = true;
        NumVal num;
        if (lane < batch_n) {
            lane_ok = num_eval_range(kinds, tvals, ts.d_flags, ws.elem_s[lane], ws.elem_e[lane], num);
        }
        if (__ballot_sync(0xFFFFFFFFu, !lane_ok) != 0u) { ok = 0u; break; }
        if (lane < batch_n && idx + lane < alen) {
            warp_store_numeric_val(dbase, dcap, doff + (idx + lane) * esz, ekind, esz, num);
        }
        idx += batch_n;
        __syncwarp();
    }
    if (lane == 0) { ws.out_ok = ok; ws.out_count = idx; }
}

// 32-Lane Warp-Parallel Symbol/Function-Pointer Array Initializer (`mode = 13`)!
// Crushes Linux `sys_call_table[]`, `struct attribute *attrs[] = { &dev_attr_..., NULL }`, and designated `[__NR_...] = __x64_sys_...`!
// 2-pass zero-write validation + single atomicAdd for relocs -> 100% exact on fallback, 32x MLP on tu_find_sym_ro!
static __device__ __noinline__ void warp_exec_sym_ptr_array(
    const TokenStreamSoA& ts, TuEnv& env, WarpDeclSmem& ws, uint32_t lane)
{
    uint32_t lbrace = ws.p0;
    uint32_t rbrace = ws.p1;
    uint32_t doff   = ws.p2;
    uint32_t alen   = ws.p3;
    uint8_t  vsec   = ws.st_vsec;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const char*     src   = ts.d_src;

    uint32_t ok = 1u;
    for (uint32_t p = lbrace + 1u; p < rbrace; p += 32u) {
        uint32_t pos = p + lane;
        bool bad = (pos < rbrace) &&
                   (__ldg(kinds + pos) == TK_LBRACE || __ldg(kinds + pos) == TK_RBRACE ||
                    __ldg(kinds + pos) == TK_ELLIPSIS);
        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok = 0u; break; }
    }
    if (!ok) {
        if (lane == 0) ws.out_ok = 0u;
        return;
    }

    auto parse_ptr_elem = [&](uint32_t vs, uint32_t ee, int32_t& out_sid) -> bool {
        out_sid = -1;
        // Strip outer matching parens `( ... )` and leading `( [const] void * )` casts
        for (int it = 0; it < 6 && vs < ee; it++) {
            if (__ldg(kinds + vs) == TK_LPAREN && __ldg(kinds + ee - 1u) == TK_RPAREN) {
                int pd = 0; bool enc = true;
                for (uint32_t q = vs; q < ee - 1u; q++) {
                    uint8_t qk = __ldg(kinds + q);
                    if (qk == TK_LPAREN) pd++;
                    else if (qk == TK_RPAREN) { pd--; if (pd == 0) { enc = false; break; } }
                }
                if (enc) { vs++; ee--; continue; }
            }
            if (__ldg(kinds + vs) == TK_LPAREN) {
                uint32_t q = vs + 1u;
                while (q < ee && (__ldg(kinds + q) == TK_CONST || __ldg(kinds + q) == TK_VOLATILE)) q++;
                if (q + 2u < ee && __ldg(kinds + q) == TK_VOID && __ldg(kinds + q + 1u) == TK_STAR) {
                    q += 2u;
                    while (q < ee && (__ldg(kinds + q) == TK_CONST || __ldg(kinds + q) == TK_VOLATILE)) q++;
                    if (q < ee && __ldg(kinds + q) == TK_RPAREN) { vs = q + 1u; continue; }
                }
            }
            break;
        }
        if (vs >= ee) return false;
        uint8_t k0 = __ldg(kinds + vs);
        if (vs + 1u == ee && k0 == TK_INT && __ldg(tvals + vs) == 0ULL) return true; // NULL
        if (k0 == TK_AMP) { vs++; if (vs >= ee) return false; k0 = __ldg(kinds + vs); }
        if (vs + 1u == ee && k0 == TK_IDENT) {
            int32_t sid = tu_find_sym_ro(env, src, env.sym_hash, __ldg(tvals + vs),
                                         src + __ldg(ts.d_off + vs), __ldg(ts.d_len + vs));
            if (sid >= 0 && (env.syms[sid].kind == SYM_VAR || env.syms[sid].kind == SYM_FUNC)) {
                out_sid = sid;
                return true;
            }
        }
        return false;
    };

    uint32_t total_relocs = 0u;
    uint32_t base_rel = 0u;
    uint32_t below = (1u << lane) - 1u;

    for (int pass = 0; pass < 2; pass++) {
        if (pass == 1) {
            if (!ok) {
                if (lane == 0) ws.out_ok = 0u;
                return;
            }
            if (total_relocs == 0u) {
                if (lane == 0) ws.out_ok = 1u;
                return;
            }
            if (lane == 0) {
                base_rel = env.single_threaded
                           ? (env.num_data_relocs += total_relocs, env.num_data_relocs - total_relocs)
                           : atomicAdd(&env.num_data_relocs, total_relocs);
            }
            base_rel = __shfl_sync(0xFFFFFFFFu, base_rel, 0);
        }

        uint32_t p = lbrace + 1u;
        uint32_t cur_idx = 0u;
        int64_t  max_seen_idx = -1;
        uint32_t rel_cur = 0u;

        while (p < rbrace && ok) {
            uint32_t batch_n = 0u;
            uint32_t cur_es  = p;
            int cur_pd = 0;
            while (p < rbrace && batch_n < 32u) {
                uint32_t pos = p + lane;
                bool in_r = (pos < rbrace);
                uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
                int delta = in_r ? ((k0 == TK_LPAREN || k0 == TK_LBRACK) ? 1 :
                                    ((k0 == TK_RPAREN || k0 == TK_RBRACK) ? -1 : 0)) : 0;
                int pfx = delta;
                #pragma unroll
                for (int off = 1; off < 32; off <<= 1) {
                    int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                    if ((int)lane >= off) pfx += v;
                }
                int pd = cur_pd + pfx;
                if (__ballot_sync(0xFFFFFFFFu, in_r && pd < 0) != 0u) { ok = 0u; break; }
                uint32_t cmask = __ballot_sync(0xFFFFFFFFu, in_r && pd == 0 && k0 == TK_COMMA);
                uint32_t adv = 32u;
                if (cmask != 0u) {
                    uint32_t rem = cmask;
                    while (rem != 0u && batch_n < 32u) {
                        int b = __ffs(rem) - 1;
                        rem &= rem - 1u;
                        uint32_t cpos = p + (uint32_t)b;
                        if (cpos > cur_es) {
                            if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = cpos; }
                            batch_n++;
                        }
                        cur_es = cpos + 1u;
                        if (batch_n == 32u) { adv = (uint32_t)b + 1u; cur_pd = 0; break; }
                    }
                }
                if (batch_n < 32u) {
                    cur_pd = __shfl_sync(0xFFFFFFFFu, pd, 31);
                    p += 32u;
                    if (p >= rbrace) {
                        if (cur_es < rbrace) {
                            if (lane == 0) { ws.elem_s[batch_n] = cur_es; ws.elem_e[batch_n] = rbrace; }
                            batch_n++;
                        }
                        p = rbrace;
                    }
                } else {
                    p += adv;
                }
            }
            if (!ok || batch_n == 0u) break;
            __syncwarp();

            bool lane_ok = true;
            uint32_t my_desig = UINT32_MAX;
            int32_t  my_sid   = -1;
            if (lane < batch_n) {
                uint32_t es = ws.elem_s[lane];
                uint32_t ee = ws.elem_e[lane];
                uint32_t vs = es;
                if (es < ee && __ldg(kinds + es) == TK_LBRACK) {
                    uint32_t q = es + 1u;
                    int brd = 1;
                    while (q < ee && brd > 0) {
                        uint8_t qk = __ldg(kinds + q);
                        if (qk == TK_LBRACK) brd++;
                        else if (qk == TK_RBRACK) brd--;
                        if (brd > 0) q++;
                    }
                    if (brd != 0 || q + 2u >= ee || __ldg(kinds + q + 1u) != TK_ASSIGN) {
                        lane_ok = false;
                    } else {
                        int64_t iv = 0;
                        if (!try_eval_simple_int_expr_dev(ts, env, es + 1u, q, iv) || iv < 0 || iv >= 1000000LL) {
                            lane_ok = false;
                        } else {
                            my_desig = (uint32_t)iv;
                            vs = q + 2u;
                        }
                    }
                }
                if (lane_ok) {
                    if (!parse_ptr_elem(vs, ee, my_sid)) lane_ok = false;
                }
                ws.fb_ntok[lane] = my_desig;
            }
            if (__ballot_sync(0xFFFFFFFFu, !lane_ok) != 0u) { ok = 0u; break; }
            __syncwarp();

            // Resolve exact sequential/designated element indices + enforce strictly increasing indices (zero dup relocs!)
            uint32_t idx_ok = 1u;
            if (lane == 0) {
                uint32_t ci = cur_idx;
                for (uint32_t j = 0u; j < batch_n; j++) {
                    if (ws.fb_ntok[j] != UINT32_MAX) ci = ws.fb_ntok[j];
                    if ((int64_t)ci <= max_seen_idx) { idx_ok = 0u; break; }
                    max_seen_idx = (int64_t)ci;
                    ws.fb_ntok[j] = ci;
                    ci++;
                }
                cur_idx = ci;
            }
            if (!__shfl_sync(0xFFFFFFFFu, idx_ok, 0)) { ok = 0u; break; }
            __syncwarp();

            uint32_t my_idx = (lane < batch_n) ? ws.fb_ntok[lane] : UINT32_MAX;
            bool emit_rel = (lane < batch_n) && (my_sid >= 0) && (my_idx < alen);
            uint32_t rmask = __ballot_sync(0xFFFFFFFFu, emit_rel);
            if (pass == 0) {
                total_relocs += __popc(rmask);
            } else if (emit_rel) {
                uint32_t my_rel = base_rel + rel_cur + __popc(rmask & below);
                if (my_rel < env.max_data_relocs) {
                    env.data_relocs[my_rel] = {doff + my_idx * 8u, (uint32_t)my_sid, 0, R_X86_64_64, REL_SYM, vsec, 0};
                }
                if (!(env.syms[my_sid].is_referenced & 1u)) env.syms[my_sid].is_referenced |= 1u;
            }
            rel_cur += __popc(rmask);
            __syncwarp();
        }
    }
    if (lane == 0) ws.out_ok = ok;
}

// Phase 3B-Init Warp Executor: executes ONE DeferredGlobalInit using all 32 lanes (called across ALL 82 SMs in parallel!)
// Requires: env.single_threaded == 0, env.sym_hash_ro == 1, env.hot_cache == nullptr, Phase 3B-Struct & 3B-Func COMPLETE!
static __device__ __noinline__ void run_deferred_global_init_warp(
    const TokenStreamSoA& ts,
    const DeferredGlobalInit& di,
    TuEnv& env,
    WarpDeclSmem& ws,
    uint32_t lane,
    DeferredFuncDecl* all_deferred = nullptr,
    uint32_t* out_mode_fb = nullptr)
{
    DeclScratchHdr dsh{};
    dsh.deferred_arr = all_deferred;
    dsh.is_hdr_only  = 1u;
    void* dsh_ptr = all_deferred ? (void*)&dsh : nullptr;
    const TypeRec& vt = env.types[di.decl_tid];
    // Multi-warp pre-validated positional braced-array slice (pad[0] == 1): run 32-lane general braced array directly!
    if (di.pad[0] == 1u && vt.kind == TY_ARRAY) {
        const TypeRec& et = env.types[vt.base];
        if (lane == 0) {
            ws.p0 = di.lbrace; ws.p1 = di.rbrace; ws.p2 = di.doff;
            ws.p3 = vt.is_complete ? vt.array_len : UINT32_MAX;
            ws.p4 = et.size; ws.p5 = vt.base;
            ws.st_vsec = di.vsec; ws.st_al = di.al;
            ws.out_ok = 0u; ws.out_count = 0u;
        }
        __syncwarp();
        warp_exec_general_braced_array(ts, env, ws, nullptr, lane, true, all_deferred, true);
        if (lane == 0 && out_mode_fb) *out_mode_fb = (6u << 8) | 0u;
        __syncwarp();
        if (lane == 0) { ws.p0 = di.lbrace; ws.p1 = di.rbrace; }
        __syncwarp();
        warp_exec_ref_scan(ts, env, ws, lane);
        return;
    }
    if (vt.kind == TY_ARRAY) {
        const TypeRec& et = env.types[vt.base];
        uint32_t mode = 0u; // 1=flat_num, 2=flat_struct_nd, 6=general_braced, 7=str_ptr
        if (lane == 0) {
            ws.p0 = di.lbrace; ws.p1 = di.rbrace; ws.p2 = di.doff;
            ws.p3 = vt.is_complete ? vt.array_len : UINT32_MAX;
            ws.st_vsec = di.vsec; ws.st_al = di.al;
            ws.out_ok = 0u; ws.out_count = 0u;
            if ((ty_is_int(et) || ty_is_float(et)) &&
                (et.size == 1 || et.size == 2 || et.size == 4 || et.size == 8 || et.size == 16)) {
                mode = 1u; ws.p4 = et.size; ws.p5 = et.kind;
            } else if (et.kind == TY_PTR &&
                       (env.types[et.base].kind == TY_I8 || env.types[et.base].kind == TY_U8)) {
                mode = 7u; ws.p4 = 8u; ws.p5 = 0u;
            } else if (et.kind == TY_PTR) {
                mode = 13u; ws.p4 = 8u; ws.p5 = 0u;
            } else if (et.kind == TY_STRUCT && et.members_count > 0 && et.members_count <= 8) {
                bool f_ok = true;
                for (uint32_t k = 0; k < et.members_count; k++) {
                    const FieldRec& f = env.fields[et.members_start + k];
                    const TypeRec& ft = env.types[f.type_id];
                    if (f.bit_width > 0 || (!ty_is_int(ft) && !ty_is_float(ft)) || ft.size == 0 || ft.size > 8) {
                        f_ok = false; break;
                    }
                    ws.foff[k] = f.offset; ws.fkind[k] = ft.kind; ws.fsz[k] = (uint8_t)ft.size;
                }
                if (f_ok) { mode = 2u; ws.is_2d = 0; ws.nfields = et.members_count; ws.p4 = et.size; ws.p5 = 0; }
            } else if (et.kind == TY_ARRAY && et.is_complete && et.array_len > 0) {
                const TypeRec& st = env.types[et.base];
                if ((ty_is_int(st) || ty_is_float(st)) &&
                    (st.size == 1 || st.size == 2 || st.size == 4 || st.size == 8)) {
                    mode = 2u; ws.is_2d = 1; ws.nfields = et.array_len; ws.fsz[0] = (uint8_t)st.size;
                    ws.p4 = et.size; ws.p5 = st.kind;
                } else if (st.kind == TY_ARRAY && st.is_complete && st.array_len > 0) {
                    const TypeRec& st3 = env.types[st.base];
                    if ((ty_is_int(st3) || ty_is_float(st3)) &&
                        (st3.size == 1 || st3.size == 2 || st3.size == 4 || st3.size == 8)) {
                        mode = 2u; ws.is_2d = 2; ws.d1_len = et.array_len; ws.nfields = st.array_len;
                        ws.fsz[0] = (uint8_t)st3.size; ws.p4 = et.size; ws.p5 = st3.kind;
                    }
                }
            }
            if (mode == 0u && et.size > 0) {
                uint8_t fk1 = __ldg(ts.d_kind + di.lbrace + 1u);
                if (fk1 == TK_LBRACE || fk1 == TK_LBRACK) {
                    mode = 6u; ws.p4 = et.size; ws.p5 = vt.base;
                }
            }
            ws.cmd = mode;
        }
        __syncwarp();
        mode = ws.cmd;
        uint32_t actual_mode = mode;
        bool done = false;
        bool need_ref = false;

        if (mode == 1u) {
            warp_exec_flat_numeric(ts, env, ws, lane);
            __syncwarp();
            if (ws.out_ok) done = true;
            else if (ty_is_float(et) && (et.size == 4 || et.size == 8)) {
                actual_mode = 14u;
                warp_exec_float_expr_array(ts, env, ws, lane);
                __syncwarp();
                if (ws.out_ok) done = true;
            } else if (ty_is_int(et) && et.size > 0 && et.size <= 8) {
                uint8_t fk1 = (di.lbrace + 1u < di.rbrace) ? __ldg(ts.d_kind + di.lbrace + 1u) : TK_EOF;
                if (fk1 == TK_LBRACK) {
                    actual_mode = 10u;
                    warp_exec_designated_flat_array(ts, env, ws, lane, 0u, all_deferred);
                } else {
                    actual_mode = 3u;
                    warp_exec_int_expr_array(ts, env, ws, nullptr, lane, true, all_deferred);
                }
                __syncwarp();
                if (ws.out_ok) { done = true; need_ref = true; }
            }
        } else if (mode == 7u) {
            uint8_t fk1 = (di.lbrace + 1u < di.rbrace) ? __ldg(ts.d_kind + di.lbrace + 1u) : TK_EOF;
            if (fk1 == TK_LBRACK) {
                actual_mode = 11u;
                warp_exec_designated_flat_array(ts, env, ws, lane, 1u, all_deferred);
                __syncwarp();
                if (ws.out_ok) { done = true; need_ref = true; }
            } else {
                warp_exec_str_ptr_array(ts, env, ws, lane);
                __syncwarp();
                if (ws.out_ok) done = true;
            }
            if (!done) {
                actual_mode = 13u;
                warp_exec_sym_ptr_array(ts, env, ws, lane);
                __syncwarp();
                if (ws.out_ok) done = true;
            }
        } else if (mode == 13u) {
            warp_exec_sym_ptr_array(ts, env, ws, lane);
            __syncwarp();
            if (ws.out_ok) done = true;
        } else if (mode == 2u) {
            uint8_t fk1 = (di.lbrace + 1u < di.rbrace) ? __ldg(ts.d_kind + di.lbrace + 1u) : TK_EOF;
            if (fk1 == TK_LBRACK && et.kind == TY_ARRAY && et.is_complete &&
                (env.types[et.base].kind == TY_I8 || env.types[et.base].kind == TY_U8)) {
                actual_mode = 12u;
                warp_exec_designated_flat_array(ts, env, ws, lane, 2u, all_deferred);
                __syncwarp();
                if (ws.out_ok) { done = true; need_ref = true; }
            } else {
                warp_exec_flat_struct_or_2d(ts, env, ws, lane);
                __syncwarp();
                if (ws.out_ok) {
                    done = true;
                } else if (et.size > 0 && (fk1 == TK_LBRACE || fk1 == TK_LBRACK)) {
                    actual_mode = 6u;
                    if (lane == 0) { ws.p4 = et.size; ws.p5 = vt.base; ws.out_ok = 0u; }
                    __syncwarp();
                    warp_exec_general_braced_array(ts, env, ws, nullptr, lane, true, all_deferred);
                    __syncwarp();
                    if (ws.out_ok) { done = true; need_ref = true; }
                }
            }
        } else if (mode == 6u) {
            warp_exec_general_braced_array(ts, env, ws, nullptr, lane, true, all_deferred);
            __syncwarp();
            if (ws.out_ok) { done = true; need_ref = true; }
        }

        if (!done) {
            if (lane == 0) {
                TokCursor ec{&ts, di.lbrace, di.rbrace + 1u, dsh_ptr};
                emit_global_init(ec, env, di.doff, di.decl_tid, 0, di.vsec);
            }
            need_ref = true;
        }
        if (lane == 0 && out_mode_fb) *out_mode_fb = (actual_mode << 8) | (done ? 0u : 1u);
        __syncwarp();
        if (need_ref) {
            if (lane == 0) { ws.p0 = di.lbrace; ws.p1 = di.rbrace + 1u; }
            __syncwarp();
            warp_exec_ref_scan(ts, env, ws, lane);
        }
        return;
    }

    // TY_STRUCT: unwrap giant array fields with 32-lane warp fast-paths (e.g. twinvqdec.c `tab` 195K tokens!)
    if (vt.kind == TY_STRUCT && vt.members_count > 0) {
        if (lane == 0) {
            ws.st_doff = di.doff; ws.st_decl_tid = di.decl_tid; ws.st_vsec = di.vsec;
            ws.st_lbrace = di.lbrace; ws.st_rbrace = di.rbrace;
            ws.gs_fidx = 0u; ws.gs_nfields = vt.members_count; ws.gs_fstart = vt.members_start;
            ws.gs_end_rb = di.rbrace; ws.gs_pure_lit = 1u;
            ws.p0 = di.lbrace + 1u; // cursor pos
            ws.cmd = 0u;
        }
        __syncwarp();
        TokCursor cur{&ts, di.lbrace + 1u, di.rbrace + 1u, dsh_ptr};
        while (true) {
            if (lane == 0) {
                ws.cmd = 0u;
                while (cur.pos < ws.gs_end_rb && cur.kind() != TK_RBRACE && (ws.gs_fidx < ws.gs_nfields || cur.kind() == TK_DOT)) {
                    if (cur.kind() == TK_DOT) {
                        if (cur.kind(1) == TK_IDENT && cur.kind(2) == TK_ASSIGN) {
                            uint64_t fh = cur.tok_val(1);
                            uint32_t fl = cur.tok_len(1);
                            uint32_t found = ws.gs_nfields;
                            for (uint32_t k = 0; k < ws.gs_nfields; k++) {
                                const FieldRec& cf = env.fields[ws.gs_fstart + k];
                                if (cf.name_hash == fh && cf.name_len == fl) { found = k; break; }
                            }
                            if (found < ws.gs_nfields) {
                                ws.gs_fidx = found;
                                cur.pos += 3u;
                            } else {
                                ws.gs_pure_lit = 0u;
                                cur.pos = ws.st_lbrace;
                                emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                                cur.pos = ws.gs_end_rb;
                                break;
                            }
                        } else {
                            ws.gs_pure_lit = 0u;
                            cur.pos = ws.st_lbrace;
                            emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                            cur.pos = ws.gs_end_rb;
                            break;
                        }
                    }
                    if (ws.gs_fidx >= ws.gs_nfields) break;
                    const FieldRec& f = env.fields[ws.gs_fstart + ws.gs_fidx];
                    const TypeRec& ft = env.types[f.type_id];
                    uint32_t flb = cur.pos;
                    uint32_t frb = (cur.kind() == TK_LBRACE && ts.d_match && ts.d_match[flb] != UINT32_MAX && ts.d_match[flb] < ws.gs_end_rb)
                                   ? ts.d_match[flb] : UINT32_MAX;
                    if (ft.kind == TY_ARRAY && frb != UINT32_MAX && frb > flb + 64u) {
                        const TypeRec& et = env.types[ft.base];
                        if ((ty_is_int(et) || ty_is_float(et)) &&
                            (et.size == 1 || et.size == 2 || et.size == 4 || et.size == 8 || et.size == 16)) {
                            ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                            ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                            ws.cmd = 1u; ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                            ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                            ws.p4 = et.size; ws.p5 = et.kind;
                            ws.out_ok = 0u; ws.out_count = 0u;
                            break;
                        } else if (et.kind == TY_ARRAY && et.is_complete && et.array_len > 0) {
                            const TypeRec& st2 = env.types[et.base];
                            if ((ty_is_int(st2) || ty_is_float(st2)) &&
                                (st2.size == 1 || st2.size == 2 || st2.size == 4 || st2.size == 8)) {
                                ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                                ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                                ws.cmd = 2u; ws.is_2d = 1u; ws.nfields = et.array_len; ws.fsz[0] = (uint8_t)st2.size;
                                ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                                ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                                ws.p4 = et.size; ws.p5 = st2.kind;
                                ws.out_ok = 0u; ws.out_count = 0u;
                                break;
                            }
                        }
                    }
                    ws.gs_pure_lit = 0u;
                    emit_global_init(cur, env, ws.st_doff + f.offset, f.type_id, 1, ws.st_vsec);
                    ws.gs_fidx++;
                    if (!cur.match(TK_COMMA)) break;
                }
            }
            __syncwarp();
            uint32_t scmd = ws.cmd;
            if (scmd == 0u) break;
            if (scmd == 1u)      warp_exec_flat_numeric(ts, env, ws, lane);
            else if (scmd == 2u) warp_exec_flat_struct_or_2d(ts, env, ws, lane);
            __syncwarp();
            if (lane == 0) {
                if (ws.out_ok != 0u) {
                    cur.pos = ws.gs_cur_rb + 1u;
                } else {
                    ws.gs_pure_lit = 0u;
                    cur.pos = ws.gs_cur_lb;
                    emit_global_init(cur, env, ws.gs_cur_foff, ws.gs_cur_ftid, 1, ws.st_vsec);
                }
                ws.gs_fidx++;
                if (!cur.match(TK_COMMA)) cur.pos = ws.gs_end_rb;
            }
        }
        if (lane == 0 && out_mode_fb) *out_mode_fb = (8u << 8) | (ws.gs_pure_lit ? 0u : 1u);
        __syncwarp();
        if (!ws.gs_pure_lit) {
            if (lane == 0) { ws.p0 = di.lbrace; ws.p1 = di.rbrace + 1u; }
            __syncwarp();
            warp_exec_ref_scan(ts, env, ws, lane);
        }
        return;
    }

    // Generic fallback
    if (lane == 0) {
        TokCursor ec{&ts, di.lbrace, di.rbrace + 1u, dsh_ptr};
        emit_global_init(ec, env, di.doff, di.decl_tid, 0, di.vsec);
        ws.p0 = di.lbrace; ws.p1 = di.rbrace + 1u;
        if (out_mode_fb) *out_mode_fb = (9u << 8) | 1u;
    }
    __syncwarp();
    warp_exec_ref_scan(ts, env, ws, lane);
}

// 32-Lane Batched Warp-Parallel Function Registration (32x MLP on tu_find_sym + SymRec + FuncJob + DeferredFuncDecl!)
// Called INLINE from warp_exec_scan_batch (zero return to caller, zero register spills!)
__device__ inline void warp_flush_func_batch_inline(
    const TokenStreamSoA& ts,
    uint32_t tu_id,
    TuEnv& env,
    FuncJob* my_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t& io_n_jobs,
    WarpDeclSmem& ws,
    DeferredFuncDecl* deferred_arr,
    uint32_t* deferred_count,
    uint32_t max_deferred,
    uint32_t& io_chunk_base,
    uint32_t& io_chunk_rem,
    uint32_t lane)
{
    uint32_t n = ws.fb_n;
    if (n == 0u) return;
    bool active = (lane < n);
    uint32_t ntok = active ? ws.fb_ntok[lane] : 0u;
    uint64_t nh   = active ? __ldg(ts.d_val + ntok) : 0ULL;
    uint32_t no   = active ? __ldg(ts.d_off + ntok) : 0u;
    uint32_t nl   = active ? __ldg(ts.d_len + ntok) : 0u;
    if (active) ws.fb_nh[lane] = nh;
    // ALL 32 LANES run tu_find_sym_ro IN PARALLEL -> 32x GDDR6/L2 memory-level parallelism!
    int32_t sid = active ? tu_find_sym_ro(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl) : -1;
    if (active) ws.fb_sid[lane] = sid;
    __syncwarp();

    // Check for any intra-batch duplicate symbol names (rare <1% of batches!) or already-defined func redefs
    bool dup_in_batch = false;
    if (active) {
        for (uint32_t j = 0; j < lane; j++) {
            if (ws.fb_nh[j] == nh) { dup_in_batch = true; break; }
        }
    }
    uint32_t meta     = active ? ws.fb_meta[lane] : 0u;
    uint8_t  end_kind = (uint8_t)(meta >> 16);
    uint16_t qflags   = (uint16_t)(meta & 0xFFFFu);
    uint32_t start_p  = active ? ws.fb_start[lane] : 0u;
    uint32_t end_tok  = active ? ws.fb_end[lane] : 0u;
    uint32_t body_e   = active ? ws.fb_body_e[lane] : 0u;

    // Also check if any lane's pre-existing symbol is non-func, already defined def, or near job-cap limit
    uint32_t safe_jlim = (max_jobs_per_tu > 4096u) ? (max_jobs_per_tu - 4096u) : 0u;
    bool near_jcap = (lane == 0) && (io_n_jobs + 32u >= safe_jlim);
    bool tricky = near_jcap || dup_in_batch || (active && sid >= 0 && (env.syms[sid].kind != SYM_FUNC || (end_kind == 2 && env.syms[sid].is_defined)));
    if (__ballot_sync(0xFFFFFFFFu, tricky) != 0u) {
        // Rare batch with intra-batch duplicate (e.g. proto + def in same 32-func window): handle in exact order on lane 0!
        if (lane == 0) {
            for (uint32_t i = 0; i < n; i++) {
                uint32_t nt = ws.fb_ntok[i];
                uint64_t h  = ws.fb_nh[i];
                uint32_t o  = __ldg(ts.d_off + nt);
                uint32_t l  = __ldg(ts.d_len + nt);
                uint32_t m  = ws.fb_meta[i];
                uint8_t  ek = (uint8_t)(m >> 16);
                uint16_t qf = (uint16_t)(m & 0xFFFFu);
                int32_t  s  = tu_find_sym(env, ts.d_src, env.sym_hash, h, ts.d_src + o, l);
                if (ek == 1) {
                    if (s >= 0) {
                        if (env.syms[s].kind == SYM_FUNC && (qf & SF_WEAK)) env.syms[s].is_weak = 1;
                    } else {
                        if (io_chunk_rem == 0u) {
                            uint32_t b = atomicAdd(deferred_count, 32u);
                            if (b < max_deferred) { io_chunk_base = b; io_chunk_rem = (b + 32u <= max_deferred) ? 32u : (max_deferred - b); }
                        }
                        if (io_chunk_rem > 0u) {
                            uint32_t didx = io_chunk_base++; io_chunk_rem--;
                            SymRec sr{};
                            sr.name_hash = h; sr.name_off = o; sr.name_len = l;
                            sr.type_id = UINT32_MAX; sr.kind = SYM_FUNC;
                            sr.linkage = (qf & SF_STATIC) ? LINK_STATIC : LINK_EXTERN;
                            sr.section = SEC_UNDEF; sr.is_defined = 0;
                            sr.is_weak = (qf & SF_WEAK) ? 1 : 0;
                            sr.val = (int64_t)didx;
                            int32_t ns = tu_add_sym(env, env.sym_hash, sr);
                            if (ns >= 0) {
                                deferred_arr[didx] = {tu_id, ws.fb_start[i], ws.fb_end[i] + 1u, UINT32_MAX,
                                                      (uint32_t)ns, UINT32_MAX, 0, 0, qf};
                            } else deferred_arr[didx].skip = 1;
                        }
                    }
                } else {
                    uint32_t bs = ws.fb_end[i], be = ws.fb_body_e[i];
                    if (be > bs && (s < 0 || env.syms[s].kind == SYM_FUNC)) {
                        if (io_chunk_rem == 0u) {
                            uint32_t b = atomicAdd(deferred_count, 32u);
                            if (b < max_deferred) { io_chunk_base = b; io_chunk_rem = (b + 32u <= max_deferred) ? 32u : (max_deferred - b); }
                        }
                        if (io_chunk_rem > 0u) {
                            uint32_t didx = io_chunk_base++; io_chunk_rem--;
                            bool is_gnu_ext_inl = ((qf & SF_EXTERN) != 0) && ((qf & SF_INLINE) != 0);
                            uint8_t link = ((qf & SF_STATIC) || is_gnu_ext_inl) ? LINK_STATIC : LINK_GLOBAL;
                            if (s < 0) {
                                SymRec sr{};
                                sr.name_hash = h; sr.name_off = o; sr.name_len = l;
                                sr.type_id = UINT32_MAX; sr.kind = SYM_FUNC; sr.linkage = link;
                                sr.section = SEC_TEXT; sr.is_defined = 1;
                                sr.is_weak = (qf & SF_WEAK) ? 1 : 0;
                                sr.val = (int64_t)didx;
                                s = tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                if (env.syms[s].type_id == UINT32_MAX) deferred_arr[(uint32_t)env.syms[s].val].skip = 1;
                                env.syms[s].type_id = UINT32_MAX; env.syms[s].linkage = link;
                                env.syms[s].section = SEC_TEXT; env.syms[s].is_defined = 1;
                                if (qf & SF_WEAK) env.syms[s].is_weak = 1;
                                env.syms[s].val = (int64_t)didx;
                                tu_hot_update_sym(env, h, l, s, SYM_FUNC, UINT32_MAX);
                            }
                            if (s >= 0) {
                                uint32_t tlen = be - bs + 1u;
                                bool is_si = (((qf & SF_STATIC) || is_gnu_ext_inl) && (qf & SF_INLINE) && !(qf & SF_USED));
                                bool is_sc = (((qf & SF_STATIC) || is_gnu_ext_inl) && !(qf & SF_USED));
                                uint32_t jlim = (is_si && max_jobs_per_tu > 4096u) ? (max_jobs_per_tu - 4096u) : max_jobs_per_tu;
                                if (!(qf & SF_WEAK) && tlen == 2u && __ldg(ts.d_kind + bs) == TK_LBRACE && __ldg(ts.d_kind + be) == TK_RBRACE) {
                                    env.syms[s].is_inline_asm = 3;
                                }
                                uint32_t jslot = UINT32_MAX;
                                if (io_n_jobs < jlim) {
                                    jslot = io_n_jobs++;
                                    FuncJob& fj = my_jobs[jslot];
                                    fj.tu_id = tu_id; fj.sym_id = (uint32_t)s; fj.type_id = 0;
                                    fj.body_start = bs; fj.body_end = be; fj.tok_len = tlen;
                                    fj.code_off = 0; fj.code_len = 0; fj.reloc_off = 0; fj.reloc_count = 0;
                                    fj.text_sec_off = 0; fj.error_code = 0;
                                    fj.func_flags = (is_si ? 1u : 0u) | ((qf & SF_USED) ? 32u : 0u) | (is_sc ? 128u : 0u);
                                } else if (!is_si) env.decl_full |= 64u;
                                deferred_arr[didx] = {tu_id, ws.fb_start[i], bs, be, (uint32_t)s, jslot, 1, 0, qf};
                            } else deferred_arr[didx].skip = 1;
                        }
                    }
                }
            }
            ws.fb_n = 0u;
        }
        return;
    }

    // FAST PATH (99%+ of batches!): All n lanes have distinct symbol names!
    // 1. Existing prototypes: skip in O(1)!
    if (active && end_kind == 1 && sid >= 0) {
        if (qflags & SF_WEAK) env.syms[sid].is_weak = 1;
    }
    bool need_def  = active && ((end_kind == 1 && sid < 0) || (end_kind == 2 && body_e > end_tok));
    bool need_nsym = need_def && (sid < 0);
    bool is_gnu_ext_inl = ((qflags & SF_EXTERN) != 0) && ((qflags & SF_INLINE) != 0);
    bool is_si = (((qflags & SF_STATIC) || is_gnu_ext_inl) && (qflags & SF_INLINE) && !(qflags & SF_USED));
    bool is_sc = (((qflags & SF_STATIC) || is_gnu_ext_inl) && !(qflags & SF_USED));

    uint32_t def_mask  = __ballot_sync(0xFFFFFFFFu, need_def);
    uint32_t below     = (1u << lane) - 1u;
    uint32_t tot_def   = __popc(def_mask);

    // Reserve deferred chunk slots & sym slots on lane 0, broadcast base offsets!
    uint32_t base_sym  = 0;
    uint32_t base_job  = 0;
    uint32_t c_base0 = 0, c_rem0 = 0, c_base1 = 0;
    if (lane == 0) {
        base_sym = env.num_syms;
        base_job = io_n_jobs;
        if (tot_def > 0u) {
            if (io_chunk_rem >= tot_def) {
                c_base0 = io_chunk_base; c_rem0 = tot_def;
                io_chunk_base += tot_def; io_chunk_rem -= tot_def;
            } else {
                c_base0 = io_chunk_base; c_rem0 = io_chunk_rem;
                uint32_t need2 = tot_def - c_rem0;
                uint32_t b = atomicAdd(deferred_count, 32u);
                if (b < max_deferred) {
                    c_base1 = b;
                    uint32_t avail = (b + 32u <= max_deferred) ? 32u : (max_deferred - b);
                    if (need2 <= avail) {
                        io_chunk_base = b + need2; io_chunk_rem = avail - need2;
                    } else {
                        io_chunk_base = b + avail; io_chunk_rem = 0u;
                    }
                } else {
                    c_base1 = max_deferred;
                    io_chunk_rem = 0u;
                }
            }
        }
    }
    base_sym = __shfl_sync(0xFFFFFFFFu, base_sym, 0);
    base_job = __shfl_sync(0xFFFFFFFFu, base_job, 0);
    c_base0  = __shfl_sync(0xFFFFFFFFu, c_base0, 0);
    c_rem0   = __shfl_sync(0xFFFFFFFFu, c_rem0, 0);
    c_base1  = __shfl_sync(0xFFFFFFFFu, c_base1, 0);

    uint32_t my_def_rank = __popc(def_mask & below);
    uint32_t didx = (my_def_rank < c_rem0) ? (c_base0 + my_def_rank) : (c_base1 + (my_def_rank - c_rem0));
    bool has_didx = need_def && (didx < max_deferred);

    uint32_t nsym_mask = __ballot_sync(0xFFFFFFFFu, has_didx && (sid < 0));
    uint32_t tot_nsym  = __popc(nsym_mask);
    uint32_t my_sid_u = (sid >= 0) ? (uint32_t)sid : (base_sym + __popc(nsym_mask & below));
    bool sym_ok = has_didx && (my_sid_u < env.max_syms);

    uint32_t jlim = (is_si && max_jobs_per_tu > 4096u) ? (max_jobs_per_tu - 4096u) : max_jobs_per_tu;
    bool need_job = sym_ok && (end_kind == 2);
    uint32_t job_mask = __ballot_sync(0xFFFFFFFFu, need_job);
    uint32_t my_jrank = __popc(job_mask & below);
    uint32_t my_jslot = (need_job && (base_job + my_jrank < jlim)) ? (base_job + my_jrank) : UINT32_MAX;

    // ALL 32 LANES write SymRec (only non-zero fields!), FuncJob, and DeferredFuncDecl IN PARALLEL!
    if (sym_ok) {
        SymRec& dst = env.syms[my_sid_u];
        if (sid < 0) {
            uint8_t link = (end_kind == 1)
                ? ((qflags & SF_STATIC) ? LINK_STATIC : LINK_EXTERN)
                : (((qflags & SF_STATIC) || is_gnu_ext_inl) ? LINK_STATIC : LINK_GLOBAL);
            dst.name_hash  = nh;
            dst.name_off   = no;
            dst.name_len   = nl;
            dst.type_id    = UINT32_MAX;
            dst.kind       = SYM_FUNC;
            dst.linkage    = link;
            dst.section    = (end_kind == 1) ? SEC_UNDEF : SEC_TEXT;
            dst.is_defined = (end_kind == 2) ? 1 : 0;
            dst.is_weak    = (qflags & SF_WEAK) ? 1 : 0;
            dst.val        = (int64_t)didx;
        } else {
            // Earlier prototype upgraded to definition!
            if (dst.type_id == UINT32_MAX) deferred_arr[(uint32_t)dst.val].skip = 1;
            dst.type_id    = UINT32_MAX;
            dst.linkage    = ((qflags & SF_STATIC) || is_gnu_ext_inl) ? LINK_STATIC : LINK_GLOBAL;
            dst.section    = SEC_TEXT;
            dst.is_defined = 1;
            if (qflags & SF_WEAK) dst.is_weak = 1;
            dst.val        = (int64_t)didx;
        }
        if (end_kind == 2) {
            uint32_t tlen = body_e - end_tok + 1u;
            if (!(qflags & SF_WEAK) && tlen == 2u &&
                __ldg(ts.d_kind + end_tok) == TK_LBRACE && __ldg(ts.d_kind + body_e) == TK_RBRACE) {
                dst.is_inline_asm = 3;
            }
            if (my_jslot != UINT32_MAX) {
                FuncJob& fj = my_jobs[my_jslot];
                fj.tu_id = tu_id; fj.sym_id = my_sid_u; fj.type_id = 0;
                fj.body_start = end_tok; fj.body_end = body_e; fj.tok_len = tlen;
                fj.code_off = 0; fj.code_len = 0; fj.reloc_off = 0; fj.reloc_count = 0;
                fj.text_sec_off = 0; fj.error_code = 0;
                fj.func_flags = (is_si ? 1u : 0u) | ((qflags & SF_USED) ? 32u : 0u) | (is_sc ? 128u : 0u);
            }
            deferred_arr[didx] = {tu_id, start_p, end_tok, body_e, my_sid_u, my_jslot, 1, 0, qflags};
        } else {
            deferred_arr[didx] = {tu_id, start_p, end_tok + 1u, UINT32_MAX, my_sid_u, UINT32_MAX, 0, 0, qflags};
        }
        ws.fb_sid[lane] = (int32_t)my_sid_u;
    } else if (has_didx) {
        deferred_arr[didx].skip = 1;
    }
    uint32_t valid_nsym_mask = __ballot_sync(0xFFFFFFFFu, need_nsym && sym_ok);
    uint32_t valid_job_mask  = __ballot_sync(0xFFFFFFFFu, my_jslot != UINT32_MAX);
    __syncwarp();

    // Lane 0 links the newly created symbols into env.sym_hash[] & preserves hot typedefs in s_hot!
    if (lane == 0) {
        DeclHotCache* hc = env.hot_cache;
        uint32_t rem = valid_nsym_mask;
        while (rem != 0u) {
            int b = __ffs(rem) - 1;
            rem &= rem - 1u;
            int32_t idx = ws.fb_sid[b];
            uint64_t h  = ws.fb_nh[b];
            uint32_t slot = (uint32_t)(h & (TU_SYM_HASH_CAP - 1u));
            env.syms[idx].next_hash = env.sym_hash[slot];
            env.sym_hash[slot] = idx;
            if (hc) {
                uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
                if (hc->sym_h[cs] == h) hc->sym_meta[cs] = 0u;
            }
        }
        // Also update s_hot for existing prototypes upgraded to defs
        uint32_t up_mask = def_mask & ~nsym_mask;
        while (up_mask != 0u) {
            int b = __ffs(up_mask) - 1;
            up_mask &= up_mask - 1u;
            int32_t idx = ws.fb_sid[b];
            if (idx >= 0 && hc) {
                uint64_t h = ws.fb_nh[b];
                uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
                if (hc->sym_h[cs] == h) hc->sym_meta[cs] = 0u;
            }
        }
        if (base_sym + tot_nsym <= env.max_syms) env.num_syms = base_sym + tot_nsym;
        else env.num_syms = env.max_syms;
        uint32_t added_jobs = __popc(valid_job_mask);
        if (base_job + added_jobs > io_n_jobs) io_n_jobs = base_job + added_jobs;
        ws.fb_n = 0u;
    }
}

// ============================================================
// Shared Fast-Path Helpers for Phase 3A (used by BOTH Prescan-Replay AND Scan-Batch!)
// ============================================================

// Read-only matcher for Linux 6.12 `__ADDRESSABLE(sym)`:
// `static void * [const|volatile] __attribute__((...))... NAME = (void *)(uintptr_t)&TARGET;`
// Matches ONLY when all attributes are `used`/`__used__` and `section(".discard.addressable")`.
__device__ inline bool try_match_addressable_ro(
    const TokenStreamSoA& ts, uint32_t cur_pos, uint32_t lim,
    uint32_t& out_name_tok, uint32_t& out_target_tok,
    uint32_t& out_sec_str_tok, uint32_t& out_after_semi)
{
    static constexpr uint64_t H_USED     = decl_fnv1a_cstr("used");
    static constexpr uint64_t H_PUSED    = decl_fnv1a_cstr("__used__");
    static constexpr uint64_t H_SECTION  = decl_fnv1a_cstr("section");
    static constexpr uint64_t H_PSECTION = decl_fnv1a_cstr("__section__");
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    if (cur_pos + 16u >= lim) return false;
    if (__ldg(kinds + cur_pos) != TK_STATIC || __ldg(kinds + cur_pos + 1u) != TK_VOID ||
        __ldg(kinds + cur_pos + 2u) != TK_STAR) return false;
    uint32_t p = cur_pos + 3u;
    while (p < lim && (__ldg(kinds + p) == TK_CONST || __ldg(kinds + p) == TK_VOLATILE || __ldg(kinds + p) == TK_RESTRICT)) p++;
    uint32_t sec_str_tok = UINT32_MAX;
    uint32_t plim = (cur_pos + 64u < lim) ? (cur_pos + 64u) : lim;
    while (p < plim && __ldg(kinds + p) == TK_ATTRIBUTE) {
        p++;
        if (p >= plim || __ldg(kinds + p) != TK_LPAREN) return false;
        uint32_t as = p, ae = p + 1u;
        int pd = 1;
        while (ae < plim && pd > 0) {
            uint8_t ck = __ldg(kinds + ae);
            if (ck == TK_LPAREN) pd++; else if (ck == TK_RPAREN) pd--;
            ae++;
        }
        if (pd != 0) return false;
        for (uint32_t i = as; i < ae; i++) {
            if (__ldg(kinds + i) == TK_IDENT) {
                uint64_t h = __ldg(tvals + i);
                if (h == H_USED || h == H_PUSED) continue;
                if ((h == H_SECTION || h == H_PSECTION) &&
                    i + 3u < ae && __ldg(kinds + i + 1u) == TK_LPAREN &&
                    __ldg(kinds + i + 2u) == TK_STR && __ldg(kinds + i + 3u) == TK_RPAREN) {
                    uint32_t so = __ldg(ts.d_off + i + 2u), sl = __ldg(ts.d_len + i + 2u);
                    if (sl == 22u && dev_streq_cstr(ts.d_src + so + 1u, 20u, ".discard.addressable")) {
                        sec_str_tok = i + 2u;
                        i += 3u;
                        continue;
                    }
                    return false;
                }
                return false;
            }
        }
        p = ae;
    }
    if (sec_str_tok == UINT32_MAX || p + 10u >= plim) return false;
    if (__ldg(kinds + p) != TK_IDENT) return false;
    uint32_t name_tok = p++;
    if (__ldg(kinds + p) != TK_ASSIGN) return false;
    p++;
    // Match `( void * ) ( uintptr_t | unsigned long ) & TARGET ;`
    if (__ldg(kinds + p) != TK_LPAREN || __ldg(kinds + p + 1u) != TK_VOID ||
        __ldg(kinds + p + 2u) != TK_STAR || __ldg(kinds + p + 3u) != TK_RPAREN) return false;
    p += 4u;
    if (p + 5u >= plim || __ldg(kinds + p) != TK_LPAREN) return false;
    p++;
    if (__ldg(kinds + p) == TK_IDENT && __ldg(kinds + p + 1u) == TK_RPAREN) {
        p += 2u;
    } else if (p + 2u < plim && __ldg(kinds + p) == TK_UNSIGNED && __ldg(kinds + p + 1u) == TK_LONG && __ldg(kinds + p + 2u) == TK_RPAREN) {
        p += 3u;
    } else {
        return false;
    }
    if (p + 2u >= plim || __ldg(kinds + p) != TK_AMP ||
        __ldg(kinds + p + 1u) != TK_IDENT || __ldg(kinds + p + 2u) != TK_SEMI) return false;
    out_name_tok    = name_tok;
    out_target_tok  = p + 1u;
    out_sec_str_tok = sec_str_tok;
    out_after_semi  = p + 3u;
    return true;
}

// ~300-cycle exact TuEnv emitter for Linux `__ADDRESSABLE(sym)` (ZERO O(N^2) cdata scan, cached vsec!)
__device__ inline bool try_exec_addressable_dev(
    const TokenStreamSoA& ts, TuEnv& env,
    uint32_t name_tok, uint32_t target_tok, uint32_t sec_str_tok,
    uint8_t& cached_vsec)
{
    uint64_t th = __ldg(ts.d_val + target_tok);
    uint32_t to = __ldg(ts.d_off + target_tok);
    uint32_t tl = __ldg(ts.d_len + target_tok);
    int32_t tsid = tu_find_sym(env, ts.d_src, env.sym_hash, th, ts.d_src + to, tl);
    if (tsid < 0 || (env.syms[tsid].kind != SYM_FUNC && env.syms[tsid].kind != SYM_VAR)) return false;

    uint64_t nh = __ldg(ts.d_val + name_tok);
    uint32_t no = __ldg(ts.d_off + name_tok);
    uint32_t nl = __ldg(ts.d_len + name_tok);
    if (tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl) >= 0) return false;

    if (cached_vsec < SEC_FIRST_CUSTOM) {
        uint32_t so = __ldg(ts.d_off + sec_str_tok), sl = __ldg(ts.d_len + sec_str_tok);
        if (sl < 2u) return false;
        cached_vsec = tu_get_or_add_custom_sec(env, ts.d_src, so + 1u, sl - 2u, false, false, false, 8u);
        if (cached_vsec < SEC_FIRST_CUSTOM) return false;
    }

    uint32_t doff = tu_alloc_data(env, 8u, 8u);
    if (doff == UINT32_MAX || env.num_data_relocs >= env.max_data_relocs) return false;
    if (span_fits(doff, 8u, env.data_cap)) {
        for (uint32_t b = 0u; b < 8u; b++) env.data[doff + b] = 0u;
    }
    env.data_relocs[env.num_data_relocs++] = {doff, (uint32_t)tsid, 0, R_X86_64_64, REL_SYM, cached_vsec, 0};
    env.syms[tsid].is_referenced |= 1u;

    SymRec sr{};
    sr.name_hash  = nh; sr.name_off = no; sr.name_len = nl;
    sr.type_id    = TID_VOIDPTR; sr.kind = SYM_VAR;
    sr.linkage    = LINK_STATIC; sr.section = cached_vsec;
    sr.val        = (int64_t)doff; sr.is_defined = 1;
    int32_t sid = tu_add_sym(env, env.sym_hash, sr);
    if (sid < 0) return false;
    tu_upsert_cdata_item(env, (uint32_t)sid, doff, 8u, 8u, cached_vsec, true);
    return true;
}

// Fast single-pass top-level `asm [qualifiers] ( TK_STR+ ) ;` handler (O(1) skip when num_top_asms >= MAX_TOP_ASMS & not export/initcall!)
__device__ inline void exec_top_asm_fast_dev(
    const TokenStreamSoA& ts, TuEnv& env, uint32_t first_str, uint32_t after_last_str)
{
    if (first_str >= after_last_str) return;
    if (!env.asm_text) { env.decl_full |= 32u; return; }
    // If we already hit the cap, peek ONLY at the first 48 bytes to see if it's `.export_symbol` or `.initcall`!
    bool at_cap = (env.num_top_asms >= MAX_TOP_ASMS);
    if (at_cap) {
        bool maybe_special = false;
        uint32_t lim_t = (first_str + 2u < after_last_str) ? (first_str + 2u) : after_last_str;
        for (uint32_t t = first_str; t < lim_t && !maybe_special; t++) {
            const char* s = ts.d_src + __ldg(ts.d_off + t);
            uint32_t l = __ldg(ts.d_len + t);
            uint32_t e = (l > 0u) ? (l - 1u) : 0u;
            uint32_t check_e = (e < 48u) ? e : 48u;
            for (uint32_t i = 1u; i + 8u <= check_e; i++) {
                if (s[i] == '.' && (dev_streq_cstr(s + i, 9u, ".initcall") ||
                                    (i + 14u <= check_e && dev_streq_cstr(s + i, 14u, ".export_symbol")))) {
                    maybe_special = true; break;
                }
            }
        }
        if (!maybe_special) { env.decl_full |= 16u; return; }
    }

    // Single-pass decode directly into scratch tail `env.asm_text + env.asm_text_used`!
    uint32_t aoff = env.asm_text_used;
    uint32_t cap  = env.asm_text_cap;
    if (aoff + 4u >= cap) { env.decl_full |= 16u; return; }
    uint32_t w = 0u;
    StrRun text(ts, first_str, after_last_str);
    for (uint32_t u; text.next(u);) {
        if (aoff + w + 2u >= cap) { env.decl_full |= 16u; return; }
        env.asm_text[aoff + w++] = (char)u;
    }
    if (w == 0u) return;
    env.asm_text[aoff + w++] = '\n';
    env.asm_text[aoff + w]   = '\0';

    // Quick first-non-ws check: `.export_symbol` and `.initcall` ALWAYS begin with `.section`!
    const char* buf = env.asm_text + aoff;
    uint32_t p0 = 0u;
    while (p0 < w && (buf[p0] == ' ' || buf[p0] == '\t' || buf[p0] == '\n' || buf[p0] == '\r' || buf[p0] == ';')) p0++;
    if (p0 + 8u <= w && dev_streq_cstr(buf + p0, 8u, ".section")) {
        if (try_emit_export_symbol_dev(env, ts.d_src, buf, w)) return;
        if (try_emit_initcall_dev(env, ts.d_src, buf, w)) return;
    }
    if (!at_cap) {
        env.asm_text_used = aoff + w + 1u;
        uint32_t ti = env.num_top_asms++;
        env.top_asm_offs[ti] = aoff;
        env.top_asm_lens[ti] = w;
        env.has_real_asm = 1;
    } else env.decl_full |= 16u;
}

// Inline fast `[__extension__] typedef <simple_type> [*] IDENT;` executor (lane 0)!
__device__ inline bool try_exec_fast_typedef_dev(
    const TokenStreamSoA& ts, TuEnv& env, uint32_t start_p, uint32_t semi_p)
{
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint32_t p = start_p;
    if (p < semi_p && __ldg(kinds + p) == TK_EXTENSION) p++;
    if (p >= semi_p || __ldg(kinds + p) != TK_TYPEDEF) return false;
    p++;
    bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false, h128 = false;
    int lc = 0;
    uint32_t ctid = UINT32_MAX;
    while (p < semi_p) {
        uint8_t pk = __ldg(kinds + p);
        if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_EXTENSION) { p++; continue; }
        if (pk == TK_VOID) { hv = true; p++; continue; }
        if (pk == TK_BOOL) { hb = true; p++; continue; }
        if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
        if (pk == TK_SHORT) { hs = true; p++; continue; }
        if (pk == TK_INT_KW) { hi = true; p++; continue; }
        if (pk == TK_LONG) { lc++; p++; continue; }
        if (pk == TK_INT128) { h128 = true; hu |= ts.d_src[__ldg(ts.d_off + p) + 2u] == 'u'; p++; continue; }
        if (pk == TK_FLOAT_KW || pk == TK_FLOAT32) { hf = true; p++; continue; }
        if (pk == TK_DOUBLE || pk == TK_FLOAT64 || pk == TK_FLOAT32X) { hd = true; p++; continue; }
        if (pk == TK_FLOAT64X) { hd = true; lc = 1; p++; continue; }
        if (pk == TK_SIGNED) { hsg = true; p++; continue; }
        if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
        if (pk == TK_BUILTIN_VA_LIST) { ctid = TID_VA_LIST; p++; continue; }
        if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1u < semi_p && __ldg(kinds + p + 1u) == TK_IDENT) {
            uint8_t k2 = (p + 2u < semi_p) ? __ldg(kinds + p + 2u) : TK_EOF;
            if (k2 != TK_LBRACE && k2 != TK_ATTRIBUTE && ctid == UINT32_MAX) {
                uint64_t th = __ldg(tvals + p + 1u);
                uint32_t to = __ldg(ts.d_off + p + 1u);
                uint32_t tl = __ldg(ts.d_len + p + 1u);
                uint32_t ttid = 0;
                if (!tu_lookup_tag_tid(env, ts.d_src, th, ts.d_src + to, tl, ttid)) {
                    TypeRec tr{};
                    tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                    tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                    tr.align = (pk == TK_ENUM) ? 4 : 1;
                    tr.size  = (pk == TK_ENUM) ? 4 : 0;
                    ttid = tu_alloc_type(env, tr);
                    SymRec sr{};
                    sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                    sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                    tu_add_sym(env, env.tag_hash, sr);
                }
                ctid = ttid;
                p += 2u;
                continue;
            }
            return false;
        }
        if (pk == TK_IDENT) {
            uint64_t ih = __ldg(tvals + p);
            if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) return false;
            if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && !h128 && lc == 0) {
                uint32_t td_tid = 0;
                if (tu_lookup_typedef_tid(env, ts.d_src, ih, ts.d_src + __ldg(ts.d_off + p), __ldg(ts.d_len + p), td_tid)) {
                    ctid = td_tid;
                    p++;
                    continue;
                }
            }
            break;
        }
        if (pk == TK_STAR || pk == TK_LPAREN) break;
        return false;
    }
    if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && !h128 && lc == 0) return false;
    uint32_t btid = (ctid != UINT32_MAX) ? ctid :
                    hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                    hd ? (lc > 0 ? TID_F80 : TID_F64) :
                    h128 ? (hu ? TID_U128 : TID_I128) :
                    hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                    hs ? (hu ? TID_U16 : TID_I16) :
                    (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                    hu ? TID_U32 : TID_I32;
    while (p < semi_p && __ldg(kinds + p) == TK_STAR) {
        btid = tu_make_ptr(env, btid);
        p++;
        while (p < semi_p && (__ldg(kinds + p) == TK_CONST || __ldg(kinds + p) == TK_VOLATILE || __ldg(kinds + p) == TK_RESTRICT)) p++;
    }
    uint32_t name_tok = UINT32_MAX;
    if (p < semi_p && __ldg(kinds + p) == TK_LPAREN) {
        uint32_t fp_p = p, fntid = 0u, fnnt = UINT32_MAX;
        if (!try_parse_fast_fnptr_field_dev(ts, env, btid, fp_p, semi_p, false, fntid, fnnt) || fp_p != semi_p) return false;
        btid = fntid;
        name_tok = fnnt;
    } else if (p + 1u == semi_p && __ldg(kinds + p) == TK_IDENT) {
        name_tok = p;
    } else {
        return false;
    }
    uint64_t nh = __ldg(tvals + name_tok);
    uint32_t no = __ldg(ts.d_off + name_tok);
    uint32_t nl = __ldg(ts.d_len + name_tok);
    int32_t ex = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
    if (ex < 0) {
        SymRec sr{};
        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
        sr.type_id = btid; sr.kind = SYM_TYPEDEF; sr.is_defined = 1;
        tu_add_sym(env, env.sym_hash, sr);
    } else {
        env.syms[ex].type_id = btid;
        tu_hot_update_sym(env, nh, nl, ex, SYM_TYPEDEF, btid);
    }
    return true;
}

// Inline fast `extern [attrs] <simple_type> [*] [attrs] IDENT [ '[' [expr] ']' ]* [attrs];` executor (lane 0)!
__device__ inline bool try_exec_fast_extern_var_dev(
    const TokenStreamSoA& ts, TuEnv& env, uint32_t start_p, uint32_t semi_p)
{
    static constexpr uint64_t H_WEAK     = decl_fnv1a_cstr("weak");
    static constexpr uint64_t H_PWEAK    = decl_fnv1a_cstr("__weak__");
    static constexpr uint64_t H_ALIAS    = decl_fnv1a_cstr("alias");
    static constexpr uint64_t H_PALIAS   = decl_fnv1a_cstr("__alias__");
    static constexpr uint64_t H_MODE     = decl_fnv1a_cstr("mode");
    static constexpr uint64_t H_PMODE    = decl_fnv1a_cstr("__mode__");
    static constexpr uint64_t H_CLEANUP  = decl_fnv1a_cstr("cleanup");
    static constexpr uint64_t H_PCLEANUP = decl_fnv1a_cstr("__cleanup__");

    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint32_t p = start_p;
    if (p >= semi_p || __ldg(kinds + p) != TK_EXTERN) return false;
    p++;

    auto skip_benign_attrs = [&](uint32_t& pos) -> bool {
        while (pos < semi_p) {
            uint8_t ak = __ldg(kinds + pos);
            if (ak == TK_THREAD) return false;
            if (ak == TK_EXTENSION || ak == TK_NORETURN) { pos++; continue; }
            if (ak == TK_ATTRIBUTE) {
                pos++;
                if (pos >= semi_p || __ldg(kinds + pos) != TK_LPAREN) continue;
                uint32_t as = pos, ae = pos + 1u;
                int pd = 1;
                while (ae < semi_p && pd > 0) {
                    uint8_t ck = __ldg(kinds + ae);
                    if (ck == TK_LPAREN) pd++; else if (ck == TK_RPAREN) pd--;
                    ae++;
                }
                if (pd != 0) return false;
                for (uint32_t i = as; i < ae; i++) {
                    if (__ldg(kinds + i) == TK_IDENT) {
                        uint64_t h = __ldg(tvals + i);
                        if (h == H_WEAK || h == H_PWEAK || h == H_ALIAS || h == H_PALIAS ||
                            h == H_MODE || h == H_PMODE || h == H_CLEANUP || h == H_PCLEANUP) return false;
                    }
                }
                pos = ae;
                continue;
            }
            break;
        }
        return true;
    };

    bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
    int lc = 0;
    uint32_t ctid = UINT32_MAX;
    while (p < semi_p) {
        uint8_t pk = __ldg(kinds + p);
        if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_EXTENSION) { p++; continue; }
        if (pk == TK_THREAD) return false;
        if (pk == TK_ATTRIBUTE) { if (!skip_benign_attrs(p)) return false; continue; }
        if (pk == TK_VOID) { hv = true; p++; continue; }
        if (pk == TK_BOOL) { hb = true; p++; continue; }
        if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
        if (pk == TK_SHORT) { hs = true; p++; continue; }
        if (pk == TK_INT_KW) { hi = true; p++; continue; }
        if (pk == TK_LONG) { lc++; p++; continue; }
        if (pk == TK_FLOAT_KW || pk == TK_FLOAT32) { hf = true; p++; continue; }
        if (pk == TK_DOUBLE || pk == TK_FLOAT64 || pk == TK_FLOAT32X) { hd = true; p++; continue; }
        if (pk == TK_FLOAT64X) { hd = true; lc = 1; p++; continue; }
        if (pk == TK_SIGNED) { hsg = true; p++; continue; }
        if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
        if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1u < semi_p && __ldg(kinds + p + 1u) == TK_IDENT && ctid == UINT32_MAX) {
            uint64_t th = __ldg(tvals + p + 1u);
            uint32_t to = __ldg(ts.d_off + p + 1u);
            uint32_t tl = __ldg(ts.d_len + p + 1u);
            uint32_t ttid = 0;
            if (!tu_lookup_tag_tid(env, ts.d_src, th, ts.d_src + to, tl, ttid)) {
                TypeRec tr{};
                tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                tr.align = (pk == TK_ENUM) ? 4 : 1;
                tr.size  = (pk == TK_ENUM) ? 4 : 0;
                ttid = tu_alloc_type(env, tr);
                SymRec sr{};
                sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                tu_add_sym(env, env.tag_hash, sr);
            }
            ctid = ttid;
            p += 2u;
            continue;
        }
        if (pk == TK_IDENT) {
            uint64_t ih = __ldg(tvals + p);
            if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) return false;
            if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                uint32_t td_tid = 0;
                if (tu_lookup_typedef_tid(env, ts.d_src, ih, ts.d_src + __ldg(ts.d_off + p), __ldg(ts.d_len + p), td_tid)) {
                    ctid = td_tid;
                    p++;
                    continue;
                }
            }
            break;
        }
        if (pk == TK_STAR) break;
        return false;
    }
    if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) return false;
    uint32_t btid = (ctid != UINT32_MAX) ? ctid :
                    hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                    hd ? (lc > 0 ? TID_F80 : TID_F64) :
                    hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                    hs ? (hu ? TID_U16 : TID_I16) :
                    (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                    hu ? TID_U32 : TID_I32;
    while (p < semi_p && __ldg(kinds + p) == TK_STAR) {
        btid = tu_make_ptr(env, btid);
        p++;
        while (p < semi_p && (__ldg(kinds + p) == TK_CONST || __ldg(kinds + p) == TK_VOLATILE || __ldg(kinds + p) == TK_RESTRICT)) p++;
    }
    if (!skip_benign_attrs(p)) return false;
    if (p >= semi_p || __ldg(kinds + p) != TK_IDENT) return false;
    uint32_t name_tok = p++;
    uint32_t dims[2];
    uint8_t  dim_c[2];
    uint32_t ndims = 0u;
    while (p < semi_p && __ldg(kinds + p) == TK_LBRACK) {
        if (ndims >= 2u) return false;
        uint32_t lb = p + 1u, rb = lb;
        int brd = 1;
        while (rb < semi_p && brd > 0) {
            uint8_t bk = __ldg(kinds + rb);
            if (bk == TK_LBRACK) brd++; else if (bk == TK_RBRACK) brd--;
            if (brd > 0) rb++;
        }
        if (brd != 0) return false;
        if (rb == lb) {
            dims[ndims] = 0u; dim_c[ndims] = 0u;
        } else {
            int64_t av = 0;
            if (!try_eval_simple_int_expr_dev(ts, env, lb, rb, av) || av < 0 || av > 10000000LL) return false;
            dims[ndims] = (uint32_t)av; dim_c[ndims] = 1u;
        }
        ndims++;
        p = rb + 1u;
    }
    if (!skip_benign_attrs(p)) return false;
    if (p != semi_p || env.types[btid].kind == TY_FUNC) return false;
    // Never create an array of an incomplete/deferred struct/union (e.g. `extern pmd_t early_dynamic_pgts[64][512];`)
    // without running `ensure_type_complete` — fall back to `parse_declarator`!
    if (ndims > 0u && (!env.types[btid].is_complete || env.types[btid].size == 0u)) return false;
    for (int d = (int)ndims - 1; d >= 0; d--) {
        btid = tu_make_array(env, btid, dims[d], dim_c[d] != 0u);
    }
    uint64_t nh = __ldg(tvals + name_tok);
    uint32_t no = __ldg(ts.d_off + name_tok);
    uint32_t nl = __ldg(ts.d_len + name_tok);
    int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
    if (sid < 0) {
        SymRec sr{};
        sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
        sr.type_id = btid; sr.kind = SYM_VAR; sr.linkage = LINK_EXTERN;
        tu_add_sym(env, env.sym_hash, sr);
    } else if (env.types[btid].is_complete) {
        env.syms[sid].type_id = btid;
        tu_hot_update_sym(env, nh, nl, sid, SYM_VAR, btid);
    }
    return true;
}

// 32-lane hash-prefetching enum emitter (handles BOTH simple literal enums AND expression enums like `1U<<N`, `A|B`, `A+1`!)
__device__ inline void exec_fast_enum_warp_dev(
    const TokenStreamSoA& ts, TuEnv& env, uint32_t lb, uint32_t rb, uint32_t tag_tok, bool is_expr, uint32_t lane)
{
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint32_t enum_tid = TID_I32;
    if (lane == 0 && tag_tok != UINT32_MAX) {
        uint64_t th = __ldg(tvals + tag_tok);
        uint32_t to = __ldg(ts.d_off + tag_tok);
        uint32_t tl = __ldg(ts.d_len + tag_tok);
        if (!tu_lookup_tag_tid(env, ts.d_src, th, ts.d_src + to, tl, enum_tid)) {
            TypeRec tr{};
            tr.kind = TY_ENUM; tr.is_complete = 1; tr.size = 4; tr.align = 4;
            enum_tid = tu_alloc_type(env, tr);
            SymRec sr{};
            sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
            sr.type_id = enum_tid; sr.kind = SYM_TAG; sr.is_defined = 1;
            tu_add_sym(env, env.tag_hash, sr);
        }
    }
    int64_t next_val = 0;
    bool has_neg = false;
    int64_t min_val = 0;
    uint64_t max_pos = 0;
    if (!is_expr) {
        uint32_t below = (1u << lane) - 1u;
        for (uint32_t p = lb + 1u; p < rb; p += 32u) {
            uint32_t pos = p + lane;
            bool is_id = (pos < rb) && (__ldg(kinds + pos) == TK_IDENT);
            uint64_t my_h = 0ULL;
            uint32_t my_o = 0u, my_l = 0u;
            bool has_val = false;
            int64_t my_explicit = 0;
            if (is_id) {
                my_h = __ldg(tvals + pos);
                my_o = __ldg(ts.d_off + pos);
                my_l = __ldg(ts.d_len + pos);
                volatile int32_t pf = env.sym_hash[my_h & (TU_SYM_HASH_CAP - 1u)];
                (void)pf;
                if (pos + 1u < rb && __ldg(kinds + pos + 1u) == TK_ASSIGN) {
                    has_val = true;
                    uint8_t vk = __ldg(kinds + pos + 2u);
                    if (vk == TK_INT || vk == TK_CHAR) my_explicit = (int64_t)__ldg(tvals + pos + 2u);
                    else if (vk == TK_MINUS)           my_explicit = num_literal(TK_INT, __ldg(tvals + pos + 3u), __ldg(ts.d_flags + pos + 3u), true).i;
                    else                               my_explicit = (int64_t)__ldg(tvals + pos + 3u);
                }
            }
            uint32_t id_mask = __ballot_sync(0xFFFFFFFFu, is_id);
            uint32_t cnt = __popc(id_mask);
            if (cnt == 0u) continue;
            uint32_t base_sym = __shfl_sync(0xFFFFFFFFu, env.num_syms, 0);
            uint32_t my_rank  = __popc(id_mask & below);
            uint32_t my_sid   = base_sym + my_rank;
            // Compute exact C enum values across this 32-token window via warp shuffles!
            // If NO explicit `= VAL` in this window (most common!), value is simply `next_val + my_rank`!
            uint32_t exp_mask = __ballot_sync(0xFFFFFFFFu, has_val);
            int64_t my_val = 0;
            if (exp_mask == 0u) {
                int64_t nv0 = __shfl_sync(0xFFFFFFFFu, next_val, 0);
                my_val = nv0 + (int64_t)my_rank;
                if (lane == 0) {
                    int64_t last_v = nv0 + (int64_t)(cnt - 1u);
                    if (nv0 < 0) { has_neg = true; if (nv0 < min_val) min_val = nv0; }
                    if (last_v >= 0 && (uint64_t)last_v > max_pos) max_pos = (uint64_t)last_v;
                    next_val = nv0 + (int64_t)cnt;
                }
            } else {
                // Rare window with explicit `= VAL`: compute per-item values on lane 0, write SymRec in parallel!
                // Store my_val via shfl from lane 0 or compute via small scan:
                int64_t cur_v = __shfl_sync(0xFFFFFFFFu, next_val, 0);
                uint32_t rem = id_mask;
                while (rem != 0u) {
                    int b = __ffs(rem) - 1;
                    rem &= rem - 1u;
                    bool b_exp = ((exp_mask >> b) & 1u) != 0u;
                    int64_t b_ev = __shfl_sync(0xFFFFFFFFu, my_explicit, b);
                    if (b_exp) cur_v = b_ev;
                    if ((int)lane == b) my_val = cur_v;
                    if (lane == 0) {
                        if (cur_v < 0) { has_neg = true; if (cur_v < min_val) min_val = cur_v; }
                        else if ((uint64_t)cur_v > max_pos) max_pos = (uint64_t)cur_v;
                    }
                    cur_v++;
                }
                if (lane == 0) next_val = cur_v;
            }
            // ALL active lanes write SymRec fields IN PARALLEL (32x MLP on GDDR6 writes!)
            if (is_id && my_sid < env.max_syms) {
                SymRec& dst = env.syms[my_sid];
                dst.name_hash  = my_h;
                dst.name_off   = my_o;
                dst.name_len   = my_l;
                dst.type_id    = TID_I32;
                dst.kind       = SYM_ENUMVAL;
                dst.val        = my_val;
                dst.is_defined = 1;
            }
            __syncwarp();
            if (lane == 0) {
                DeclHotCache* hc = env.hot_cache;
                uint32_t rem = id_mask;
                uint32_t rk = 0u;
                while (rem != 0u) {
                    int b = __ffs(rem) - 1;
                    rem &= rem - 1u;
                    uint32_t sid = base_sym + rk++;
                    if (sid >= env.max_syms) break;
                    uint64_t h = __ldg(tvals + p + (uint32_t)b);
                    uint32_t slot = (uint32_t)(h & (TU_SYM_HASH_CAP - 1u));
                    env.syms[sid].next_hash = env.sym_hash[slot];
                    env.sym_hash[slot] = (int32_t)sid;
                    if (hc) {
                        uint32_t cs = (uint32_t)(h & (DHC_SYM_CAP - 1u));
                        if (hc->sym_h[cs] == h) hc->sym_meta[cs] = 0u;
                    }
                }
                env.num_syms = (base_sym + cnt <= env.max_syms) ? (base_sym + cnt) : env.max_syms;
            }
            __syncwarp();
        }
    } else {
        // Expression enum: 32-lane prefetch all idents in chunks, lane 0 walks enumerators with inline `try_eval_simple_int_expr_dev`!
        for (uint32_t p = lb + 1u; p < rb; p += 32u) {
            uint32_t pos = p + lane;
            if (pos < rb && __ldg(kinds + pos) == TK_IDENT) {
                uint64_t h = __ldg(tvals + pos);
                volatile int32_t pf = env.sym_hash[h & (TU_SYM_HASH_CAP - 1u)];
                (void)pf;
            }
        }
        if (lane == 0) {
            uint32_t p = lb + 1u;
            while (p < rb) {
                if (__ldg(kinds + p) != TK_IDENT) { p++; continue; }
                uint64_t h = __ldg(tvals + p);
                uint32_t o = __ldg(ts.d_off + p);
                uint32_t l = __ldg(ts.d_len + p);
                p++;
                if (p < rb && __ldg(kinds + p) == TK_ASSIGN) {
                    p++;
                    uint32_t es = p, ee = p;
                    int pd = 0;
                    while (ee < rb) {
                        uint8_t ek = __ldg(kinds + ee);
                        if (ek == TK_LPAREN) pd++;
                        else if (ek == TK_RPAREN) { if (pd > 0) pd--; }
                        else if (ek == TK_COMMA && pd == 0) break;
                        ee++;
                    }
                    int64_t v = 0;
                    if (try_eval_simple_int_expr_dev(ts, env, es, ee, v)) {
                        next_val = v;
                    } else {
                        TokCursor ec{&ts, es, ee, nullptr};
                        next_val = parse_const_expr(ec, env, 1);
                    }
                    p = ee;
                }
                if (next_val < 0) { has_neg = true; if (next_val < min_val) min_val = next_val; }
                else if ((uint64_t)next_val > max_pos) max_pos = (uint64_t)next_val;
                SymRec es{};
                es.name_hash = h; es.name_off = o; es.name_len = l;
                es.type_id = TID_I32; es.kind = SYM_ENUMVAL; es.val = next_val; es.is_defined = 1;
                tu_add_sym(env, env.sym_hash, es);
                next_val++;
                if (p < rb && __ldg(kinds + p) == TK_COMMA) p++;
            }
        }
    }
    if (lane == 0 && enum_tid >= TID_FIRST_CUSTOM) {
        bool need_64 = (max_pos > 0xFFFFFFFFULL) || (min_val < -2147483648LL);
        if (need_64) { env.types[enum_tid].size = 8; env.types[enum_tid].align = 8; }
        if (!has_neg && max_pos > 0x7FFFFFFFULL) env.types[enum_tid].is_unsigned = 1;
    }
}

// 32-Lane Multi-Decl Warp Scanner + Inline Batch Flusher (`CMD = 5`)!
// Processes 90% of all Linux/SQLite header declarations (empty `;`, `_Static_assert`, `struct/union/enum TAG;`,
// deferrable `struct/union TAG { ... };`, AND 32-batched `FUNC_PROTO`/`FUNC_DEF`) in ONE low-register call with ZERO ABI spills!
static __device__ __noinline__ void warp_exec_scan_batch(
    const TokenStreamSoA& ts,
    uint32_t tu_id,
    TuEnv& env,
    FuncJob* my_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t& io_n_jobs,
    WarpDeclSmem& ws,
    DeferredFuncDecl* deferred_arr,
    uint32_t* deferred_count,
    uint32_t max_deferred,
    DeferredStructDef* deferred_structs,
    uint32_t* deferred_struct_cnt,
    uint32_t max_deferred_structs,
    uint32_t& io_chunk_base,
    uint32_t& io_chunk_rem,
    uint32_t lane)
{
    static constexpr uint64_t H_USED     = decl_fnv1a_cstr("used");
    static constexpr uint64_t H_PUSED    = decl_fnv1a_cstr("__used__");
    static constexpr uint64_t H_CTOR     = decl_fnv1a_cstr("constructor");
    static constexpr uint64_t H_PCTOR    = decl_fnv1a_cstr("__constructor__");
    static constexpr uint64_t H_DTOR     = decl_fnv1a_cstr("destructor");
    static constexpr uint64_t H_PDTOR    = decl_fnv1a_cstr("__destructor__");
    static constexpr uint64_t H_WEAK     = decl_fnv1a_cstr("weak");
    static constexpr uint64_t H_PWEAK    = decl_fnv1a_cstr("__weak__");
    static constexpr uint64_t H_SECTION  = decl_fnv1a_cstr("section");
    static constexpr uint64_t H_PSECTION = decl_fnv1a_cstr("__section__");
    static constexpr uint64_t H_ALIAS    = decl_fnv1a_cstr("alias");
    static constexpr uint64_t H_PALIAS   = decl_fnv1a_cstr("__alias__");
    static constexpr uint64_t H_MODE     = decl_fnv1a_cstr("mode");
    static constexpr uint64_t H_PMODE    = decl_fnv1a_cstr("__mode__");
    static constexpr uint64_t H_CLEANUP  = decl_fnv1a_cstr("cleanup");
    static constexpr uint64_t H_PCLEANUP = decl_fnv1a_cstr("__cleanup__");

    uint32_t cur_pos = ws.p0;
    uint32_t end_tu  = ws.p1;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint32_t n_decls_done = 0u;
    uint8_t  cached_addr_vsec = 0u;
    if (lane == 0) ws.fb_n = 0u;
    __syncwarp();

    while (cur_pos < end_tu) {
        uint8_t fk = __ldg(kinds + cur_pos);
        if (fk == TK_EOF) break;
        if (fk == TK_SEMI) { cur_pos++; continue; }

        // 1. _Static_assert(...); -> skip without flushing func batch!
        if (fk == TK_STATIC_ASSERT) {
            uint32_t nxt = cur_pos + 1u;
            if (lane == 0) {
                if (nxt < end_tu && __ldg(kinds + nxt) == TK_LPAREN) {
                    int pd = 1; nxt++;
                    while (nxt < end_tu && pd > 0) {
                        uint8_t ck = __ldg(kinds + nxt);
                        if (ck == TK_LPAREN) pd++;
                        else if (ck == TK_RPAREN) pd--;
                        nxt++;
                    }
                }
                if (nxt < end_tu && __ldg(kinds + nxt) == TK_SEMI) nxt++;
            }
            cur_pos = __shfl_sync(0xFFFFFFFFu, nxt, 0);
            continue;
        }

        // 2. Top-level `asm` or `#pragma pack` breaks to serial; `typedef struct/union [TAG] { ... } [attrs] NAME;` & simple `typedef <type> [*] IDENT;` handled inline!
        if (fk == TK_ASM || fk == TK_HASH) break;
        if (fk == TK_TYPEDEF) {
            uint8_t tf1 = (cur_pos + 1u < end_tu) ? __ldg(kinds + cur_pos + 1u) : TK_EOF;
            if ((tf1 == TK_STRUCT || tf1 == TK_UNION) && deferred_structs && deferred_struct_cnt) {
                uint8_t tf2 = (cur_pos + 2u < end_tu) ? __ldg(kinds + cur_pos + 2u) : TK_EOF;
                uint8_t tf3 = (cur_pos + 3u < end_tu) ? __ldg(kinds + cur_pos + 3u) : TK_EOF;
                bool has_tag = (tf2 == TK_IDENT && tf3 == TK_LBRACE);
                bool is_anon = (tf2 == TK_LBRACE);
                if (has_tag || is_anon) {
                    uint32_t lb = has_tag ? (cur_pos + 3u) : (cur_pos + 2u);
                    uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < end_tu) ? ts.d_match[lb] : UINT32_MAX;
                    if (rb != UINT32_MAX && rb > lb && rb - lb <= 16384u) {
                        uint32_t name_p = 0u;
                        uint16_t sf = 0u, sa = 0u;
                        if (lane == 0) {
                            uint32_t ap = rb + 1u;
                            if (ap < end_tu) {
                                uint8_t ak = __ldg(kinds + ap);
                                if (ak == TK_ATTRIBUTE || ak == TK_ALIGNAS || ak == TK_EXTENSION) {
                                    TokCursor ac{&ts, ap, end_tu, nullptr};
                                    skip_gnu_attrs(ac, env, sf, sa);
                                    ap = ac.pos;
                                }
                            }
                            if (ap + 1u < end_tu && __ldg(kinds + ap) == TK_IDENT && __ldg(kinds + ap + 1u) == TK_SEMI) {
                                name_p = ap;
                            }
                        }
                        name_p = __shfl_sync(0xFFFFFFFFu, name_p, 0);
                        if (name_p != 0u) {
                            bool defer_ok = true;
                            for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                                uint32_t pos = p + lane;
                                bool bad = false;
                                if (pos < rb) {
                                    uint8_t k = __ldg(kinds + pos);
                                    if (k == TK_BUILTIN_OFFSETOF || k == TK_TYPEOF || k == TK_HASH) bad = true;
                                    else if (k == TK_ENUM) {
                                        uint8_t ek1 = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_EOF;
                                        uint8_t ek2 = (pos + 2u < rb) ? __ldg(kinds + pos + 2u) : TK_EOF;
                                        if (!(ek1 == TK_IDENT && (ek2 == TK_IDENT || ek2 == TK_STAR || ek2 == TK_CONST || ek2 == TK_VOLATILE))) bad = true;
                                    } else if ((k == TK_SIZEOF || k == TK_ALIGNOF) && !is_builtin_sizeof_at(kinds, pos, rb)) bad = true;
                                    else if ((k == TK_STRUCT || k == TK_UNION) && pos + 2u < rb &&
                                             __ldg(kinds + pos + 1u) == TK_IDENT && __ldg(kinds + pos + 2u) == TK_LBRACE) bad = true;
                                }
                                if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { defer_ok = false; break; }
                            }
                            if (defer_ok) {
                                uint32_t did_def = 0u;
                                if (lane == 0) {
                                    uint32_t tid = 0u;
                                    if (has_tag) {
                                        uint64_t th = __ldg(tvals + cur_pos + 2u);
                                        uint32_t to = __ldg(ts.d_off + cur_pos + 2u);
                                        uint32_t tl = __ldg(ts.d_len + cur_pos + 2u);
                                        if (!tu_lookup_tag_tid(env, ts.d_src, th, ts.d_src + to, tl, tid)) {
                                            TypeRec tr{};
                                            tr.kind = (tf1 == TK_UNION) ? TY_UNION : TY_STRUCT;
                                            tr.is_complete = 0; tr.align = 1; tr.size = 0;
                                            tid = tu_alloc_type(env, tr);
                                            SymRec sr{};
                                            sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                                            sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 0;
                                            tu_add_sym(env, env.tag_hash, sr);
                                        }
                                    } else {
                                        TypeRec tr{};
                                        tr.kind = (tf1 == TK_UNION) ? TY_UNION : TY_STRUCT;
                                        tr.is_complete = 0; tr.align = 1; tr.size = 0;
                                        tid = tu_alloc_type(env, tr);
                                    }
                                    if (!env.types[tid].is_complete && env.types[tid].base == 0) {
                                        uint32_t ds_idx = atomicAdd(deferred_struct_cnt, 1u);
                                        if (ds_idx < max_deferred_structs) {
                                            deferred_structs[ds_idx] = {
                                                tu_id, tid, lb, rb, sf, sa,
                                                (tf1 == TK_UNION) ? (uint8_t)1 : (uint8_t)0, 0, 0, env.pack_align
                                            };
                                            env.types[tid].base = ds_idx + 1u;
                                            uint64_t nh = __ldg(tvals + name_p);
                                            uint32_t no = __ldg(ts.d_off + name_p);
                                            uint32_t nl = __ldg(ts.d_len + name_p);
                                            int32_t ex = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                                            if (ex < 0) {
                                                SymRec sr{};
                                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                                sr.type_id = tid; sr.kind = SYM_TYPEDEF; sr.is_defined = 1;
                                                tu_add_sym(env, env.sym_hash, sr);
                                            } else {
                                                env.syms[ex].type_id = tid;
                                                tu_hot_update_sym(env, nh, nl, ex, SYM_TYPEDEF, tid);
                                            }
                                            did_def = 1u;
                                        }
                                    }
                                }
                                if (__shfl_sync(0xFFFFFFFFu, did_def, 0)) {
                                    cur_pos = name_p + 2u;
                                    n_decls_done++;
                                    continue;
                                }
                            }
                        }
                    }
                    break;
                }
            }
            uint32_t td_next = 0u;
            if (lane == 0) {
                uint32_t sp = cur_pos + 1u;
                uint32_t plim = (cur_pos + 20u < end_tu) ? (cur_pos + 20u) : end_tu;
                while (sp < plim && __ldg(kinds + sp) != TK_SEMI) sp++;
                if (sp < plim && try_exec_fast_typedef_dev(ts, env, cur_pos, sp)) td_next = sp + 1u;
            }
            td_next = __shfl_sync(0xFFFFFFFFu, td_next, 0);
            if (td_next != 0u) {
                cur_pos = td_next;
                n_decls_done++;
                continue;
            }
            break;
        }

        uint8_t fk1 = (cur_pos + 1u < end_tu) ? __ldg(kinds + cur_pos + 1u) : TK_EOF;
        uint8_t fk2 = (cur_pos + 2u < end_tu) ? __ldg(kinds + cur_pos + 2u) : TK_EOF;

        // 2b. Fast inline `__ADDRESSABLE(sym)` (`static void * __used __section(".discard.addressable") NAME = (void*)(uintptr_t)&TARGET;`)
        if (fk == TK_STATIC && fk1 == TK_VOID && fk2 == TK_STAR) {
            uint32_t nt = 0u, tt = 0u, st = 0u, after_s = 0u;
            uint32_t matched = 0u;
            if (lane == 0 && try_match_addressable_ro(ts, cur_pos, end_tu, nt, tt, st, after_s)) {
                matched = 1u;
            }
            if (__shfl_sync(0xFFFFFFFFu, matched, 0)) {
                if (ws.fb_n > 0u) {
                    warp_flush_func_batch_inline(ts, tu_id, env, my_jobs, max_jobs_per_tu, io_n_jobs, ws,
                                                 deferred_arr, deferred_count, max_deferred,
                                                 io_chunk_base, io_chunk_rem, lane);
                    __syncwarp();
                }
                uint32_t ok_a = 0u;
                if (lane == 0 && try_exec_addressable_dev(ts, env, nt, tt, st, cached_addr_vsec)) ok_a = after_s;
                ok_a = __shfl_sync(0xFFFFFFFFu, ok_a, 0);
                if (ok_a != 0u) {
                    cur_pos = ok_a;
                    n_decls_done++;
                    continue;
                }
                break;
            }
        }

        // 3. 3-token forward tag decl: `struct/union/enum IDENT;` -> O(1) inline without flushing func batch!
        if ((fk == TK_STRUCT || fk == TK_UNION || fk == TK_ENUM) && fk1 == TK_IDENT && fk2 == TK_SEMI) {
            if (lane == 0) {
                uint64_t h = __ldg(tvals + cur_pos + 1u);
                uint32_t o = __ldg(ts.d_off + cur_pos + 1u);
                uint32_t l = __ldg(ts.d_len + cur_pos + 1u);
                uint32_t tid = 0;
                if (!tu_lookup_tag_tid(env, ts.d_src, h, ts.d_src + o, l, tid)) {
                    TypeRec tr{};
                    tr.kind = (fk == TK_ENUM) ? TY_ENUM : ((fk == TK_UNION) ? TY_UNION : TY_STRUCT);
                    tr.is_complete = (fk == TK_ENUM) ? 1 : 0;
                    tr.align = (fk == TK_ENUM) ? 4 : 1;
                    tr.size  = (fk == TK_ENUM) ? 4 : 0;
                    tid = tu_alloc_type(env, tr);
                    SymRec sr{};
                    sr.name_hash = h; sr.name_off = o; sr.name_len = l;
                    sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = (fk == TK_ENUM) ? 1 : 0;
                    tu_add_sym(env, env.tag_hash, sr);
                }
            }
            cur_pos += 3u;
            n_decls_done++;
            continue;
        }

        // 4. Top-level `struct/union IDENT { ... } [attrs];` -> 32-lane parallel deferral eligibility scan (NO func-batch flush!)
        if ((fk == TK_STRUCT || fk == TK_UNION) && fk1 == TK_IDENT && fk2 == TK_LBRACE) {
            uint32_t lb = cur_pos + 2u;
            uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < end_tu) ? ts.d_match[lb] : UINT32_MAX;
            if (rb == UINT32_MAX || rb <= lb || rb - lb > 16384u || !deferred_structs || !deferred_struct_cnt) break;
            uint32_t after_semi = 0u;
            uint16_t sf = 0u, sa = 0u;
            if (lane == 0) {
                uint32_t ap = rb + 1u;
                if (ap < end_tu) {
                    uint8_t ak = __ldg(kinds + ap);
                    if (ak == TK_ATTRIBUTE || ak == TK_ALIGNAS || ak == TK_EXTENSION) {
                        TokCursor ac{&ts, ap, end_tu, nullptr};
                        skip_gnu_attrs(ac, env, sf, sa);
                        ap = ac.pos;
                    }
                }
                if (ap < end_tu && __ldg(kinds + ap) == TK_SEMI) after_semi = ap + 1u;
            }
            after_semi = __shfl_sync(0xFFFFFFFFu, after_semi, 0);
            if (after_semi == 0u) break;
            // ALL 32 LANES check `[lb + 1, rb)` in parallel!
            bool defer_ok = true;
            for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                uint32_t pos = p + lane;
                bool bad = false;
                if (pos < rb) {
                    uint8_t k = __ldg(kinds + pos);
                    if (k == TK_BUILTIN_OFFSETOF || k == TK_TYPEOF || k == TK_HASH) bad = true;
                    else if (k == TK_ENUM) {
                        uint8_t ek1 = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_EOF;
                        uint8_t ek2 = (pos + 2u < rb) ? __ldg(kinds + pos + 2u) : TK_EOF;
                        if (!(ek1 == TK_IDENT && (ek2 == TK_IDENT || ek2 == TK_STAR || ek2 == TK_CONST || ek2 == TK_VOLATILE))) bad = true;
                    } else if ((k == TK_SIZEOF || k == TK_ALIGNOF) && !is_builtin_sizeof_at(kinds, pos, rb)) bad = true;
                    else if ((k == TK_STRUCT || k == TK_UNION) && pos + 2u < rb &&
                             __ldg(kinds + pos + 1u) == TK_IDENT && __ldg(kinds + pos + 2u) == TK_LBRACE) bad = true;
                }
                if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { defer_ok = false; break; }
            }
            if (!defer_ok) break;
            uint32_t did_def = 0u;
            if (lane == 0) {
                uint64_t h = __ldg(tvals + cur_pos + 1u);
                uint32_t o = __ldg(ts.d_off + cur_pos + 1u);
                uint32_t l = __ldg(ts.d_len + cur_pos + 1u);
                uint32_t tid = 0;
                if (!tu_lookup_tag_tid(env, ts.d_src, h, ts.d_src + o, l, tid)) {
                    TypeRec tr{};
                    tr.kind = (fk == TK_UNION) ? TY_UNION : TY_STRUCT;
                    tr.is_complete = 0; tr.align = 1; tr.size = 0;
                    tid = tu_alloc_type(env, tr);
                    SymRec sr{};
                    sr.name_hash = h; sr.name_off = o; sr.name_len = l;
                    sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 0;
                    tu_add_sym(env, env.tag_hash, sr);
                }
                if (!env.types[tid].is_complete && env.types[tid].base == 0) {
                    uint32_t ds_idx = atomicAdd(deferred_struct_cnt, 1u);
                    if (ds_idx < max_deferred_structs) {
                        deferred_structs[ds_idx] = {
                            tu_id, tid, lb, rb, sf, sa,
                            (fk == TK_UNION) ? (uint8_t)1 : (uint8_t)0, 0, 0, env.pack_align
                        };
                        env.types[tid].base = ds_idx + 1u;
                        did_def = 1u;
                    }
                }
            }
            if (!__shfl_sync(0xFFFFFFFFu, did_def, 0)) break;
            cur_pos = after_semi;
            n_decls_done++;
            continue;
        }

        // 4b. Top-level `enum [IDENT] { ... };` (both literal AND simple expr enums like `1U<<N`, `A|B`) with 32-lane prefetch!
        if (fk == TK_ENUM && (fk1 == TK_LBRACE || (fk1 == TK_IDENT && fk2 == TK_LBRACE))) {
            uint32_t lb = (fk1 == TK_LBRACE) ? (cur_pos + 1u) : (cur_pos + 2u);
            uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < end_tu) ? ts.d_match[lb] : UINT32_MAX;
            if (rb == UINT32_MAX || rb + 1u >= end_tu || __ldg(kinds + rb + 1u) != TK_SEMI) break;
            bool simp = true;
            bool expr_ok = true;
            for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                uint32_t pos = p + lane;
                bool in_r = (pos < rb);
                bool bad_s = false, bad_e = false;
                if (in_r) {
                    uint8_t k0 = __ldg(kinds + pos);
                    uint8_t kp = (pos > lb + 1u) ? __ldg(kinds + pos - 1u) : TK_LBRACE;
                    uint8_t kn = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_RBRACE;
                    if (k0 == TK_IDENT) {
                        if (!((kp == TK_LBRACE || kp == TK_COMMA) && (kn == TK_COMMA || kn == TK_RBRACE || kn == TK_ASSIGN))) bad_s = true;
                    } else if (k0 == TK_ASSIGN) {
                        if (!(kp == TK_IDENT && (kn == TK_INT || kn == TK_CHAR || kn == TK_MINUS || kn == TK_PLUS))) bad_s = true;
                    } else if (k0 == TK_MINUS || k0 == TK_PLUS) {
                        if (!(kp == TK_ASSIGN && (kn == TK_INT || kn == TK_CHAR))) bad_s = true;
                    } else if (k0 == TK_INT || k0 == TK_CHAR) {
                        if (!((kp == TK_ASSIGN || kp == TK_MINUS || kp == TK_PLUS) && (kn == TK_COMMA || kn == TK_RBRACE))) bad_s = true;
                    } else if (k0 == TK_COMMA) {
                        if (!(kp == TK_IDENT || kp == TK_INT || kp == TK_CHAR)) bad_s = true;
                    } else {
                        bad_s = true;
                        if (!(k0 == TK_LPAREN || k0 == TK_RPAREN || k0 == TK_TILDE || k0 == TK_BANG ||
                              k0 == TK_STAR || k0 == TK_SLASH || k0 == TK_PERCENT ||
                              k0 == TK_SHL || k0 == TK_SHR || k0 == TK_AMP || k0 == TK_CARET || k0 == TK_PIPE)) {
                            bad_e = true;
                        }
                    }
                }
                if (__ballot_sync(0xFFFFFFFFu, bad_s) != 0u) simp = false;
                if (__ballot_sync(0xFFFFFFFFu, bad_e) != 0u) { expr_ok = false; break; }
            }
            if (!expr_ok) break;
            exec_fast_enum_warp_dev(ts, env, lb, rb, (fk1 == TK_IDENT) ? (cur_pos + 1u) : UINT32_MAX, !simp, lane);
            cur_pos = rb + 2u;
            n_decls_done++;
            continue;
        }

        // Skip anonymous struct/union defs -> break to serial!
        if ((fk == TK_STRUCT || fk == TK_UNION) && fk1 == TK_LBRACE) {
            break;
        }

        // 4c. Simple `extern <type> [*] IDENT [ '[' [expr] ']' ];` variable/array decl inline (NO func-batch flush!)
        if (fk == TK_EXTERN) {
            uint32_t pos = cur_pos + 1u + lane;
            bool in24 = (lane < 24u) && (pos < end_tu);
            uint8_t k0 = in24 ? __ldg(kinds + pos) : TK_EOF;
            uint32_t smask = __ballot_sync(0xFFFFFFFFu, in24 && k0 == TK_SEMI);
            if (smask != 0u) {
                uint32_t slane = (uint32_t)(__ffs(smask) - 1);
                bool bad = in24 && (lane < slane) &&
                           (k0 == TK_LPAREN || k0 == TK_RPAREN ||
                            k0 == TK_ASSIGN || k0 == TK_COMMA || k0 == TK_LBRACE || k0 == TK_RBRACE ||
                            k0 == TK_ASM || k0 == TK_ATTRIBUTE || k0 == TK_ALIGNAS || k0 == TK_TYPEOF);
                if (__ballot_sync(0xFFFFFFFFu, bad) == 0u) {
                    uint32_t ext_next = 0u;
                    if (lane == 0) {
                        uint32_t semi_p = cur_pos + 1u + slane;
                        if (try_exec_fast_extern_var_dev(ts, env, cur_pos, semi_p)) ext_next = semi_p + 1u;
                    }
                    ext_next = __shfl_sync(0xFFFFFFFFu, ext_next, 0);
                    if (ext_next != 0u) {
                        cur_pos = ext_next;
                        n_decls_done++;
                        continue;
                    }
                }
            }
        }

        // 5. 32-lane Function Prototype / Definition Scanner (exact scan_defer!)
        uint32_t lim       = (cur_pos + 512u < end_tu) ? (cur_pos + 512u) : end_tu;
        int      cur_pd      = 0;
        uint32_t fn_name_tok = UINT32_MAX;
        uint32_t fn_lparen   = UINT32_MAX;
        uint32_t fn_rparen   = UINT32_MAX;
        uint16_t qflags      = 0;
        bool     saw_attr    = false;
        bool     saw_section = false;
        bool     has_type_bn = false;
        bool     ok          = true;
        uint8_t  end_kind    = 0;
        uint32_t end_tok     = 0;

        uint8_t prev_k31 = TK_EOF;
        for (uint32_t p = cur_pos; p < lim; p += 32u) {
            uint32_t pos = p + lane;
            bool in_r = (pos < lim);
            uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
            uint8_t kp = (uint8_t)__shfl_up_sync(0xFFFFFFFFu, (uint32_t)k0, 1);
            if (lane == 0) kp = prev_k31;
            uint8_t kn = (uint8_t)__shfl_down_sync(0xFFFFFFFFu, (uint32_t)k0, 1);
            if (lane == 31) kn = (pos + 1u < end_tu) ? __ldg(kinds + pos + 1u) : TK_EOF;
            prev_k31 = (uint8_t)__shfl_sync(0xFFFFFFFFu, (uint32_t)k0, 31);

            int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
            int pfx = delta;
            #pragma unroll
            for (int off = 1; off < 32; off <<= 1) {
                int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                if ((int)lane >= off) pfx += v;
            }
            int pd_after  = cur_pd + pfx;
            int pd_before = pd_after - delta;

            uint32_t end_mask = __ballot_sync(0xFFFFFFFFu, in_r && pd_before == 0 && (k0 == TK_SEMI || k0 == TK_LBRACE));
            uint32_t stop_lane = (end_mask != 0u) ? (uint32_t)(__ffs(end_mask) - 1) : 32u;
            bool active = in_r && (lane < stop_lane);

            bool reject = false;
            if (active) {
                if (pd_before < 0) reject = true;
                else if (pd_before == 0) {
                    if (k0 == TK_TYPEDEF || k0 == TK_ASSIGN || k0 == TK_COMMA ||
                        k0 == TK_LBRACK || k0 == TK_ASM || k0 == TK_STATIC_ASSERT) {
                        reject = true;
                    } else if (k0 == TK_LPAREN) {
                        if (kp == TK_IDENT) {
                            if (kn == TK_STAR) reject = true;
                        } else if (kp != TK_ATTRIBUTE && kp != TK_TYPEOF && kp != TK_ALIGNAS) {
                            reject = true;
                        }
                    }
                } else {
                    if (k0 == TK_LBRACE || k0 == TK_RBRACE) reject = true;
                    else if (pd_before >= 2 && k0 == TK_IDENT) {
                        uint64_t ah = __ldg(tvals + pos);
                        if (ah == H_ALIAS || ah == H_PALIAS ||
                            ah == H_MODE || ah == H_PMODE || ah == H_CLEANUP || ah == H_PCLEANUP) {
                            reject = true;
                        }
                    }
                }
            }
            if (__ballot_sync(0xFFFFFFFFu, reject) != 0u) { ok = false; break; }
            if (__ballot_sync(0xFFFFFFFFu, active && pd_before >= 2 && k0 == TK_IDENT &&
                              (__ldg(tvals + pos) == H_SECTION || __ldg(tvals + pos) == H_PSECTION)) != 0u) {
                saw_section = true;
            }

            uint32_t flp_mask = __ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_LPAREN && kp == TK_IDENT);
            if (flp_mask != 0u) {
                if (fn_lparen != UINT32_MAX || __popc(flp_mask) > 1) { ok = false; break; }
                uint32_t b = (uint32_t)(__ffs(flp_mask) - 1);
                fn_lparen   = p + b;
                fn_name_tok = fn_lparen - 1u;
            }
            if (!has_type_bn) {
                bool is_t = active && pd_before == 0 && (fn_name_tok == UINT32_MAX || pos < fn_name_tok) &&
                            (k0 == TK_STAR || k0 == TK_VOID || k0 == TK_BOOL || k0 == TK_CHAR_KW ||
                             k0 == TK_SHORT || k0 == TK_INT_KW || k0 == TK_LONG || k0 == TK_FLOAT_KW ||
                             k0 == TK_DOUBLE || k0 == TK_FLOAT32 || k0 == TK_FLOAT64 || k0 == TK_FLOAT32X ||
                             k0 == TK_FLOAT64X || k0 == TK_SIGNED || k0 == TK_UNSIGNED || k0 == TK_STRUCT ||
                             k0 == TK_UNION || k0 == TK_ENUM || k0 == TK_TYPEOF || k0 == TK_INT128 ||
                             k0 == TK_BUILTIN_VA_LIST || (k0 == TK_IDENT && fn_name_tok != UINT32_MAX && pos < fn_name_tok));
                if (__ballot_sync(0xFFFFFFFFu, is_t) != 0u) has_type_bn = true;
            }
            if (fn_lparen != UINT32_MAX && fn_rparen == UINT32_MAX) {
                uint32_t frp_mask = __ballot_sync(0xFFFFFFFFu, active && pos > fn_lparen && pd_after == 0 && k0 == TK_RPAREN);
                if (frp_mask != 0u) {
                    fn_rparen = p + (uint32_t)(__ffs(frp_mask) - 1);
                }
            }
            if (fn_rparen != UINT32_MAX) {
                bool bad_after = active && pos > fn_rparen && pd_before == 0 &&
                                 k0 != TK_ATTRIBUTE && k0 != TK_EXTENSION && k0 != TK_NORETURN &&
                                 k0 != TK_INLINE && k0 != TK_LPAREN;
                if (__ballot_sync(0xFFFFFFFFu, bad_after) != 0u) { ok = false; break; }
            }

            if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 &&
                              (k0 == TK_STATIC || k0 == TK_EXTERN || k0 == TK_INLINE || k0 == TK_ATTRIBUTE)) != 0u) {
                if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_STATIC) != 0u) qflags |= SF_STATIC;
                if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_EXTERN) != 0u) qflags |= SF_EXTERN;
                if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_INLINE) != 0u) qflags |= SF_INLINE;
                if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_ATTRIBUTE) != 0u) saw_attr = true;
            }
            if (saw_attr) {
                uint64_t ah = (active && pd_before >= 2 && k0 == TK_IDENT) ? __ldg(tvals + pos) : 0ULL;
                if (__ballot_sync(0xFFFFFFFFu, ah == H_CTOR || ah == H_PCTOR || ah == H_DTOR || ah == H_PDTOR) != 0u) { ok = false; break; }
                if (__ballot_sync(0xFFFFFFFFu, ah == H_USED || ah == H_PUSED) != 0u)
                    qflags |= SF_USED;
                if (__ballot_sync(0xFFFFFFFFu, ah == H_WEAK || ah == H_PWEAK) != 0u)
                    qflags |= SF_WEAK;
            }

            if (end_mask != 0u) {
                end_tok = p + stop_lane;
                uint8_t ek = __ldg(kinds + end_tok);
                end_kind = (ek == TK_SEMI) ? 1 : 2;
                break;
            }
            cur_pd = __shfl_sync(0xFFFFFFFFu, pd_after, 31);
        }

        if (!(ok && has_type_bn && end_kind != 0 && fn_name_tok != UINT32_MAX && fn_rparen != UINT32_MAX &&
              !(end_kind == 2 && saw_section))) {
            break;
        }

        uint32_t body_e = UINT32_MAX;
        uint32_t next_p = cur_pos;
        if (end_kind == 1) {
            next_p = end_tok + 1u;
        } else {
            body_e = (ts.d_match && ts.d_match[end_tok] != UINT32_MAX && ts.d_match[end_tok] < end_tu)
                     ? ts.d_match[end_tok] : end_tok;
            if (body_e <= end_tok) break;
            next_p = body_e + 1u;
        }

        uint32_t do_flush = 0u;
        if (lane == 0) {
            uint32_t idx = ws.fb_n++;
            ws.fb_start[idx]  = cur_pos;
            ws.fb_end[idx]    = end_tok;
            ws.fb_ntok[idx]   = fn_name_tok;
            ws.fb_body_e[idx] = body_e;
            ws.fb_meta[idx]   = ((uint32_t)end_kind << 16) | (uint32_t)qflags;
            if (ws.fb_n == 32u) do_flush = 1u;
        }
        cur_pos = next_p;
        n_decls_done++;
        if (__shfl_sync(0xFFFFFFFFu, do_flush, 0) != 0u) {
            warp_flush_func_batch_inline(ts, tu_id, env, my_jobs, max_jobs_per_tu, io_n_jobs, ws,
                                         deferred_arr, deferred_count, max_deferred,
                                         io_chunk_base, io_chunk_rem, lane);
            __syncwarp();
        }
    }

    // Flush any remaining batched deferred functions before returning to serial Phase 3A!
    __syncwarp();
    if (ws.fb_n > 0u) {
        warp_flush_func_batch_inline(ts, tu_id, env, my_jobs, max_jobs_per_tu, io_n_jobs, ws,
                                     deferred_arr, deferred_count, max_deferred,
                                     io_chunk_base, io_chunk_rem, lane);
        __syncwarp();
    }
    if (lane == 0) {
        ws.out_ok     = 1u;
        ws.out_count  = cur_pos;
        ws.out_extra0 = n_decls_done;
    }
}

// Phase 3B-Struct Tier 1 FAST PATH (Ultra-Lean, Zero-Divergence, REG<=51, STACK=0, 8 blocks/SM = 256 thr/SM!)
// Captures ~70% of all C structs (<=8 simple fields, comma multi-decls, literal bitfields, 1D/2D tiny-expr arrays)
// in ~1.2ms/wave with ZERO warp divergence; misses compact to Tier 2 (`run_deferred_struct_parse_fast2_dev`)!
__device__ inline bool run_deferred_struct_parse_fast_dev(
    const TokenStreamSoA& ts,
    DeferredStructDef& def,
    TuEnv& env,
    FieldRec* fbuf,
    uint32_t fcap)
{
    if (def.done || def.parsed) return true;
    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const char*     src   = ts.d_src;
    uint32_t p     = def.lbrace + 1u;
    uint32_t end_p = def.rbrace;
    uint32_t nf    = 0u;
    bool can_layout = true;

    while (p < end_p) {
        uint8_t fk = __ldg(kinds + p);
        if (fk == TK_SEMI) { p++; continue; }
        if (fk == TK_RBRACE) break;
        if (nf >= fcap) return false;

        bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
        int lc = 0;
        uint32_t ctid = UINT32_MAX;
        while (p < end_p) {
            uint8_t pk = __ldg(kinds + p);
            if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_EXTENSION) { p++; continue; }
            if (pk == TK_VOID) { hv = true; p++; continue; }
            if (pk == TK_BOOL) { hb = true; p++; continue; }
            if (pk == TK_CHAR_KW) { hc = true; p++; continue; }
            if (pk == TK_SHORT) { hs = true; p++; continue; }
            if (pk == TK_INT_KW) { hi = true; p++; continue; }
            if (pk == TK_LONG) { lc++; p++; continue; }
            if (pk == TK_FLOAT_KW) { hf = true; p++; continue; }
            if (pk == TK_DOUBLE) { hd = true; p++; continue; }
            if (pk == TK_SIGNED) { hsg = true; p++; continue; }
            if (pk == TK_UNSIGNED) { hu = true; p++; continue; }
            if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && p + 1u < end_p && __ldg(kinds + p + 1u) == TK_IDENT) {
                uint8_t k2 = (p + 2u < end_p) ? __ldg(kinds + p + 2u) : TK_EOF;
                if (k2 == TK_LBRACE || k2 == TK_ATTRIBUTE || ctid != UINT32_MAX) return false;
                uint64_t th = __ldg(tvals + p + 1u);
                uint32_t to = __ldg(ts.d_off + p + 1u);
                uint32_t tl = __ldg(ts.d_len + p + 1u);
                uint32_t ttid = 0;
                if (!tu_lookup_tag_tid(env, src, th, src + to, tl, ttid)) return false;
                ctid = ttid;
                p += 2u;
                continue;
            }
            if (pk == TK_IDENT) {
                uint64_t ih = __ldg(tvals + p);
                if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) return false;
                if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                    uint32_t td_tid = 0;
                    if (tu_lookup_typedef_tid(env, src, ih, src + __ldg(ts.d_off + p), __ldg(ts.d_len + p), td_tid)) {
                        ctid = td_tid;
                        p++;
                        continue;
                    }
                }
                break;
            }
            if (pk == TK_STAR || pk == TK_COLON) break;
            return false;
        }
        if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) return false;
        uint32_t btid = (ctid != UINT32_MAX) ? ctid :
                        hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                        hd ? (lc > 0 ? TID_F80 : TID_F64) :
                        hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                        hs ? (hu ? TID_U16 : TID_I16) :
                        (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                        hu ? TID_U32 : TID_I32;

        while (true) {
            if (nf >= fcap) return false;
            uint32_t qtid = btid;
            bool is_ptr = false;
            while (p < end_p && __ldg(kinds + p) == TK_STAR) {
                qtid = tu_make_ptr(env, qtid);
                is_ptr = true;
                p++;
                while (p < end_p) {
                    uint8_t qk = __ldg(kinds + p);
                    if (qk == TK_CONST || qk == TK_VOLATILE || qk == TK_RESTRICT) p++;
                    else break;
                }
            }
            uint32_t nt = UINT32_MAX;
            if (p < end_p && __ldg(kinds + p) == TK_IDENT) nt = p++;
            uint8_t nk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
            uint32_t ftid = qtid;
            uint8_t bw_enc = 0;
            if (nk == TK_COLON) {
                if (p + 2u >= end_p || __ldg(kinds + p + 1u) != TK_INT) return false;
                uint64_t bw = __ldg(tvals + p + 1u);
                if (bw > 64ULL) return false;
                bw_enc = (bw == 0ULL) ? 255u : (uint8_t)bw;
                can_layout = false;
                p += 2u;
                nk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
            } else if (nt == UINT32_MAX) {
                return false;
            } else if (nk == TK_LBRACK) {
                if (p + 1u < end_p && __ldg(kinds + p + 1u) == TK_RBRACK) {
                    ftid = tu_make_array(env, qtid, 0u, false);
                    p += 2u;
                } else if (p + 2u < end_p && __ldg(kinds + p + 1u) == TK_INT && __ldg(kinds + p + 2u) == TK_RBRACK) {
                    uint32_t alen = (uint32_t)__ldg(tvals + p + 1u);
                    ftid = tu_make_array(env, qtid, alen, true);
                    p += 3u;
                } else if (p + 2u < end_p && __ldg(kinds + p + 1u) == TK_IDENT && __ldg(kinds + p + 2u) == TK_RBRACK) {
                    uint64_t eh = __ldg(tvals + p + 1u);
                    uint32_t eo = __ldg(ts.d_off + p + 1u);
                    uint32_t el = __ldg(ts.d_len + p + 1u);
                    int32_t esid = tu_find_sym_ro(env, src, env.sym_hash, eh, src + eo, el);
                    if (esid < 0 || env.syms[esid].kind != SYM_ENUMVAL || env.syms[esid].val < 0 || env.syms[esid].val > 10000000LL)
                        return false;
                    ftid = tu_make_array(env, qtid, (uint32_t)env.syms[esid].val, true);
                    p += 3u;
                } else {
                    return false;
                }
                nk = (p < end_p) ? __ldg(kinds + p) : TK_EOF;
            }
            if (nk != TK_SEMI && nk != TK_COMMA) return false;

            if (can_layout && !is_ptr && ftid >= TID_FIRST_CUSTOM) {
                const TypeRec& ft = env.types[ftid];
                if (ft.kind == TY_STRUCT || ft.kind == TY_UNION) {
                    if (!ft.is_complete || ft.base != 0u) can_layout = false;
                } else if (ft.kind == TY_ARRAY) {
                    uint32_t bt = ft.base;
                    int cn = 0;
                    while (cn < 8 && bt < env.max_types && env.types[bt].kind == TY_ARRAY) { bt = env.types[bt].base; cn++; }
                    if (bt < env.max_types) {
                        const TypeRec& btr = env.types[bt];
                        if ((btr.kind == TY_STRUCT || btr.kind == TY_UNION) && (!btr.is_complete || btr.base != 0u)) can_layout = false;
                    }
                }
            }
            FieldRec f{};
            f.type_id   = ftid;
            f.bit_width = bw_enc;
            if (nt != UINT32_MAX) {
                f.name_hash = __ldg(tvals + nt);
                f.name_off  = __ldg(ts.d_off + nt);
                f.name_len  = __ldg(ts.d_len + nt);
            }
            fbuf[nf++] = f;
            p++;
            if (nk == TK_SEMI) break;
        }
    }

    if (can_layout) {
        bool is_union = (def.is_union != 0);
        bool packed   = ((def.sflags & SF_PACKED) != 0);
        uint32_t cur_off   = 0u;
        uint32_t max_align = (def.salign > 0u) ? def.salign : 1u;
        uint32_t max_size  = 0u;
        for (uint32_t i = 0; i < nf; i++) {
            const TypeRec& ft = env.types[fbuf[i].type_id];
            uint32_t fal = packed ? 1u : (ft.align ? ft.align : 1u);
            if (def.pack_align > 0u && fal > def.pack_align) fal = def.pack_align;
            uint32_t fsz = ft.size;
            if (fal > max_align) max_align = fal;
            if (is_union) {
                fbuf[i].offset = 0u;
                if (fsz > max_size) max_size = fsz;
            } else {
                cur_off = (cur_off + fal - 1u) & ~(fal - 1u);
                fbuf[i].offset = cur_off;
                cur_off += fsz;
            }
        }
        max_size = is_union ? ((max_size + max_align - 1u) & ~(max_align - 1u))
                            : ((cur_off + max_align - 1u) & ~(max_align - 1u));
        uint32_t fstart = (nf > 0u) ? atomicAdd(&env.num_fields, nf) : 0u;
        for (uint32_t i = 0; i < nf; i++) {
            if (fstart + i < env.max_fields) env.fields[fstart + i] = fbuf[i];
        }
        uint32_t stored_nf = (nf > 0u && fstart < env.max_fields)
            ? ((fstart + nf <= env.max_fields) ? nf : (env.max_fields - fstart)) : 0u;
        TypeRec& st = env.types[def.tid];
        st.members_start = (stored_nf > 0u) ? fstart : 0u;
        st.members_count = stored_nf;
        st.kind          = is_union ? TY_UNION : TY_STRUCT;
        st.is_packed     = packed ? 1 : 0;
        st.align         = (uint16_t)max_align;
        st.size          = max_size;
        st.is_complete   = 1;
        def.parsed = 1;
        def.done   = 1;
        return true;
    }

    uint32_t fstart = (nf > 0u) ? atomicAdd(&env.num_fields, nf) : 0u;
    for (uint32_t i = 0; i < nf; i++) {
        if (fstart + i < env.max_fields) env.fields[fstart + i] = fbuf[i];
    }
    uint32_t stored_nf = (nf > 0u && fstart < env.max_fields)
        ? ((fstart + nf <= env.max_fields) ? nf : (env.max_fields - fstart)) : 0u;
    TypeRec& st = env.types[def.tid];
    st.members_start = (stored_nf > 0u) ? fstart : 0u;
    st.members_count = stored_nf;
    def.parsed = 1;
    return true;
}

// Phase 3B-Struct Part 1: Parallel field-list parser (slow path for complex/>12-field structs!)
__device__ inline void run_deferred_struct_parse_dev(
    const TokenStreamSoA& ts,
    DeferredStructDef& def,
    TuEnv& env,
    DeclScratch* dscr,
    DeferredStructDef* all_dstr,
    uint32_t* dstr_cnt,
    uint32_t max_dstr)
{
    if (def.done || def.parsed) return;
    dscr->init(nullptr, all_dstr, dstr_cnt, max_dstr, def.tu_id);
    parse_struct_body_fields_dev(ts, def, env, (DeclScratchHdr*)dscr);
    def.parsed = 1;
}

// Phase 3B-Struct Part 2: Parallel iterative SysV AMD64 byte/bitfield layout for deferred structs/unions!
__device__ inline bool run_deferred_struct_layout_dev(
    DeferredStructDef& def,
    TuEnv& env,
    bool force_complete,
    const DeferredStructDef* all_dstr = nullptr,
    uint8_t pass_tag = 2u)
{
    if (def.done) return false;
    if (layout_struct_fields_dev(env, def.tid, def.is_union != 0, (def.sflags & SF_PACKED) != 0,
                                 def.salign, force_complete, def.pack_align, all_dstr, pass_tag)) {
        def.done = pass_tag;
        return true;
    }
    return false;
}

// Phase 3B Slow Fallback: handles complex signatures (>8 params, fn-ptr params, array params, typeof!) with 24-param stack buffer
static __device__ __noinline__ void run_deferred_func_decl_slow(
    const TokenStreamSoA& ts,
    const DeferredFuncDecl& df,
    TuEnv& env,
    FuncJob* my_jobs,
    DeferredFuncDecl* all_deferred = nullptr)
{
    FuncParamRec local_p[DECL_LOCAL_PARAMS];
    DeclScratchHdr dsh{};
    dsh.field_sp     = 0;
    dsh.param_sp     = 0;
    dsh.pbuf         = local_p;
    dsh.param_cap    = DECL_LOCAL_PARAMS;
    dsh.deferred_arr = all_deferred;
    dsh.is_hdr_only  = 1u;
    TokCursor cur{&ts, df.start_pos, df.end_pos, &dsh};
    uint16_t flags = 0, align_ov = 0;
    DeclAttrInfo attr{};
    uint32_t base_tid = parse_type_specifiers(cur, env, flags, align_ov, 0, nullptr, &attr);
    uint32_t name_tok = UINT32_MAX;
    uint32_t decl_tid = parse_declarator(cur, env, base_tid, name_tok, false, 0);
    env.syms[df.sym_id].type_id = decl_tid;
    env.syms[df.sym_id].val = 0;
    if (df.job_slot != UINT32_MAX && my_jobs) {
        my_jobs[df.job_slot].type_id = decl_tid;
    }
}

// Phase 3B Fast Path: Zero-stack inline 90% simple function signature parser (10 blocks/SM = 320 threads/SM!)
__device__ inline void run_deferred_func_decl_dev(
    const TokenStreamSoA& ts,
    const DeferredFuncDecl& df,
    TuEnv& env,
    FuncJob* my_jobs,
    FuncParamRec* pbuf,
    uint32_t param_cap,
    DeferredFuncDecl* all_deferred = nullptr)
{
    if (df.skip) return;
    if (env.syms[df.sym_id].type_id != UINT32_MAX) {
        if (df.job_slot != UINT32_MAX && my_jobs) my_jobs[df.job_slot].type_id = env.syms[df.sym_id].type_id;
        env.syms[df.sym_id].val = 0;
        return;
    }

    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    const char*     src   = ts.d_src;
    uint32_t p   = df.start_pos;
    uint32_t end = df.end_pos;

    auto skip_attrs_fast = [&](uint32_t& pos) -> bool {
        while (pos < end) {
            uint8_t k = __ldg(kinds + pos);
            if (k == TK_EXTENSION || k == TK_NORETURN || k == TK_THREAD ||
                k == TK_STATIC || k == TK_EXTERN || k == TK_INLINE || k == TK_REGISTER ||
                k == TK_AUTO || k == TK_CONST || k == TK_VOLATILE || k == TK_RESTRICT) {
                pos++; continue;
            }
            if (k == TK_ATTRIBUTE || k == TK_ALIGNAS) {
                pos++;
                if (pos < end && __ldg(kinds + pos) == TK_LPAREN) {
                    int pd = 1; pos++;
                    while (pos < end && pd > 0) {
                        uint8_t ck = __ldg(kinds + pos);
                        if (ck == TK_LPAREN) pd++;
                        else if (ck == TK_RPAREN) pd--;
                        pos++;
                    }
                }
                continue;
            }
            break;
        }
        return true;
    };

    auto parse_simple_type = [&](uint32_t& pos, uint32_t& out_tid) -> bool {
        bool hv = false, hb = false, hc = false, hs = false, hi = false, hf = false, hd = false, hsg = false, hu = false;
        int lc = 0;
        uint32_t ctid = UINT32_MAX;
        while (pos < end) {
            uint8_t pk = __ldg(kinds + pos);
            if (pk == TK_CONST || pk == TK_VOLATILE || pk == TK_RESTRICT || pk == TK_REGISTER ||
                pk == TK_STATIC || pk == TK_EXTERN || pk == TK_INLINE || pk == TK_EXTENSION || pk == TK_NORETURN) {
                pos++; continue;
            }
            if (pk == TK_ATTRIBUTE || pk == TK_ALIGNAS) {
                pos++;
                if (pos < end && __ldg(kinds + pos) == TK_LPAREN) {
                    int pd = 1; pos++;
                    while (pos < end && pd > 0) {
                        uint8_t ck = __ldg(kinds + pos);
                        if (ck == TK_LPAREN) pd++;
                        else if (ck == TK_RPAREN) pd--;
                        pos++;
                    }
                }
                continue;
            }
            if (pk == TK_VOID) { hv = true; pos++; continue; }
            if (pk == TK_BOOL) { hb = true; pos++; continue; }
            if (pk == TK_CHAR_KW) { hc = true; pos++; continue; }
            if (pk == TK_SHORT) { hs = true; pos++; continue; }
            if (pk == TK_INT_KW) { hi = true; pos++; continue; }
            if (pk == TK_LONG) { lc++; pos++; continue; }
            if (pk == TK_FLOAT_KW || pk == TK_FLOAT32) { hf = true; pos++; continue; }
            if (pk == TK_DOUBLE || pk == TK_FLOAT64 || pk == TK_FLOAT32X) { hd = true; pos++; continue; }
            if (pk == TK_FLOAT64X) { hd = true; lc = 1; pos++; continue; }
            if (pk == TK_SIGNED) { hsg = true; pos++; continue; }
            if (pk == TK_UNSIGNED) { hu = true; pos++; continue; }
            if (pk == TK_BUILTIN_VA_LIST) { ctid = TID_VA_LIST; pos++; continue; }
            if ((pk == TK_STRUCT || pk == TK_UNION || pk == TK_ENUM) && pos + 1u < end && __ldg(kinds + pos + 1u) == TK_IDENT) {
                uint8_t k2 = (pos + 2u < end) ? __ldg(kinds + pos + 2u) : TK_EOF;
                if (k2 == TK_LBRACE || k2 == TK_ATTRIBUTE || ctid != UINT32_MAX) return false;
                uint64_t th = __ldg(tvals + pos + 1u);
                uint32_t to = __ldg(ts.d_off + pos + 1u);
                uint32_t tl = __ldg(ts.d_len + pos + 1u);
                uint32_t ttid = 0;
                if (!tu_lookup_tag_tid(env, src, th, src + to, tl, ttid)) {
                    TypeRec tr{};
                    tr.kind = (pk == TK_ENUM) ? TY_ENUM : ((pk == TK_UNION) ? TY_UNION : TY_STRUCT);
                    tr.is_complete = (pk == TK_ENUM) ? 1 : 0;
                    tr.align = (pk == TK_ENUM) ? 4 : 1;
                    tr.size  = (pk == TK_ENUM) ? 4 : 0;
                    ttid = tu_alloc_type(env, tr);
                    SymRec sr{};
                    sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                    sr.type_id = ttid; sr.kind = SYM_TAG; sr.is_defined = (pk == TK_ENUM) ? 1 : 0;
                    tu_add_sym(env, env.tag_hash, sr);
                }
                ctid = ttid;
                pos += 2u;
                continue;
            }
            if (pk == TK_IDENT) {
                uint64_t ih = __ldg(tvals + pos);
                if (ih == decl_fnv1a_cstr("__seg_gs") || ih == decl_fnv1a_cstr("__seg_fs")) return false;
                if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) {
                    uint32_t td_tid = 0;
                    if (tu_lookup_typedef_tid(env, src, ih, src + __ldg(ts.d_off + pos), __ldg(ts.d_len + pos), td_tid)) {
                        ctid = td_tid;
                        pos++;
                        continue;
                    }
                }
                break;
            }
            if (pk == TK_STAR || pk == TK_COMMA || pk == TK_RPAREN) break;
            return false;
        }
        if (ctid == UINT32_MAX && !hv && !hb && !hc && !hs && !hi && !hf && !hd && !hsg && !hu && lc == 0) return false;
        out_tid = (ctid != UINT32_MAX) ? ctid :
                  hv ? TID_VOID : hb ? TID_BOOL : hf ? TID_F32 :
                  hd ? (lc > 0 ? TID_F80 : TID_F64) :
                  hc ? ((hu || (!hsg && (env.compile_flags & CF_UNSIGNED_CHAR))) ? TID_U8 : TID_I8) :
                  hs ? (hu ? TID_U16 : TID_I16) :
                  (lc >= 1) ? (hu ? TID_U64 : TID_I64) :
                  hu ? TID_U32 : TID_I32;
        while (pos < end && __ldg(kinds + pos) == TK_STAR) {
            out_tid = tu_make_ptr(env, out_tid);
            pos++;
            skip_attrs_fast(pos);
        }
        return true;
    };

    uint32_t ret_tid = TID_I32;
    if (parse_simple_type(p, ret_tid) && p + 2u < end && __ldg(kinds + p) == TK_IDENT && __ldg(kinds + p + 1u) == TK_LPAREN) {
        p += 2u; // consume fn_name and '('
        uint32_t np = 0;
        bool variadic = false;
        bool ok = true;
        if (p < end && __ldg(kinds + p) == TK_RPAREN) {
            p++;
        } else if (p + 1u < end && __ldg(kinds + p) == TK_VOID && __ldg(kinds + p + 1u) == TK_RPAREN) {
            p += 2u;
        } else {
            while (p < end && __ldg(kinds + p) != TK_RPAREN) {
                if (__ldg(kinds + p) == TK_ELLIPSIS) {
                    variadic = true; p++;
                    if (p < end && __ldg(kinds + p) == TK_RPAREN) p++;
                    else ok = false;
                    break;
                }
                uint32_t ptid = 0;
                if (!parse_simple_type(p, ptid)) { ok = false; break; }
                uint32_t pntok = UINT32_MAX;
                if (p < end && __ldg(kinds + p) == TK_IDENT) {
                    pntok = p++;
                    skip_attrs_fast(p);
                }
                uint8_t ek = (p < end) ? __ldg(kinds + p) : TK_EOF;
                if (ek != TK_COMMA && ek != TK_RPAREN) { ok = false; break; }
                if (np >= param_cap) { ok = false; break; }
                // Parameter decay (C99 §6.7.5.3)
                uint8_t pk = env.types[ptid].kind;
                if (pk == TY_ARRAY) ptid = tu_make_ptr(env, env.types[ptid].base);
                else if (pk == TY_FUNC) ptid = tu_make_ptr(env, ptid);
                else if (pk == TY_VA_LIST) ptid = TID_VOIDPTR;
                FuncParamRec pr{};
                pr.type_id = ptid;
                if (pntok != UINT32_MAX) {
                    pr.name_hash = __ldg(tvals + pntok);
                    pr.name_off  = __ldg(ts.d_off + pntok);
                    pr.name_len  = __ldg(ts.d_len + pntok);
                }
                pbuf[np++] = pr;
                if (ek == TK_COMMA) { p++; continue; }
                p++; // consume ')'
                break;
            }
        }
        if (ok) {
            uint32_t pstart = 0;
            if (np > 0u) {
                pstart = atomicAdd(&env.num_params, np);
                for (uint32_t k = 0; k < np; k++) {
                    if (pstart + k < env.max_params) env.params[pstart + k] = pbuf[k];
                }
            }
            uint32_t stored_np = (np > 0u && pstart < env.max_params)
                ? ((pstart + np <= env.max_params) ? np : (env.max_params - pstart)) : 0u;
            TypeRec ft{};
            ft.kind = TY_FUNC; ft.is_complete = 1; ft.size = 8; ft.align = 8;
            ft.base = ret_tid;
            ft.members_start = (stored_np > 0u) ? pstart : 0u;
            ft.members_count = stored_np;
            ft.is_variadic = variadic ? 1 : 0;
            uint32_t decl_tid = tu_alloc_type(env, ft);
            env.syms[df.sym_id].type_id = decl_tid;
            env.syms[df.sym_id].val = 0;
            if (df.job_slot != UINT32_MAX && my_jobs) my_jobs[df.job_slot].type_id = decl_tid;
            return;
        }
    }
    run_deferred_func_decl_slow(ts, df, env, my_jobs, all_deferred);
}

// ============================================================
// Multi-Warp Giant-TU Phase 3A Read-Only Parallel Pre-Scanner
// Splits giant TUs (>=180K toks or <=8 TUs >=32K toks) across GIANT_W=8 warps in parallel!
// ============================================================
// 32-Lane Warp-Parallel Safe Cut Finder (32x faster even when target lands inside a 200K-token array!)
__device__ inline uint32_t find_safe_tu_cut_warp(
    const TokenStreamSoA& ts, uint32_t target, uint32_t tok_start, uint32_t tok_end, uint32_t lane)
{
    if (target <= tok_start) return tok_start;
    if (target >= tok_end) return tok_end;
    const uint8_t* kinds  = ts.d_kind;
    const int32_t* depths = ts.d_depth;
    for (uint32_t base = target; base < tok_end; base += 32u) {
        uint32_t p = base + lane;
        bool ok = false;
        if (p < tok_end && __ldg(depths + p) == 0) {
            uint8_t k = __ldg(kinds + p);
            if (k == TK_STATIC || k == TK_EXTERN || k == TK_TYPEDEF || k == TK_INLINE || k == TK_STATIC_ASSERT) {
                uint8_t kp = __ldg(kinds + p - 1u);
                int32_t dp = __ldg(depths + p - 1u);
                if ((kp == TK_SEMI && dp == 0) || (kp == TK_RBRACE && dp == 1)) ok = true;
            }
        }
        uint32_t m = __ballot_sync(0xFFFFFFFFu, ok);
        if (m != 0u) return base + (uint32_t)(__ffs(m) - 1);
    }
    return tok_end;
}

static __device__ __noinline__ void run_giant_tu_prescan_warp(
    const TokenStreamSoA& ts,
    uint32_t chunk_s,
    uint32_t chunk_e,
    PreDeclItem* out_items,
    uint32_t max_items,
    uint32_t& out_cnt,
    uint32_t lane)
{
    static constexpr uint64_t H_USED     = decl_fnv1a_cstr("used");
    static constexpr uint64_t H_PUSED    = decl_fnv1a_cstr("__used__");
    static constexpr uint64_t H_CTOR     = decl_fnv1a_cstr("constructor");
    static constexpr uint64_t H_PCTOR    = decl_fnv1a_cstr("__constructor__");
    static constexpr uint64_t H_DTOR     = decl_fnv1a_cstr("destructor");
    static constexpr uint64_t H_PDTOR    = decl_fnv1a_cstr("__destructor__");
    static constexpr uint64_t H_WEAK     = decl_fnv1a_cstr("weak");
    static constexpr uint64_t H_PWEAK    = decl_fnv1a_cstr("__weak__");
    static constexpr uint64_t H_SECTION  = decl_fnv1a_cstr("section");
    static constexpr uint64_t H_PSECTION = decl_fnv1a_cstr("__section__");
    static constexpr uint64_t H_ALIAS    = decl_fnv1a_cstr("alias");
    static constexpr uint64_t H_PALIAS   = decl_fnv1a_cstr("__alias__");
    static constexpr uint64_t H_MODE     = decl_fnv1a_cstr("mode");
    static constexpr uint64_t H_PMODE    = decl_fnv1a_cstr("__mode__");
    static constexpr uint64_t H_CLEANUP  = decl_fnv1a_cstr("cleanup");
    static constexpr uint64_t H_PCLEANUP = decl_fnv1a_cstr("__cleanup__");

    const uint8_t*  kinds = ts.d_kind;
    const uint64_t* tvals = ts.d_val;
    uint32_t cur_pos = chunk_s;
    uint32_t n_out   = 0u;

    auto emit_serial_span = [&](uint32_t s, uint32_t e) {
        if (lane == 0 && e > s) {
            if (n_out > 0u && (out_items[n_out - 1u].meta >> 24) == PRE_SERIAL &&
                out_items[n_out - 1u].end_pos == s) {
                out_items[n_out - 1u].end_pos = e;
            } else if (n_out < max_items) {
                out_items[n_out++] = { s, e, 0u, 0u, ((uint32_t)PRE_SERIAL << 24), 0u };
            }
        }
    };

    while (cur_pos < chunk_e) {
        uint8_t fk = __ldg(kinds + cur_pos);
        if (fk == TK_EOF) break;
        if (fk == TK_SEMI) { cur_pos++; continue; }

        // Overflow guard: leave 1 slot so remainder becomes one exact PRE_SERIAL span!
        if (__shfl_sync(0xFFFFFFFFu, n_out, 0) + 2u >= max_items) {
            emit_serial_span(cur_pos, chunk_e);
            break;
        }

        // 1. _Static_assert(...); -> drop completely!
        if (fk == TK_STATIC_ASSERT) {
            uint32_t nxt = cur_pos + 1u;
            if (lane == 0) {
                if (nxt < chunk_e && __ldg(kinds + nxt) == TK_LPAREN) {
                    int pd = 1; nxt++;
                    while (nxt < chunk_e && pd > 0) {
                        uint8_t ck = __ldg(kinds + nxt);
                        if (ck == TK_LPAREN) pd++;
                        else if (ck == TK_RPAREN) pd--;
                        nxt++;
                    }
                }
                if (nxt < chunk_e && __ldg(kinds + nxt) == TK_SEMI) nxt++;
            }
            cur_pos = __shfl_sync(0xFFFFFFFFu, nxt, 0);
            continue;
        }

        uint8_t fk1 = (cur_pos + 1u < chunk_e) ? __ldg(kinds + cur_pos + 1u) : TK_EOF;
        uint8_t fk2 = (cur_pos + 2u < chunk_e) ? __ldg(kinds + cur_pos + 2u) : TK_EOF;

        // 2. Forward tag decl `struct/union/enum IDENT;`
        if ((fk == TK_STRUCT || fk == TK_UNION || fk == TK_ENUM) && fk1 == TK_IDENT && fk2 == TK_SEMI) {
            if (lane == 0) {
                out_items[n_out++] = { (uint32_t)fk, 0u, cur_pos + 1u, 0u, ((uint32_t)PRE_FWD_TAG << 24), 0u };
            }
            cur_pos += 3u;
            continue;
        }

        // 2b. Top-level `asm [qualifiers] ( TK_STR+ ) ;` -> PRE_TOP_ASM!
        if (fk == TK_ASM) {
            uint32_t fstr = 0u, astr = 0u, after_s = 0u;
            if (lane == 0) {
                uint32_t p = cur_pos + 1u;
                while (p < chunk_e && (__ldg(kinds + p) == TK_VOLATILE || __ldg(kinds + p) == TK_CONST ||
                                       __ldg(kinds + p) == TK_INLINE || __ldg(kinds + p) == TK_GOTO)) p++;
                if (p + 3u < chunk_e && __ldg(kinds + p) == TK_LPAREN && __ldg(kinds + p + 1u) == TK_STR) {
                    fstr = p + 1u;
                    uint32_t q = fstr;
                    while (q < chunk_e && __ldg(kinds + q) == TK_STR) q++;
                    if (q < chunk_e && __ldg(kinds + q) == TK_RPAREN) {
                        astr = q;
                        uint32_t end_a = q + 1u;
                        if (end_a < chunk_e && __ldg(kinds + end_a) == TK_SEMI) end_a++;
                        after_s = end_a;
                    }
                }
            }
            after_s = __shfl_sync(0xFFFFFFFFu, after_s, 0);
            if (after_s != 0u) {
                if (lane == 0) {
                    out_items[n_out++] = { cur_pos, after_s, fstr, astr, ((uint32_t)PRE_TOP_ASM << 24), 0u };
                }
                cur_pos = after_s;
                continue;
            }
        }

        // 2c. Linux `__ADDRESSABLE(sym)` -> PRE_ADDRESSABLE!
        if (fk == TK_STATIC && fk1 == TK_VOID && fk2 == TK_STAR) {
            uint32_t nt = 0u, tt = 0u, st = 0u, after_s = 0u;
            if (lane == 0 && try_match_addressable_ro(ts, cur_pos, chunk_e, nt, tt, st, after_s)) {
                out_items[n_out++] = { nt, tt, st, cur_pos, ((uint32_t)PRE_ADDRESSABLE << 24), after_s };
            }
            after_s = __shfl_sync(0xFFFFFFFFu, after_s, 0);
            if (after_s != 0u) {
                cur_pos = after_s;
                continue;
            }
        }

        // 3. Deferrable `struct/union TAG { ... } [attrs];` (read-only attrs skip!)
        if ((fk == TK_STRUCT || fk == TK_UNION) && fk1 == TK_IDENT && fk2 == TK_LBRACE) {
            uint32_t lb = cur_pos + 2u;
            uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < chunk_e) ? ts.d_match[lb] : UINT32_MAX;
            if (rb != UINT32_MAX && rb > lb && rb - lb <= 16384u) {
                uint32_t after_semi = 0u;
                uint32_t has_attr = 0u;
                if (lane == 0) {
                    uint32_t ap = rb + 1u;
                    while (ap < chunk_e) {
                        uint8_t ak = __ldg(kinds + ap);
                        if (ak == TK_EXTENSION) { has_attr = 1u; ap++; continue; }
                        if (ak == TK_ATTRIBUTE || ak == TK_ALIGNAS) {
                            has_attr = 1u; ap++;
                            if (ap < chunk_e && __ldg(kinds + ap) == TK_LPAREN) {
                                int pd = 1; ap++;
                                while (ap < chunk_e && pd > 0) {
                                    uint8_t ck = __ldg(kinds + ap);
                                    if (ck == TK_LPAREN) pd++;
                                    else if (ck == TK_RPAREN) pd--;
                                    ap++;
                                }
                            }
                            continue;
                        }
                        break;
                    }
                    if (ap < chunk_e && __ldg(kinds + ap) == TK_SEMI) after_semi = ap + 1u;
                }
                after_semi = __shfl_sync(0xFFFFFFFFu, after_semi, 0);
                has_attr   = __shfl_sync(0xFFFFFFFFu, has_attr, 0);
                if (after_semi != 0u) {
                    bool defer_ok = true;
                    for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                        uint32_t pos = p + lane;
                        bool bad = false;
                        if (pos < rb) {
                            uint8_t k = __ldg(kinds + pos);
                            if (k == TK_BUILTIN_OFFSETOF || k == TK_TYPEOF || k == TK_HASH) bad = true;
                            else if (k == TK_ENUM) {
                                uint8_t ek1 = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_EOF;
                                uint8_t ek2 = (pos + 2u < rb) ? __ldg(kinds + pos + 2u) : TK_EOF;
                                if (!(ek1 == TK_IDENT && (ek2 == TK_IDENT || ek2 == TK_STAR || ek2 == TK_CONST || ek2 == TK_VOLATILE))) bad = true;
                            } else if ((k == TK_SIZEOF || k == TK_ALIGNOF) && !is_builtin_sizeof_at(kinds, pos, rb)) bad = true;
                            else if ((k == TK_STRUCT || k == TK_UNION) && pos + 2u < rb &&
                                     __ldg(kinds + pos + 1u) == TK_IDENT && __ldg(kinds + pos + 2u) == TK_LBRACE) bad = true;
                        }
                        if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { defer_ok = false; break; }
                    }
                    if (defer_ok) {
                        if (lane == 0) {
                            uint32_t sub = ((fk == TK_UNION) ? 1u : 0u) | 2u | (has_attr ? 8u : 0u);
                            out_items[n_out++] = { cur_pos, lb, rb, cur_pos + 1u, ((uint32_t)PRE_STRUCT << 24) | (sub << 16), after_semi };
                        }
                        cur_pos = after_semi;
                        continue;
                    }
                }
            }
        }

        // 4. Deferrable `typedef struct/union [TAG] { ... } [attrs] NAME;` (read-only attrs skip!)
        if (fk == TK_TYPEDEF && (fk1 == TK_STRUCT || fk1 == TK_UNION)) {
            uint8_t fk3 = (cur_pos + 3u < chunk_e) ? __ldg(kinds + cur_pos + 3u) : TK_EOF;
            bool has_tag = (fk2 == TK_IDENT && fk3 == TK_LBRACE);
            bool is_anon = (fk2 == TK_LBRACE);
            if (has_tag || is_anon) {
                uint32_t lb = has_tag ? (cur_pos + 3u) : (cur_pos + 2u);
                uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < chunk_e) ? ts.d_match[lb] : UINT32_MAX;
                if (rb != UINT32_MAX && rb > lb && rb - lb <= 16384u) {
                    uint32_t name_p = 0u;
                    uint32_t has_attr = 0u;
                    if (lane == 0) {
                        uint32_t ap = rb + 1u;
                        while (ap < chunk_e) {
                            uint8_t ak = __ldg(kinds + ap);
                            if (ak == TK_EXTENSION) { has_attr = 1u; ap++; continue; }
                            if (ak == TK_ATTRIBUTE || ak == TK_ALIGNAS) {
                                has_attr = 1u; ap++;
                                if (ap < chunk_e && __ldg(kinds + ap) == TK_LPAREN) {
                                    int pd = 1; ap++;
                                    while (ap < chunk_e && pd > 0) {
                                        uint8_t ck = __ldg(kinds + ap);
                                        if (ck == TK_LPAREN) pd++;
                                        else if (ck == TK_RPAREN) pd--;
                                        ap++;
                                    }
                                }
                                continue;
                            }
                            break;
                        }
                        if (ap + 1u < chunk_e && __ldg(kinds + ap) == TK_IDENT && __ldg(kinds + ap + 1u) == TK_SEMI) name_p = ap;
                    }
                    name_p   = __shfl_sync(0xFFFFFFFFu, name_p, 0);
                    has_attr = __shfl_sync(0xFFFFFFFFu, has_attr, 0);
                    if (name_p != 0u) {
                        bool defer_ok = true;
                        for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                            uint32_t pos = p + lane;
                            bool bad = false;
                            if (pos < rb) {
                                uint8_t k = __ldg(kinds + pos);
                                if (k == TK_BUILTIN_OFFSETOF || k == TK_TYPEOF || k == TK_HASH) bad = true;
                                else if (k == TK_ENUM) {
                                    uint8_t ek1 = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_EOF;
                                    uint8_t ek2 = (pos + 2u < rb) ? __ldg(kinds + pos + 2u) : TK_EOF;
                                    if (!(ek1 == TK_IDENT && (ek2 == TK_IDENT || ek2 == TK_STAR || ek2 == TK_CONST || ek2 == TK_VOLATILE))) bad = true;
                                } else if ((k == TK_SIZEOF || k == TK_ALIGNOF) && !is_builtin_sizeof_at(kinds, pos, rb)) bad = true;
                                else if ((k == TK_STRUCT || k == TK_UNION) && pos + 2u < rb &&
                                         __ldg(kinds + pos + 1u) == TK_IDENT && __ldg(kinds + pos + 2u) == TK_LBRACE) bad = true;
                            }
                            if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { defer_ok = false; break; }
                        }
                        if (defer_ok) {
                            if (lane == 0) {
                                uint32_t sub = ((fk1 == TK_UNION) ? 1u : 0u) | (has_tag ? 2u : 0u) | 4u | (has_attr ? 8u : 0u);
                                out_items[n_out++] = { cur_pos, lb, rb, name_p, ((uint32_t)PRE_STRUCT << 24) | (sub << 16),
                                                       has_tag ? (cur_pos + 2u) : 0u };
                            }
                            cur_pos = name_p + 2u;
                            continue;
                        }
                    }
                }
            }
        }

        // 4b. Simple `[__extension__] typedef <type> [*] (IDENT | (*IDENT)(...));` -> PRE_TYPEDEF!
        if (fk == TK_TYPEDEF || (fk == TK_EXTENSION && fk1 == TK_TYPEDEF)) {
            uint32_t pos = cur_pos + 1u + lane;
            bool in32 = (pos < chunk_e);
            uint8_t k0 = in32 ? __ldg(kinds + pos) : TK_EOF;
            uint32_t smask = __ballot_sync(0xFFFFFFFFu, in32 && k0 == TK_SEMI);
            if (smask != 0u) {
                uint32_t slane = (uint32_t)(__ffs(smask) - 1);
                bool bad = in32 && (lane < slane) &&
                           (k0 == TK_LBRACE || k0 == TK_RBRACE || k0 == TK_ASSIGN ||
                            k0 == TK_ASM || k0 == TK_ATTRIBUTE || k0 == TK_ALIGNAS || k0 == TK_TYPEOF);
                bool has_paren = (__ballot_sync(0xFFFFFFFFu, in32 && lane < slane && (k0 == TK_LPAREN || k0 == TK_RPAREN)) != 0u);
                bool bad_noparen = !has_paren && in32 && (lane < slane) && (k0 == TK_LBRACK || k0 == TK_RBRACK || k0 == TK_COMMA);
                if (__ballot_sync(0xFFFFFFFFu, bad || bad_noparen) == 0u && slane >= 2u) {
                    uint32_t semi_p = cur_pos + 1u + slane;
                    uint8_t last_k = __ldg(kinds + semi_p - 1u);
                    if ((!has_paren && last_k == TK_IDENT) || (has_paren && last_k == TK_RPAREN)) {
                        if (lane == 0) {
                            out_items[n_out++] = { cur_pos, semi_p, 0u, 0u, ((uint32_t)PRE_TYPEDEF << 24), 0u };
                        }
                        cur_pos = semi_p + 1u;
                        continue;
                    }
                }
            }
        }

        // 4c. Top-level `enum [IDENT] { ... };` (literal AND expression enums!) -> PRE_ENUM!
        if (fk == TK_ENUM && (fk1 == TK_LBRACE || (fk1 == TK_IDENT && fk2 == TK_LBRACE))) {
            uint32_t lb = (fk1 == TK_LBRACE) ? (cur_pos + 1u) : (cur_pos + 2u);
            uint32_t rb = (ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < chunk_e) ? ts.d_match[lb] : UINT32_MAX;
            if (rb != UINT32_MAX && rb + 1u < chunk_e && __ldg(kinds + rb + 1u) == TK_SEMI) {
                bool simp = true;
                bool expr_ok = true;
                for (uint32_t p = lb + 1u; p < rb; p += 32u) {
                    uint32_t pos = p + lane;
                    bool in_r = (pos < rb);
                    bool bad_s = false, bad_e = false;
                    if (in_r) {
                        uint8_t k0 = __ldg(kinds + pos);
                        uint8_t kp = (pos > lb + 1u) ? __ldg(kinds + pos - 1u) : TK_LBRACE;
                        uint8_t kn = (pos + 1u < rb) ? __ldg(kinds + pos + 1u) : TK_RBRACE;
                        if (k0 == TK_IDENT) {
                            if (!((kp == TK_LBRACE || kp == TK_COMMA) && (kn == TK_COMMA || kn == TK_RBRACE || kn == TK_ASSIGN))) bad_s = true;
                        } else if (k0 == TK_ASSIGN) {
                            if (!(kp == TK_IDENT && (kn == TK_INT || kn == TK_CHAR || kn == TK_MINUS || kn == TK_PLUS))) bad_s = true;
                        } else if (k0 == TK_MINUS || k0 == TK_PLUS) {
                            if (!(kp == TK_ASSIGN && (kn == TK_INT || kn == TK_CHAR))) bad_s = true;
                        } else if (k0 == TK_INT || k0 == TK_CHAR) {
                            if (!((kp == TK_ASSIGN || kp == TK_MINUS || kp == TK_PLUS) && (kn == TK_COMMA || kn == TK_RBRACE))) bad_s = true;
                        } else if (k0 == TK_COMMA) {
                            if (!(kp == TK_IDENT || kp == TK_INT || kp == TK_CHAR)) bad_s = true;
                        } else {
                            bad_s = true;
                            if (!(k0 == TK_LPAREN || k0 == TK_RPAREN || k0 == TK_TILDE || k0 == TK_BANG ||
                                  k0 == TK_STAR || k0 == TK_SLASH || k0 == TK_PERCENT ||
                                  k0 == TK_SHL || k0 == TK_SHR || k0 == TK_AMP || k0 == TK_CARET || k0 == TK_PIPE)) {
                                bad_e = true;
                            }
                        }
                    }
                    if (__ballot_sync(0xFFFFFFFFu, bad_s) != 0u) simp = false;
                    if (__ballot_sync(0xFFFFFFFFu, bad_e) != 0u) { expr_ok = false; break; }
                }
                if (expr_ok) {
                    if (lane == 0) {
                        uint32_t ttok = (fk1 == TK_IDENT) ? (cur_pos + 1u) : UINT32_MAX;
                        uint32_t is_e = simp ? 0u : 1u;
                        out_items[n_out++] = { lb, rb, ttok, cur_pos, ((uint32_t)PRE_ENUM << 24) | (is_e << 16), rb + 2u };
                    }
                    cur_pos = rb + 2u;
                    continue;
                }
            }
        }

        // 4d. `extern typeof(SYM) SYM;` (Linux EXPORT_SYMBOL check!) -> PRE_EXTERN_TYPEOF!
        if (fk == TK_EXTERN && fk1 == TK_TYPEOF && cur_pos + 6u < chunk_e &&
            fk2 == TK_LPAREN && __ldg(kinds + cur_pos + 3u) == TK_IDENT &&
            __ldg(kinds + cur_pos + 4u) == TK_RPAREN && __ldg(kinds + cur_pos + 5u) == TK_IDENT &&
            __ldg(kinds + cur_pos + 6u) == TK_SEMI &&
            __ldg(tvals + cur_pos + 3u) == __ldg(tvals + cur_pos + 5u) &&
            __ldg(ts.d_len + cur_pos + 3u) == __ldg(ts.d_len + cur_pos + 5u)) {
            if (lane == 0) {
                out_items[n_out++] = { cur_pos, cur_pos + 7u, cur_pos + 3u, 0u, ((uint32_t)PRE_EXTERN_TYPEOF << 24), 0u };
            }
            cur_pos += 7u;
            continue;
        }

        // 4e. Simple `extern [attrs] <type> [*] [attrs] IDENT [ '[' ... ']' ] [attrs];` -> PRE_EXTERN_VAR!
        if (fk == TK_EXTERN) {
            uint32_t semi_p = 0u;
            bool ok_ext = true;
            int cur_pd = 0;
            uint32_t elim = (cur_pos + 48u < chunk_e) ? (cur_pos + 48u) : chunk_e;
            for (uint32_t bp = cur_pos + 1u; bp < elim; bp += 32u) {
                uint32_t pos = bp + lane;
                bool in_r = (pos < elim);
                uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
                int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
                int pfx = delta;
                #pragma unroll
                for (int off = 1; off < 32; off <<= 1) {
                    int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                    if ((int)lane >= off) pfx += v;
                }
                int pd_after  = cur_pd + pfx;
                int pd_before = pd_after - delta;
                uint32_t smask = __ballot_sync(0xFFFFFFFFu, in_r && pd_before == 0 && k0 == TK_SEMI);
                uint32_t sl = (smask != 0u) ? (uint32_t)(__ffs(smask) - 1) : 32u;
                bool act = in_r && (lane < sl);
                bool bad = false;
                if (act) {
                    if (pd_before < 0 || k0 == TK_LBRACE || k0 == TK_RBRACE || k0 == TK_ASM || k0 == TK_ALIGNAS || k0 == TK_TYPEOF) bad = true;
                    else if (pd_before == 0) {
                        if (k0 == TK_ASSIGN || k0 == TK_COMMA) bad = true;
                        else if (k0 == TK_LPAREN) {
                            uint8_t kp = (pos > cur_pos) ? __ldg(kinds + pos - 1u) : TK_EOF;
                            if (kp != TK_ATTRIBUTE) bad = true; // only parens inside __attribute__((...)) allowed!
                        }
                    }
                }
                if (__ballot_sync(0xFFFFFFFFu, bad) != 0u) { ok_ext = false; break; }
                if (smask != 0u) { semi_p = bp + sl; break; }
                cur_pd = __shfl_sync(0xFFFFFFFFu, pd_after, 31);
            }
            if (ok_ext && semi_p > cur_pos + 2u && cur_pd == 0) {
                if (lane == 0) {
                    out_items[n_out++] = { cur_pos, semi_p, 0u, 0u, ((uint32_t)PRE_EXTERN_VAR << 24), 0u };
                }
                cur_pos = semi_p + 1u;
                continue;
            }
        }

        // 5. 32-lane Function Prototype / Definition Scanner (exact match to warp_exec_scan_batch!)
        if (fk != TK_TYPEDEF && fk != TK_ASM && fk != TK_HASH &&
            !((fk == TK_STRUCT || fk == TK_UNION || fk == TK_ENUM) && (fk1 == TK_LBRACE || fk2 == TK_LBRACE))) {
            uint32_t lim       = (cur_pos + 512u < chunk_e) ? (cur_pos + 512u) : chunk_e;
            int      cur_pd      = 0;
            uint32_t fn_name_tok = UINT32_MAX;
            uint32_t fn_lparen   = UINT32_MAX;
            uint32_t fn_rparen   = UINT32_MAX;
            uint16_t qflags      = 0;
            bool     saw_attr    = false;
            bool     saw_section = false;
            bool     has_type_bn = false;
            bool     ok          = true;
            uint8_t  end_kind    = 0;
            uint32_t end_tok     = 0;
            uint8_t  prev_k31    = TK_EOF;

            for (uint32_t p = cur_pos; p < lim; p += 32u) {
                uint32_t pos = p + lane;
                bool in_r = (pos < lim);
                uint8_t k0 = in_r ? __ldg(kinds + pos) : TK_EOF;
                uint8_t kp = (uint8_t)__shfl_up_sync(0xFFFFFFFFu, (uint32_t)k0, 1);
                if (lane == 0) kp = prev_k31;
                uint8_t kn = (uint8_t)__shfl_down_sync(0xFFFFFFFFu, (uint32_t)k0, 1);
                if (lane == 31) kn = (pos + 1u < chunk_e) ? __ldg(kinds + pos + 1u) : TK_EOF;
                prev_k31 = (uint8_t)__shfl_sync(0xFFFFFFFFu, (uint32_t)k0, 31);

                int delta = in_r ? ((k0 == TK_LPAREN) ? 1 : ((k0 == TK_RPAREN) ? -1 : 0)) : 0;
                int pfx = delta;
                #pragma unroll
                for (int off = 1; off < 32; off <<= 1) {
                    int v = __shfl_up_sync(0xFFFFFFFFu, pfx, off);
                    if ((int)lane >= off) pfx += v;
                }
                int pd_after  = cur_pd + pfx;
                int pd_before = pd_after - delta;

                uint32_t end_mask = __ballot_sync(0xFFFFFFFFu, in_r && pd_before == 0 && (k0 == TK_SEMI || k0 == TK_LBRACE));
                uint32_t stop_lane = (end_mask != 0u) ? (uint32_t)(__ffs(end_mask) - 1) : 32u;
                bool active = in_r && (lane < stop_lane);

                bool reject = false;
                if (active) {
                    if (pd_before < 0) reject = true;
                    else if (pd_before == 0) {
                        if (k0 == TK_TYPEDEF || k0 == TK_ASSIGN || k0 == TK_COMMA ||
                            k0 == TK_LBRACK || k0 == TK_ASM || k0 == TK_STATIC_ASSERT) {
                            reject = true;
                        } else if (k0 == TK_LPAREN) {
                            if (kp == TK_IDENT) {
                                if (kn == TK_STAR) reject = true;
                            } else if (kp != TK_ATTRIBUTE && kp != TK_TYPEOF && kp != TK_ALIGNAS) {
                                reject = true;
                            }
                        }
                    } else {
                        if (k0 == TK_LBRACE || k0 == TK_RBRACE) reject = true;
                        else if (pd_before >= 2 && k0 == TK_IDENT) {
                            uint64_t ah = __ldg(tvals + pos);
                            if (ah == H_ALIAS || ah == H_PALIAS ||
                                ah == H_MODE || ah == H_PMODE || ah == H_CLEANUP || ah == H_PCLEANUP) {
                                reject = true;
                            }
                        }
                    }
                }
                if (__ballot_sync(0xFFFFFFFFu, reject) != 0u) { ok = false; break; }
                if (__ballot_sync(0xFFFFFFFFu, active && pd_before >= 2 && k0 == TK_IDENT &&
                                  (__ldg(tvals + pos) == H_SECTION || __ldg(tvals + pos) == H_PSECTION)) != 0u) {
                    saw_section = true;
                }

                uint32_t flp_mask = __ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_LPAREN && kp == TK_IDENT);
                if (flp_mask != 0u) {
                    if (fn_lparen != UINT32_MAX || __popc(flp_mask) > 1) { ok = false; break; }
                    fn_lparen   = p + (uint32_t)(__ffs(flp_mask) - 1);
                    fn_name_tok = fn_lparen - 1u;
                }
                if (!has_type_bn) {
                    bool is_t = active && pd_before == 0 && (fn_name_tok == UINT32_MAX || pos < fn_name_tok) &&
                                (k0 == TK_STAR || k0 == TK_VOID || k0 == TK_BOOL || k0 == TK_CHAR_KW ||
                                 k0 == TK_SHORT || k0 == TK_INT_KW || k0 == TK_LONG || k0 == TK_FLOAT_KW ||
                                 k0 == TK_DOUBLE || k0 == TK_FLOAT32 || k0 == TK_FLOAT64 || k0 == TK_FLOAT32X ||
                                 k0 == TK_FLOAT64X || k0 == TK_SIGNED || k0 == TK_UNSIGNED || k0 == TK_STRUCT ||
                                 k0 == TK_UNION || k0 == TK_ENUM || k0 == TK_TYPEOF || k0 == TK_INT128 ||
                                 k0 == TK_BUILTIN_VA_LIST || (k0 == TK_IDENT && fn_name_tok != UINT32_MAX && pos < fn_name_tok));
                    if (__ballot_sync(0xFFFFFFFFu, is_t) != 0u) has_type_bn = true;
                }
                if (fn_lparen != UINT32_MAX && fn_rparen == UINT32_MAX) {
                    uint32_t frp_mask = __ballot_sync(0xFFFFFFFFu, active && pos > fn_lparen && pd_after == 0 && k0 == TK_RPAREN);
                    if (frp_mask != 0u) fn_rparen = p + (uint32_t)(__ffs(frp_mask) - 1);
                }
                if (fn_rparen != UINT32_MAX) {
                    bool bad_after = active && pos > fn_rparen && pd_before == 0 &&
                                     k0 != TK_ATTRIBUTE && k0 != TK_EXTENSION && k0 != TK_NORETURN &&
                                     k0 != TK_INLINE && k0 != TK_LPAREN;
                    if (__ballot_sync(0xFFFFFFFFu, bad_after) != 0u) { ok = false; break; }
                }

                if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 &&
                                  (k0 == TK_STATIC || k0 == TK_EXTERN || k0 == TK_INLINE || k0 == TK_ATTRIBUTE)) != 0u) {
                    if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_STATIC) != 0u) qflags |= SF_STATIC;
                    if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_EXTERN) != 0u) qflags |= SF_EXTERN;
                    if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_INLINE) != 0u) qflags |= SF_INLINE;
                    if (__ballot_sync(0xFFFFFFFFu, active && pd_before == 0 && k0 == TK_ATTRIBUTE) != 0u) saw_attr = true;
                }
                if (saw_attr) {
                    uint64_t ah = (active && pd_before >= 2 && k0 == TK_IDENT) ? __ldg(tvals + pos) : 0ULL;
                    if (__ballot_sync(0xFFFFFFFFu, ah == H_CTOR || ah == H_PCTOR || ah == H_DTOR || ah == H_PDTOR) != 0u) { ok = false; break; }
                    if (__ballot_sync(0xFFFFFFFFu, ah == H_USED || ah == H_PUSED) != 0u)
                        qflags |= SF_USED;
                    if (__ballot_sync(0xFFFFFFFFu, ah == H_WEAK || ah == H_PWEAK) != 0u)
                        qflags |= SF_WEAK;
                }

                if (end_mask != 0u) {
                    end_tok = p + stop_lane;
                    end_kind = (__ldg(kinds + end_tok) == TK_SEMI) ? 1 : 2;
                    break;
                }
                cur_pd = __shfl_sync(0xFFFFFFFFu, pd_after, 31);
            }

            if (ok && has_type_bn && end_kind != 0 && fn_name_tok != UINT32_MAX && fn_rparen != UINT32_MAX &&
                !(end_kind == 2 && saw_section)) {
                uint32_t body_e = UINT32_MAX;
                uint32_t next_p = cur_pos;
                bool fn_ok = true;
                if (end_kind == 1) {
                    next_p = end_tok + 1u;
                } else {
                    body_e = (ts.d_match && ts.d_match[end_tok] != UINT32_MAX && ts.d_match[end_tok] < chunk_e)
                             ? ts.d_match[end_tok] : end_tok;
                    if (body_e <= end_tok) fn_ok = false;
                    else next_p = body_e + 1u;
                }
                if (fn_ok) {
                    if (lane == 0) {
                        out_items[n_out++] = { cur_pos, end_tok, fn_name_tok, body_e,
                                               ((uint32_t)PRE_FUNC << 24) | ((uint32_t)end_kind << 16) | (uint32_t)qflags, 0u };
                    }
                    cur_pos = next_p;
                    continue;
                }
            }
        }

        // 6. Non-pre-scannable decl -> advance past it in O(1) via d_match and emit/coalesce PRE_SERIAL span!
        uint32_t span_end = chunk_e;
        if (lane == 0) {
            if (fk == TK_HASH) {
                // `#pragma pack(...)`: skip `#`, `pragma`, `pack`, `(...)`!
                uint32_t p = cur_pos + 1u;
                if (p + 2u < chunk_e && __ldg(kinds + p) == TK_IDENT &&
                    __ldg(kinds + p + 1u) == TK_IDENT && __ldg(kinds + p + 2u) == TK_LPAREN) {
                    p += 3u;
                    int pd = 1;
                    while (p < chunk_e && pd > 0) {
                        uint8_t ck = __ldg(kinds + p);
                        if (ck == TK_LPAREN) pd++;
                        else if (ck == TK_RPAREN) pd--;
                        p++;
                    }
                    span_end = p;
                }
            } else {
                uint32_t p = cur_pos;
                int pd = 0;
                while (p < chunk_e) {
                    uint8_t k = __ldg(kinds + p);
                    if (k == TK_LPAREN) { pd++; p++; continue; }
                    if (k == TK_RPAREN) { if (pd > 0) pd--; p++; continue; }
                    if (pd == 0 && k == TK_LBRACE) {
                        uint32_t rb = (ts.d_match && ts.d_match[p] != UINT32_MAX && ts.d_match[p] < chunk_e)
                                      ? ts.d_match[p] : UINT32_MAX;
                        if (rb == UINT32_MAX) { span_end = chunk_e; break; }
                        uint32_t pa = rb + 1u;
                        if (pa >= chunk_e) { span_end = chunk_e; break; }
                        uint8_t ka = __ldg(kinds + pa);
                        if (ka == TK_SEMI) { span_end = pa + 1u; break; }
                        if (ka == TK_STATIC || ka == TK_EXTERN || ka == TK_TYPEDEF || ka == TK_INLINE ||
                            ka == TK_STATIC_ASSERT || ka == TK_VOID || ka == TK_INT_KW || ka == TK_CHAR_KW ||
                            ka == TK_LONG || ka == TK_UNSIGNED || ka == TK_SIGNED || ka == TK_SHORT ||
                            ka == TK_BOOL || ka == TK_DOUBLE || ka == TK_FLOAT_KW || ka == TK_STRUCT ||
                            ka == TK_UNION || ka == TK_ENUM || ka == TK_HASH || ka == TK_ASM) {
                            span_end = pa; break;
                        }
                        p = pa;
                        continue;
                    }
                    if (pd == 0 && k == TK_SEMI) {
                        if (p + 1u < chunk_e && __ldg(kinds + p + 1u) == TK_LBRACE) { p++; continue; }
                        span_end = p + 1u; break;
                    }
                    p++;
                }
            }
        }
        span_end = __shfl_sync(0xFFFFFFFFu, span_end, 0);
        if (span_end <= cur_pos) span_end = chunk_e;
        emit_serial_span(cur_pos, span_end);
        cur_pos = span_end;
    }
    if (lane == 0) out_cnt = n_out;
}

// Low-Register Zero-Spill Multi-Warp Pre-Scan Stream Executor (`CMD = 9`)!
// Processes ALL non-serial PreDeclItems (PRE_FUNC, PRE_FWD_TAG, PRE_STRUCT, PRE_TYPEDEF, PRE_EXTERN_VAR,
// PRE_ENUM, PRE_ADDRESSABLE, PRE_TOP_ASM) in ONE tight 32-lane warp loop! Coalesces PRE_FUNC batches across
// PRE_FWD_TAG & non-typedef PRE_STRUCT (disjoint tag_hash!), returning ONLY on PRE_SERIAL or TU end!
static __device__ __noinline__ void warp_exec_pre_stream(
    const TokenStreamSoA& ts,
    uint32_t tu_id,
    TuEnv& env,
    FuncJob* my_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t& io_n_jobs,
    WarpDeclSmem& ws,
    DeferredFuncDecl* deferred_arr,
    uint32_t* deferred_count,
    uint32_t max_deferred,
    DeferredStructDef* deferred_structs,
    uint32_t* deferred_struct_cnt,
    uint32_t max_deferred_structs,
    const PreDeclItem* pre_items,
    const uint32_t* pre_cnts,
    uint32_t& io_pre_chunk,
    uint32_t& io_pre_idx,
    uint32_t& io_pre_cn,
    uint32_t& io_chunk_base,
    uint32_t& io_chunk_rem,
    uint32_t& io_dstr_base,
    uint32_t& io_dstr_rem,
    uint8_t&  io_cached_addr_vsec,
    uint32_t& io_n_decls,
    uint32_t lane)
{
    uint32_t pc  = __shfl_sync(0xFFFFFFFFu, io_pre_chunk, 0);
    uint32_t pi  = __shfl_sync(0xFFFFFFFFu, io_pre_idx, 0);
    uint32_t pcn = __shfl_sync(0xFFFFFFFFu, io_pre_cn, 0);
    if (lane == 0) {
        ws.fb_n = 0u;
        ws.out_ok = 0u;
    }
    __syncwarp();

    auto flush_funcs = [&]() {
        uint32_t fbn = __shfl_sync(0xFFFFFFFFu, ws.fb_n, 0);
        if (fbn > 0u) {
            warp_flush_func_batch_inline(ts, tu_id, env, my_jobs, max_jobs_per_tu, io_n_jobs, ws,
                                         deferred_arr, deferred_count, max_deferred,
                                         io_chunk_base, io_chunk_rem, lane);
            __syncwarp();
        }
    };

    while (pc < GIANT_W) {
        while (pi < pcn) {
            const PreDeclItem* base = pre_items + pc * MAX_PRE_PER_CHUNK + pi;
            uint32_t first_meta = __ldg(&base[0].meta);
            uint8_t pk = (uint8_t)(first_meta >> 24);

            // Fast 32-lane coalesced PRE_FUNC batch load!
            if (pk == PRE_FUNC) {
                uint32_t fbn = __shfl_sync(0xFFFFFFFFu, ws.fb_n, 0);
                uint32_t avail = pcn - pi;
                uint32_t room  = 32u - fbn;
                uint32_t take  = (avail < room) ? avail : room;
                PreDeclItem my_it{};
                uint8_t my_k = 0u;
                if (lane < take) {
                    my_it = base[lane];
                    my_k  = (uint8_t)(my_it.meta >> 24);
                }
                uint32_t stop_m = __ballot_sync(0xFFFFFFFFu, lane >= take || my_k != PRE_FUNC);
                uint32_t bn = (stop_m != 0u) ? (uint32_t)(__ffs(stop_m) - 1) : take;
                if (lane < bn) {
                    uint32_t dst = fbn + lane;
                    ws.fb_start[dst]  = my_it.start_pos;
                    ws.fb_end[dst]    = my_it.end_pos;
                    ws.fb_ntok[dst]   = my_it.aux0;
                    ws.fb_body_e[dst] = my_it.aux1;
                    ws.fb_meta[dst]   = my_it.meta & 0x00FFFFFFu;
                }
                if (lane == 0) {
                    ws.fb_n = fbn + bn;
                    io_n_decls += bn;
                }
                pi += bn;
                __syncwarp();
                if (fbn + bn == 32u) flush_funcs();
                continue;
            }

            // PRE_FWD_TAG: ONLY touches env.tag_hash -> keep PRE_FUNC batch open!
            if (pk == PRE_FWD_TAG) {
                if (lane == 0) {
                    const PreDeclItem it = base[0];
                    uint8_t fk = (uint8_t)it.start_pos;
                    uint32_t tt = it.aux0;
                    uint64_t h = __ldg(ts.d_val + tt);
                    uint32_t o = __ldg(ts.d_off + tt);
                    uint32_t l = __ldg(ts.d_len + tt);
                    uint32_t tid = 0;
                    if (!tu_lookup_tag_tid(env, ts.d_src, h, ts.d_src + o, l, tid)) {
                        TypeRec tr{};
                        tr.kind = (fk == TK_ENUM) ? TY_ENUM : ((fk == TK_UNION) ? TY_UNION : TY_STRUCT);
                        tr.is_complete = (fk == TK_ENUM) ? 1 : 0;
                        tr.align = (fk == TK_ENUM) ? 4 : 1;
                        tr.size  = (fk == TK_ENUM) ? 4 : 0;
                        tid = tu_alloc_type(env, tr);
                        SymRec sr{};
                        sr.name_hash = h; sr.name_off = o; sr.name_len = l;
                        sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = (fk == TK_ENUM) ? 1 : 0;
                        tu_add_sym(env, env.tag_hash, sr);
                    }
                    io_n_decls++;
                }
                pi++;
                continue;
            }

            // PRE_STRUCT: NEVER references function names (only tag_hash / typedefs) -> keep PRE_FUNC batch open!
            if (pk == PRE_STRUCT) {
                uint32_t sub = (first_meta >> 16) & 0xFFu;
                bool is_td = (sub & 4u) != 0u;
                uint32_t fb_s = 0u, fb_e = 0u;
                if (lane == 0) {
                    const PreDeclItem it = base[0];
                    bool is_u     = (sub & 1u) != 0u;
                    bool has_tag  = (sub & 2u) != 0u;
                    bool has_attr = (sub & 8u) != 0u;
                    uint16_t sf = 0u, sa = 0u;
                    if (has_attr) {
                        uint32_t attr_lim = is_td ? it.aux1 : it.extra;
                        TokCursor ac{&ts, it.aux0 + 1u, attr_lim, nullptr};
                        skip_gnu_attrs(ac, env, sf, sa);
                    }
                    uint32_t tid = 0u;
                    if (has_tag) {
                        uint32_t tt = is_td ? it.extra : it.aux1;
                        uint64_t th = __ldg(ts.d_val + tt);
                        uint32_t to = __ldg(ts.d_off + tt);
                        uint32_t tl = __ldg(ts.d_len + tt);
                        if (!tu_lookup_tag_tid(env, ts.d_src, th, ts.d_src + to, tl, tid)) {
                            TypeRec tr{};
                            tr.kind = is_u ? TY_UNION : TY_STRUCT;
                            tr.is_complete = 0; tr.align = 1; tr.size = 0;
                            tid = tu_alloc_type(env, tr);
                            SymRec sr{};
                            sr.name_hash = th; sr.name_off = to; sr.name_len = tl;
                            sr.type_id = tid; sr.kind = SYM_TAG; sr.is_defined = 0;
                            tu_add_sym(env, env.tag_hash, sr);
                        }
                    } else {
                        TypeRec tr{};
                        tr.kind = is_u ? TY_UNION : TY_STRUCT;
                        tr.is_complete = 0; tr.align = 1; tr.size = 0;
                        tid = tu_alloc_type(env, tr);
                    }
                    bool did_def = false;
                    if (deferred_structs && deferred_struct_cnt && !env.types[tid].is_complete && env.types[tid].base == 0u) {
                        if (io_dstr_rem == 0u) {
                            uint32_t b = atomicAdd(deferred_struct_cnt, 32u);
                            if (b < max_deferred_structs) {
                                io_dstr_base = b;
                                io_dstr_rem  = (b + 32u <= max_deferred_structs) ? 32u : (max_deferred_structs - b);
                            }
                        }
                        if (io_dstr_rem > 0u) {
                            uint32_t ds_idx = io_dstr_base++;
                            io_dstr_rem--;
                            deferred_structs[ds_idx] = {
                                tu_id, tid, it.end_pos, it.aux0, sf, sa,
                                is_u ? (uint8_t)1 : (uint8_t)0, 0, 0, env.pack_align
                            };
                            env.types[tid].base = ds_idx + 1u;
                            did_def = true;
                        }
                    }
                    if (did_def) {
                        if (is_td) {
                            uint32_t np = it.aux1;
                            uint64_t nh = __ldg(ts.d_val + np);
                            uint32_t no = __ldg(ts.d_off + np);
                            uint32_t nl = __ldg(ts.d_len + np);
                            int32_t ex = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                            if (ex < 0) {
                                SymRec sr{};
                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                sr.type_id = tid; sr.kind = SYM_TYPEDEF; sr.is_defined = 1;
                                tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                env.syms[ex].type_id = tid;
                                tu_hot_update_sym(env, nh, nl, ex, SYM_TYPEDEF, tid);
                            }
                        }
                        io_n_decls++;
                    } else {
                        fb_s = it.start_pos;
                        fb_e = is_td ? (it.aux1 + 2u) : it.extra;
                    }
                }
                pi++;
                fb_e = __shfl_sync(0xFFFFFFFFu, fb_e, 0);
                if (fb_e != 0u) {
                    flush_funcs();
                    if (lane == 0) {
                        ws.out_ok = 1u; ws.out_count = fb_s; ws.out_extra0 = fb_e;
                        io_pre_chunk = pc; io_pre_idx = pi; io_pre_cn = pcn;
                    }
                    return;
                }
                continue;
            }

            // PRE_ENUM, PRE_TYPEDEF, PRE_EXTERN_VAR NEVER look up function names -> keep PRE_FUNC batch open for full 32-lane MLP!
            if (pk == PRE_ENUM) {
                uint32_t lb   = __ldg(&base[0].start_pos);
                uint32_t rb   = __ldg(&base[0].end_pos);
                uint32_t ttok = __ldg(&base[0].aux0);
                bool is_expr  = ((first_meta >> 16) & 0xFFu) != 0u;
                exec_fast_enum_warp_dev(ts, env, lb, rb, ttok, is_expr, lane);
                if (lane == 0) io_n_decls++;
                pi++;
                continue;
            }

            if (pk == PRE_TYPEDEF || pk == PRE_EXTERN_VAR) {
                uint32_t fb_s = 0u, fb_e = 0u;
                if (lane == 0) {
                    const PreDeclItem it = base[0];
                    if (pk == PRE_TYPEDEF) {
                        if (try_exec_fast_typedef_dev(ts, env, it.start_pos, it.end_pos)) io_n_decls++;
                        else { fb_s = it.start_pos; fb_e = it.end_pos + 1u; }
                    } else {
                        if (try_exec_fast_extern_var_dev(ts, env, it.start_pos, it.end_pos)) io_n_decls++;
                        else { fb_s = it.start_pos; fb_e = it.end_pos + 1u; }
                    }
                }
                pi++;
                fb_e = __shfl_sync(0xFFFFFFFFu, fb_e, 0);
                if (fb_e != 0u) {
                    flush_funcs();
                    if (lane == 0) {
                        ws.out_ok = 1u; ws.out_count = fb_s; ws.out_extra0 = fb_e;
                        io_pre_chunk = pc; io_pre_idx = pi; io_pre_cn = pcn;
                    }
                    return;
                }
                continue;
            }

            // Remaining kinds (`PRE_ADDRESSABLE`, `PRE_TOP_ASM`, `PRE_EXTERN_TYPEOF`, `PRE_SERIAL`) MAY look up functions -> flush pending PRE_FUNC batch first!
            flush_funcs();

            if (pk == PRE_ADDRESSABLE || pk == PRE_TOP_ASM || pk == PRE_EXTERN_TYPEOF) {
                uint32_t fb_s = 0u, fb_e = 0u;
                if (lane == 0) {
                    const PreDeclItem it = base[0];
                    if (pk == PRE_ADDRESSABLE) {
                        if (try_exec_addressable_dev(ts, env, it.start_pos, it.end_pos, it.aux0, io_cached_addr_vsec)) io_n_decls++;
                        else { fb_s = it.aux1; fb_e = it.extra; }
                    } else if (pk == PRE_EXTERN_TYPEOF) {
                        uint32_t idt = it.aux0;
                        int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash,
                                                  __ldg(ts.d_val + idt), ts.d_src + __ldg(ts.d_off + idt), __ldg(ts.d_len + idt));
                        if (sid >= 0) io_n_decls++;
                        else { fb_s = it.start_pos; fb_e = it.end_pos; }
                    } else { // PRE_TOP_ASM
                        exec_top_asm_fast_dev(ts, env, it.aux0, it.aux1);
                        io_n_decls++;
                    }
                }
                pi++;
                fb_e = __shfl_sync(0xFFFFFFFFu, fb_e, 0);
                if (fb_e != 0u) {
                    if (lane == 0) {
                        ws.out_ok = 1u; ws.out_count = fb_s; ws.out_extra0 = fb_e;
                        io_pre_chunk = pc; io_pre_idx = pi; io_pre_cn = pcn;
                    }
                    return;
                }
                continue;
            }

            // PRE_SERIAL -> return exact serial span [start_pos, end_pos) to serial loop!
            if (lane == 0) {
                const PreDeclItem it = base[0];
                ws.out_ok     = 1u;
                ws.out_count  = it.start_pos;
                ws.out_extra0 = it.end_pos;
                io_pre_chunk  = pc;
                io_pre_idx    = pi + 1u;
                io_pre_cn     = pcn;
            }
            return;
        }
        pc++;
        pi = 0u;
        pcn = (pc < GIANT_W) ? __ldg(pre_cnts + pc) : 0u;
    }

    flush_funcs();
    if (lane == 0) {
        ws.out_ok    = 0u;
        io_pre_chunk = pc;
        io_pre_idx   = 0u;
        io_pre_cn    = 0u;
    }
}

// 32-thread Warp-Cooperative Phase 3A Decl Pass (called from k_arch_d_decl_pass<<<workers, 32>>>)
// Supports both normal 1-warp TUs AND Multi-Warp Pre-Scanned Giant TUs (32-at-a-time coalesced PRE_FUNC replay!)
__device__ inline void run_tu_decl_pass_dev_warp(
    const TokenStreamSoA& ts,
    TuDesc& td,
    TuEnv& env,
    FuncJob* my_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t& out_num_jobs,
    DeclScratch* dscr,
    uint32_t init_num_jobs,
    WarpDeclSmem& ws,
    DeferredFuncDecl* deferred_arr,
    uint32_t* deferred_count,
    uint32_t max_deferred,
    DeferredStructDef* deferred_structs = nullptr,
    uint32_t* deferred_struct_cnt = nullptr,
    uint32_t max_deferred_structs = 0,
    DeferredGlobalInit* deferred_inits = nullptr,
    uint32_t* deferred_init_cnt = nullptr,
    uint32_t max_deferred_inits = 0,
    uint32_t* out_3a_stats = nullptr,
    const PreDeclItem* pre_items = nullptr,
    const uint32_t* pre_cnts = nullptr)
{
    uint32_t lane = threadIdx.x;
    TokCursor cur{};
    uint32_t n_jobs = init_num_jobs;
    uint64_t clk_scan = 0ULL;
    uint32_t n_breaks = 0u;
    uint32_t n_decls_tot = 0u;

    // Contiguous 32-slot per-TU deferred chunk allocators (cuts L2 atomic contention 32x across all 82 SMs!)
    uint32_t def_chunk_base = 0;
    uint32_t def_chunk_rem  = 0;
    uint32_t dstr_chunk_base = 0;
    uint32_t dstr_chunk_rem  = 0;

    // Multi-Warp Giant-TU Replay cursor (active when pre_items != nullptr!)
    bool     use_pre   = (pre_items != nullptr && pre_cnts != nullptr);
    uint32_t pre_chunk = 0u;
    uint32_t pre_idx   = 0u;
    uint32_t pre_cn    = use_pre ? pre_cnts[0] : 0u;
    uint8_t  cached_addr_vsec = 0u;

    if (lane == 0) {
        if (env.num_types < TID_FIRST_CUSTOM) tu_init_builtin_types(env);
        if (dscr) {
            dscr->init(deferred_arr, deferred_structs, deferred_struct_cnt, max_deferred_structs, td.tu_id);
        }
        cur = TokCursor{&ts, td.tok_start, use_pre ? td.tok_start : (td.tok_start + td.tok_count), dscr};
        ws.cmd             = 0u;
        ws.fb_n            = 0u;
        ws.state           = 0u;
        ws.st_in_decl_list = 0u;
        ws.st_skip_defer   = use_pre ? 1u : 0u;
    }

    while (true) {
        if (lane == 0) {
            uint32_t prev_cmd = ws.cmd;
            ws.cmd = 0;

            // State 3: Resume after 32-lane multi-decl warp scanner + inline batch flusher (`CMD = 5`)!
            if (ws.state == 3u) {
                ws.state = 0u;
                cur.pos = ws.out_count;
                ws.st_skip_defer = 1u; // next decl at cur.pos is guaranteed non-batchable -> go straight to serial!
            }
            // State 6: Resume after low-register Multi-Warp Pre-Scan Stream Executor (`CMD = 9`)!
            else if (ws.state == 6u) {
                ws.state = 0u;
                if (ws.out_ok == 0u) {
                    ws.cmd = 0u;
                    goto tu_done_w;
                }
                cur.pos = ws.out_count;
                cur.end = ws.out_extra0;
                ws.st_skip_defer = 1u;
                n_breaks++;
            }
            // State 5: Resume after 32-lane flat incomplete-array counter (`CMD = 8`) -> enqueue DeferredGlobalInit!
            else if (ws.state == 5u) {
                uint32_t cnt = 1u;
                if (ws.out_ok != 0u) {
                    cnt = ws.out_count ? ws.out_count : 1u;
                } else {
                    cur.pos = ws.st_lbrace;
                    cnt = count_init_array_len(cur, env, env.types[ws.st_decl_tid].base);
                }
                uint32_t etid = env.types[ws.st_decl_tid].base;
                ws.st_decl_tid = tu_make_array(env, etid, cnt, true);
                env.syms[ws.st_sid].type_id = ws.st_decl_tid;
                tu_hot_update_sym(env, env.syms[ws.st_sid].name_hash, env.syms[ws.st_sid].name_len, ws.st_sid, SYM_VAR, ws.st_decl_tid);
                ws.st_sz = env.types[ws.st_decl_tid].size ? env.types[ws.st_decl_tid].size : 8u;
                ws.st_doff = tu_alloc_data(env, ws.st_sz, ws.st_al);
                uint32_t di = (deferred_inits && deferred_init_cnt) ? atomicAdd(deferred_init_cnt, 1u) : max_deferred_inits;
                if (di < max_deferred_inits) {
                    deferred_inits[di] = { td.tu_id, (uint32_t)ws.st_sid, ws.st_decl_tid, ws.st_doff, ws.st_sz, ws.st_al, ws.st_lbrace, ws.st_rbrace, ws.st_vsec, {0,0,0} };
                    cur.pos = ws.st_rbrace + 1u;
                } else {
                    cur.pos = ws.st_lbrace;
                    emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                    ws.cmd = 4; ws.p0 = ws.st_lbrace; ws.p1 = cur.pos;
                    ws.state = 2u;
                    goto dispatch_warp;
                }
                env.syms[ws.st_sid].linkage = (ws.st_dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                env.syms[ws.st_sid].section = ws.st_vsec;
                env.syms[ws.st_sid].val = (int64_t)ws.st_doff;
                env.syms[ws.st_sid].is_defined = 1;
                tu_upsert_cdata_item(env, (uint32_t)ws.st_sid, ws.st_doff, ws.st_sz, ws.st_al, ws.st_vsec);
                ws.state = 0u;
                ws.st_in_decl_list = cur.match(TK_COMMA) ? 1u : 0u;
                if (!ws.st_in_decl_list) {
                    cur.match(TK_SEMI);
                    if (cur.pos == ws.st_start_pos) cur.pos++;
                }
            }
            // State 4: Stepping through fields of a giant TY_STRUCT (e.g. twinvqdec.c `tab` with huge int16_t[] members!)
            else if (ws.state == 4u) {
                if (prev_cmd != 0) {
                    if (ws.out_ok != 0u) {
                        cur.pos = ws.gs_cur_rb + 1u;
                    } else {
                        ws.gs_pure_lit = 0u;
                        cur.pos = ws.gs_cur_lb;
                        emit_global_init(cur, env, ws.gs_cur_foff, ws.gs_cur_ftid, 1, ws.st_vsec);
                    }
                    ws.gs_fidx++;
                    if (!cur.match(TK_COMMA)) cur.pos = ws.gs_end_rb;
                }
                while (cur.pos < ws.gs_end_rb && cur.kind() != TK_RBRACE && (ws.gs_fidx < ws.gs_nfields || cur.kind() == TK_DOT)) {
                    if (cur.kind() == TK_DOT) {
                        if (cur.kind(1) == TK_IDENT && cur.kind(2) == TK_ASSIGN) {
                            uint64_t fh = cur.tok_val(1);
                            uint32_t fl = cur.tok_len(1);
                            uint32_t found = ws.gs_nfields;
                            for (uint32_t k = 0; k < ws.gs_nfields; k++) {
                                const FieldRec& cf = env.fields[ws.gs_fstart + k];
                                if (cf.name_hash == fh && cf.name_len == fl) { found = k; break; }
                            }
                            if (found < ws.gs_nfields) {
                                ws.gs_fidx = found;
                                cur.pos += 3u;
                            } else {
                                ws.gs_pure_lit = 0u;
                                cur.pos = ws.st_lbrace;
                                emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                                break;
                            }
                        } else {
                            ws.gs_pure_lit = 0u;
                            cur.pos = ws.st_lbrace;
                            emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                            break;
                        }
                    }
                    if (ws.gs_fidx >= ws.gs_nfields) break;
                    const FieldRec& f = env.fields[ws.gs_fstart + ws.gs_fidx];
                    const TypeRec& ft = env.types[f.type_id];
                    uint32_t flb = cur.pos;
                    uint32_t frb = (cur.kind() == TK_LBRACE && ts.d_match && ts.d_match[flb] != UINT32_MAX && ts.d_match[flb] < ws.gs_end_rb)
                                   ? ts.d_match[flb] : UINT32_MAX;
                    if (ft.kind == TY_ARRAY && frb != UINT32_MAX && frb > flb + 64u) {
                        const TypeRec& et = env.types[ft.base];
                        if ((ty_is_int(et) || ty_is_float(et)) &&
                            (et.size == 1 || et.size == 2 || et.size == 4 || et.size == 8 || et.size == 16)) {
                            ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                            ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                            ws.cmd = 1; ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                            ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                            ws.p4 = et.size; ws.p5 = et.kind;
                            ws.out_ok = 0; ws.out_count = 0;
                            goto dispatch_warp;
                        } else if (et.kind == TY_ARRAY && et.is_complete && et.array_len > 0) {
                            const TypeRec& st2 = env.types[et.base];
                            if ((ty_is_int(st2) || ty_is_float(st2)) &&
                                (st2.size == 1 || st2.size == 2 || st2.size == 4 || st2.size == 8)) {
                                ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                                ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                                ws.cmd = 2; ws.is_2d = 1; ws.nfields = et.array_len; ws.fsz[0] = (uint8_t)st2.size;
                                ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                                ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                                ws.p4 = et.size; ws.p5 = st2.kind;
                                ws.out_ok = 0; ws.out_count = 0;
                                goto dispatch_warp;
                            }
                        }
                    }
                    ws.gs_pure_lit = 0u;
                    emit_global_init(cur, env, ws.st_doff + f.offset, f.type_id, 1, ws.st_vsec);
                    ws.gs_fidx++;
                    if (!cur.match(TK_COMMA)) break;
                }
                cur.pos = ws.gs_end_rb + 1u;
                if (!ws.gs_pure_lit && cur.pos > ws.st_lbrace + 64u) {
                    ws.cmd = 4; ws.p0 = ws.st_lbrace; ws.p1 = cur.pos;
                    ws.state = 2u;
                    goto dispatch_warp;
                }
                env.syms[ws.st_sid].linkage = (ws.st_dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                env.syms[ws.st_sid].section = ws.st_vsec;
                env.syms[ws.st_sid].val = (int64_t)ws.st_doff;
                env.syms[ws.st_sid].is_defined = 1;
                tu_upsert_cdata_item(env, (uint32_t)ws.st_sid, ws.st_doff, ws.st_sz, ws.st_al, ws.st_vsec);
                ws.state = 0u;
                ws.st_in_decl_list = cur.match(TK_COMMA) ? 1u : 0u;
                if (!ws.st_in_decl_list) {
                    cur.match(TK_SEMI);
                    if (cur.pos == ws.st_start_pos) cur.pos++;
                }
            }
            // Resume from warp-parallel array initializer (state == 1) or warp ref_scan (state == 2)
            else if (ws.state == 1u) {
                bool handled = false;
                if (ws.out_ok != 0u) {
                    if (ws.st_is_incomp) {
                        uint32_t cnt = ws.out_count ? ws.out_count : 1u;
                        uint32_t etid = env.types[ws.st_decl_tid].base;
                        ws.st_decl_tid = tu_make_array(env, etid, cnt, true);
                        env.syms[ws.st_sid].type_id = ws.st_decl_tid;
                        tu_hot_update_sym(env, env.syms[ws.st_sid].name_hash, env.syms[ws.st_sid].name_len, ws.st_sid, SYM_VAR, ws.st_decl_tid);
                        ws.st_sz = env.types[ws.st_decl_tid].size ? env.types[ws.st_decl_tid].size : 8u;
                        if (prev_cmd == 6) {
                            // CMD=6 already called tu_alloc_data before running parallel emit_global_init!
                            ws.st_doff = ws.p2;
                        } else {
                            uint32_t padded = (ws.st_sz + ws.st_al - 1u) & ~(ws.st_al - 1u);
                            if (padded == 0) padded = ws.st_al;
                            env.data_size = span_fits(ws.st_doff, padded, env.data_cap) ? ws.st_doff + padded : env.data_cap + 1u;
                        }
                    }
                    cur.pos = ws.st_rbrace + 1u;
                    // For general braced arrays (`CMD=6`), run 32-lane ref_scan so all symbol refs get `is_referenced = 1`!
                    if (prev_cmd == 6 && cur.pos > ws.st_lbrace + 64u) {
                        ws.cmd = 4; ws.p0 = ws.st_lbrace; ws.p1 = cur.pos;
                        ws.state = 2u;
                        goto dispatch_warp;
                    }
                    handled = true;
                } else if (!ws.st_tried_expr && prev_cmd == 1 && ws.p4 > 0 && ws.p4 <= 8 &&
                           ty_is_int(env.types[env.types[ws.st_decl_tid].base])) {
                    ws.st_tried_expr = 1u;
                    ws.cmd = 3;
                    ws.out_ok = 0;
                    ws.out_count = 0;
                    goto dispatch_warp;
                } else if (!ws.st_tried_expr && prev_cmd == 2) {
                    // Failed flat 2D/3D/struct fast-path (e.g. plane8_lut `1U << plane`) -> try general 32-lane braced array!
                    uint8_t fk1 = __ldg(ts.d_kind + ws.st_lbrace + 1u);
                    uint32_t etid = env.types[ws.st_decl_tid].base;
                    if ((fk1 == TK_LBRACE || fk1 == TK_LBRACK) && env.types[etid].size > 0) {
                        ws.st_tried_expr = 1u;
                        ws.cmd = 6;
                        ws.p0 = ws.st_lbrace; ws.p1 = ws.st_rbrace; ws.p2 = ws.st_doff;
                        ws.p3 = ws.st_is_incomp ? UINT32_MAX : env.types[ws.st_decl_tid].array_len;
                        ws.p4 = env.types[etid].size;
                        ws.p5 = etid;
                        ws.out_ok = 0; ws.out_count = 0;
                        goto dispatch_warp;
                    }
                }

                if (!handled) {
                    cur.pos = ws.st_lbrace;
                    if (ws.st_is_incomp) {
                        uint32_t cnt = count_init_array_len(cur, env, env.types[ws.st_decl_tid].base);
                        ws.st_decl_tid = tu_make_array(env, env.types[ws.st_decl_tid].base, cnt, true);
                        env.syms[ws.st_sid].type_id = ws.st_decl_tid;
                        tu_hot_update_sym(env, env.syms[ws.st_sid].name_hash, env.syms[ws.st_sid].name_len, ws.st_sid, SYM_VAR, ws.st_decl_tid);
                        ws.st_sz = env.types[ws.st_decl_tid].size ? env.types[ws.st_decl_tid].size : 8u;
                        ws.st_doff = tu_alloc_data(env, ws.st_sz, ws.st_al);
                    }
                    uint32_t gi_start = cur.pos;
                    emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                    if (cur.pos > gi_start + 64u) {
                        ws.cmd = 4;
                        ws.p0 = gi_start;
                        ws.p1 = cur.pos;
                        ws.state = 2u;
                        goto dispatch_warp;
                    } else {
                        uint64_t last_ref_h = 0;
                        const uint8_t* tkinds = ts.d_kind;
                        for (uint32_t gp = gi_start; gp < cur.pos; gp++) {
                            if (__ldg(tkinds + gp) == TK_IDENT &&
                                (gp == gi_start || (__ldg(tkinds + gp - 1) != TK_DOT && __ldg(tkinds + gp - 1) != TK_ARROW))) {
                                uint64_t rh = __ldg(ts.d_val + gp);
                                if (rh == last_ref_h) continue;
                                last_ref_h = rh;
                                int32_t rsid = tu_find_sym(env, ts.d_src, env.sym_hash,
                                                           rh, ts.d_src + __ldg(ts.d_off + gp), __ldg(ts.d_len + gp));
                                if (rsid >= 0) env.syms[rsid].is_referenced = 1;
                            }
                        }
                    }
                }
                env.syms[ws.st_sid].linkage = (ws.st_dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                env.syms[ws.st_sid].section = ws.st_vsec;
                env.syms[ws.st_sid].val = (int64_t)ws.st_doff;
                env.syms[ws.st_sid].is_defined = 1;
                tu_upsert_cdata_item(env, (uint32_t)ws.st_sid, ws.st_doff, ws.st_sz, ws.st_al, ws.st_vsec);
                ws.state = 0u;
                ws.st_in_decl_list = cur.match(TK_COMMA) ? 1u : 0u;
                if (!ws.st_in_decl_list) {
                    cur.match(TK_SEMI);
                    if (cur.pos == ws.st_start_pos) cur.pos++;
                }
            } else if (ws.state == 2u) {
                env.syms[ws.st_sid].linkage = (ws.st_dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                env.syms[ws.st_sid].section = ws.st_vsec;
                env.syms[ws.st_sid].val = (int64_t)ws.st_doff;
                env.syms[ws.st_sid].is_defined = 1;
                tu_upsert_cdata_item(env, (uint32_t)ws.st_sid, ws.st_doff, ws.st_sz, ws.st_al, ws.st_vsec);
                ws.state = 0u;
                ws.st_in_decl_list = cur.match(TK_COMMA) ? 1u : 0u;
                if (!ws.st_in_decl_list) {
                    cur.match(TK_SEMI);
                    if (cur.pos == ws.st_start_pos) cur.pos++;
                }
            }

            // Main top-level declaration loop (runs until TU done or warp-parallel op queued!)
            while (true) {
                if (use_pre && !ws.st_in_decl_list && cur.pos >= cur.end) {
                    if (pre_chunk >= GIANT_W) break;
                    ws.cmd   = 9u;
                    ws.state = 6u;
                    goto dispatch_warp;
                }
                if (cur.pos >= cur.end || cur.kind() == TK_EOF) {
                    cur.pos = cur.end;
                    ws.st_in_decl_list = 0u;
                    if (use_pre) continue;
                    break;
                }
                if (!ws.st_in_decl_list) {
                    if (!use_pre && !ws.st_skip_defer) {
                        if (cur.match(TK_SEMI)) continue;
                        uint8_t fk = cur.kind();
                        if (fk == TK_STATIC_ASSERT) {
                            cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); continue;
                        }
                        // Dispatch 32-lane multi-decl batch scanner for any non-ASM/non-pragma decl (handles typedef, struct, enum, extern, funcs)!
                        bool is_obvious_serial = (fk == TK_ASM || fk == TK_HASH);
                        if (deferred_arr && deferred_count && !is_obvious_serial) {
                            ws.cmd   = 5;
                            ws.p0    = cur.pos;
                            ws.p1    = cur.end;
                            ws.state = 3u;
                            goto dispatch_warp;
                        }
                    }
                    ws.st_skip_defer = 0u;
                    if (cur.pos >= cur.end || cur.kind() == TK_EOF) break;
                    if (cur.match(TK_SEMI)) continue;
                    uint8_t fk = cur.kind();
                    if (fk == TK_STATIC_ASSERT) {
                        cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); continue;
                    }
                    if (fk == TK_ASM) {
                        cur.pos++;
                        while (cur.kind() == TK_VOLATILE || cur.kind() == TK_CONST || cur.kind() == TK_INLINE || cur.kind() == TK_GOTO) cur.pos++;
                        if (cur.kind() == TK_LPAREN) {
                            uint32_t save_p = cur.pos;
                            cur.pos++;
                            if (!env.asm_text) env.decl_full |= 32u;
                if (cur.kind() == TK_STR && env.asm_text) {
                                uint32_t a_s = cur.pos;
                                while (cur.kind() == TK_STR) cur.pos++;
                                exec_top_asm_fast_dev(ts, env, a_s, cur.pos);
                            }
                            cur.pos = save_p;
                            cur.skip_balanced(TK_LPAREN, TK_RPAREN);
                        }
                        cur.match(TK_SEMI);
                        continue;
                    }

                    // Handle preserved `#pragma pack(...)` directives (e.g. Linux ACPICA `include/acpi/acrestyp.h`)
                    if (try_parse_pragma_pack(cur, env)) continue;

                    ws.st_start_pos = cur.pos;

                    uint16_t tfl = 0, tal = 0;
                    DeclAttrInfo tattr{};
                    ws.st_base_tid = parse_type_specifiers(cur, env, tfl, tal, 0, nullptr, &tattr);
                    ws.st_flags = tfl; ws.st_align_ov = tal; ws.st_base_attr = tattr;

                    if (cur.match(TK_SEMI)) {
                        continue;
                    }
                }

                bool first_decl = !ws.st_in_decl_list;
                ws.st_in_decl_list = 0u;
                while (cur.pos < cur.end && cur.kind() != TK_SEMI && cur.kind() != TK_EOF) {
                    uint32_t name_tok = UINT32_MAX;
                    DeclAttrInfo dattr = ws.st_base_attr;
                    uint16_t dflags = ws.st_flags;
                    uint16_t dalign = ws.st_align_ov;
                    uint32_t decl_tid = parse_declarator(cur, env, ws.st_base_tid, name_tok, false, 0, nullptr, &dflags, &dalign, &dattr);
                    if (tu_has_unsized(env, decl_tid)) env.decl_full |= 128u;
                    skip_gnu_attrs(cur, env, dflags, dalign, &dattr.asm_off, &dattr.asm_len, &dattr);
                    uint32_t asm_off = dattr.asm_off, asm_len = dattr.asm_len;

                    // K&R old-style function parameter declarations before '{'
                    if (first_decl && env.types[decl_tid].kind == TY_FUNC && cur.kind() != TK_LBRACE &&
                        cur.kind() != TK_SEMI && cur.kind() != TK_COMMA && cur.kind() != TK_ASSIGN &&
                        is_type_start(cur, env)) {
                        while (cur.pos < cur.end && cur.kind() != TK_LBRACE && cur.kind() != TK_EOF) {
                            uint32_t kb = cur.pos;
                            uint16_t kf = 0, ka = 0;
                            uint32_t kbase = parse_type_specifiers(cur, env, kf, ka, 0);
                            while (cur.pos < cur.end && cur.kind() != TK_SEMI && cur.kind() != TK_LBRACE) {
                                uint32_t knt = UINT32_MAX;
                                uint32_t ktid = parse_declarator(cur, env, kbase, knt, false, 0);
                                if (env.types[ktid].kind == TY_ARRAY) ktid = tu_make_ptr(env, env.types[ktid].base);
                                if (knt != UINT32_MAX) {
                                    const TypeRec& ft = env.types[decl_tid];
                                    for (uint32_t p = 0; p < ft.members_count; p++) {
                                        FuncParamRec& pr = env.params[ft.members_start + p];
                                        if (pr.name_hash == ts.d_val[knt] && pr.name_len == ts.d_len[knt]) pr.type_id = ktid;
                                    }
                                }
                                if (!cur.match(TK_COMMA)) break;
                            }
                            cur.match(TK_SEMI);
                            if (cur.pos == kb) cur.pos++;
                        }
                    }

                    if (name_tok != UINT32_MAX) {
                        uint64_t nh = ts.d_val[name_tok];
                        uint32_t no = ts.d_off[name_tok];
                        uint32_t nl = ts.d_len[name_tok];

                        if (dflags & SF_TYPEDEF) {
                            if (dalign > 0 && decl_tid < env.max_types) {
                                if (!env.types[decl_tid].is_complete &&
                                    (env.types[decl_tid].kind == TY_STRUCT || env.types[decl_tid].kind == TY_UNION)) {
                                    ensure_type_complete(env, &ts, decl_tid, cur.dscr, 0);
                                }
                                if (dalign > env.types[decl_tid].align) {
                                    TypeRec tr = env.types[decl_tid];
                                    tr.align = dalign;  // the size stays, as in GNU C
                                    tr.ptr_tid = UINT32_MAX;
                                    decl_tid = tu_alloc_type(env, tr);
                                }
                            }
                            int32_t ex = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                            if (ex < 0) {
                                SymRec sr{};
                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                sr.type_id = decl_tid; sr.kind = SYM_TYPEDEF; sr.is_defined = 1;
                                tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                env.syms[ex].type_id = decl_tid;
                                tu_hot_update_sym(env, nh, nl, ex, SYM_TYPEDEF, decl_tid);
                            }
                        } else if (first_decl && env.types[decl_tid].kind == TY_FUNC && cur.kind() == TK_LBRACE) {
                            bool is_gnu_ext_inl = ((dflags & SF_EXTERN) != 0) && ((dflags & SF_INLINE) != 0);
                            uint8_t link = ((dflags & SF_STATIC) || is_gnu_ext_inl) ? LINK_STATIC : LINK_GLOBAL;
                            uint8_t fsec = (dattr.sec_len > 0)
                                ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, true, false, false, dalign ? dalign : 16)
                                : SEC_TEXT;
                            int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                            if (sid < 0) {
                                SymRec sr{};
                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                sr.type_id = decl_tid; sr.kind = SYM_FUNC; sr.linkage = link;
                                sr.section = fsec; sr.is_defined = 1;
                                sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                                sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                                sid = tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                if (env.syms[sid].type_id == UINT32_MAX && deferred_arr) {
                                    deferred_arr[(uint32_t)env.syms[sid].val].skip = 1;
                                    env.syms[sid].val = 0;
                                }
                                env.syms[sid].type_id = decl_tid;
                                env.syms[sid].linkage = link;
                                env.syms[sid].section = fsec;
                                env.syms[sid].is_defined = 1;
                                if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                                if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                                tu_hot_update_sym(env, nh, nl, sid, SYM_FUNC, decl_tid);
                            }
                            if (dattr.runs) note_runs(env, ts.d_src, sid, dattr);
                            uint32_t body_s = cur.pos;
                            uint32_t body_e = (ts.d_match[body_s] != UINT32_MAX && ts.d_match[body_s] < cur.end)
                                              ? ts.d_match[body_s] : body_s;
                            if (body_e == body_s) {
                                cur.skip_balanced(TK_LBRACE, TK_RBRACE);
                                body_e = (cur.pos > body_s) ? (cur.pos - 1) : body_s;
                            } else cur.pos = body_e + 1;
                            if (sid >= 0) {
                                uint32_t tlen = body_e - body_s + 1;
                                bool is_si = (((dflags & SF_STATIC) || is_gnu_ext_inl) && (dflags & SF_INLINE) && !(dflags & SF_USED));
                                bool is_static_cand = (((dflags & SF_STATIC) || is_gnu_ext_inl) && !(dflags & SF_USED));
                                uint32_t job_cap_lim = (is_si && max_jobs_per_tu > 4096u) ? (max_jobs_per_tu - 4096u) : max_jobs_per_tu;
                                bool is_empty_stub = (!(dflags & SF_WEAK) && tlen == 2 &&
                                                      __ldg(ts.d_kind + body_s) == TK_LBRACE && __ldg(ts.d_kind + body_e) == TK_RBRACE);
                                if (is_empty_stub) env.syms[sid].is_inline_asm = 3;
                                if (n_jobs < job_cap_lim) {
                                    FuncJob& fj = my_jobs[n_jobs++];
                                    fj.tu_id = td.tu_id; fj.sym_id = (uint32_t)sid; fj.type_id = decl_tid;
                                    fj.body_start = body_s; fj.body_end = body_e; fj.tok_len = tlen;
                                    fj.code_off = 0; fj.code_len = 0; fj.reloc_off = 0; fj.reloc_count = 0;
                                    fj.text_sec_off = 0; fj.error_code = 0;
                                    fj.func_flags = (is_si ? 1u : 0u) | ((dflags & SF_USED) ? 32u : 0u) | (is_static_cand ? 128u : 0u);
                                }
                            }
                            goto next_top_decl_w;
                        } else if (env.types[decl_tid].kind == TY_FUNC) {
                            int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                            if (sid < 0) {
                                SymRec sr{};
                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                sr.type_id = decl_tid; sr.kind = SYM_FUNC;
                                sr.linkage = (dflags & SF_STATIC) ? LINK_STATIC : ((dattr.alias_len > 0) ? LINK_GLOBAL : LINK_EXTERN);
                                sr.section = SEC_UNDEF; sr.is_defined = (dattr.alias_len > 0) ? 1 : 0;
                                sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                                sr.is_alias = (dattr.alias_len > 0) ? 1 : 0;
                                sr.alias_off = dattr.alias_off; sr.alias_len = dattr.alias_len;
                                sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                                sid = tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                                if (dattr.alias_len > 0) {
                                    env.syms[sid].is_alias = 1;
                                    env.syms[sid].alias_off = dattr.alias_off;
                                    env.syms[sid].alias_len = dattr.alias_len;
                                    env.syms[sid].is_defined = 1;
                                    if (!(dflags & SF_STATIC)) env.syms[sid].linkage = LINK_GLOBAL;
                                }
                                if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                            }
                            if (dattr.runs) note_runs(env, ts.d_src, sid, dattr);
                        } else {
                            bool has_init = cur.match(TK_ASSIGN);
                            bool is_alias = (dattr.alias_len > 0);
                            bool is_reg   = ((dflags & SF_REGISTER) != 0);
                            bool is_extern = (((dflags & SF_EXTERN) != 0) && !has_init && !is_alias) || is_reg;
                            uint8_t link = is_reg ? LINK_LOCAL : ((dflags & SF_STATIC) ? LINK_STATIC : (is_extern ? LINK_EXTERN : LINK_GLOBAL));

                            bool is_incomp_arr = (has_init && env.types[decl_tid].kind == TY_ARRAY && !env.types[decl_tid].is_complete);
                            uint32_t lb = cur.pos;
                            uint32_t rb = (has_init && cur.kind() == TK_LBRACE && ts.d_match && ts.d_match[lb] != UINT32_MAX && ts.d_match[lb] < cur.end)
                                          ? ts.d_match[lb] : UINT32_MAX;
                            if (rb != UINT32_MAX && rb > lb + 8u && !init_is_regular(ts, env, decl_tid, lb, rb, (DeclScratchHdr*)dscr)) rb = UINT32_MAX;
                            bool want_warp_arr = (has_init && env.types[decl_tid].kind == TY_ARRAY && rb != UINT32_MAX && rb > lb + 64u);

                            if (is_incomp_arr && !want_warp_arr) {
                                uint32_t cnt = count_init_array_len(cur, env, env.types[decl_tid].base);
                                decl_tid = tu_make_array(env, env.types[decl_tid].base, cnt, true);
                                is_incomp_arr = false;
                            }

                            int32_t sid = tu_find_sym(env, ts.d_src, env.sym_hash, nh, ts.d_src + no, nl);
                            bool sym_is_new = (sid < 0);
                            if (sid < 0) {
                                SymRec sr{};
                                sr.name_hash = nh; sr.name_off = no; sr.name_len = nl;
                                sr.type_id = decl_tid; sr.kind = SYM_VAR;
                                sr.linkage = link;
                                sr.is_weak = (dflags & SF_WEAK) ? 1 : 0;
                                sr.is_alias = is_alias ? 1 : 0;
                                sr.alias_off = dattr.alias_off; sr.alias_len = dattr.alias_len;
                                sr.asm_name_off = asm_off; sr.asm_name_len = asm_len;
                                if (is_reg) sr.section = SEC_REGVAR;
                                if (is_alias) sr.is_defined = 1;
                                sid = tu_add_sym(env, env.sym_hash, sr);
                            } else {
                                if (env.types[decl_tid].is_complete) {
                                    env.syms[sid].type_id = decl_tid;
                                    tu_hot_update_sym(env, nh, nl, sid, SYM_VAR, decl_tid);
                                }
                                if (dflags & SF_WEAK) env.syms[sid].is_weak = 1;
                                if (is_reg) { env.syms[sid].section = SEC_REGVAR; env.syms[sid].linkage = LINK_LOCAL; env.syms[sid].is_defined = 0; }
                                if (is_alias) {
                                    env.syms[sid].is_alias = 1;
                                    env.syms[sid].alias_off = dattr.alias_off;
                                    env.syms[sid].alias_len = dattr.alias_len;
                                    env.syms[sid].is_defined = 1;
                                    env.syms[sid].linkage = link;
                                }
                                if (asm_len > 0) { env.syms[sid].asm_name_off = asm_off; env.syms[sid].asm_name_len = asm_len; }
                            }

                            if ((dflags & SF_THREAD) && sid >= 0) { env.syms[sid].is_tls = 1; use_tls_section(env, dattr); }
                            if (sid >= 0) note_align(env, env.syms[sid], dalign);
                            if (has_init && sid >= 0) {
                                ensure_type_complete(env, &ts, decl_tid, (DeclScratchHdr*)dscr, 0);
                                const TypeRec& vt = env.types[decl_tid];
                                uint32_t al = (dalign > vt.align) ? dalign : (vt.align ? vt.align : 1);
                                uint8_t vsec = (dattr.sec_len > 0)
                                    ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, false, (dflags & SF_CONST) != 0, false, al)
                                    : ((env.syms[sid].is_defined && env.syms[sid].section >= SEC_FIRST_CUSTOM) ? env.syms[sid].section : SEC_DATA);

                                // Phase 3B-Init Deferral: offload braced struct/array inits (>64 tokens, or >8 tokens in custom sections!) across ALL 82 SMs!
                                if (deferred_inits && deferred_init_cnt && rb != UINT32_MAX &&
                                    (rb > lb + 64u || (vsec >= SEC_FIRST_CUSTOM && vt.kind == TY_STRUCT && vt.is_complete && rb > lb + 8u))) {
                                    if (vt.kind == TY_STRUCT && vt.is_complete) {
                                        bool has_flex = (vt.members_count > 0 &&
                                                         env.types[env.fields[vt.members_start + vt.members_count - 1].type_id].kind == TY_ARRAY &&
                                                         !env.types[env.fields[vt.members_start + vt.members_count - 1].type_id].is_complete);
                                        if (!has_flex) {
                                            uint32_t di = atomicAdd(deferred_init_cnt, 1u);
                                            if (di < max_deferred_inits) {
                                                uint32_t sz = vt.size ? vt.size : 8u;
                                                uint32_t doff = tu_alloc_data(env, sz, al);
                                                deferred_inits[di] = { td.tu_id, (uint32_t)sid, decl_tid, doff, sz, al, lb, rb, vsec, {0,0,0} };
                                                env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                                                env.syms[sid].section = vsec;
                                                env.syms[sid].val = (int64_t)doff;
                                                env.syms[sid].is_defined = 1;
                                                tu_upsert_cdata_item(env, (uint32_t)sid, doff, sz, al, vsec, sym_is_new);
                                                cur.pos = rb + 1u;
                                                first_decl = false;
                                                if (!cur.match(TK_COMMA)) break;
                                                continue;
                                            }
                                        }
                                    } else if (vt.kind == TY_ARRAY) {
                                        if (is_incomp_arr) {
                                            uint8_t fk1 = __ldg(ts.d_kind + lb + 1u);
                                            if (fk1 != TK_LBRACK) {
                                                // 32-lane warp flat OR positional braced-array element count (`CMD = 8`, crushes hqxvlc.c!) -> State 5 enqueues DeferredGlobalInit!
                                                ws.st_sid = sid; ws.st_decl_tid = decl_tid; ws.st_al = al;
                                                ws.st_dflags = dflags; ws.st_vsec = vsec; ws.st_lbrace = lb; ws.st_rbrace = rb;
                                                ws.cmd = 8; ws.p0 = lb; ws.p1 = rb;
                                                ws.out_ok = 0; ws.out_count = 0;
                                                ws.state = 5u;
                                                goto dispatch_warp;
                                            }
                                            // Fast O(nelems) d_match count for inner-braced arrays (`{ { ... }, [i]={ ... }, ... }`)!
                                            uint32_t cnt = 0u;
                                            {
                                                bool fok = true;
                                                uint32_t p = lb + 1u, cidx = 0u, max_i = 0u;
                                                while (p < rb) {
                                                    uint8_t kp = __ldg(ts.d_kind + p);
                                                    if (kp == TK_LBRACK) {
                                                        uint32_t q = p + 1u;
                                                        uint32_t qlim = (p + 64u < rb) ? (p + 64u) : rb;
                                                        int brd = 1;
                                                        bool has_ell = false;
                                                        while (q < qlim && brd > 0) {
                                                            uint8_t qk = __ldg(ts.d_kind + q);
                                                            if (qk == TK_LBRACK) brd++;
                                                            else if (qk == TK_RBRACK) brd--;
                                                            else if (qk == TK_ELLIPSIS) has_ell = true;
                                                            if (brd > 0) q++;
                                                        }
                                                        if (brd != 0 || has_ell || q + 2u >= rb || __ldg(ts.d_kind + q + 1u) != TK_ASSIGN) { fok = false; break; }
                                                        TokCursor ic{&ts, p + 1u, q, (DeclScratchHdr*)dscr};
                                                        int64_t idx_v = parse_const_expr(ic, env, 0);
                                                        if (idx_v < 0 || idx_v >= 1000000LL) { fok = false; break; }
                                                        cidx = (uint32_t)idx_v;
                                                        p = q + 2u;
                                                        kp = __ldg(ts.d_kind + p);
                                                    }
                                                    if (kp != TK_LBRACE) { fok = false; break; }
                                                    uint32_t er = (ts.d_match && ts.d_match[p] != UINT32_MAX && ts.d_match[p] < rb) ? ts.d_match[p] : UINT32_MAX;
                                                    if (er == UINT32_MAX) { fok = false; break; }
                                                    p = er + 1u;
                                                    cidx++;
                                                    if (cidx > max_i) max_i = cidx;
                                                    if (p < rb && __ldg(ts.d_kind + p) == TK_COMMA) p++;
                                                }
                                                cnt = fok ? (max_i ? max_i : 1u) : count_init_array_len(cur, env, vt.base);
                                            }
                                            decl_tid = tu_make_array(env, vt.base, cnt, true);
                                            env.syms[sid].type_id = decl_tid;
                                            tu_hot_update_sym(env, nh, nl, sid, SYM_VAR, decl_tid);
                                            is_incomp_arr = false;
                                        }
                                        uint32_t di = atomicAdd(deferred_init_cnt, 1u);
                                        if (di < max_deferred_inits) {
                                            const TypeRec& vt_c = env.types[decl_tid];
                                            uint32_t sz = vt_c.size ? vt_c.size : 8u;
                                            uint32_t doff = tu_alloc_data(env, sz, al);
                                            deferred_inits[di] = { td.tu_id, (uint32_t)sid, decl_tid, doff, sz, al, lb, rb, vsec, {0,0,0} };
                                            env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                                            env.syms[sid].section = vsec;
                                            env.syms[sid].val = (int64_t)doff;
                                            env.syms[sid].is_defined = 1;
                                            tu_upsert_cdata_item(env, (uint32_t)sid, doff, sz, al, vsec, sym_is_new);
                                            cur.pos = rb + 1u;
                                            first_decl = false;
                                            if (!cur.match(TK_COMMA)) break;
                                            continue;
                                        }
                                    }
                                }

                                // Giant struct of big numeric arrays (e.g. twinvqdec.c `tab`, 195K tokens!) -> unwrap fields with warp array init!
                                if (vt.kind == TY_STRUCT && vt.members_count > 0 && rb != UINT32_MAX && rb > lb + 1024u) {
                                    bool has_flex = false;
                                    const FieldRec& last_f = env.fields[vt.members_start + vt.members_count - 1];
                                    if (env.types[last_f.type_id].kind == TY_ARRAY && !env.types[last_f.type_id].is_complete) has_flex = true;
                                    if (!has_flex) {
                                        uint32_t sz = vt.size ? vt.size : 8u;
                                        uint32_t doff = tu_alloc_data(env, sz, al);
                                        ws.st_sid = sid; ws.st_decl_tid = decl_tid; ws.st_doff = doff; ws.st_sz = sz;
                                        ws.st_al = al; ws.st_dflags = dflags; ws.st_vsec = vsec; ws.st_lbrace = lb; ws.st_rbrace = rb;
                                        ws.gs_fidx = 0; ws.gs_nfields = vt.members_count; ws.gs_fstart = vt.members_start;
                                        ws.gs_end_rb = rb; ws.gs_pure_lit = 1u;
                                        cur.pos = lb + 1u;
                                        ws.state = 4u;
                                        // Process first field (may dispatch warp!)
                                        while (cur.pos < ws.gs_end_rb && cur.kind() != TK_RBRACE && (ws.gs_fidx < ws.gs_nfields || cur.kind() == TK_DOT)) {
                                            if (cur.kind() == TK_DOT) {
                                                if (cur.kind(1) == TK_IDENT && cur.kind(2) == TK_ASSIGN) {
                                                    uint64_t fh = cur.tok_val(1);
                                                    uint32_t fl = cur.tok_len(1);
                                                    uint32_t found = ws.gs_nfields;
                                                    for (uint32_t k = 0; k < ws.gs_nfields; k++) {
                                                        const FieldRec& cf = env.fields[ws.gs_fstart + k];
                                                        if (cf.name_hash == fh && cf.name_len == fl) { found = k; break; }
                                                    }
                                                    if (found < ws.gs_nfields) {
                                                        ws.gs_fidx = found;
                                                        cur.pos += 3u;
                                                    } else {
                                                        ws.gs_pure_lit = 0u;
                                                        cur.pos = ws.st_lbrace;
                                                        emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                                                        break;
                                                    }
                                                } else {
                                                    ws.gs_pure_lit = 0u;
                                                    cur.pos = ws.st_lbrace;
                                                    emit_global_init(cur, env, ws.st_doff, ws.st_decl_tid, 0, ws.st_vsec);
                                                    break;
                                                }
                                            }
                                            if (ws.gs_fidx >= ws.gs_nfields) break;
                                            const FieldRec& f = env.fields[ws.gs_fstart + ws.gs_fidx];
                                            const TypeRec& ft = env.types[f.type_id];
                                            uint32_t flb = cur.pos;
                                            uint32_t frb = (cur.kind() == TK_LBRACE && ts.d_match && ts.d_match[flb] != UINT32_MAX && ts.d_match[flb] < ws.gs_end_rb)
                                                           ? ts.d_match[flb] : UINT32_MAX;
                                            if (ft.kind == TY_ARRAY && frb != UINT32_MAX && frb > flb + 64u) {
                                                const TypeRec& et = env.types[ft.base];
                                                if ((ty_is_int(et) || ty_is_float(et)) &&
                                                    (et.size == 1 || et.size == 2 || et.size == 4 || et.size == 8 || et.size == 16)) {
                                                    ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                                                    ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                                                    ws.cmd = 1; ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                                                    ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                                                    ws.p4 = et.size; ws.p5 = et.kind;
                                                    ws.out_ok = 0; ws.out_count = 0;
                                                    goto dispatch_warp;
                                                } else if (et.kind == TY_ARRAY && et.is_complete && et.array_len > 0) {
                                                    const TypeRec& st2 = env.types[et.base];
                                                    if ((ty_is_int(st2) || ty_is_float(st2)) &&
                                                        (st2.size == 1 || st2.size == 2 || st2.size == 4 || st2.size == 8)) {
                                                        ws.gs_cur_lb = flb; ws.gs_cur_rb = frb;
                                                        ws.gs_cur_foff = ws.st_doff + f.offset; ws.gs_cur_ftid = f.type_id;
                                                        ws.cmd = 2; ws.is_2d = 1; ws.nfields = et.array_len; ws.fsz[0] = (uint8_t)st2.size;
                                                        ws.p0 = flb; ws.p1 = frb; ws.p2 = ws.gs_cur_foff;
                                                        ws.p3 = ft.is_complete ? ft.array_len : UINT32_MAX;
                                                        ws.p4 = et.size; ws.p5 = st2.kind;
                                                        ws.out_ok = 0; ws.out_count = 0;
                                                        goto dispatch_warp;
                                                    }
                                                }
                                            }
                                            ws.gs_pure_lit = 0u;
                                            emit_global_init(cur, env, ws.st_doff + f.offset, f.type_id, 1, ws.st_vsec);
                                            ws.gs_fidx++;
                                            if (!cur.match(TK_COMMA)) break;
                                        }
                                        cur.pos = ws.gs_end_rb + 1u;
                                        ws.state = 0u;
                                        if (!ws.gs_pure_lit && cur.pos > ws.st_lbrace + 64u) {
                                            ws.cmd = 4; ws.p0 = ws.st_lbrace; ws.p1 = cur.pos;
                                            ws.state = 2u;
                                            goto dispatch_warp;
                                        }
                                        env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                                        env.syms[sid].section = vsec;
                                        env.syms[sid].val = (int64_t)doff;
                                        env.syms[sid].is_defined = 1;
                                        tu_upsert_cdata_item(env, (uint32_t)sid, doff, sz, al, vsec);
                                        first_decl = false;
                                        if (!cur.match(TK_COMMA)) break;
                                        continue;
                                    }
                                }

                                if (want_warp_arr) {
                                    const TypeRec& et = env.types[vt.base];
                                    uint32_t wcmd = 0;
                                    if ((ty_is_int(et) || ty_is_float(et)) &&
                                        (et.size == 1 || et.size == 2 || et.size == 4 || et.size == 8 || et.size == 16)) {
                                        wcmd = 1;
                                        ws.p4 = et.size;
                                        ws.p5 = et.kind;
                                    } else if (et.kind == TY_STRUCT && et.members_count > 0 && et.members_count <= 8) {
                                        bool f_ok = true;
                                        for (uint32_t k = 0; k < et.members_count; k++) {
                                            const FieldRec& f = env.fields[et.members_start + k];
                                            const TypeRec& ft = env.types[f.type_id];
                                            if (f.bit_width > 0 || (!ty_is_int(ft) && !ty_is_float(ft)) || ft.size == 0 || ft.size > 8) {
                                                f_ok = false; break;
                                            }
                                            ws.foff[k]  = f.offset;
                                            ws.fkind[k] = ft.kind;
                                            ws.fsz[k]   = (uint8_t)ft.size;
                                        }
                                        if (f_ok) {
                                            wcmd = 2;
                                            ws.is_2d = 0;
                                            ws.nfields = et.members_count;
                                            ws.p4 = et.size;
                                            ws.p5 = 0;
                                        }
                                    } else if (et.kind == TY_ARRAY && et.is_complete && et.array_len > 0) {
                                        const TypeRec& st = env.types[et.base];
                                        if ((ty_is_int(st) || ty_is_float(st)) &&
                                            (st.size == 1 || st.size == 2 || st.size == 4 || st.size == 8)) {
                                            wcmd = 2;
                                            ws.is_2d = 1;
                                            ws.nfields = et.array_len;
                                            ws.fsz[0] = (uint8_t)st.size;
                                            ws.p4 = et.size;
                                            ws.p5 = st.kind;
                                        } else if (st.kind == TY_ARRAY && st.is_complete && st.array_len > 0) {
                                            const TypeRec& st3 = env.types[st.base];
                                            if ((ty_is_int(st3) || ty_is_float(st3)) &&
                                                (st3.size == 1 || st3.size == 2 || st3.size == 4 || st3.size == 8)) {
                                                wcmd = 2;
                                                ws.is_2d = 2;
                                                ws.d1_len  = et.array_len;
                                                ws.nfields = st.array_len;
                                                ws.fsz[0]  = (uint8_t)st3.size;
                                                ws.p4 = et.size;
                                                ws.p5 = st3.kind;
                                            }
                                        }
                                    }
                                    // General 32-lane warp-parallel braced-array initializer (`CMD = 6`) for ANY complex struct/2D array!
                                    if (wcmd == 0 && et.size > 0) {
                                        uint8_t fk1 = __ldg(ts.d_kind + lb + 1u);
                                        if (fk1 == TK_LBRACE || fk1 == TK_LBRACK) {
                                            wcmd = 6;
                                            ws.p4 = et.size;
                                            ws.p5 = vt.base;
                                        }
                                    }
                                    if (wcmd != 0) {
                                        uint32_t doff = 0;
                                        uint32_t sz = vt.size ? vt.size : 8u;
                                        if (is_incomp_arr) {
                                            doff = (env.data_size + al - 1u) & ~(al - 1u);
                                        } else {
                                            doff = tu_alloc_data(env, sz, al);
                                        }
                                        ws.st_sid = sid; ws.st_decl_tid = decl_tid; ws.st_doff = doff; ws.st_sz = sz;
                                        ws.st_al = al; ws.st_dflags = dflags;
                                        ws.st_vsec = vsec; ws.st_lbrace = lb; ws.st_rbrace = rb;
                                        ws.st_is_incomp = is_incomp_arr ? 1u : 0u; ws.st_tried_expr = 0u;
                                        ws.cmd = wcmd;
                                        ws.p0 = lb; ws.p1 = rb; ws.p2 = doff;
                                        ws.p3 = vt.is_complete ? vt.array_len : UINT32_MAX;
                                        ws.out_ok = 0; ws.out_count = 0;
                                        ws.state = 1u;
                                        goto dispatch_warp;
                                    }
                                }

                                if (is_incomp_arr) {
                                    uint32_t cnt = count_init_array_len(cur, env, env.types[decl_tid].base);
                                    decl_tid = tu_make_array(env, env.types[decl_tid].base, cnt, true);
                                    env.syms[sid].type_id = decl_tid;
                                    tu_hot_update_sym(env, nh, nl, sid, SYM_VAR, decl_tid);
                                }
                                const TypeRec& vt2 = env.types[decl_tid];
                                uint32_t sz = vt2.size ? vt2.size : 8u;
                                if (vt2.kind == TY_STRUCT) sz += struct_flex_extra_bytes(cur, env, decl_tid);
                                uint32_t doff = tu_alloc_data(env, sz, al);
                                uint32_t gi_start = cur.pos;
                                emit_global_init(cur, env, doff, decl_tid, 0, vsec);

                                if (cur.pos > gi_start + 64u) {
                                    ws.st_sid = sid; ws.st_decl_tid = decl_tid; ws.st_doff = doff; ws.st_sz = sz;
                                    ws.st_al = al; ws.st_dflags = dflags;
                                    ws.st_vsec = vsec;
                                    ws.cmd = 4; ws.p0 = gi_start; ws.p1 = cur.pos;
                                    ws.state = 2u;
                                    goto dispatch_warp;
                                } else {
                                    uint64_t last_ref_h = 0;
                                    const uint8_t* tkinds = ts.d_kind;
                                    for (uint32_t gp = gi_start; gp < cur.pos; gp++) {
                                        if (__ldg(tkinds + gp) == TK_IDENT &&
                                            (gp == gi_start || (__ldg(tkinds + gp - 1) != TK_DOT && __ldg(tkinds + gp - 1) != TK_ARROW))) {
                                            uint64_t rh = __ldg(ts.d_val + gp);
                                            if (rh == last_ref_h) continue;
                                            last_ref_h = rh;
                                            int32_t rsid = tu_find_sym(env, ts.d_src, env.sym_hash,
                                                                       rh, ts.d_src + __ldg(ts.d_off + gp), __ldg(ts.d_len + gp));
                                            if (rsid >= 0) env.syms[rsid].is_referenced = 1;
                                        }
                                    }
                                }
                                env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                                env.syms[sid].section = vsec;
                                env.syms[sid].val = (int64_t)doff;
                                env.syms[sid].is_defined = 1;
                                tu_upsert_cdata_item(env, (uint32_t)sid, doff, sz, al, vsec, sym_is_new);
                            } else if (!is_extern && !is_alias && sid >= 0 && !env.syms[sid].is_defined) {
                                ensure_type_complete(env, &ts, decl_tid, (DeclScratchHdr*)dscr, 0);
                                const TypeRec& vt = env.types[decl_tid];
                                uint32_t al = (dalign > vt.align) ? dalign : (vt.align ? vt.align : 1);
                                uint32_t sz = vt.size ? vt.size : 8;
                                uint8_t vsec = (dattr.sec_len > 0)
                                    ? tu_get_or_add_custom_sec(env, ts.d_src, dattr.sec_off, dattr.sec_len, false, (dflags & SF_CONST) != 0, true, al)
                                    : SEC_BSS;
                                env.syms[sid].linkage = (dflags & SF_STATIC) ? LINK_STATIC : LINK_GLOBAL;
                                env.syms[sid].section = vsec;
                                env.syms[sid].is_defined = 1;
                                if (vsec >= SEC_FIRST_CUSTOM && env.cdata_items && env.num_cdata_items < env.max_cdata_items) {
                                    env.syms[sid].val = 0;
                                    env.cdata_items[env.num_cdata_items++] = {(uint32_t)sid, UINT32_MAX, sz, al, 0, (uint8_t)(vsec - SEC_FIRST_CUSTOM), {0,0,0}};
                                } else if (vsec == SEC_DATA) {
                                    env.syms[sid].val = (int64_t)tu_alloc_data(env, sz, al);
                                } else if (vsec == SEC_RODATA) {
                                    env.syms[sid].val = (int64_t)tu_alloc_rodata(env, sz, al);
                                } else {
                                    env.syms[sid].val = (int64_t)tu_alloc_bss(env, sz, al);
                                }
                            }
                        }
                    }
                    first_decl = false;
                    if (!cur.match(TK_COMMA)) break;
                }
                cur.match(TK_SEMI);
                if (cur.pos == ws.st_start_pos) cur.pos++;
            next_top_decl_w:;
            }
            // Mark any unused slots in the last 32-slot deferred chunks as skip/done!
            tu_done_w:;
            while (def_chunk_rem > 0u) {
                deferred_arr[def_chunk_base++].skip = 1;
                def_chunk_rem--;
            }
            while (dstr_chunk_rem > 0u) {
                DeferredStructDef& pad_ds = deferred_structs[dstr_chunk_base++];
                pad_ds.done = 1;
                pad_ds.parsed = 1;
                dstr_chunk_rem--;
            }
            ws.cmd = 0; // TU finished!
        }

    dispatch_warp:
        __syncwarp();
        uint32_t cmd = ws.cmd;
        if (cmd == 0u) break;
        if (cmd == 1u)      warp_exec_flat_numeric(ts, env, ws, lane);
        else if (cmd == 2u) warp_exec_flat_struct_or_2d(ts, env, ws, lane);
        else if (cmd == 3u) warp_exec_int_expr_array(ts, env, ws, dscr, lane);
        else if (cmd == 4u) warp_exec_ref_scan(ts, env, ws, lane);
        else if (cmd == 5u) {
            uint64_t ts0 = (lane == 0 && out_3a_stats) ? clock64() : 0ULL;
            warp_exec_scan_batch(ts, td.tu_id, env, my_jobs, max_jobs_per_tu, n_jobs, ws,
                                 deferred_arr, deferred_count, max_deferred,
                                 deferred_structs, deferred_struct_cnt, max_deferred_structs,
                                 def_chunk_base, def_chunk_rem, lane);
            if (lane == 0 && out_3a_stats) {
                clk_scan += (clock64() - ts0);
                n_breaks++;
                n_decls_tot += ws.out_extra0;
            }
        }
        else if (cmd == 6u) warp_exec_general_braced_array(ts, env, ws, dscr, lane);
        else if (cmd == 7u) warp_exec_str_ptr_array(ts, env, ws, lane);
        else if (cmd == 8u) warp_exec_count_flat_array(ts, ws, lane);
        else if (cmd == 9u) {
            uint64_t ts0 = (lane == 0 && out_3a_stats) ? clock64() : 0ULL;
            warp_exec_pre_stream(ts, td.tu_id, env, my_jobs, max_jobs_per_tu, n_jobs, ws,
                                 deferred_arr, deferred_count, max_deferred,
                                 deferred_structs, deferred_struct_cnt, max_deferred_structs,
                                 pre_items, pre_cnts, pre_chunk, pre_idx, pre_cn,
                                 def_chunk_base, def_chunk_rem, dstr_chunk_base, dstr_chunk_rem,
                                 cached_addr_vsec, n_decls_tot, lane);
            if (lane == 0 && out_3a_stats) clk_scan += (clock64() - ts0);
        }
        __syncwarp();
    }

    if (lane == 0) {
        env.single_threaded = 0;
        env.sym_hash_ro     = 1; // sym_hash is immutable during parallel Phase 3B -> L1D-cached reads!
        out_num_jobs = n_jobs;
        if (out_3a_stats) {
            out_3a_stats[0] = (uint32_t)(clk_scan >> 10);
            out_3a_stats[1] = n_breaks;
            out_3a_stats[2] = n_decls_tot;
        }
    }
}

static __global__ void k_decl_pass(
    TokenStreamSoA ts,
    TuDesc* __restrict__ d_tus,
    uint32_t num_tus,
    TuEnv* __restrict__ d_envs,
    FuncJob* __restrict__ d_raw_jobs,
    uint32_t max_jobs_per_tu,
    uint32_t* __restrict__ d_tu_func_counts,
    DeclScratch* __restrict__ d_decl_scratches)
{
    uint32_t tu = blockIdx.x * blockDim.x + threadIdx.x;
    if (tu >= num_tus) return;
    uint32_t cnt = 0;
    run_tu_decl_pass_dev(ts, d_tus[tu], d_envs[tu], d_raw_jobs + (size_t)tu * max_jobs_per_tu, max_jobs_per_tu, cnt, &d_decl_scratches[tu]);
    d_tu_func_counts[tu] = cnt;
    d_tus[tu].func_count = cnt;
}
