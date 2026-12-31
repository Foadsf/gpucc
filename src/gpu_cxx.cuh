#pragma once
// C++ to C: a kernel between the preprocessor and the lexer translates each C++ file to GNU C, one block per file. The four
// code generators then compile it like any other C file. Names and calls follow the Itanium C++ ABI, as with g++ and clang++.
//
//   gpu_cxx.cuh         memory, tokens, types, scopes and name lookup
//   gpu_cxx_decl.cuh    declarations, classes and templates
//   gpu_cxx_expr.cuh    expressions, conversions and overloads
//   gpu_cxx_stmt.cuh    statements and lambdas
//   gpu_cxx_eval.cuh    constant expressions: runs constexpr functions
//   gpu_cxx_emit.cuh    names of the ABI, and the C text
//   gpu_cxx_kernel.cuh  SYCL: a C text of its own for each kernel
//
// Templates are kept as tokens and parsed again for each set of arguments. Function bodies become trees when they are
// needed, and only functions that something uses are written.
// This code has to stay within the C++ that it translates itself: no standard library, inheritance or exceptions.
#if !defined(CXX_ALONE)   // for tests of this part
#include "common.cuh"
#endif
#include <stdint.h>
#include <string.h>

namespace cxx {

enum Tk : uint8_t {
    T_EOF, T_ID, T_NUM, T_STR, T_CHR,
    P_LPAR, P_RPAR, P_LBR, P_RBR, P_LBC, P_RBC, P_SEMI, P_COMMA, P_COLON, P_SCOPE, P_DOT, P_ARROW, P_DOTSTAR, P_ARROWSTAR, P_ELL, P_QUES, P_TILDE, P_NOT,
    P_PLUS, P_MINUS, P_STAR, P_SLASH, P_PCT, P_XOR, P_AND, P_OR, P_SHL, P_SHR, P_LT, P_GT, P_LE, P_GE, P_EQ, P_NE, P_LAND, P_LOR,
    P_ASSIGN, P_PLUSEQ, P_MINUSEQ, P_STAREQ, P_SLASHEQ, P_PCTEQ, P_XOREQ, P_ANDEQ, P_OREQ, P_SHLEQ, P_SHREQ, P_INC, P_DEC,
    K_ALIGNAS, K_ALIGNOF, K_ASM, K_ATTRIBUTE, K_AUTO, K_BOOL, K_BREAK, K_CASE, K_CATCH, K_CHAR, K_CHAR16, K_CHAR32, K_CLASS, K_CONST, K_CONSTEXPR,
    K_CONST_CAST, K_CONTINUE, K_DECLTYPE, K_DEFAULT, K_DELETE, K_DO, K_DOUBLE, K_DYNAMIC_CAST, K_ELSE, K_ENUM, K_EXPLICIT, K_EXTENSION, K_EXTERN,
    K_FALSE, K_FLOAT, K_FOR, K_FRIEND, K_GOTO, K_IF, K_INLINE, K_INT, K_INT128, K_LONG, K_MUTABLE, K_NAMESPACE, K_NEW, K_NOEXCEPT, K_NULLPTR, K_OPERATOR,
    K_PRIVATE, K_PROTECTED, K_PUBLIC, K_REGISTER, K_REINTERPRET_CAST, K_RESTRICT, K_RETURN, K_SHORT, K_SIGNED, K_SIZEOF, K_STATIC, K_STATIC_ASSERT,
    K_STATIC_CAST, K_STRUCT, K_SWITCH, K_TEMPLATE, K_THIS, K_THREAD_LOCAL, K_THROW, K_TRUE, K_TRY, K_TYPEDEF, K_TYPEID, K_TYPENAME, K_TYPEOF, K_UNION,
    K_UNSIGNED, K_USING, K_VIRTUAL, K_VOID, K_VOLATILE, K_WCHAR, K_WHILE
};

struct Name {
    const char* s;
    Name*    next;
    uint32_t len, hash;
    uint8_t  kw;
};
struct Tok {
    uint32_t off, len;
    Name*    name;    // of an identifier or keyword
    uint8_t  k;
    bool     glued;   // the next token starts right behind it
};

enum Ty : uint8_t {
    TY_NONE, TY_VOID, TY_BOOL, TY_CHAR, TY_SCHAR, TY_UCHAR, TY_CHAR16, TY_CHAR32, TY_WCHAR, TY_SHORT, TY_USHORT, TY_INT, TY_UINT, TY_LONG, TY_ULONG,
    TY_LLONG, TY_ULLONG, TY_I128, TY_U128, TY_FLOAT, TY_DOUBLE, TY_LDOUBLE, TY_NULLPTR,
    TY_PTR, TY_LREF, TY_RREF, TY_ARRAY, TY_FUNC, TY_CLASS, TY_ENUM,
    TY_AUTO,
    // only while a template is matched: a parameter, a class template with arguments that depend on one, anything else that does
    TY_PARAM, TY_SPEC, TY_DEP
};
enum { CV_CONST = 1, CV_VOLATILE = 2 };

struct Class; struct Enum; struct Template; struct Func; struct Var; struct Scope; struct Decl; struct Expr; struct Stmt; struct Field;

struct Type;
struct TArg {
    enum Kind : uint8_t { TYPE, VALUE, PACK, TEMPLATE, PARAM /* a value that is a parameter */, UNKNOWN };
    uint8_t   k;
    uint32_t  n;       // PACK: how many; PARAM: which
    Type*     t;       // the type, or the type of the value
    int64_t   v;
    TArg*     pack;
    Template* tm;
};
struct Type {
    uint8_t   k, cv;
    bool      variadic, dep, pack;
    bool      is_const_fn;      // TY_FUNC: a const member function
    uint32_t  nargs, id, hash;
    Type*     base;             // what it points to, the element, the result
    int64_t   n;                // TY_ARRAY: elements, -1 if unknown, -2 - i for template parameter i; TY_PARAM: which
    Type**    args;             // TY_FUNC
    Class*    cls;
    Enum*     en;
    Template* tm;               // TY_SPEC
    TArg*     targs;
    Type*     unq;              // without const and volatile
    Type*     hnext;
    uint32_t  cname;            // emit: number of the typedef in C, 0 if none yet
    uint32_t  era;              // the text that has the typedef, see write_kernels
};

enum DeclKind : uint8_t { D_NS, D_TYPE, D_VAR, D_FUNC, D_TEMPLATE, D_CONST, D_FIELD, D_PACK, D_VARPACK };
struct Decl {
    uint8_t   k;
    Name*     name;
    Decl     *next, *hnext;     // the same name in the same scope, older; the next one in the bucket
    Scope*    scope;
    uint32_t  tok;
    Type*     t;                // D_TYPE, D_CONST
    int64_t   val;
    Func*     fn;
    Var*      var;
    Var**     vars;             // D_VARPACK
    TArg*     pack;             // D_PACK, D_VARPACK (n)
    Template* tm;
    Scope*    ns;
    Field*    field;
};
enum ScopeKind : uint8_t { S_NS, S_CLASS, S_BLOCK, S_PARAMS };
struct Scope {
    uint8_t  k;
    bool     inline_ns, anon;
    Scope*   parent;
    Name*    name;
    Decl**   tab;
    uint32_t cap, n;
    Class*   cls;
    Func*    fn;                // S_BLOCK: of this function
    Scope**  used;              // using namespace
    uint32_t nused;
    // S_PARAMS: arguments of a template, for the names of the ABI
    TArg*    targs; uint32_t ntargs; Template* tm;
};

struct Attrs {
    uint32_t align;
    bool     no_unique, packed, noinline_, always_inline, weak, used, noreturn, constructor, unused;
    uint32_t section, alias, visibility, asm_label;   // tokens of the strings, 0 if there is none
    bool     kernel;            // gpucc_kernel, see gpu_cxx_kernel.cuh
    uint8_t  argument;          // gpucc_argument(1 or 2)
};
struct Field {
    Name*    name;
    Type*    t;
    uint32_t off, bit, width;   // width 0: no bit field
    uint32_t init;              // token of the default value
    uint32_t index, align, cell;
    bool     is_base, is_bits, anon, is_mutable, is_public;   // is_public: for bases
    bool     shares;            // others may use the end of it: a base, or [[no_unique_address]]
    uint8_t  argument;          // of a kernel: 1 a pointer to global memory, 2 to local memory
    Class*   cls;
};
template <class T> struct List {   // grows in the arena
    T*       p;
    uint32_t n, cap;
};

// The tables for virtual functions, see gpu_cxx_virtual.cuh
struct VSlot { Func *sig, *fn; uint8_t part; };                 // sig: the callers' type; part 1: the destructor that frees the memory
enum { VE_NUMBER, VE_TYPE, VE_FUNC };
struct VEntry { uint8_t k, part; int64_t v; Func* fn; int64_t adjust, result; };
struct VPoint { uint64_t off, index; };                         // where a pointer to the table is in the object, and to which entry
struct Class {
    uint32_t era;               // the text that `emitted` is about
    Name*     name;
    Type*     t;
    Scope*    scope;            // of the members
    Field**   fields; uint32_t nfields, cap_fields;
    Template* tm; TArg* targs; uint32_t ntargs;    // an instance of a class template
    uint32_t  tok;              // of the name, for messages
    uint32_t  body;             // token of the `{`, for instances
    uint64_t  size; uint32_t align;
    uint64_t  used;             // size without the padding at the end that a derived class may use
    bool      empty, pod, provided, hiding, hides, odd;   // provided: a constructor or assignment by the program; hides: private members; odd: see gpu_cxx_emit.cuh
    uint8_t   part;             // of the C struct for `used`
    bool      copies_made;      // the implicit constructors that copy and move are declared
    uint32_t  id;
    uint64_t  cells;            // for constant expressions
    bool      is_union, is_struct, complete, completing, closure, local;
    bool      dynamic, abstract, is_final;   // dynamic: has virtual functions
    Field*    primary;          // the base whose pointer to the table is also that of this class
    List<Func*> methods;        // in the order of their declaration
    List<VSlot> slots;
    List<VEntry> table;
    List<VPoint> points;
    Func*     key;              // the file that defines this function has the table
    Name*     vtable;
    bool      ctors, user_copy, user_dtor, user_assign, defaults;   // declared by the program; `defaults`: members with initial values
    bool      generic;          // closure with auto parameters
    uint8_t   emitted;
    Func*     dtor;
    Func*     in_fn;            // a local class
    // closures
    Scope*    outer; Var** caps; Expr** cap_init; uint32_t ncaps, lambda_no; uint8_t cap_default; Field* cap_this;
    bool      captures_done;
    Name*     typedef_name;
};
struct Enum {
    Name*    name;
    Type*    t;
    Type*    under;
    Scope*   scope;             // where it is declared
    Scope*   items;             // of an enum class
    Type*    prom;              // what it becomes in arithmetic, if it has no fixed type
    bool     scoped, complete;
    uint32_t id;
};
struct Param {
    Name*    name;
    Type*    t;
    uint32_t def, tok;          // token of the default value
    bool     pack;
    Var*     var;
};
struct Var {
    Name*    name;
    Type*    t;
    uint32_t id, tok, init;     // init: token of the initial value, for lazy ones
    Func*    fn;                // of which function it is a local variable
    Scope*   scope;
    Attrs    at;
    Expr*    e;                 // the initial value
    int64_t* cells;             // the constant value, see gpu_cxx_eval.cuh
    bool     is_static, is_extern, is_constexpr, is_inline, is_tls, is_param, c_name, defined, checked, in_template, evaluating;
    uint8_t  emitted;
    Class*   cls;               // a static member
    Scope*   init_scope;
    bool     dynamic_init, no_name;
    uint32_t label;             // number behind the names of the ABI
    uint8_t  constant;          // 0 not known yet, 1 yes, 2 no
    Var*     ext;               // the object behind a reference that was bound to a value
    Name*    link;
    uint32_t era;
};
enum FnKind : uint8_t { F_PLAIN, F_CTOR, F_DTOR, F_CONV, F_OP };
enum Synth : uint8_t { SY_NONE, SY_DEFAULT, SY_COPY, SY_MOVE, SY_ASSIGN, SY_MOVE_ASSIGN, SY_DTOR, SY_INVOKER };
struct Func {
    Name*    name;
    Type*    t;                 // TY_FUNC
    Param*   params; uint32_t nparams;
    Class*   cls;               // member of
    Scope*   scope;             // where it is declared
    Scope*   def_scope;         // where the names of its body are looked up: that of the declaration, or with template arguments
    uint8_t  kind, op, synth;
    bool     is_static, is_inline, is_constexpr, is_extern_c, is_method, is_deleted, is_defaulted, is_explicit, is_template, no_throw, is_mutable_lambda, auto_ret;
    uint32_t tok, body, inits;  // tokens: the name, `{` (0: no body), `:` of the initializers of a constructor
    Attrs    at;
    Template* tm; TArg* targs; uint32_t ntargs;
    Stmt*    code;              // the tree
    uint8_t  state;             // 0 only tokens, 1 being parsed, 2 a tree
    bool     wanted, emitted, proto;
    Func*    next;              // all functions
    Func*    wnext;             // the queue of wanted ones
    Name*    address;           // the name that a pointer to it uses
    Name*    link;              // name for the linker
    Var*     this_var;
    Func*    outer;             // the function around a lambda or a local class
    uint32_t nlambdas, nlocals;
    Expr**   ctor_inits; uint32_t nctor_inits;
    Var**    statics; uint32_t nstatics;
    Class*   invoker_of;
    Expr*    ret_expr;
    bool     declared_inline;
    bool     is_virtual, is_pure, is_override, is_final, outside;   // outside: `= default` behind the class
    uint32_t vslot;             // in the table of its class
    Name*    deleter;           // the destructor that frees the memory, too
    uint32_t nothrow_at;        // the ( behind noexcept
    uint8_t  throws_known;      // see nothrow() in gpu_cxx_throw.cuh
    uint32_t try_at;            // `try` in front of the body
    Stmt*    whole;             // then: the body and its handlers
    uint32_t era;               // `wanted`, `emitted` and `proto` are about this text
    uint32_t kernel;            // its number, from 1
};
struct TParam {
    Name*    name;
    uint8_t  k;                 // TArg::TYPE, VALUE or TEMPLATE
    bool     pack;
    uint32_t def, type;         // tokens of the default, and of the type of a value
};
struct Template {
    Name*    name;
    TParam*  params; uint32_t n;
    Scope*   scope;             // where it is declared
    Class*   cls;               // member template of
    uint8_t  k;                 // 0 function, 1 class, 2 alias, 3 variable
    uint32_t tok;               // the declaration behind template<...>
    uint32_t body;              // class: `{` or 0 if only declared
    uint32_t id;
    struct Special { TParam* params; uint32_t n; uint32_t args; uint32_t tok, body; Special* next; TArg* full; uint32_t nfull; };
    Special* special;
    struct Inst { TArg* args; uint32_t n; Class* cls; Func* fn; Var* var; Type* t; Inst* next; };
    Inst*    inst;
    Func*    pat;               // function: its declaration with the parameters standing for themselves
    Class*   generic_of;        // operator() of a generic lambda
    Decl*    guides;            // class: how its arguments follow from those of a constructor
    Template* builds;           // function: a constructor of this class template, read for that
    bool     looked;            // its constructors were
    bool     is_friend;
    bool     stands_in;         // for parameter `at` of a template, which is a template itself, while the pattern is read
    uint32_t at;
};

enum Ex : uint8_t {
    E_ERROR, E_INT, E_FLOAT, E_STR, E_NULL, E_VAR, E_FUNC, E_OVERLOADS, E_MEMBER, E_DEREF, E_ADDR, E_DECAY, E_UN, E_BIN, E_ASSIGN, E_INCDEC, E_COND, E_COMMA,
    E_CALL, E_CAST, E_TEMP, E_LIST, E_AGG, E_CTOR, E_LAMBDA, E_STMTS, E_BUILTIN, E_ZERO, E_NEW, E_DELETE, E_TYPE, E_BOUND, E_COPY, E_DEFER, E_THROW,
    E_SHIFT, E_TYPEID, E_DYNAMIC
};
struct Expr {
    uint8_t   k, op, vc;        // vc: 0 a value, 1 an lvalue, 2 an xvalue
    bool      post, arrow, paren, flag;
    uint32_t  tok, n;
    Type*     t;
    Expr     *a, *b, *c;
    Expr**    list;
    int64_t   v;
    double    f;
    Var*      var;
    Func*     fn;
    Field*    field;
    Decl*     d;                // E_OVERLOADS
    TArg*     targs; uint32_t ntargs; bool has_targs;
    Type*     t2;
    Stmt*     body;
    Name*     name;
    uint32_t end;               // E_LIST: behind the }
    int64_t* cells;             // E_STR: its characters, see gpu_cxx_eval.cuh
    Func*    fn2;               // E_NEW: what frees the memory if the constructor throws
    uint32_t* ids;              // then: the variables with the other arguments
};
enum St : uint8_t { ST_EXPR, ST_VAR, ST_BLOCK, ST_IF, ST_WHILE, ST_DO, ST_FOR, ST_SWITCH, ST_CASE, ST_DEFAULT, ST_BREAK, ST_CONTINUE, ST_RETURN, ST_GOTO, ST_LABEL, ST_ASM, ST_EMPTY, ST_INIT, ST_TRY, ST_CATCH };
struct Stmt {
    uint8_t  k;
    uint32_t tok, tok2;
    Expr    *e, *e2;
    Var*     var;
    Stmt    *a, *b, *init, *next;
    Name*    name;
    int64_t  lo, hi;
    Expr**   list; uint32_t n;
};

struct Buf {
    char*    p;
    uint64_t n, cap;
};

struct KernelText { uint64_t out, out_len, at; };   // at: where the kernel is in the text   // the C text of one kernel
struct Result {
    uint32_t error;             // 0 fine, 1 wrong or not supported, 2 out of memory
    uint32_t at;                // position in the preprocessed text
    uint32_t note_at;
    char     msg[300];
    uint64_t out, out_len;      // the C text, from the start of the memory
    uint64_t kernels;           // there: KernelText[num_kernels]
    uint32_t num_kernels;
};

struct Compiler {
    // ---- memory
    char*    mem;
    uint64_t used, cap;
    Result*  res;
    int      trial;             // > 0: errors only mean that this reading does not fit
    bool     failed;            // in a trial
    uint32_t steps;

