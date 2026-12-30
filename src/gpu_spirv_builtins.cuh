// The built-in functions of OpenCL C. Part of SpvCompiler in gpu_spirv.cuh.

    template <typename... A> __device__ uint32_t inst(uint32_t number, uint32_t tid, A... a) { return val(OP_EXT_INST, t_mem(tid), ext, number, a...); }
    __device__ bool is_fp(uint32_t tid) const { return ty_is_float(ty(lane_tid(tid))); }
    __device__ bool is_int(uint32_t tid) const { return ty_is_int(ty(lane_tid(tid))); }
    __device__ uint32_t int_like(uint32_t tid, bool is_unsigned) {  // with components of the same size
        const uint32_t size = ty(lane_tid(tid)).size, lane = (size == 1 ? TID_I8 : size == 2 ? TID_I16 : size == 4 ? TID_I32 : TID_I64) + (is_unsigned ? 1u : 0u);
        return with_lanes(lane, lanes(tid));
    }
    __device__ uint32_t bits_of(const SpvVal& v) {
        const uint32_t to = int_like(v.tid, false);
        return t_mem(v.tid) == t_mem(to) ? v.id : val(OP_BITCAST, t_mem(to), v.id);
    }
    __device__ SpvVal unknown(uint32_t tok) { fail(FE_SPV_BUILTIN, tok); return SpvVal{}; }
    __device__ SpvVal bad_args(uint32_t tok) { fail(FE_SPV_ARGS, tok); return SpvVal{}; }

    // Converts all arguments to the type that the function works on; numbers become vectors if there is a vector.
    __device__ __noinline__ uint32_t unify(SpvVal* arg, uint32_t n, bool floats) {
        uint32_t tid = UINT32_MAX;
        for (uint32_t i = 0; i < n; i++) if (ty(arg[i].tid).kind == TY_VEC) { tid = arg[i].tid; break; }
        if (tid == UINT32_MAX) {
            tid = arg[0].tid;
            for (uint32_t i = 0; i < n; i++) if (!ty_is_arith(ty(arg[i].tid))) { fail(FE_SPV_OPERANDS); return TID_I32; }
            for (uint32_t i = 1; i < n; i++) if (plain(arg[i].tid) != plain(tid)) tid = ty_usual_arith(*env, tid, arg[i].tid);
            if (floats && !ty_is_float(ty(tid))) tid = TID_F32;
            if (ty(tid).kind == TY_BOOL) tid = TID_I32;
        }
        tid = plain(tid);
        for (uint32_t i = 0; i < n; i++) arg[i] = implicit(arg[i], tid);
        if (!error && (floats ? !is_fp(tid) : !is_int(tid) && !is_fp(tid))) fail(FE_SPV_OPERANDS);
        return tid;
    }

    // Functions of floating-point numbers whose arguments and result have the same type: the numbers in OpenCL.std and
    // in GLSL.std.450. 0xFFFF: not there.
    struct FloatFn { uint16_t args, cl, gl; };
    static constexpr uint16_t NO = 0xFFFF;
    __device__ __noinline__ static bool float_function(uint64_t h, FloatFn& f) {
#define FN(name, args, cl, gl) case spv_h(name): f = {args, cl, gl}; return true;
        switch (h) {
            FN("acos", 1, 0, 17) FN("acosh", 1, 1, 23) FN("acospi", 1, 2, NO) FN("asin", 1, 3, 16) FN("asinh", 1, 4, 22) FN("asinpi", 1, 5, NO)
            FN("atan", 1, 6, 18) FN("atan2", 2, 7, 25) FN("atanh", 1, 8, 24) FN("atanpi", 1, 9, NO) FN("atan2pi", 2, 10, NO) FN("cbrt", 1, 11, NO)
            FN("ceil", 1, 12, 9) FN("copysign", 2, 13, NO) FN("cos", 1, 14, 14) FN("cosh", 1, 15, 20) FN("cospi", 1, 16, NO) FN("erfc", 1, 17, NO)
            FN("erf", 1, 18, NO) FN("exp", 1, 19, 27) FN("exp2", 1, 20, 29) FN("exp10", 1, 21, NO) FN("expm1", 1, 22, NO) FN("fabs", 1, 23, 4)
            FN("fdim", 2, 24, NO) FN("floor", 1, 25, 8) FN("fma", 3, 26, 50) FN("fmax", 2, 27, 80) FN("fmin", 2, 28, 79) FN("fmod", 2, 29, NO)
            FN("hypot", 2, 32, NO) FN("log", 1, 37, 28) FN("log2", 1, 38, 30) FN("log10", 1, 39, NO) FN("log1p", 1, 40, NO) FN("logb", 1, 41, NO)
            FN("mad", 3, 42, NO) FN("maxmag", 2, 43, NO) FN("minmag", 2, 44, NO) FN("nextafter", 2, 47, NO) FN("pow", 2, 48, 26) FN("powr", 2, 50, 26)
            FN("remainder", 2, 51, NO) FN("rint", 1, 53, 2) FN("round", 1, 55, NO) FN("rsqrt", 1, 56, 32) FN("sin", 1, 57, 13) FN("sinh", 1, 59, 19)
            FN("sinpi", 1, 60, NO) FN("sqrt", 1, 61, 31) FN("tan", 1, 62, 15) FN("tanh", 1, 63, 21) FN("tanpi", 1, 64, NO) FN("tgamma", 1, 65, NO)
            FN("lgamma", 1, 35, NO) FN("trunc", 1, 66, 3)
            FN("half_cos", 1, 67, 14) FN("half_divide", 2, 68, NO) FN("half_exp", 1, 69, 27) FN("half_exp2", 1, 70, 29) FN("half_exp10", 1, 71, NO)
            FN("half_log", 1, 72, 28) FN("half_log2", 1, 73, 30) FN("half_log10", 1, 74, NO) FN("half_powr", 2, 75, 26) FN("half_recip", 1, 76, NO)
            FN("half_rsqrt", 1, 77, 32) FN("half_sin", 1, 78, 13) FN("half_sqrt", 1, 79, 31) FN("half_tan", 1, 80, 15)
            FN("native_cos", 1, 81, 14) FN("native_divide", 2, 82, NO) FN("native_exp", 1, 83, 27) FN("native_exp2", 1, 84, 29) FN("native_exp10", 1, 85, NO)
            FN("native_log", 1, 86, 28) FN("native_log2", 1, 87, 30) FN("native_log10", 1, 88, NO) FN("native_powr", 2, 89, 26) FN("native_recip", 1, 90, NO)
            FN("native_rsqrt", 1, 91, 32) FN("native_sin", 1, 92, 13) FN("native_sqrt", 1, 93, 31) FN("native_tan", 1, 94, 15)
            FN("degrees", 1, 96, 12) FN("mix", 3, 99, 46) FN("radians", 1, 100, 11) FN("step", 2, 101, 48) FN("smoothstep", 3, 102, 49) FN("sign", 1, 103, 6)
            FN("normalize", 1, 107, 69) FN("fast_normalize", 1, 110, 69)
            default: return false;
        }
#undef FN
    }
    // What GLSL.std.450 lacks, made from what it has; 0 if it is not here.
    __device__ __noinline__ uint32_t shader_float(uint64_t h, uint32_t tid, const SpvVal* a) {
        const uint32_t t = t_mem(tid);
        auto num = [&](double v) { return splat_number(tid, v); };
        switch (h) {
            case spv_h("mad"): return val(OP_F_ADD, t, val(OP_F_MUL, t, a[0].id, a[1].id), a[2].id);
            case spv_h("fmod"): {
                // x - y * trunc(x / y), corrected by one y if the division was rounded to the wrong side of a whole number
                const uint32_t b = t_bool(lanes(tid)), x = inst(4, tid, a[0].id), y = inst(4, tid, a[1].id);
                const uint32_t minus = val(OP_F_NEGATE, t, y), times = inst(3, tid, val(OP_F_DIV, t, x, y)), zero = num(0);
                uint32_t r = inst(50, tid, minus, times, x);
                const uint32_t below = val(OP_F_LT, b, r, zero), up = val(OP_F_ADD, t, r, y);
                r = val(OP_SELECT, t, below, up, r);
                const uint32_t above = val(OP_F_GE, b, r, y), down = val(OP_F_SUB, t, r, y);
                r = val(OP_SELECT, t, above, down, r);
                const uint32_t negative = val(OP_F_LT, b, a[0].id, zero), other = val(OP_F_NEGATE, t, r);
                return val(OP_SELECT, t, negative, other, r);
            }
            case spv_h("half_divide"): case spv_h("native_divide"): return val(OP_F_DIV, t, a[0].id, a[1].id);
            case spv_h("half_recip"): case spv_h("native_recip"): return val(OP_F_DIV, t, num(1), a[0].id);
            case spv_h("fdim"): return inst(40, tid, val(OP_F_SUB, t, a[0].id, a[1].id), num(0));
            case spv_h("exp10"): case spv_h("half_exp10"): case spv_h("native_exp10"):
                return ty(lane_tid(tid)).size == 4 ? inst(29, tid, val(OP_F_MUL, t, a[0].id, num(3.321928094887362))) : 0;
            case spv_h("log10"): case spv_h("half_log10"): case spv_h("native_log10"):
                return ty(lane_tid(tid)).size == 4 ? val(OP_F_MUL, t, inst(30, tid, a[0].id), num(0.30102999566398120)) : 0;
            case spv_h("hypot"): { const uint32_t x = val(OP_F_MUL, t, a[0].id, a[0].id), y = val(OP_F_MUL, t, a[1].id, a[1].id); return inst(31, tid, val(OP_F_ADD, t, x, y)); }
            case spv_h("round"): {  // halves away from zero
                const uint32_t whole = inst(3, tid, a[0].id), rest = inst(4, tid, val(OP_F_SUB, t, a[0].id, whole));
                const uint32_t up = val(OP_F_ADD, t, whole, inst(6, tid, a[0].id));
                return val(OP_SELECT, t, val(OP_F_GE, t_bool(lanes(tid)), rest, num(0.5)), up, whole);
            }
            case spv_h("copysign"): {
                const uint32_t i = int_like(tid, false), ti = t_mem(i);
                if (ty(lane_tid(tid)).size != 4) return 0;
                const uint32_t top = splat_number(i, -2147483648.0), rest = splat_number(i, 2147483647.0), sign = val(OP_AND, ti, bits_of(a[1]), top);
                return val(OP_BITCAST, t, val(OP_OR, ti, val(OP_AND, ti, bits_of(a[0]), rest), sign));
            }
            default: return 0;
        }
    }

    // ---- integers
    __device__ __noinline__ SpvVal int_function(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        const bool three = h == spv_h("clamp") || h == spv_h("mad24") || h == spv_h("mad_hi") || h == spv_h("mad_sat");
        const bool one = h == spv_h("abs") || h == spv_h("clz") || h == spv_h("ctz") || h == spv_h("popcount");
        if (n != (three ? 3u : one ? 1u : 2u)) return bad_args(tok);
        const uint32_t tid = unify(a, n, false);
        if (error) return SpvVal{};
        const bool u = ty(lane_tid(tid)).is_unsigned, gl = shader(), f = is_fp(tid);
        const uint32_t t = t_mem(tid), size = ty(lane_tid(tid)).size;
        const bool by_hand = gl && (size != 4 || (!u && wants_sign(tid)));
        if (f) {
            if (h == spv_h("max")) return value(tid, inst(gl ? 40 : 97, tid, a[0].id, a[1].id));
            if (h == spv_h("min")) return value(tid, inst(gl ? 37 : 98, tid, a[0].id, a[1].id));
            if (h == spv_h("clamp")) return value(tid, inst(gl ? 43 : 95, tid, a[0].id, a[1].id, a[2].id));
            return bad_args(tok);
        }
        auto less = [&](uint32_t x, uint32_t y) { return val(u ? OP_U_LT : OP_S_LT, t_bool(lanes(tid)), x, y); };
        switch (h) {
            case spv_h("max"): return value(tid, by_hand ? val(OP_SELECT, t, less(a[0].id, a[1].id), a[1].id, a[0].id) : inst(gl ? (u ? 41 : 42) : u ? 157 : 156, tid, a[0].id, a[1].id));
            case spv_h("min"): return value(tid, by_hand ? val(OP_SELECT, t, less(a[1].id, a[0].id), a[1].id, a[0].id) : inst(gl ? (u ? 38 : 39) : u ? 159 : 158, tid, a[0].id, a[1].id));
            case spv_h("clamp"): {
                if (!gl) return value(tid, inst(u ? 150 : 149, tid, a[0].id, a[1].id, a[2].id));
                const uint32_t low = val(OP_SELECT, t, less(a[0].id, a[1].id), a[1].id, a[0].id);
                return value(tid, val(OP_SELECT, t, less(a[2].id, low), a[2].id, low));
            }
            case spv_h("abs"): {
                const uint32_t to = int_like(tid, true);
                if (u) return value(to, a[0].id);
                if (!gl) return value(to, inst(141, tid, a[0].id));
                const uint32_t below = less(a[0].id, splat_number(tid, 0)), other = val(OP_S_NEGATE, t, a[0].id);
                return value(to, val(OP_SELECT, t, below, other, a[0].id));
            }
            case spv_h("abs_diff"):
                { const uint32_t c = less(a[0].id, a[1].id), x = val(OP_I_SUB, t, a[1].id, a[0].id), y = val(OP_I_SUB, t, a[0].id, a[1].id); return value(int_like(tid, true), val(OP_SELECT, t, c, x, y)); }
            case spv_h("mul24"): return value(tid, gl ? val(OP_I_MUL, t, a[0].id, a[1].id) : inst(u ? 170 : 169, tid, a[0].id, a[1].id));
            case spv_h("mad24"): return value(tid, gl ? val(OP_I_ADD, t, val(OP_I_MUL, t, a[0].id, a[1].id), a[2].id) : inst(u ? 168 : 167, tid, a[0].id, a[1].id, a[2].id));
            case spv_h("mul_hi"): case spv_h("mad_hi"): {
                uint32_t hi;
                if (!gl) hi = inst(u ? 203 : 160, tid, a[0].id, a[1].id);
                else {
                    if (size != 4) return unknown(tok);
                    const uint32_t pair[2] = {t, t};
                    const bool fix = !u && wants_sign(tid);  // NVIDIA's driver has only the unsigned one
                    hi = val(OP_EXTRACT, t, val(u || fix ? OP_U_MUL_EXT : OP_S_MUL_EXT, intern(OP_T_STRUCT, 0, pair, 2, 3), a[0].id, a[1].id), 1u);
                    for (int i = 0; i < 2 && fix; i++) {
                        const uint32_t zero = splat_number(tid, 0), below = less(a[i].id, zero), part = val(OP_SELECT, t, below, a[1 - i].id, zero);
                        hi = val(OP_I_SUB, t, hi, part);
                    }
                }
                return value(tid, h == spv_h("mad_hi") ? val(OP_I_ADD, t, hi, a[2].id) : hi);
            }
            case spv_h("rotate"): {
                if (!gl) return value(tid, inst(161, tid, a[0].id, a[1].id));
                const uint32_t bits = size * 8, m = splat_number(tid, bits - 1);
                const uint32_t by = val(OP_AND, t, a[1].id, m), back = val(OP_AND, t, val(OP_I_SUB, t, splat_number(tid, 0), a[1].id), m);
                { const uint32_t x = val(OP_SHL, t, a[0].id, by), y = val(OP_SHR, t, a[0].id, back); return value(tid, val(OP_OR, t, x, y)); }
            }
            case spv_h("popcount"):
                if (gl && size != 4) return unknown(tok);
                return value(tid, gl ? val(OP_BIT_COUNT, t, a[0].id) : inst(166, tid, a[0].id));
            case spv_h("clz"):
                if (gl && size != 4) return unknown(tok);
                if (!gl) return value(tid, inst(151, tid, a[0].id));
                { const uint32_t last = splat_number(tid, 31), top = inst(75, tid, a[0].id); return value(tid, val(OP_I_SUB, t, last, top)); }
            case spv_h("ctz"): {
                if (gl && size != 4) return unknown(tok);
                if (!gl) return value(tid, inst(152, tid, a[0].id));
                const uint32_t none = splat_number(tid, 0), all = splat_number(tid, 32), zero = val(OP_I_EQ, t_bool(lanes(tid)), a[0].id, none), low = inst(73, tid, a[0].id);
                return value(tid, val(OP_SELECT, t, zero, all, low));
            }
            default: break;
        }
        if (gl) return unknown(tok);
        switch (h) {
            case spv_h("add_sat"): return value(tid, inst(u ? 144 : 143, tid, a[0].id, a[1].id));
            case spv_h("sub_sat"): return value(tid, inst(u ? 163 : 162, tid, a[0].id, a[1].id));
            case spv_h("hadd"):    return value(tid, inst(u ? 146 : 145, tid, a[0].id, a[1].id));
            case spv_h("rhadd"):   return value(tid, inst(u ? 148 : 147, tid, a[0].id, a[1].id));
            case spv_h("mad_sat"): return value(tid, inst(u ? 154 : 155, tid, a[0].id, a[1].id, a[2].id));
            default: return unknown(tok);
        }
    }

    // ---- work-items
    __device__ __noinline__ uint32_t builtin_variable(SpvBuiltin b) {
        static constexpr uint32_t NUMBER[BI_COUNT] = {24, 25, 26, 27, 28, 30, 31, 33};
        if (!builtin[b]) {
            const uint32_t lane = t_int(shader() || b == BI_WORK_DIM ? 4 : 8);
            const uint32_t type = t_pointer(b == BI_WORK_DIM ? lane : type_op(OP_T_VECTOR, lane, 3u), SC_INPUT), id = next_id++;
            types.put(0);
            emit(types, OP_VARIABLE, type, id, (uint32_t)SC_INPUT);
            emit(decos, OP_DECORATE, id, 11u, NUMBER[b]);
            if (!shader()) emit(decos, OP_DECORATE, id, 22u);
            builtin[b] = id;
        }
        return builtin[b];
    }
    __device__ __noinline__ uint32_t component(uint32_t vector, const SpvVal& d, int64_t beyond) {
        const uint32_t tid = size_tid(), t = t_mem(tid);
        if (d.con) return d.num >= 0 && d.num <= 2 ? val(OP_EXTRACT, t, vector, (uint32_t)d.num) : number(tid, beyond);
        // Outside of 0 to 2 the result is defined too.
        const uint32_t two = number(TID_U32, 2), zero = number(TID_U32, 0), other = number(tid, beyond), ok = val(OP_U_LE, t_bool(), d.id, two), at = val(OP_SELECT, t_int(4), ok, d.id, zero);
        const uint32_t part = val(OP_EXTRACT_DYNAMIC, t, vector, at);
        return val(OP_SELECT, t, ok, part, other);
    }
    __device__ __noinline__ uint32_t work_item(SpvBuiltin b, const SpvVal& d, int64_t beyond) {
        const uint32_t vec = type_op(OP_T_VECTOR, t_int(shader() ? 4 : 8), 3u);
        if (shader() && b == BI_GROUP_SIZE) {
            if ((sized & 4) && !own_size) { fail(FE_SPV_GROUP); return 1; }
            return component(own_size ? own_size : size_vector, d, beyond);
        }
        return component(val(OP_LOAD, vec, builtin_variable(b)), d, beyond);
    }
    __device__ __noinline__ SpvVal work_item_function(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        const uint32_t tid = size_tid();
        if (h == spv_h("get_work_dim")) {
            if (shader()) return integer(TID_U32, 3);
            const uint32_t dimensions = builtin_variable(BI_WORK_DIM);
            return value(TID_U32, val(OP_LOAD, t_int(4), dimensions));
        }
        if (n != 1) return bad_args(tok);
        const SpvVal d = convert(a[0], TID_U32);
        if (error) return SpvVal{};
        switch (h) {
            case spv_h("get_global_id"):   return value(tid, work_item(BI_GLOBAL_ID, d, 0));
            case spv_h("get_local_id"):    return value(tid, work_item(BI_LOCAL_ID, d, 0));
            case spv_h("get_group_id"):    return value(tid, work_item(BI_GROUP_ID, d, 0));
            case spv_h("get_num_groups"):  return value(tid, work_item(BI_NUM_GROUPS, d, 1));
            case spv_h("get_local_size"): case spv_h("get_enqueued_local_size"): return value(tid, work_item(BI_GROUP_SIZE, d, 1));
            case spv_h("get_global_offset"): return shader() ? integer(tid, 0) : value(tid, work_item(BI_GLOBAL_OFFSET, d, 0));
            default:
                if (!shader()) return value(tid, work_item(BI_GLOBAL_SIZE, d, 1));
                { const uint32_t groups = work_item(BI_NUM_GROUPS, d, 1), size = work_item(BI_GROUP_SIZE, d, 1); return value(tid, val(OP_I_MUL, t_int(4), groups, size)); }
        }
    }
    __device__ __noinline__ SpvVal fence(uint32_t tok, const SpvVal* a, uint32_t n, bool wait) {
        if (n != 1) return bad_args(tok);
        if (!a[0].con) { fail(FE_SPV_CONSTANT, tok); return SpvVal{}; }
        uint32_t what = 0;
        if (a[0].num & 1) what |= 0x100u;
        if (a[0].num & 2) what |= shader() ? 0x40u : 0x200u;
        if (what) what |= shader() ? 0x8u : 0x10u;
        const uint32_t group = number(TID_U32, 2), memory = number(TID_U32, what);
        if (wait) op(OP_CONTROL_BARRIER, group, group, memory);
        else if (what) op(OP_MEMORY_BARRIER, group, memory);
        return SpvVal{};
    }

    // atomic_min and atomic_max of int for OpenGL, where NVIDIA's driver compares without the sign: exchange until nobody was faster
    __device__ __noinline__ uint32_t signed_atomic(bool max, uint32_t at, uint32_t scope, uint32_t v) {
        const uint32_t type = t_int(4), zero = number(TID_U32, 0), old = variable(TID_I32);
        const uint32_t head = next_id++, inside = next_id++, next = next_id++, merge = next_id++;
        op(OP_STORE, old, val(OP_A_OR, type, at, scope, zero, zero));
        jump(head);
        begin(head);
        op(OP_LOOP_MERGE, merge, next, 0u);
        jump(inside);
        begin(inside);
        const uint32_t was = val(OP_LOAD, type, old), less = val(OP_S_LT, t_bool(), was, v);
        const uint32_t want = max ? val(OP_SELECT, type, less, v, was) : val(OP_SELECT, type, less, was, v);
        const uint32_t now = val(OP_A_CMP_EXCHANGE, type, at, scope, zero, zero, want, was);
        op(OP_STORE, old, now);
        branch(val(OP_I_EQ, t_bool(), now, was), merge, next);
        begin(next);
        jump(head);
        begin(merge);
        return val(OP_LOAD, type, old);
    }

    // ---- atomic operations: `what` is the name without atomic_ or atom_
    __device__ __noinline__ SpvVal atomic(uint64_t what, uint32_t tok, SpvVal* a, uint32_t n) {
        uint32_t o = 0, args = 2;
        switch (what) {
            case spv_h("add"): o = OP_A_ADD; break;  case spv_h("sub"): o = OP_A_SUB; break;  case spv_h("xchg"): o = OP_A_EXCHANGE; break;
            case spv_h("inc"): o = OP_A_INC; args = 1; break;  case spv_h("dec"): o = OP_A_DEC; args = 1; break;
            case spv_h("cmpxchg"): o = OP_A_CMP_EXCHANGE; args = 3; break;
            case spv_h("min"): o = OP_A_S_MIN; break;  case spv_h("max"): o = OP_A_S_MAX; break;
            case spv_h("and"): o = OP_A_AND; break;  case spv_h("or"): o = OP_A_OR; break;  case spv_h("xor"): o = OP_A_XOR; break;
            default: return unknown(tok);
        }
        if (n != args) return bad_args(tok);
        const SpvVal p = deref(a[0]);
        if (error) return SpvVal{};
        const uint32_t tid = plain(p.tid);
        const TypeRec& t = ty(tid);
        const bool swap = o == OP_A_EXCHANGE && t.kind == TY_F32;
        if ((!swap && !ty_is_int(t)) || t.size < 4 || p.nsw || t_mem(p.mem) != t_mem(tid) || (p.cls != SC_GLOBAL && p.cls != SC_UNIFORM && p.cls != SC_LOCAL)) return bad_args(tok);
        if (t.size == 8) { if (shader()) return unknown(tok); cap(CAP_ATOMIC64); }
        if (t.is_unsigned) { if (o == OP_A_S_MIN) o = OP_A_U_MIN; if (o == OP_A_S_MAX) o = OP_A_U_MAX; }
        const uint32_t type = t_mem(tid), scope = number(TID_U32, p.cls == SC_LOCAL ? 2 : 1), relaxed = number(TID_U32, 0);
        for (uint32_t i = 1; i < n; i++) a[i] = convert(a[i], tid);
        if (error) return SpvVal{};
        if (args == 1) return value(tid, val(o, type, p.id, scope, relaxed));
        if (target == SPV_OPENGL && (o == OP_A_S_MIN || o == OP_A_S_MAX)) return value(tid, signed_atomic(o == OP_A_S_MAX, p.id, scope, a[1].id));
        if (args == 3) return value(tid, val(o, type, p.id, scope, relaxed, relaxed, a[2].id, a[1].id));
        return value(tid, val(o, type, p.id, scope, relaxed, a[1].id));
    }

    // ---- types in names: convert_int4_sat, as_float, vload4
    __device__ __noinline__ static uint32_t type_in_name(const char* s, uint32_t len, uint32_t& used, uint32_t& n) {
        struct Name { char text[8]; uint8_t len, tid; };
        static constexpr Name NAMES[] = {{"char", 4, TID_I8}, {"uchar", 5, TID_U8}, {"short", 5, TID_I16}, {"ushort", 6, TID_U16}, {"int", 3, TID_I32},
                                         {"uint", 4, TID_U32}, {"long", 4, TID_I64}, {"ulong", 5, TID_U64}, {"float", 5, TID_F32}, {"double", 6, TID_F64}};
        for (uint32_t i = 0; i < 10; i++) {
            uint32_t k = 0;
            while (k < NAMES[i].len && k < len && s[k] == NAMES[i].text[k]) k++;
            if (k < NAMES[i].len) continue;
            n = 0;
            used = k;
            while (used < len && s[used] >= '0' && s[used] <= '9' && n < 100) n = n * 10 + (uint32_t)(s[used++] - '0');
            if (used == k) n = 1; else if (!tu_vec_length(n)) return 0;
            return NAMES[i].tid;
        }
        return 0;
    }
    __device__ static bool name_is(const char* s, uint32_t len, const char* what) {
        uint32_t i = 0;
        while (i < len && what[i] && s[i] == what[i]) i++;
        return i == len && !what[i];
    }
    __device__ __noinline__ SpvVal convert_function(const char* s, uint32_t len, uint32_t tok, SpvVal v) {
        uint32_t used = 0, n = 1;
        const uint32_t lane = type_in_name(s, len, used, n);
        if (!lane) return unknown(tok);
        const uint32_t to = with_lanes(lane, n);
        s += used; len -= used;
        const bool sat = len >= 4 && name_is(s, 4, "_sat");
        if (sat) { s += 4; len -= 4; }
        int mode = -1;  // of FPRoundingMode
        if (len) { mode = name_is(s, len, "_rte") ? 0 : name_is(s, len, "_rtz") ? 1 : name_is(s, len, "_rtp") ? 2 : name_is(s, len, "_rtn") ? 3 : -1; if (mode < 0) return unknown(tok); }
        if (lanes(v.tid) != n || !ty_is_arith(ty(lane_tid(v.tid)))) return bad_args(tok);
        if (v.truth) v = as_int(v);
        const bool from_float = is_fp(v.tid), to_float = is_fp(to);
        const TypeRec a = ty(lane_tid(v.tid)), b = ty(lane);
        if (sat && !from_float && !to_float) {
            // Not with SaturatedConversion: Mesa 25.2 takes the limits of the unsigned type for it.
            const uint32_t t = t_mem(v.tid), wide = b.size * 8 - (b.is_unsigned ? 0 : 1), have = a.size * 8 - (a.is_unsigned ? 0 : 1);
            auto limit = [&](uint32_t o, int64_t bound) { const uint32_t c = splat_integer(v.tid, bound); v.id = val(OP_SELECT, t, val(o, t_bool(n), v.id, c), c, v.id); };
            v.con = false;
            if (wide < have) limit(a.is_unsigned ? OP_U_GT : OP_S_GT, (int64_t)((1ull << wide) - 1));
            if (!a.is_unsigned && (b.is_unsigned || wide < have)) limit(OP_S_LT, b.is_unsigned ? 0 : -(int64_t)(1ull << wide));
            return convert(v, to);
        }
        if (shader()) {
            if (sat || (to_float && mode >= 0)) return unknown(tok);
            if (from_float && !to_float && mode >= 0 && mode != 1) v.id = inst(mode == 0 ? 2 : mode == 2 ? 9 : 8, v.tid, v.id);
            return convert(v, to);
        }
        const uint32_t before = body.n;
        v.con = false;
        const SpvVal r = convert(v, to);
        if (r.id == v.id || body.n == before) return r;
        if (sat && !to_float) emit(decos, OP_DECORATE, r.id, 28u);
        if (mode >= 0 && (from_float || to_float)) emit(decos, OP_DECORATE, r.id, 39u, (uint32_t)mode);
        return r;
    }
    __device__ __noinline__ SpvVal as_function(const char* s, uint32_t len, uint32_t tok, SpvVal v) {
        uint32_t used = 0, n = 1;
        const uint32_t lane = type_in_name(s, len, used, n);
        if (!lane || used != len) return unknown(tok);
        const uint32_t to = with_lanes(lane, n);
        if (v.truth) v = as_int(v);
        if (!ty_is_arith(ty(lane_tid(v.tid)))) return bad_args(tok);
        const uint32_t m = lanes(v.tid), size = ty(lane_tid(v.tid)).size, want = ty(lane).size * n;
        static constexpr uint8_t FIRST[4] = {0, 1, 2, 2};
        if (m == 4 && n == 3 && size == ty(lane).size) v = shuffle(v, FIRST, 3);
        else if (m == 3 && n != 3) { if (n * ty(lane).size != size * 4) return bad_args(tok); v = shuffle(v, FIRST, 4); }
        else if (m * size != want) return bad_args(tok);
        v.con = false;
        return value(to, t_mem(v.tid) == t_mem(to) ? v.id : val(OP_BITCAST, t_mem(to), v.id));
    }
    // vload_half, vstore_half4_rtz...: `half` is a struct with 16 bits in opencl-c.h
    __device__ __noinline__ SpvVal half_memory(const char* s, uint32_t len, uint32_t tok, SpvVal* a, uint32_t args, bool load, bool aligned) {
        uint32_t n = 0, used = 0;
        while (used < len && s[used] >= '0' && s[used] <= '9' && n < 100) n = n * 10 + (uint32_t)(s[used++] - '0');
        if (used == 0) n = 1; else if (!tu_vec_length(n)) return unknown(tok);
        s += used; len -= used;
        int mode = -1;
        if (len) { mode = name_is(s, len, "_rte") ? 0 : name_is(s, len, "_rtz") ? 1 : name_is(s, len, "_rtp") ? 2 : name_is(s, len, "_rtn") ? 3 : -1; if (mode < 0 || load) return unknown(tok); }
        if (args != (load ? 2u : 3u)) return bad_args(tok);
        const SpvVal& p = a[load ? 1 : 2];
        if (ty(p.tid).kind != TY_PTR || ty(ty(p.tid).base).kind != TY_STRUCT || ty(ty(p.tid).base).size != 2) return bad_args(tok);
        const uint32_t step = shader() ? TID_I32 : TID_I64, tid = with_lanes(TID_F32, n);
        const SpvVal many = convert(a[load ? 0 : 1], step), base = advance(p, arith(TK_STAR, many, integer(step, aligned && n == 3 ? 4 : n)), false);
        if (!load && lane_tid(plain(a[0].tid)) != TID_F64) a[0] = implicit(a[0], tid);
        if (error) return SpvVal{};
        if (!shader()) {
            cap(CAP_FLOAT16_BUFFER);
            const uint32_t h = val(OP_BITCAST, t_pointer(type_op(OP_T_FLOAT, 16u), class_of(ty(ty(p.tid).base).addr_space)), base.id), zero = number(TID_U64, 0);
            if (load) return value(tid, n == 1 ? inst(173, tid, zero, h) : inst(174, tid, zero, h, n));
            const uint32_t type = type_op(OP_T_VOID);
            if (n == 1) { if (mode < 0) val(OP_EXT_INST, type, ext, 175u, a[0].id, zero, h); else val(OP_EXT_INST, type, ext, 176u, a[0].id, zero, h, (uint32_t)mode); }
            else if (mode < 0) val(OP_EXT_INST, type, ext, 177u, a[0].id, zero, h);
            else val(OP_EXT_INST, type, ext, 178u, a[0].id, zero, h, (uint32_t)mode);
            return SpvVal{};
        }
        if (mode > 0) return unknown(tok);
        SpvVal part[16];
        for (uint32_t i = 0; i < n; i++) {
            SpvVal at = deref(i ? advance(base, integer(TID_I32, i), false) : base);
            if (error) break;
            at = place(chain(at.id, TID_U16, at.cls, at.laid, number(TID_U32, 0)), TID_U16, at.cls, at.laid);
            const uint32_t two = with_lanes(TID_F32, 2);
            if (load) { const uint32_t both = inst(62, two, convert(rvalue(at), TID_U32).id); part[i] = value(TID_F32, val(OP_EXTRACT, t_mem(TID_F32), both, 0u)); }
            else {
                SpvVal pair[2] = {n == 1 ? a[0] : value(TID_F32, val(OP_EXTRACT, t_mem(TID_F32), a[0].id, i)), value(TID_F32, splat_number(TID_F32, 0))};
                store(at, convert(value(TID_U32, inst(58, TID_U32, construct(two, pair, 2))), TID_U16));
            }
        }
        return load && !error ? n == 1 ? part[0] : value(tid, construct(tid, part, n)) : SpvVal{};
    }
    __device__ __noinline__ SpvVal vector_memory(const char* s, uint32_t len, uint32_t tok, SpvVal* a, uint32_t args, bool load) {
        uint32_t n = 0;
        if (len >= 5 && name_is(s, 5, "_half")) return half_memory(s + 5, len - 5, tok, a, args, load, false);
        if (len >= 6 && name_is(s, 6, "a_half")) return half_memory(s + 6, len - 6, tok, a, args, load, true);
        for (uint32_t i = 0; i < len && n < 100; i++) { if (s[i] < '0' || s[i] > '9') return unknown(tok); n = n * 10 + (uint32_t)(s[i] - '0'); }
        if (!tu_vec_length(n)) return unknown(tok);
        if (args != (load ? 2u : 3u)) return bad_args(tok);
        const SpvVal& p = a[load ? 1 : 2];
        if (ty(p.tid).kind != TY_PTR) return bad_args(tok);
        const uint32_t lane = plain(ty(p.tid).base), step = shader() ? TID_I32 : TID_I64;
        if (lane < TID_I8 || lane > TID_F64) return bad_args(tok);
        const uint32_t tid = tu_vec_tid(lane, n);
        const SpvVal many = convert(a[load ? 0 : 1], step), base = advance(p, arith(TK_STAR, many, integer(step, n)), false);
        if (!load) a[0] = implicit(a[0], tid);
        if (error) return SpvVal{};
        SpvVal part[16];
        for (uint32_t i = 0; i < n; i++) {
            const SpvVal at = deref(i ? advance(base, integer(TID_I32, i), false) : base);
            if (load) part[i] = rvalue(at);
            else store(at, value(lane, val(OP_EXTRACT, t_mem(lane), a[0].id, i)));
        }
        return load && !error ? value(tid, construct(tid, part, n)) : SpvVal{};
    }

    __device__ __noinline__ SpvVal relation(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        const bool one = h == spv_h("isnan") || h == spv_h("isinf") || h == spv_h("isfinite") || h == spv_h("signbit");
        if (n != (one ? 1u : 2u)) return bad_args(tok);
        const uint32_t tid = unify(a, n, true), b = t_bool(lanes(tid));
        if (error) return SpvVal{};
        auto both = [&](uint32_t o) { return mask(val(o, b, a[0].id, a[1].id), tid); };
        switch (h) {
            case spv_h("isnan"): return mask(val(OP_IS_NAN, b, a[0].id), tid);
            case spv_h("isinf"): return mask(val(OP_IS_INF, b, a[0].id), tid);
            case spv_h("isfinite"): { const uint32_t x = val(OP_IS_NAN, b, a[0].id), y = val(OP_IS_INF, b, a[0].id); return mask(val(OP_L_NOT, b, val(OP_L_OR, b, x, y)), tid); }
            case spv_h("signbit"): { const uint32_t i = int_like(tid, false); const uint32_t zero = splat_number(i, 0); return mask(val(OP_S_LT, b, bits_of(a[0]), zero), tid); }
            case spv_h("isequal"): return both(OP_F_EQ);
            case spv_h("isnotequal"): return both(OP_FU_NE);
            case spv_h("isgreater"): return both(OP_F_GT);
            case spv_h("isgreaterequal"): return both(OP_F_GE);
            case spv_h("isless"): return both(OP_F_LT);
            case spv_h("islessequal"): return both(OP_F_LE);
            case spv_h("islessgreater"): return both(OP_F_NE);
            default: {
                const uint32_t x = val(OP_IS_NAN, b, a[0].id), y = val(OP_IS_NAN, b, a[1].id), un = val(OP_L_OR, b, x, y);
                return mask(h == spv_h("isunordered") ? un : val(OP_L_NOT, b, un), tid);
            }
        }
    }
    __device__ __noinline__ SpvVal choose(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        if (h == spv_h("any") || h == spv_h("all")) {
            if (n != 1 || !is_int(a[0].tid)) return bad_args(tok);
            a[0] = as_int(a[0]);
            const uint32_t top = top_bits(a[0]);
            return truth(lanes(a[0].tid) == 1 ? top : val(h == spv_h("any") ? OP_ANY : OP_ALL, t_bool(), top));
        }
        if (n != 3) return bad_args(tok);
        if (h == spv_h("select")) {
            const uint32_t tid = unify(a, 2, is_fp(a[0].tid));
            if (error || lanes(a[2].tid) != lanes(tid) || !is_int(a[2].tid)) return bad_args(tok);
            const uint32_t which = lanes(tid) == 1 ? as_truth(a[2]) : top_bits(a[2]);
            return value(tid, val(OP_SELECT, t_mem(tid), which, a[1].id, a[0].id));
        }
        const uint32_t tid = unify(a, 3, is_fp(a[0].tid));
        if (error) return SpvVal{};
        const uint32_t i = int_like(tid, false), t = t_mem(i), x = bits_of(a[0]), y = bits_of(a[1]), c = bits_of(a[2]);
        const uint32_t keep = val(OP_AND, t, x, val(OP_NOT, t, c)), take = val(OP_AND, t, y, c), r = val(OP_OR, t, keep, take);
        return value(tid, t == t_mem(tid) ? r : val(OP_BITCAST, t_mem(tid), r));
    }
    __device__ __noinline__ SpvVal geometric(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        const bool one = h == spv_h("length") || h == spv_h("fast_length");
        if (n != (one ? 1u : 2u)) return bad_args(tok);
        const uint32_t tid = unify(a, n, true), lane = lane_tid(tid);
        if (error || lanes(tid) > 4) return bad_args(tok);
        if (h == spv_h("dot")) return value(lane, lanes(tid) == 1 ? val(OP_F_MUL, t_mem(tid), a[0].id, a[1].id) : val(OP_DOT, t_mem(lane), a[0].id, a[1].id));
        if (h == spv_h("cross")) {
            if (lanes(tid) < 3) return bad_args(tok);
            if (!shader()) return value(tid, inst(104, tid, a[0].id, a[1].id));
            static constexpr uint8_t XYZ[4] = {0, 1, 2, 2};
            const uint32_t v3 = with_lanes(lane, 3);
            const SpvVal x = shuffle(a[0], XYZ, 3), y = shuffle(a[1], XYZ, 3), r = value(v3, inst(68, v3, x.id, y.id));
            if (lanes(tid) == 3) return r;
            SpvVal part[2] = {r, value(lane, real(lane, 0))};
            return value(tid, construct(tid, part, 2));
        }
        const bool fast = h == spv_h("fast_length") || h == spv_h("fast_distance");
        if (one) return value(lane, inst(shader() ? 66 : fast ? 109 : 106, lane, a[0].id));
        return value(lane, inst(shader() ? 67 : fast ? 108 : 105, lane, a[0].id, a[1].id));
    }
    // Functions with a second result behind a pointer
    __device__ __noinline__ SpvVal two_results(uint64_t h, uint32_t tok, SpvVal* a, uint32_t n) {
        if (n != 2 || ty(a[1].tid).kind != TY_PTR) return bad_args(tok);
        const uint32_t tid = unify(a, 1, true), t = t_mem(tid);
        const SpvVal to = deref(a[1]);
        if (error) return SpvVal{};
        if (h == spv_h("frexp") || h == spv_h("lgamma_r")) {
            const uint32_t i = with_lanes(TID_I32, lanes(tid)), var = variable(i);
            if (shader() && h == spv_h("lgamma_r")) return unknown(tok);
            const SpvVal r = value(tid, inst(shader() ? 51 : h == spv_h("frexp") ? 31 : 36, tid, a[0].id, var));
            store(to, value(i, val(OP_LOAD, t_mem(i), var)));
            return r;
        }
        if (h == spv_h("sincos")) {
            if (shader() && ty(lane_tid(tid)).size != 4) return unknown(tok);
            const uint32_t s = inst(shader() ? 13 : 57, tid, a[0].id);
            store(to, value(tid, inst(shader() ? 14 : 14, tid, a[0].id)));
            return value(tid, s);
        }
        if (!shader()) {
            const uint32_t var = variable(tid);
            const SpvVal r = value(tid, inst(h == spv_h("fract") ? 30 : 45, tid, a[0].id, var));
            store(to, value(tid, val(OP_LOAD, t, var)));
            return r;
        }
        const uint32_t whole = inst(h == spv_h("fract") ? 8 : 3, tid, a[0].id);
        store(to, value(tid, whole));
        return value(tid, val(OP_F_SUB, t, a[0].id, whole));
    }

    // `from`: letters of the name that do not count
    __device__ __noinline__ SpvVal builtin_call(uint32_t tok, SpvVal* a, uint32_t n, uint32_t from = 0) {
        const char* s = ts->d_src + ts->d_off[tok] + from;
        const uint32_t len = ts->d_len[tok] - from;
        const uint64_t h = sycl ? c_name(s, len) : ts->d_val[tok];
        SpvVal gnu;
        if (sycl && gnu_builtin(s, len, tok, a, n, gnu)) return gnu;
        for (uint32_t i = 0; i < n; i++) if (a[i].kind == V_VOID) return bad_args(tok);
        FloatFn f;
        if (float_function(h, f)) {
            if (n != f.args) return bad_args(tok);
            const uint32_t tid = unify(a, n, true);
            if (error) { error_tok = tok; return SpvVal{}; }
            if (!shader()) return value(tid, n == 1 ? inst(f.cl, tid, a[0].id) : n == 2 ? inst(f.cl, tid, a[0].id, a[1].id) : inst(f.cl, tid, a[0].id, a[1].id, a[2].id));
            if (f.gl == NO) { const uint32_t id = shader_float(h, tid, a); return id ? value(tid, id) : unknown(tok); }
            if (ty(lane_tid(tid)).size != 4 && f.gl >= 11 && f.gl <= 30) return unknown(tok);
            return value(tid, n == 1 ? inst(f.gl, tid, a[0].id) : n == 2 ? inst(f.gl, tid, a[0].id, a[1].id) : inst(f.gl, tid, a[0].id, a[1].id, a[2].id));
        }
        switch (h) {
            case spv_h("get_global_id"): case spv_h("get_local_id"): case spv_h("get_group_id"): case spv_h("get_num_groups"): case spv_h("get_local_size"):
            case spv_h("get_enqueued_local_size"): case spv_h("get_global_size"): case spv_h("get_global_offset"): case spv_h("get_work_dim"):
                return work_item_function(h, tok, a, n);
            case spv_h("barrier"): case spv_h("work_group_barrier"): return fence(tok, a, n, true);
            case spv_h("mem_fence"): case spv_h("read_mem_fence"): case spv_h("write_mem_fence"): return fence(tok, a, n, false);
            case spv_h("max"): case spv_h("min"): case spv_h("clamp"): case spv_h("abs"): case spv_h("abs_diff"): case spv_h("mul24"): case spv_h("mad24"):
            case spv_h("mul_hi"): case spv_h("mad_hi"): case spv_h("rotate"): case spv_h("popcount"): case spv_h("clz"): case spv_h("ctz"):
            case spv_h("add_sat"): case spv_h("sub_sat"): case spv_h("hadd"): case spv_h("rhadd"): case spv_h("mad_sat"):
                return int_function(h, tok, a, n);
            case spv_h("isnan"): case spv_h("isinf"): case spv_h("isfinite"): case spv_h("signbit"): case spv_h("isequal"): case spv_h("isnotequal"):
            case spv_h("isgreater"): case spv_h("isgreaterequal"): case spv_h("isless"): case spv_h("islessequal"): case spv_h("islessgreater"):
            case spv_h("isordered"): case spv_h("isunordered"):
                return relation(h, tok, a, n);
            case spv_h("select"): case spv_h("bitselect"): case spv_h("any"): case spv_h("all"): return choose(h, tok, a, n);
            case spv_h("dot"): case spv_h("cross"): case spv_h("length"): case spv_h("distance"): case spv_h("fast_length"): case spv_h("fast_distance"):
                return geometric(h, tok, a, n);
            case spv_h("fract"): case spv_h("modf"): case spv_h("frexp"): case spv_h("sincos"): case spv_h("lgamma_r"): return two_results(h, tok, a, n);
            case spv_h("ldexp"): case spv_h("pown"): case spv_h("rootn"): {
                if (n != 2) return bad_args(tok);
                const uint32_t tid = unify(a, 1, true), i = with_lanes(TID_I32, lanes(tid));
                if (error || !is_int(a[1].tid)) return bad_args(tok);
                a[1] = convert(a[1], i);
                if (shader() && h != spv_h("ldexp")) return unknown(tok);
                return value(tid, inst(shader() ? 53 : h == spv_h("ldexp") ? 34 : h == spv_h("pown") ? 49 : 54, tid, a[0].id, a[1].id));
            }
            case spv_h("ilogb"): {
                if (n != 1) return bad_args(tok);
                const uint32_t tid = unify(a, 1, true), i = with_lanes(TID_I32, lanes(tid));
                if (shader() || error) return unknown(tok);
                return value(i, inst(33, i, a[0].id));
            }
            case spv_h("shuffle"): case spv_h("shuffle2"): {
                const uint32_t two = h == spv_h("shuffle2") ? 1 : 0;
                if (n != 2 + two || lanes(a[0].tid) < 2 || lanes(a[n - 1].tid) < 2) return bad_args(tok);
                if (shader()) return unknown(tok);
                if (two && plain(a[1].tid) != plain(a[0].tid)) return bad_args(tok);
                const uint32_t tid = with_lanes(lane_tid(a[0].tid), lanes(a[n - 1].tid));
                return value(tid, two ? inst(183, tid, a[0].id, a[1].id, a[2].id) : inst(182, tid, a[0].id, a[1].id));
            }
            case spv_h("prefetch"): return SpvVal{};
            case spv_h("printf"): {
                if (shader()) return unknown(tok);
                if (n < 1 || ty(a[0].tid).kind != TY_PTR || ty(ty(a[0].tid).base).addr_space != AS_CONSTANT) return bad_args(tok);
                for (uint32_t i = 1; i < n; i++) if (ty(lane_tid(a[i].tid)).kind != TY_PTR) {
                    if (ty(a[i].tid).kind == TY_VEC) continue;
                    if (!ty_is_arith(ty(a[i].tid))) return bad_args(tok);
                    if (ty_is_int(ty(a[i].tid))) a[i] = convert(a[i], ty_int_promote(*env, a[i].tid));
                }
                const uint32_t t = t_int(4);
                alive();
                const uint32_t id = next_id++;
                body.put(OP_EXT_INST | (n + 5u) << 16); body.put(t); body.put(id); body.put(ext); body.put(184);
                for (uint32_t i = 0; i < n; i++) body.put(a[i].id);
                return value(TID_I32, id);
            }
            default: break;
        }
        if (len > 8 && name_is(s, 8, "convert_")) return n == 1 ? convert_function(s + 8, len - 8, tok, a[0]) : bad_args(tok);
        if (len > 3 && name_is(s, 3, "as_")) return n == 1 ? as_function(s + 3, len - 3, tok, a[0]) : bad_args(tok);
        if (len > 5 && name_is(s, 5, "vload")) return vector_memory(s + 5, len - 5, tok, a, n, true);
        if (len > 6 && name_is(s, 6, "vstore")) return vector_memory(s + 6, len - 6, tok, a, n, false);
        const uint32_t prefix = len > 7 && name_is(s, 7, "atomic_") ? 7 : len > 5 && name_is(s, 5, "atom_") ? 5 : 0;
        if (prefix) return atomic(fnv1a_hash(s + prefix, len - prefix), tok, a, n);
        return unknown(tok);
    }
