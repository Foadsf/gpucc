#pragma once
// GPUCC_PART: 1 compiles only the kernels of a unit, 2 only the rest, so that two compilers can share the work. gpucc
// compiles its own kernels this way, see scripts/self.sh.
#if !defined(GPUCC_PART)
#define GPUCC_PART 0
#endif
#include <cuda_runtime.h>
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CUDA_CHECK(call) do { \
    cudaError_t _err = (call); \
    if (_err != cudaSuccess) { \
        fprintf(stderr, "[CUDA ERROR] %s:%d: %s (%d)\n", __FILE__, __LINE__, cudaGetErrorString(_err), (int)_err); \
        exit(1); \
    } \
} while (0)

constexpr size_t GPU_STACK = 49152;   // bytes for each thread

struct GpuDevInfo {
    int    sm_count;
    int    cc_major;
    int    cc_minor;
    size_t vram_bytes;
};

inline const GpuDevInfo& gpu_dev_info() {
    static GpuDevInfo info = []() {
        int dev = 0;
        cudaGetDevice(&dev);
        cudaDeviceProp p{};
        cudaGetDeviceProperties(&p, dev);
        return GpuDevInfo{
            p.multiProcessorCount > 0 ? p.multiProcessorCount : 40,
            p.major,
            p.minor,
            p.totalGlobalMem
        };
    }();
    return info;
}

template <typename KernelT>
inline void gpu_prefer_max_l1(KernelT kernel) {
    if (gpu_dev_info().cc_major >= 7) {
        cudaFuncSetAttribute((const void*)kernel,
            cudaFuncAttributePreferredSharedMemoryCarveout,
            cudaSharedmemCarveoutMaxL1);
    }
}

#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ < 700
// These bounds are tuned for new cards. Here the functions that a kernel calls may need more registers than they leave.
#undef __launch_bounds__
#define __launch_bounds__(...)
// Reads through the texture cache, which does not see what the running kernel has written. gpucc uses it for such data too.
template <typename T> __device__ __forceinline__ T gpu_load(const T* p) { return *p; }
#define __ldg gpu_load
// In a function that calls itself, ptxas for sm_35 takes it for granted that all threads of a warp do the same. It lets one
// of them add for all, and the others read the result before it is there: several get the same number. It is right in a
// function that does not call itself. See scripts/kepler.py, and tests/kepler.cu for the proof.
template <typename T> struct GpuSame { using type = T; };
template <typename T> __device__ __noinline__ T gpu_atomic_add(T* p, typename GpuSame<T>::type v) { return atomicAdd(p, v); }
template <typename T> __device__ __noinline__ T gpu_atomic_sub(T* p, typename GpuSame<T>::type v) { return atomicSub(p, v); }
#define atomicAdd gpu_atomic_add
#define atomicSub gpu_atomic_sub
#endif

// Lets other threads of the card work. Cards before Volta (sm_70) have no instruction for it.
static __device__ __forceinline__ void gpu_pause(uint32_t ns) {
#if defined(__CUDA_ARCH__) && __CUDA_ARCH__ < 700
    for (const uint32_t start = (uint32_t)clock(); (uint32_t)clock() - start < ns;) {}
#else
    __nanosleep(ns);
#endif
}

// ============================================================
// Architecture Selection
// ============================================================
enum GpuArchMode : int {
    ARCH_A_TU_THREAD    = 0, // 1 TU per CUDA thread (naive SIMT baseline)
    ARCH_B_TU_WARP      = 1, // 1 TU per CUDA warp (warp-cooperative lex + sym)
    ARCH_C_FUNC_DIRECT  = 2, // Data-Parallel DFA Lexer + Structural Index + Length-Sorted 1-Thread-per-Func Direct Codegen
    ARCH_D_IR_PIPELINE  = 3, // Data-Parallel Frontend + Multi-Kernel IR (Parse->3AC IR, GPU Opt+RegAlloc, Parallel x86 Lower, Parallel ELF)
};