    __device__ __noinline__ void* alloc(uint64_t bytes) {
        bytes = (bytes + 7) & ~7ull;
        constexpr uint64_t RESERVE = 1u << 24;
        if (used + bytes + RESERVE > cap) {   // the last part is for the way out: every token is T_EOF after an error
            if (res->error != 2) { res->error = 2; copy_text(res->msg, "out of memory for this file"); }
            if (used + bytes > cap) used = cap - RESERVE;
        }
        void* q = mem + used;
        used += bytes;
        memset(q, 0, bytes);
        return q;
    }
    template <class T> __device__ T* make(uint64_t n = 1) { return (T*)alloc(sizeof(T) * n); }
    template <class T> __device__ void push(List<T>& l, T v) {
        if (l.n == l.cap) {
            T* old = l.p;
            l.cap = l.cap ? l.cap * 2 : 8;
            l.p = make<T>(l.cap);
            if (l.n) memcpy(l.p, old, sizeof(T) * l.n);
        }
        l.p[l.n++] = v;
    }
    __device__ static uint32_t copy_text(char* to, const char* s) { uint32_t i = 0; while (s[i] && i < 200) { to[i] = s[i]; i++; } to[i] = 0; return i; }

    // ---- messages
    __device__ bool bad() const { return res->error != 0 || failed; }
    __device__ __noinline__ void fail(uint32_t tok, const char* msg, Name* name = nullptr) {
        if (bad()) return;
        if (trial) { failed = true; return; }
        res->error = 1;
        res->at = tok < ntoks ? toks[tok].off : 0;
        uint32_t n = copy_text(res->msg, msg);
        if (name && n + 4 < 200) {
            res->msg[n++] = ' '; res->msg[n++] = '\'';
            for (uint32_t i = 0; i < name->len && n < 290; i++) res->msg[n++] = name->s[i];
            res->msg[n++] = '\''; res->msg[n] = 0;
        }
    }
    __device__ void fail(const char* msg, Name* name = nullptr) { fail(p, msg, name); }

