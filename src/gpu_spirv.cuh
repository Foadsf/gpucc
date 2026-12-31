#pragma once
// SPIR-V for kernels in OpenCL C: from the tokens of a function straight to SPIR-V, one thread per file.
//
// Two kinds of modules:
//   OpenCL            real pointers (Physical64), size_t has 64 bits
//   Vulkan and OpenGL no pointers in SPIR-V 1.0: a pointer is a buffer, known when compiling, and an index at run time.
//                     Buffers are descriptors, the other arguments are one block. size_t has 32 bits.
//
// Every C variable is an OpVariable; the driver's optimizer turns them into registers. Control flow is structured,
// as shaders need it. All integer types are written without a sign, which OpenCL demands and the others allow.
#include "common.cuh"
#include "gpu_types.cuh"
#include "gpu_decl_pass.cuh"

enum SpvTarget : uint8_t { SPV_OPENCL = 0, SPV_VULKAN = 1, SPV_OPENGL = 2 };

enum SpvOp : uint16_t {
    OP_UNDEF = 1, OP_SOURCE = 3, OP_NAME = 5, OP_EXTENSION = 10, OP_EXT_IMPORT = 11, OP_EXT_INST = 12, OP_MEMORY_MODEL = 14, OP_ENTRY = 15,
    OP_EXEC_MODE = 16, OP_CAPABILITY = 17, OP_T_VOID = 19, OP_T_BOOL = 20, OP_T_INT = 21, OP_T_FLOAT = 22, OP_T_VECTOR = 23, OP_T_ARRAY = 28,
    OP_T_RTARRAY = 29, OP_T_STRUCT = 30, OP_T_POINTER = 32, OP_T_FUNCTION = 33, OP_C_TRUE = 41, OP_C_FALSE = 42, OP_CONSTANT = 43,
    OP_C_COMPOSITE = 44, OP_C_NULL = 46, OP_SPEC_CONSTANT = 50, OP_SPEC_COMPOSITE = 51, OP_FUNCTION = 54, OP_PARAMETER = 55, OP_FUNCTION_END = 56,
    OP_CALL = 57, OP_VARIABLE = 59, OP_LOAD = 61, OP_STORE = 62, OP_COPY_SIZED = 64, OP_CHAIN = 65, OP_PTR_CHAIN = 70, OP_DECORATE = 71, OP_MEMBER_DECORATE = 72,
    OP_EXTRACT_DYNAMIC = 77, OP_SHUFFLE = 79, OP_CONSTRUCT = 80, OP_EXTRACT = 81, OP_F_TO_U = 109, OP_F_TO_S = 110, OP_S_TO_F = 111, OP_U_TO_F = 112,
    OP_U_CONVERT = 113, OP_S_CONVERT = 114, OP_F_CONVERT = 115, OP_PTR_TO_U = 117, OP_U_TO_PTR = 120, OP_BITCAST = 124, OP_S_NEGATE = 126,
    OP_F_NEGATE = 127, OP_I_ADD = 128, OP_F_ADD = 129, OP_I_SUB = 130, OP_F_SUB = 131, OP_I_MUL = 132, OP_F_MUL = 133, OP_U_DIV = 134, OP_S_DIV = 135,
    OP_F_DIV = 136, OP_U_MOD = 137, OP_S_REM = 138, OP_F_REM = 140, OP_DOT = 148, OP_U_MUL_EXT = 151, OP_S_MUL_EXT = 152, OP_ANY = 154, OP_ALL = 155, OP_IS_NAN = 156,
    OP_IS_INF = 157, OP_L_EQUAL = 164, OP_L_NOT_EQUAL = 165, OP_L_OR = 166, OP_L_AND = 167, OP_L_NOT = 168, OP_SELECT = 169, OP_I_EQ = 170, OP_I_NE = 171,
    OP_U_GT = 172, OP_S_GT = 173, OP_U_GE = 174, OP_S_GE = 175, OP_U_LT = 176, OP_S_LT = 177, OP_U_LE = 178, OP_S_LE = 179, OP_F_EQ = 180, OP_F_NE = 182,
    OP_FU_NE = 183, OP_F_LT = 184, OP_F_GT = 186, OP_F_LE = 188, OP_F_GE = 190, OP_SHR = 194, OP_SAR = 195, OP_SHL = 196, OP_OR = 197, OP_XOR = 198,
    OP_AND = 199, OP_NOT = 200, OP_BIT_COUNT = 205, OP_CONTROL_BARRIER = 224, OP_MEMORY_BARRIER = 225, OP_A_EXCHANGE = 229, OP_A_CMP_EXCHANGE = 230,
    OP_A_INC = 232, OP_A_DEC = 233, OP_A_ADD = 234, OP_A_SUB = 235, OP_A_S_MIN = 236, OP_A_U_MIN = 237, OP_A_S_MAX = 238, OP_A_U_MAX = 239,
    OP_A_AND = 240, OP_A_OR = 241, OP_A_XOR = 242, OP_PHI = 245, OP_LOOP_MERGE = 246, OP_SELECTION_MERGE = 247, OP_LABEL = 248, OP_BRANCH = 249,
    OP_BRANCH_IF = 250, OP_SWITCH = 251, OP_RETURN = 253, OP_RETURN_VALUE = 254, OP_UNREACHABLE = 255
};

enum SpvClass : uint8_t { SC_CONSTANT = 0, SC_INPUT = 1, SC_UNIFORM = 2, SC_LOCAL = 4, SC_GLOBAL = 5, SC_PRIVATE = 6, SC_FUNCTION = 7, SC_PUSH = 9 };
enum SpvCap : uint8_t { CAP_SHADER, CAP_KERNEL, CAP_ADDRESSES, CAP_VECTOR16, CAP_INT8, CAP_INT16, CAP_INT64, CAP_FLOAT64, CAP_STORE8, CAP_STORE16, CAP_PUSH8, CAP_PUSH16, CAP_ATOMIC64, CAP_FLOAT16_BUFFER, CAP_COUNT };
enum SpvBuiltin : uint8_t { BI_NUM_GROUPS, BI_GROUP_SIZE, BI_GROUP_ID, BI_LOCAL_ID, BI_GLOBAL_ID, BI_WORK_DIM, BI_GLOBAL_SIZE, BI_GLOBAL_OFFSET, BI_COUNT };

struct SpvBuf {
    uint32_t* w;
    uint32_t  n, cap;
    __device__ __forceinline__ void put(uint32_t v) { if (n < cap) w[n] = v; n++; }
};

// What a pointer points into, for modules without real pointers
struct SpvRoot {
    uint32_t base;     // OpVariable, parameter or access chain
    uint32_t elem;     // type of the objects there
    uint32_t var;      // type of the variable, if that is an array
    uint8_t  mode;     // 0: base is the one object, 1: base is an array of them, 2: base is a block with an array of them
    uint8_t  cls;      // SpvClass
    uint8_t  laid;     // has the explicit layout of a buffer
    uint8_t  whole;    // base is a variable or parameter, not a part of one
};

struct SpvVal2 { SpvRoot root; uint32_t index; int64_t num; bool con, known; };

enum SpvValKind : uint8_t { V_VOID = 0, V_VALUE, V_PLACE, V_PTR };

struct SpvVal {
    uint32_t id = 0;       // of the value; of the address for V_PLACE; of the index for V_PTR
    uint32_t tid = TID_VOID;
    uint32_t mem = 0;      // V_PLACE: type of the object in memory, tid except behind casts of pointers and with swizzles
    int64_t  num = 0;      // if con
    SpvRoot  root{};       // V_PTR
    uint8_t  kind = V_VOID;
    bool     con = false;  // integer constant
    bool     truth = false; // id is an OpTypeBool, although the type is int or bool
    uint8_t  cls = SC_FUNCTION;
    uint8_t  laid = 0;
    uint8_t  whole = 0;
    uint8_t  nsw = 0;      // components of a vector that the place consists of
    uint8_t  sw[16];
    uint32_t slot = 0;     // V_PLACE of a pointer in a SYCL kernel, see gpu_spirv_sycl.cuh
    // V_PLACE that is an element of a buffer or array: which one
    SpvVal2  at{};
};

static constexpr uint32_t SPV_LOCALS = 1024, SPV_TYPEDEFS = 128, SPV_SCOPES = 128, SPV_FUNCS = 4096, SPV_ARGS = 32, SPV_STRUCTS = 1024;
static constexpr uint32_t SPV_HASH = 65536, SPV_CASES = 512, SPV_CALLS = 16384, SPV_GLOBALS = 1024, SPV_AS = 1024;
static constexpr uint32_t SPV_FIELDS = 32768, SPV_KNOWN = 4096;
static constexpr int SPV_DEPTH = 160;

struct SpvLocal { uint32_t id; SpvRoot root; uint8_t cls, laid, is_ptr, set; uint32_t slot; };
struct SpvFunc  { uint32_t job, id; SpvRoot roots[SPV_ARGS]; };
struct SpvStruct { uint32_t fields, count, laid, id; };
struct SpvGlobal { uint32_t sym, id; };
struct SpvKnown  { uint64_t key; uint32_t tid; uint8_t state; };   // the type of a pointer variable or result in a SYCL kernel; 1 a guess, 2 corrected, 3 from the first value

struct SpvScratch {
    DeclScratch       dscr;
    LocalVar          locals[SPV_LOCALS];      // as the constant evaluator wants them
    SpvLocal          more[SPV_LOCALS];
    int16_t           local_hash[256];
    LocalTypedefEntry typedefs[SPV_TYPEDEFS];
    uint32_t          scope_locals[SPV_SCOPES], scope_typedefs[SPV_SCOPES];
    SpvFunc           funcs[SPV_FUNCS];
    SpvStruct         structs[SPV_STRUCTS];
    SpvGlobal         globals[SPV_GLOBALS];
    uint32_t          calls[SPV_CALLS];        // caller << 16 | callee
    uint32_t          level[SPV_FUNCS];
    uint32_t          interned[SPV_HASH];      // position in `types` plus one
    uint32_t          as_key[SPV_AS], as_tid[SPV_AS];
    uint8_t           member_state[SPV_FIELDS]; // SYCL: 0 not seen, 1 the address space is a guess, 2 it is not
    SpvKnown          known[SPV_KNOWN];
};

__device__ __forceinline__ constexpr uint64_t spv_h(const char* s) { return decl_fnv1a_cstr(s); }

struct SpvCompiler {
    const TokenStreamSoA* ts;
    TuEnv*      env;
    SpvScratch* sc;
    FuncJob*    jobs;
    uint32_t    num_jobs;
    uint32_t    tu_start;
    uint8_t     target;
    TokCursor   cur;

    SpvBuf names, decos, types, funcs, body, vars, entries, modes;
    uint32_t next_id;
    uint32_t ext;                      // OpExtInstImport
    uint32_t caps;                     // 1 << SpvCap
    uint32_t builtin[BI_COUNT];
    uint32_t size_vector, own_size;    // WorkgroupSize of shaders, and of the kernel being compiled if it says it
    uint32_t num_funcs, num_structs, num_globals, num_calls, num_specs;
    uint8_t  sized;                    // 1: kernels say their group size, 2: they do not, 4: not all have the same
    bool     pushed;                   // the types are for push constants
    uint8_t  wants_double;             // 1.0 is a double: the file uses the type
    bool     sycl;                     // see gpu_spirv_sycl.cuh
    uintptr_t stack_floor;             // see gpu_stack.cuh
    uint32_t doubt, doubt_job;         // there: a token
    uint64_t own_key;                  // of the function being compiled
    uint32_t ret_slot;
    int64_t  group_size[3];

    uint32_t func;                     // being compiled
    uint32_t ret_tid;
    uint32_t block;                    // label of the current block
    bool     dead;                     // the current block has ended
    uint32_t num_locals, num_typedefs, num_scopes;
    uint32_t brk, cont;                // where break and continue go, 0 outside
    uint32_t sw_first, sw_count, sw_default; // cases of the innermost switch
    uint32_t num_cases;
    uint32_t case_tok[SPV_CASES], case_label[SPV_CASES];
    int64_t  case_val[SPV_CASES];
    uint32_t error_tok;
    uint32_t job_now;                  // that errors belong to
    int32_t  error;

    __device__ bool shader() const { return target != SPV_OPENCL; }
    __device__ const TypeRec& ty(uint32_t tid) const { return env->types[tid]; }
    __device__ __noinline__ void fail(uint32_t code, uint32_t tok = UINT32_MAX) {
        if (error) return;
        error = (int32_t)code;
        error_tok = tok == UINT32_MAX ? cur.pos : tok;
    }
    __device__ LocalTypedefTable tables() const {
        LocalTypedefTable t;
        t.entries = sc->typedefs; t.count = num_typedefs; t.locals = sc->locals; t.local_hash = sc->local_hash; t.env = env;
        return t;
    }

    // ---- instructions
    template <typename... A> __device__ static void emit(SpvBuf& b, uint32_t op, A... a) {
        const uint32_t w[] = {0u, (uint32_t)a...};
        b.put(op | (uint32_t)(sizeof...(A) + 1) << 16);
        for (uint32_t i = 1; i <= sizeof...(A); i++) b.put(w[i]);
    }
    __device__ void begin(uint32_t label) { emit(body, OP_LABEL, label); block = label; dead = false; }
    __device__ void alive() { if (dead) begin(next_id++); }  // nothing gets here, but it has to be in a block
    template <typename... A> __device__ void op(uint32_t o, A... a) { alive(); emit(body, o, a...); }
    template <typename... A> __device__ uint32_t val(uint32_t o, uint32_t type, A... a) { alive(); const uint32_t id = next_id++; emit(body, o, type, id, a...); return id; }
    // C++ leaves open which argument is evaluated first, but the module must not depend on the compiler of gpucc. So of the
    // arguments of a call, one at most writes instructions.
    __device__ __noinline__ uint32_t opposite(uint32_t truth) { return val(OP_L_NOT, t_bool(), truth); }
    __device__ __noinline__ uint32_t not_zero(uint32_t id, uint32_t tid) { const uint32_t zero = number(tid, 0); return val(OP_I_NE, t_bool(), id, zero); }
    __device__ void jump(uint32_t label) { if (!dead) emit(body, OP_BRANCH, label); dead = true; }
    __device__ void branch(uint32_t cond, uint32_t yes, uint32_t no) { emit(body, OP_BRANCH_IF, cond, yes, no); dead = true; }

    // An instruction that must be in the module only once. `tag` keeps types with a layout apart from the same without.
    __device__ __noinline__ uint32_t intern(uint32_t o, uint32_t type, const uint32_t* a, uint32_t n, uint32_t tag = 0, bool* is_new = nullptr) {
        uint32_t h = o * 31u + type * 7919u + tag * 104729u;
        for (uint32_t i = 0; i < n; i++) h = h * 16777619u ^ a[i];
        h ^= h >> 15;
        const uint32_t skip = type ? 3u : 2u;  // words before the operands
        for (uint32_t k = 0; k < SPV_HASH; k++) {
            uint32_t& slot = sc->interned[(h + k) & (SPV_HASH - 1u)];
            if (slot == 0) {
                const uint32_t id = next_id++;
                types.put(tag);  // taken out again when the module is written
                slot = types.n + 1u;
                types.put(o | (n + skip) << 16);
                if (type) types.put(type);
                types.put(id);
                for (uint32_t i = 0; i < n; i++) types.put(a[i]);
                if (types.n > types.cap) { fail(FE_SPV_LARGE); slot = 0; }
                if (is_new) *is_new = true;
                return id;
            }
            const uint32_t* w = types.w + slot - 1u;
            if (w[0] != (o | (n + skip) << 16) || w[-1] != tag || (type && w[1] != type)) continue;
            uint32_t i = 0;
            while (i < n && w[skip + i] == a[i]) i++;
            if (i == n) return w[skip - 1u];
        }
        fail(FE_SPV_LARGE);
        return 1;
    }
    template <typename... A> __device__ uint32_t type_op(uint32_t o, A... a) { const uint32_t w[] = {(uint32_t)a..., 0u}; return intern(o, 0, w, sizeof...(A)); }
    __device__ void cap(SpvCap c) { caps |= 1u << c; }
    __device__ __noinline__ void string(SpvBuf& b, const char* s, uint32_t len) {
        for (uint32_t i = 0; i <= len; i += 4) {
            uint32_t w = 0;
            for (uint32_t k = 0; k < 4; k++) if (i + k < len) w |= (uint32_t)(uint8_t)s[i + k] << (8 * k);
            b.put(w);
        }
    }