// Codegen / ABI compile flags (passed via CLI -> TuEnv::compile_flags)
enum CompileFlags : uint32_t {
    CF_NONE          = 0,
    CF_KERNEL_MODEL  = 1u << 0, // -mcmodel=kernel / -fno-PIE: direct RIP-rel PC32 (no GOTPCREL)
    CF_NO_SSE        = 1u << 1, // -mno-sse / -mno-sse2: never save XMM regs in variadic prologues!
    CF_UNSIGNED_CHAR = 1u << 2, // -funsigned-char: plain `char` is unsigned
    CF_OPENCL        = 1u << 3, // OpenCL C: vectors and address spaces
    CF_CXX           = 1u << 4, // C++, translated to C before the lexer
    CF_NO_EXCEPTIONS = 1u << 5, // -fno-exceptions
    CF_SYCL          = 1u << 6, // the C text of a SYCL kernel, whose pointers do not say their address space
    CF_AARCH64       = 1u << 7, // --target=aarch64-linux: code and calling convention of 64-bit ARM, see gpu_a64_enc.cuh
};

// ============================================================
// Device utility functions
// ============================================================
__host__ __device__ __forceinline__ uint64_t fnv1a_hash(const char* s, uint32_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (uint32_t i = 0; i < len; i++) {
        h ^= (uint8_t)s[i];
        h *= 1099511628211ULL;
    }
    return h ? h : 1ULL;
}

__host__ __device__ __forceinline__ bool dev_streq(const char* a, uint32_t alen, const char* b, uint32_t blen) {
    if (alen != blen) return false;
    for (uint32_t i = 0; i < alen; i++) {
        if (a[i] != b[i]) return false;
    }
    return true;
}

__host__ __device__ __forceinline__ bool dev_streq_cstr(const char* a, uint32_t alen, const char* cstr) {
    uint32_t i = 0;
    for (; i < alen; i++) {
        if (cstr[i] == '\0' || a[i] != cstr[i]) return false;
    }
    return cstr[i] == '\0';
}

__host__ __device__ __forceinline__ uint32_t dev_strlen(const char* s) {
    uint32_t n = 0;
    while (s[n]) n++;
    return n;
}

__host__ __device__ __forceinline__ bool is_ident_start_ch(unsigned char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '$';
}

__host__ __device__ __forceinline__ bool is_ident_cont_ch(unsigned char c) {
    return is_ident_start_ch(c) || (c >= '0' && c <= '9');
}

__host__ __device__ __forceinline__ bool is_digit_ch(unsigned char c) {
    return (c >= '0' && c <= '9');
}

