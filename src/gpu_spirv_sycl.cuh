// Kernels from C++ (SYCL): their pointers do not say which memory they point into, but SPIR-V has to know.
// Part of struct SpvCompiler, used if `sycl`.
//
// * A variable takes the address space of its first value, a parameter that of the argument: a function is compiled once for
//   each combination, see function().
// * Members, results of functions and variables without a first value are taken as global. If something else is stored there,
//   the place gets that address space, and the module is written again. A place changes once only, so this comes to an end.
//
// A SpvVal that is a place of such a pointer has a `slot`: 1 + the number of the member, or SLOT_KNOWN + the index in `known`.
    static constexpr uint32_t SLOT_KNOWN = 0x80000000u;

    __device__ uint32_t with_space(uint32_t tid, uint8_t as) { return as ? in_space(tid, class_of(as)) : tid; }
    __device__ uint8_t  space_at(uint32_t ptr_tid) const { return ty(ty(ptr_tid).base).addr_space; }
    __device__ bool     holds_pointer(uint32_t tid) const { while (ty(tid).kind == TY_ARRAY) tid = ty(tid).base; return ty(tid).kind == TY_PTR; }
    // The declared type of a pointer, with the address spaces of what is stored there; without `given`, all global.
    // `all`: also those that the declaration has.
    __device__ __noinline__ uint32_t adopt(uint32_t declared, uint32_t given, bool all = false) {
        const TypeRec d = ty(declared);
        if (d.kind == TY_ARRAY && holds_pointer(d.base) && d.array_len) return tu_make_array(*env, adopt(d.base, given, all), d.array_len, d.is_complete);
        if (d.kind != TY_PTR) return declared;
        const bool known = given != UINT32_MAX && ty(given).kind == TY_PTR;
        const uint8_t own = ty(d.base).addr_space, as = own && !(all && known) ? own : known ? space_at(given) : (uint8_t)AS_GLOBAL;
        uint32_t base = d.base;
        if (ty(base).kind == TY_PTR) base = adopt(base, known ? ty(given).base : UINT32_MAX, all);
        else if (own != as) {   // the same type in another space
            if (base < env->max_types && own) base = plain_space(base);
        }
        return tu_make_ptr(*env, as != ty(base).addr_space ? with_space(base, as) : base);
    }
    __device__ __noinline__ uint32_t plain_space(uint32_t tid) {
        for (uint32_t i = 0; i < SPV_AS; i++) if (sc->as_key[i] && sc->as_tid[i] == tid) return sc->as_key[i] / 8u;
        return tid;
    }
    // Members that point to objects are pointers to bytes in the module, because a class can point to itself.
    __device__ __noinline__ uint32_t stored_type(uint32_t tid) {
        if (!sycl || ty(tid).kind != TY_PTR) return tid;
        uint32_t to = ty(tid).base;
        while (ty(to).kind == TY_PTR) to = ty(to).base;
        return is_record(ty(to)) ? tu_make_ptr(*env, with_space(TID_VOID, space_at(tid))) : tid;
    }
    __device__ __noinline__ void settle_members(const TypeRec& s) {
        for (uint32_t i = 0; i < s.members_count; i++) {
            const uint32_t at = s.members_start + i;
            if (at >= SPV_FIELDS) { fail(FE_SPV_LARGE); return; }
            if (sc->member_state[at] || !holds_pointer(env->fields[at].type_id)) continue;
            uint32_t p = env->fields[at].type_id;
            while (ty(p).kind == TY_ARRAY) p = ty(p).base;
            sc->member_state[at] = space_at(p) ? 2 : 1;
            env->fields[at].type_id = adopt(env->fields[at].type_id, UINT32_MAX);
        }
    }
    __device__ __noinline__ uint32_t known_slot(uint64_t key, uint32_t tid, uint8_t state) {
        key |= 1;
        for (uint32_t i = 0; i < SPV_KNOWN; i++) {
            SpvKnown& k = sc->known[(key + i) % SPV_KNOWN];
            if (k.key == 0) { k.key = key; k.tid = tid; k.state = state; }
            if (k.key == key) return SLOT_KNOWN + (uint32_t)((key + i) % SPV_KNOWN);
        }
        fail(FE_SPV_LARGE);
        return SLOT_KNOWN;
    }
    __device__ uint32_t known_type(uint32_t slot) const { return sc->known[slot - SLOT_KNOWN].tid; }
    __device__ __noinline__ uint64_t function_key(uint32_t job, const SpvRoot* roots, uint32_t n) const {
        uint64_t h = 1469598103934665603ull ^ job;
        for (uint32_t i = 0; i < n; i++) h = (h * 1099511628211ull) ^ roots[i].elem;
        return h * 0x9E3779B97F4A7C15ull;
    }
    // Where the result of a function has its address space. The first guess: that of an argument with the same type.
    __device__ __noinline__ uint32_t result_slot(uint32_t job, const TypeRec& f, const SpvRoot* roots, uint32_t n) {
        uint32_t like = UINT32_MAX;
        for (uint32_t i = 0; i < n && like == UINT32_MAX; i++)
            if (roots[i].elem && ty(f.base).kind == TY_PTR && ty(ty(f.base).base).kind == ty(ty(roots[i].elem).base).kind && ty(ty(f.base).base).size == ty(ty(roots[i].elem).base).size) like = roots[i].elem;
        return known_slot(function_key(job, roots, n), adopt(f.base, like), 1);
    }
    // A pointer goes to a place that was taken for another memory.
    __device__ __noinline__ void again(uint32_t slot, uint32_t given, uint32_t have) {
        if (error) return;
        uint8_t* state = nullptr;
        uint32_t* tid = nullptr;
        if (slot >= SLOT_KNOWN) { SpvKnown& k = sc->known[slot - SLOT_KNOWN]; state = &k.state; tid = &k.tid; }
        else if (slot) { state = &sc->member_state[slot - 1]; tid = &env->fields[slot - 1].type_id; }
        if (state && *state == 1) {
            *state = 2;
            *tid = adopt(*tid, given, true);
            error = FE_SPV_AGAIN;
            return;
        }
        // One of the two may itself come from a guess: only if the rest of the module changes nothing, this is an error.
        if (space_at(given) == AS_GLOBAL || space_at(have) == AS_GLOBAL) { if (!doubt) { doubt = cur.pos; doubt_job = job_now; } }
        else fail(FE_SPV_MEMORIES);
    }
    __device__ bool same_memory(uint32_t a, uint32_t b) { return ty(a).kind != TY_PTR || ty(b).kind != TY_PTR || t_mem(a) == t_mem(b); }

    // A function without a body: one of the C library or a built-in one of OpenCL (`__gpucc_cl_` in front of its name)
    __device__ __noinline__ SpvVal outside_function(uint32_t tok, uint32_t sym, SpvVal* arg, uint32_t n) {
        const char* s = ts->d_src + ts->d_off[tok];
        uint32_t len = ts->d_len[tok], from = 0;
        const TypeRec f = ty(env->syms[sym].type_id);
        uint32_t want = f.members_count;
        if (want == 1 && ty(env->params[f.members_start].type_id).kind == TY_VOID) want = 0;
        if (len > 11 && name_is(s, 11, "__gpucc_cl_")) from = 11;
        for (uint32_t i = 0; i < n && i < want && !error; i++) {
            const uint32_t p = ty_decay(*env, env->params[f.members_start + i].type_id);
            if (ty(p).kind != TY_PTR) arg[i] = implicit(arg[i], p);
        }
        if (error) return SpvVal{};
        SpvVal v = builtin_call(tok, arg, n, from);
        if (error || v.kind == V_VOID || ty(f.base).kind == TY_VOID) return SpvVal{};
        return convert(v, f.base);
    }
    // sinf is sin: OpenCL has one name for both types
    __device__ __noinline__ uint64_t c_name(const char* s, uint32_t len) const {
        FloatFn f;
        if (len > 2 && s[len - 1] == 'f' && !float_function(fnv1a_hash(s, len), f)) { const uint64_t h = fnv1a_hash(s, len - 1); if (float_function(h, f) || h == spv_h("ldexp") || h == spv_h("ilogb")) return h; }
        return fnv1a_hash(s, len);
    }
    // Those of GCC that the front end or a header writes
    __device__ __noinline__ bool gnu_builtin(const char* s, uint32_t len, uint32_t tok, SpvVal* a, uint32_t n, SpvVal& out) {
        if (len < 11 || !name_is(s, 10, "__builtin_")) return false;
        const uint64_t h = fnv1a_hash(s + 10, len - 10);
        const bool copy = h == spv_h("memcpy") || h == spv_h("memmove");
        if (h == spv_h("expect") && n == 2) { out = rvalue(a[0]); return true; }
        if ((h == spv_h("unreachable") || h == spv_h("trap")) && n == 0) { op(OP_UNREACHABLE); dead = true; out = SpvVal{}; return true; }
        if ((h == spv_h("inf") || h == spv_h("huge_val")) && n == 0) { out = value(TID_F64, real(TID_F64, 1e308 * 10)); return true; }
        if ((h == spv_h("inff") || h == spv_h("huge_valf")) && n == 0) { out = value(TID_F32, real(TID_F32, 1e308 * 10)); return true; }
        if (h == spv_h("clz") || h == spv_h("ctz") || h == spv_h("popcount") || h == spv_h("clzl") || h == spv_h("ctzl") || h == spv_h("popcountl") || h == spv_h("clzll") || h == spv_h("ctzll") || h == spv_h("popcountll")) {
            if (n != 1) { out = bad_args(tok); return true; }
            uint32_t cut = 0;
            while (s[len - 1 - cut] == 'l') cut++;
            a[0] = convert(a[0], cut ? TID_U64 : TID_U32);
            out = convert(int_function(fnv1a_hash(s + 10, len - 10 - cut), tok, a, n), TID_I32);
            return true;
        }
        if (copy || h == spv_h("memset")) {
            if (n != 3 || ty(a[0].tid).kind != TY_PTR || (copy && ty(a[1].tid).kind != TY_PTR)) { out = bad_args(tok); return true; }
            out = a[0];
            const uint8_t to = space_at(a[0].tid);
            a[2] = convert(a[2], TID_U64);
            if (!copy) {   // the front end sets whole objects to 0
                const uint32_t whole = ty(a[0].tid).base;
                if (!a[1].con || a[1].num != 0 || !a[2].con || (uint64_t)a[2].num != ty(whole).size) { out = bad_args(tok); return true; }
                op(OP_STORE, a[0].id, null_of(t_mem(whole)));
                return true;
            }
            const uint32_t d = convert(a[0], tu_make_ptr(*env, with_space(TID_U8, to))).id, from = convert(a[1], tu_make_ptr(*env, with_space(TID_U8, space_at(a[1].tid)))).id;
            op(OP_COPY_SIZED, d, from, a[2].id);
            return true;
        }
        a[0] = n ? a[0] : SpvVal{};
        const uint64_t c = c_name(s + 10, len - 10);
        FloatFn f;
        if (!float_function(c, f) || n != f.args || shader()) return false;
        const uint32_t tid = unify(a, n, true);
        if (error) return true;
        out = value(tid, n == 1 ? inst(f.cl, tid, a[0].id) : n == 2 ? inst(f.cl, tid, a[0].id, a[1].id) : inst(f.cl, tid, a[0].id, a[1].id, a[2].id));
        return true;
    }

    // Writes the module, again and again until all pointers fit
    __device__ __noinline__ uint32_t run_sycl(uint32_t* out, uint32_t out_cap) {
        for (uint32_t round = 0;; round++) {
            for (uint32_t i = 0; i < SPV_HASH; i++) sc->interned[i] = 0;
            SpvBuf* const all[] = {&names, &decos, &types, &funcs, &body, &vars, &entries, &modes};
            for (SpvBuf* b : all) b->n = 0;
            for (uint32_t i = 0; i < BI_COUNT; i++) builtin[i] = 0;
            num_funcs = num_structs = num_globals = num_calls = num_specs = 0;
            sized = 0; size_vector = own_size = 0; error = 0; doubt = 0;
            const uint32_t words = run(out, out_cap);
            if (error == FE_SPV_AGAIN) { if (round < 2000) continue; error = FE_SPV_LARGE; return 0; }
            if (!error && doubt) { job_now = doubt_job; fail(FE_SPV_MEMORIES, doubt); return 0; }
            return words;
        }
    }