    // ---- types
    __device__ uint32_t t_bool(uint32_t n = 1) { const uint32_t b = type_op(OP_T_BOOL); return n > 1 ? type_op(OP_T_VECTOR, b, n) : b; }
    __device__ __noinline__ uint32_t t_int(uint32_t bytes) {
        if (bytes == 8) cap(CAP_INT64); else if (bytes == 2) cap(CAP_INT16); else if (bytes == 1) cap(CAP_INT8);
        return type_op(OP_T_INT, bytes * 8u, 0u);
    }
    // All integers are declared without a sign, and the instruction says how it takes them. NVIDIA's OpenGL goes by the type
    // for some instructions, so there an int is given to them with a sign.
    __device__ bool wants_sign(uint32_t tid) const { return target == SPV_OPENGL && ty_is_int(ty(lane_tid(tid))) && ty(lane_tid(tid)).size == 4; }
    __device__ __noinline__ uint32_t t_signed(uint32_t tid) {
        const uint32_t lane = type_op(OP_T_INT, 32u, 1u);
        return lanes(tid) > 1 ? type_op(OP_T_VECTOR, lane, lanes(tid)) : lane;
    }
    __device__ __noinline__ uint32_t with_sign(uint32_t tid, uint32_t id) { return wants_sign(tid) ? val(OP_BITCAST, t_signed(tid), id) : id; }
    // An instruction with a signed result
    __device__ __noinline__ uint32_t signed_val(uint32_t o, uint32_t tid, uint32_t id) { return wants_sign(tid) ? val(OP_BITCAST, t_mem(tid), val(o, t_signed(tid), id)) : val(o, t_mem(tid), id); }
    __device__ uint32_t size_tid() const { return shader() ? TID_U32 : TID_U64; }
    __device__ uint32_t lanes(uint32_t tid) const { return ty(tid).kind == TY_VEC ? ty(tid).array_len : 1u; }
    __device__ uint32_t lane_tid(uint32_t tid) const { return ty(tid).kind == TY_VEC ? ty(tid).base : tid; }
    __device__ uint32_t with_lanes(uint32_t lane, uint32_t n) { return n > 1 ? tu_vec_tid(plain(lane), n) : plain(lane); }
    // The type without address space; the ones that arithmetic is for have fixed numbers.
    __device__ __noinline__ uint32_t plain(uint32_t tid) const {
        const TypeRec& t = ty(tid);
        if (t.kind == TY_ENUM) return t.is_unsigned ? TID_U32 : TID_I32;
        if (t.kind >= TY_BOOL && t.kind <= TY_F64) return TID_BOOL + (t.kind - TY_BOOL);
        if (t.kind == TY_VEC) return tu_vec_tid(plain(t.base), t.array_len);
        return tid;
    }
    __device__ static uint8_t class_of(uint8_t as) { return as == AS_GLOBAL ? SC_GLOBAL : as == AS_CONSTANT ? SC_CONSTANT : as == AS_LOCAL ? SC_LOCAL : SC_FUNCTION; }
    __device__ static uint8_t space_of(uint8_t cls) {
        return cls == SC_GLOBAL || cls == SC_UNIFORM ? AS_GLOBAL : cls == SC_CONSTANT ? AS_CONSTANT : cls == SC_LOCAL ? AS_LOCAL : 0;
    }
    // The type with the address space of a storage class
    __device__ __noinline__ uint32_t in_space(uint32_t tid, uint8_t cls) {
        const uint8_t as = space_of(cls);
        if (as == 0 || ty(tid).addr_space == as) return tid;
        const uint32_t key = tid * 8u + as;
        for (uint32_t k = 0; k < SPV_AS; k++) {
            const uint32_t at = (key * 2654435761u + k) % SPV_AS;
            if (sc->as_key[at] == key) return sc->as_tid[at];
            if (sc->as_key[at] == 0) { sc->as_key[at] = key; return sc->as_tid[at] = tu_make_addr_space(*env, tid, as); }
        }
        return tu_make_addr_space(*env, tid, as);
    }
    __device__ uint32_t pointer_to(uint32_t tid, uint8_t cls) { return tu_make_ptr(*env, in_space(tid, cls)); }
    __device__ uint32_t t_pointer(uint32_t type, uint8_t cls) { return type_op(OP_T_POINTER, cls, type); }

    __device__ static bool is_union(const TypeRec& t) { return t.kind == TY_UNION; }
    __device__ static bool is_record(const TypeRec& t) { return t.kind == TY_STRUCT || t.kind == TY_UNION; }
    __device__ __noinline__ uint32_t natural_align(uint32_t tid, int depth = 0) const {
        const TypeRec& t = ty(tid);
        if (depth > 32) return 1;
        if (t.kind == TY_ARRAY) return natural_align(t.base, depth + 1);
        if (!is_record(t)) return t.size ? t.size : 1;
        uint32_t al = 1;
        for (uint32_t i = 0; i < t.members_count && !t.is_packed; i++) {
            const uint32_t a = natural_align(env->fields[t.members_start + i].type_id, depth + 1);
            if (a > al) al = a;
        }
        return al;
    }
    // The type of a value; bool is OpTypeBool only as SpvVal::truth.
    __device__ __noinline__ uint32_t t_mem(uint32_t tid, bool laid = false, int depth = 0) {
        const TypeRec t = ty(tid);
        if (depth > 32) { fail(FE_DEEP); return 1; }
        switch (t.kind) {
            case TY_VOID: return type_op(OP_T_VOID);
            case TY_BOOL:
                if (laid) { fail(FE_SPV_TYPE); return 1; }
                return t_int(shader() ? 4 : 1);
            case TY_I8: case TY_U8: case TY_I16: case TY_U16:
                if (laid) cap(t.size == 1 ? (pushed ? CAP_PUSH8 : CAP_STORE8) : pushed ? CAP_PUSH16 : CAP_STORE16);
                return t_int(t.size);
            case TY_I32: case TY_U32: case TY_I64: case TY_U64: return t_int(t.size);
            case TY_ENUM: return t_int(4);
            case TY_F32: return type_op(OP_T_FLOAT, 32u);
            case TY_F64: cap(CAP_FLOAT64); return type_op(OP_T_FLOAT, 64u);
            case TY_VEC:
                if (t.array_len > 4) { cap(CAP_VECTOR16); if (shader()) { fail(FE_SPV_VECTOR); return 1; } }
                return type_op(OP_T_VECTOR, t_mem(t.base, laid, depth + 1), t.array_len);
            case TY_PTR:
                if (shader()) { fail(FE_SPV_POINTER); return 1; }
                return t_pointer(ty(t.base).kind == TY_VOID ? t_int(1) : t_mem(t.base, false, depth + 1), class_of(ty(t.base).addr_space));
            case TY_ARRAY: {
                if (t.is_vla || !t.is_complete || t.array_len == 0) { fail(FE_VLA); return 1; }
                const uint32_t w[2] = {t_mem(t.base, laid, depth + 1), number(TID_U32, t.array_len)};
                bool fresh = false;
                const uint32_t id = intern(OP_T_ARRAY, 0, w, 2, laid ? ty(t.base).size : 0, &fresh);
                if (fresh && laid) emit(decos, OP_DECORATE, id, 6u, ty(t.base).size);
                return id;
            }
            case TY_STRUCT: case TY_UNION: {
                ensure_type_complete(*env, ts, tid, &sc->dscr, 0);
                const TypeRec s = ty(tid);
                if (sycl) settle_members(s);
                if (!s.is_complete || s.members_count == 0 || s.members_count > 250) { fail(FE_SPV_TYPE); return 1; }
                for (uint32_t i = 0; i < num_structs; i++)
                    if (sc->structs[i].fields == s.members_start && sc->structs[i].count == s.members_count && sc->structs[i].laid == (laid ? 1u : 0u)) return sc->structs[i].id;
                uint32_t m[250], end = 0;
                if (is_union(s)) {  // its bytes; a member is another view of them
                    if (shader()) { fail(FE_SPV_TYPE); return 1; }
                    const uint32_t al = s.is_packed ? 1 : natural_align(tid), w[2] = {t_int(al), number(TID_U32, s.size / al)};
                    const uint32_t bytes = intern(OP_T_ARRAY, 0, w, 2), id = next_id++;
                    types.put(0); types.put(OP_T_STRUCT | 3u << 16); types.put(id); types.put(bytes);
                    if (num_structs < SPV_STRUCTS) sc->structs[num_structs++] = {s.members_start, s.members_count, laid ? 1u : 0u, id};
                    else fail(FE_SPV_LARGE);
                    return id;
                }
                for (uint32_t i = 0; i < s.members_count; i++) {
                    const FieldRec& f = env->fields[s.members_start + i];
                    if (f.bit_width) { fail(FE_SPV_TYPE); return 1; }
                    m[i] = t_mem(stored_type(f.type_id), laid, depth + 1);
                    // OpenCL places the members itself, by the size of their types.
                    const uint32_t al = s.is_packed ? 1 : natural_align(f.type_id);
                    end = (end + al - 1) & ~(al - 1);
                    if (!shader() && end != f.offset) { fail(FE_SPV_TYPE); return 1; }
                    end += ty(f.type_id).size;
                }
                const uint32_t id = next_id++;
                types.put(0);
                types.put(OP_T_STRUCT | (s.members_count + 2u) << 16);
                types.put(id);
                for (uint32_t i = 0; i < s.members_count; i++) types.put(m[i]);
                if (laid) for (uint32_t i = 0; i < s.members_count; i++) emit(decos, OP_MEMBER_DECORATE, id, i, 35u, env->fields[s.members_start + i].offset);
                else if (s.is_packed && !shader()) emit(decos, OP_DECORATE, id, 10u);
                if (num_structs < SPV_STRUCTS) sc->structs[num_structs++] = {s.members_start, s.members_count, laid ? 1u : 0u, id};
                else fail(FE_SPV_LARGE);
                return id;
            }
            default: fail(FE_SPV_TYPE); return 1;
        }
    }

    // ---- constants
    __device__ __noinline__ uint32_t number(uint32_t tid, int64_t v) {
        const uint32_t size = ty(tid).kind == TY_ENUM ? 4 : ty(tid).kind == TY_BOOL ? (shader() ? 4 : 1) : ty(tid).size, type = t_mem(tid);
        uint32_t w[2] = {(uint32_t)v, (uint32_t)((uint64_t)v >> 32)};
        if (size == 1) w[0] &= 0xFFu; else if (size == 2) w[0] &= 0xFFFFu;
        return intern(OP_CONSTANT, type, w, size == 8 ? 2 : 1);
    }
    __device__ uint32_t real(uint32_t tid, double v) {
        uint32_t w[2] = {0, 0};
        if (ty(tid).kind == TY_F64) { memcpy(w, &v, 8); return intern(OP_CONSTANT, t_mem(tid), w, 2); }
        const float f = (float)v;
        memcpy(w, &f, 4);
        return intern(OP_CONSTANT, t_mem(tid), w, 1);
    }
    __device__ uint32_t null_of(uint32_t type) { return intern(OP_C_NULL, type, nullptr, 0); }
    // The number in every component
    __device__ __noinline__ uint32_t splat_number(uint32_t tid, double v) {
        const uint32_t lane = lane_tid(tid), n = lanes(tid);
        const uint32_t one = ty_is_float(ty(lane)) ? real(lane, v) : number(lane, (int64_t)v);
        if (n == 1) return one;
        uint32_t w[16];
        for (uint32_t i = 0; i < n; i++) w[i] = one;
        return intern(OP_C_COMPOSITE, t_mem(tid), w, n);
    }
    __device__ __noinline__ uint32_t splat_integer(uint32_t tid, int64_t v) {
        const uint32_t n = lanes(tid), one = number(lane_tid(tid), v);
        uint32_t w[16];
        for (uint32_t i = 0; i < n; i++) w[i] = one;
        return n == 1 ? one : intern(OP_C_COMPOSITE, t_mem(tid), w, n);
    }
    __device__ SpvVal value(uint32_t tid, uint32_t id) { SpvVal v; v.kind = V_VALUE; v.tid = tid; v.id = id; return v; }
    __device__ SpvVal truth(uint32_t id) { SpvVal v = value(TID_I32, id); v.truth = true; return v; }
    __device__ __noinline__ SpvVal integer(uint32_t tid, int64_t n) {
        SpvVal v = value(tid, 0);
        const TypeRec& t = ty(tid);
        if (t.size == 1) n = t.is_unsigned ? (int64_t)(uint8_t)n : (int64_t)(int8_t)n;
        else if (t.size == 2) n = t.is_unsigned ? (int64_t)(uint16_t)n : (int64_t)(int16_t)n;
        else if (t.size == 4) n = t.is_unsigned ? (int64_t)(uint32_t)n : (int64_t)(int32_t)n;
        v.con = true; v.num = n;
        v.id = number(tid, n);
        return v;
    }
    // The bytes that the declaration pass wrote for a global variable, as a constant
    __device__ __noinline__ uint32_t constant_at(uint32_t tid, uint32_t off, int depth = 0) {
        const TypeRec t = ty(tid);
        if (depth > 32 || off + t.size > env->data_cap) { fail(FE_DEEP); return 1; }
        const uint8_t* d = env->data + off;
        if (t.kind == TY_F32) { float f; memcpy(&f, d, 4); return real(TID_F32, f); }
        if (t.kind == TY_F64) { double f; memcpy(&f, d, 8); return real(TID_F64, f); }
        if (ty_is_int(t)) { int64_t v = 0; memcpy(&v, d, t.size); return number(plain(tid), v); }
        bool zero = true;
        for (uint32_t i = 0; i < t.size && zero; i++) zero = d[i] == 0;
        const uint32_t type = t_mem(tid);
        if (zero && t.kind != TY_VEC) return null_of(type);
        const uint32_t n = t.kind == TY_STRUCT ? t.members_count : t.array_len;
        if (!is_record(t) && t.kind != TY_ARRAY && t.kind != TY_VEC) { fail(FE_SPV_TYPE); return 1; }
        if (n > 65000u) { fail(FE_SPV_LARGE); return 1; }
        if (is_union(t)) {
            if (shader()) { fail(FE_SPV_TYPE); return 1; }
            const uint32_t al = t.is_packed ? 1 : natural_align(tid), count = t.size / al, start = body.n;
            const uint32_t lane = al == 1 ? TID_U8 : al == 2 ? TID_U16 : al == 4 ? TID_U32 : TID_U64;
            for (uint32_t i = 0; i < count; i++) body.put(constant_at(lane, off + i * al, depth + 1));
            uint32_t w[2] = {t_int(al), number(TID_U32, count)}, id = 1;
            if (body.n <= body.cap) id = intern(OP_C_COMPOSITE, intern(OP_T_ARRAY, 0, w, 2), body.w + start, count);
            else fail(FE_SPV_LARGE);
            body.n = start;
            return intern(OP_C_COMPOSITE, type, &id, 1);
        }
        // The parts first; their numbers wait behind the body of the current function.
        const uint32_t at = body.n;
        for (uint32_t i = 0; i < n; i++) {
            const FieldRec* f = t.kind == TY_STRUCT ? &env->fields[t.members_start + i] : nullptr;
            const uint32_t id = constant_at(f ? f->type_id : t.base, off + (f ? f->offset : i * ty(t.base).size), depth + 1);
            body.put(id);
        }
        uint32_t id = 1;
        if (body.n <= body.cap) id = intern(OP_C_COMPOSITE, type, body.w + at, n);
        else fail(FE_SPV_LARGE);
        body.n = at;
        return id;
    }