    // ---- tokens
    const char* src;
    uint32_t src_len;
    Tok*     toks;
    uint32_t ntoks, p;          // p: the current token
    uint32_t* match;            // of ( [ {: the closing one
    Name**   names; uint32_t nnames, cap_names;

    // memcmp and memmove, which CUDA does not have for kernels
    __device__ static bool differ(const void* a, const void* b, uint64_t n) {
        for (uint64_t i = 0; i < n; i++) if (((const char*)a)[i] != ((const char*)b)[i]) return true;
        return false;
    }
    __device__ static void move_bytes(char* to, const char* from, uint64_t n) {
        if (to < from) for (uint64_t i = 0; i < n; i++) to[i] = from[i];
        else while (n--) to[n] = from[n];
    }
    __device__ static uint32_t hash_text(const char* s, uint32_t n) { uint32_t h = 2166136261u; for (uint32_t i = 0; i < n; i++) h = (h ^ (uint8_t)s[i]) * 16777619u; return h ? h : 1; }
    __device__ __noinline__ Name* intern(const char* s, uint32_t n) {
        const uint32_t h = hash_text(s, n);
        for (Name* e = names[h & (cap_names - 1)]; e; e = e->next) if (e->hash == h && e->len == n && differ(e->s, s, n) == 0) return e;
        Name* e = make<Name>();
        e->s = s; e->len = n; e->hash = h; e->next = names[h & (cap_names - 1)];
        names[h & (cap_names - 1)] = e;
        return e;
    }
    __device__ static uint32_t text_len(const char* s) { uint32_t n = 0; while (s[n]) n++; return n; }
    __device__ Name* intern(const char* s) { return intern(s, text_len(s)); }

