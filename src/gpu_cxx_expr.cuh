    // Included inside struct Compiler of gpu_cxx.cuh: expressions, conversions and overloads.
    //
    // The trees are typed, and conversions are explicit in them. A reference is a pointer: the value of an expression with
    // a reference type is the address, and E_DEREF of it is the object.

    int depth;
    uintptr_t stack_floor;   // the stack must not grow below this address (0: unknown)
    struct Deeper {   // against running out of stack
        Compiler* c;
        __device__ Deeper(Compiler* cc) : c(cc) {
            const char here = 0;
            if (++c->depth <= 5000 && (uintptr_t)&here >= c->stack_floor) return;
            c->trial = 0;   // an error also where the program may try something
            c->fail("this is nested too deeply");
        }
        __device__ ~Deeper() { c->depth--; }
    };

    __device__ __noinline__ Expr* ex(uint8_t k, Type* t, uint8_t vc, uint32_t tok, Expr* a = nullptr, Expr* b = nullptr, Expr* c = nullptr) {
        Expr* e = make<Expr>();
        e->k = k; e->t = t; e->vc = vc; e->tok = tok; e->a = a; e->b = b; e->c = c;
        return e;
    }
    __device__ Expr* int_ex(int64_t v, Type* t, uint32_t tok) { Expr* e = ex(E_INT, t, 0, tok); e->v = v; return e; }
    __device__ Expr* error(uint32_t tok) { return ex(E_ERROR, basic[TY_INT], 0, tok); }
    __device__ Expr* wrong(uint32_t tok, const char* msg, Name* n = nullptr) { fail(tok, msg, n); return error(tok); }
    // The object behind an expression with a reference type
    __device__ __noinline__ Expr* object(Expr* e) {
        if (!is_ref(e->t)) return e;
        const bool l = e->t->k == TY_LREF || e->k == E_VAR || e->k == E_MEMBER || e->t->base->k == TY_FUNC;
        return ex(E_DEREF, e->t->base, l ? 1 : 2, e->tok, e);
    }

    // ---- types of values
    __device__ __noinline__ Type* promoted(Type* t) {
        if (t->k == TY_ENUM) { if (t->en->scoped) return t->unq; if (t->en->prom) return t->en->prom; t = t->en->under; }
        switch (t->k) {
            case TY_BOOL: case TY_CHAR: case TY_SCHAR: case TY_UCHAR: case TY_CHAR16: case TY_SHORT: case TY_USHORT: case TY_WCHAR: return basic[TY_INT];
            case TY_CHAR32: return basic[TY_UINT];
            default: return t->unq;
        }
    }
    __device__ __noinline__ Type* common(Type* a, Type* b) {   // the usual arithmetic conversions
        a = promoted(a); b = promoted(b);
        if (is_float(a) || is_float(b)) return !is_float(b) ? a : !is_float(a) ? b : a->k > b->k ? a : b;
        if (a == b) return a;
        const bool ua = is_unsigned(a), ub = is_unsigned(b);
        if (ua == ub) return a->k > b->k ? a : b;
        Type *u = ua ? a : b, *s = ua ? b : a;
        const uint8_t ru = (uint8_t)(u->k - 1), rs = s->k;   // the ranks: every unsigned type follows its signed one
        if (ru >= rs) return u;
        if (size_of(s) > size_of(u)) return s;
        return basic[s->k + 1];
    }
    // A prvalue: arrays and functions become pointers, constants their values
    __device__ __noinline__ Expr* rv(Expr* e) {
        if (bad() || e->k == E_LIST || e->k == E_ERROR) return e;
        if (e->k == E_OVERLOADS) {
            Func* f = only_function(e);
            if (!f) return wrong(e->tok, "it is not clear which of these functions this means:", e->d->name);
            e = function_ex(f, e->tok);
        }
        if (e->t->k == TY_ARRAY) return ex(E_DECAY, ptr(e->t->base), 0, e->tok, materialize(e));
        if (e->t->k == TY_FUNC) return ex(E_ADDR, ptr(e->t), 0, e->tok, e);
        if (!e->vc) return e;
        if (e->k == E_VAR && (e->t->cv & CV_CONST) && !(e->t->cv & CV_VOLATILE) && (is_int(e->t) || e->t->k == TY_ENUM)) {
            int64_t v;
            if (constant_var(e->var, v)) return int_ex(v, e->t->unq, e->tok);
        }
        if (e->t->k == TY_CLASS) return e;
        if (e->t->cv) { Expr* c = make<Expr>(); *c = *e; c->t = e->t->unq; c->vc = 0; c->flag = (e->t->cv & CV_VOLATILE) != 0; return c; }
        Expr* c = make<Expr>(); *c = *e; c->vc = 0;
        return c;
    }
    // A glvalue with an address
    __device__ __noinline__ Expr* materialize(Expr* e) {
        if (e->vc || e->k == E_STR || e->k == E_ERROR) return e;
        return ex(E_TEMP, e->t, 2, e->tok, e);
    }
    __device__ __noinline__ Expr* address(Expr* e) {   // no conversion operator, no overloading
        if (e->k == E_DEREF && !is_ref(e->a->t)) return e->a;
        return ex(E_ADDR, ptr(e->t), 0, e->tok, e);
    }
    __device__ Expr* function_ex(Func* f, uint32_t tok) { Expr* e = ex(E_FUNC, f->t, 1, tok); e->fn = f; return e; }
    __device__ __noinline__ Func* only_function(Expr* e) {
        Func* f = nullptr;
        for (Decl* d = e->d; d; d = d->next) {
            if (d->k == D_FUNC) { if (e->has_targs) continue; if (f) return nullptr; f = d->fn; }
            else if (d->k == D_TEMPLATE && d->tm->k == 0) {
                if (!e->has_targs) return nullptr;
                const State s = save();
                trial++;
                TArg* got = make<TArg>(d->tm->n + 1);
                TArg* a = explicit_args(d->tm, e, got) ? full_args(d->tm, d->tm->params, d->tm->n, got, d->tm->n, true) : nullptr;
                Func* g = a && !bad() ? function_instance(d->tm, a) : nullptr;
                trial--;
                restore(s);
                if (g) { if (f) return nullptr; f = g; }
            }
        }
        if (f && f->auto_ret) need_body(f);
        return f;
    }

    // ---- conversions
    // How well an argument fits: smaller is better
    enum { C_EXACT = 0, C_QUAL = 1, C_PROMOTION = 2, C_CONVERSION = 4, C_BOOL = 5, C_USER = 8, C_ELLIPSIS = 16, C_NO = 100 };
    __device__ __noinline__ static bool quals_fit(Type* from, Type* to) {   // T* to const T*, at every level
        bool all_const = true;
        for (int level = 0;; level++) {
            if (from->cv & ~to->cv) return false;
            if (from->cv != to->cv && !all_const) return false;
            all_const = all_const && (to->cv & CV_CONST);
            if (from->unq == to->unq) return true;
            if (from->k == TY_ARRAY && to->k == TY_ARRAY && from->n == to->n) { from = from->base; to = to->base; continue; }
            if (from->k != TY_PTR || to->k != TY_PTR) return false;
            from = from->base; to = to->base;
        }
    }
    __device__ __noinline__ Field* base_path(Class* c, Class* to, uint32_t& off) {   // the field of c that leads to the base
        complete(c);
        for (uint32_t i = 0; i < c->nfields; i++) {
            Field* f = c->fields[i];
            if (!f->is_base) continue;
            if (f->t->cls == to) { off += f->off; return f; }
            uint32_t more = 0;
            if (base_path(f->t->cls, to, more)) { off += f->off + more; return f; }
        }
        return nullptr;
    }
    __device__ bool derives(Class* c, Class* from) { uint32_t off = 0; return c != from && base_path(c, from, off) != nullptr; }
    __device__ __noinline__ static bool is_zero(Expr* e) { return e->k == E_NULL || (e->k == E_INT && e->v == 0 && !e->paren && is_int(e->t)); }
    __device__ __noinline__ int rank(Expr* e, Type* to) {
        if (to->k == TY_AUTO || to->dep) return C_EXACT;
        if (e->k == E_ERROR) return C_EXACT;
        if (e->k == E_LIST) return rank_list(e, to);
        if (is_ref(to)) return rank_ref(e, to);
        if (e->k == E_OVERLOADS) return to->k == TY_PTR && to->base->k == TY_FUNC && pick_function(e, to->base) ? C_EXACT : C_NO;
        Type* f = e->t;
        if (to->k == TY_CLASS) {
            if (f->k == TY_CLASS) { if (f->cls == to->cls) return C_EXACT; if (derives(f->cls, to->cls)) return C_CONVERSION; }
            return in_user ? (int)C_NO : converting(e, to, false, nullptr) ? (int)C_USER : (int)C_NO;
        }
        if (f->k == TY_CLASS) return !in_user && conversion_function(e, to) ? (int)C_USER : (int)C_NO;
        if (f->k == TY_ARRAY) f = ptr(f->base);
        if (f->k == TY_FUNC) f = ptr(f);
        f = f->unq; to = to->unq;
        if (f == to) return C_EXACT;
        if (to->k == TY_BOOL) return is_arith(f) || is_plain_enum(f) ? (int)C_CONVERSION : f->k == TY_PTR ? (int)C_BOOL : (int)C_NO;
        if (is_arith(to)) {
            if (!is_arith(f) && !is_plain_enum(f)) return C_NO;
            if (is_int(to) && !is_float(f) && promoted(f) == to) return C_PROMOTION;
            if (f->k == TY_FLOAT && to->k == TY_DOUBLE) return C_PROMOTION;
            return C_CONVERSION;
        }
        if (to->k == TY_PTR) {
            if (is_zero(e) || f->k == TY_NULLPTR) return C_CONVERSION;
            if (f->k != TY_PTR) return C_NO;
            if (quals_fit(f->base, to->base)) return C_QUAL;
            if (f->base->cv & ~to->base->cv) return C_NO;
            if (to->base->k == TY_VOID && f->base->k != TY_FUNC) return C_CONVERSION;
            if (f->base->k == TY_CLASS && to->base->k == TY_CLASS && derives(f->base->cls, to->base->cls)) return C_CONVERSION;
            return C_NO;
        }
        if (to->k == TY_NULLPTR) return is_zero(e) ? C_CONVERSION : C_NO;
        return C_NO;
    }
    __device__ __noinline__ int rank_ref(Expr* e, Type* to) {
        Type* t = to->base;
        if (e->k == E_OVERLOADS) return t->k == TY_FUNC && pick_function(e, t) ? C_EXACT : C_NO;
        const bool same_kind = same(e->t, t) || (e->t->k == TY_CLASS && t->k == TY_CLASS && derives(e->t->cls, t->cls)) || (e->t->k == TY_ARRAY && t->k == TY_ARRAY && t->n < 0 && e->t->base == t->base);
        const int up = same(e->t, t) ? 0 : e->t->k == TY_ARRAY ? 0 : (int)C_CONVERSION;
        const uint8_t cv = e->t->k == TY_ARRAY ? e->t->base->cv : e->t->cv, tcv = t->k == TY_ARRAY ? t->base->cv : t->cv;
        if (same_kind || (e->t->k == TY_ARRAY && t->k == TY_ARRAY && e->t->n == t->n && e->t->base->unq == t->base->unq)) {
            if (cv & ~tcv) return C_NO;
            if (to->k == TY_LREF) { if (e->vc != 1 && !(tcv & CV_CONST)) return C_NO; return up + (cv != tcv || e->vc != 1 ? 1 : 0); }
            return e->vc == 1 && e->t->k != TY_FUNC ? (int)C_NO : up;
        }
        if (to->k == TY_LREF && !(tcv & CV_CONST)) return C_NO;
        const int r = rank(e, t->unq);   // through a temporary
        return r;
    }
    __device__ __noinline__ int rank_list(Expr* e, Type* to) {
        if (is_ref(to)) { if (to->k == TY_LREF && !(to->base->cv & CV_CONST)) return C_NO; to = to->base->unq; }
        if (to->k == TY_CLASS) {
            Class* c = to->cls;
            complete(c);
            if (!c->complete) return C_NO;
            if (e->n == 1 && e->list[0]->k != E_LIST && e->list[0]->t->k == TY_CLASS && e->list[0]->t->cls == c) return C_EXACT;
            if (Type* el = listed(to)) { int r = C_EXACT; for (uint32_t i = 0; i < e->n && r < C_NO; i++) { const int q = rank(e->list[i], el); if (q > r) r = q; } return r; }
            if (!aggregate(c)) { if (e->n == 0) return C_USER; Conv got{}; return pick_list_ctor(c, e, false) || pick_ctor(c, e->list, e->n, false, got) ? C_USER : C_NO; }
            uint32_t at = 0;
            for (uint32_t i = 0; i < c->nfields && at < e->n; i++) { if (rank(e->list[at], c->fields[i]->t) == C_NO && !(c->fields[i]->t->k == TY_CLASS || c->fields[i]->t->k == TY_ARRAY)) return C_NO; at++; }
            return at < e->n && !has_nested(c) ? C_NO : C_USER;
        }
        if (to->k == TY_ARRAY) return C_USER;
        return e->n == 0 ? (int)C_EXACT : e->n == 1 ? rank(e->list[0], to) : (int)C_NO;
    }
    __device__ static bool has_nested(Class* c) { for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->t->k == TY_CLASS || c->fields[i]->t->k == TY_ARRAY) return true; return false; }
    bool in_user;               // one user-defined conversion is enough

    __device__ static bool aggregate(Class* c) { return !c->ctors && !c->closure && !c->dynamic; }
    __device__ __noinline__ bool trivial_dtor(Type* t) {
        while (t->k == TY_ARRAY) t = t->base;
        if (t->k != TY_CLASS) return true;
        Class* c = t->cls;
        complete(c);
        if (c->user_dtor || (c->dtor && c->dtor->is_virtual)) return false;
        if (c->is_union) return true;
        for (uint32_t i = 0; i < c->nfields; i++) if (!trivial_dtor(c->fields[i]->t)) return false;
        return true;
    }
    __device__ __noinline__ bool trivial_copy(Type* t) {   // copying it is copying the bytes
        while (t->k == TY_ARRAY) t = t->base;
        if (t->k != TY_CLASS) return true;
        Class* c = t->cls;
        complete(c);
        if (c->user_copy || c->dynamic) return false;
        if (c->is_union) return true;
        for (uint32_t i = 0; i < c->nfields; i++) if (!is_ref(c->fields[i]->t) && !trivial_copy(c->fields[i]->t)) return false;
        return true;
    }
    __device__ __noinline__ bool trivial_assign(Type* t) {
        while (t->k == TY_ARRAY) t = t->base;
        if (t->k != TY_CLASS) return true;
        Class* c = t->cls;
        complete(c);
        if (c->user_assign || c->dynamic) return false;
        if (c->is_union) return true;
        for (uint32_t i = 0; i < c->nfields; i++) if (!trivial_assign(c->fields[i]->t)) return false;
        return true;
    }
    __device__ __noinline__ bool trivial_default(Type* t) {   // nothing happens without an initial value
        while (t->k == TY_ARRAY) t = t->base;
        if (t->k != TY_CLASS) return true;
        Class* c = t->cls;
        complete(c);
        if (c->dynamic) return false;
        if (c->ctors || c->defaults) { if (c->defaults) return false; Func* f = default_ctor(c); return f && f->synth == SY_DEFAULT && members_trivial(c); }
        return members_trivial(c);
    }
    __device__ bool members_trivial(Class* c) { if (!c->is_union) for (uint32_t i = 0; i < c->nfields; i++) if (!is_ref(c->fields[i]->t) && !trivial_default(c->fields[i]->t)) return false; return true; }
    // As the ABI passes it: in registers or as a copy, or through a pointer
    __device__ bool by_pointer(Type* t) { return t->k == TY_CLASS && (!trivial_copy(t) || !trivial_dtor(t)); }

    __device__ __noinline__ Expr* cast(Expr* e, Type* to) {
        to = to->unq;
        if (e->t->unq == to && !e->vc) return e;
        if (e->k == E_INT && (is_int(to) || to->k == TY_ENUM) && size_of(to) <= 8) { Expr* r = int_ex(wrap(e->v, to), to, e->tok); return r; }
        if (e->k == E_NULL && to->k == TY_PTR) return ex(E_NULL, to, 0, e->tok);
        return ex(E_CAST, to, 0, e->tok, e);
    }
    __device__ __noinline__ Expr* to_base(Expr* e, Class* to) {   // a glvalue of a base class
        Class* c = e->t->cls;
        uint32_t off = 0;
        while (c != to) {
            Field* f = base_path(c, to, off);
            if (!f) return wrong(e->tok, "this is not a base class");
            Expr* m = ex(E_MEMBER, qual(f->t, e->t->cv), e->vc ? e->vc : 2, e->tok, e->vc ? e : materialize(e));
            m->field = f;
            e = m; c = f->t->cls;
        }
        return e;
    }
    // Implicit conversion, for an initialization or an argument. `what` for the message
    __device__ __noinline__ Expr* convert(Expr* e, Type* to, bool direct = false) {
        if (bad() || e->k == E_ERROR) return error(e->tok);
        if (is_ref(to)) return bind_ref(e, to);
        if (e->k == E_LIST) return from_list(e, to->unq);
        if (to->k == TY_CLASS) {
            if (e->t->k == TY_CLASS && (e->t->cls == to->cls || derives(e->t->cls, to->cls))) {
                if (e->t->cls == to->cls && !e->vc) return e;
                Expr* src = e->t->cls == to->cls ? e : to_base(e, to->cls);
                return copy_of(src, to->unq);
            }
            Expr* r = nullptr;
            if (converting(e, to->unq, direct, &r)) return r;
            return no_conversion(e, to);
        }
        if (e->k == E_OVERLOADS) {
            Func* f = to->k == TY_PTR && to->base->k == TY_FUNC ? pick_function(e, to->base) : nullptr;
            if (!f) return no_conversion(e, to);
            return ex(E_ADDR, to->unq, 0, e->tok, function_ex(f, e->tok));
        }
        if (e->t->k == TY_CLASS) {
            if (e->t->cls->closure && to->k == TY_PTR && to->base->k == TY_FUNC) {
                Func* g = invoker(e->t->cls, to->base);
                return g ? ex(E_ADDR, to->unq, 0, e->tok, function_ex(g, e->tok)) : no_conversion(e, to);
            }
            Func* f = conversion_function(e, to);
            if (!f) return no_conversion(e, to);
            Expr* r = call(f, e, nullptr, 0, e->tok);
            return convert(rv(r), to);
        }
        if (rank(e, to) == C_NO) return no_conversion(e, to);
        e = rv(e);
        if (to->k == TY_PTR && is_zero(e)) return ex(E_NULL, to->unq, 0, e->tok);
        if (to->k == TY_PTR && e->t->k == TY_PTR && e->t->base->k == TY_CLASS && to->base->k == TY_CLASS && e->t->base->cls != to->base->cls) return base_pointer(e, to);
        return cast(e, to);
    }
    __device__ __noinline__ Expr* base_pointer(Expr* e, Type* to) {
        Expr* o = ex(E_DEREF, e->t->base, 1, e->tok, e);
        Expr* b = address(to_base(o, to->base->cls));
        b->t = to->unq;
        uint32_t off = 0;
        base_path(e->t->base->cls, to->base->cls, off);
        return shifted(e, b, off);
    }
    // r is e with another offset. Null stays null.
    __device__ __noinline__ Expr* shifted(Expr* e, Expr* r, int64_t off) {
        if (!off || e->k == E_ADDR || e->k == E_DECAY || e->k == E_NEW || (e->k == E_VAR && e->var->fn && e->var->fn->this_var == e->var)) return r;
        Expr* s = ex(E_SHIFT, r->t, 0, e->tok, e, r);
        s->v = off;
        return s;
    }
    __device__ __noinline__ Expr* no_conversion(Expr* e, Type* to) {
        if (e->k == E_OVERLOADS) return wrong(e->tok, "none of these functions has the type that is needed:", e->d->name);
        if (is_void(e->t)) return wrong(e->tok, "a value is needed here, and this is void");
        return wrong(e->tok, to->k == TY_CLASS ? "this cannot become an object of the class" : to->k == TY_PTR ? "this cannot become the pointer that is needed" : is_ref(to) ? "this cannot be bound to the reference" : "this cannot become a value of the type that is needed", to->k == TY_CLASS ? to->cls->name : nullptr);
    }
    __device__ __noinline__ Expr* bind_ref(Expr* e, Type* to) {
        Type* t = to->base;
        if (e->k == E_OVERLOADS) { Func* f = t->k == TY_FUNC ? pick_function(e, t) : nullptr; if (!f) return no_conversion(e, to); e = function_ex(f, e->tok); }
        if (e->k == E_LIST) {
            if (rank_list(e, to) == C_NO && t->k != TY_CLASS && t->k != TY_ARRAY) return no_conversion(e, to);
            e = materialize(from_list(e, t->unq));
        }
        else {
            if (rank(e, to) == C_NO) return no_conversion(e, to);
            if (e->t->k == TY_CLASS && t->k == TY_CLASS && e->t->cls != t->cls && derives(e->t->cls, t->cls)) e = to_base(materialize(e), t->cls);
            else if (!same(e->t, t) && !(e->t->k == TY_ARRAY && t->k == TY_ARRAY)) e = materialize(convert(e, t->unq));
            else e = materialize(e);
        }
        if (e->k == E_MEMBER && e->field->is_bits) e = materialize(rv(e));
        return ex(E_BOUND, to, 0, e->tok, e);
    }
    // A new object with the value of a glvalue
    __device__ __noinline__ Expr* copy_of(Expr* e, Type* t) {
        if (trivial_copy(t)) return ex(E_COPY, t, 0, e->tok, e);
        Conv got{};
        Expr* args[1] = { e };
        Func* f = pick_ctor(t->cls, args, 1, true, got);
        if (!f) { if (!bad()) fail(e->tok, "this class cannot be copied:", t->cls->name); return error(e->tok); }
        return construct(f, args, 1, e->tok);
    }
    __device__ __noinline__ Func* default_ctor(Class* c) {
        for (Decl* d = find(c->scope, intern("{}")); d; d = d->next) if (d->k == D_FUNC) { bool all = true; for (uint32_t i = 0; i < d->fn->nparams; i++) all = all && d->fn->params[i].def; if (all) return d->fn; }
        return nullptr;
    }
    __device__ __noinline__ Expr* construct(Func* f, Expr** args, uint32_t n, uint32_t tok) {
        Class* c = f->cls;
        Expr* e = ex(E_CTOR, c->t, 0, tok);
        if (f->is_deleted) return wrong(tok, "this constructor is deleted:", c->name);
        e->fn = f;
        e->list = arguments(f, args, n, tok, e->n);
        if (c->abstract && !abstract_ok) return wrong(tok, "this class is abstract, a function has no definition:", c->name);
        if (f->synth == SY_DEFAULT && c->dynamic) { e->post = true; return e; }
        if (f->synth == SY_DEFAULT && !bad()) return value_init(c->t, tok, true);
        if ((f->synth == SY_COPY || f->synth == SY_MOVE) && trivial_copy(c->t) && n == 1 && !bad()) return ex(E_COPY, c->t, 0, tok, materialize(args[0]));
        return e;
    }
    // T(args) or T x(args)
    __device__ __noinline__ Expr* make_object(Type* t, Expr** args, uint32_t n, uint32_t tok) {
        Class* c = t->cls;
        complete(c);
        if (!c->complete) return wrong(tok, "this needs the definition of", c->name);
        if (n == 1 && args[0]->k != E_LIST && args[0]->t->k == TY_CLASS && args[0]->t->cls == c) return args[0]->vc ? copy_of(args[0], c->t) : args[0];
        if (n == 0) return value_init(c->t, tok, false);
        Conv got{};
        Func* f = pick_ctor(c, args, n, true, got);
        if (f) return construct(f, args, n, tok);
        if (bad()) return error(tok);
        if (n == 1 && args[0]->k != E_LIST) {
            if (args[0]->t->k == TY_CLASS) { if (derives(args[0]->t->cls, c)) return copy_of(to_base(args[0], c), c->t); if (conversion_function(args[0], c->t)) return convert(args[0], c->t); }
        }
        return wrong(tok, "no constructor fits these arguments:", c->name);
    }
    // T(), T{}: zero first, unless there is a constructor of the program
    __device__ __noinline__ Expr* value_init(Type* t, uint32_t tok, bool defaulted) {
        if (t->k != TY_CLASS) return ex(E_ZERO, t->unq, 0, tok);
        Class* c = t->cls;
        complete(c);
        if (!c->complete) return wrong(tok, "this needs the definition of", c->name);
        if (c->ctors && !defaulted) {
            Func* f = default_ctor(c);
            if (!f) { Conv got{}; f = pick_ctor(c, nullptr, 0, true, got); }
            if (!f) return wrong(tok, "this class has no constructor without arguments:", c->name);
            return construct(f, nullptr, 0, tok);
        }
        if (trivial_default(t) || (c->nfields == 0)) return ex(E_ZERO, t->unq, 0, tok);
        Expr* l = ex(E_LIST, basic[TY_VOID], 0, tok);
        l->end = tok;
        uint32_t at = 0;
        return fill_class(l, at, t->unq);
    }
    // T x;
    __device__ __noinline__ Expr* default_init(Type* t, uint32_t tok) {
        Type* el = t;
        while (el->k == TY_ARRAY) el = el->base;
        if (trivial_default(t)) return nullptr;
        if (t->k == TY_ARRAY) { Expr* e = ex(E_AGG, t->unq, 0, tok); e->n = 0; e->c = t->base->k == TY_ARRAY || el->k == TY_CLASS ? default_init(t->base, tok) : nullptr; return e; }
        Expr* e = value_init(t, tok, false);
        if (e->k == E_CTOR) e->post = false;
        return e;
    }
    bool abstract_ok;           // for a base
    bool no_dispatch;           // in an operator= made here

    // ---- std::initializer_list, which is a pointer to a hidden array and its length
    __device__ __noinline__ Template* list_template() {
        Decl* s = find(global, intern("std"));
        Decl* d = s && s->k == D_NS ? find_in_ns(s->ns, intern("initializer_list")) : nullptr;
        return d && d->k == D_TEMPLATE && d->tm->k == 1 ? d->tm : nullptr;
    }
    // The T of initializer_list<T>, nullptr for all other types
    __device__ __noinline__ Type* listed(Type* t) {
        if (t->k != TY_CLASS || !t->cls->tm || t->cls->ntargs != 1 || t->cls->targs[0].k != TArg::TYPE) return nullptr;
        return t->cls->tm->name == intern("initializer_list") && t->cls->tm == list_template() ? t->cls->targs[0].t : nullptr;
    }
    __device__ __noinline__ bool takes_list(Func* f) {
        if (!f->nparams || f->params[0].pack || (f->nparams > 1 && !f->params[1].def)) return false;
        Type* t = f->params[0].t;
        if (is_ref(t)) t = t->base;
        return t->k == TY_SPEC ? t->tm->name == intern("initializer_list") && t->tm == list_template() : listed(t) != nullptr;
    }
    // Of the constructors for T{...}, those that take the whole list go first.
    __device__ __noinline__ Func* pick_list_ctor(Class* c, Expr* l, bool direct) {
        if (!c->ctors || !list_template()) return nullptr;
        Set s{};
        for (Decl* d = find(c->scope, intern("{}")); d; d = d->next) if (takes_list(d->k == D_FUNC ? d->fn : d->tm->pat)) candidate(s, d, nullptr, nullptr, &l, 1, direct);
        return best_of(s, &l, l->tok, c->name, !direct);
    }
    __device__ __noinline__ Expr* make_list(Expr* l, Type* t, Type* el) {
        complete(t->cls);
        Expr* e = ex(E_AGG, t->unq, 0, l->tok);
        if (t->cls->nfields != 2) return wrong(l->tok, "gpucc does not know this", t->cls->name);
        e->n = 2; e->list = make<Expr*>(3);
        Expr* a = ex(E_AGG, array(el->unq, l->n), 0, l->tok);
        a->n = l->n; a->list = make<Expr*>(l->n + 1);
        for (uint32_t i = 0; i < l->n && !bad(); i++) { Expr* x = l->list[i]; if (x->k != E_LIST && el->k != TY_CLASS) narrowing(x, el); a->list[i] = convert(x, el); }
        if (bad()) return error(l->tok);
        Type* first = ptr(qual(el, CV_CONST));
        e->list[0] = l->n ? ex(E_DECAY, first, 0, l->tok, materialize(a)) : ex(E_NULL, first, 0, l->tok);
        e->list[1] = int_ex(l->n, basic[TY_ULONG], l->tok);
        return e;
    }
    // The type of `auto x = {...}`
    __device__ __noinline__ Type* list_type(Expr* l) {
        Template* tm = list_template();
        if (!tm) { fail(l->tok, "this needs #include <initializer_list>"); return basic[TY_VOID]; }
        if (!l->n) { fail(l->tok, "the type of an empty list is not known"); return basic[TY_VOID]; }
        TArg v{};
        v.k = TArg::TYPE; v.t = auto_type(t_auto, l->list[0]);
        for (uint32_t i = 1; i < l->n && !bad(); i++) if (auto_type(t_auto, l->list[i]) != v.t) fail(l->list[i]->tok, "the values of this list have different types");
        return bad() ? basic[TY_VOID] : instance_type(tm, &v, 1);
    }

    // ---- lists
    __device__ __noinline__ Expr* from_list(Expr* l, Type* t) {
        if (t->k == TY_CLASS) {
            Class* c = t->cls;
            complete(c);
            if (!c->complete) return wrong(l->tok, "this needs the definition of", c->name);
            if (l->n == 0 && !(!aggregate(c) && !listed(t) && !default_ctor(c) && pick_list_ctor(c, l, true))) return value_init(t, l->tok, false);
            if (l->n == 1 && l->list[0]->k != E_LIST && l->list[0]->t->k == TY_CLASS && l->list[0]->t->cls == c) return convert(l->list[0], t);
            if (Type* el = listed(t)) return make_list(l, t, el);
            if (!aggregate(c)) { Func* f = pick_list_ctor(c, l, true); return f ? construct(f, &l, 1, l->tok) : bad() ? error(l->tok) : make_object(t, l->list, l->n, l->tok); }
        }
        if (t->k == TY_CLASS || t->k == TY_ARRAY) {
            if (t->k == TY_ARRAY && l->n == 1 && l->list[0]->k == E_STR) return string_array(l->list[0], t);
            uint32_t at = 0;
            Expr* e = t->k == TY_CLASS ? fill_class(l, at, t) : fill_array(l, at, t, true);
            if (!bad() && at < l->n) fail(l->list[at]->tok, "too many initial values");
            return e;
        }
        if (l->n == 0) return ex(E_ZERO, t, 0, l->tok);
        if (l->n > 1) return wrong(l->list[1]->tok, "too many initial values");
        Expr* e = l->list[0];
        if (e->k == E_LIST) return wrong(e->tok, "too many braces");
        narrowing(e, t);
        return convert(e, t);
    }
    __device__ __noinline__ void narrowing(Expr* e, Type* t) {
        if (bad() || e->k == E_OVERLOADS || !is_arith(t) || !(is_arith(e->t) || is_plain_enum(e->t))) return;
        Type* f = e->t->unq;
        if (f == t) return;
        bool narrow;
        if (is_float(f)) narrow = is_int(t) || t->k < f->k;
        else if (is_float(t)) narrow = true;
        else {
            const uint64_t sf = size_of(f), st = size_of(t);
            narrow = t->k == TY_BOOL || sf > st || (sf == st && is_unsigned(f) != is_unsigned(t)) || (sf < st && !is_unsigned(f) && is_unsigned(t));
            if (f->k == TY_BOOL) narrow = false;
        }
        if (!narrow) return;
        int64_t v;
        if (is_float(f)) { if (!is_float(t) || !constant_try(e, v)) fail(e->tok, "this conversion inside braces loses information"); return; }
        if (!constant_try(e, v)) { fail(e->tok, "this conversion inside braces loses information"); return; }
        if (is_float(t)) return;
        const int64_t w = wrap(v, t);
        if (w != v || (is_unsigned(f) != is_unsigned(t) && v < 0 && size_of(t) == 8)) fail(e->tok, "this value does not fit into the type");
    }
    __device__ __noinline__ Expr* string_array(Expr* s, Type* t) {
        if (t->n >= 0 && s->t->n > t->n) return wrong(s->tok, "this text is too long for the array");
        Expr* e = ex(E_STR, t->unq, 0, s->tok);
        e->n = s->n; e->v = s->v; e->name = s->name;
        if (t->n < 0) e->t = array(t->base, s->t->n);
        return e;
    }
    // One element: with its own braces, a value, or the start of what fills it without braces
    __device__ __noinline__ Expr* fill(Expr* l, uint32_t& at, Type* t) {
        Expr* e = l->list[at];
        if (e->k == E_LIST) { at++; return convert(e, t); }
        if (is_ref(t)) { at++; return convert(e, t); }
        if (t->k == TY_ARRAY) {
            if (e->k == E_STR && size_of(t->base) == size_of(e->t->base)) { at++; return string_array(e, t); }
            return fill_array(l, at, t, false);
        }
        if (t->k == TY_CLASS && aggregate_of(t) && !(e->k != E_OVERLOADS && e->t->k == TY_CLASS && rank(e, t) != C_NO)) return fill_class(l, at, t);
        at++;
        if (t->k != TY_CLASS) narrowing(e, t);
        return convert(e, t);
    }
    __device__ bool aggregate_of(Type* t) { complete(t->cls); return aggregate(t->cls); }
    __device__ __noinline__ Expr* fill_array(Expr* l, uint32_t& at, Type* t, bool own) {
        Expr* e = ex(E_AGG, t->unq, 0, l->tok);
        List<Expr*> v{};
        while (at < l->n && (t->n < 0 || v.n < (uint64_t)t->n) && !bad()) push(v, fill(l, at, t->base));
        if (t->n < 0) { if (!own) return wrong(l->tok, "the length of this array is not known"); e->t = array(t->base, v.n); }
        e->list = v.p; e->n = v.n;
        if ((uint64_t)e->t->n > v.n) { Type* el = t->base; while (el->k == TY_ARRAY) el = el->base; if (el->k == TY_CLASS && !trivial_default(el)) { Expr* none = ex(E_LIST, basic[TY_VOID], 0, l->tok); e->c = from_list(none, t->base->unq); } }
        return e;
    }
    __device__ __noinline__ Expr* fill_class(Expr* l, uint32_t& at, Type* t) {
        Class* c = t->cls;
        complete(c);
        Expr* e = ex(E_AGG, t->unq, 0, l->tok);
        e->n = c->nfields;
        e->list = make<Expr*>(c->nfields + 1);
        Func* own = nullptr;   // `this` in the default values is the object that is being made
        for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
            Field* f = c->fields[i];
            if (f->is_bits && !f->name) continue;
            if (l->n > at && l->list[at]->name) {   // .name = value
                Decl* d = find(c->scope, l->list[at]->name);
                if (!d || d->k != D_FIELD) { fail(l->list[at]->tok, "the class has no such member:", l->list[at]->name); break; }
                if (d->field != f) { if (!f->init && !is_ref(f->t)) { if (!trivial_default(f->t)) e->list[i] = value_init(f->t, l->tok, false); } else e->list[i] = field_default(f, own); continue; }
                Expr* v = l->list[at++];
                e->list[i] = convert(v->a, f->t);
                continue;
            }
            if (at < l->n && !(c->is_union && i)) { e->list[i] = fill(l, at, f->t); if (c->is_union) break; continue; }
            if (c->is_union && !f->init) continue;
            if (f->init) e->list[i] = field_default(f, own);
            else if (is_ref(f->t)) fail(l->tok, "this reference needs an initial value:", f->name);
            else if (f->t->k == TY_CLASS && !trivial_default(f->t)) e->list[i] = value_init(f->t, l->tok, false);
            else if (f->t->k == TY_ARRAY && !trivial_default(f->t)) { Expr* none = ex(E_LIST, basic[TY_VOID], 0, l->tok); uint32_t z = 0; e->list[i] = fill_array(none, z, f->t, false); }
            if (c->is_union && e->list[i]) break;
        }
        if (own && own->this_var) e->fn = own;
        return e;
    }
    __device__ __noinline__ Expr* field_default(Field* f, Func*& own) {
        const State s = save();
        Class* c = f->cls;
        if (!own) { own = make<Func>(); own->cls = c; own->is_method = true; own->t = func_type(basic[TY_VOID], nullptr, 0, false); own->name = c->name; own->synth = SY_DEFAULT; }
        p = f->init; sc = c->scope; pack_at = -1; no_gt = false;
        fn = own;
        accept(P_ASSIGN);
        Expr* v = kind() == P_LBC ? list() : assignment();
        Expr* r = convert(v, f->t);
        const bool fl = failed;
        restore(s);
        failed = failed || fl;
        return r;
    }

    // ---- overloads
    struct Conv {
        int      total;
        uint8_t* ranks;
        uint32_t n;
        Func*    f;
        Template* tm;
        bool     bad_const;
    };
    __device__ __noinline__ bool explicit_args(Template* t, Expr* e, TArg* got) {
        for (uint32_t i = 0; i < t->n; i++) got[i].k = TArg::UNKNOWN;
        if (!e || !e->has_targs) return true;
        uint32_t at = 0;
        for (uint32_t i = 0; i < t->n && at < e->ntargs; i++) {
            if (t->params[i].pack) { got[i].k = TArg::PACK; got[i].n = e->ntargs - at; got[i].pack = make<TArg>(got[i].n + 1); for (uint32_t j = 0; j < got[i].n; j++) got[i].pack[j] = e->targs[at++]; }
            else {
                if (e->targs[at].k != t->params[i].k) return false;
                got[i] = e->targs[at++];
            }
        }
        return at == e->ntargs;
    }
    __device__ __noinline__ bool deduce_param(Type* P, Expr* a, TArg* got, uint32_t nt) {
        if (!P->dep || P->k == TY_DEP) return true;
        (void)nt;
        if (a->k == E_LIST) {
            Type* q = is_ref(P) ? P->base : P;
            if (q->k == TY_SPEC && q->nargs == 1 && q->targs[0].k == TArg::TYPE && q->tm == list_template()) for (uint32_t i = 0; i < a->n; i++) if (!deduce_param(q->targs[0].t, a->list[i], got, nt)) return false;
            return true;
        }
        if (a->k == E_OVERLOADS) { Func* f = only_function(a); if (!f) return true; a = function_ex(f, a->tok); }
        Type* A = a->t;
        if (P->k == TY_RREF && P->base->k == TY_PARAM && !P->base->cv && !P->base->pack && a->vc == 1) { TArg v{}; v.k = TArg::TYPE; v.t = lref(A); return set_arg(got[P->base->n], v); }
        if (is_ref(P)) {
            P = P->base;
            if (P->k == TY_PARAM) return deduce(P, A, got, false);
            if (!P->dep) return true;
            if (P->k == TY_ARRAY && A->k == TY_ARRAY) { Type* q = P; while (q->k == TY_ARRAY) q = q->base; A = qual(A, q->cv); }   // const is added
            return deduce(P, A, got, false);
        }
        if (A->k == TY_ARRAY) A = ptr(A->base);
        else if (A->k == TY_FUNC) A = ptr(A);
        if (P->k == TY_PTR && A->k == TY_PTR && P->base->dep && P->base->k != TY_PARAM) { return deduce(P->base, A->base, got, false); }
        if (P->k == TY_PTR && A->k == TY_CLASS && A->cls->closure) return true;
        if (P->k == TY_PTR && A->k == TY_PTR && P->base->k == TY_PARAM) return deduce(P->base, A->base, got, false);
        return deduce(P->unq, A->unq, got, false);
    }
    // Does the type depend on a parameter that has no argument yet?
    __device__ __noinline__ static bool open_type(Type* t, TArg* got) {
        if (!t->dep) return false;
        if (t->k == TY_PARAM) return got[t->n].k == TArg::UNKNOWN || t->pack;
        if (t->k == TY_DEP) return false;
        if (t->k == TY_SPEC) { for (uint32_t i = 0; i < t->nargs; i++) if (t->targs[i].k == TArg::TYPE ? open_type(t->targs[i].t, got) : t->targs[i].k == TArg::PARAM && got[t->targs[i].n].k == TArg::UNKNOWN) return true; return false; }
        if (t->k == TY_FUNC) for (uint32_t i = 0; i < t->nargs; i++) if (open_type(t->args[i], got)) return true;
        return (t->k == TY_ARRAY && t->n <= -2 && got[-2 - t->n].k == TArg::UNKNOWN) || (t->base && open_type(t->base, got));
    }
    __device__ __noinline__ Func* deduce_call(Template* t, Expr* callee, Expr** args, uint32_t n) {
        Func* pat = t->pat;
        const State s = save();
        trial++;
        TArg* got = make<TArg>(t->n + 1);
        bool ok = explicit_args(t, callee, got);
        TArg* given = make<TArg>(t->n + 1);
        for (uint32_t i = 0; i < t->n; i++) given[i] = got[i];
        uint32_t at = 0;
        for (uint32_t i = 0; i < pat->nparams && ok && !bad(); i++) {
            Type* P = pat->params[i].t;
            if (pat->params[i].pack) {
                Type* q = P; while (q->k == TY_LREF || q->k == TY_RREF || q->k == TY_PTR) q = q->base;
                if (q->k == TY_PARAM && q->pack) {
                    TArg v{}; v.k = TArg::PACK; v.n = n > at ? n - at : 0; v.pack = make<TArg>(v.n + 1);
                    for (uint32_t j = 0; j < v.n && ok; j++) {
                        TArg one[1]; TArg* o = make<TArg>(t->n + 1); (void)one;
                        for (uint32_t m = 0; m < t->n; m++) o[m].k = TArg::UNKNOWN;
                        if (P->k == TY_RREF && P->base == q && args[at]->k != E_LIST && args[at]->vc == 1) { v.pack[j].k = TArg::TYPE; v.pack[j].t = lref(args[at]->t); }
                        else { ok = deduce_param(P, args[at], o, t->n); v.pack[j] = o[q->n]; ok = ok && v.pack[j].k == TArg::TYPE; }
                        at++;
                    }
                    if (got[q->n].k == TArg::UNKNOWN) got[q->n] = v;
                    else at = n;
                } else at = n;
                break;
            }
            if (at >= n) { if (!pat->params[i].def) ok = false; break; }
            if (!callee || !callee->has_targs || open_type(P, given)) ok = deduce_param(P, args[at], got, t->n);
            at++;
        }
        if (at < n && !pat->t->variadic) ok = false;
        TArg* a = ok && !bad() ? full_args(t, t->params, t->n, got, t->n, true) : nullptr;
        Func* f = a && !bad() ? function_instance(t, a) : nullptr;
        trial--;
        restore(s);
        return f;
    }
    // Ranks of the arguments, or false if the function cannot be called with them. `obj`: the object of a member function
    __device__ __noinline__ bool viable(Func* f, Expr* obj, Expr** args, uint32_t n, Conv& c) {
        if (n > f->t->nargs && !f->t->variadic) return false;
        for (uint32_t i = n; i < f->nparams; i++) if (!f->params[i].def) return false;
        c.f = f; c.n = n + 1;
        c.ranks = make<uint8_t>(n + 1);
        if (f->is_method && obj && f->kind != F_CTOR) {
            if ((obj->t->cv & CV_CONST) && !f->t->is_const_fn) return false;
            c.ranks[0] = !(obj->t->cv & CV_CONST) && f->t->is_const_fn ? 1 : 0;
        }
        for (uint32_t i = 0; i < n; i++) {
            const int r = i < f->t->nargs ? rank(args[i], f->params[i].t) : (int)C_ELLIPSIS;
            if (r >= C_NO) return false;
            c.ranks[i + 1] = (uint8_t)r;
        }
        return true;
    }
    // That a reference adds const matters only against another reference
    __device__ __noinline__ static int without_const(int rank, Expr* e, Type* to) {
        if (e->k == E_LIST || e->k == E_OVERLOADS) return rank;
        Type* t = to->base;
        return same(e->t, t) || (e->t->k == TY_CLASS && t->k == TY_CLASS) || (e->t->k == TY_ARRAY && t->k == TY_ARRAY) ? rank & ~1 : rank;
    }
    // Does this reference get a value, maybe one that a conversion makes?
    __device__ __noinline__ bool binds_value(Expr* e, Type* to) {
        if (e->vc != 1) return true;
        if (e->k == E_OVERLOADS || e->t->k == TY_FUNC) return false;
        Type* t = to->base;
        return !same(e->t, t) && !(e->t->k == TY_CLASS && t->k == TY_CLASS && derives(e->t->cls, t->cls)) && !(e->t->k == TY_ARRAY && t->k == TY_ARRAY);
    }
    // 1: a is better, -1: b is better, 0: neither
    __device__ __noinline__ int better(const Conv& a, const Conv& b, Expr** args) {
        int r = 0;
        for (uint32_t i = 0; i < a.n; i++) {
            int ra = a.ranks[i], rb = b.ranks[i];
            if (i && i - 1 < a.f->t->nargs && i - 1 < b.f->t->nargs) {
                Type *x = a.f->params[i - 1].t, *y = b.f->params[i - 1].t;
                if (is_ref(x) && !is_ref(y)) ra = without_const(ra, args[i - 1], x);
                if (is_ref(y) && !is_ref(x)) rb = without_const(rb, args[i - 1], y);
            }
            int d = ra < rb ? 1 : ra > rb ? -1 : 0;
            if (!d && i && i - 1 < a.f->t->nargs && i - 1 < b.f->t->nargs) {
                Type *x = a.f->params[i - 1].t, *y = b.f->params[i - 1].t;
                if (x->k == TY_RREF && y->k == TY_LREF && binds_value(args[i - 1], x)) d = 1;
                else if (x->k == TY_LREF && y->k == TY_RREF && binds_value(args[i - 1], y)) d = -1;
                else if (is_ref(x) && is_ref(y) && x->k != y->k && x->base->k == TY_FUNC && y->base->k == TY_FUNC) d = x->k == TY_LREF ? 1 : -1;
                else if (x->k == TY_PTR && y->k == TY_PTR && args[i - 1]->k != E_LIST && !is_zero(args[i - 1])) {   // less const, or a nearer class
                    Type *v = x->base, *z = y->base;
                    if (v->unq == z->unq) d = v->cv == z->cv ? 0 : !(v->cv & ~z->cv) ? 1 : !(z->cv & ~v->cv) ? -1 : 0;
                    else if (v->k == TY_VOID || z->k == TY_VOID) d = z->k == TY_VOID ? 1 : -1;
                    else if (v->k == TY_CLASS && z->k == TY_CLASS) d = derives(v->cls, z->cls) ? 1 : derives(z->cls, v->cls) ? -1 : 0;
                }
                if (!d && args[i - 1]->k == E_LIST) d = (listed(is_ref(x) ? x->base : x) != nullptr) - (listed(is_ref(y) ? y->base : y) != nullptr);
            }
            if (d) { if (r && r != d) return 0; r = d; }
        }
        if (r) return r;
        if (!a.f->tm != !b.f->tm) return a.f->tm ? -1 : 1;
        if (a.f->tm && b.f->tm && a.f->tm != b.f->tm) {
            const int x = more_special(a.f->tm, b.f->tm), y = more_special(b.f->tm, a.f->tm);
            if (x != y) return x ? 1 : -1;
            // the one without a pack
            const bool pa = a.f->tm->pat->nparams && a.f->tm->pat->params[a.f->tm->pat->nparams - 1].pack, pb = b.f->tm->pat->nparams && b.f->tm->pat->params[b.f->tm->pat->nparams - 1].pack;
            if (pa != pb) return pa ? -1 : 1;
        }
        return 0;
    }
    __device__ __noinline__ int more_special(Template* a, Template* b) {   // the parameters of b can be those of a
        TArg* got = make<TArg>(b->n + 1);
        for (uint32_t i = 0; i < b->n; i++) got[i].k = TArg::UNKNOWN;
        const uint32_t n = a->pat->nparams < b->pat->nparams ? a->pat->nparams : b->pat->nparams;
        for (uint32_t i = 0; i < n; i++) {
            Type *x = a->pat->params[i].t, *y = b->pat->params[i].t;
            if (is_ref(x)) x = x->base;
            if (is_ref(y)) y = y->base;
            if (y->dep ? !deduce(y, x, got, false) : x != y) return 0;
        }
        return 1;
    }
    struct Set { List<Conv> l; bool only_explicit; };
    __device__ __noinline__ void candidate(Set& s, Decl* d, Expr* callee, Expr* obj, Expr** args, uint32_t n, bool direct) {
        Func* f = nullptr;
        if (d->k == D_FUNC) { if (callee && callee->has_targs) return; f = d->fn; }
        else if (d->k == D_TEMPLATE && d->tm->k == 0) {
            if (d->tm->pat->is_explicit && !direct) return;
            f = deduce_call(d->tm, callee, args, n);
        }
        if (!f || (f->is_explicit && !direct)) return;
        for (uint32_t i = 0; i < s.l.n; i++) if (s.l.p[i].f == f) return;
        Conv c{};
        if (viable(f, obj, args, n, c)) push(s.l, c);
    }
    __device__ __noinline__ Func* best_of(Set& s, Expr** args, uint32_t tok, Name* name, bool quiet = false) {
        if (!s.l.n) return nullptr;
        uint32_t b = 0;
        for (uint32_t i = 1; i < s.l.n; i++) if (better(s.l.p[i], s.l.p[b], args) > 0) b = i;
        for (uint32_t i = 0; i < s.l.n; i++) if (i != b && better(s.l.p[b], s.l.p[i], args) <= 0) { if (!quiet) fail(tok, "this call is ambiguous:", name); return nullptr; }
        return s.l.p[b].f;
    }
    __device__ __noinline__ Func* pick_ctor(Class* c, Expr** args, uint32_t n, bool direct, Conv& got) {
        (void)got;
        complete(c);
        implicit_copies(c);
        Set s{};
        for (Decl* d = find(c->scope, intern("{}")); d; d = d->next) candidate(s, d, nullptr, nullptr, args, n, direct);
        return best_of(s, args, n ? args[0]->tok : p, c->name, !direct);
    }
    // e to the class t by a constructor or a conversion function
    __device__ __noinline__ bool converting(Expr* e, Type* t, bool direct, Expr** out) {
        Class* c = t->cls;
        complete(c);
        if (!c->complete) return false;
        const bool was = in_user;
        in_user = true;
        Conv got{};
        Func* f = c->ctors ? pick_ctor(c, &e, 1, direct, got) : nullptr;
        in_user = was;
        if (f) { if (out) *out = construct(f, &e, 1, e->tok); return true; }
        if (e->k != E_LIST && e->k != E_OVERLOADS && e->t->k == TY_CLASS) {
            f = conversion_function(e, t);
            if (f) { if (out) { Expr* r = call(f, e, nullptr, 0, e->tok); *out = r->vc ? copy_of(r, t) : r; } return true; }
        }
        return false;
    }
    // A conversion operator; one that is a template needs defaults for its parameters.
    __device__ __noinline__ Func* converts(Decl* d) {
        return d->k == D_FUNC ? d->fn : d->k == D_TEMPLATE && d->tm->k == 0 && !d->tm->pat->t->base->dep ? deduce_call(d->tm, nullptr, nullptr, 0) : nullptr;
    }
    __device__ __noinline__ Func* conversion_function(Expr* e, Type* to) {
        Class* c = e->t->cls;
        complete(c);
        Func* best = nullptr;
        int score = C_NO;
        const bool was = in_user;
        in_user = true;
        for (Decl* d = find_in_class(c, intern("operator ")); d; d = d->next) {
            Func* f = converts(d);
            if (!f || (f->is_explicit && !explicit_ok)) continue;
            if ((e->t->cv & CV_CONST) && !f->t->is_const_fn) continue;
            Expr v{};
            v.t = f->t->base; v.k = E_CALL;
            if (is_ref(v.t)) { v.vc = 1; v.t = v.t->base; }
            const int r = rank(&v, to);
            if (r < score) { score = r; best = f; }
        }
        in_user = was;
        if (!best && c->closure && !c->ncaps && to->k == TY_PTR && to->base->k == TY_FUNC) best = invoker(c, to->base);
        else if (!best && c->closure && !c->ncaps && to->k == TY_BOOL) return nullptr;
        return best;
    }
    bool explicit_ok;           // `if (x)` uses explicit operator bool
    __device__ __noinline__ Func* pick_function(Expr* e, Type* t) {
        for (Decl* d = e->d; d; d = d->next) {
            if (d->k == D_FUNC && !e->has_targs) { if (d->fn->auto_ret) need_body(d->fn); if (same_params(d->fn->t, t) && d->fn->t->base == t->base) return d->fn; }
            else if (d->k == D_TEMPLATE && d->tm->k == 0) {
                const State s = save();
                trial++;
                TArg* got = make<TArg>(d->tm->n + 1);
                TArg* a = explicit_args(d->tm, e, got) && deduce(d->tm->pat->t, t, got, true) ? full_args(d->tm, d->tm->params, d->tm->n, got, d->tm->n, true) : nullptr;
                Func* f = a && !bad() ? function_instance(d->tm, a) : nullptr;
                trial--;
                restore(s);
                if (f && same_params(f->t, t)) return f;
            }
        }
        return nullptr;
    }
    __device__ __noinline__ void associated(Set& s, Name* n, Type* t, Expr* callee, Expr** args, uint32_t na) {
        t = unref(t);
        while (t->k == TY_PTR || t->k == TY_ARRAY) t = t->base;
        Scope* h = t->k == TY_CLASS ? t->cls->scope->parent : t->k == TY_ENUM ? t->en->scope : nullptr;
        while (h && h->k != S_NS) h = h->parent;
        if (h) for (Decl* d = find_own(h, n); d; d = d->next) candidate(s, d, callee, nullptr, args, na, true);
        if (t->k == TY_CLASS) for (uint32_t i = 0; i < t->cls->ntargs; i++) if (t->cls->targs[i].k == TArg::TYPE && t->cls->targs[i].t->k == TY_CLASS) associated(s, n, t->cls->targs[i].t, callee, args, na);
    }

    // ---- calls
    // The arguments as the function wants them, with the default ones
    __device__ __noinline__ Expr** arguments(Func* f, Expr** args, uint32_t n, uint32_t tok, uint32_t& count) {
        const uint32_t np = f->t->nargs, total = n > np ? n : np;
        Expr** out = make<Expr*>(total + 1);
        for (uint32_t i = 0; i < total && !bad(); i++) {
            if (i < n) out[i] = i < np ? convert(args[i], f->params[i].t) : vararg(args[i]);
            else if (!f->params[i].def) fail(tok, "too few arguments for", f->name);
            else out[i] = default_argument(f, i);
        }
        count = total;
        return out;
    }
    __device__ __noinline__ Expr* default_argument(Func* f, uint32_t i) {
        const State s = save();
        Func* was = fn;
        p = f->params[i].def; sc = f->def_scope; pack_at = -1; no_gt = false;
        if (f->cls && !f->tm) sc = f->cls->scope;
        Expr* e = kind() == P_LBC ? list() : assignment();
        const bool fl = failed;
        restore(s);
        failed = failed || fl;
        fn = was;
        return convert(e, f->params[i].t);
    }
    __device__ __noinline__ Expr* vararg(Expr* e) {
        if (e->k == E_LIST) return wrong(e->tok, "a list cannot be an argument here");
        e = rv(e);
        if (e->t->k == TY_CLASS) { if (by_pointer(e->t)) return wrong(e->tok, "an object of this class cannot be an argument for '...'", e->t->cls->name); return e->vc ? copy_of(e, e->t->unq) : e; }
        if (is_void(e->t)) return wrong(e->tok, "a value is needed here, and this is void");
        if (e->k == E_NULL && e->t->k == TY_NULLPTR) return ex(E_NULL, ptr(basic[TY_VOID]), 0, e->tok);
        return cast(e, e->t->k == TY_FLOAT ? basic[TY_DOUBLE] : e->t->k == TY_ENUM && e->t->en->scoped ? e->t->en->under : is_arith(e->t) || e->t->k == TY_ENUM ? promoted(e->t) : e->t);
    }
    __device__ __noinline__ Expr* call(Func* f, Expr* obj, Expr** args, uint32_t n, uint32_t tok, bool named = false) {   // named: C::f
        if (bad()) return error(tok);
        if (f->is_deleted) return wrong(tok, "this function is deleted:", f->name);
        if (f->auto_ret) need_body(f);
        if (bad()) return error(tok);
        Expr* e = ex(E_CALL, f->t->base, 0, tok);
        e->fn = f;
        e->list = arguments(f, args, n, tok, e->n);
        if (f->is_method) {
            if (!obj) return wrong(tok, "this member function needs an object:", f->name);
            obj = materialize(obj);
            if (obj->t->cls != f->cls && derives(obj->t->cls, f->cls)) obj = to_base(obj, f->cls);
            e->a = address(obj);
            e->arrow = f->is_virtual && !named && !no_dispatch;
        } else if (obj && has_effects(obj)) return ex(E_COMMA, e->t, e->vc, tok, obj, object(e));
        if (e->t->k != TY_VOID && !is_ref(e->t)) e->t = e->t->k == TY_CLASS ? e->t : e->t->unq;
        if (e->t->k == TY_CLASS && e->t->cv) e->t = e->t->unq;
        if (e->t->k == TY_CLASS) { complete(e->t->cls); if (!e->t->cls->complete) return wrong(tok, "this needs the definition of", e->t->cls->name); }
        return object(e);
    }
    __device__ __noinline__ static bool has_effects(Expr* e) {
        switch (e->k) {
            case E_INT: case E_FLOAT: case E_STR: case E_NULL: case E_VAR: case E_FUNC: return false;
            case E_MEMBER: case E_DEREF: case E_ADDR: case E_DECAY: case E_CAST: return has_effects(e->a);
            default: return true;
        }
    }
    __device__ __noinline__ Expr* call_expr(Expr* f, Expr** args, uint32_t n, uint32_t tok) {
        if (bad()) return error(tok);
        if (f->k == E_OVERLOADS) {
            Set s{};
            Decl* first = f->d;
            for (Decl* d = f->d; d; d = d->next) {
                if (d->k == D_VAR) break;
                candidate(s, d, f, f->a, args, n, true);
                if (bad()) return error(tok);
            }
            // functions in the namespaces of the arguments
            if (f->flag) for (uint32_t i = 0; i < n; i++) if (args[i]->k != E_LIST && args[i]->k != E_OVERLOADS) associated(s, f->name, args[i]->t, f, args, n);
            Func* g = best_of(s, args, f->tok, f->name);
            if (bad()) return error(tok);
            if (!g) {
                // one candidate: say what is wrong with the arguments
                Func* one = first && first->k == D_FUNC && !first->next ? first->fn : nullptr;
                if (one && n > one->t->nargs) return wrong(args[one->t->nargs]->tok, "too many arguments for", f->name);
                if (one) { uint32_t c = 0; arguments(one, args, n, tok, c); if (bad()) return error(tok); if (one->is_method && f->a && (f->a->t->cv & CV_CONST)) return wrong(f->tok, "this function would change a const object:", f->name); }
                return wrong(f->tok, first ? "no function fits these arguments:" : "this function is not declared:", f->name);
            }
            Expr* obj = g->is_method ? f->a : f->a && f->arrow ? nullptr : f->a;
            if (g->is_method && !obj) obj = this_for(g->cls, tok);
            return call(g, obj, args, n, tok, f->post);
        }
        if (f->k == E_FUNC) return call(f->fn, nullptr, args, n, tok);
        if (f->t->k == TY_CLASS) {
            Expr* o = member_functions(f, intern("operator()"), tok);
            if (o) return call_expr(o, args, n, tok);
            // or a pointer to a function
            Func* c = nullptr;
            for (Decl* d = find_in_class(f->t->cls, intern("operator ")); d; d = d->next) if (d->k == D_FUNC && d->fn->t->base->k == TY_PTR && d->fn->t->base->base->k == TY_FUNC) c = d->fn;
            if (!c) return wrong(f->tok, "this object cannot be called");
            f = call(c, f, nullptr, 0, tok);
        }
        Type* t = f->t;
        if (t->k == TY_PTR && t->base->k == TY_FUNC) { f = rv(f); t = t->base; }
        else if (t->k == TY_FUNC) f = rv(f);
        else return wrong(f->tok, "this is not a function");
        Expr* e = ex(E_CALL, t->base, 0, tok, nullptr, f);
        const uint32_t total = n;
        if (n < t->nargs) return wrong(tok, "too few arguments");
        if (n > t->nargs && !t->variadic) return wrong(args[t->nargs]->tok, "too many arguments");
        e->list = make<Expr*>(total + 1); e->n = total;
        for (uint32_t i = 0; i < n && !bad(); i++) e->list[i] = i < t->nargs ? convert(args[i], t->args[i]) : vararg(args[i]);
        if (!is_ref(e->t)) e->t = e->t->unq;
        return object(e);
    }
    __device__ __noinline__ Expr* member_functions(Expr* obj, Name* n, uint32_t tok) {
        Decl* d = find_in_class(obj->t->cls, n);
        if (!d) return nullptr;
        Expr* e = ex(E_OVERLOADS, basic[TY_VOID], 0, tok, obj);
        e->d = d; e->name = n;
        return e;
    }
    __device__ __noinline__ Expr* member(Expr* obj, Name* n, uint32_t tok) {
        Class* c = obj->t->cls;
        if (!c->completing) complete(c);
        if (!c->complete && !c->completing) return wrong(tok, "this needs the definition of", c->name);
        Decl* d = c->completing ? find_while_open(c, n) : find_in_class(c, n);
        if (!d) return wrong(tok, "the class has no such member:", n);
        if (d->k == D_FIELD) return field_of(obj, d->field, tok);
        if (d->k == D_VAR) { Expr* v = var_ex(d->var, tok); return has_effects(obj) ? ex(E_COMMA, v->t, v->vc, tok, obj, v) : v; }
        if (d->k == D_CONST) return int_ex(d->val, d->t, tok);
        if (d->k == D_TYPE) return wrong(tok, "this is a type:", n);
        Expr* e = ex(E_OVERLOADS, basic[TY_VOID], 0, tok, obj);
        e->d = d; e->name = n;
        return e;
    }
    __device__ __noinline__ bool holds(Class* c, Class* in) { if (c == in) return true; for (uint32_t i = 0; i < c->nfields; i++) if ((c->fields[i]->is_base || c->fields[i]->anon) && holds(c->fields[i]->t->cls, in)) return true; return false; }
    __device__ __noinline__ Expr* field_of(Expr* obj, Field* f, uint32_t tok) {
        if (!obj->vc) obj = materialize(obj);
        while (obj->t->cls != f->cls) {
            Class* c = obj->t->cls;
            Field* way = nullptr;
            for (uint32_t i = 0; i < c->nfields && !way; i++) if ((c->fields[i]->is_base || c->fields[i]->anon) && holds(c->fields[i]->t->cls, f->cls)) way = c->fields[i];
            if (!way) return wrong(tok, "this member belongs to another class:", f->name);
            Expr* m = ex(E_MEMBER, qual(way->t, obj->t->cv), obj->vc, tok, obj);
            m->field = way;
            obj = m;
        }
        Expr* m = ex(E_MEMBER, is_ref(f->t) ? f->t : qual(f->t, f->is_mutable ? obj->t->cv & ~CV_CONST : obj->t->cv), obj->vc, tok, obj);
        m->field = f;
        return is_ref(f->t) ? object(m) : m;
    }

    // ---- names
    __device__ __noinline__ Expr* var_ex(Var* v, uint32_t tok) {
        if (v->fn && v->fn != fn && !v->is_static && fn) return captured(v, tok);
        if (v->t->k == TY_AUTO || bare_auto(v->t)) return wrong(tok, "this name is used in its own initial value:", v->name);
        Expr* e = ex(E_VAR, v->t, 1, tok);
        e->var = v;
        return object(e);
    }
    // The object that `this` means, as seen from inside of lambdas
    __device__ __noinline__ Expr* this_object(uint32_t tok) {
        Func* f = fn;
        if (!f) return nullptr;
        if (f->cls && f->cls->closure) {
            Class* c = f->cls;
            if (!c->cap_this) {
                if (!c->cap_default || c->captures_done) return nullptr;
                Func* in = fn;
                fn = c->in_fn;
                Expr* outer = this_object(tok);
                fn = in;
                if (!outer) return nullptr;
                c->cap_this = add_field(c, nullptr, ptr(outer->t), tok);
                capture_values(c, address(outer));
            }
            Expr* m = ex(E_MEMBER, c->cap_this->t, 1, tok, closure_object(tok));
            m->field = c->cap_this;
            return ex(E_DEREF, m->t->base, 1, tok, m);
        }
        if (!f->is_method) return nullptr;
        Expr* e = ex(E_VAR, ptr(qual(f->cls->t, f->t->is_const_fn ? CV_CONST : 0)), 0, tok);
        e->var = this_var(f);
        return ex(E_DEREF, e->t->base, 1, tok, e);
    }
    __device__ __noinline__ Var* this_var(Func* f) {
        if (!f->this_var) { f->this_var = new_var(intern("this"), ptr(f->cls->t), f->tok); f->this_var->fn = f; f->this_var->is_param = true; }
        return f->this_var;
    }
    __device__ __noinline__ Expr* closure_object(uint32_t tok) {
        Expr* e = ex(E_VAR, ptr(qual(fn->cls->t, fn->is_mutable_lambda ? 0 : CV_CONST)), 0, tok);
        e->var = this_var(fn);
        return ex(E_DEREF, e->t->base, 1, tok, e);
    }
    __device__ __noinline__ Expr* this_for(Class* c, uint32_t tok) {   // the implicit this-> of a member of c
        Expr* o = this_object(tok);
        return o && (o->t->cls == c || derives(o->t->cls, c) || holds(o->t->cls, c)) ? o : nullptr;
    }
    __device__ __noinline__ void capture_values(Class* c, Expr* init) {
        Expr** l = make<Expr*>(c->ncaps + 1);
        Var** v = make<Var*>(c->ncaps + 1);
        for (uint32_t i = 0; i < c->ncaps; i++) { l[i] = c->cap_init[i]; v[i] = c->caps[i]; }
        l[c->ncaps] = init; c->ncaps++;
        c->cap_init = l; c->caps = v;
    }
    __device__ __noinline__ Expr* captured(Var* v, uint32_t tok) {
        if (unevaluated) { Expr* e = ex(E_VAR, unref(v->t), 1, tok); e->var = v; return e; }   // decltype(x) uses no x
        Class* c = fn->cls;
        if (!c || !c->closure) {
            int64_t x;
            if (constant_var(v, x) && !is_ref(v->t)) return int_ex(x, v->t->unq, tok);
            return wrong(tok, "this variable belongs to another function:", v->name);
        }
        uint32_t i = 0;
        while (i < c->ncaps && c->caps[i] != v) i++;
        if (i == c->ncaps) {
            int64_t x;
            if (v->is_constexpr || (v->t->cv & CV_CONST)) if (!is_ref(v->t) && is_scalar(v->t) && !is_float(v->t) && constant_var(v, x)) return int_ex(x, v->t->unq, tok);
            if (!c->cap_default || c->captures_done) return wrong(tok, "the lambda does not capture this variable:", v->name);
            capture(c, v, c->cap_default == '&', tok);
            if (bad()) return error(tok);
        }
        Expr* m = ex(E_MEMBER, c->fields[i]->t, 1, tok, closure_object(tok));
        m->field = c->fields[i];
        if (!is_ref(m->t) && !fn->is_mutable_lambda) m->t = qual(m->t, CV_CONST);
        return object(m);
    }
    __device__ __noinline__ void capture(Class* c, Var* v, bool by_ref, uint32_t tok) {
        Func* in = fn;
        fn = c->in_fn;   // from the function around, which may be a lambda, too
        Expr* e = var_ex(v, tok);
        Type* t = by_ref ? lref(e->t) : e->t->unq;
        if (!by_ref && e->t->k == TY_CLASS) t = e->t;
        Expr* init = by_ref ? ex(E_BOUND, t, 0, tok, e) : e->t->k == TY_ARRAY ? ex(E_COPY, t, 0, tok, e) : convert(e, t);
        fn = in;
        if (bad()) return;
        Field* f = add_field(c, nullptr, t, tok);
        (void)f;
        capture_values(c, init);
        c->caps[c->ncaps - 1] = v;
    }

    // The object for a member of c. `B::m` goes through the base B, where m may come from a class that is there more than once
    __device__ __noinline__ Expr* this_through(QName& q, Class* c, uint32_t tok) {
        Class* in = q.qualified && q.in && q.in->k == S_CLASS ? q.in->cls : nullptr;
        if (in && in != c) if (Expr* o = this_for(in, tok)) return o->t->cls == in || !derives(o->t->cls, in) ? o : to_base(o, in);
        return this_for(c, tok);
    }
    __device__ __noinline__ Expr* name_expr() {
        QName q{};
        const uint32_t tok = p;
        if (!qualified_name(q)) return error(tok);
        if (q.kind == F_DTOR) return wrong(tok, "expected an expression");
        Decl* d = resolve(q);
        const bool adl = !q.qualified && kind() == P_LPAR;
        if (d && d->k == D_VARPACK) { if (pack_at < 0 || (uint32_t)pack_at >= d->pack->n) return wrong(tok, "a pack needs '...' here:", q.name); return var_ex(d->vars[pack_at], tok); }
        if (d && d->k == D_PACK) { const TArg a = pack_element(d); if (a.k != TArg::VALUE) return wrong(tok, "this is a type:", q.name); return int_ex(a.v, a.t, tok); }
        if (!d) {
            if (q.name->len > 2 && q.name->s[0] == '_' && q.name->s[1] == '_') { Expr* b = builtin(q.name, tok); if (b) return b; }
            if (adl) { Expr* e = ex(E_OVERLOADS, basic[TY_VOID], 0, tok); e->name = q.name; e->flag = true; e->has_targs = q.has_targs; e->targs = q.targs; e->ntargs = q.ntargs; return e; }
            return wrong(q.tok, "this name is not declared:", q.name);
        }
        if (d->k == D_CONST) { if (d->t == t_dep) return wrong(tok, "this depends on a template parameter"); return int_ex(d->val, d->t, tok); }
        if (d->k == D_VAR) return var_ex(d->var, tok);
        if (d->k == D_FIELD) {
            Expr* o = this_through(q, d->field->cls, tok);
            if (!o) { if (unevaluated) { Type* t = d->field->t; return ex(E_DEREF, unref(t), 1, tok, ex(E_NULL, ptr(unref(t)), 0, tok)); } return wrong(tok, "this member needs an object:", q.name); }
            return field_of(o, d->field, tok);
        }
        if (d->k == D_TEMPLATE && d->tm->k == 3) {   // a variable template
            if (!q.has_targs) return wrong(tok, "this template needs its arguments:", q.name);
            Var* v = variable_instance(d->tm, q.targs, q.ntargs);
            return v ? var_ex(v, tok) : error(tok);
        }
        if (d->k == D_FUNC || (d->k == D_TEMPLATE && d->tm->k == 0)) {
            Expr* e = ex(E_OVERLOADS, basic[TY_VOID], 0, tok);
            e->d = d; e->name = q.name; e->has_targs = q.has_targs; e->targs = q.targs; e->ntargs = q.ntargs; e->flag = adl; e->post = q.qualified;
            Class* c = d->scope->k == S_CLASS ? d->scope->cls : nullptr;
            if (c) { e->a = this_through(q, c, tok); e->arrow = true; e->flag = false; }
            if (kind() != P_LPAR && !e->d->next && d->k == D_FUNC) { if (d->fn->auto_ret) need_body(d->fn); Expr* f = function_ex(d->fn, tok); return d->fn->is_method ? e : f; }
            return e;
        }
        return wrong(tok, d->k == D_NS ? "this is a namespace:" : "this is a type:", q.name);
    }
    __device__ __noinline__ Var* variable_instance(Template* t, TArg* args, uint32_t n) {
        TArg* a = full_args(t, t->params, t->n, args, n, false);
        if (bad()) return nullptr;
        for (Template::Inst* i = t->inst; i; i = i->next) if (same_args(i->args, i->n, a, t->n)) return i->var;
        const State s = save();
        Scope* names = bind(t->params, t->n, a, t->scope, t);
        go_to(t->tok, names);
        fn = nullptr;
        Specs sp{};
        specifiers(sp);
        Declr d{};
        if (sp.t) declarator(d, sp.t);
        Var* v = nullptr;
        if (!bad()) {
            v = new_var(t->name, sp.is_constexpr ? qual(d.t, CV_CONST) : d.t, d.q.tok);
            v->is_constexpr = sp.is_constexpr; v->is_inline = true; v->defined = true; v->scope = names; v->cls = t->cls;
            names->targs = a; names->ntargs = t->n;
            push(globals, v);
            Template::Inst* in = make<Template::Inst>();
            in->args = a; in->n = t->n; in->var = v; in->next = t->inst; t->inst = in;
            initial_value(v);
        }
        restore(s);
        return bad() ? nullptr : v;
    }

    // ---- operators
    __device__ static bool overloadable(Expr* e) { return e->k != E_LIST && e->k != E_OVERLOADS && e->k != E_ERROR && (e->t->k == TY_CLASS || e->t->k == TY_ENUM); }
    __device__ __noinline__ Expr* user_op(uint8_t op, Expr* a, Expr* b, uint32_t tok, bool post = false) {
        if (!overloadable(a) && !(b && overloadable(b))) return nullptr;
        Name* n = op_name(op);
        Set s{};
        Expr* args[2] = { a, b ? b : post ? int_ex(0, basic[TY_INT], tok) : nullptr };
        const uint32_t na = args[1] ? 2 : 1;
        if (a->k != E_LIST && a->k != E_OVERLOADS && a->t->k == TY_CLASS) for (Decl* d = find_in_class(a->t->cls, n); d; d = d->next) candidate(s, d, nullptr, a, args + 1, na - 1, true);
        const uint32_t members = s.l.n;
        Set o{};
        if (op != P_ASSIGN && op != P_LBR && op != P_LPAR && op != P_ARROW) {
            for (Decl* d = lookup(n); d; d = d->next) if (d->scope->k != S_CLASS) candidate(o, d, nullptr, nullptr, args, na, true);
            for (uint32_t i = 0; i < na; i++) if (overloadable(args[i])) associated(o, n, args[i]->t, nullptr, args, na);
        }
        Func* m = members ? best_of(s, args + 1, tok, n) : nullptr;
        Func* f = o.l.n ? best_of(o, args, tok, n) : nullptr;
        if (bad()) return error(tok);
        if (m && f) {   // a member against a function
            uint32_t mi = 0; while (s.l.p[mi].f != m) mi++;
            uint32_t fi = 0; while (o.l.p[fi].f != f) fi++;
            int r = 0;
            for (uint32_t i = 0; i < na; i++) { const int d = (int)o.l.p[fi].ranks[i + 1] - (int)s.l.p[mi].ranks[i]; if (d) r = d > 0 ? 1 : -1; }
            if (r >= 0) f = nullptr; else m = nullptr;
        }
        if (m) return call(m, a, args + 1, na - 1, tok);
        if (f) return call(f, nullptr, args, na, tok);
        return nullptr;
    }
    __device__ __noinline__ Expr* boolean(Expr* e) {   // for if, !, && and so on
        const bool was = explicit_ok;
        explicit_ok = true;
        if (e->k != E_LIST && e->k != E_OVERLOADS && !bad() && (e->t->k == TY_CLASS || !(e->t->k == TY_BOOL)))
            e = e->t->k == TY_ENUM && e->t->en->scoped ? wrong(e->tok, "this is not a condition") : convert(e, basic[TY_BOOL]);
        else e = rv(e);
        explicit_ok = was;
        return e;
    }
    __device__ __noinline__ Expr* scalar(Expr* e) {   // an object that has one conversion to a number or pointer
        if (e->k == E_LIST) return wrong(e->tok, "a list cannot be used here");
        if (e->k == E_OVERLOADS || e->t->k != TY_CLASS) return rv(e);
        Func* f = nullptr;
        for (Decl* d = find_in_class(e->t->cls, intern("operator ")); d; d = d->next) {
            Func* g = converts(d);
            if (!g || g->is_explicit || !is_scalar(g->t->base)) continue;
            if (f) return wrong(e->tok, "it is not clear which conversion this needs");
            f = g;
        }
        if (!f && e->t->cls->closure && !e->t->cls->ncaps) {   // +[] {}
            Decl* d = find(e->t->cls->scope, op_name(P_LPAR));
            if (d && d->k == D_FUNC) return convert(e, ptr(func_type(d->fn->t->base, d->fn->t->args, d->fn->t->nargs, d->fn->t->variadic)));
        }
        return f ? rv(call(f, e, nullptr, 0, e->tok)) : e;
    }
    __device__ __noinline__ Expr* composite(Expr*& a, Expr*& b, uint32_t tok) {   // two pointers get one type
        (void)tok;
        if (is_zero(a) && b->t->k == TY_PTR) { a = ex(E_NULL, b->t, 0, a->tok); return a; }
        if (is_zero(b) && a->t->k == TY_PTR) { b = ex(E_NULL, a->t, 0, b->tok); return a; }
        if (a->t->k == TY_NULLPTR && b->t->k == TY_NULLPTR) return a;
        if (a->t->k != TY_PTR || b->t->k != TY_PTR) return nullptr;
        if (a->t == b->t) return a;
        if (rank(a, b->t) != C_NO) { a = convert(a, b->t); return a; }
        if (rank(b, a->t) != C_NO) { b = convert(b, a->t); return a; }
        Type* both = ptr(qual(a->t->base, b->t->base->cv));   // T* and const T* volatile
        if (rank(a, both) != C_NO && rank(b, both) != C_NO) { a = convert(a, both); b = convert(b, both); return a; }
        return nullptr;
    }
    __device__ __noinline__ Expr* binary(uint8_t op, Expr* a, Expr* b, uint32_t tok) {
        if (bad()) return error(tok);
        if (Expr* u = user_op(op, a, b, tok)) return u;
        if (op == P_LAND || op == P_LOR) { a = boolean(a); b = boolean(b); Expr* e = ex(E_BIN, basic[TY_BOOL], 0, tok, a, b); e->op = op; return e; }
        a = scalar(a); b = scalar(b);
        if (bad()) return error(tok);
        Type* t = nullptr;
        const bool num = (is_arith(a->t) || is_plain_enum(a->t)) && (is_arith(b->t) || is_plain_enum(b->t));
        const bool whole = num && !is_float(a->t) && !is_float(b->t);
        switch (op) {
            case P_PLUS: case P_MINUS:
                if (a->t->k == TY_PTR && whole_type(b->t)) { if (!object_pointer(a, tok)) return error(tok); t = a->t; b = cast(b, promoted(b->t)); break; }
                if (op == P_PLUS && b->t->k == TY_PTR && whole_type(a->t)) { if (!object_pointer(b, tok)) return error(tok); t = b->t; a = cast(a, promoted(a->t)); break; }
                if (op == P_MINUS && a->t->k == TY_PTR && b->t->k == TY_PTR && a->t->base->unq == b->t->base->unq) { if (!object_pointer(a, tok)) return error(tok); t = basic[TY_LONG]; break; }
                if (num) { t = common(a->t, b->t); a = cast(a, t); b = cast(b, t); }
                break;
            case P_STAR: case P_SLASH: if (num) { t = common(a->t, b->t); a = cast(a, t); b = cast(b, t); } break;
            case P_PCT: case P_AND: case P_OR: case P_XOR: if (whole) { t = common(a->t, b->t); a = cast(a, t); b = cast(b, t); } break;
            case P_SHL: case P_SHR: if (whole) { t = promoted(a->t); a = cast(a, t); b = cast(b, promoted(b->t)); } break;
            default:   // comparisons
                if (num) { Type* c = common(a->t, b->t); a = cast(a, c); b = cast(b, c); t = basic[TY_BOOL]; }
                else if (a->t->k == TY_ENUM && a->t == b->t) t = basic[TY_BOOL];
                else if (composite(a, b, tok)) t = basic[TY_BOOL];
                break;
        }
        if (bad()) return error(tok);
        if (!t) return wrong(tok, "this operator does not know these operands");
        Expr* e = ex(E_BIN, t, 0, tok, a, b);
        e->op = op;
        return e;
    }
    __device__ static bool whole_type(Type* t) { return is_int(t) || is_plain_enum(t); }
    __device__ __noinline__ bool object_pointer(Expr* e, uint32_t tok) {
        Type* t = e->t->base;
        if (t->k == TY_FUNC || (t->k == TY_VOID && !in_c_header())) { fail(tok, "this pointer does not know the size of what it points to"); return false; }
        if (t->k == TY_CLASS) { complete(t->cls); if (!t->cls->complete) { fail(tok, "this needs the definition of", t->cls->name); return false; } }
        return true;
    }
    __device__ __noinline__ bool changeable(Expr* e, uint32_t tok) {
        if (bad()) return false;
        if (e->vc != 1) { fail(tok, "this cannot be changed: it is only a value"); return false; }
        if (e->t->cv & CV_CONST) { fail(tok, "this is const and cannot be changed", e->k == E_VAR ? e->var->name : e->k == E_MEMBER ? e->field->name : nullptr); return false; }
        if (e->t->k == TY_ARRAY || e->t->k == TY_FUNC) { fail(tok, "an array cannot be assigned to"); return false; }
        return true;
    }
    __device__ static uint8_t plain_op(uint8_t op) {
        switch (op) {
            case P_PLUSEQ: return P_PLUS; case P_MINUSEQ: return P_MINUS; case P_STAREQ: return P_STAR; case P_SLASHEQ: return P_SLASH; case P_PCTEQ: return P_PCT;
            case P_XOREQ: return P_XOR; case P_ANDEQ: return P_AND; case P_OREQ: return P_OR; case P_SHLEQ: return P_SHL; default: return P_SHR;
        }
    }
    __device__ __noinline__ Expr* assign(uint8_t op, Expr* a, Expr* b, uint32_t tok) {
        if (bad()) return error(tok);
        if (a->k == E_LIST || a->k == E_OVERLOADS) return wrong(tok, "this cannot be assigned to");
        if (op == P_ASSIGN && a->t->k == TY_CLASS && b->k == E_LIST) {
            if (!find(a->t->cls->scope, op_name(P_ASSIGN)) || !user_assign_fits(a, b)) b = convert(b, a->t->unq);
            if (bad()) return error(tok);
        }
        // the operator= of a base is hidden, for each class has its own
        if (op != P_ASSIGN || (a->t->k == TY_CLASS && find(a->t->cls->scope, op_name(P_ASSIGN)))) if (Expr* u = user_op(op, a, b, tok)) return u;
        if (a->t->k == TY_CLASS) {
            if (op != P_ASSIGN) return wrong(tok, "this operator does not know these operands");
            if (a->t->cv & CV_CONST) return wrong(tok, "this is const and cannot be changed");
            b = b->k != E_LIST && b->k != E_OVERLOADS && b->t->k == TY_CLASS && b->t->cls == a->t->cls ? b : convert(b, a->t->unq);
            if (bad()) return error(tok);
            if (!trivial_assign(a->t)) {   // member by member
                Func* f = implicit_assign(a->t->cls, b->vc != 1);
                return f ? call(f, a, &b, 1, tok) : error(tok);
            }
            for (uint32_t i = 0; i < a->t->cls->nfields; i++) if (is_ref(a->t->cls->fields[i]->t) || a->t->cls->fields[i]->t->cv & CV_CONST) return wrong(tok, "this class cannot be assigned:", a->t->cls->name);
            if (!a->vc) a = materialize(a);
            Expr* e = ex(E_ASSIGN, a->t, 1, tok, a, b);
            e->op = P_ASSIGN;
            return e;
        }
        if (!changeable(a, tok)) return error(tok);
        Expr* e = ex(E_ASSIGN, a->t, 1, tok, a);
        e->op = op;
        if (op == P_ASSIGN) { if (b->k == E_LIST) b = from_list(b, a->t->unq); e->b = convert(b, a->t->unq); return e; }
        // the operation has the type of `a op b`
        Expr* v = make<Expr>(); *v = *a; v->vc = 0; v->t = a->t->unq;
        Expr* r = binary(plain_op(op), v, b, tok);
        if (bad()) return error(tok);
        if (r->k != E_BIN) return wrong(tok, "this operator does not know these operands");
        if (a->t->k == TY_PTR ? r->t->k != TY_PTR : r->t->k == TY_PTR) return wrong(tok, "this operator does not know these operands");
        if (a->t->k == TY_ENUM) return wrong(tok, "a number is not a value of the enum");
        e->t2 = r->t; e->b = r->b;
        return e;
    }
    __device__ __noinline__ bool user_assign_fits(Expr* a, Expr* b) {
        for (Decl* d = find(a->t->cls->scope, op_name(P_ASSIGN)); d; d = d->next) if (d->k == D_FUNC && d->fn->t->nargs == 1 && rank(b, d->fn->t->args[0]) < C_USER) return true;
        return false;
    }
    __device__ __noinline__ Expr* unary(uint8_t op, Expr* a, uint32_t tok) {
        if (bad()) return error(tok);
        if (op == P_AND) {
            if (a->k == E_OVERLOADS) {
                if (a->a && !a->arrow) return wrong(tok, "gpucc does not know pointers to members");
                Func* f = only_function(a);
                if (f && f->is_method) return wrong(tok, "gpucc does not know pointers to members");
                if (f) return ex(E_ADDR, ptr(f->t), 0, tok, function_ex(f, tok));
                return a;   // decided by the target
            }
            if (Expr* u = user_op(op, a, nullptr, tok)) return u;
            if (a->k == E_LIST || !a->vc) return wrong(tok, "a value has no address");
            if (a->k == E_MEMBER && a->field->is_bits) return wrong(tok, "a bit field has no address");
            if (a->k == E_FUNC && a->fn->is_method) return wrong(tok, "gpucc does not know pointers to members");
            return address(a);
        }
        if (Expr* u = user_op(op, a, nullptr, tok)) return u;
        if (op == P_NOT) { a = boolean(a); Expr* e = ex(E_UN, basic[TY_BOOL], 0, tok, a); e->op = op; return e; }
        a = scalar(a);
        if (bad()) return error(tok);
        if (op == P_STAR) {
            if (a->t->k != TY_PTR || is_void(a->t->base)) return wrong(tok, "this is not a pointer to an object");
            if (a->k == E_ADDR) return a->a;
            return ex(E_DEREF, a->t->base, 1, tok, a);
        }
        if (op == P_PLUS && a->t->k == TY_PTR) return a;
        if (!(is_arith(a->t) || is_plain_enum(a->t)) || (op == P_TILDE && is_float(a->t))) return wrong(tok, "this operator does not know this operand");
        a = cast(a, promoted(a->t));
        if (op == P_PLUS) return a;
        if (a->k == E_INT && size_of(a->t) <= 8) return int_ex(wrap(op == P_MINUS ? (int64_t)(0 - (uint64_t)a->v) : ~a->v, a->t), a->t, tok);
        Expr* e = ex(E_UN, a->t, 0, tok, a);
        e->op = op;
        return e;
    }
    __device__ __noinline__ Expr* step(uint8_t op, Expr* a, bool post, uint32_t tok) {
        if (bad()) return error(tok);
        if (Expr* u = user_op(op, a, nullptr, tok, post)) return u;
        if (a->k == E_LIST || a->k == E_OVERLOADS || !changeable(a, tok)) return bad() ? error(tok) : wrong(tok, "this cannot be changed");
        if (!is_arith(a->t) && a->t->k != TY_PTR) return wrong(tok, "this operator does not know this operand");
        if (a->t->k == TY_BOOL) return wrong(tok, "a bool cannot be counted up");
        if (a->t->k == TY_PTR && !object_pointer(a, tok)) return error(tok);
        Expr* e = ex(E_INCDEC, post ? a->t->unq : a->t, post ? 0 : 1, tok, a);
        e->op = op; e->post = post;
        return e;
    }
    __device__ __noinline__ Expr* index(Expr* a, Expr* i, uint32_t tok) {
        if (bad()) return error(tok);
        if (Expr* u = user_op(P_LBR, a, i, tok)) return u;
        if (a->k != E_LIST && a->k != E_OVERLOADS && a->t->k == TY_ARRAY) {   // keeps the array, for constant expressions
            i = scalar(i);
            if (bad()) return error(tok);
            if (!whole_type(i->t)) return wrong(tok, "an index is a whole number");
            Expr* q = rv(a);
            Expr* s = ex(E_BIN, q->t, 0, tok, q, cast(i, promoted(i->t)));
            s->op = P_PLUS;
            return ex(E_DEREF, a->t->base, a->vc == 2 || (!a->vc && a->k != E_STR) ? 2 : 1, tok, s);
        }
        Expr* s = binary(P_PLUS, a, i, tok);
        if (bad()) return error(tok);
        if (s->t->k != TY_PTR) return wrong(tok, "this is not an array");
        return ex(E_DEREF, s->t->base, 1, tok, s);
    }
    __device__ __noinline__ Expr* choose(Expr* c, Expr* a, Expr* b, uint32_t tok) {
        if (bad()) return error(tok);
        c = boolean(c);
        if (a->k == E_THROW || b->k == E_THROW) { Expr* v = a->k == E_THROW ? b : a; return ex(E_COND, v->t, v->vc, tok, c, a, b); }
        if (a->k == E_LIST || b->k == E_LIST) return wrong(tok, "a list cannot be used here");
        if (a->k == E_OVERLOADS) a = rv(a);
        if (b->k == E_OVERLOADS) b = rv(b);
        if (bad()) return error(tok);
        if (a->vc == b->vc && a->vc && a->t == b->t) return ex(E_COND, a->t, a->vc, tok, c, a, b);
        if (is_void(a->t) && is_void(b->t)) return ex(E_COND, a->t, 0, tok, c, a, b);
        if (a->t->k == TY_CLASS || b->t->k == TY_CLASS) {
            if (a->vc == 1 && b->vc == 1 && same(a->t, b->t)) { Type* t = qual(a->t, b->t->cv); return ex(E_COND, t, 1, tok, c, a, b); }
            Type* t = a->t->k == TY_CLASS && b->t->k == TY_CLASS && same(a->t, b->t) ? a->t->unq : nullptr;
            if (!t && a->t->k == TY_CLASS && rank(b, a->t->unq) != C_NO) t = a->t->unq;
            if (!t && b->t->k == TY_CLASS && rank(a, b->t->unq) != C_NO) t = b->t->unq;
            if (!t) { a = scalar(a); b = scalar(b); if (bad() || a->t->k == TY_CLASS || b->t->k == TY_CLASS) return bad() ? error(tok) : wrong(tok, "the two values have different types"); }
            else return ex(E_COND, t, 0, tok, c, convert(a, t), convert(b, t));
        }
        a = rv(a); b = rv(b);
        if (a->t == b->t) return ex(E_COND, a->t, 0, tok, c, a, b);
        if ((is_arith(a->t) || is_plain_enum(a->t)) && (is_arith(b->t) || is_plain_enum(b->t))) { Type* t = common(a->t, b->t); return ex(E_COND, t, 0, tok, c, cast(a, t), cast(b, t)); }
        if (composite(a, b, tok)) return ex(E_COND, a->t, 0, tok, c, a, b);
        return bad() ? error(tok) : wrong(tok, "the two values have different types");
    }

    // ---- casts
    __device__ __noinline__ Expr* explicit_cast(uint8_t how, Expr* e, Type* t, uint32_t tok) {
        if (bad()) return error(tok);
        if (is_void(t)) { return ex(E_CAST, t->unq, 0, tok, e->k == E_OVERLOADS ? int_ex(0, basic[TY_INT], tok) : e); }
        if (is_ref(t)) {
            Type* b = t->base;
            if (e->k == E_LIST || e->k == E_OVERLOADS) return object(convert(e, t));
            if (how != K_REINTERPRET_CAST) {
                if (how == K_STATIC_CAST || how == P_LPAR) {
                    if (e->vc && same(e->t, b)) { if (how == K_STATIC_CAST && (e->t->cv & ~b->cv)) return wrong(tok, "static_cast cannot remove const"); Expr* r = ex(E_DEREF, b, t->k == TY_LREF ? 1 : 2, tok, ex(E_BOUND, t, 0, tok, e)); return r; }
                    if (rank(e, t) != C_NO) return object(convert(e, t));
                    if (e->vc && e->t->k == TY_CLASS && b->k == TY_CLASS && derives(b->cls, e->t->cls)) return ex(E_DEREF, b, 1, tok, explicit_cast(K_STATIC_CAST, address(e), ptr(b), tok));
                }
                if (how == K_CONST_CAST && !same(e->t, b)) return wrong(tok, "const_cast changes only const");
                if (how == K_STATIC_CAST) return no_conversion(e, t);
            }
            if (!e->vc) return wrong(tok, "a value has no address");
            return ex(E_DEREF, b, t->k == TY_LREF ? 1 : 2, tok, ex(E_CAST, ptr(b), 0, tok, address(e)));
        }
        if (t->k == TY_CLASS) { if (e->k == E_LIST) return from_list(e, t->unq); return make_object(t, &e, 1, tok); }
        t = t->unq;
        if (e->k == E_LIST) return from_list(e, t);
        if (e->k == E_OVERLOADS) {
            if (t->k == TY_PTR && t->base->k == TY_FUNC) return convert(e, t);
            e = rv(e);
            if (bad()) return error(tok);
        }
        if (e->t->k == TY_CLASS) { const bool was = explicit_ok; explicit_ok = true; Expr* r = convert(e, t); explicit_ok = was; return r; }
        e = rv(e);
        if (bad()) return error(tok);
        Type* f = e->t;
        if (f == t) { Expr* r = make<Expr>(); *r = *e; r->paren = true; return r; }
        const bool fn_num = is_arith(f) || f->k == TY_ENUM, tn = is_arith(t) || t->k == TY_ENUM;
        if (how != K_REINTERPRET_CAST && how != K_CONST_CAST) {
            if (fn_num && tn) return cast(e, t);
            if (t->k == TY_PTR && f->k == TY_PTR && f->base->k == TY_CLASS && t->base->k == TY_CLASS && f->base->cls != t->base->cls) {
                if (derives(f->base->cls, t->base->cls)) return base_pointer(e, t);
                if (derives(t->base->cls, f->base->cls)) { uint32_t off = 0; base_path(t->base->cls, f->base->cls, off); Expr* c = ex(E_CAST, ptr(basic[TY_CHAR]), 0, tok, e); Expr* m = ex(E_BIN, c->t, 0, tok, c, int_ex(-(int64_t)off, basic[TY_LONG], tok)); m->op = P_PLUS; return shifted(e, ex(E_CAST, t, 0, tok, m), -(int64_t)off); }
            }
            if (rank(e, t) != C_NO) return convert(e, t);
            if (t->k == TY_BOOL && f->k == TY_PTR) return cast(e, t);
            if (how == K_STATIC_CAST) { if (t->k == TY_PTR && f->k == TY_PTR && f->base->k == TY_VOID && !(f->base->cv & ~t->base->cv)) return cast(e, t); return no_conversion(e, t); }
        }
        if (how == K_CONST_CAST && !(t->k == TY_PTR && f->k == TY_PTR && t->base->unq == f->base->unq)) return wrong(tok, "const_cast changes only const");
        if (t->k == TY_PTR && f->k == TY_PTR) return cast(e, t);
        if (t->k == TY_PTR && (is_int(f) || f->k == TY_ENUM)) { if (is_zero(e) && how != K_REINTERPRET_CAST) return ex(E_NULL, t, 0, tok); Expr* c = ex(E_CAST, t, 0, tok, cast(e, basic[is_unsigned(f) ? TY_ULONG : TY_LONG])); return c; }
        if (f->k == TY_PTR && is_int(t)) { if (size_of(t) < 8) return wrong(tok, "this type is too small for a pointer"); return cast(e, t); }
        if (f->k == TY_NULLPTR && is_int(t)) return int_ex(0, t, tok);
        if (how == K_REINTERPRET_CAST && fn_num && tn && f == t) return e;
        return wrong(tok, "this cast is not possible");
    }

    // ---- parsing
    __device__ __noinline__ Expr* expression() {
        Expr* e = assignment();
        while (kind() == P_COMMA && !bad()) {
            const uint32_t tok = p;
            p++;
            Expr* b = assignment();
            if (bad()) return error(tok);
            if (Expr* u = user_op(P_COMMA, e, b, tok)) { e = u; continue; }
            if (b->k == E_OVERLOADS) b = rv(b);
            e = ex(E_COMMA, b->t, b->vc, tok, e, b);
        }
        return e;
    }
    __device__ __noinline__ Expr* assignment() {
        Deeper d(this);
        if (kind() == K_THROW) return throw_expr();
        Expr* a = conditional();
        const uint8_t k = kind();
        if (k < P_ASSIGN || k > P_SHREQ) {
            if (k == P_GT && !no_gt && toks[p].glued && kind(1) == P_GE) { const uint32_t tok = p; p += 2; Expr* b = kind() == P_LBC ? list() : assignment(); return assign(P_SHREQ, a, b, tok); }
            return a;
        }
        const uint32_t tok = p;
        p++;
        Expr* b = kind() == P_LBC ? list() : assignment();
        return assign(k, a, b, tok);
    }
    __device__ __noinline__ Expr* conditional() {
        Expr* c = binary_expr(0);
        if (kind() != P_QUES) return c;
        const uint32_t tok = p;
        p++;
        const bool was = no_gt;
        no_gt = false;
        Expr* a = kind() == P_COLON ? c : kind() == K_THROW ? assignment() : expression();
        no_gt = was;
        expect(P_COLON, "expected ':'");
        Expr* b = assignment();
        return choose(c, a, b, tok);
    }
    __device__ __noinline__ int level(uint8_t& op, uint32_t& len) const {
        op = kind(); len = 1;
        switch (op) {
            case P_LOR: return 1; case P_LAND: return 2; case P_OR: return 3; case P_XOR: return 4; case P_AND: return 5;
            case P_EQ: case P_NE: return 6;
            case P_GT:
                if (no_gt) return 0;
                if (toks[p].glued && kind(1) == P_GT) { op = P_SHR; len = 2; return 8; }
                if (toks[p].glued && kind(1) == P_GE) return 0;   // >>=
                return 7;
            case P_GE: return 7;
            case P_LT: case P_LE: return 7;
            case P_SHL: return 8; case P_PLUS: case P_MINUS: return 9; case P_STAR: case P_SLASH: case P_PCT: return 10;
            default: return 0;
        }
    }
    __device__ __noinline__ Expr* binary_expr(int least) {
        Expr* a = prefix();
        for (;;) {
            uint8_t op; uint32_t len;
            const int l = level(op, len);
            if (!l || l <= least || bad()) return a;
            if (kind(len) == P_ELL) return a;   // a fold
            const uint32_t tok = p;
            p += len;
            Expr* b = binary_expr(l);
            a = binary(op, a, b, tok);
        }
    }
    int unevaluated;            // in sizeof, decltype
    __device__ Expr* no_code(Expr* e) { return e; }
    __device__ __noinline__ Expr* prefix() {
        Deeper deeper(this);
        const uint32_t tok = p;
        const uint8_t k = kind();
        switch (k) {
            case P_PLUS: case P_MINUS: case P_NOT: case P_TILDE: case P_STAR: case P_AND: {
                p++;
                if (k == P_AND && kind() == T_ID && kind(1) == P_SCOPE) { }
                Expr* a = prefix();
                return unary(k, a, tok);
            }
            case P_INC: case P_DEC: { p++; Expr* a = prefix(); return step(k, a, false, tok); }
            case K_EXTENSION: p++; return prefix();
            case K_SIZEOF: case K_ALIGNOF: {
                p++;
                if (kind() == P_ELL) {
                    p++;
                    expect(P_LPAR, "expected '('");
                    Decl* d = kind() == T_ID ? lookup(toks[p].name) : nullptr;
                    if (!d || (d->k != D_PACK && d->k != D_VARPACK)) return wrong(p, "this is not a pack");
                    p++;
                    expect(P_RPAR, "expected ')'");
                    return int_ex(d->pack->n, basic[TY_ULONG], tok);
                }
                Type* t = nullptr;
                unevaluated++;
                if (kind() == P_LPAR) {
                    p++;
                    const bool is_type = type_ahead() && !expression_ahead();
                    p--;
                    if (is_type) { p++; const bool was = no_gt; no_gt = false; t = type_id_(); no_gt = was; expect(P_RPAR, "expected ')'"); }
                }
                if (!t) { Expr* e = prefix(); if (e->k == E_OVERLOADS) e = rv(e); t = e->t; if (e->k == E_MEMBER && e->field->is_bits) fail(tok, "a bit field has no size"); }
                unevaluated--;
                if (bad()) return error(tok);
                if (t->k == TY_FUNC || is_void(t)) return wrong(tok, "this type has no size");
                if (is_ref(t)) t = t->base;
                return int_ex(k == K_SIZEOF ? (int64_t)size_of(t) : (int64_t)align_of(t), basic[TY_ULONG], tok);
            }
            case K_NEW: return new_expr();
            case K_DELETE: return delete_expr();
            case P_SCOPE: if (kind(1) == K_NEW || kind(1) == K_DELETE) { p++; return kind() == K_NEW ? new_expr(true) : delete_expr(true); } break;
            case K_NOEXCEPT: {
                p++;
                if (kind() != P_LPAR) return wrong(p, "expected '('");
                p++;
                unevaluated++;
                Expr* e = expression();
                unevaluated--;
                expect(P_RPAR, "expected ')'");
                return bad() ? error(tok) : int_ex(!throws(e), basic[TY_BOOL], tok);
            }
            case P_LPAR: {
                p++;
                if (type_ahead() && !expression_ahead()) {
                    const State s = save();
                    trial++;
                    type_id_();
                    const bool closed = !bad() && kind() == P_RPAR;
                    trial--;
                    restore(s);
                    if (closed) {
                        const bool was = no_gt;
                        no_gt = false;
                        Type* t = type_id_();
                        no_gt = was;
                        expect(P_RPAR, "expected ')'");
                        if (kind() == P_LBC) { Expr* l = list(); return postfix(object(convert(l, t)), tok); }   // (T){...}
                        Expr* e = prefix();
                        return explicit_cast(P_LPAR, e, t, tok);
                    }
                }
                p = tok;
                break;
            }
            default: break;
        }
        return postfix(primary(), tok);
    }
    // T(x) or T{x} behind a ( or sizeof(
    __device__ __noinline__ bool expression_ahead() {
        const State s = save();
        trial++;
        bool yes = false;
        Specs sp{};
        specifiers(sp, false);
        if (!bad() && sp.t) yes = kind() == P_LBC || (kind() == P_LPAR && !(kind(1) == P_STAR || kind(1) == P_AND || kind(1) == P_LAND) && !parameters_ahead()) || kind() == P_SCOPE;
        trial--;
        restore(s);
        return yes;
    }
    __device__ __noinline__ Expr* list() {
        const uint32_t tok = p, end = kind() == P_LBC ? match[p] : p;
        Expr* e = ex(E_LIST, basic[TY_VOID], 0, tok);
        List<Expr*> l{};
        p++;
        const bool was = no_gt;
        no_gt = false;
        while (p < end && !bad()) {
            if (kind() == P_DOT && kind(1) == T_ID) {
                Name* n = toks[p + 1].name;
                const uint32_t at = p;
                p += 2;
                accept(P_ASSIGN);
                Expr* d = ex(E_LIST, basic[TY_VOID], 0, at);
                d->name = n; d->a = kind() == P_LBC ? list() : assignment();
                push(l, d);
            } else one_argument(l, P_RBC);
            if (!accept(P_COMMA)) break;
        }
        no_gt = was;
        if (p != end) { fail("expected ',' or '}'"); return error(tok); }
        p = end + 1;
        e->list = l.p; e->n = l.n; e->end = p;
        return e;
    }
    __device__ __noinline__ void one_argument(List<Expr*>& l, uint8_t close) {   // with the expansion of packs
        const uint32_t ell = expansion_end(p, close);
        if (!ell) { push(l, kind() == P_LBC ? list() : assignment()); return; }
        const uint32_t start = p;
        const int64_t many = pack_size(start, ell);
        if (many < 0) { fail(ell, "'...' without a pack in front of it"); return; }
        const int before = pack_at;
        for (int64_t i = 0; i < many && !bad(); i++) {
            p = start; pack_at = (int)i;
            push(l, kind() == P_LBC ? list() : assignment());
            if (!bad() && p != ell) fail("expected ',' or '...'");
        }
        pack_at = before;
        p = ell + 1;
    }
    __device__ __noinline__ void argument_list(List<Expr*>& l) {   // at (
        const uint32_t end = match[p];
        p++;
        const bool was = no_gt;
        no_gt = false;
        while (p < end && !bad()) { one_argument(l, P_RPAR); if (!accept(P_COMMA)) break; }
        no_gt = was;
        if (p != end) fail("expected ',' or ')'");
        p = end + 1;
    }
    __device__ __noinline__ Expr* postfix(Expr* e, uint32_t start) {
        (void)start;
        while (!bad()) {
            const uint32_t tok = p;
            switch (kind()) {
                case P_LPAR: {
                    if (e->k == E_BUILTIN && !e->flag) { e = builtin_call(e, tok); break; }
                    List<Expr*> l{};
                    argument_list(l);
                    e = call_expr(e, l.p, l.n, tok);
                    break;
                }
                case P_LBR: {
                    p++;
                    const bool was = no_gt;
                    no_gt = false;
                    Expr* i = kind() == P_LBC ? list() : expression();
                    no_gt = was;
                    expect(P_RBR, "expected ']'");
                    e = index(e, i, tok);
                    break;
                }
                case P_INC: case P_DEC: { const uint8_t k = kind(); p++; e = step(k, e, true, tok); break; }
                case P_DOT: case P_ARROW: {
                    if (kind() == P_ARROW) {
                        int guard = 0;
                        while (e->k != E_LIST && e->k != E_OVERLOADS && e->t->k == TY_CLASS && !bad() && guard++ < 32) { Expr* u = user_op(P_ARROW, e, nullptr, tok); if (!u) return wrong(tok, "this class has no operator->"); e = u; }
                        e = unary(P_STAR, e, tok);
                        if (bad()) return e;
                    }
                    p++;
                    if (e->k == E_OVERLOADS || e->k == E_LIST) return wrong(tok, "this has no members");
                    const uint32_t at = p;
                    if (kind() == P_TILDE || (kind() == T_ID && kind(1) == P_SCOPE && e->t->k != TY_CLASS)) {   // x.~T()
                        while (kind() != P_LPAR && kind() != T_EOF) { if (kind() == P_LT) { const uint32_t q = angle_end(p); if (q) { p = q; continue; } } p++; }
                        if (kind() == P_LPAR) skip();
                        e = destroy(e, tok);
                        break;
                    }
                    if (e->t->k != TY_CLASS) return wrong(tok, "this has no members");
                    QName q{};
                    if (kind() == T_ID && kind(1) != P_SCOPE && kind(1) != P_LT) { q.name = toks[p].name; p++; }
                    else {
                        Scope* was = sc;
                        const uint32_t angle = kind() == T_ID && kind(1) == P_LT ? angle_end(p + 1) : 0;
                        if (angle && kind_at(angle) == P_SCOPE) { if (!qualified_name(q)) return error(tok); }   // x.Base<T>::f
                        else if (kind() == T_ID && kind(1) == P_LT && find_in_class(e->t->cls, toks[p].name)) {
                            // member templates with arguments: the arguments belong to the scope outside
                            Name* n = toks[p].name;
                            Decl* d = find_in_class(e->t->cls, n);
                            while (d && d->k != D_TEMPLATE) d = d->next;
                            p++;
                            q.name = n;
                            if (d) { template_args(q.targs, q.ntargs); q.has_targs = true; }
                        } else {
                            accept(K_TEMPLATE);
                            if (kind() == K_OPERATOR) { p++; operator_name(q); }
                            else if (kind(1) == P_LT && kind() == T_ID) { q.name = toks[p].name; p++; template_args(q.targs, q.ntargs); q.has_targs = true; }
                            else if (!qualified_name(q)) return error(tok);
                        }
                        sc = was;
                        if (bad()) return error(tok);
                        if (q.kind == F_DTOR) { if (kind() == P_LPAR) skip(); if (q.qualified && q.in && q.in->k == S_CLASS && e->t->k == TY_CLASS && q.in->cls != e->t->cls) e = to_base(e, q.in->cls); e = bad() ? error(tok) : destroy(e, tok, q.qualified); break; }
                        if (q.in && q.in->k == S_CLASS && q.in->cls != e->t->cls) e = to_base(e, q.in->cls);
                    }
                    if (bad()) return error(tok);
                    e = member(e, q.name, at);
                    if (e->k == E_OVERLOADS) e->post = q.qualified;
                    if (e->k == E_OVERLOADS && q.has_targs) { e->has_targs = true; e->targs = q.targs; e->ntargs = q.ntargs; }
                    break;
                }
                default: return e;
            }
        }
        return e;
    }
    __device__ __noinline__ Expr* destroy(Expr* e, uint32_t tok, bool named = false) {
        if (e->t->k != TY_CLASS || trivial_dtor(e->t)) return ex(E_CAST, basic[TY_VOID], 0, tok, e);
        Func* f = dtor_of(e->t->cls);
        return f ? call(f, e, nullptr, 0, tok, named) : error(tok);
    }
    // The destructor of a class that needs one; made here if the program has none
    __device__ __noinline__ Func* dtor_of(Class* c) {
        if (!c->dtor) c->dtor = synth_function(c, SY_DTOR, intern("~"), F_DTOR, func_type(basic[TY_VOID], nullptr, 0, false), nullptr, 0);
        return c->dtor;
    }
    __device__ __noinline__ Func* synth_function(Class* c, uint8_t what, Name* n, uint8_t kd, Type* t, Param* ps, uint32_t np) {
        Func* f = make<Func>();
        f->name = n; f->t = t; f->cls = c; f->scope = f->def_scope = c->scope; f->kind = kd; f->synth = what; f->is_method = true; f->is_inline = true; f->tok = c->tok;
        f->params = ps; f->nparams = np;
        push_function(f);
        return f;
    }
    // The constructors that copy and move, for a class whose bytes cannot just be copied and that declares neither
    __device__ __noinline__ void implicit_copies(Class* c) {
        if (c->copies_made || !c->complete || bad()) return;
        c->copies_made = true;
        if (trivial_copy(c->t)) return;
        Name* n = intern("{}");
        for (Decl* d = find(c->scope, n); d; d = d->next) if (d->k == D_FUNC && copies(d->fn)) return;
        for (int move = 0; move < (c->user_dtor || c->user_assign ? 1 : 2); move++) {
            Param* q = make<Param>();
            q->t = move ? rref(c->t) : lref(qual(c->t, CV_CONST)); q->name = intern("other"); q->tok = c->tok;
            Type* a[1] = { q->t };
            declare(c->scope, n, D_FUNC, c->tok)->fn = synth_function(c, move ? SY_MOVE : SY_COPY, c->name ? c->name : intern("copy"), F_CTOR, func_type(basic[TY_VOID], a, 1, false), q, 1);
        }
    }
    // The same for operator=; returns the one for this kind of value
    __device__ __noinline__ Func* implicit_assign(Class* c, bool move) {
        Name* n = op_name(P_ASSIGN);
        Func* best = nullptr;
        for (Decl* d = find(c->scope, n); d; d = d->next) if (d->k == D_FUNC && copies(d->fn) && (!best || (d->fn->t->args[0]->k == TY_RREF) == move)) best = d->fn;
        if (best) return best;
        for (int m = 0; m < (c->user_dtor || c->user_copy ? 1 : 2); m++) {
            Param* q = make<Param>();
            q->t = m ? rref(c->t) : lref(qual(c->t, CV_CONST)); q->name = intern("other"); q->tok = c->tok;
            Type* a[1] = { q->t };
            Func* f = synth_function(c, m ? SY_MOVE_ASSIGN : SY_ASSIGN, n, F_OP, func_type(lref(c->t), a, 1, false), q, 1);
            f->op = P_ASSIGN;
            declare(c->scope, n, D_FUNC, c->tok)->fn = f;
            if (!best || move) best = f;
        }
        return best;
    }

    __device__ __noinline__ Expr* number() {
        const uint32_t tok = p;
        const Tok& t = toks[p];
        const char* s = src + t.off;
        const uint32_t n = t.len;
        p++;
        const bool hex = n > 2 && s[0] == '0' && (s[1] | 32) == 'x', bin = n > 2 && s[0] == '0' && (s[1] | 32) == 'b';
        bool fl = false;
        for (uint32_t i = 0; i < n; i++) fl = fl || s[i] == '.' || (!hex && (s[i] | 32) == 'e') || (hex && (s[i] | 32) == 'p');
        if (fl) {
            Expr* e = ex(E_FLOAT, basic[TY_DOUBLE], 0, tok);
            const char l = (char)(s[n - 1] | 32);
            if (l == 'f' && (!hex || true)) e->t = basic[TY_FLOAT]; else if (l == 'l') e->t = basic[TY_LDOUBLE];
            e->f = float_value(s, n);
            if (e->t->k == TY_FLOAT) e->f = (double)(float)e->f;
            return e;
        }
        uint64_t v = 0;
        const uint32_t base = hex ? 16 : bin ? 2 : s[0] == '0' ? 8 : 10;
        uint32_t i = hex || bin ? 2 : 0;
        bool over = false;
        for (; i < n; i++) {
            const char c = s[i];
            if (c == '\'') continue;
            uint32_t d = c >= '0' && c <= '9' ? (uint32_t)(c - '0') : (c | 32) >= 'a' && (c | 32) <= 'f' && hex ? (uint32_t)((c | 32) - 'a' + 10) : 99;
            if (d >= base) { if (d < 10) return wrong(tok, "this digit does not belong into the number"); break; }
            if (v > (UINT64_MAX - d) / base) over = true;
            v = v * base + d;
        }
        if (over) return wrong(tok, "this number is too large");
        bool u = false;
        int l = 0;
        for (; i < n; i++) { const char c = (char)(s[i] | 32); if (c == 'u' && !u) u = true; else if (c == 'l' && l < 2) l++; else return wrong(tok, "gpucc does not know the end of this number"); }
        uint8_t k;
        if (!l && !u) k = v <= INT32_MAX ? TY_INT : base != 10 && v <= UINT32_MAX ? TY_UINT : v <= (uint64_t)INT64_MAX ? TY_LONG : TY_ULONG;
        else if (!l) k = v <= UINT32_MAX ? TY_UINT : TY_ULONG;
        else if (l == 1) k = u || v > (uint64_t)INT64_MAX ? TY_ULONG : TY_LONG;
        else k = u || v > (uint64_t)INT64_MAX ? TY_ULLONG : TY_LLONG;
        return int_ex((int64_t)v, basic[k], tok);
    }
    // Good enough to fold conversions; the text itself goes into the C code
    __device__ __noinline__ static double float_value(const char* s, uint32_t n) {
        const bool hex = n > 2 && (s[1] | 32) == 'x';
        double v = 0;
        int e = 0;
        bool dot = false;
        uint32_t i = hex ? 2 : 0;
        uint64_t m = 0;
        int drop = 0;
        for (; i < n; i++) {
            const char c = s[i];
            if (c == '\'') continue;
            if (c == '.') { dot = true; continue; }
            const uint32_t d = is_digit(c) ? (uint32_t)(c - '0') : hex && (c | 32) >= 'a' && (c | 32) <= 'f' ? (uint32_t)((c | 32) - 'a' + 10) : 99;
            if (d == 99) break;
            if (m < (1ull << 58)) { m = m * (hex ? 16 : 10) + d; if (dot) drop++; } else if (!dot) drop--;
        }
        v = (double)m;
        if (i < n && ((s[i] | 32) == 'e' || (s[i] | 32) == 'p')) {
            i++;
            bool neg = false;
            if (i < n && (s[i] == '+' || s[i] == '-')) neg = s[i++] == '-';
            while (i < n && is_digit(s[i]) && e < 100000) e = e * 10 + (s[i++] - '0');
            if (neg) e = -e;
        }
        if (hex) { e -= 4 * drop; while (e > 0 && v != 0 && v < 1e300) { v *= 2; e--; } while (e < 0 && v != 0) { v /= 2; e++; } return v; }
        e -= drop;
        double q = 1, b = 10;
        for (int x = e < 0 ? -e : e; x; x >>= 1) { if (x & 1) q *= b; b *= b; }
        return e < 0 ? v / q : v * q;
    }
    // One character of a literal, with its escapes; moves i
    __device__ __noinline__ uint32_t character(uint32_t& i, uint32_t end, bool& byte) const {
        const uint8_t c = (uint8_t)src[i++];
        byte = true;
        if (c != '\\') {
            if (c < 0x80) return c;
            byte = false;   // one byte of UTF-8
            return c;
        }
        if (i >= end) return 0;
        const char d = src[i++];
        switch (d) {
            case 'n': return 10; case 't': return 9; case 'r': return 13; case 'a': return 7; case 'b': return 8; case 'f': return 12; case 'v': return 11; case 'e': return 27;
            case 'x': { uint32_t v = 0; while (i < end) { const char h = src[i]; const uint32_t q = is_digit(h) ? (uint32_t)(h - '0') : (h | 32) >= 'a' && (h | 32) <= 'f' ? (uint32_t)((h | 32) - 'a' + 10) : 99; if (q == 99) break; v = v * 16 + q; i++; } return v; }
            case 'u': case 'U': { uint32_t v = 0; for (int k = d == 'u' ? 4 : 8; k && i < end; k--) { const char h = src[i++]; v = v * 16 + (is_digit(h) ? (uint32_t)(h - '0') : (uint32_t)((h | 32) - 'a' + 10)); } byte = false; return v; }
            default: break;
        }
        if (d >= '0' && d <= '7') { uint32_t v = (uint32_t)(d - '0'); for (int k = 0; k < 2 && i < end && src[i] >= '0' && src[i] <= '7'; k++) v = v * 8 + (uint32_t)(src[i++] - '0'); return v; }
        return (uint8_t)d;
    }
    __device__ __noinline__ Expr* character_expr() {
        const uint32_t tok = p;
        const Tok& t = toks[p];
        p++;
        uint32_t i = t.off, end = t.off + t.len - 1;
        uint8_t k = TY_CHAR;
        if (src[i] == 'L') { k = TY_WCHAR; i++; } else if (src[i] == 'U') { k = TY_CHAR32; i++; } else if (src[i] == 'u') { k = TY_CHAR16; i++; if (src[i] == '8') { k = TY_CHAR; i++; } }
        i++;
        if (i >= end) return wrong(tok, "there is no character between the quotes");
        int64_t v = 0;
        uint32_t n = 0;
        while (i < end) {
            bool byte;
            uint32_t c = character(i, end, byte);
            if (!byte && k != TY_CHAR && c >= 0xC0 && c < 0x100) { int more = c >= 0xF0 ? 3 : c >= 0xE0 ? 2 : 1; c &= 0x3Fu >> more; while (more-- && i < end) c = c << 6 | ((uint8_t)src[i++] & 0x3F); }
            v = k == TY_CHAR ? (int64_t)(v << 8 | (c & 255)) : (int64_t)c;
            n++;
        }
        if (k == TY_CHAR) { if (n == 1) v = (int8_t)v; else { k = TY_INT; v = (int32_t)v; } }
        else if (n > 1) return wrong(tok, "more than one character");
        return int_ex(v, basic[k], tok);
    }
    __device__ __noinline__ Expr* string_expr() {
        const uint32_t tok = p;
        uint64_t n = 0;
        uint32_t count = 0;
        uint8_t k = TY_CHAR;
        while (kind() == T_STR) {
            uint32_t i = toks[p].off;
            const uint32_t end = i + toks[p].len - 1;
            uint8_t w = TY_CHAR;
            if (src[i] == 'L') { w = TY_WCHAR; i++; } else if (src[i] == 'U') { w = TY_CHAR32; i++; } else if (src[i] == 'u') { w = TY_CHAR16; i++; if (src[i] == '8') { w = TY_CHAR; i++; } }
            if (w != TY_CHAR) k = w;
            n += string_part(i, end, w == TY_CHAR, nullptr);
            count++; p++;
        }
        Expr* e = ex(E_STR, array(qual(basic[k], CV_CONST), (int64_t)n + 1), 1, tok);
        e->n = count;
        return e;
    }
    // The characters of one literal, from the quote or R on; counts them, and writes them to `to`
    __device__ __noinline__ uint64_t string_part(uint32_t i, uint32_t end, bool narrow, int64_t* to) const {
        uint64_t n = 0;
        if (src[i] == 'R') {
            i += 2;
            uint32_t d = 0;
            while (src[i] != '(') { i++; d++; }
            i++;
            end -= d + 1;
            for (; i < end; i++) { if (to) to[n] = (int8_t)src[i]; n++; }
            return n;
        }
        i++;
        while (i < end) {
            bool byte;
            uint32_t c = character(i, end, byte);
            if (narrow) {
                if (!byte && c >= 0x100) {   // \u in UTF-8
                    const int more = c >= 0x10000 ? 3 : c >= 0x800 ? 2 : 1;
                    if (to) { to[n] = (int8_t)((0xF00u >> more) | (c >> (6 * more))); for (int m = 1; m <= more; m++) to[n + m] = (int8_t)(0x80 | ((c >> (6 * (more - m))) & 0x3F)); }
                    n += (uint64_t)more + 1;
                    continue;
                }
                if (to) to[n] = (int8_t)c;
                n++;
                continue;
            }
            if (!byte && c >= 0xC0 && c < 0x100) { int more = c >= 0xF0 ? 3 : c >= 0xE0 ? 2 : 1; c &= 0x3Fu >> more; while (more-- && i < end) c = c << 6 | ((uint8_t)src[i++] & 0x3F); }
            if (to) to[n] = c;
            n++;
        }
        return n;
    }
    __device__ __noinline__ Expr* fold(uint32_t end) {   // (... op x), (x op ...), (x op ... op init), behind the (
        const uint32_t tok = p;
        List<Expr*> l{};
        uint8_t op;
        uint32_t len, from, ell;
        const bool left = kind() == P_ELL;
        const int before = pack_at;
        Expr* init = nullptr;
        bool init_left = false;
        if (left) { p++; if (kind() == P_COMMA) { op = P_COMMA; len = 1; } else level(op, len); if (kind() == P_GT && kind(1) == P_GE) { op = P_SHREQ; len = 2; } p += len; from = p; ell = end; }
        else {
            ell = p;
            while (ell < end && toks[ell].k != P_ELL) ell = toks[ell].k == P_LPAR || toks[ell].k == P_LBR || toks[ell].k == P_LBC ? match[ell] + 1 : ell + 1;
            uint32_t o = ell - 1;
            op = toks[o].k;
            if (op == P_GT && toks[o - 1].k == P_GT && toks[o - 1].glued) { op = P_SHR; o--; }
            from = p;
            if (pack_size(from, o) < 0) {   // init op ... op pack
                init = binary_expr(9 + 1);
                init_left = true;
                p = ell + 1 + (ell - o);
                from = p; ell = end;
            } else ell = o;
        }
        const int64_t many = pack_size(from, ell);
        if (many < 0) return wrong(tok, "'...' without a pack");
        for (int64_t i = 0; i < many && !bad(); i++) { p = from; pack_at = (int)i; push(l, op == P_COMMA ? assignment() : prefix()); }
        pack_at = before;
        p = ell;
        if (!left && !init_left) {
            while (kind() != P_ELL && kind() != T_EOF) p++;
            p++;
            if (p != end) { uint8_t o2; uint32_t l2; if (kind() == P_COMMA) l2 = 1; else level(o2, l2); p += l2; init = prefix(); }
        }
        if (bad()) return error(tok);
        if (p != end) return wrong(p, "expected ')'");
        p = end + 1;
        if (init) { List<Expr*> m{}; if (init_left) push(m, init); for (uint32_t i = 0; i < l.n; i++) push(m, l.p[i]); if (!init_left) push(m, init); l = m; }
        if (!l.n) { if (op == P_LAND || op == P_LOR) return int_ex(op == P_LAND, basic[TY_BOOL], tok); if (op == P_COMMA) return ex(E_CAST, basic[TY_VOID], 0, tok, int_ex(0, basic[TY_INT], tok)); return wrong(tok, "this pack is empty"); }
        const bool from_left = left || init_left;
        Expr* r = from_left ? l.p[0] : l.p[l.n - 1];
        for (uint32_t i = 1; i < l.n && !bad(); i++) {
            Expr *a = from_left ? r : l.p[l.n - 1 - i], *b = from_left ? l.p[i] : r;
            r = op == P_COMMA ? ex(E_COMMA, b->t, b->vc, tok, a, b) : op >= P_ASSIGN && op <= P_SHREQ ? assign(op, a, b, tok) : binary(op, a, b, tok);
        }
        return r;
    }
    __device__ __noinline__ Expr* primary() {
        const uint32_t tok = p;
        const uint8_t k = kind();
        switch (k) {
            case T_NUM: return number();
            case T_CHR: return character_expr();
            case T_STR: return string_expr();
            case K_TRUE: case K_FALSE: p++; return int_ex(k == K_TRUE, basic[TY_BOOL], tok);
            case K_NULLPTR: p++; return ex(E_NULL, basic[TY_NULLPTR], 0, tok);
            case K_THIS: {
                p++;
                Expr* o = this_object(tok);
                return o ? address(o) : wrong(tok, "there is no 'this' here");
            }
            case P_LPAR: {
                const uint32_t end = match[p];
                p++;
                if (kind() == P_LBC) {   // a statement expression of GNU C
                    if (!fn) return wrong(tok, "this belongs into a function");
                    Stmt* b = block();
                    if (p != end) return wrong(p, "expected ')'");
                    p++;
                    Expr* e = ex(E_STMTS, basic[TY_VOID], 0, tok);
                    e->body = b;
                    Stmt* last = b->a;
                    while (last && last->next) last = last->next;
                    if (last && last->k == ST_EXPR) { Expr* v = last->e; if (v->t->k == TY_CLASS && v->vc) v = copy_of(v, v->t->unq); else if (!is_void(v->t)) v = rv(v); last->e = v; last->tok2 = 1; e->t = v->t; }
                    return e;
                }
                uint32_t q = p;
                while (q < end && (toks[q].k != P_ELL || toks[q - 1].k == K_SIZEOF)) q = toks[q].k == P_LPAR || toks[q].k == P_LBR || toks[q].k == P_LBC ? match[q] + 1 : q + 1;
                const bool was = no_gt;
                no_gt = false;
                Expr* e;
                if (q < end) e = fold(end);
                else {
                    e = expression();
                    if (!bad() && p != end) return wrong(p, "expected ')'");
                    p = end + 1;
                }
                no_gt = was;
                if (bad()) return error(tok);
                Expr* c = make<Expr>();
                *c = *e;
                c->paren = true;
                return c;
            }
            case K_STATIC_CAST: case K_CONST_CAST: case K_REINTERPRET_CAST: case K_DYNAMIC_CAST: {
                p++;
                expect(P_LT, "expected '<'");
                const bool was = no_gt;
                no_gt = false;
                Type* t = type_id_();
                expect(P_GT, "expected '>'");
                if (kind() != P_LPAR) { return bad() ? error(tok) : wrong(p, "expected '('"); }
                const uint32_t end = match[p];
                p++;
                Expr* e = expression();
                no_gt = was;
                if (!bad() && p != end) return wrong(p, "expected ')'");
                p = end + 1;
                return k == K_DYNAMIC_CAST ? dynamic_cast_(e, t, tok) : explicit_cast(k, e, t, tok);
            }
            case K_TYPEID: return typeid_expr();
            case P_LBR: return lambda();
            case K_OPERATOR: return name_expr();
            case T_ID: case P_SCOPE: if (!type_ahead()) return name_expr(); break;
            default: break;
        }
        if (type_ahead()) {   // T(...) or T{...}
            Specs s{};
            Type* t;
            if (k >= K_ALIGNAS && k != K_TYPENAME && k != K_DECLTYPE && k != K_TYPEOF && k != K_AUTO && kind(1) != P_LPAR && kind(1) != P_LBC) return wrong(tok, "expected an expression");
            specifiers(s, false);
            t = s.t;
            if (bad() || !t) return error(tok);
            if (kind() == P_LBC) {
                Expr* l = list();
                if (bad()) return error(tok);
                if (t->k == TY_AUTO && t->tm) { t = class_for(t, l->list, l->n, tok, l); if (bad()) return error(tok); }
                if (t->k == TY_AUTO) { if (l->n != 1) return wrong(tok, "expected one value"); return rv(l->list[0]); }
                Expr* e = is_ref(t) ? object(convert(l, t)) : from_list(l, t->unq);
                e->tok = tok;
                return e;
            }
            if (kind() != P_LPAR) return wrong(p, "expected '(' or '{'");
            List<Expr*> l{};
            argument_list(l);
            if (t->k == TY_AUTO && t->tm) t = class_for(t, l.p, l.n, tok);
            if (bad()) return error(tok);
            if (l.n == 1) return explicit_cast(P_LPAR, l.p[0], t, tok);
            if (t->k == TY_CLASS) return make_object(t, l.p, l.n, tok);
            if (l.n) return wrong(tok, "too many values");
            return is_void(t) ? ex(E_CAST, t, 0, tok, int_ex(0, basic[TY_INT], tok)) : ex(E_ZERO, t->unq, 0, tok);
        }
        return wrong(tok, k == T_EOF ? "the file ends inside an expression" : "expected an expression");
    }

    // ---- new and delete
    // operator new or delete: those of the class before those of all
    __device__ __noinline__ Func* allocator(uint8_t op, Expr** args, uint32_t n, uint32_t tok, Type* t = nullptr) {
        Set s{};
        Name* nm = op_name(op);
        Decl* own = t && t->k == TY_CLASS ? find_in_class(t->cls, nm) : nullptr;
        for (Decl* d = own ? own : find(global, nm); d; d = d->next) candidate(s, d, nullptr, nullptr, args, n, true);
        Func* f = best_of(s, args, tok, nm);
        if (!f && !bad()) fail(tok, "no allocation function fits:", nm);
        return f;
    }
    __device__ __noinline__ Expr* new_expr(bool global_only = false) {
        const uint32_t tok = p;
        p++;
        List<Expr*> place{};
        push(place, int_ex(0, basic[TY_ULONG], tok));
        if (kind() == P_LPAR) { p++; const bool type = type_ahead(); p--; if (!type) argument_list(place); }
        const bool paren = accept(P_LPAR);
        Specs s{};
        specifiers(s, false);
        Type* t = s.t;
        if (bad() || !t) return bad() ? error(tok) : wrong(tok, "expected a type");
        while (kind() == P_STAR || kind() == K_CONST) t = pointer_part(t);
        Expr* count = nullptr;
        if (kind() == P_LBR) { p++; count = cast(scalar(expression()), basic[TY_ULONG]); expect(P_RBR, "expected ']'"); while (kind() == P_LBR) { p++; const int64_t m = constant(); expect(P_RBR, "expected ']'"); t = array(t, m); } }
        if (paren) expect(P_RPAR, "expected ')'");
        if (bad()) return error(tok);
        Expr* init = nullptr;
        if (count) {
            if (kind() == P_LPAR) { skip(); init = value_init(t, tok, false); }
            else if (kind() == P_LBC) { if (kind(1) != P_RBC) return wrong(p, "gpucc does not know initial values for new[]"); p += 2; init = value_init(t, tok, false); }
            else init = default_init(t, tok);
        } else if (kind() == P_LPAR) {
            List<Expr*> l{};
            argument_list(l);
            if (bad()) return error(tok);
            if (t->k == TY_AUTO && l.n == 1) t = rv(l.p[0])->t;
            init = t->k == TY_CLASS ? make_object(t, l.p, l.n, tok) : l.n ? convert(l.p[0], t->unq) : ex(E_ZERO, t->unq, 0, tok);
            if (l.n > 1 && t->k != TY_CLASS) return wrong(tok, "too many initial values");
        } else if (kind() == P_LBC) init = from_list(list(), t->unq);
        else init = default_init(t, tok);
        if (bad()) return error(tok);
        const bool cookie = count && !trivial_dtor(t);
        Expr* e = ex(E_NEW, ptr(t), 0, tok, count, init);
        e->fn = allocator(count ? K_AUTO : K_NEW, place.p, place.n, tok, global_only ? nullptr : t);
        if (bad()) return error(tok);
        e->list = arguments(e->fn, place.p, place.n, tok, e->n);
        e->t2 = t; e->flag = cookie; e->v = (int64_t)size_of(t);
        // what frees the memory if a constructor throws: the `delete` with the same other arguments
        if (init && t_class(t) && !bad()) {
            const uint8_t op = count ? K_VOID : K_DELETE;
            if (place.n == 1 || is_nothrow(e->fn)) { Expr* q[2] = { ex(E_NULL, ptr(basic[TY_VOID]), 0, tok), int_ex(0, basic[TY_ULONG], tok) }; e->fn2 = deallocator(t_class(t) && !global_only ? t_class(t) : nullptr, op, q, count && !cookie ? 1 : 2, tok); }
            else {
                Decl* d = e->fn->cls ? find_in_class(e->fn->cls, op_name(op)) : find(global, op_name(op));
                for (; d && !e->fn2; d = d->next) {
                    if (d->k != D_FUNC || d->fn->t->nargs != e->fn->t->nargs) continue;
                    bool same = true;
                    for (uint32_t i = 1; i < d->fn->t->nargs; i++) same = same && d->fn->t->args[i] == e->fn->t->args[i];
                    if (same && !(d->fn->is_inline && d->fn->t->nargs == 2 && d->fn->t->args[1] == ptr(basic[TY_VOID]))) e->fn2 = d->fn;
                }
            }
        }
        return e;
    }
    __device__ static Class* t_class(Type* t) { while (t->k == TY_ARRAY) t = t->base; return t->k == TY_CLASS ? t->cls : nullptr; }
    __device__ bool is_nothrow(Func* f) { return f->t->nargs == 2 && f->t->args[1]->k == TY_LREF && f->t->args[1]->base->k == TY_CLASS && is_word_(f->t->args[1]->base->cls->name, "nothrow_t"); }
    __device__ __noinline__ Func* deallocator(Class* c, uint8_t op, Expr** args, uint32_t n, uint32_t tok) {
        Decl* d = c ? find_in_class(c, op_name(op)) : nullptr;
        if (d && d->k == D_FUNC) return allocator(op, args, d->fn->t->nargs == 2 ? 2 : 1, tok, c->t);
        return allocator(op, args, n, tok);
    }
    __device__ __noinline__ Expr* delete_expr(bool global_only = false) {
        const uint32_t tok = p;
        p++;
        const bool many = kind() == P_LBR;
        if (many) p += 2;
        Expr* a = scalar(prefix());
        if (bad()) return error(tok);
        if (a->t->k != TY_PTR) return wrong(tok, "this is not a pointer");
        Expr* e = ex(E_DELETE, basic[TY_VOID], 0, tok, a);
        Expr* q[2] = { ex(E_NULL, ptr(basic[TY_VOID]), 0, tok), int_ex(0, basic[TY_ULONG], tok) };
        if (t_class(a->t->base)) complete(t_class(a->t->base));
        const bool dtor = !trivial_dtor(a->t->base);
        const bool sized = many ? dtor : !is_void(a->t->base) && (a->t->base->k != TY_CLASS || a->t->base->cls->complete);
        e->fn = deallocator(a->t->base->k == TY_CLASS && !global_only ? a->t->base->cls : nullptr, many ? K_VOID : K_DELETE, q, sized ? 2 : 1, tok);
        e->t2 = a->t->base; e->post = many; e->flag = dtor;
        return e;
    }

    // ---- built-in functions and traits
    struct Built { const char* s; const char* t; };   // the type: result, then parameters; see builtin_type
    __device__ __noinline__ Type* builtin_type(char c) {
        switch (c) {
            case 'v': return basic[TY_VOID]; case 'b': return basic[TY_BOOL]; case 'i': return basic[TY_INT]; case 'u': return basic[TY_UINT]; case 'l': return basic[TY_LONG]; case 'L': return basic[TY_ULONG];
            case 'f': return basic[TY_FLOAT]; case 'd': return basic[TY_DOUBLE]; case 'e': return basic[TY_LDOUBLE]; case 's': return basic[TY_USHORT];
            case 'P': return ptr(basic[TY_VOID]); case 'C': return ptr(qual(basic[TY_VOID], CV_CONST)); case 'S': return ptr(qual(basic[TY_CHAR], CV_CONST)); case 'q': return ptr(basic[TY_CHAR]);
            case 'x': return basic[TY_LLONG]; case 'X': return basic[TY_ULLONG];
            default: return basic[TY_INT];
        }
    }
    __device__ __noinline__ Expr* builtin(Name* n, uint32_t tok) {
        static constexpr Built KNOWN[] = {
            {"__builtin_clz", "iu"}, {"__builtin_clzl", "iL"}, {"__builtin_clzll", "iX"}, {"__builtin_ctz", "iu"}, {"__builtin_ctzl", "iL"}, {"__builtin_ctzll", "iX"},
            {"__builtin_popcount", "iu"}, {"__builtin_popcountl", "iL"}, {"__builtin_popcountll", "iX"}, {"__builtin_ffs", "ii"}, {"__builtin_ffsl", "il"}, {"__builtin_ffsll", "ix"},
            {"__builtin_bswap16", "ss"}, {"__builtin_bswap32", "uu"}, {"__builtin_bswap64", "LL"}, {"__builtin_expect", "lll"}, {"__builtin_unreachable", "v"}, {"__builtin_trap", "v"},
            {"__builtin_memcpy", "PPCL"}, {"__builtin_memmove", "PPCL"}, {"__builtin_memset", "PPiL"}, {"__builtin_memcmp", "iCCL"}, {"__builtin_strlen", "LS"}, {"__builtin_strcmp", "iSS"},
            {"__builtin_alloca", "PL"}, {"__builtin_abs", "ii"}, {"__builtin_labs", "ll"}, {"__builtin_fabs", "dd"}, {"__builtin_fabsf", "ff"}, {"__builtin_sqrt", "dd"}, {"__builtin_sqrtf", "ff"},
            {"__builtin_inf", "d"}, {"__builtin_inff", "f"}, {"__builtin_huge_val", "d"}, {"__builtin_huge_valf", "f"}, {"__builtin_nan", "dS"}, {"__builtin_nanf", "fS"},
            {"__builtin_frame_address", "Pu"}, {"__builtin_return_address", "Pu"}, {"__sync_synchronize", "v"}, {"__builtin_ia32_pause", "v"}};
        static constexpr Built SPECIAL[] = {   // with rules of their own
            {"__builtin_va_start", ""}, {"__builtin_va_end", ""}, {"__builtin_va_copy", ""}, {"__builtin_va_arg", ""}, {"__builtin_offsetof", ""}, {"__builtin_constant_p", ""},
            {"__builtin_types_compatible_p", ""}, {"__builtin_add_overflow", ""}, {"__builtin_sub_overflow", ""}, {"__builtin_mul_overflow", ""}, {"__builtin_is_constant_evaluated", ""}, {"__builtin_addressof", ""},
            {"__is_trivially_copyable", ""}, {"__is_trivially_destructible", ""}, {"__is_same", ""}, {"__is_base_of", ""}, {"__is_class", ""}, {"__is_union", ""}, {"__is_enum", ""}, {"__is_empty", ""},
            {"__is_convertible", ""}, {"__is_constructible", ""}, {"__is_aggregate", ""}, {"__is_polymorphic", ""}, {"__is_abstract", ""}, {"__is_final", ""}, {"__has_virtual_destructor", ""}, {"__is_trivially_constructible", ""}, {"__is_pod", ""}, {"__underlying_type", ""},
            {"__sync_fetch_and_add", ""}, {"__sync_fetch_and_sub", ""}, {"__sync_fetch_and_or", ""}, {"__sync_fetch_and_and", ""}, {"__sync_fetch_and_xor", ""}, {"__sync_add_and_fetch", ""}, {"__sync_sub_and_fetch", ""},
            {"__sync_val_compare_and_swap", ""}, {"__sync_bool_compare_and_swap", ""}, {"__sync_lock_test_and_set", ""}, {"__sync_lock_release", ""},
            {"__atomic_load_n", ""}, {"__atomic_store_n", ""}, {"__atomic_exchange_n", ""}, {"__atomic_compare_exchange_n", ""}, {"__atomic_fetch_add", ""}, {"__atomic_fetch_sub", ""}, {"__atomic_fetch_or", ""},
            {"__atomic_fetch_and", ""}, {"__atomic_fetch_xor", ""}, {"__atomic_add_fetch", ""}, {"__atomic_sub_fetch", ""}, {"__atomic_thread_fence", ""}, {"__gpucc_atomic", ""}, {"__builtin_gpucc_device", ""}};
        if (is_word_(n, "__func__") || is_word_(n, "__FUNCTION__") || is_word_(n, "__PRETTY_FUNCTION__")) {
            Expr* e = ex(E_STR, basic[TY_VOID], 1, tok);
            e->name = fn && fn->cls && fn->cls->closure ? intern("operator()") : fn ? fn->name : intern("");
            e->t = array(qual(basic[TY_CHAR], CV_CONST), (int64_t)e->name->len + 1);
            return e;
        }
        for (uint32_t i = 0; i < sizeof(KNOWN) / sizeof(KNOWN[0]); i++) {
            if (text_len(KNOWN[i].s) != n->len || differ(KNOWN[i].s, n->s, n->len) != 0) continue;
            const char* t = KNOWN[i].t;
            Func* f = make<Func>();
            const uint32_t na = text_len(t) - 1;
            Type* ts[8];
            for (uint32_t j = 0; j < na; j++) ts[j] = builtin_type(t[j + 1]);
            f->name = n; f->t = func_type(builtin_type(t[0]), ts, na, false); f->nparams = na; f->params = make<Param>(na + 1);
            for (uint32_t j = 0; j < na; j++) f->params[j].t = ts[j];
            f->scope = f->def_scope = global; f->is_extern_c = true; f->proto = true; f->link = n; f->tok = tok; f->emitted = true; f->state = 2;
            if (is_word_(n, "__builtin_strcmp")) { f->link = intern("strcmp"); f->proto = false; }   // the C part does not know it
            Expr* e = ex(E_OVERLOADS, basic[TY_VOID], 0, tok);
            e->name = n;
            e->d = declare(global, n, D_FUNC, tok);
            e->d->fn = f;
            return e;
        }
        for (uint32_t i = 0; i < sizeof(SPECIAL) / sizeof(SPECIAL[0]); i++)
            if (text_len(SPECIAL[i].s) == n->len && differ(SPECIAL[i].s, n->s, n->len) == 0) { Expr* e = ex(E_BUILTIN, basic[TY_VOID], 0, tok); e->name = n; return e; }
        return nullptr;
    }
    __device__ bool is_word_(Name* n, const char* s) const { return text_len(s) == n->len && differ(s, n->s, n->len) == 0; }
    __device__ __noinline__ Expr* builtin_call(Expr* b, uint32_t tok) {   // at (
        Name* n = b->name;
        const uint32_t end = match[p];
        auto is = [&](const char* s) { return is_word_(n, s); };
        auto yes = [&](bool v) { p = end + 1; return int_ex(v, basic[TY_BOOL], tok); };
        if ((n->s[2] == 'i' && n->s[3] == 's') || is("__has_virtual_destructor")) {   // __is_...
            p++;
            Type* a = type_id_();
            Type* c = nullptr;
            List<Type*> more{};
            while (accept(P_COMMA) && !bad()) { Type* x = type_id_(); if (!c) c = x; push(more, x); }
            if (bad()) return error(tok);
            if (p != end) return wrong(p, "expected ')'");
            const bool cl = a->k == TY_CLASS;
            if (cl) complete(a->cls);
            if (is("__is_same")) return yes(a == c);
            if (is("__is_trivially_copyable")) return yes(!is_ref(a) && trivial_copy(a) && trivial_dtor(a));
            if (is("__is_pod")) return yes(!is_ref(a) && trivial_copy(a) && trivial_dtor(a) && trivial_default(a));
            if (is("__is_trivially_destructible")) return yes(trivial_dtor(a));
            if (is("__is_trivially_constructible")) return yes(c ? trivial_copy(a) && same(unref(c), a) : trivial_default(a));
            if (is("__is_class")) return yes(cl && !a->cls->is_union);
            if (is("__is_union")) return yes(cl && a->cls->is_union);
            if (is("__is_enum")) return yes(a->k == TY_ENUM);
            if (is("__is_empty")) return yes(cl && a->cls->empty);
            if (is("__is_polymorphic")) return yes(cl && a->cls->dynamic);
            if (is("__is_abstract")) return yes(cl && a->cls->abstract);
            if (is("__is_final")) return yes(cl && a->cls->is_final);
            if (is("__has_virtual_destructor")) return yes(cl && a->cls->dtor && a->cls->dtor->is_virtual);
            if (is("__is_aggregate")) return yes(a->k == TY_ARRAY || (cl && aggregate(a->cls)));
            if (is("__is_base_of")) return yes(cl && c && c->k == TY_CLASS && (a->cls == c->cls || derives(c->cls, a->cls)));
            auto value = [&](Type* t) { Expr* v = ex(E_CALL, unref(t), t->k == TY_LREF ? 1 : t->k == TY_RREF ? 2 : 2, tok); return v; };
            if (is("__is_convertible")) return yes(is_void(a) ? is_void(c) : !is_void(c) && rank(value(a), c) != C_NO);
            // __is_constructible
            const State s = save();
            trial++;
            Expr** l = make<Expr*>(more.n + 1);
            for (uint32_t i = 0; i < more.n; i++) l[i] = value(more.p[i]);
            if (cl) make_object(a, l, more.n, tok);
            else if (more.n) { if (more.n > 1) failed = true; else explicit_cast(K_STATIC_CAST, l[0], a, tok); }
            else if (is_ref(a) || is_void(a)) failed = true;
            const bool ok = !bad();
            trial--;
            restore(s);
            return yes(ok);
        }
        Expr* e = ex(E_BUILTIN, basic[TY_VOID], 0, tok);
        e->name = n; e->flag = true;
        if (is("__builtin_offsetof")) {
            p++;
            Type* t = type_id_();
            expect(P_COMMA, "expected ','");
            uint64_t off = 0;
            while (!bad()) {
                if (t->k != TY_CLASS || kind() != T_ID) return wrong(p, "expected a member");
                complete(t->cls);
                Decl* d = find_in_class(t->cls, toks[p].name);
                if (!d || d->k != D_FIELD) return wrong(p, "the class has no such member:", toks[p].name);
                Class* c = t->cls;
                while (c != d->field->cls) { Field* way = nullptr; for (uint32_t i = 0; i < c->nfields && !way; i++) if ((c->fields[i]->is_base || c->fields[i]->anon) && holds(c->fields[i]->t->cls, d->field->cls)) way = c->fields[i]; if (!way) break; off += way->off; c = way->t->cls; }
                off += d->field->off; t = d->field->t;
                p++;
                while (kind() == P_LBR) { p++; const int64_t i = constant(); expect(P_RBR, "expected ']'"); if (t->k != TY_ARRAY) return wrong(p, "this is not an array"); t = t->base; off += (uint64_t)i * size_of(t); }
                if (!accept(P_DOT)) break;
            }
            if (!bad() && p != end) return wrong(p, "expected ')'");
            p = end + 1;
            return int_ex((int64_t)off, basic[TY_ULONG], tok);
        }
        if (is("__builtin_types_compatible_p")) { p++; Type* a = type_id_(); expect(P_COMMA, "expected ','"); Type* c = type_id_(); p = end + 1; return int_ex(a->unq == c->unq, basic[TY_INT], tok); }
        if (is("__builtin_va_arg")) {
            p++;
            e->a = assignment();
            expect(P_COMMA, "expected ','");
            Type* t = type_id_();
            if (!bad() && p != end) return wrong(p, "expected ')'");
            p = end + 1;
            if (bad()) return error(tok);
            if (by_pointer(t) || t->k == TY_ARRAY) return wrong(tok, "gpucc cannot get this type from '...'");
            e->t = e->t2 = t->unq;
            return e;
        }
        List<Expr*> l{};
        argument_list(l);
        if (bad()) return error(tok);
        e->list = l.p; e->n = l.n;
        auto need = [&](uint32_t k) { if (l.n != k) fail(tok, "wrong number of arguments for", n); return l.n == k; };
        if (is("__builtin_va_start") || is("__builtin_va_copy")) { need(2); return e; }
        if (is("__builtin_va_end")) { need(1); return e; }
        if (is("__builtin_constant_p")) { if (!need(1)) return error(tok); int64_t v; return int_ex(constant_try(l.p[0], v), basic[TY_INT], tok); }
        if (is("__builtin_is_constant_evaluated") || is("__builtin_gpucc_device")) { e->t = basic[TY_BOOL]; return e; }
        if (is("__builtin_addressof")) return need(1) ? address(l.p[0]) : error(tok);
        if (is("__atomic_thread_fence")) { if (need(1)) l.p[0] = rv(l.p[0]); return e; }
        if (n->s[2] == 'b') {   // overflow
            if (!need(3)) return error(tok);
            for (uint32_t i = 0; i < 3; i++) l.p[i] = scalar(l.p[i]);
            if (!bad() && (!whole_type(l.p[0]->t) || !whole_type(l.p[1]->t) || l.p[2]->t->k != TY_PTR)) return wrong(tok, "wrong arguments for", n);
            e->t = basic[TY_BOOL];
            return e;
        }
        if (is("__gpucc_atomic")) {   // what the macros of this compiler make of the functions below, see gen_atomic_op
            const int64_t op = l.n && l.p[0]->k == E_INT ? l.p[0]->v : 2;
            if (op == 2) return e;
            if (l.n < 2) return wrong(tok, "too few arguments for an atomic function");
            for (uint32_t i = 1; i < l.n; i++) if (i == 1 || (op == 3 && i == 2)) l.p[i] = scalar(l.p[i]);
            if (bad()) return error(tok);
            if (l.p[1]->t->k != TY_PTR) return wrong(tok, "the first argument of an atomic function has to be a pointer");
            Type* t = l.p[1]->t->base->unq;
            if (!is_scalar(t)) return wrong(tok, "this type cannot be atomic");
            for (uint32_t i = op == 3 ? 3 : 2; i < l.n && !bad(); i++) l.p[i] = op == 6 && i == 3 ? rv(l.p[i]) : cast(rv(l.p[i]), t->k == TY_PTR && l.p[i]->t->k != TY_PTR ? basic[TY_LONG] : t);
            e->t = op == 3 || op == 5 ? basic[TY_BOOL] : op == 6 ? basic[TY_VOID] : t;
            return e;
        }
        // atomic functions: the type is what the first argument points to
        if (!l.n) return wrong(tok, "too few arguments for", n);
        l.p[0] = scalar(l.p[0]);
        if (bad()) return error(tok);
        if (l.p[0]->t->k != TY_PTR) return wrong(tok, "the first argument has to be a pointer:", n);
        Type* t = l.p[0]->t->base->unq;
        if (!is_scalar(t)) return wrong(tok, "this type cannot be atomic");
        const bool cx = is("__atomic_compare_exchange_n");
        for (uint32_t i = 1; i < l.n && !bad(); i++) {
            const bool value = n->s[2] == 's' ? true : cx ? i == 2 : i == 1 && !is("__atomic_load_n");
            l.p[i] = value ? cast(rv(l.p[i]), t->k == TY_PTR && l.p[i]->t->k != TY_PTR ? basic[TY_LONG] : t) : scalar(l.p[i]);
        }
        e->t = is("__sync_bool_compare_and_swap") || cx ? basic[TY_BOOL] : is("__sync_lock_release") || is("__atomic_store_n") ? basic[TY_VOID] : t;
        return e;
    }