    // ---- memory
    __device__ __noinline__ uint32_t chain(uint32_t base, uint32_t tid, uint8_t cls, bool laid, uint32_t a, uint32_t b = 0) {
        const uint32_t type = t_pointer(t_mem(tid, laid), cls);
        return b ? val(OP_CHAIN, type, base, a, b) : val(OP_CHAIN, type, base, a);
    }
    __device__ SpvVal place(uint32_t id, uint32_t tid, uint8_t cls, bool laid, bool whole = false) {
        SpvVal v; v.kind = V_PLACE; v.id = id; v.tid = v.mem = tid; v.cls = cls; v.laid = laid; v.whole = whole;
        return v;
    }
    // A variable of this function that has no name
    __device__ __noinline__ uint32_t variable(uint32_t tid) {
        const uint32_t type = t_pointer(t_mem(tid), SC_FUNCTION), id = next_id++;
        emit(vars, OP_VARIABLE, type, id, (uint32_t)SC_FUNCTION);
        return id;
    }
    // The same struct or array with another layout
    __device__ __noinline__ uint32_t relayout(uint32_t id, uint32_t tid, bool from, bool to, int depth = 0) {
        if (from == to || t_mem(tid, from) == t_mem(tid, to)) return id;
        const TypeRec t = ty(tid);
        const uint32_t n = t.kind == TY_STRUCT ? t.members_count : t.array_len;
        if (n > 250 || depth > 16) { fail(FE_SPV_LARGE); return id; }
        uint32_t part[250];
        for (uint32_t i = 0; i < n; i++) {
            const uint32_t p = t.kind == TY_STRUCT ? env->fields[t.members_start + i].type_id : t.base;
            part[i] = relayout(val(OP_EXTRACT, t_mem(p, from), id, i), p, from, to, depth + 1);
        }
        alive();
        const uint32_t res = next_id++;
        body.put(OP_CONSTRUCT | (n + 3u) << 16); body.put(t_mem(tid, to)); body.put(res);
        for (uint32_t i = 0; i < n; i++) body.put(part[i]);
        return res;
    }
    __device__ __noinline__ SpvVal shuffle(const SpvVal& v, const uint8_t* sw, uint32_t n) {
        const uint32_t lane = lane_tid(v.tid);
        if (n == 1) return value(plain(lane), val(OP_EXTRACT, t_mem(lane), v.id, sw[0]));
        const uint32_t tid = with_lanes(lane, n), type = t_mem(tid);
        alive();
        const uint32_t id = next_id++;
        body.put(OP_SHUFFLE | (n + 5u) << 16); body.put(type); body.put(id); body.put(v.id); body.put(v.id);
        for (uint32_t i = 0; i < n; i++) body.put(sw[i]);
        return value(tid, id);
    }
    // The value of an expression: reads places, turns arrays into pointers
    __device__ __noinline__ SpvVal rvalue(SpvVal v) {
        if (v.kind != V_PLACE) return v;
        const TypeRec t = ty(v.tid);
        if (t.kind == TY_ARRAY) {
            const uint32_t tid = pointer_to(t.base, v.cls);
            if (!shader()) return value(tid, chain(v.id, t.base, v.cls, false, number(TID_U32, 0)));
            SpvVal p = integer(TID_I32, 0);
            p.kind = V_PTR; p.tid = tid; p.cls = v.cls;
            p.root = {v.id, t.base, v.tid, 1, v.cls, v.laid, v.whole};
            return p;
        }
        if (v.nsw) {
            SpvVal whole = value(plain(v.mem), val(OP_LOAD, t_mem(v.mem, v.laid), v.id));
            return shuffle(whole, v.sw, v.nsw);
        }
        uint32_t id = val(OP_LOAD, t_mem(v.mem, v.laid), v.id);
        if (v.laid && ty_has_parts(ty(v.mem))) id = relayout(id, v.mem, true, false);
        if (t.kind == TY_BOOL) {
            SpvVal b = truth(not_zero(id, v.mem));
            b.tid = TID_BOOL;
            return b;
        }
        const uint32_t tid = plain(v.tid);
        if (t_mem(v.mem) != t_mem(tid)) id = val(OP_BITCAST, t_mem(tid), id);
        return value(tid, id);
    }
    __device__ __noinline__ void store(const SpvVal& to, SpvVal v) {
        if (to.kind != V_PLACE) { fail(FE_ASSIGN); return; }
        if (to.cls == SC_CONSTANT || to.cls == SC_PUSH || ty(to.tid).kind == TY_ARRAY) { fail(FE_ASSIGN); return; }
        v = implicit(v, to.tid);
        if (error) return;
        if (sycl && !same_memory(v.tid, to.tid)) {
            if (!v.con) { again(to.slot, v.tid, to.tid); if (error) return; }
            v = value(to.tid, null_of(t_mem(to.tid)));
        }
        uint32_t id = v.id;
        if (to.nsw == 1) { op(OP_STORE, chain(to.id, lane_tid(to.mem), to.cls, to.laid, number(TID_U32, to.sw[0])), id); return; }
        if (to.nsw) {
            const uint32_t type = t_mem(to.mem), n = lanes(to.mem);
            const uint32_t old = val(OP_LOAD, t_mem(to.mem, to.laid), to.id);
            uint32_t from[16];
            for (uint32_t i = 0; i < n; i++) from[i] = i;
            for (uint32_t i = 0; i < to.nsw; i++) from[to.sw[i]] = n + i;
            const uint32_t both = next_id++;
            body.put(OP_SHUFFLE | (n + 5u) << 16); body.put(type); body.put(both); body.put(old); body.put(id);
            for (uint32_t i = 0; i < n; i++) body.put(from[i]);
            op(OP_STORE, to.id, both);
            return;
        }
        if (ty(to.tid).kind == TY_BOOL) { const uint32_t c = as_truth(v), yes = number(TID_BOOL, 1), no = number(TID_BOOL, 0); id = val(OP_SELECT, t_mem(TID_BOOL), c, yes, no); }
        else if (t_mem(to.mem) != t_mem(to.tid)) id = val(OP_BITCAST, t_mem(to.mem), id);
        if (to.laid && ty_has_parts(ty(to.mem))) id = relayout(id, to.mem, false, true);
        op(OP_STORE, to.id, id);
    }
    __device__ __noinline__ SpvVal deref(SpvVal p) {
        p = rvalue(p);
        if (ty(p.tid).kind != TY_PTR || ty(ty(p.tid).base).kind == TY_VOID) { fail(FE_SPV_OPERANDS); return integer(TID_I32, 0); }
        const uint32_t tid = ty(p.tid).base;
        if (p.kind != V_PTR) return place(p.id, tid, class_of(ty(tid).addr_space), false);
        const SpvRoot& r = p.root;
        SpvVal v;
        if (r.mode == 0) {
            if (!p.con || p.num != 0) fail(FE_SPV_POINTER);
            v = place(r.base, r.elem, r.cls, r.laid, r.whole);
        } else {
            v = place(r.mode == 1 ? chain(r.base, r.elem, r.cls, r.laid, p.id) : chain(r.base, r.elem, r.cls, r.laid, number(TID_U32, 0), p.id), r.elem, r.cls, r.laid);
            v.at = {r, p.id, p.num, p.con, true};
        }
        if (ty(tid).size != ty(r.elem).size || (t_mem(tid) != t_mem(r.elem) && (ty_has_parts(ty(tid)) || ty_has_parts(ty(r.elem))))) fail(FE_SPV_POINTER);
        v.tid = tid;
        return v;
    }
    __device__ __noinline__ SpvVal address(const SpvVal& v) {
        if (v.kind != V_PLACE || v.nsw > 1 || (shader() && v.nsw)) { fail(FE_ASSIGN); return integer(TID_I32, 0); }
        if (v.nsw) return value(pointer_to(v.tid, v.cls), chain(v.id, lane_tid(v.mem), v.cls, v.laid, number(TID_U32, v.sw[0])));
        const uint32_t tid = pointer_to(v.tid, v.cls);
        if (sycl && t_mem(v.mem) != t_mem(v.tid)) return value(tid, val(OP_BITCAST, t_mem(tid), v.id));
        if (!shader()) return value(tid, v.id);
        SpvVal p = integer(TID_I32, 0);
        p.kind = V_PTR; p.tid = tid; p.cls = v.cls;
        p.root = {v.id, v.mem, v.mem, 0, v.cls, v.laid, v.whole};
        if (v.at.known) { p.root = v.at.root; p.id = v.at.index; p.con = v.at.con; p.num = v.at.num; }
        return p;
    }
    // p + i
    __device__ __noinline__ SpvVal advance(SpvVal p, SpvVal i, bool back) {
        p = rvalue(p); i = rvalue(i);
        if (!ty_is_int(ty(i.tid))) { fail(FE_SPV_OPERANDS); return p; }
        if (p.kind == V_PTR) {
            SpvVal at = p;
            at.kind = V_VALUE; at.tid = TID_I32;
            const SpvVal sum = arith(back ? TK_MINUS : TK_PLUS, at, convert(i, TID_I32));
            p.id = sum.id; p.con = sum.con; p.num = sum.num;
            return p;
        }
        i = convert(i, TID_I64);
        if (back) i = i.con ? integer(TID_I64, -i.num) : value(TID_I64, val(OP_S_NEGATE, t_int(8), i.id));
        return value(p.tid, val(OP_PTR_CHAIN, t_mem(p.tid), p.id, i.id));
    }
    // An element of an array, of what a pointer points to, or of a vector
    __device__ __noinline__ SpvVal element(SpvVal a, SpvVal i) {
        i = rvalue(i);
        if (a.kind == V_PLACE && !a.nsw && (ty(a.tid).kind == TY_ARRAY || ty(a.tid).kind == TY_VEC)) {
            if (!ty_is_int(ty(i.tid))) { fail(FE_SPV_OPERANDS); return a; }
            i = convert(i, shader() ? TID_I32 : ty(i.tid).size == 8 ? i.tid : TID_I64);
            const uint32_t tid = ty(a.tid).base;
            SpvVal v = place(chain(a.id, tid, a.cls, a.laid, i.id), tid, a.cls, a.laid);
            v.slot = a.slot;
            if (shader() && ty(a.tid).kind == TY_ARRAY) v.at = {{a.id, tid, a.tid, 1, a.cls, a.laid, a.whole}, i.id, i.num, i.con, true};
            return v;
        }
        if (ty_is_int(ty(a.tid)) && ty(i.tid).kind == TY_PTR) return deref(advance(i, a, false));
        a = rvalue(a);
        if (ty(a.tid).kind == TY_VEC) i = convert(i, TID_I32);
        if (error) return a;
        if (ty(a.tid).kind == TY_VEC) return value(ty(a.tid).base, val(OP_EXTRACT_DYNAMIC, t_mem(ty(a.tid).base), a.id, i.id));
        if (ty(a.tid).kind != TY_PTR) { fail(FE_SPV_OPERANDS); return integer(TID_I32, 0); }
        return deref(advance(a, i, false));
    }

    // ---- conversions
    __device__ __noinline__ uint32_t as_truth(SpvVal v) {
        v = rvalue(v);
        if (v.truth) return v.id;
        const TypeRec& t = ty(v.tid);
        if (v.con && v.kind == V_VALUE) return intern(v.num ? OP_C_TRUE : OP_C_FALSE, t_bool(), nullptr, 0);
        if (ty_is_int(t)) return not_zero(v.id, v.tid);
        if (ty_is_float(t)) { const uint32_t zero = real(v.tid, 0); return val(OP_FU_NE, t_bool(), v.id, zero); }
        if (v.kind == V_PTR) return intern(OP_C_TRUE, t_bool(), nullptr, 0);
        if (t.kind == TY_PTR) {   // The null pointer to private or local memory is not 0 in every driver, and 0 can be the address of a variable.
            const uint32_t whole = t_int(8), null = val(OP_PTR_TO_U, whole, null_of(t_mem(v.tid))), p = val(OP_PTR_TO_U, whole, v.id);
            return val(OP_I_NE, t_bool(), p, null);
        }
        fail(FE_SPV_OPERANDS);
        return 1;
    }
    // An integer 0 or 1 instead of a truth value
    __device__ __noinline__ SpvVal as_int(SpvVal v, uint32_t tid = TID_I32) {
        if (!v.truth) return v;
        const uint32_t one = splat_number(tid, 1), zero = splat_number(tid, 0);
        return value(tid, val(OP_SELECT, t_mem(tid), v.id, one, zero));
    }
    __device__ __noinline__ uint32_t splat(uint32_t id, uint32_t tid) {
        const uint32_t n = lanes(tid), type = t_mem(tid);
        alive();
        const uint32_t res = next_id++;
        body.put(OP_CONSTRUCT | (n + 3u) << 16); body.put(type); body.put(res);
        for (uint32_t i = 0; i < n; i++) body.put(id);
        return res;
    }
    // As if by assignment or cast. A number becomes a vector with the number in each component.
    __device__ __noinline__ SpvVal convert(SpvVal v, uint32_t to) {
        v = rvalue(v);
        to = plain(to);
        if (error || ty(to).kind == TY_VOID) return v;
        const TypeRec a = ty(v.tid), b = ty(to);
        if (b.kind == TY_PTR) {
            if (v.kind == V_PTR) { v.tid = to; return v; }
            if (a.kind == TY_PTR && sycl) {
                if (v.con) { to = adopt(to, UINT32_MAX); SpvVal null = value(to, null_of(t_mem(to))); null.con = true; return null; }
                to = adopt(to, v.tid, true);
                return value(to, t_mem(v.tid) == t_mem(to) ? v.id : val(OP_BITCAST, t_mem(to), v.id));
            }
            if (a.kind == TY_PTR) {
                if (class_of(ty(a.base).addr_space) != class_of(ty(b.base).addr_space)) { fail(FE_SPV_SPACE); return v; }
                return value(to, t_mem(v.tid) == t_mem(to) ? v.id : val(OP_BITCAST, t_mem(to), v.id));
            }
            if (!ty_is_int(a) || shader()) { fail(FE_SPV_OPERANDS); return v; }
            if (sycl) to = adopt(to, UINT32_MAX);
            if (v.con && v.num == 0) { SpvVal null = value(to, null_of(t_mem(to))); null.con = sycl; return null; }
            { const uint32_t whole = convert(v, TID_U64).id; return value(to, val(OP_U_TO_PTR, t_mem(to), whole)); }
        }
        if (a.kind == TY_PTR) {
            if (b.kind == TY_BOOL) { SpvVal r = truth(as_truth(v)); r.tid = TID_BOOL; return r; }
            if (!ty_is_int(b) || v.kind == V_PTR) { fail(FE_SPV_OPERANDS); return v; }
            return convert(value(TID_U64, val(OP_PTR_TO_U, t_int(8), v.id)), to);
        }
        if (ty_has_parts(b) || ty_has_parts(a)) {
            if (a.kind != b.kind || a.size != b.size || t_mem(v.tid) != t_mem(to)) fail(FE_INIT_TYPE);
            return v;
        }
        if (b.kind == TY_VEC && a.kind != TY_VEC) {
            v = convert(v, b.base);
            if (v.con) return value(to, splat_number(to, (double)v.num));
            return value(to, splat(v.id, to));
        }
        if (a.kind == TY_VEC && (b.kind != TY_VEC || a.array_len != b.array_len)) { fail(FE_SPV_OPERANDS); return v; }
        if (b.kind == TY_BOOL) { SpvVal r = truth(as_truth(v)); r.tid = TID_BOOL; return r; }
        const TypeRec from = ty(lane_tid(v.tid)), into = ty(lane_tid(to));
        if (v.truth) return as_int(v, to);
        if (v.con && ty_is_int(into)) return integer(to, v.num);
        if (v.con && ty_is_float(into)) return value(to, real(to, from.is_unsigned ? (double)(uint64_t)v.num : (double)v.num));
        const uint32_t type = t_mem(to);
        if (ty_is_int(from) && ty_is_int(into)) {
            if (from.size == into.size) return value(to, v.id);
            return value(to, val(from.size < into.size && !from.is_unsigned ? OP_S_CONVERT : OP_U_CONVERT, type, v.id));
        }
        // NoContraction: Mesa makes (int)(float)x to x otherwise.
        if (ty_is_int(from) || ty_is_int(into)) {
            uint32_t id;
            if (ty_is_int(from)) { const uint32_t x = from.is_unsigned ? v.id : with_sign(v.tid, v.id); id = val(from.is_unsigned ? OP_U_TO_F : OP_S_TO_F, type, x); }
            else id = into.is_unsigned ? val(OP_F_TO_U, type, v.id) : signed_val(OP_F_TO_S, to, v.id);
            if (shader() && (ty_is_int(from) || into.is_unsigned || !wants_sign(to))) emit(decos, OP_DECORATE, id, 42u);
            return value(to, id);
        }
        return value(to, from.size == into.size ? v.id : val(OP_F_CONVERT, type, v.id));
    }
    // As by assignment: vectors do not change their type
    __device__ __noinline__ SpvVal implicit(SpvVal v, uint32_t to) {
        v = rvalue(v);
        if (!error && ty(v.tid).kind == TY_VEC && plain(v.tid) != plain(to)) { fail(FE_SPV_OPERANDS); return v; }
        return convert(v, to);
    }
    // The type that an operation on both has; the operands are converted to it.
    __device__ __noinline__ uint32_t common(SpvVal& a, SpvVal& b) {
        a = rvalue(a); b = rvalue(b);
        uint32_t tid;
        const uint32_t n = lanes(a.tid) > 1 ? lanes(a.tid) : lanes(b.tid);
        if (n > 1) tid = lanes(a.tid) > 1 ? a.tid : b.tid;
        else if (ty_is_arith(ty(a.tid)) && ty_is_arith(ty(b.tid))) tid = ty_usual_arith(*env, a.tid, b.tid);
        else { fail(FE_SPV_OPERANDS); return TID_I32; }
        a = implicit(a, tid); b = implicit(b, tid);
        return plain(tid);
    }
    // Each component of a comparison of vectors is 0 or -1.
    __device__ __noinline__ SpvVal mask(uint32_t id, uint32_t like) {
        const uint32_t n = lanes(like);
        if (n == 1) return truth(id);
        const uint32_t size = ty(lane_tid(like)).size;
        const uint32_t tid = tu_vec_tid(size == 1 ? TID_I8 : size == 2 ? TID_I16 : size == 4 ? TID_I32 : TID_I64, n);
        const uint32_t ones = splat_number(tid, -1), zero = splat_number(tid, 0);
        return value(tid, val(OP_SELECT, t_mem(tid), id, ones, zero));
    }