    __device__ static bool is_digit(char c) { return c >= '0' && c <= '9'; }
    __device__ static bool is_word(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '$' || (uint8_t)c >= 0x80; }
    __device__ static bool is_space(char c) { return c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == '\f' || c == '\v'; }

    __device__ __noinline__ void keywords() {
        struct Word { const char* s; uint8_t k; };
        static constexpr Word WORDS[] = {
            {"alignas", K_ALIGNAS}, {"_Alignas", K_ALIGNAS}, {"alignof", K_ALIGNOF}, {"__alignof__", K_ALIGNOF}, {"__alignof", K_ALIGNOF}, {"asm", K_ASM}, {"__asm__", K_ASM}, {"__asm", K_ASM},
            {"__attribute__", K_ATTRIBUTE}, {"__attribute", K_ATTRIBUTE}, {"auto", K_AUTO}, {"bool", K_BOOL}, {"_Bool", K_BOOL}, {"break", K_BREAK}, {"case", K_CASE}, {"catch", K_CATCH},
            {"char", K_CHAR}, {"char16_t", K_CHAR16}, {"char32_t", K_CHAR32}, {"class", K_CLASS}, {"const", K_CONST}, {"__const", K_CONST}, {"constexpr", K_CONSTEXPR},
            {"const_cast", K_CONST_CAST}, {"continue", K_CONTINUE}, {"decltype", K_DECLTYPE}, {"default", K_DEFAULT}, {"delete", K_DELETE}, {"do", K_DO}, {"double", K_DOUBLE},
            {"dynamic_cast", K_DYNAMIC_CAST}, {"else", K_ELSE}, {"enum", K_ENUM}, {"explicit", K_EXPLICIT}, {"__extension__", K_EXTENSION}, {"extern", K_EXTERN}, {"false", K_FALSE},
            {"float", K_FLOAT}, {"for", K_FOR}, {"friend", K_FRIEND}, {"goto", K_GOTO}, {"if", K_IF}, {"inline", K_INLINE}, {"__inline", K_INLINE}, {"__inline__", K_INLINE},
            {"int", K_INT}, {"__int128", K_INT128}, {"long", K_LONG}, {"mutable", K_MUTABLE}, {"namespace", K_NAMESPACE}, {"new", K_NEW}, {"noexcept", K_NOEXCEPT}, {"nullptr", K_NULLPTR},
            {"operator", K_OPERATOR}, {"private", K_PRIVATE}, {"protected", K_PROTECTED}, {"public", K_PUBLIC}, {"register", K_REGISTER}, {"reinterpret_cast", K_REINTERPRET_CAST},
            {"__restrict", K_RESTRICT}, {"__restrict__", K_RESTRICT}, {"return", K_RETURN}, {"short", K_SHORT}, {"signed", K_SIGNED}, {"__signed__", K_SIGNED}, {"sizeof", K_SIZEOF},
            {"static", K_STATIC}, {"static_assert", K_STATIC_ASSERT}, {"_Static_assert", K_STATIC_ASSERT}, {"static_cast", K_STATIC_CAST}, {"struct", K_STRUCT}, {"switch", K_SWITCH},
            {"template", K_TEMPLATE}, {"this", K_THIS}, {"thread_local", K_THREAD_LOCAL}, {"__thread", K_THREAD_LOCAL}, {"throw", K_THROW}, {"true", K_TRUE}, {"try", K_TRY},
            {"typedef", K_TYPEDEF}, {"typeid", K_TYPEID}, {"typename", K_TYPENAME}, {"__typeof__", K_TYPEOF}, {"__typeof", K_TYPEOF}, {"typeof", K_TYPEOF}, {"union", K_UNION}, {"unsigned", K_UNSIGNED},
            {"using", K_USING}, {"virtual", K_VIRTUAL}, {"void", K_VOID}, {"volatile", K_VOLATILE}, {"__volatile__", K_VOLATILE}, {"__volatile", K_VOLATILE}, {"wchar_t", K_WCHAR}, {"while", K_WHILE},
            {"and", P_LAND}, {"or", P_LOR}, {"not", P_NOT}, {"bitand", P_AND}, {"bitor", P_OR}, {"xor", P_XOR}, {"compl", P_TILDE}, {"not_eq", P_NE}, {"and_eq", P_ANDEQ}, {"or_eq", P_OREQ}, {"xor_eq", P_XOREQ}};
        for (uint32_t i = 0; i < sizeof(WORDS) / sizeof(WORDS[0]); i++) intern(WORDS[i].s)->kw = WORDS[i].k;
    }
    // The end of a literal that starts with a quote at i
    __device__ __noinline__ uint32_t quoted(uint32_t i) const {
        const char q = src[i++];
        while (i < src_len && src[i] != q && src[i] != '\n') i += src[i] == '\\' ? 2 : 1;
        return i < src_len ? i + 1 : src_len;
    }
    __device__ __noinline__ void tokenize() {
        uint32_t cap_toks = 64, open = UINT32_MAX;
        // Each token starts at a character that is no space, and does not continue a name or number.
        for (uint32_t i = 0; i < src_len; i++) if ((uint8_t)src[i] > ' ' && !(i && is_word(src[i]) && is_word(src[i - 1]))) cap_toks++;
        toks = make<Tok>(cap_toks);
        ntoks = 1;   // token 0 is none
        uint32_t i = 0;
        bool line = true;
        while (i < src_len) {
            const char c = src[i], d = i + 1 < src_len ? src[i + 1] : 0, e = i + 2 < src_len ? src[i + 2] : 0;
            if (c == '\0') break;
            if (is_space(c)) { line = line || c == '\n'; i++; continue; }
            if (c == '\\' && d == '\n') { i += 2; continue; }
            if (c == '/' && d == '/') { while (i < src_len && src[i] != '\n') i++; continue; }
            if (c == '/' && d == '*') { i += 2; while (i + 1 < src_len && (src[i] != '*' || src[i + 1] != '/')) i++; i += 2; continue; }
            if (c == '#' && line) { while (i < src_len && src[i] != '\n') i++; continue; }
            line = false;
            if (ntoks + 2 > cap_toks) { p = ntoks - 1; fail("too many tokens"); return; }
            Tok& t = toks[ntoks];
            t.off = i;
            uint32_t n = 1;
            // a prefix of a string or character?
            uint32_t pre = 0;
            if (c == 'L' || c == 'U') pre = 1; else if (c == 'u') pre = d == '8' ? 2 : 1;
            if (pre && src[i + pre] == 'R' && i + pre + 1 < src_len && src[i + pre + 1] == '"') pre++; else if (c == 'R' && d == '"') pre = 1;
            if (pre && (i + pre >= src_len || (src[i + pre] != '"' && src[i + pre] != '\''))) pre = 0;
            if (pre && src[i + pre - 1] == 'R') {
                uint32_t s = i + pre + 1, k = s;
                while (k < src_len && src[k] != '(') k++;
                const uint32_t dl = k - s;
                k++;
                while (k + dl + 1 < src_len && !(src[k] == ')' && src[k + 1 + dl] == '"' && differ(src + k + 1, src + s, dl) == 0)) k++;
                t.k = T_STR; n = k + dl + 2 - i;
                if (i + n > src_len) n = src_len - i;
            } else if (c == '"' || c == '\'' || pre) {
                t.k = src[i + pre] == '"' ? T_STR : T_CHR;
                n = quoted(i + pre) - i;
            } else if (is_digit(c) || (c == '.' && is_digit(d))) {
                uint32_t k = i + 1;
                while (k < src_len && (is_word(src[k]) || src[k] == '.' || (src[k] == '\'' && k + 1 < src_len && is_word(src[k + 1])) ||
                       ((src[k] == '+' || src[k] == '-') && (((src[k - 1] | 32) == 'e' && !(src[i] == '0' && (src[i + 1] | 32) == 'x')) || (src[k - 1] | 32) == 'p')))) k++;
                t.k = T_NUM; n = k - i;
            } else if (is_word(c)) {
                uint32_t k = i + 1;
                while (k < src_len && is_word(src[k])) k++;
                n = k - i;
                t.name = intern(src + i, n);
                t.k = t.name->kw ? t.name->kw : T_ID;
            } else {
                uint8_t k = 0;
                switch (c) {
                    case '(': k = P_LPAR; break; case ')': k = P_RPAR; break; case '[': k = P_LBR; break; case ']': k = P_RBR; break;
                    case '{': k = P_LBC; break; case '}': k = P_RBC; break; case ';': k = P_SEMI; break; case ',': k = P_COMMA; break;
                    case ':': if (d == ':') { k = P_SCOPE; n = 2; } else k = P_COLON; break;
                    case '.': if (d == '.' && e == '.') { k = P_ELL; n = 3; } else if (d == '*') { k = P_DOTSTAR; n = 2; } else k = P_DOT; break;
                    case '?': k = P_QUES; break; case '~': k = P_TILDE; break;
                    case '!': if (d == '=') { k = P_NE; n = 2; } else k = P_NOT; break;
                    case '+': if (d == '+') { k = P_INC; n = 2; } else if (d == '=') { k = P_PLUSEQ; n = 2; } else k = P_PLUS; break;
                    case '-': if (d == '-') { k = P_DEC; n = 2; } else if (d == '=') { k = P_MINUSEQ; n = 2; }
                              else if (d == '>') { if (e == '*') { k = P_ARROWSTAR; n = 3; } else { k = P_ARROW; n = 2; } } else k = P_MINUS; break;
                    case '*': if (d == '=') { k = P_STAREQ; n = 2; } else k = P_STAR; break;
                    case '/': if (d == '=') { k = P_SLASHEQ; n = 2; } else k = P_SLASH; break;
                    case '%': if (d == '=') { k = P_PCTEQ; n = 2; } else k = P_PCT; break;
                    case '^': if (d == '=') { k = P_XOREQ; n = 2; } else k = P_XOR; break;
                    case '&': if (d == '&') { k = P_LAND; n = 2; } else if (d == '=') { k = P_ANDEQ; n = 2; } else k = P_AND; break;
                    case '|': if (d == '|') { k = P_LOR; n = 2; } else if (d == '=') { k = P_OREQ; n = 2; } else k = P_OR; break;
                    case '=': if (d == '=') { k = P_EQ; n = 2; } else k = P_ASSIGN; break;
                    case '<': if (d == '<') { if (e == '=') { k = P_SHLEQ; n = 3; } else { k = P_SHL; n = 2; } } else if (d == '=') { k = P_LE; n = 2; } else k = P_LT; break;
                    case '>': if (d == '=') { k = P_GE; n = 2; } else k = P_GT; break;   // >> is two tokens, for a<b<c>>
                    default: t.len = 1; ntoks++; p = ntoks - 1; fail("this character has no meaning here"); return;
                }
                t.k = k;
            }
            t.len = n;
            i += n;
            t.glued = i < src_len && !is_space(src[i]);
            ntoks++;
        }
        toks[ntoks].off = src_len ? src_len - 1 : 0;
        toks[ntoks].k = T_EOF;
        // the partners of ( [ {
        match = make<uint32_t>(ntoks + 1);
        for (uint32_t k = 1; k < ntoks; k++) {
            const uint8_t t = toks[k].k;
            if (t == P_LPAR || t == P_LBR || t == P_LBC) { match[k] = open; open = k; }
            else if (t == P_RPAR || t == P_RBR || t == P_RBC) {
                if (open == UINT32_MAX || toks[open].k + 1 != t) { fail(k, t == P_RBC ? "'}' without a partner" : t == P_RPAR ? "')' without a partner" : "']' without a partner"); return; }
                const uint32_t o = match[open];
                match[open] = k; match[k] = open;
                open = o;
            }
        }
        if (open != UINT32_MAX) fail(open, toks[open].k == P_LBC ? "'{' without a partner" : toks[open].k == P_LPAR ? "'(' without a partner" : "'[' without a partner");
    }