__host__ __device__ __forceinline__ bool is_xdigit_ch(unsigned char c) {
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

__host__ __device__ __forceinline__ bool is_space_ch(unsigned char c) {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '\f' || c == '\v';
}

__host__ __device__ __forceinline__ int decode_escape_char(const char* s, uint32_t& i, uint32_t end) {
    if (i >= end) return 0;
    char c = s[i++];
    switch (c) {
        case 'a': return '\a';
        case 'b': return '\b';
        case 'f': return '\f';
        case 'n': return '\n';
        case 'r': return '\r';
        case 't': return '\t';
        case 'v': return '\v';
        case '\\': return '\\';
        case '\'': return '\'';
        case '"': return '"';
        case '?': return '?';
        case 'e': return 27;
        case 'x': {
            int val = 0;
            while (i < end && is_xdigit_ch((unsigned char)s[i])) {
                char d = s[i++];
                int v = (d >= '0' && d <= '9') ? (d - '0') :
                        (d >= 'a' && d <= 'f') ? (d - 'a' + 10) : (d - 'A' + 10);
                val = (val << 4) | v;
            }
            return val;
        }
        default:
            if (c >= '0' && c <= '7') {
                int val = c - '0';
                for (int k = 0; k < 2 && i < end && s[i] >= '0' && s[i] <= '7'; k++) {
                    val = (val << 3) | (s[i++] - '0');
                }
                return val;
            }
            return (unsigned char)c;
    }
}

// What stands before the quote of a string or character constant. Number tokens use the same bits for something else.
enum TextFlags : uint16_t { TF_U8 = 1 << 0, TF_CHAR16 = 1 << 1, TF_CHAR32 = 1 << 2, TF_WIDE = 1 << 5 };  // u8 u U L

// Length of the prefix at s[i], which stands directly before a quote; `fl` says which one. 0 if there is none.
__host__ __device__ __forceinline__ uint32_t text_prefix(const char* s, uint32_t i, uint32_t end, uint16_t& fl) {
    fl = 0;
    const char c = s[i];
    if (c != 'L' && c != 'u' && c != 'U') return 0;
    const uint32_t n = c == 'u' && i + 1 < end && s[i + 1] == '8' ? 2u : 1u;
    if (i + n >= end || (s[i + n] != '"' && s[i + n] != '\'')) return 0;
    fl = c == 'L' ? TF_WIDE : c == 'U' ? TF_CHAR32 : n == 2u ? TF_U8 : TF_CHAR16;
    return n;
}
__host__ __device__ __forceinline__ uint32_t text_prefix_len(uint16_t fl) { return fl & TF_U8 ? 2u : fl & (TF_CHAR16 | TF_CHAR32 | TF_WIDE) ? 1u : 0u; }
__host__ __device__ __forceinline__ uint32_t text_unit(uint16_t fl) { return fl & (TF_WIDE | TF_CHAR32) ? 4u : fl & TF_CHAR16 ? 2u : 1u; }

// Reads what stands between the quotes as the units it is stored in: bytes (UTF-8), 2 bytes (UTF-16) or 4 bytes (UTF-32).
struct TextReader {
    const char* s;
    uint32_t i, end;   // rest of the text
    uint32_t unit;
    uint32_t more[3];  // units of the last character that `next` has not given out, the last one first
    uint32_t n_more;
    bool     raw;      // no escapes

    __host__ __device__ __forceinline__ void open(const char* text, uint32_t from, uint32_t to, uint32_t unit_, bool raw_ = false) { s = text; i = from; end = to; unit = unit_; raw = raw_; n_more = 0; }

    __host__ __device__ __forceinline__ bool next(uint32_t& u) {
        if (n_more) { u = more[--n_more]; return true; }
        if (i >= end) return false;
        const unsigned char c = (unsigned char)s[i];
        if (c == '\\' && !raw) {
            const char e = i + 1 < end ? s[i + 1] : '\0';
            if (e != 'u' && e != 'U') {
                i++;
                u = (uint32_t)decode_escape_char(s, i, end);
                if (unit < 4u) u &= unit == 1u ? 0xFFu : 0xFFFFu;
                return true;
            }
        } else if (unit == 1u || c < 0x80u) { i++; u = c; return true; }
        u = character();
        return true;
    }

    // A universal character name, or a character of the source text that is longer than a byte
    __host__ __device__ __noinline__ uint32_t character() {
        uint32_t c = (unsigned char)s[i++];
        if (c == '\\') {
            uint32_t left = s[i++] == 'u' ? 4u : 8u;
            for (c = 0; left && i < end && is_xdigit_ch((unsigned char)s[i]); left--, i++)
                c = c << 4 | (uint32_t)(s[i] <= '9' ? s[i] - '0' : (s[i] | 32) - 'a' + 10);
        } else if (c >= 0xC2u && c < 0xF5u) {
            const uint32_t n = c >= 0xF0u ? 3u : c >= 0xE0u ? 2u : 1u;
            uint32_t v = c & (0x3Fu >> n), k = 0;
            while (k < n && i + k < end && ((unsigned char)s[i + k] & 0xC0u) == 0x80u) v = v << 6 | ((unsigned char)s[i + k++] & 0x3Fu);
            if (k == n) { c = v; i += n; }  // otherwise it is no UTF-8: the byte itself
        }
        if (unit == 2u && c > 0xFFFFu) { more[n_more++] = 0xDC00u | ((c - 0x10000u) & 0x3FFu); return 0xD800u | ((c - 0x10000u) >> 10 & 0x3FFu); }
        if (unit != 1u || c < 0x80u) return c;
        const uint32_t n = c > 0xFFFFu ? 3u : c > 0x7FFu ? 2u : 1u;
        for (uint32_t k = 0; k < n; k++) more[n_more++] = 0x80u | (c >> (6u * k) & 0x3Fu);
        return ((0xFF00u >> (n + 1u)) & 0xFFu) | c >> (6u * n);
    }
};

// What the processor or -funsigned-char says about types
enum CharRules : uint8_t { CHAR_UNSIGNED = 1, WCHAR_UNSIGNED = 2 };
__host__ __device__ __forceinline__ uint8_t char_rules(uint32_t compile_flags) {
    return (uint8_t)((compile_flags & CF_UNSIGNED_CHAR ? CHAR_UNSIGNED : 0) | (compile_flags & CF_AARCH64 ? WCHAR_UNSIGNED : 0));
}

// Value of the character constant at s[p], prefix and quotes included; p goes behind it. C computes with it as an int, or
// as an unsigned int after U, and after L if that is what wchar_t is: then `fl` says TF_CHAR32.
__host__ __device__ __noinline__ inline int64_t read_character(const char* s, uint32_t& p, uint32_t end, uint16_t& fl, uint8_t rules = 0) {
    p += text_prefix(s, p, end, fl) + 1u;
    uint32_t close = p;
    while (close < end && s[close] != '\'' && s[close] != '\n') close += s[close] == '\\' && close + 1 < end ? 2u : 1u;
    if (close > end) close = end;
    TextReader r;
    r.open(s, p, close, text_unit(fl));
    p = close < end && s[close] == '\'' ? close + 1u : close;
    uint32_t v = 0, u = 0, n = 0;
    while (r.next(u)) { v = r.unit == 1u ? v << 8 | u : n ? v : u; n++; }
    if (r.unit == 1u && n == 1u) return rules & CHAR_UNSIGNED ? (int64_t)v : (int64_t)(int8_t)v;
    if ((fl & TF_WIDE) && (rules & WCHAR_UNSIGNED)) fl = TF_CHAR32;
    return fl & TF_CHAR32 ? (int64_t)v : (int64_t)(int32_t)v;
}

// ============================================================
// Token Kinds (C99 + essential glibc/GNU compatibility tokens)
// ============================================================
enum TokKind : uint8_t {
    TK_EOF = 0,
    TK_IDENT,
    TK_INT,
    TK_FLOAT,
    TK_STR,
    TK_CHAR,

    // C99 Keywords
    TK_AUTO,
    TK_BOOL,        // _Bool
    TK_BREAK,
    TK_CASE,
    TK_CHAR_KW,
    TK_COMPLEX,     // _Complex
    TK_CONST,
    TK_CONTINUE,
    TK_DEFAULT,
    TK_DO,
    TK_DOUBLE,
    TK_ELSE,
    TK_ENUM,
    TK_EXTERN,
    TK_FLOAT_KW,
    TK_FOR,
    TK_GOTO,
    TK_IF,
    TK_INLINE,
    TK_INT_KW,
    TK_LONG,
    TK_REGISTER,
    TK_RESTRICT,
    TK_RETURN,
    TK_SHORT,
    TK_SIGNED,
    TK_SIZEOF,
    TK_STATIC,
    TK_STRUCT,
    TK_SWITCH,
    TK_TYPEDEF,
    TK_UNION,
    TK_UNSIGNED,
    TK_VOID,
    TK_VOLATILE,
    TK_WHILE,

    // Essential GNU / C11 / glibc keywords
    TK_ATTRIBUTE,      // __attribute__
    TK_EXTENSION,      // __extension__
    TK_ASM,            // __asm__ / __asm / asm
    TK_TYPEOF,         // __typeof__ / typeof
    TK_ALIGNOF,        // __alignof__ / _Alignof
    TK_ALIGNAS,        // _Alignas
    TK_STATIC_ASSERT,  // _Static_assert
    TK_NORETURN,       // _Noreturn
    TK_THREAD,         // __thread / _Thread_local
    TK_BUILTIN_VA_LIST,
    TK_BUILTIN_VA_START,
    TK_BUILTIN_VA_ARG,
    TK_BUILTIN_VA_END,
    TK_BUILTIN_VA_COPY,
    TK_BUILTIN_OFFSETOF,
    TK_BUILTIN_EXPECT,
    TK_BUILTIN_CONSTANT_P,
    TK_BUILTIN_UNREACHABLE,
    TK_BUILTIN_BSWAP16,
    TK_BUILTIN_BSWAP32,
    TK_BUILTIN_BSWAP64,
    TK_BUILTIN_CLZ,
    TK_BUILTIN_CLZLL,
    TK_BUILTIN_CTZ,
    TK_BUILTIN_CTZLL,
    TK_BUILTIN_POPCOUNT,
    TK_BUILTIN_POPCOUNTLL,
    TK_BUILTIN_INF,
    TK_BUILTIN_NAN,
    TK_BUILTIN_COMPLEX,     // __builtin_complex
    TK_GENERIC,             // _Generic
    TK_AUTO_TYPE,           // __auto_type
    TK_BUILTIN_CHOOSE_EXPR, // __builtin_choose_expr
    TK_BUILTIN_TYPES_COMPAT,// __builtin_types_compatible_p
    TK_BUILTIN_TRAP,        // __builtin_trap
    TK_PARALLEL,            // __gpucc_parallel and __gpucc_task, see gen_outlined
    TK_ATOMIC_OP,           // __gpucc_atomic, see gen_atomic_op
    TK_BUILTIN_PREFETCH,    // __builtin_prefetch
    TK_BUILTIN_EXTRACT_RET, // __builtin_extract_return_addr
    TK_BUILTIN_FFS,         // __builtin_ffs
    TK_BUILTIN_FFSLL,       // __builtin_ffsl / __builtin_ffsll
    TK_BUILTIN_OBJ_SIZE,    // __builtin_object_size / __builtin_dynamic_object_size
    TK_BUILTIN_RET_ADDR,    // __builtin_return_address
    TK_BUILTIN_FRAME_ADDR,  // __builtin_frame_address
    TK_BUILTIN_MEMCPY,      // __builtin_memcpy
    TK_BUILTIN_MEMSET,      // __builtin_memset
    TK_BUILTIN_MEMMOVE,     // __builtin_memmove
    TK_BUILTIN_MEMCMP,      // __builtin_memcmp
    TK_BUILTIN_STRLEN,      // __builtin_strlen
    TK_BUILTIN_ADD_OVF,     // __builtin_add_overflow
    TK_BUILTIN_SUB_OVF,     // __builtin_sub_overflow
    TK_BUILTIN_MUL_OVF,     // __builtin_mul_overflow
    TK_BUILTIN_ALLOCA,      // __builtin_alloca / __builtin_alloca_uninitialized
    TK_INT128,         // __int128
    TK_FLOAT32,        // _Float32
    TK_FLOAT64,        // _Float64
    TK_FLOAT32X,       // _Float32x
    TK_FLOAT64X,       // _Float64x
    TK_REAL,           // __real__, one of the prefix operators
    TK_IMAG,           // __imag__

    // Punctuators & Operators
    TK_LPAREN,      // (
    TK_RPAREN,      // )
    TK_LBRACK,      // [
    TK_RBRACK,      // ]
    TK_LBRACE,      // {
    TK_RBRACE,      // }
    TK_DOT,         // .
    TK_ARROW,       // ->
    TK_INC,         // ++
    TK_DEC,         // --
    TK_AMP,         // &
    TK_STAR,        // *
    TK_PLUS,        // +
    TK_MINUS,       // -
    TK_TILDE,       // ~
    TK_BANG,        // !
    TK_SLASH,       // /
    TK_PERCENT,     // %
    TK_SHL,         // <<
    TK_SHR,         // >>
    TK_LT,          // <
    TK_GT,          // >
    TK_LE,          // <=
    TK_GE,          // >=
    TK_EQ,          // ==
    TK_NE,          // !=
    TK_CARET,       // ^
    TK_PIPE,        // |
    TK_LAND,        // &&
    TK_LOR,         // ||
    TK_QUEST,       // ?
    TK_COLON,       // :
    TK_SEMI,        // ;
    TK_ELLIPSIS,    // ...
    TK_ASSIGN,      // =
    TK_MUL_ASSIGN,  // *=
    TK_DIV_ASSIGN,  // /=
    TK_MOD_ASSIGN,  // %=
    TK_ADD_ASSIGN,  // +=
    TK_SUB_ASSIGN,  // -=
    TK_SHL_ASSIGN,  // <<=
    TK_SHR_ASSIGN,  // >>=
    TK_AND_ASSIGN,  // &=
    TK_XOR_ASSIGN,  // ^=
    TK_OR_ASSIGN,   // |=
    TK_COMMA,       // ,
    TK_HASH,        // #
    TK_HASHHASH,    // ##

    TK_COUNT
};

// Flags of number tokens; those of strings and characters are TextFlags.
enum TokFlags : uint16_t {
    TF_NONE     = 0,
    TF_UNSIGNED = 1 << 0,
    TF_LONG     = 1 << 1,
    TF_LLONG    = 1 << 2,
    TF_FLOAT32  = 1 << 3,
    TF_LDOUBLE  = 1 << 4,
    TF_IMAG     = 1 << 5,   // 2.0i
    TF_HEX      = 1 << 6,
};

// ============================================================
// GPU-Resident Virtual File System (VFS)
// ============================================================
struct VfsFileEntry {
    uint32_t path_off;      // offset in vfs_paths
    uint32_t path_len;
    uint32_t dir_off;       // parent directory offset in vfs_paths
    uint32_t dir_len;
    uint32_t data_off;      // offset in vfs_data (NUL-terminated)
    uint32_t data_len;
    uint64_t path_hash;     // hash of canonical path
    int32_t  include_dir_id;// which -I index it came from (-1 if local)
    uint64_t guard_hash;    // 0 if no simple #ifndef GUARD, else FNV-1a of GUARD macro
    uint32_t guard_off;     // offset in vfs_paths
    uint32_t guard_len;
};

struct VfsLookupSlot {
    uint64_t key_hash;      // hash of lookup key (full path or "dir_idx:rel_path")
    uint32_t key_off;       // offset in vfs_keys
    uint32_t key_len;
    int32_t  file_id;       // -1 if empty
};

// Files that `#include MACRO` asked for and that the host has not loaded: what such a line means shows only after macro
// expansion. The host loads them and compiles again.
struct WantedInclude {
    int32_t  from;        // file with the #include
    uint8_t  quoted, next;
    uint16_t len;
    char     name[504];
};
struct WantedIncludes {
    static constexpr uint32_t MAX = 64;
    uint32_t      count;  // may be more than MAX
    WantedInclude at[MAX];
};

struct GpuVfs {
    char*          d_data;          // all unique file contents concatenated
    uint32_t       data_size;
    char*          d_paths;         // all file paths
    uint32_t       paths_size;
    VfsFileEntry*  d_files;
    uint32_t       num_files;

    // Open-addressing hash table mapping canonical path -> file_id
    VfsLookupSlot* d_hash;
    char*          d_keys;
    uint32_t       hash_cap;        // power of 2

    // Search paths (in priority order: -I dirs, builtin include/, /usr/include/x86_64-linux-gnu, /usr/include)
    uint32_t*      d_inc_off;
    uint32_t*      d_inc_len;
    uint32_t       num_inc_dirs;

    // CLI -D predefined macros buffer (already formatted as "#define NAME VAL\n")
    char*          d_predefs;
    uint32_t       predefs_len;

    // CLI -include forced header file IDs (processed before every TU)
    int32_t        force_inc_fids[8];
    uint32_t       num_force_inc;

    WantedIncludes* d_wanted = nullptr;
    uint8_t        rules = 0;       // CharRules
};

// ============================================================
// Translation Unit (TU) Descriptor & SoA Token Stream
// ============================================================
struct TuDesc {
    uint32_t tu_id;
    int32_t  vfs_file_id;
    uint32_t pp_off;        // offset in d_pp_buf
    uint32_t pp_len;        // preprocessed byte length
    uint32_t tok_start;     // start index in global SoA token arrays
    uint32_t tok_count;     // number of tokens in this TU (including trailing TK_EOF)
    uint32_t func_start;    // start index in global function job list
    uint32_t func_count;    // number of defined functions in this TU
    int32_t  error_code;    // 0 if ok
    uint32_t error_line;
    char     error_msg[128];
};

struct TokenStreamSoA {
    char*     d_src;        // contiguous preprocessed source buffer for all TUs
    uint32_t  src_size;
    uint32_t  src_cap;
    uint8_t*  d_kind;       // [total_tokens]
    uint32_t* d_off;        // [total_tokens] byte offset in d_src
    uint32_t* d_len;        // [total_tokens] byte length
    uint64_t* d_val;        // [total_tokens] hash / int val / double bits
    uint16_t* d_flags;      // [total_tokens]
    uint32_t* d_match;      // [total_tokens] matching brace/paren/bracket index (UINT32_MAX if none)
    int32_t*  d_depth;      // [total_tokens] brace depth
    uint32_t* d_line;       // [total_tokens] line number within TU
    uint32_t  total_tokens;
    uint32_t  cap_tokens;
};

// What gpu_syntax.cuh finds.
enum SyntaxError : uint8_t {
    SE_NONE = 0,
    SE_EXPECTED,   // `want` is the token that is missing
    SE_EXPRESSION, // no expression here
    SE_NAME,       // no name here
    SE_DECLARATION,// neither a declaration nor a function
    SE_TYPE,       // a declaration without a type
    SE_NO_TYPE,    // the name here is not a type
    SE_TYPES,      // types that do not go together
    SE_STORAGE,    // more than one storage class
    SE_UNDECLARED,
    SE_PLACE,      // case, default or continue in the wrong place
    SE_NUMBER,
    SE_STRAY,      // a character that C does not have
    SE_DEEP,
    SE_OLD_NAME,   // {name: value}, the form of GNU C before C99
    SE_NAMES,      // more local names than the table holds
    SE_COMPLEX     // complex numbers with integers as their parts, an extension of gcc
};

// Why a function could not be compiled. FuncJob::error_code holds one of these in its low 8 bits and
// the token's distance from the start of the body plus one in the rest (0: position unknown).
enum FuncError : uint8_t {
    FE_NONE = 0,
    FE_UNDECLARED, FE_NO_MEMBER, FE_SEMI, FE_SYNTAX, FE_NO_LABEL, FE_STRAY_JUMP,
    FE_MANY_LOCALS, FE_MANY_JUMPS, FE_MANY_LABELS, FE_MANY_CASES, FE_MANY_ARGS, FE_DEEP, FE_ASM, FE_MANY_FIELDS, FE_ASSIGN,
    FE_PARALLEL, FE_ATOMIC, FE_TASK_VLA, FE_ARRAY_INIT, FE_ASM_TEXT, FE_ASM_NAME, FE_ASM_REG, FE_ASM_IMM, FE_ASM_OPERAND, FE_ASM_LONG, FE_VLA, FE_VLA_JUMP, FE_INIT_TYPE, FE_OPERANDS, FE_COMPLEX_PARTS, FE_INCOMPLETE, FE_ALIGN,
    // SPIR-V
    FE_SPV_LARGE, FE_SPV_TYPE, FE_SPV_VECTOR, FE_SPV_POINTER, FE_SPV_SPACE, FE_SPV_OPERANDS, FE_SPV_ARGS, FE_SPV_BODY, FE_SPV_BUILTIN,
    FE_SPV_CONSTANT, FE_SPV_CASE, FE_SPV_GOTO, FE_SPV_GROUP, FE_SPV_RECURSION, FE_SPV_KERNEL, FE_SPV_LOCAL_INIT, FE_SPV_VARIABLE, FE_SPV_MEMORIES,
    FE_SPV_AGAIN   // no error: see again() in gpu_spirv_sycl.cuh
};

// Is the text at the position part of the message?
__host__ __device__ __forceinline__ bool func_error_names(uint32_t e) {
    return e <= FE_NO_MEMBER || e == FE_SPV_ARGS || e == FE_SPV_BODY || e == FE_SPV_BUILTIN || e == FE_SPV_LOCAL_INIT;
}

// ============================================================
// Function Compilation Job (Phase 3 -> Phase 4/5)
// ============================================================
struct FuncJob {
    uint32_t tu_id;
    uint32_t sym_id;        // symbol index in TU's symbol table
    uint32_t type_id;       // function TypeId in TU's type pool
    uint32_t body_start;    // global token index of '{'
    uint32_t body_end;      // global token index of matching '}'
    uint32_t tok_len;       // body_end - body_start + 1 (used for length-sorted scheduling!)
    uint32_t code_off;      // byte offset in function code arena
    uint32_t code_len;      // generated x86-64 machine code bytes
    uint32_t reloc_off;     // start index in reloc arena
    uint32_t reloc_count;   // number of relocations emitted
    uint32_t text_sec_off;  // final offset inside TU's .text section (after prefix sum)
    int32_t  error_code;
    uint32_t func_flags;    // bit 0: static inline candidate for dead-function elimination
};

// ============================================================
// Per-Stage Timing Profile
// ============================================================
struct CompileProfile {
    double host_vfs_ms;
    double h2d_ms;
    double gpu_preprocess_ms;
    double gpu_lex_dfa_ms;
    double gpu_lex_tok_ms;
    double gpu_struct_idx_ms;
    double gpu_decl_pass_ms;
    double gpu_func_sort_ms;
    double gpu_func_parse_ir_ms;   // Arch D stage 1 (or Arch C combined codegen)
    double gpu_ir_opt_regalloc_ms; // Arch D stage 2
    double gpu_x86_lower_ms;       // Arch D stage 3
    double gpu_elf_build_ms;
    double d2h_ms;
    double host_write_ms;
    double total_wall_ms;
    uint32_t total_tus;
    uint32_t total_funcs;
    uint32_t total_tokens;
    uint64_t total_pp_bytes;
    uint64_t total_code_bytes;
};

// ============================================================
// Shared 9-State Lexical DFA Monoid (used by Preprocessor & Lexer)
// ============================================================
enum LexDfaState : uint8_t {
    S_CODE  = 0,
    S_LCOM  = 1,
    S_BCOM  = 2,
    S_STR   = 3,
    S_STR_E = 4,
    S_CHR   = 5,
    S_CHR_E = 6,
    S_SLASH = 7,
    S_BSTAR = 8
};

static constexpr uint64_t DFA_IDENTITY = 0x0876543210ULL;

__device__ __forceinline__ uint64_t dfa_pack(
    uint64_t s0, uint64_t s1, uint64_t s2, uint64_t s3,
    uint64_t s4, uint64_t s5, uint64_t s6, uint64_t s7, uint64_t s8)
{
    return (s0) | (s1<<4) | (s2<<8) | (s3<<12) | (s4<<16) | (s5<<20) | (s6<<24) | (s7<<28) | (s8<<32);
}

__device__ __forceinline__ uint64_t dfa_char_trans(unsigned char c) {
    switch (c) {
        case '/':  return dfa_pack(S_SLASH, S_LCOM, S_BCOM, S_STR, S_STR, S_CHR, S_CHR, S_LCOM, S_CODE);
        case '*':  return dfa_pack(S_CODE,  S_LCOM, S_BSTAR, S_STR, S_STR, S_CHR, S_CHR, S_BCOM, S_BSTAR);
        case '"':  return dfa_pack(S_STR,   S_LCOM, S_BCOM, S_CODE, S_STR, S_CHR, S_CHR, S_STR,  S_BCOM);
        case '\'': return dfa_pack(S_CHR,   S_LCOM, S_BCOM, S_STR,  S_STR, S_CODE, S_CHR, S_CHR, S_BCOM);
        case '\\': return dfa_pack(S_CODE,  S_LCOM, S_BCOM, S_STR_E, S_STR, S_CHR_E, S_CHR, S_CODE, S_BCOM);
        case '\n': return dfa_pack(S_CODE,  S_CODE, S_BCOM, S_CODE, S_STR, S_CODE, S_CHR, S_CODE, S_BCOM);
        case '\0': return dfa_pack(S_CODE,  S_CODE, S_CODE, S_CODE, S_CODE, S_CODE, S_CODE, S_CODE, S_CODE);
        default:   return dfa_pack(S_CODE,  S_LCOM, S_BCOM, S_STR,  S_STR, S_CHR,  S_CHR, S_CODE, S_BCOM);
    }
}

struct DfaComposeOp {
    __device__ __forceinline__ uint64_t operator()(const uint64_t& f, const uint64_t& g) const {
        uint64_t r = 0;
        #pragma unroll
        for (int s = 0; s < 9; s++) {
            uint32_t mid = (uint32_t)((f >> (s * 4)) & 0xFULL);
            uint64_t dst = (g >> (mid * 4)) & 0xFULL;
            r |= (dst << (s * 4));
        }
        return r;
    }
};

__device__ __forceinline__ uint8_t dfa_apply(uint64_t f, uint8_t st) {
    return (uint8_t)((f >> (st * 4)) & 0xFULL);
}