    // ---- operators
    __device__ static int precedence(uint8_t k) {
        switch (k) {
            case TK_STAR: case TK_SLASH: case TK_PERCENT: return 10;
            case TK_PLUS: case TK_MINUS: return 9;
            case TK_SHL: case TK_SHR: return 8;
            case TK_LT: case TK_GT: case TK_LE: case TK_GE: return 7;
            case TK_EQ: case TK_NE: return 6;
            case TK_AMP: return 5;
            case TK_CARET: return 4;
            case TK_PIPE: return 3;
            case TK_LAND: return 2;
            case TK_LOR: return 1;
            default: return 0;
        }
    }
    __device__ static bool compares(uint8_t k) { return k == TK_LT || k == TK_GT || k == TK_LE || k == TK_GE || k == TK_EQ || k == TK_NE; }
    __device__ __noinline__ uint32_t compare_op(uint8_t k, const TypeRec& t) {
        if (ty_is_float(t)) return k == TK_LT ? OP_F_LT : k == TK_GT ? OP_F_GT : k == TK_LE ? OP_F_LE : k == TK_GE ? OP_F_GE : k == TK_EQ ? OP_F_EQ : OP_FU_NE;
        const bool u = t.is_unsigned;
        return k == TK_LT ? (u ? OP_U_LT : OP_S_LT) : k == TK_GT ? (u ? OP_U_GT : OP_S_GT) : k == TK_LE ? (u ? OP_U_LE : OP_S_LE)
             : k == TK_GE ? (u ? OP_U_GE : OP_S_GE) : k == TK_EQ ? OP_I_EQ : OP_I_NE;
    }
    __device__ __noinline__ SpvVal compare_pointers(uint8_t k, SpvVal a, SpvVal b) {
        if (a.kind == V_PTR || b.kind == V_PTR) {
            if (a.kind != V_PTR || b.kind != V_PTR) return integer(TID_I32, k == TK_NE);  // no buffer is at 0
            if (a.root.base != b.root.base) { fail(FE_SPV_POINTER); return a; }
            return truth(val(compare_op(k, ty(TID_I32)), t_bool(), a.id, b.id));
        }
        const uint32_t type = t_int(8);
        const uint32_t like = ty(a.tid).kind == TY_PTR && !a.con ? a.tid : b.tid;   // see as_truth
        SpvVal* const both[] = {&a, &b};
        for (SpvVal* v : both) {
            if (ty(like).kind == TY_PTR && v->con && v->num == 0) *v = value(TID_U64, val(OP_PTR_TO_U, type, null_of(t_mem(like))));
            else *v = ty(v->tid).kind == TY_PTR ? value(TID_U64, val(OP_PTR_TO_U, type, v->id)) : convert(*v, TID_U64);
        }
        return truth(val(compare_op(k, ty(TID_U64)), t_bool(), a.id, b.id));
    }
    __device__ __noinline__ SpvVal arith(uint8_t k, SpvVal a, SpvVal b) {
        a = rvalue(a); b = rvalue(b);
        if (error) return a;
        const bool pa = ty(a.tid).kind == TY_PTR, pb = ty(b.tid).kind == TY_PTR;
        if (pa || pb) {
            if (compares(k)) return compare_pointers(k, a, b);
            if (k == TK_PLUS && pa != pb) return pa ? advance(a, b, false) : advance(b, a, false);
            if (k == TK_MINUS && pa && !pb) return advance(a, b, true);
            if (k == TK_MINUS && pa && pb) {
                if (a.kind == V_PTR && b.kind == V_PTR && a.root.base == b.root.base) return value(TID_I32, val(OP_I_SUB, t_int(4), a.id, b.id));
                const uint32_t size = ty(ty(a.tid).base).size;
                if (a.kind != V_PTR && b.kind != V_PTR) {
                    const uint32_t t = t_int(8), x = val(OP_PTR_TO_U, t, a.id), y = val(OP_PTR_TO_U, t, b.id), d = val(OP_I_SUB, t, x, y);
                    return value(TID_I64, val(OP_S_DIV, t, d, number(TID_I64, size ? size : 1)));
                }
            }
            fail(a.kind == V_PTR ? FE_SPV_POINTER : FE_SPV_OPERANDS);
            return a;
        }
        if (k == TK_SHL || k == TK_SHR) {
            if (ty(a.tid).kind != TY_VEC) a = convert(a, ty(b.tid).kind == TY_VEC ? b.tid : ty_int_promote(*env, a.tid));
            b = convert(b, a.tid);
            const TypeRec t = ty(lane_tid(a.tid));
            if (!ty_is_int(t) || !ty_is_int(ty(lane_tid(b.tid)))) { fail(FE_SPV_OPERANDS); return a; }
            const int bits = (int)t.size * 8;
            if (a.con && b.con) {
                const int n = (int)(b.num & (bits - 1));
                return integer(a.tid, k == TK_SHL ? (int64_t)((uint64_t)a.num << n) : t.is_unsigned ? (int64_t)((uint64_t)a.num >> n) : a.num >> n);
            }
            // Only the lowest bits of the count matter.
            const uint32_t type = t_mem(a.tid), by = b.con ? number(b.tid, b.num & (bits - 1)) : val(OP_AND, type, b.id, splat_number(b.tid, bits - 1));
            if (k == TK_SHL || t.is_unsigned || !wants_sign(a.tid)) return value(a.tid, val(k == TK_SHL ? OP_SHL : t.is_unsigned ? OP_SHR : OP_SAR, type, a.id, by));
            const uint32_t x = with_sign(a.tid, a.id), y = val(OP_SAR, t_signed(a.tid), x, by);
            return value(a.tid, val(OP_BITCAST, type, y));
        }
        const uint32_t tid = common(a, b);
        if (error) return a;
        const TypeRec t = ty(lane_tid(tid));
        const bool f = ty_is_float(t);
        if (a.con && b.con) {
            const int64_t x = a.num, y = b.num;
            const uint64_t ux = (uint64_t)x, uy = (uint64_t)y;
            const bool u = t.is_unsigned;
            switch (k) {
                case TK_PLUS:  return integer(tid, (int64_t)(ux + uy));
                case TK_MINUS: return integer(tid, (int64_t)(ux - uy));
                case TK_STAR:  return integer(tid, (int64_t)(ux * uy));
                case TK_AMP:   return integer(tid, x & y);
                case TK_PIPE:  return integer(tid, x | y);
                case TK_CARET: return integer(tid, x ^ y);
                case TK_SLASH: if (y != 0 && y != -1) return integer(tid, u ? (int64_t)(ux / uy) : x / y); break;
                case TK_PERCENT: if (y != 0 && y != -1) return integer(tid, u ? (int64_t)(ux % uy) : x % y); break;
                case TK_LT: return integer(TID_I32, u ? ux < uy : x < y);
                case TK_GT: return integer(TID_I32, u ? ux > uy : x > y);
                case TK_LE: return integer(TID_I32, u ? ux <= uy : x <= y);
                case TK_GE: return integer(TID_I32, u ? ux >= uy : x >= y);
                case TK_EQ: return integer(TID_I32, x == y);
                case TK_NE: return integer(TID_I32, x != y);
                default: break;
            }
        }
        if (compares(k)) return mask(val(compare_op(k, t), t_bool(lanes(tid)), a.id, b.id), tid);
        uint32_t o = 0;
        switch (k) {
            case TK_PLUS:  o = f ? OP_F_ADD : OP_I_ADD; break;
            case TK_MINUS: o = f ? OP_F_SUB : OP_I_SUB; break;
            case TK_STAR:  o = f ? OP_F_MUL : OP_I_MUL; break;
            case TK_SLASH: o = f ? OP_F_DIV : t.is_unsigned ? OP_U_DIV : OP_S_DIV; break;
            case TK_PERCENT: o = f ? 0 : t.is_unsigned ? OP_U_MOD : OP_S_REM; break;
            case TK_AMP:   o = f ? 0 : OP_AND; break;
            case TK_PIPE:  o = f ? 0 : OP_OR; break;
            case TK_CARET: o = f ? 0 : OP_XOR; break;
            default: break;
        }
        if (!o) { fail(FE_SPV_OPERANDS); return a; }
        if (o == OP_S_REM && shader()) {  // Vulkan leaves the remainder of negative numbers open, but not the quotient
            const uint32_t type = t_mem(tid), whole = val(OP_S_DIV, type, a.id, b.id), part = val(OP_I_MUL, type, whole, b.id);
            return value(tid, val(OP_I_SUB, type, a.id, part));
        }
        return value(tid, val(o, t_mem(tid), a.id, b.id));
    }
    __device__ __noinline__ SpvVal negate(SpvVal v) {
        v = rvalue(v);
        if (ty(v.tid).kind != TY_VEC) { if (!ty_is_arith(ty(v.tid))) { fail(FE_SPV_OPERANDS); return v; } if (ty_is_int(ty(v.tid))) v = convert(v, ty_int_promote(*env, v.tid)); }
        if (v.con) return integer(v.tid, (int64_t)(0 - (uint64_t)v.num));
        return value(v.tid, val(ty_is_float(ty(lane_tid(v.tid))) ? OP_F_NEGATE : OP_S_NEGATE, t_mem(v.tid), v.id));
    }
    // The highest bit of each component
    __device__ uint32_t top_bits(const SpvVal& v) { const uint32_t zero = splat_number(v.tid, 0); return val(OP_S_LT, t_bool(lanes(v.tid)), v.id, zero); }

#include "gpu_spirv_builtins.cuh"
#include "gpu_spirv_sycl.cuh"