    __device__ uint8_t kind(uint32_t ahead = 0) const { return bad() || p + ahead >= ntoks ? (uint8_t)T_EOF : toks[p + ahead].k; }
    __device__ uint8_t kind_at(uint32_t q) const { return q < ntoks ? toks[q].k : (uint8_t)T_EOF; }
    __device__ bool accept(uint8_t k) { if (kind() != k) return false; p++; return true; }
    __device__ __noinline__ void expect(uint8_t k, const char* msg) { if (!accept(k)) fail(msg); }
    __device__ void semi() { expect(P_SEMI, "expected ';'"); }
    __device__ void skip() { const uint8_t k = kind(); if (k == P_LPAR || k == P_LBR || k == P_LBC) p = match[p] + 1; else if (k != T_EOF) p++; }
    __device__ bool is_name(uint32_t q, const char* s) const { return q < ntoks && toks[q].name && toks[q].len == text_len(s) && differ(src + toks[q].off, s, toks[q].len) == 0; }
    // Is the < at q "less than", because a value is in front of it?
    __device__ bool is_less(uint32_t q) {
        const Tok& t = toks[q - 1];
        if (t.k != T_ID) return t.k == T_NUM || t.k == T_CHR || t.k == P_RPAR || t.k == P_RBR;
        if (q > 1 && (toks[q - 2].k == P_DOT || toks[q - 2].k == P_ARROW)) return false;
        uint32_t first = q - 1;
        while (first > 1 && toks[first - 1].k == P_SCOPE && toks[first - 2].k == T_ID) first -= 2;
        if (first > 0 && toks[first - 1].k == P_SCOPE) return false;
        const Decl* d = lookup(toks[first].name);
        for (; d && first + 1 < q; first += 2) {   // a::b::c
            Scope* in = d->k == D_NS ? d->ns : d->k == D_TYPE && d->t->k == TY_CLASS && d->t->cls ? d->t->cls->scope : nullptr;
            d = in ? find_member_of(in, toks[first + 2].name) : nullptr;
        }
        return d && (d->k == D_VAR || d->k == D_CONST || d->k == D_FIELD || d->k == D_VARPACK);
    }
    // Behind the > that closes the < at q, or 0. Stops at tokens that cannot be in template arguments.
    __device__ __noinline__ uint32_t angle_end(uint32_t q) {
        int depth = 0;
        for (; q < ntoks; q++) {
            const uint8_t k = toks[q].k;
            if (k == P_LT) { if (depth == 0 || !is_less(q)) depth++; }
            else if (k == P_GT) { if (--depth == 0) return q + 1; }
            else if (k == P_LPAR || k == P_LBR || k == P_LBC) q = match[q];
            else if (k == P_SEMI || k == P_RPAR || k == P_RBR || k == P_RBC || k == T_EOF) return 0;
        }
        return 0;
    }