    // ---- expressions
    __device__ __noinline__ SpvVal read_type_cast(int depth) {  // at '(' before a type
        const LocalTypedefTable lt = tables();
        const uint32_t at = cur.pos;
        cur.pos++;
        const uint32_t tid = parse_type_name(cur, *env, 0, &lt);
        if (!cur.match(TK_RPAREN)) { fail(FE_SYNTAX); return SpvVal{}; }
        if (cur.kind() == TK_LBRACE) {
            uint32_t t = tid;
            if (ty(t).kind == TY_ARRAY && !ty(t).is_complete) t = tu_make_array(*env, ty(t).base, count_init_array_len(cur, *env, ty(t).base, &lt, true), true);
            const uint32_t id = variable(t);
            initialize(place(id, t, SC_FUNCTION, false, true), true, depth + 1);
            return place(id, t, SC_FUNCTION, false, true);
        }
        if (ty(tid).kind == TY_VEC && cur.kind() == TK_LPAREN) {
            // (float4)(a, b.xy, c)
            const uint32_t n = ty(tid).array_len;
            SpvVal part[16];
            uint32_t parts = 0, have = 0;
            cur.pos++;
            do {
                if (parts >= 16) { fail(FE_MANY_ARGS); return SpvVal{}; }
                part[parts] = rvalue(assignment(depth + 1));
                if (error) return part[0];
                part[parts] = convert(part[parts], lanes(part[parts].tid) > 1 ? tu_vec_tid(plain(ty(tid).base), lanes(part[parts].tid)) : ty(tid).base);
                have += lanes(part[parts].tid);
                parts++;
            } while (cur.match(TK_COMMA));
            if (!cur.match(TK_RPAREN)) { fail(FE_SYNTAX); return SpvVal{}; }
            if (parts == 1 && have == 1) return convert(part[0], tid);
            if (have != n) { fail(FE_SPV_ARGS, at); return SpvVal{}; }
            return postfix(parts == 1 ? part[0] : value(plain(tid), construct(tid, part, parts)), depth);
        }
        SpvVal v = rvalue(unary(depth + 1));
        if (error) return v;
        if (ty(tid).kind == TY_VOID) return SpvVal{};
        if (ty(tid).kind == TY_VEC && ty(v.tid).kind == TY_VEC && plain(tid) != plain(v.tid)) { fail(FE_SPV_OPERANDS, at); return v; }
        return convert(v, tid);
    }
    __device__ __noinline__ uint32_t construct(uint32_t tid, const SpvVal* part, uint32_t parts) {
        const uint32_t type = t_mem(tid);
        alive();
        const uint32_t id = next_id++;
        body.put(OP_CONSTRUCT | (parts + 3u) << 16); body.put(type); body.put(id);
        for (uint32_t i = 0; i < parts; i++) body.put(part[i].id);
        return id;
    }
    __device__ __noinline__ SpvVal global_variable(uint32_t sym) {
        const SymRec s = env->syms[sym];
        const uint32_t tid = s.type_id;
        const uint8_t cls = shader() ? SC_PRIVATE : SC_CONSTANT;
        for (uint32_t i = 0; i < num_globals; i++) if (sc->globals[i].sym == sym) return place(sc->globals[i].id, tid, cls, false, true);
        uint32_t inner = tid;
        while (ty(inner).kind == TY_ARRAY) inner = ty(inner).base;
        if (sycl) for (uint32_t i = 0; i < env->num_data_relocs; i++) if (s.section == SEC_DATA && env->data_relocs[i].offset >= (uint32_t)s.val && env->data_relocs[i].offset < (uint32_t)s.val + ty(tid).size) { fail(FE_SPV_VARIABLE); return SpvVal{}; }
        if (ty(inner).addr_space != AS_CONSTANT || (s.section != SEC_DATA && s.section != SEC_BSS)) { fail(FE_SPV_VARIABLE); return SpvVal{}; }
        return place(data_variable(tid, s.section == SEC_DATA ? constant_at(tid, (uint32_t)s.val) : null_of(t_mem(tid)), sym), tid, cls, false, true);
    }
    // A constant table that all work-items share
    __device__ __noinline__ uint32_t data_variable(uint32_t tid, uint32_t init, uint32_t sym) {
        const uint8_t cls = shader() ? SC_PRIVATE : SC_CONSTANT;
        const uint32_t type = t_pointer(t_mem(tid), cls), id = next_id++;
        types.put(0);
        emit(types, OP_VARIABLE, type, id, (uint32_t)cls, init);
        if (!shader()) emit(decos, OP_DECORATE, id, 22u);
        if (sym != UINT32_MAX) { if (num_globals < SPV_GLOBALS) sc->globals[num_globals++] = {sym, id}; else fail(FE_SPV_LARGE); }
        return id;
    }
    __device__ int32_t find_local(uint32_t tok) const {
        const uint32_t off = ts->d_off[tok], len = ts->d_len[tok];
        return tables().find_local_var(ts->d_src, ts->d_val[tok], ts->d_src + off, len);
    }
    __device__ __forceinline__ bool too_deep(int depth) const {
        const char here = 0;
        return depth > SPV_DEPTH || (uintptr_t)&here < stack_floor;
    }
    __device__ __noinline__ SpvVal primary(int depth) {
        const uint8_t k = cur.kind();
        if (too_deep(depth)) { fail(FE_DEEP); return SpvVal{}; }
        if (k == TK_INT || k == TK_CHAR) {
            const NumVal n = num_literal(k, cur.tok_val(), cur.tok_flags());
            cur.pos++;
            return integer(n.ct == 0 ? TID_I32 : n.ct == 1 ? TID_U32 : n.ct == 2 ? TID_I64 : TID_U64, n.i);
        }
        if (k == TK_FLOAT) {
            const NumVal n = num_literal(k, cur.tok_val(), cur.tok_flags());
            cur.pos++;
            const uint32_t tid = n.ct == 4 || !wants_double ? TID_F32 : TID_F64;
            return value(tid, real(tid, n.f));
        }
        if (k == TK_LPAREN) {
            TokCursor c = cur;
            c.pos++;
            const LocalTypedefTable lt = tables();
            if (is_type_start(c, *env, &lt)) return read_type_cast(depth);
            cur.pos++;
            SpvVal v = expression(depth + 1);
            if (!cur.match(TK_RPAREN)) fail(FE_SYNTAX);
            return v;
        }
        if (k == TK_IDENT) {
            const uint32_t tok = cur.pos;
            const int32_t li = find_local(tok);
            if (li >= 0) {
                cur.pos++;
                const LocalVar& l = sc->locals[li];
                const SpvLocal& m = sc->more[li];
                if (l.kind == 3) return integer(TID_I32, l.enum_val);
                if (m.is_ptr) {
                    if (!m.set) { fail(FE_SPV_POINTER, tok); return SpvVal{}; }
                    SpvVal p = value(l.type_id, val(OP_LOAD, t_int(4), m.id));
                    p.kind = V_PTR; p.root = m.root; p.cls = m.root.cls;
                    if (m.root.mode == 0) { p = integer(TID_I32, 0); p.kind = V_PTR; p.tid = l.type_id; p.root = m.root; p.cls = m.root.cls; }
                    return p;
                }
                SpvVal v = place(m.id, l.type_id, m.cls, m.laid, true);
                v.slot = m.slot;
                return v;
            }
            if (cur.kind(1) == TK_LPAREN) return call(depth);
            const int32_t s = tu_find_sym(*env, ts->d_src, env->sym_hash, cur.tok_val(), cur.tok_str(), cur.tok_len());
            if (s < 0) { fail(FE_UNDECLARED); return SpvVal{}; }
            if (env->syms[s].kind == SYM_ENUMVAL) { cur.pos++; return integer(TID_I32, env->syms[s].val); }
            if (env->syms[s].kind != SYM_VAR) { fail(FE_UNDECLARED); return SpvVal{}; }
            const SpvVal v = global_variable((uint32_t)s);
            cur.pos++;
            return v;
        }
        fail(FE_SYNTAX);
        return SpvVal{};
    }
    // .x, .s01, .lo and so on: which components; 0 if it is not that
    __device__ __noinline__ uint32_t components(uint32_t n, uint8_t* sw) const {
        const char* s = cur.tok_str();
        const uint32_t len = cur.tok_len();
        const uint64_t h = cur.tok_val();
        if (h == spv_h("lo") || h == spv_h("hi") || h == spv_h("even") || h == spv_h("odd")) {
            const uint32_t half = (n + 1) / 2;
            for (uint32_t i = 0; i < half; i++) {
                const uint32_t c = h == spv_h("lo") ? i : h == spv_h("hi") ? half + i : h == spv_h("even") ? 2 * i : 2 * i + 1;
                sw[i] = (uint8_t)(c < n ? c : n - 1);
            }
            return half;
        }
        uint32_t c = 0;
        if (len > 1 && (s[0] == 's' || s[0] == 'S')) {
            for (uint32_t i = 1; i < len && c < 16; i++) {
                const char x = s[i];
                const int v = x >= '0' && x <= '9' ? x - '0' : x >= 'a' && x <= 'f' ? x - 'a' + 10 : x >= 'A' && x <= 'F' ? x - 'A' + 10 : 99;
                if (v >= (int)n) return 0;
                sw[c++] = (uint8_t)v;
            }
            return c;
        }
        for (uint32_t i = 0; i < len; i++) {
            const char x = s[i];
            const uint32_t v = x == 'x' || x == 'r' ? 0 : x == 'y' || x == 'g' ? 1 : x == 'z' || x == 'b' ? 2 : x == 'w' || x == 'a' ? 3 : 99;
            if (v >= n || c >= 16) return 0;
            sw[c++] = (uint8_t)v;
        }
        return c;
    }
    __device__ __noinline__ uint32_t member_at(const SpvVal& v, const TypeRec& t, uint32_t tid, uint32_t index) {
        if (!is_union(t)) return chain(v.id, tid, v.cls, v.laid, number(TID_U32, index));
        if (shader()) { fail(FE_SPV_TYPE); return 1; }
        return val(OP_BITCAST, t_pointer(t_mem(tid), v.cls), v.id);
    }
    __device__ __noinline__ SpvVal member_place(const SpvVal& v, const TypeRec& t, uint32_t index) {
        const uint32_t at = t.members_start + index, tid = env->fields[at].type_id, mem = stored_type(tid);
        SpvVal p = place(member_at(v, t, mem, index), mem, v.cls, v.laid);
        p.tid = tid;
        if (sycl && holds_pointer(tid)) p.slot = at + 1u;
        return p;
    }
    __device__ __noinline__ SpvVal member(SpvVal v, int depth) {
        const uint32_t tok = cur.pos;
        if (cur.kind() != TK_IDENT) { fail(FE_SYNTAX); return v; }
        if (ty(v.tid).kind == TY_VEC) {
            uint8_t sw[16];
            const uint32_t n = components(ty(v.tid).array_len, sw);
            if (n == 0 || (n > 4 && n != 8 && n != 16)) { fail(FE_NO_MEMBER); return v; }
            cur.pos++;
            if (v.kind != V_PLACE) return shuffle(v, sw, n);
            SpvVal p = v;
            for (uint32_t i = 0; i < n; i++) p.sw[i] = v.nsw ? v.sw[sw[i]] : sw[i];
            p.nsw = (uint8_t)n;
            p.tid = with_lanes(ty(v.tid).base, n);
            p.whole = 0;
            return p;
        }
        for (int level = 0; level < 16; level++) {
            if (!is_record(ty(v.tid))) { fail(FE_NO_MEMBER, tok); return v; }
            ensure_type_complete(*env, ts, v.tid, &sc->dscr, 0);
            const TypeRec t = ty(v.tid);
            uint32_t at = UINT32_MAX;
            bool inside = false;
            for (uint32_t i = 0; i < t.members_count && at == UINT32_MAX; i++) {
                const FieldRec& f = env->fields[t.members_start + i];
                FieldRec sub{}; uint32_t extra = 0;
                if (!f.is_anon && f.name_hash == cur.tok_val() && f.name_len == cur.tok_len()) at = i;
                else if (f.is_anon && tu_find_field(*env, ts->d_src, f.type_id, cur.tok_val(), cur.tok_str(), cur.tok_len(), sub, extra)) { at = i; inside = true; }
            }
            if (at == UINT32_MAX) { fail(FE_NO_MEMBER, tok); return v; }
            const uint32_t tid = env->fields[t.members_start + at].type_id;
            if (is_union(t) && v.kind != V_PLACE) { const uint32_t t2 = variable(v.tid); op(OP_STORE, t2, v.id); v = place(t2, v.tid, SC_FUNCTION, false); }
            if (v.kind == V_PLACE) v = member_place(v, t, at);
            else if (sycl && stored_type(tid) != tid) { const uint32_t stored = val(OP_EXTRACT, t_mem(stored_type(tid)), v.id, at); v = value(tid, val(OP_BITCAST, t_mem(tid), stored)); }
            else {
                v = value(tid, val(OP_EXTRACT, t_mem(tid), v.id, at));
                if (ty(tid).kind == TY_BOOL) { v = truth(not_zero(v.id, TID_BOOL)); v.tid = TID_BOOL; }
                else if (ty(tid).kind == TY_ARRAY) { const uint32_t t2 = variable(tid); op(OP_STORE, t2, v.id); v = place(t2, tid, SC_FUNCTION, false, true); }
            }
            if (!inside) { cur.pos++; return v; }
        }
        fail(FE_DEEP);
        return v;
    }
    __device__ __noinline__ SpvVal step(const SpvVal& v, bool down, bool after) {
        const SpvVal old = rvalue(v);
        const SpvVal now = arith(down ? TK_MINUS : TK_PLUS, old, integer(TID_I32, 1));
        store(v, now);
        return after ? old : (ty(v.tid).kind == TY_PTR ? now : convert(now, v.tid));
    }
    __device__ __noinline__ SpvVal postfix(SpvVal v, int depth) {
        while (!error) {
            const uint8_t k = cur.kind();
            if (k == TK_LBRACK) {
                cur.pos++;
                const SpvVal i = expression(depth + 1);
                if (!cur.match(TK_RBRACK)) { fail(FE_SYNTAX); return v; }
                v = element(v, i);
            } else if (k == TK_DOT) { cur.pos++; v = member(v, depth); }
            else if (k == TK_ARROW) { cur.pos++; v = member(deref(v), depth); }
            else if (k == TK_INC || k == TK_DEC) { cur.pos++; v = step(v, k == TK_DEC, true); }
            else break;
        }
        return v;
    }
    __device__ __noinline__ SpvVal unary(int depth) {
        if (too_deep(depth)) { fail(FE_DEEP); return SpvVal{}; }
        const uint8_t k = cur.kind();
        const uint32_t tok = cur.pos;
        switch (k) {
            case TK_PLUS: { cur.pos++; SpvVal v = rvalue(unary(depth + 1)); return ty_is_int(ty(v.tid)) ? convert(v, ty_int_promote(*env, v.tid)) : v; }
            case TK_MINUS: cur.pos++; return negate(unary(depth + 1));
            case TK_BANG: {
                cur.pos++;
                SpvVal v = rvalue(unary(depth + 1));
                if (error) return v;
                if (ty(v.tid).kind == TY_VEC) return arith(TK_EQ, v, value(v.tid, splat_number(v.tid, 0)));
                if (v.con) return integer(TID_I32, v.num == 0);
                return truth(opposite(as_truth(v)));
            }
            case TK_TILDE: {
                cur.pos++;
                SpvVal v = rvalue(unary(depth + 1));
                if (error) return v;
                if (!ty_is_int(ty(lane_tid(v.tid)))) { fail(FE_SPV_OPERANDS, tok); return v; }
                if (ty(v.tid).kind != TY_VEC) v = convert(v, ty_int_promote(*env, v.tid));
                if (v.con) return integer(v.tid, ~v.num);
                return value(v.tid, val(OP_NOT, t_mem(v.tid), v.id));
            }
            case TK_STAR: cur.pos++; return deref(unary(depth + 1));
            case TK_AMP:  cur.pos++; return address(unary(depth + 1));
            case TK_INC: case TK_DEC: {
                cur.pos++;
                const int32_t var = pointer_variable();
                if (var >= 0) { const SpvVal old = primary(depth); return set_pointer(var, advance(old, integer(TID_I32, 1), k == TK_DEC)); }
                const SpvVal v = unary(depth + 1);
                return error ? v : step(v, k == TK_DEC, false);
            }
            case TK_SIZEOF: case TK_ALIGNOF: {
                const uint32_t end = sizeof_operand_end(cur);
                const LocalTypedefTable lt = tables();
                TokCursor c{ts, cur.pos, end, &sc->dscr};
                const int64_t n = eval_const_expr_lt(c, *env, &lt, 0);
                cur.pos = end;
                return integer(size_tid(), n);
            }
            case TK_EXTENSION: cur.pos++; return unary(depth + 1);
            default: {
                const int32_t var = pointer_variable();
                if (var >= 0 && (cur.kind(1) == TK_INC || cur.kind(1) == TK_DEC)) {
                    const SpvVal old = primary(depth);
                    const bool down = cur.kind() == TK_DEC;
                    cur.pos++;
                    set_pointer(var, advance(old, integer(TID_I32, 1), down));
                    return postfix(old, depth);
                }
                const SpvVal v = primary(depth);
                return error ? v : postfix(v, depth);
            }
        }
    }
    // The pointer variable at the cursor, in modules without real pointers
    __device__ int32_t pointer_variable() const {
        if (!shader() || cur.kind() != TK_IDENT) return -1;
        const int32_t li = find_local(cur.pos);
        return li >= 0 && sc->more[li].is_ptr ? li : -1;
    }
    __device__ __noinline__ SpvVal set_pointer(int32_t li, SpvVal p) {
        SpvLocal& m = sc->more[li];
        p = rvalue(p);
        if (p.kind != V_PTR || !p.root.whole) { fail(FE_SPV_POINTER); return p; }
        if (!m.set) { m.root = p.root; m.set = 1; }
        else if (m.root.base != p.root.base || m.root.mode != p.root.mode) { fail(FE_SPV_POINTER); return p; }
        op(OP_STORE, m.id, p.id);
        p.tid = sc->locals[li].type_id;
        return p;
    }
    __device__ __noinline__ SpvVal binary(int min, int depth) {
        if (too_deep(depth)) { fail(FE_DEEP); return SpvVal{}; }
        SpvVal a = unary(depth + 1);
        for (;;) {
            const uint8_t k = cur.kind();
            const int p = precedence(k);
            if (error || p == 0 || p < min) return a;
            const uint32_t tok = cur.pos++;
            if (k == TK_LAND || k == TK_LOR) {
                a = rvalue(a);
                if (ty(a.tid).kind == TY_VEC) {
                    SpvVal b = rvalue(binary(p + 1, depth + 1));
                    if (error) return a;
                    const uint32_t tid = common(a, b), n = lanes(tid);
                    if (error) return a;
                    const SpvVal zero = value(tid, splat_number(tid, 0));
                    const uint32_t ne = ty_is_float(ty(lane_tid(tid))) ? OP_FU_NE : OP_I_NE;
                    const uint32_t x = val(ne, t_bool(n), a.id, zero.id), y = val(ne, t_bool(n), b.id, zero.id);
                    a = mask(val(k == TK_LAND ? OP_L_AND : OP_L_OR, t_bool(n), x, y), tid);
                    continue;
                }
                const uint32_t x = as_truth(a), from = block, more = next_id++, merge = next_id++;
                op(OP_SELECTION_MERGE, merge, 0u);
                if (k == TK_LAND) branch(x, more, merge); else branch(x, merge, more);
                begin(more);
                const uint32_t y = as_truth(binary(p + 1, depth + 1));
                const uint32_t to = block;
                jump(merge);
                begin(merge);
                if (error) return a;
                const uint32_t known = intern(k == TK_LAND ? OP_C_FALSE : OP_C_TRUE, t_bool(), nullptr, 0);
                a = truth(val(OP_PHI, t_bool(), known, from, y, to));
                continue;
            }
            a = rvalue(a);
            const SpvVal b = rvalue(binary(p + 1, depth + 1));
            if (error) return a;
            a = arith(k, a, b);
            if (error && error_tok >= cur.pos) error_tok = tok;
        }
    }
    __device__ __noinline__ SpvVal conditional(int depth) {
        SpvVal c = binary(1, depth + 1);
        if (error || !cur.match(TK_QUEST)) return c;
        c = rvalue(c);
        if (ty(c.tid).kind == TY_VEC) {
            SpvVal a = rvalue(expression(depth + 1));
            if (!cur.match(TK_COLON)) { fail(FE_SYNTAX); return a; }
            SpvVal b = rvalue(conditional(depth + 1));
            if (error) return a;
            if (ty(a.tid).kind != TY_VEC && ty(b.tid).kind != TY_VEC) a = convert(a, tu_vec_tid(plain(a.tid), lanes(c.tid)));
            const uint32_t tid = common(a, b);
            if (!error && lanes(tid) != lanes(c.tid)) fail(FE_SPV_OPERANDS);
            if (error) return a;
            const uint32_t which = top_bits(c);
            return value(tid, val(OP_SELECT, t_mem(tid), which, a.id, b.id));
        }
        // The type of the result needs both sides, so the first one is converted in a block of its own, written last.
        const uint32_t cond = as_truth(c), yes = next_id++, yes_end = next_id++, no = next_id++, merge = next_id++, first = cur.pos;
        op(OP_SELECTION_MERGE, merge, 0u);
        branch(cond, yes, no);
        begin(yes);
        SpvVal a = rvalue(cur.kind() == TK_COLON ? c : expression(depth + 1));
        if (!error && !cur.match(TK_COLON)) fail(FE_SYNTAX);
        if (error) return a;
        jump_alive(yes_end);
        begin(no);
        SpvVal b = rvalue(conditional(depth + 1));
        if (error) return b;
        uint32_t tid = TID_VOID;
        if (a.kind == V_VOID || b.kind == V_VOID) tid = TID_VOID;
        else if (ty(a.tid).kind == TY_PTR) tid = a.tid;
        else if (ty(b.tid).kind == TY_PTR) tid = b.tid;
        else if (ty_has_parts(ty(a.tid)) || lanes(a.tid) > 1) tid = a.tid;
        else if (ty_has_parts(ty(b.tid)) || lanes(b.tid) > 1) tid = b.tid;
        else tid = ty_usual_arith(*env, a.tid, b.tid);
        if (sycl && tid != TID_VOID && ty(tid).kind == TY_PTR && a.con && ty(b.tid).kind == TY_PTR) tid = b.tid;   // c ? nullptr : p
        if (tid != TID_VOID) b = as_int(implicit(b, tid), tid);
        if (sycl && tid != TID_VOID && !same_memory(b.tid, tid)) { if (b.con) b = value(tid, null_of(t_mem(tid))); else again(0, b.tid, tid); }
        const uint32_t from_b = block;
        jump_alive(merge);
        begin(yes_end);
        if (tid != TID_VOID && !error) a = as_int(implicit(a, tid), tid);
        if (sycl && a.con && tid != TID_VOID && !same_memory(a.tid, tid)) a = value(tid, null_of(t_mem(tid)));
        jump_alive(merge);
        begin(merge);
        if (error || tid == TID_VOID) return SpvVal{};
        if (a.kind == V_PTR || b.kind == V_PTR) {
            if (a.kind != V_PTR || b.kind != V_PTR || a.root.base != b.root.base || a.root.mode != b.root.mode) { fail(FE_SPV_POINTER, first); return a; }
            a.id = val(OP_PHI, t_int(4), a.id, yes_end, b.id, from_b);
            a.con = a.root.mode == 0;
            return a;
        }
        return value(plain(tid), val(OP_PHI, t_mem(tid), a.id, yes_end, b.id, from_b));
    }
    __device__ static uint8_t compound(uint8_t k) {
        switch (k) {
            case TK_MUL_ASSIGN: return TK_STAR; case TK_DIV_ASSIGN: return TK_SLASH; case TK_MOD_ASSIGN: return TK_PERCENT;
            case TK_ADD_ASSIGN: return TK_PLUS; case TK_SUB_ASSIGN: return TK_MINUS; case TK_SHL_ASSIGN: return TK_SHL;
            case TK_SHR_ASSIGN: return TK_SHR;  case TK_AND_ASSIGN: return TK_AMP;   case TK_XOR_ASSIGN: return TK_CARET;
            case TK_OR_ASSIGN:  return TK_PIPE; default: return 0;
        }
    }
    __device__ __noinline__ SpvVal assignment(int depth) {
        if (too_deep(depth)) { fail(FE_DEEP); return SpvVal{}; }
        const int32_t var = pointer_variable();
        if (var >= 0 && (cur.kind(1) == TK_ASSIGN || cur.kind(1) == TK_ADD_ASSIGN || cur.kind(1) == TK_SUB_ASSIGN)) {
            const uint8_t k = cur.kind(1);
            SpvVal old;
            if (k != TK_ASSIGN) old = primary(depth); else cur.pos++;
            cur.pos++;
            const SpvVal v = rvalue(assignment(depth + 1));
            if (error) return v;
            return set_pointer(var, k == TK_ASSIGN ? v : advance(old, v, k == TK_SUB_ASSIGN));
        }
        const SpvVal to = conditional(depth + 1);
        const uint8_t k = cur.kind(), o = compound(k);
        if (error || (k != TK_ASSIGN && !o)) return to;
        const uint32_t tok = cur.pos++;
        SpvVal v = rvalue(assignment(depth + 1));
        if (error) return v;
        if (to.kind != V_PLACE) { fail(FE_ASSIGN, tok); return v; }
        if (o) v = arith(o, rvalue(to), v);
        if (error) { error_tok = tok; return v; }
        v = implicit(v, to.tid);
        store(to, v);
        if (error) error_tok = tok;
        return v;
    }
    __device__ SpvVal expression(int depth) {
        SpvVal v = assignment(depth + 1);
        while (!error && cur.match(TK_COMMA)) v = assignment(depth + 1);
        return v;
    }

    // ---- calls
    __device__ __noinline__ SpvVal call(int depth) {
        const uint32_t tok = cur.pos;
        cur.pos += 2;
        SpvVal arg[SPV_ARGS];
        uint32_t n = 0;
        const int32_t s = tu_find_sym(*env, ts->d_src, env->sym_hash, ts->d_val[tok], ts->d_src + ts->d_off[tok], ts->d_len[tok]);
        const bool own = s >= 0 && env->syms[s].kind == SYM_FUNC;
        while (!error && cur.kind() != TK_RPAREN) {
            if (n >= SPV_ARGS) { fail(FE_MANY_ARGS); return SpvVal{}; }
            if (!own && cur.kind() == TK_STR) { arg[n] = text(); n++; }
            else arg[n++] = rvalue(assignment(depth + 1));
            if (!cur.match(TK_COMMA)) break;
        }
        if (error) return SpvVal{};
        if (!cur.match(TK_RPAREN)) { fail(FE_SYNTAX); return SpvVal{}; }
        if (!own) return builtin_call(tok, arg, n);

        uint32_t job = 0;
        while (job < num_jobs && jobs[job].sym_id != (uint32_t)s) job++;
        if (job == num_jobs && sycl) return outside_function(tok, (uint32_t)s, arg, n);
        if (job == num_jobs) { fail(FE_SPV_BODY, tok); return SpvVal{}; }
        int64_t size[3];
        if (is_kernel(jobs[job].body_start, size)) { fail(FE_SPV_KERNEL, tok); return SpvVal{}; }
        const TypeRec f = ty(jobs[job].type_id);
        uint32_t want = f.members_count;
        if (want == 1 && ty(env->params[f.members_start].type_id).kind == TY_VOID) want = 0;
        if (n != want) { fail(FE_SPV_ARGS, tok); return SpvVal{}; }
        SpvRoot roots[SPV_ARGS];
        for (uint32_t i = 0; i < n; i++) {
            roots[i] = SpvRoot{};
            const uint32_t p = ty_decay(*env, env->params[f.members_start + i].type_id);
            arg[i] = implicit(arg[i], p);
            if (error) { error_tok = tok; return SpvVal{}; }
            if (arg[i].kind == V_PTR) {
                roots[i] = arg[i].root;
                if (!roots[i].whole) { fail(FE_SPV_POINTER, tok); return SpvVal{}; }
                // The function gets the variable as an argument, once: pointers to the same memory must not meet in a shader.
                if (roots[i].cls == SC_FUNCTION) {
                    roots[i].base = 0;
                    for (uint32_t k = 0; k < i && !roots[i].base; k++)
                        if (arg[k].kind == V_PTR && roots[k].cls == SC_FUNCTION && !roots[k].base && arg[k].root.base == arg[i].root.base && roots[k].mode == roots[i].mode) roots[i].base = k + 1;
                }
            } else if (arg[i].truth) arg[i] = as_int(arg[i], TID_BOOL);
            else if (sycl && ty(p).kind == TY_PTR) roots[i].elem = arg[i].tid;   // the address spaces of the argument
        }
        const uint32_t fn = function(job, roots, n);
        if (num_calls < SPV_CALLS) sc->calls[num_calls++] = func << 16 | fn; else fail(FE_SPV_LARGE);
        const uint32_t ret = sycl && ty(f.base).kind == TY_PTR ? known_type(result_slot(job, f, roots, n)) : f.base, type = t_mem(ret);
        alive();
        const uint32_t id = next_id++, at = body.n;
        body.put(0); body.put(type); body.put(id); body.put(sc->funcs[fn].id);
        for (uint32_t i = 0; i < n; i++) {
            if (arg[i].kind == V_PTR && roots[i].cls == SC_FUNCTION && !roots[i].base) body.put(arg[i].root.base);
            if (arg[i].kind == V_PTR && roots[i].mode == 0) continue;
            body.put(arg[i].id);
        }
        if (at < body.cap) body.w[at] = OP_CALL | (body.n - at) << 16;
        if (ty(f.base).kind == TY_VOID) return SpvVal{};
        if (ty(f.base).kind == TY_BOOL) { SpvVal v = truth(not_zero(id, TID_BOOL)); v.tid = TID_BOOL; return v; }
        return value(plain(ret), id);
    }
    // The number of a function, which is compiled later. In shaders there is one for each combination of buffers.
    __device__ __noinline__ uint32_t function(uint32_t job, const SpvRoot* roots, uint32_t n) {
        for (uint32_t i = 0; i < num_funcs; i++) {
            const SpvFunc& f = sc->funcs[i];
            if (f.job != job) continue;
            uint32_t k = 0;
            while (k < n && f.roots[k].base == roots[k].base && f.roots[k].mode == roots[k].mode && f.roots[k].cls == roots[k].cls &&
                   f.roots[k].elem == roots[k].elem && f.roots[k].var == roots[k].var) k++;
            if (k == n) return i;
        }
        if (num_funcs >= SPV_FUNCS) { fail(FE_SPV_LARGE); return 0; }
        SpvFunc& f = sc->funcs[num_funcs];
        f.job = job; f.id = next_id++;
        for (uint32_t k = 0; k < SPV_ARGS; k++) f.roots[k] = k < n ? roots[k] : SpvRoot{};
        return num_funcs++;
    }
    // A string literal, which only printf takes
    __device__ __noinline__ SpvVal text() {
        const uint32_t off = tu_alloc_data(*env, 1, 1), at = off;
        uint32_t len = 0;
        while (cur.kind() == TK_STR) {
            const char* s = cur.tok_str();
            const uint32_t end = cur.tok_len() ? cur.tok_len() - 1 : 0;
            for (uint32_t i = 1; i < end;) {
                const int c = s[i] == '\\' ? (i++, decode_escape_char(s, i, end)) : (unsigned char)s[i++];
                if (tu_alloc_data(*env, 1, 1) + 1u >= env->data_cap) { fail(FE_SPV_LARGE); return SpvVal{}; }
                env->data[at + len++] = (uint8_t)c;
            }
            cur.pos++;
        }
        const uint32_t tid = tu_make_array(*env, in_space(TID_I8, SC_CONSTANT), len + 1, true);
        return rvalue(place(data_variable(tid, constant_at(tid, at), UINT32_MAX), tid, SC_CONSTANT, false, true));
    }

    // ---- initial values
    // Does a type have a part like this at the offset?
    __device__ __noinline__ bool holds(uint32_t in, uint32_t off, uint32_t tid, uint32_t size, int depth = 0) const {
        const TypeRec& t = ty(in);
        if (off == 0 && (tid != UINT32_MAX ? in == tid : t.size == size)) return true;
        if (off >= t.size || depth > 16) return false;
        if (t.kind == TY_ARRAY) return ty(t.base).size && holds(t.base, off % ty(t.base).size, tid, size, depth + 1);
        for (uint32_t k = 0; is_record(t) && k < t.members_count; k++) {
            const FieldRec& m = env->fields[t.members_start + k];
            if (m.offset <= off && holds(m.type_id, off - m.offset, tid, size, depth + 1)) return true;
        }
        return false;
    }
    struct Init {
        SpvCompiler& f;
        SpvVal root;
        int    depth;
        // The part of the variable at an offset: with the type if tid is given, else the largest one with the size
        __device__ __noinline__ SpvVal part(uint32_t off, uint32_t tid, uint32_t size) {
            SpvVal p = root;
            for (int i = 0; i < 32; i++) {
                const TypeRec t = f.ty(p.tid);
                if (off == 0 && (tid != UINT32_MAX ? p.tid == tid : t.size == size)) return p;
                uint32_t index = 0, next = 0, skip = 0;
                if (t.kind == TY_ARRAY && f.ty(t.base).size) { next = t.base; index = off / f.ty(next).size; skip = index * f.ty(next).size; }
                else if (is_record(t)) {
                    const bool one = f.is_union(t);
                    for (uint32_t k = 0; k < t.members_count; k++) {
                        const FieldRec& m = f.env->fields[t.members_start + k];
                        if (one ? f.holds(m.type_id, off, tid, size) : m.offset <= off) { index = k; if (one) break; }
                    }
                    next = f.env->fields[t.members_start + index].type_id; skip = f.env->fields[t.members_start + index].offset;
                } else break;
                if (is_record(t)) p = f.member_place(p, t, index);
                else { const uint32_t slot = p.slot; p = f.place(f.member_at(p, t, next, index), next, p.cls, p.laid); p.slot = slot; }
                off -= skip;
            }
            return SpvVal{};
        }
        __device__ void clear(uint32_t off, uint32_t size) {
            const SpvVal p = part(off, UINT32_MAX, size);
            if (p.kind == V_PLACE) f.op(OP_STORE, p.id, f.null_of(f.t_mem(p.tid)));
        }
        __device__ __noinline__ void value(uint32_t off, uint32_t tid, const FieldRec* bits) {
            const SpvVal p = part(off, tid, 0);
            if (bits || p.kind != V_PLACE) { f.fail(FE_SPV_TYPE); return; }
            f.initialize(p, false, depth + 1);
        }
        __device__ __noinline__ bool repeat(uint32_t off, uint32_t step, uint32_t size, uint32_t count) {
            for (uint32_t i = 1; i <= count; i++) {
                const SpvVal from = part(off, UINT32_MAX, size), to = part(off + i * step, UINT32_MAX, size);
                if (from.kind != V_PLACE || to.kind != V_PLACE || from.tid != to.tid) return false;
                f.op(OP_STORE, to.id, f.val(OP_LOAD, f.t_mem(from.tid), from.id));
            }
            return true;
        }
        __device__ void problem(InitProblem p) { f.fail(p == INIT_DEEP ? FE_DEEP : FE_NO_MEMBER); }
    };
    // The value at the cursor, into a variable or a part of one. `fresh`: the memory has no value yet.
    __device__ __noinline__ void initialize(const SpvVal& to, bool fresh, int depth) {
        if (too_deep(depth)) { fail(FE_DEEP); return; }
        const TypeRec t = ty(to.tid);
        if (cur.kind() == TK_LBRACE && t.kind == TY_VEC) {
            cur.pos++;
            SpvVal part[16];
            uint32_t n = 0;
            while (cur.kind() != TK_RBRACE && !error) {
                if (n >= t.array_len) { fail(FE_SPV_ARGS); return; }
                part[n++] = convert(assignment(depth + 1), t.base);
                if (!cur.match(TK_COMMA)) break;
            }
            if (!cur.match(TK_RBRACE)) fail(FE_SYNTAX);
            if (error) return;
            const uint32_t zero = splat_number(plain(t.base), 0);
            while (n < t.array_len) part[n++] = value(plain(t.base), zero);
            store(to, value(plain(to.tid), construct(to.tid, part, n)));
            return;
        }
        if (cur.kind() == TK_LBRACE && !ty_has_parts(t)) {
            cur.pos++;
            store(to, assignment(depth + 1));
            cur.match(TK_COMMA);
            if (!cur.match(TK_RBRACE)) fail(FE_SYNTAX);
            return;
        }
        if (cur.kind() == TK_LBRACE) {
            if (fresh) op(OP_STORE, to.id, null_of(t_mem(to.tid)));
            cur.pos++;
            const LocalTypedefTable lt = tables();
            Init out{*this, to, depth};
            InitList<Init> list{out, cur, *env, &lt, depth, true};
            list.run(to.tid, 0);
            if (!cur.match(TK_RBRACE)) fail(FE_SYNTAX);
            return;
        }
        if (t.kind == TY_ARRAY) { fail(FE_ARRAY_INIT); return; }
        store(to, assignment(depth + 1));
    }

    // ---- declarations
    __device__ __noinline__ int32_t add_local(uint32_t tok, uint32_t tid, const SpvLocal& more) {
        if (num_locals >= SPV_LOCALS) { fail(FE_MANY_LOCALS); return 0; }
        LocalVar& l = sc->locals[num_locals];
        l = LocalVar{};
        l.name_hash = ts->d_val[tok]; l.name_off = ts->d_off[tok]; l.name_len = ts->d_len[tok]; l.type_id = tid;
        l.prev_local = sc->local_hash[l.name_hash & 255u];
        sc->local_hash[l.name_hash & 255u] = (int16_t)num_locals;
        sc->more[num_locals] = more;
        return (int32_t)num_locals++;
    }
    __device__ void open_scope() {
        if (num_scopes >= SPV_SCOPES) { fail(FE_DEEP); return; }
        sc->scope_locals[num_scopes] = num_locals; sc->scope_typedefs[num_scopes++] = num_typedefs;
    }
    __device__ void close_scope() {
        if (num_scopes == 0) return;
        num_scopes--;
        while (num_locals > sc->scope_locals[num_scopes]) { num_locals--; sc->local_hash[sc->locals[num_locals].name_hash & 255u] = sc->locals[num_locals].prev_local; }
        num_typedefs = sc->scope_typedefs[num_scopes];
    }
    __device__ __noinline__ uint32_t group_variable(uint32_t tid, uint32_t length = 0) {  // `length`: a specialization constant
        uint32_t type;
        if (length) { const uint32_t w[2] = {t_mem(tid), length}; type = intern(OP_T_ARRAY, 0, w, 2); }
        else type = t_mem(tid);
        const uint32_t ptr = t_pointer(type, SC_LOCAL), id = next_id++;
        types.put(0);
        emit(types, OP_VARIABLE, ptr, id, (uint32_t)SC_LOCAL);
        return id;
    }
    // One name of a declaration, with its initial value
    __device__ __noinline__ void declared_name(uint32_t base, uint16_t flags, int depth) {
        const LocalTypedefTable lt = tables();
        uint32_t name = UINT32_MAX;
        const uint32_t start = cur.pos;
        uint32_t tid = parse_declarator(cur, *env, base, name, false, 0, &lt);
        uint16_t f2 = 0, a2 = 0;
        skip_gnu_attrs(cur, *env, f2, a2);
        if (name == UINT32_MAX) { fail(FE_SYNTAX, start); return; }
        if (flags & SF_TYPEDEF) {
            if (num_typedefs >= SPV_TYPEDEFS) { fail(FE_MANY_LOCALS); return; }
            sc->typedefs[num_typedefs++] = {ts->d_val[name], ts->d_off[name], ts->d_len[name], tid};
        } else if (ty(tid).kind == TY_FUNC) {
            fail(FE_SPV_TYPE, name);
        } else {
            const bool init = cur.match(TK_ASSIGN);
            if (init && ty(tid).kind == TY_ARRAY && !ty(tid).is_complete)
                tid = tu_make_array(*env, ty(tid).base, count_init_array_len(cur, *env, ty(tid).base, &lt, true), true);
            uint32_t inner = tid;
            while (ty(inner).kind == TY_ARRAY) inner = ty(inner).base;
            const uint8_t as = ty(inner).addr_space;
            SpvLocal m{};
            if (as == AS_LOCAL) {
                if (init) { fail(FE_SPV_LOCAL_INIT, name); return; }
                m.id = group_variable(tid); m.cls = SC_LOCAL;
                add_local(name, tid, m);
            } else if (as == AS_CONSTANT) {
                if (!init) { fail(FE_SPV_LOCAL_INIT, name); return; }
                const uint32_t off = tu_alloc_data(*env, ty(tid).size, ty(tid).align ? ty(tid).align : 1);
                if (off + ty(tid).size > env->data_cap) { fail(FE_SPV_LARGE); return; }
                emit_global_init(cur, *env, off, tid, 0, SEC_DATA, &lt);
                m.id = data_variable(tid, constant_at(tid, off), UINT32_MAX); m.cls = shader() ? SC_PRIVATE : SC_CONSTANT;
                add_local(name, tid, m);
            } else if (as == AS_GLOBAL) {
                fail(FE_SPV_SPACE, name);
            } else if (ty(tid).kind == TY_PTR && shader()) {
                m.is_ptr = 1; m.cls = SC_FUNCTION;
                m.id = variable(TID_I32);
                SpvVal v;
                if (init) v = rvalue(assignment(depth + 1));
                if (error) return;
                const int32_t li = add_local(name, tid, m);
                if (init) set_pointer(li, convert(v, tid));
            } else if (sycl && ty(tid).kind == TY_PTR) pointer_declaration(name, tid, init, depth);
            else {
                if (sycl && holds_pointer(tid)) { m.slot = known_slot(own_key + name * 0x9E3779B1ull, adopt(tid, UINT32_MAX), 1); tid = known_type(m.slot); }
                m.id = variable(tid); m.cls = SC_FUNCTION;
                SpvVal to = place(m.id, tid, SC_FUNCTION, false, true);
                to.slot = m.slot;
                // The name is visible in its own initial value.
                add_local(name, tid, m);
                if (init) initialize(to, true, depth + 1);
            }
        }
    }
    __device__ __noinline__ void declaration(int depth) {
        const LocalTypedefTable lt0 = tables();
        uint16_t flags = 0, align = 0;
        const uint32_t base = parse_type_specifiers(cur, *env, flags, align, 0, &lt0);
        while (!error && cur.kind() != TK_SEMI && cur.pos < cur.end) {
            declared_name(base, flags, depth);
            if (error || !cur.match(TK_COMMA)) break;
        }
        if (!error && !cur.match(TK_SEMI)) fail(FE_SEMI);
    }