    // ---- types
    Type** ttab; uint32_t cap_ttab; uint32_t next_id;
    Type* basic[TY_NULLPTR + 1];
    Type *t_auto, *t_auto_as_is, *t_dep;   // auto, decltype(auto)

    __device__ static uint32_t mix(uint32_t h, uint64_t v) { h ^= (uint32_t)v ^ (uint32_t)(v >> 32); h *= 0x9E3779B1u; return h ^ h >> 15; }
    __device__ static uint32_t type_id(const Type* t) { return t ? t->id : 0; }
    __device__ __noinline__ static bool same_arg(const TArg& a, const TArg& b) {
        if (a.k != b.k || a.t != b.t || a.v != b.v || a.tm != b.tm || a.n != b.n) return false;
        for (uint32_t i = 0; a.k == TArg::PACK && i < a.n; i++) if (!same_arg(a.pack[i], b.pack[i])) return false;
        return true;
    }
    __device__ static bool same_args(const TArg* a, uint32_t n, const TArg* b, uint32_t m) {
        if (n != m) return false;
        for (uint32_t i = 0; i < n; i++) if (!same_arg(a[i], b[i])) return false;
        return true;
    }
    __device__ __noinline__ Type* make_type(const Type& w) {
        uint32_t h = mix(mix(mix(mix(w.k * 31u + w.cv, type_id(w.base)), (uint64_t)w.n), w.nargs), w.variadic + 2u * w.is_const_fn + 4u * w.pack);
        for (uint32_t i = 0; w.k == TY_FUNC && i < w.nargs; i++) h = mix(h, type_id(w.args[i]));
        if (w.cls) h = mix(h, w.cls->id);
        if (w.en) h = mix(h, w.en->id);
        if (w.tm) h = mix(h, w.tm->id);
        for (Type* t = ttab[h & (cap_ttab - 1)]; t; t = t->hnext) {
            if (t->hash != h || t->k != w.k || t->cv != w.cv || t->base != w.base || t->n != w.n || t->nargs != w.nargs || t->variadic != w.variadic || t->pack != w.pack ||
                t->is_const_fn != w.is_const_fn || t->cls != w.cls || t->en != w.en || t->tm != w.tm) continue;
            bool same = true;
            if (w.k == TY_FUNC) for (uint32_t i = 0; i < w.nargs; i++) same = same && t->args[i] == w.args[i];
            else if (w.k == TY_SPEC) same = same_args(t->targs, t->nargs, w.targs, w.nargs);
            if (same) return t;
        }
        Type* t = make<Type>();
        *t = w;
        t->hash = h; t->id = ++next_id; t->cname = 0;
        t->hnext = ttab[h & (cap_ttab - 1)]; ttab[h & (cap_ttab - 1)] = t;
        if (w.k == TY_FUNC && w.nargs) { t->args = make<Type*>(w.nargs); memcpy(t->args, w.args, sizeof(Type*) * w.nargs); }
        t->dep = w.k >= TY_PARAM || (w.base && w.base->dep) || (w.k == TY_ARRAY && w.n < -1);
        for (uint32_t i = 0; w.k == TY_FUNC && i < w.nargs; i++) t->dep = t->dep || t->args[i]->dep;
        if (!w.cv) t->unq = t;
        else { Type u = w; u.cv = 0; t->unq = make_type(u); }
        return t;
    }
    __device__ Type* derived(uint8_t k, Type* base, int64_t n = 0) { Type w{}; w.k = k; w.base = base; w.n = n; return make_type(w); }
    __device__ Type* ptr(Type* t) { return derived(TY_PTR, t); }
    __device__ Type* array(Type* t, int64_t n) { return derived(TY_ARRAY, t, n); }
    __device__ Type* lref(Type* t) { return t->k == TY_LREF ? t : t->k == TY_RREF ? derived(TY_LREF, t->base) : derived(TY_LREF, t); }
    __device__ Type* rref(Type* t) { return t->k == TY_LREF || t->k == TY_RREF ? t : derived(TY_RREF, t); }
    __device__ __noinline__ Type* qual(Type* t, uint8_t cv) {
        if (!t || (t->cv | cv) == t->cv || t->k == TY_LREF || t->k == TY_RREF || t->k == TY_FUNC) return t;
        if (t->k == TY_ARRAY) return array(qual(t->base, cv), t->n);
        Type w = *t; w.cv |= cv; w.cname = 0;
        return make_type(w);
    }
    __device__ __noinline__ Type* class_type(Class* c) { Type w{}; w.k = TY_CLASS; w.cls = c; return make_type(w); }
    __device__ __noinline__ Type* func_type(Type* ret, Type** args, uint32_t n, bool variadic, bool is_const = false) {
        Type w{}; w.k = TY_FUNC; w.base = ret; w.args = args; w.nargs = n; w.variadic = variadic; w.is_const_fn = is_const;
        return make_type(w);
    }
    __device__ static bool is_ref(const Type* t) { return t->k == TY_LREF || t->k == TY_RREF; }
    __device__ static Type* unref(Type* t) { return is_ref(t) ? t->base : t; }
    __device__ static Type* bare(Type* t) { return unref(t)->unq; }
    __device__ static bool is_enum(const Type* t) { return t->k == TY_ENUM; }
    __device__ static bool is_int(const Type* t) { return t->k >= TY_BOOL && t->k <= TY_U128; }
    __device__ static bool is_float(const Type* t) { return t->k >= TY_FLOAT && t->k <= TY_LDOUBLE; }
    __device__ static bool is_arith(const Type* t) { return t->k >= TY_BOOL && t->k <= TY_LDOUBLE; }
    __device__ static bool is_plain_enum(const Type* t) { return t->k == TY_ENUM && !t->en->scoped; }
    __device__ static bool is_ptr(const Type* t) { return t->k == TY_PTR; }
    __device__ static bool is_class(const Type* t) { return t->k == TY_CLASS; }
    __device__ static bool is_void(const Type* t) { return t->k == TY_VOID; }
    __device__ static bool is_scalar(const Type* t) { return is_arith(t) || t->k == TY_PTR || t->k == TY_ENUM || t->k == TY_NULLPTR || is_ref(t); }
    __device__ static bool is_unsigned(const Type* t) {
        if (t->k == TY_ENUM) t = t->en->under;
        switch (t->k) { case TY_BOOL: case TY_UCHAR: case TY_CHAR16: case TY_CHAR32: case TY_USHORT: case TY_UINT: case TY_ULONG: case TY_ULLONG: case TY_U128: case TY_PTR: return true; default: return false; }
    }
    __device__ static bool same(Type* a, Type* b) { return a->unq == b->unq; }