    __device__ __noinline__ void pointer_declaration(uint32_t name, uint32_t tid, bool init, int depth) {
        const bool braces = init && cur.kind() == TK_LBRACE;
        SpvVal v;
        if (braces) cur.pos++;
        if (init && !(braces && cur.kind() == TK_RBRACE)) v = rvalue(assignment(depth + 1));
        if (braces) { cur.match(TK_COMMA); if (!cur.match(TK_RBRACE)) fail(FE_SYNTAX); }
        if (error) return;
        if (init && v.kind != V_VOID) { v = implicit(v, tid); if (error) return; }
        const bool sure = v.kind != V_VOID && !v.con;
        const uint32_t slot = known_slot(own_key + name * 0x9E3779B1ull, adopt(tid, sure ? v.tid : UINT32_MAX), sure ? 3 : 1);
        SpvLocal m{};
        m.cls = SC_FUNCTION; m.slot = slot;
        if (sure) sc->known[slot - SLOT_KNOWN].tid = adopt(tid, v.tid);
        m.id = variable(known_type(slot));
        add_local(name, known_type(slot), m);
        SpvVal to = place(m.id, known_type(slot), SC_FUNCTION, false, true);
        to.slot = slot;
        if (init) store(to, v.kind == V_VOID ? integer(TID_I32, 0) : v);
    }

    // ---- statements
    // Returns where the case labels of a switch are that starts here: [cur.pos, end)
    __device__ __noinline__ void find_cases(uint32_t from, uint32_t end, uint32_t tid) {
        const LocalTypedefTable lt = tables();
        int depth = 0;
        for (uint32_t p = from; p < end && !error; p++) {
            const uint8_t k = ts->d_kind[p];
            if (k == TK_LBRACE) depth++;
            else if (k == TK_RBRACE) depth--;
            else if (k == TK_SWITCH) {  // has its own cases
                p++;
                TokCursor c{ts, p, end, nullptr};
                c.skip_balanced(TK_LPAREN, TK_RPAREN);
                c.skip_balanced(TK_LBRACE, TK_RBRACE);
                p = c.pos - 1;
            } else if (k == TK_CASE || k == TK_DEFAULT) {
                if (depth != 1) { fail(FE_SPV_CASE, p); return; }
                if (num_cases >= SPV_CASES) { fail(FE_MANY_CASES, p); return; }
                const uint32_t i = num_cases++;
                case_tok[i] = p;
                // Labels in a row are one block.
                uint32_t q = i > sw_first ? case_tok[i - 1] + 1 : 0;
                if (i > sw_first && ts->d_kind[case_tok[i - 1]] == TK_CASE) while (q < p && ts->d_kind[q] != TK_COLON) q++;
                case_label[i] = i > sw_first && q + 1 == p ? case_label[i - 1] : next_id++;
                case_val[i] = 0;
                if (k == TK_CASE) {
                    TokCursor c{ts, p + 1, end, &sc->dscr};
                    case_val[i] = eval_const_expr_lt(c, *env, &lt, 0);
                    if (c.kind() == TK_ELLIPSIS) { fail(FE_SPV_CASE, p); return; }
                    if (ty(tid).size == 4) case_val[i] = (int64_t)(uint32_t)case_val[i];
                } else sw_default = case_label[i];
            }
        }
    }
    __device__ __noinline__ void switch_statement(int depth) {
        cur.pos++;
        if (!cur.match(TK_LPAREN)) { fail(FE_SYNTAX); return; }
        SpvVal v = rvalue(expression(depth + 1));
        if (error) return;
        if (!cur.match(TK_RPAREN) || cur.kind() != TK_LBRACE) { fail(FE_SYNTAX); return; }
        if (!ty_is_int(ty(v.tid))) { fail(FE_SPV_OPERANDS); return; }
        v = convert(v, ty_int_promote(*env, v.tid));
        const uint32_t s_brk = brk, s_first = sw_first, s_count = sw_count, s_default = sw_default, s_cases = num_cases;
        TokCursor c = cur;
        c.skip_balanced(TK_LBRACE, TK_RBRACE);
        sw_first = num_cases; sw_default = 0;
        find_cases(cur.pos, c.pos, v.tid);
        if (error) return;
        sw_count = num_cases - sw_first;
        const uint32_t merge = next_id++;
        op(OP_SELECTION_MERGE, merge, 0u);
        const bool wide = ty(v.tid).size == 8;
        const uint32_t at = body.n;
        body.put(0); body.put(v.id); body.put(sw_default ? sw_default : merge);
        for (uint32_t i = sw_first; i < num_cases; i++) {
            if (ts->d_kind[case_tok[i]] == TK_DEFAULT) continue;
            body.put((uint32_t)case_val[i]);
            if (wide) body.put((uint32_t)((uint64_t)case_val[i] >> 32));
            body.put(case_label[i]);
        }
        if (at < body.cap) body.w[at] = OP_SWITCH | (body.n - at) << 16;
        dead = true;
        brk = merge;
        statement(depth + 1);
        jump(merge);
        begin(merge);
        brk = s_brk; sw_first = s_first; sw_count = s_count; sw_default = s_default; num_cases = s_cases;
    }
    __device__ __noinline__ uint32_t condition(int depth) {
        if (!cur.match(TK_LPAREN)) { fail(FE_SYNTAX); return 1; }
        const uint32_t c = as_truth(expression(depth + 1));
        if (!error && !cur.match(TK_RPAREN)) fail(FE_SYNTAX);
        return c;
    }
    __device__ __noinline__ void loop(int depth) {  // for and while
        const bool is_for = cur.kind() == TK_FOR;
        cur.pos++;
        open_scope();
        uint32_t test = 0, step = 0, step_end = 0;
        if (is_for) {
            if (!cur.match(TK_LPAREN)) { fail(FE_SYNTAX); return; }
            const LocalTypedefTable lt = tables();
            if (is_type_start(cur, *env, &lt)) declaration(depth + 1);
            else { if (cur.kind() != TK_SEMI) expression(depth + 1); if (!error && !cur.match(TK_SEMI)) fail(FE_SEMI); }
            if (error) return;
        }
        const uint32_t head = next_id++, first = next_id++, inside = next_id++, next = next_id++, merge = next_id++;
        jump_alive(head);
        begin(head);
        op(OP_LOOP_MERGE, merge, next, 0u);
        jump(first);
        begin(first);
        if (is_for) {
            if (cur.kind() != TK_SEMI) test = as_truth(expression(depth + 1));
            if (!error && !cur.match(TK_SEMI)) fail(FE_SEMI);
            step = cur.pos;
            for (int open = 0; cur.pos < cur.end && (open > 0 || cur.kind() != TK_RPAREN); cur.pos++) open += cur.kind() == TK_LPAREN ? 1 : cur.kind() == TK_RPAREN ? -1 : 0;
            step_end = cur.pos++;
        } else test = condition(depth);
        if (error) return;
        if (test) branch(test, inside, merge); else jump(inside);
        begin(inside);
        const uint32_t s_brk = brk, s_cont = cont;
        brk = merge; cont = next;
        statement(depth + 1);
        jump(next);
        begin(next);
        brk = s_brk; cont = s_cont;
        if (step < step_end && !error) {
            const uint32_t after = cur.pos;
            cur.pos = step;
            expression(depth + 1);
            if (cur.pos != step_end) fail(FE_SYNTAX);
            cur.pos = after;
        }
        jump(head);
        begin(merge);
        close_scope();
    }
    __device__ void jump_alive(uint32_t label) { alive(); jump(label); }
    __device__ __noinline__ void do_loop(int depth) {
        cur.pos++;
        const uint32_t head = next_id++, inside = next_id++, next = next_id++, merge = next_id++;
        jump_alive(head);
        begin(head);
        op(OP_LOOP_MERGE, merge, next, 0u);
        jump(inside);
        begin(inside);
        const uint32_t s_brk = brk, s_cont = cont;
        brk = merge; cont = next;
        statement(depth + 1);
        jump(next);
        begin(next);
        brk = s_brk; cont = s_cont;
        if (error) return;
        if (!cur.match(TK_WHILE)) { fail(FE_SYNTAX); return; }
        const uint32_t c = condition(depth);
        if (!error && !cur.match(TK_SEMI)) fail(FE_SEMI);
        branch(c, head, merge);
        begin(merge);
    }
    __device__ __noinline__ void statement(int depth) {
        if (error) return;
        if (too_deep(depth)) { fail(FE_DEEP); return; }
        const uint8_t k = cur.kind();
        switch (k) {
            case TK_SEMI: cur.pos++; return;
            case TK_LBRACE: {
                cur.pos++;
                open_scope();
                while (!error && cur.kind() != TK_RBRACE && cur.pos < cur.end) statement(depth + 1);
                if (!error && !cur.match(TK_RBRACE)) fail(FE_SYNTAX);
                close_scope();
                return;
            }
            case TK_IF: {
                cur.pos++;
                const uint32_t c = condition(depth);
                if (error) return;
                const uint32_t yes = next_id++, no = next_id++, merge = next_id++;
                alive();
                const uint32_t at = body.n;
                op(OP_SELECTION_MERGE, merge, 0u);
                branch(c, yes, merge);
                begin(yes);
                statement(depth + 1);
                bool reached = !dead;
                jump(merge);
                if (cur.match(TK_ELSE)) {
                    if (at + 6 < body.cap) body.w[at + 6] = no;  // the second label of the branch
                    begin(no);
                    statement(depth + 1);
                    reached = reached || !dead;
                    jump(merge);
                } else reached = true;
                begin(merge);
                if (!reached) { op(OP_UNREACHABLE); dead = true; }
                return;
            }
            case TK_WHILE: case TK_FOR: loop(depth); return;
            case TK_DO: do_loop(depth); return;
            case TK_SWITCH: switch_statement(depth); return;
            case TK_CASE: case TK_DEFAULT: {
                uint32_t i = sw_first;
                while (i < sw_first + sw_count && case_tok[i] != cur.pos) i++;
                if (i == sw_first + sw_count) { fail(FE_STRAY_JUMP); return; }
                if (block != case_label[i] || dead) { if (!dead) jump(case_label[i]); if (block != case_label[i]) begin(case_label[i]); }
                while (cur.pos < cur.end && cur.kind() != TK_COLON) {
                    if (cur.kind() == TK_QUEST) { int q = 1; cur.pos++; while (cur.pos < cur.end && q) { if (cur.kind() == TK_QUEST) q++; if (cur.kind() == TK_COLON) q--; cur.pos++; } continue; }
                    cur.pos++;
                }
                cur.pos++;
                return;
            }
            case TK_BREAK: case TK_CONTINUE: {
                const uint32_t to = k == TK_BREAK ? brk : cont;
                if (!to) { fail(FE_STRAY_JUMP); return; }
                cur.pos++;
                if (!cur.match(TK_SEMI)) { fail(FE_SEMI); return; }
                jump(to);
                return;
            }
            case TK_RETURN: {
                cur.pos++;
                if (cur.match(TK_SEMI)) { op(OP_RETURN); dead = true; return; }
                SpvVal v = expression(depth + 1);
                if (error) return;
                if (!cur.match(TK_SEMI)) { fail(FE_SEMI); return; }
                if (ty(ret_tid).kind == TY_VOID) { op(OP_RETURN); dead = true; return; }
                v = implicit(v, ret_tid);
                if (error) return;
                if (sycl && !same_memory(v.tid, ret_tid)) {
                    if (!v.con) again(ret_slot, v.tid, ret_tid);
                    v = value(ret_tid, null_of(t_mem(ret_tid)));
                }
                if (error) return;
                if (v.kind == V_PTR) { fail(FE_SPV_POINTER); return; }
                if (v.truth) v = as_int(v, ret_tid);
                op(OP_RETURN_VALUE, v.id);
                dead = true;
                return;
            }
            case TK_GOTO: fail(FE_SPV_GOTO); return;
            case TK_STATIC_ASSERT: cur.pos++; cur.skip_balanced(TK_LPAREN, TK_RPAREN); cur.match(TK_SEMI); return;
            default: break;
        }
        if (k == TK_IDENT && cur.kind(1) == TK_COLON) { cur.pos += 2; return; }  // a label that nothing can jump to
        const LocalTypedefTable lt = tables();
        if (k == TK_ATTRIBUTE) {  // of a loop
            TokCursor c = cur;
            uint16_t f = 0, a = 0;
            skip_gnu_attrs(c, *env, f, a);
            if (c.kind() == TK_FOR || c.kind() == TK_WHILE || c.kind() == TK_DO) { cur.pos = c.pos; statement(depth + 1); return; }
        }
        if (is_type_start(cur, *env, &lt)) { declaration(depth); return; }
        expression(depth + 1);
        if (!error && !cur.match(TK_SEMI)) fail(FE_SEMI);
    }