    __device__ __noinline__ uint64_t size_of(Type* t) {
        switch (t->k) {
            case TY_BOOL: case TY_CHAR: case TY_SCHAR: case TY_UCHAR: return 1;
            case TY_CHAR16: case TY_SHORT: case TY_USHORT: return 2;
            case TY_CHAR32: case TY_WCHAR: case TY_INT: case TY_UINT: case TY_FLOAT: return 4;
            case TY_I128: case TY_U128: case TY_LDOUBLE: return 16;
            case TY_VOID: case TY_FUNC: return 1;
            case TY_ARRAY: if (t->n < 0) { fail("this array has no known length"); return 1; } return size_of(t->base) * (uint64_t)t->n;
            case TY_CLASS: complete(t->cls); if (!t->cls->complete) { fail("this needs the definition of", t->cls->name); return 1; } return t->cls->size;
            case TY_ENUM: return size_of(t->en->under);
            case TY_LREF: case TY_RREF: return size_of(t->base);
            default: return 8;
        }
    }
    __device__ __noinline__ uint32_t align_of(Type* t) {
        if (t->k == TY_ARRAY) return align_of(t->base);
        if (t->k == TY_CLASS) { complete(t->cls); return t->cls->align ? t->cls->align : 1; }
        if (is_ref(t)) return align_of(t->base);
        return (uint32_t)size_of(t);
    }

    // ---- scopes
    Scope *global, *sc;         // sc: the current one
    Func*  fn;                  // the current function
    int    pack_at;             // the element of the packs while an expansion is parsed, or -1
    bool   pattern;             // template parameters stand for themselves