    // ---- functions
    // Looks for kernel and reqd_work_group_size(x, y, z) in the declaration before a body.
    __device__ __noinline__ bool is_kernel(uint32_t body_start, int64_t* size) {
        bool kernel = false;
        size[0] = 0;
        uint32_t p = body_start;
        while (p > tu_start && ts->d_kind[p - 1] != TK_SEMI && ts->d_kind[p - 1] != TK_RBRACE) p--;
        for (; p < body_start; p++) {
            if (ts->d_kind[p] != TK_IDENT) continue;
            if (ts->d_val[p] == spv_h("__cl_kernel")) kernel = true;
            if ((ts->d_val[p] == spv_h("reqd_work_group_size") || ts->d_val[p] == spv_h("__reqd_work_group_size__")) && ts->d_kind[p + 1] == TK_LPAREN) {
                TokCursor c{ts, p + 2, body_start, &sc->dscr};
                for (int i = 0; i < 3; i++) { size[i] = parse_const_expr(c, *env, 0); c.match(TK_COMMA); }
            }
        }
        return kernel;
    }
    __device__ __noinline__ void entry_point(uint32_t id, const SymRec& s, const int64_t* size) {
        // The variables behind the name are added when all functions are done.
        emit(entries, 0u, id, s.name_off, s.name_len);
        if (size[0] > 0) emit(modes, OP_EXEC_MODE, id, 17u, (uint32_t)size[0], (uint32_t)size[1], (uint32_t)size[2]);
        else if (shader()) emit(modes, OP_EXEC_MODE, id, 17u, 1u, 1u, 1u);
    }
    __device__ __noinline__ void name_local(const FuncParamRec& p, uint32_t tid, const SpvLocal& m) {
        if (num_locals >= SPV_LOCALS) { fail(FE_MANY_LOCALS); return; }
        LocalVar& l = sc->locals[num_locals];
        l = LocalVar{};
        l.name_hash = p.name_hash; l.name_off = p.name_off; l.name_len = p.name_len; l.type_id = tid;
        l.prev_local = sc->local_hash[l.name_hash & 255u];
        sc->local_hash[l.name_hash & 255u] = (int16_t)num_locals;
        sc->more[num_locals++] = m;
    }
    // Arguments of a kernel for Vulkan or OpenGL: buffers get the bindings 0, 1, ... in their order; all others are one block,
    // push constants in Vulkan and the buffer behind the last one in OpenGL.
    __device__ __noinline__ void shader_arguments(const TypeRec& f, uint32_t count) {
        uint32_t binding = 0, scalars = 0, end = 0;
        uint32_t tids[SPV_ARGS], offs[SPV_ARGS], which[SPV_ARGS];
        for (uint32_t i = 0; i < count; i++) {
            const FuncParamRec p = env->params[f.members_start + i];
            const uint32_t tid = ty_decay(*env, p.type_id);
            const TypeRec t = ty(tid);
            if (t.kind != TY_PTR) {
                if (t.kind == TY_BOOL) { fail(FE_SPV_TYPE); return; }
                const uint32_t al = t.align ? t.align : 1;
                end = (end + al - 1) & ~(al - 1);
                tids[scalars] = tid; offs[scalars] = end; which[scalars++] = i;
                end += t.size;
                continue;
            }
            const uint32_t elem = t.base;
            SpvLocal m{};
            m.is_ptr = 1; m.set = 1; m.cls = SC_FUNCTION;
            if (ty(elem).addr_space == AS_LOCAL) {
                // The host gives the length as a specialization constant.
                const uint32_t w[1] = {1u}, type = t_int(4), n = next_id++;
                types.put(0);
                emit(types, OP_SPEC_CONSTANT, type, n, w[0]);
                emit(decos, OP_DECORATE, n, 1u, 3u + num_specs++);
                m.root = {group_variable(elem, n), elem, elem, 1, SC_LOCAL, 0, 1};
            } else {
                if (ty(elem).addr_space != AS_GLOBAL && ty(elem).addr_space != AS_CONSTANT) { fail(FE_SPV_SPACE); return; }
                if (ty(elem).kind == TY_VOID) { fail(FE_SPV_TYPE); return; }
                m.root = {buffer(elem, binding++), elem, elem, 2, SC_UNIFORM, 1, 1};
            }
            m.id = variable(TID_I32);
            op(OP_STORE, m.id, number(TID_I32, 0));
            name_local(p, tid, m);
        }
        if (scalars == 0 || error) return;
        const bool push = target == SPV_VULKAN;
        uint32_t m[SPV_ARGS];
        pushed = push;
        for (uint32_t i = 0; i < scalars; i++) m[i] = t_mem(tids[i], true);
        pushed = false;
        const uint32_t block_type = next_id++;
        types.put(0);
        types.put(OP_T_STRUCT | (scalars + 2u) << 16); types.put(block_type);
        for (uint32_t i = 0; i < scalars; i++) types.put(m[i]);
        emit(decos, OP_DECORATE, block_type, push ? 2u : 3u);
        for (uint32_t i = 0; i < scalars; i++) emit(decos, OP_MEMBER_DECORATE, block_type, i, 35u, offs[i]);
        const uint8_t cls = push ? SC_PUSH : SC_UNIFORM;
        const uint32_t type = t_pointer(block_type, cls), args = next_id++;
        types.put(0);
        emit(types, OP_VARIABLE, type, args, (uint32_t)cls);
        if (!push) { emit(decos, OP_DECORATE, args, 34u, 0u); emit(decos, OP_DECORATE, args, 33u, binding); }
        for (uint32_t i = 0; i < scalars; i++) {
            const uint32_t id = variable(tids[i]);
            store(place(id, tids[i], SC_FUNCTION, false), rvalue(place(chain(args, tids[i], cls, true, number(TID_U32, i)), tids[i], cls, true)));
            SpvLocal l{};
            l.id = id; l.cls = SC_FUNCTION;
            name_local(env->params[f.members_start + which[i]], tids[i], l);
        }
    }
    __device__ __noinline__ uint32_t buffer(uint32_t elem, uint32_t binding) {
        const uint32_t size = ty(elem).size, w[1] = {t_mem(elem, true)};
        bool fresh = false;
        const uint32_t array = intern(OP_T_RTARRAY, 0, w, 1, size, &fresh);
        if (fresh) emit(decos, OP_DECORATE, array, 6u, size);
        // NVIDIA's OpenGL takes two buffers of the same type for one, so each binding has its own. It also allows 16 in the whole
        // module, so kernels share them.
        fresh = false;
        const uint32_t b[1] = {array}, type = intern(OP_T_STRUCT, 0, b, 1, 2u + binding, &fresh);
        if (fresh) { emit(decos, OP_DECORATE, type, 3u); emit(decos, OP_MEMBER_DECORATE, type, 0u, 35u, 0u); }
        fresh = false;
        const uint32_t c[1] = {SC_UNIFORM}, id = intern(OP_VARIABLE, t_pointer(type, SC_UNIFORM), c, 1, 0, &fresh);
        if (fresh) { emit(decos, OP_DECORATE, id, 34u, 0u); emit(decos, OP_DECORATE, id, 33u, binding); }
        return id;
    }
    __device__ __noinline__ void compile(uint32_t index) {
        const SpvFunc fn = sc->funcs[index];
        const FuncJob& job = jobs[fn.job];
        const TypeRec f = ty(job.type_id);
        const SymRec sym = env->syms[job.sym_id];
        int64_t size[3];
        const bool kernel = is_kernel(job.body_start, size);
        job_now = fn.job;
        own_size = 0;
        if (kernel && shader() && size[0] > 0) {
            uint32_t c[3];
            for (int i = 0; i < 3; i++) c[i] = number(TID_U32, size[i]);
            own_size = intern(OP_C_COMPOSITE, type_op(OP_T_VECTOR, t_int(4), 3u), c, 3);
        }
        if (kernel) entry_point(fn.id, sym, size);
        func = index;
        ret_tid = f.base;
        if (sycl) {
            own_key = function_key(fn.job, fn.roots, SPV_ARGS) ^ 0x5555;
            ret_slot = 0;
            if (ty(f.base).kind == TY_PTR) { ret_slot = result_slot(fn.job, f, fn.roots, f.members_count < SPV_ARGS ? f.members_count : SPV_ARGS); ret_tid = known_type(ret_slot); }
        }
        body.n = vars.n = 0;
        num_locals = num_typedefs = num_scopes = num_cases = 0;
        sw_first = sw_count = sw_default = brk = cont = 0;
        for (uint32_t i = 0; i < 256; i++) sc->local_hash[i] = -1;
        sc->dscr.field_sp = sc->dscr.param_sp = 0;
        cur = {ts, job.body_start, job.body_end + 1, &sc->dscr};

        uint32_t count = f.members_count;
        if (count == 1 && ty(env->params[f.members_start].type_id).kind == TY_VOID) count = 0;
        if (count > SPV_ARGS) { fail(FE_MANY_ARGS); return; }
        if (kernel && ty(f.base).kind != TY_VOID) { fail(FE_SPV_KERNEL); return; }

        // The types of the parameters
        uint32_t ptype[SPV_ARGS * 2], pid[SPV_ARGS * 2], given[SPV_ARGS] = {}, params = 0;
        const bool args_in_buffers = kernel && shader();
        for (uint32_t i = 0; i < count && !args_in_buffers; i++) {
            const SpvRoot& r = fn.roots[i];
            const uint32_t tid = sycl && r.elem ? r.elem : ty_decay(*env, env->params[f.members_start + i].type_id);
            if (shader() && ty(tid).kind == TY_PTR) {
                if (r.cls == SC_FUNCTION && !r.base) {
                    // The caller's variable; an array of any length has its own type.
                    ptype[params++] = r.mode == 0 ? t_pointer(t_mem(r.elem), SC_FUNCTION) : t_pointer(t_mem(r.var), SC_FUNCTION);
                }
                if (r.mode != 0) ptype[params++] = t_int(4);
            } else if (kernel && is_record(ty(tid))) ptype[params++] = t_pointer(t_mem(tid), SC_FUNCTION);
            else ptype[params++] = t_mem(tid);
        }
        const uint32_t ret = t_mem(ret_tid);
        uint32_t w[SPV_ARGS * 2 + 1];
        w[0] = ret;
        for (uint32_t i = 0; i < params; i++) w[i + 1] = ptype[i];
        const uint32_t type = intern(OP_T_FUNCTION, 0, w, params + 1);
        emit(funcs, OP_FUNCTION, ret, fn.id, 0u, type);
        for (uint32_t i = 0; i < params; i++) { pid[i] = next_id++; emit(funcs, OP_PARAMETER, ptype[i], pid[i]); }
        // A function that is there for several combinations of buffers gives its name to one: NVIDIA's OpenGL goes by the
        // names. Mesa's OpenCL needs the names of all functions.
        bool named = false;
        for (uint32_t i = 0; i < index && target == SPV_OPENGL; i++) named |= sc->funcs[i].job == fn.job;
        if (!named) {
            names.put(OP_NAME | (2u + sym.name_len / 4u + 1u) << 16); names.put(fn.id);
            string(names, tu_str_ptr(*env, ts->d_src, sym.name_off), sym.name_len);
        }

        const uint32_t entry = next_id++;
        emit(funcs, OP_LABEL, entry);
        block = entry; dead = false;
        if (args_in_buffers) shader_arguments(f, count);
        for (uint32_t i = 0, k = 0; i < count && !args_in_buffers && !error; i++) {
            const FuncParamRec p = env->params[f.members_start + i];
            const uint32_t tid = sycl && fn.roots[i].elem ? fn.roots[i].elem : ty_decay(*env, p.type_id);
            SpvLocal m{};
            m.cls = SC_FUNCTION;
            if (shader() && ty(tid).kind == TY_PTR) {
                m.is_ptr = 1; m.set = 1; m.root = fn.roots[i];
                if (m.root.cls == SC_FUNCTION) m.root.base = given[i] = m.root.base ? given[m.root.base - 1] : pid[k++];
                m.id = variable(TID_I32);
                op(OP_STORE, m.id, m.root.mode != 0 ? pid[k++] : number(TID_I32, 0));
            } else if (kernel && is_record(ty(tid))) {
                emit(decos, OP_DECORATE, pid[k], 38u, 2u);  // ByVal
                m.id = pid[k++];
            } else { m.id = variable(tid); op(OP_STORE, m.id, pid[k++]); }
            name_local(p, tid, m);
        }
        if (!error) statement(0);
        if (!dead) { if (ty(f.base).kind == TY_VOID) op(OP_RETURN); else op(OP_UNREACHABLE); }
        for (uint32_t i = 0; i < vars.n && i < vars.cap; i++) funcs.put(vars.w[i]);
        for (uint32_t i = 0; i < body.n && i < body.cap; i++) funcs.put(body.w[i]);
        emit(funcs, OP_FUNCTION_END);
        if (vars.n > vars.cap || body.n > body.cap || funcs.n > funcs.cap) fail(FE_SPV_LARGE, job.body_start);
    }

    // The whole file. Returns the number of words, 0 after an error.
    __device__ __noinline__ uint32_t run(uint32_t* out, uint32_t out_cap) {
        next_id = 1;
        ext = next_id++;
        caps = shader() ? 1u << CAP_SHADER : 1u << CAP_KERNEL | 1u << CAP_ADDRESSES;
        uint32_t kernels = 0;
        for (uint32_t j = 0; j < num_jobs && !error; j++) {
            int64_t size[3];
            if (!is_kernel(jobs[j].body_start, size)) continue;
            job_now = j;
            sized |= size[0] > 0 ? 1 : 2;
            if (kernels++ == 0) for (int i = 0; i < 3; i++) group_size[i] = size[i];
            else if (size[0] != group_size[0] || size[1] != group_size[1] || size[2] != group_size[2]) sized |= 4;
            if (shader() && (sized & 3) == 3) fail(FE_SPV_GROUP, jobs[j].body_start);
            const SpvRoot none[1] = {};
            function(j, none, 0);
        }
        if (shader() && kernels) {
            // The host sets the size with the specialization constants 0, 1 and 2, if the kernels do not say it.
            const uint32_t uint = t_int(4), vec = type_op(OP_T_VECTOR, uint, 3u);
            uint32_t c[3];
            for (uint32_t i = 0; i < 3; i++) {
                if (sized & 1) { c[i] = number(TID_U32, group_size[i]); continue; }
                c[i] = next_id++;
                types.put(0);
                emit(types, OP_SPEC_CONSTANT, uint, c[i], 1u);
                emit(decos, OP_DECORATE, c[i], 1u, i);
            }
            if (sized & 1) size_vector = intern(OP_C_COMPOSITE, vec, c, 3);
            else {
                size_vector = next_id++;
                types.put(0);
                emit(types, OP_SPEC_COMPOSITE, vec, size_vector, c[0], c[1], c[2]);
                emit(decos, OP_DECORATE, size_vector, 11u, 25u);
            }
        }
        // Functions of a file without kernels are checked at least for OpenCL.
        for (uint32_t j = 0; j < num_jobs && !shader() && !sycl && !error; j++) { const SpvRoot none[1] = {}; function(j, none, 0); }
        for (uint32_t i = 0; i < num_funcs && !error; i++) compile(i);
        if (!error) check_recursion();
        if (error) return 0;

        SpvBuf o{out, 0, out_cap};
        const uint32_t version = 0x00010000u;
        o.put(0x07230203u); o.put(version); o.put(0u); o.put(next_id); o.put(0u);
        static constexpr uint32_t NUMBER[CAP_COUNT] = {1, 6, 4, 7, 39, 22, 11, 10, 4448, 4433, 4450, 4435, 12, 8};
        for (uint32_t c = 0; c < CAP_COUNT; c++) if (caps & 1u << c) emit(o, OP_CAPABILITY, NUMBER[c]);
        if (caps & (1u << CAP_STORE8 | 1u << CAP_PUSH8))  { o.put(OP_EXTENSION | 7u << 16); string(o, "SPV_KHR_8bit_storage", 20); }
        if (caps & (1u << CAP_STORE16 | 1u << CAP_PUSH16)) { o.put(OP_EXTENSION | 7u << 16); string(o, "SPV_KHR_16bit_storage", 21); }
        if (shader()) { o.put(OP_EXT_IMPORT | 6u << 16); o.put(ext); string(o, "GLSL.std.450", 12); }
        else          { o.put(OP_EXT_IMPORT | 5u << 16); o.put(ext); string(o, "OpenCL.std", 10); }
        if (shader()) emit(o, OP_MEMORY_MODEL, 0u, 1u); else emit(o, OP_MEMORY_MODEL, 2u, 2u);
        for (uint32_t i = 0; i + 4 <= entries.n; i += 4) {
            const uint32_t len = entries.w[i + 3], at = o.n;
            o.put(0); o.put(shader() ? 5u : 6u); o.put(entries.w[i + 1]);
            string(o, tu_str_ptr(*env, ts->d_src, entries.w[i + 2]), len);
            for (uint32_t b = 0; b < BI_COUNT; b++) if (builtin[b]) o.put(builtin[b]);
            if (at < o.cap) o.w[at] = OP_ENTRY | (o.n - at) << 16;
        }
        for (uint32_t i = 0; i < modes.n; i++) o.put(modes.w[i]);
        emit(o, OP_SOURCE, 3u, 102000u);
        for (uint32_t i = 0; i < names.n; i++) o.put(names.w[i]);
        for (uint32_t i = 0; i < decos.n; i++) o.put(decos.w[i]);
        for (uint32_t i = 0; i < types.n;) {  // each with its tag in front
            const uint32_t len = types.w[i + 1] >> 16;
            for (uint32_t k = 0; k < len; k++) o.put(types.w[i + 1 + k]);
            i += len + 1;
        }
        for (uint32_t i = 0; i < funcs.n; i++) o.put(funcs.w[i]);
        const bool full = names.n > names.cap || decos.n > decos.cap || types.n > types.cap || entries.n > entries.cap || modes.n > modes.cap || o.n > o.cap;
        if (full) { job_now = 0; fail(FE_SPV_LARGE, num_jobs ? jobs[0].body_start : tu_start); return 0; }
        return o.n;
    }
    __device__ __noinline__ void check_recursion() {
        for (uint32_t i = 0; i < num_funcs; i++) sc->level[i] = 0;
        for (bool more = true; more;) {
            more = false;
            for (uint32_t i = 0; i < num_calls; i++) {
                const uint32_t from = sc->calls[i] >> 16, to = sc->calls[i] & 0xFFFFu;
                if (sc->level[to] > sc->level[from]) continue;
                sc->level[to] = sc->level[from] + 1;
                more = true;
                if (sc->level[to] > num_funcs) { job_now = sc->funcs[to].job; fail(FE_SPV_RECURSION, jobs[job_now].body_start); return; }
            }
        }
    }
};