    __device__ __noinline__ Scope* new_scope(uint8_t k, Scope* parent) {
        Scope* s = make<Scope>();
        s->k = k; s->parent = parent; s->fn = k == S_BLOCK ? fn : nullptr;
        return s;
    }
    __device__ __noinline__ Decl* find(Scope* s, Name* n) const {
        if (!s->cap) return nullptr;
        for (Decl* d = s->tab[n->hash & (s->cap - 1)]; d; d = d->hnext) if (d->name == n) return d;
        return nullptr;
    }
    __device__ __noinline__ Decl* declare(Scope* s, Name* n, uint8_t k, uint32_t tok) {
        if (s->n >= s->cap * 2) {
            const uint32_t old = s->cap;
            Decl** from = s->tab;
            s->cap = old ? old * 8 : s->k == S_NS ? 256 : 4;
            s->tab = make<Decl*>(s->cap);
            for (uint32_t i = 0; i < old; i++)
                for (Decl* d = from[i]; d;) { Decl* nx = d->hnext; d->hnext = s->tab[d->name->hash & (s->cap - 1)]; s->tab[d->name->hash & (s->cap - 1)] = d; d = nx; }
        }
        Decl* d = make<Decl>();
        d->k = k; d->name = n; d->scope = s; d->tok = tok;
        Decl** slot = &s->tab[n->hash & (s->cap - 1)];
        for (Decl** q = slot; *q; q = &(*q)->hnext)
            if ((*q)->name == n) { d->next = *q; d->hnext = (*q)->hnext; (*q)->hnext = nullptr; *q = d; return d; }
        d->hnext = *slot; *slot = d;
        s->n++;
        return d;
    }
    __device__ __noinline__ Decl* find_in_class(Class* c, Name* n, int depth = 0) {
        complete(c);
        if (Decl* d = find(c->scope, n)) return d;
        for (uint32_t i = 0; i < c->nfields && depth < 16; i++) if (c->fields[i]->is_base) if (Decl* d = find_in_class(c->fields[i]->t->cls, n, depth + 1)) return d;
        return nullptr;
    }
    // Its own names and those of its inline namespaces
    __device__ __noinline__ Decl* find_own(Scope* s, Name* n, int depth = 0) {
        Decl* d = find(s, n);
        for (uint32_t i = 0; i < s->nused && depth < 8; i++) if (s->used[i]->inline_ns && s->used[i]->parent == s) if (Decl* m = find_own(s->used[i], n, depth + 1)) d = d ? merged(d, m) : m;
        return d;
    }
    // ns::n; what `using namespace` shows counts only if there is nothing else
    __device__ __noinline__ Decl* find_in_ns(Scope* s, Name* n, int depth = 0) {
        Decl* d = find_own(s, n);
        if (d) return d;
        for (uint32_t i = 0; i < s->nused && depth < 8; i++) if (Decl* m = find_in_ns(s->used[i], n, depth + 1)) d = d ? merged(d, m) : m;
        return d;
    }
    __device__ static Decl* as_type(Decl* d) { while (d && d->k != D_TYPE && !(d->k == D_TEMPLATE && d->tm->k != 0) && d->k != D_NS) d = d->next; return d; }
    // `using namespace` shows the names as if they were in the innermost namespace around both
    struct Visible { Scope *ns[64], *in[64]; uint32_t n; };
    __device__ __noinline__ static void make_visible(Visible& all, Scope* from, Scope* s, int depth) {   // the directives of s, as if written in `from`
        for (uint32_t i = 0; i < s->nused && depth < 8; i++) {
            Scope *u = s->used[i], *in = from;
            for (;; in = in->parent) {
                if (in->k != S_NS) continue;
                Scope* q = u;
                while (q && q != in) q = q->parent;
                if (q || !in->parent) break;
            }
            bool known = all.n == 64;
            for (uint32_t k = 0; k < all.n && !known; k++) known = all.ns[k] == u && all.in[k] == in;
            if (known) continue;
            all.ns[all.n] = u; all.in[all.n++] = in;
            make_visible(all, from, u, depth + 1);
        }
    }
    // The functions of both
    __device__ __noinline__ Decl* merged(Decl* a, Decl* b) {
        auto function = [](Decl* d) { return d->k == D_FUNC || (d->k == D_TEMPLATE && d->tm->k == 0); };
        if (a == b || !function(a) || !function(b)) return a;
        Decl *first = nullptr, *last = nullptr;
        for (int k = 0; k < 2; k++) for (Decl* d = k ? b : a; d; d = d->next) {
            bool twice = false;
            for (Decl* o = first; o && !twice; o = o->next) twice = o->k == d->k && o->fn == d->fn && o->tm == d->tm && o->t == d->t;
            if (twice) continue;
            Decl* c = make<Decl>();
            *c = *d; c->next = nullptr;
            if (last) last->next = c; else first = c;
            last = c;
        }
        return first;
    }
    // `want_type`: struct stat and the function stat
    __device__ __noinline__ Decl* lookup(Name* n, bool want_type = false) {
        Visible all;
        all.n = 0;
        for (Scope* s = sc; s; s = s->parent) {
            if (s->nused && s->k != S_CLASS) make_visible(all, s, s, 0);
            Decl* d = s->k == S_CLASS ? (s->cls->completing ? find_while_open(s->cls, n) : find_in_class(s->cls, n)) : find(s, n);
            if (s->k == S_NS) for (uint32_t i = 0; i < all.n; i++) if (all.in[i] == s) if (Decl* m = find(all.ns[i], n)) d = d ? merged(d, m) : m;
            if (d && want_type) d = as_type(d);
            else if (d && d->k == D_TYPE && d->next && !d->t->dep) { Decl* o = d; while (o && o->k == D_TYPE) o = o->next; if (o && s->k != S_PARAMS) d = o; }
            if (d) return d;
        }
        return nullptr;
    }
    __device__ __noinline__ Decl* find_while_open(Class* c, Name* n) {
        if (Decl* d = find(c->scope, n)) return d;
        for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) if (Decl* d = find_in_class(c->fields[i]->t->cls, n)) return d;
        return nullptr;
    }
    __device__ Decl* find_member_of(Scope* s, Name* n) { return s->k == S_CLASS ? (s->cls->completing ? find_while_open(s->cls, n) : find_in_class(s->cls, n)) : find_in_ns(s, n); }

    __device__ static Class* class_around(Scope* s) { while (s && s->k != S_CLASS) s = s->parent; return s ? s->cls : nullptr; }

#include "gpu_cxx_decl.cuh"
#include "gpu_cxx_expr.cuh"
#include "gpu_cxx_stmt.cuh"
#include "gpu_cxx_eval.cuh"
#include "gpu_cxx_emit.cuh"
#include "gpu_cxx_virtual.cuh"
#include "gpu_cxx_throw.cuh"
#include "gpu_cxx_kernel.cuh"

    __device__ __noinline__ void run(const char* text, uint32_t len, char* memory, uint64_t memory_cap, bool without_exceptions, Result* r) {
        no_exceptions = without_exceptions; open_region = last_region = -1;
        mem = memory; used = 0; cap = memory_cap; res = r; src = text; src_len = len; pack_at = -1;
        cap_names = 1u << 16; names = make<Name*>(cap_names);
        cap_ttab = 1u << 16; ttab = make<Type*>(cap_ttab);
        for (uint8_t k = TY_VOID; k <= TY_NULLPTR; k++) { Type w{}; w.k = k; basic[k] = make_type(w); }
        { Type w{}; w.k = TY_AUTO; t_auto = make_type(w); w.n = 1; t_auto_as_is = make_type(w); w.n = 0; w.k = TY_DEP; t_dep = make_type(w); }
        keywords();
        tokenize();
        if (bad()) return;
        global = sc = new_scope(S_NS, nullptr);
        prelude();
        p = 1;
        while (p < ntoks && !bad()) declaration();
        check_all();
        if (!bad()) write_all();
    }
};

}  // namespace cxx
