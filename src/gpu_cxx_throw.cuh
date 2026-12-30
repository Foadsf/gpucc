// Part of cxx::Compiler (gpu_cxx.cuh): exceptions.
//
// The C code of a function has three things for them, which the code generator and host_eh.hpp know:
//   * `__gpucc_eh_mark(n);` in front of a statement that may throw: from here on the region n
//   * behind the last return, the landing pads. `__gpucc_eh_land(_ep, _es);` takes what the unwinder gives them, the
//     exception and the number of the type that fits. Then come the destructors, from the inside to the outside, and
//     at the end `goto` to a `catch` or _Unwind_Resume.
//   * behind the function, an array in the section .gpucc_eh with the regions, their landing pads and the types
// What has to be cleaned up at a place is a chain of nodes; each node has its code once, and goes on with the next one.
// The parts of an expression are cleaned up only if a flag says that they are there: a region is a whole statement.

    enum NodeKind : uint8_t { N_VAR, N_TEMP, N_PARTS, N_FREE, N_EXCEPTION, N_MEMBER, N_SELF, N_GUARD, N_CAUGHT, N_TRY };
    struct Node {
        uint8_t  k;
        bool     pad, code;      // has a landing pad; is written
        uint32_t id, id2, mark;  // mark: number of the flag or the count
        uint32_t mark2;          // of the landing pad
        Node    *up, *made;      // the next one outwards; the one made before
        Var*     v;
        Type*    t;
        Field*   f;
        Expr*    e;
        Stmt*    handlers;
        uint32_t act[2];         // its first action, without and with a cleanup before; 0 not known yet, else + 1
    };
    struct Region { uint32_t mark; Node* at; bool drop, none; };
    struct Open { int32_t region, before; uint32_t from, from_before; };
    bool         no_exceptions;  // -fno-exceptions
    bool         eh_on;          // in the code of a function, not in what runs before main
    bool         eh_quiet;       // this function never lets an exception out
    Node*        at_node;        // what is there now
    Node*        nodes;          // all of this function
    int32_t      open_region, last_region;   // that of the statement being written; the one in effect here, or -1
    uint32_t     open_from;      // its first part
    uint32_t     next_mark;
    List<Region> regions;
    List<Node*>  parts;          // of the statement being written
    List<uint64_t> actions;
    List<Name*>  caught;         // types, null for `catch (...)`

    __device__ __noinline__ Node* node(uint8_t k) {
        Node* n = make<Node>();
        n->k = k; n->id = ++next_id; n->up = at_node; n->made = nodes;
        nodes = n;
        return n;
    }
    __device__ Node* enter(Node* n) { n->up = at_node; at_node = n; return n; }
    __device__ Node* part(uint8_t k) { Node* n = node(k); push(parts, n); return n; }

    // ---- what may throw
    __device__ __noinline__ bool nothrow(Func* f) {
        if (f->throws_known) return f->throws_known != 2;   // 1 no, 2 yes, 3 being looked for: a function that calls itself
        f->throws_known = 3;
        bool ok = f->no_throw;
        if (f->nothrow_at) ok = nothrow_word(f);
        else if (f->kind == F_OP && (f->op == K_DELETE || f->op == K_VOID)) ok = true;
        else if (!f->no_throw && f->kind == F_DTOR) {
            ok = true;
            if (f->cls) for (uint32_t i = 0; i < f->cls->nfields && ok; i++) ok = nothrow_dtor(f->cls->fields[i]->t);
        } else if (f->synth && f->synth != SY_INVOKER) {
            if (!f->code) synthesize(f);
            ok = !(f->ret_expr && throws(f->ret_expr)) && !throws(f->code);
            for (uint32_t i = 0; i < f->nctor_inits && ok; i++) ok = !f->ctor_inits[i] || !throws(f->ctor_inits[i]);
        } else if (f->synth == SY_INVOKER) ok = nothrow(f->outer);
        f->throws_known = ok ? 1 : 2;
        return ok;
    }
    __device__ __noinline__ bool nothrow_dtor(Type* t) {
        while (t->k == TY_ARRAY) t = t->base;
        return t->k != TY_CLASS || trivial_dtor(t) || nothrow(dtor_of(t->cls));
    }
    // noexcept(...) behind a function; the names in it are those of the class when it is complete, and the parameters
    __device__ __noinline__ bool nothrow_word(Func* f) {
        const State s = save();
        const int un = unevaluated;
        go_to(f->nothrow_at, new_scope(S_BLOCK, f->def_scope));
        fn = f;
        sc->fn = f;
        for (uint32_t i = 0; i < f->nparams; i++) if (f->params[i].name && !f->params[i].pack && !find(sc, f->params[i].name)) declare(sc, f->params[i].name, D_VAR, f->params[i].tok)->var = param_var(f, f->params[i]);
        const uint32_t tok = p, end = match[p];
        p++;
        unevaluated++;
        Expr* e = conditional();
        const int64_t v = bad() ? 0 : truth_constant(e, tok);
        if (!bad() && p != end) fail("expected ')'");
        unevaluated = un;
        const bool fl = failed;
        restore(s);
        failed = failed || fl;
        return v != 0;
    }
    __device__ __noinline__ bool throws(Stmt* s) {
        for (; s; s = s->next) {
            if ((s->e && throws(s->e)) || (s->e2 && throws(s->e2)) || (s->var && s->var->e && throws(s->var->e)) || throws(s->a) || throws(s->b)) return true;
            if (s->var && !is_ref(s->var->t) && !nothrow_dtor(s->var->t)) return true;
        }
        return false;
    }
    __device__ __noinline__ bool throws(Expr* e) {
        Deeper deeper(this);
        if (bad()) return false;
        switch (e->k) {
            case E_THROW: case E_STMTS: case E_DEFER: return true;
            case E_CALL: if (!e->fn || !nothrow(e->fn)) return true; break;
            case E_CTOR: if (!e->fn || !nothrow(e->fn)) return true; break;
            case E_NEW: if (!nothrow(e->fn)) return true; break;
            case E_DELETE: if ((e->flag && !nothrow_dtor(e->t2)) || !nothrow(e->fn)) return true; break;
            case E_DYNAMIC: if (e->flag) return true; break;
            case E_TYPEID: if (e->a) return true; break;
            default: break;
        }
        if (e->t && e->t->k == TY_CLASS && !e->vc && !nothrow_dtor(e->t)) return true;
        if ((e->a && throws(e->a)) || (e->b && throws(e->b)) || (e->c && throws(e->c))) return true;
        for (uint32_t i = 0; i < e->n && e->list; i++) if (e->list[i] && throws(e->list[i])) return true;
        return false;
    }

    // ---- regions
    // \1n; and \2n; stand for the mark of region n as a statement and in front of an expression, until the function is
    // complete: most functions do not need any.
    __device__ void mark(int32_t r, char how = 1) { if (r >= 0) { wc(how); wu((uint64_t)r); wc(';'); } }
    __device__ __noinline__ Open open(bool may, char how = 1) {
        Open q;
        q.region = -1; q.before = open_region; q.from = parts.n; q.from_before = open_from;
        open_from = parts.n;
        if (eh_on && may) {
            Region r{};
            q.region = (int32_t)regions.n;
            push(regions, r);
            mark(q.region, how);
        }
        open_region = q.region;
        return q;
    }
    __device__ __noinline__ Node* with_parts(uint32_t from) {   // the parts so far, on top of the rest
        Node* n = at_node;
        for (uint32_t i = from; i < parts.n; i++) { parts.p[i]->up = n; n = parts.p[i]; }
        return n;
    }
    __device__ __noinline__ void close(Open q) {
        open_region = q.before; open_from = q.from_before;
        if (q.region < 0) { parts.n = q.from; return; }
        Region& r = regions.p[q.region];
        r.at = with_parts(q.from);
        parts.n = q.from;
        if (last_region >= 0 && regions.p[last_region].at == r.at) { r.drop = true; return; }
        last_region = q.region;
    }

    // ---- objects that are not complete yet
    // Behind the code that makes one of the parts of an object at a place, if something later may throw
    __device__ __noinline__ Node* parts_of(Type* t) {
        while (t->k == TY_ARRAY) t = t->base;
        const uint32_t id = new_temp(ptr(t));
        Buf* was = o;
        o = temps_to;
        const uint32_t n = ++next_id;
        w("unsigned long _n"); wu(n); w("=0;");
        o = was;
        Node* q = part(N_PARTS);
        q->id2 = id; q->mark = n; q->t = t;
        return q;
    }
    __device__ __noinline__ uint32_t flag() {
        const uint32_t n = ++next_id;
        Buf* was = o;
        o = temps_to;
        w("unsigned long _n"); wu(n); w("=0;");
        o = was;
        return n;
    }
    __device__ static uint64_t objects_in(Type* t) { uint64_t n = 1; while (t->k == TY_ARRAY) { n *= (uint64_t)t->n; t = t->base; } return n; }
    __device__ __noinline__ bool cleans(Type* t) { return eh_on && open_region >= 0 && !is_ref(t) && !trivial_dtor(t); }
    // At place `at` there are `of` objects now
    __device__ __noinline__ Node* part_done(Place* at, Type* t) {
        Node* q = parts_of(t);
        w(",_t"); wu(q->id2); w("=("); type(ptr(q->t)); w(")&"); place(at); w(",_n"); wu(q->mark); wc('='); wu(objects_in(t));
        return q;
    }
    __device__ void parts_over(Node* q) { w(",_n"); wu(q->mark); w("=0"); }

    // ---- throw
    __device__ __noinline__ Expr* throw_expr() {
        const uint32_t tok = p;
        p++;
        if (no_exceptions) return wrong(tok, "exceptions are switched off by -fno-exceptions");
        Expr* e = ex(E_THROW, basic[TY_VOID], 0, tok);
        const uint8_t k = kind();
        if (k == P_SEMI || k == P_COMMA || k == P_RPAR || k == P_COLON || k == P_RBR || k == P_RBC) return e;
        Expr* v = assignment();
        if (bad()) return error(tok);
        if (v->k == E_LIST) return wrong(tok, "a list cannot be thrown");
        if (v->t->k == TY_CLASS) {
            if (v->k == E_VAR && v->vc == 1 && !v->var->is_static && v->var->fn == fn && fn && !(v->t->cv & CV_VOLATILE) && !trivial_copy(v->t)) { Expr* m = make<Expr>(); *m = *v; m->vc = 2; v = m; }
            complete(v->t->cls);
        } else v = rv(v);
        if (bad()) return error(tok);
        Type* t = v->t->unq;
        if (is_void(t)) return wrong(tok, "this has no value that can be thrown");
        if (t->k == TY_CLASS && !t->cls->complete) return wrong(tok, "this class is not complete");
        if (t->k == TY_PTR && t->base->k == TY_CLASS && !t->base->cls->complete) complete(t->base->cls);
        e->a = convert(v, t);
        return bad() ? error(tok) : e;
    }
    __device__ __noinline__ void throw_c(Expr* e) {
        if (not_in_kernel(e->tok, "`throw`: there are no exceptions on a device")) return;
        if (!e->a) { runtime("__cxa_rethrow", "__attribute__((noreturn)) void ", "(void)"); w("__cxa_rethrow()"); return; }
        Type* t = e->a->t->unq;
        runtime("__cxa_allocate_exception", "void* ", "(unsigned long)");
        runtime("__cxa_throw", "__attribute__((noreturn)) void ", "(void*,void*,void(*)(void*))");
        need_type(t, true);
        const uint32_t id = new_temp(ptr(t));
        w("({_t"); wu(id); w("=(void*)__cxa_allocate_exception("); wu(size_of(t)); w(");");
        Place q{};
        q.k = PL_PTR; q.i = id;
        const bool may = eh_on && open_region >= 0 && throws(e->a);
        uint32_t f = 0;
        if (may) { f = flag(); w("_n"); wu(f); w("=1;"); }
        put(&q, e->a);
        wc(';');
        if (may) { runtime("__cxa_free_exception", "void ", "(void*)"); Node* n = part(N_EXCEPTION); n->id2 = id; n->mark = f; w("_n"); wu(f); w("=0;"); }
        Name* info = type_info(t);
        w("__cxa_throw(_t"); wu(id); w(",(void*)&"); wn(info); wc(',');
        if (t->k == TY_CLASS && !trivial_dtor(t)) { Func* d = dtor_of(t->cls); use(d); w("(void(*)(void*))"); wn(link_name(d)); } else w("(void(*)(void*))0");
        w(");})");
    }
    // `throw` where C needs a value of type t
    __device__ __noinline__ void throw_as(Expr* e, Type* t, bool address) {
        w("({"); throw_c(e); wc(';');
        if (address || is_ref(t)) { wc('('); type(ptr(is_ref(t) ? t->base : t)); w(")0;"); }
        else if (t->k == TY_CLASS) { need_type(t, true); w("*("); type(ptr(t)); w(")0;"); }
        else { wc('('); type(t); w(")0;"); }
        w("})");
    }

    // ---- try and catch
    __device__ __noinline__ Stmt* try_statement() {   // at `try`
        const uint32_t tok = p;
        if (no_exceptions) { fail(tok, "exceptions are switched off by -fno-exceptions"); return nullptr; }
        p++;
        if (kind() != P_LBC) { fail("expected '{'"); return nullptr; }
        Stmt* s = st(ST_TRY, tok);
        s->a = block();
        if (!bad()) handlers(s);
        return s;
    }
    __device__ __noinline__ void handlers(Stmt* s) {
        if (kind() != K_CATCH) { fail("expected 'catch'"); return; }
        List<Stmt*> l{};
        while (kind() == K_CATCH && !bad()) {
            Stmt* h = st(ST_CATCH, p);
            p++;
            if (kind() != P_LPAR) { fail("expected '('"); return; }
            const uint32_t end = match[p];
            Scope* was = sc;
            sc = new_scope(S_BLOCK, sc);
            p++;
            if (kind() == P_ELL) {
                p++;
                if (kind_at(end + 1) == P_LBC && kind_at(match[end + 1] + 1) == K_CATCH) { fail(h->tok, "'catch (...)' has to be the last one"); return; }
            } else {
                Declr d{};
                const uint32_t at = p;
                parameters(d);
                if (bad()) return;
                if (d.nparams != 1 || d.params[0].def || (d.t && d.t->variadic)) { fail(at, "expected one declaration"); return; }
                caught_object(h, d.params[0], at);
                if (bad()) return;
                p = end;
            }
            if (p != end) { fail("expected ')'"); return; }
            p = end + 1;
            if (kind() != P_LBC) { fail("expected '{'"); return; }
            h->a = block(true);
            sc = was;
            push(l, h);
        }
        s->b = chain(l, s->tok)->a;
    }
    __device__ __noinline__ void caught_object(Stmt* h, Param& q, uint32_t tok) {
        Type* t = q.t;
        if (t->k == TY_RREF) { fail(tok, "an exception cannot be caught by an rvalue reference"); return; }
        Type* b = (is_ref(t) ? t->base : t)->unq;
        if (b->k == TY_CLASS) { complete(b->cls); if (!b->cls->complete) { fail(tok, "this class is not complete"); return; } if (!is_ref(t) && b->cls->abstract) { fail(tok, "this class is abstract:", b->cls->name); return; } }
        else if (is_void(b) || b->k == TY_FUNC || b->k == TY_ARRAY) { fail(tok, "gpucc cannot catch this type"); return; }
        // the unwinder gives the address of the object, but a pointer itself
        const bool direct = b->k == TY_PTR;
        Var* x = new_var(intern("caught"), direct ? b : lref(b), tok);
        x->no_name = x->checked = true;
        h->var = x;
        if (!q.name && (is_ref(t) || b->k != TY_CLASS || trivial_copy(b))) return;
        Var* v = new_var(q.name ? q.name : intern("caught"), t, q.tok ? q.tok : tok);
        v->checked = true; v->no_name = !q.name;
        Expr* from = var_ex(x, tok);
        v->e = is_ref(t) ? bind_ref(from, t) : convert(from, t->unq);
        if (q.name) declare(sc, q.name, D_VAR, v->tok)->var = v;
        h->init = st(ST_VAR, tok);
        h->init->var = v;
        h->lo = !is_ref(t) && b->k == TY_CLASS && !trivial_copy(b);
    }
    // ---- jumps: they may leave a `try` block, but not enter it
    struct Jump { Name* name; Node* in; uint32_t tok; bool label; };
    List<Jump> jumps;
    bool in_ctor_handler;
    __device__ __noinline__ Node* in_try() { for (Node* n = at_node; n; n = n->up) if (n->k == N_TRY) return n; return nullptr; }
    __device__ __noinline__ void check_jumps() {
        for (uint32_t i = 0; i < jumps.n; i++) {
            if (jumps.p[i].label) continue;
            for (uint32_t k = 0; k < jumps.n; k++) {
                if (!jumps.p[k].label || jumps.p[k].name != jumps.p[i].name || !jumps.p[k].in) continue;
                Node* n = jumps.p[i].in;
                while (n && n != jumps.p[k].in) n = n->up;
                if (!n) { fail(jumps.p[i].tok, "this jumps into a 'try' block:", jumps.p[i].name); return; }
            }
        }
    }
    __device__ __noinline__ void try_c(Stmt* s) {
        if (!eh_on) { fail(s->tok, "gpucc knows 'try' only inside functions"); return; }
        Node* n = node(N_TRY);
        begin_try(n, s);
        block_c(s->a);
        end_try(n, false);
    }
    __device__ __noinline__ void begin_try(Node* n, Stmt* s) {
        n->handlers = s->b;
        uint32_t i = 0;
        for (Stmt* h = s->b; h; h = h->next) h->n = ++i;
        enter(n);
        last_region = -1;
    }
    __device__ __noinline__ void end_try(Node* n, bool rethrow) {
        in_ctor_handler = rethrow && writing->kind == F_CTOR;
        at_node = n->up;
        w("goto _a"); wu(n->id); w(";\n");
        runtime("__cxa_begin_catch", "void* ", "(void*)");
        runtime("__cxa_end_catch", "void ", "(void)");
        uses_alloca_try = true;
        for (Stmt* h = n->handlers; h && !bad(); h = h->next) {
            w("_h"); wu(n->id); wc('_'); wu(h->n); w(":;\n{\n");
            last_region = -1;
            const uint32_t base = live.n;
            if (h->lo) runtime("__cxa_get_exception_ptr", "void* ", "(void*)");
            if (h->var) { need_type(h->var->t, false); declare_c(h->var->t, link_name(h->var), nullptr, 0); wc('='); }
            w(h->lo ? "(void*)__cxa_get_exception_ptr(_ep);\n" : "(void*)__cxa_begin_catch(_ep);\n");
            Node* c = node(N_CAUGHT);
            Live entry{};
            entry.up = at_node; entry.may = !h->var || (h->var->t->k == TY_LREF && !nothrow_dtor(h->var->t->base));
            if (h->lo) {   // if this copy throws, the program ends
                const uint32_t from = regions.n;
                var_c(h->init->var);
                for (uint32_t i = from; i < regions.n; i++) { regions.p[i].none = true; regions.p[i].drop = false; }
                last_region = -1;
                w("__cxa_begin_catch(_ep);\n");
                if (live.n > base) {   // the exception ends after the variable
                    Live v = live.p[base];
                    live.p[base] = entry;
                    c->up = entry.up; at_node = c;
                    Node* q = node(N_VAR);
                    q->v = v.v;
                    v.up = c;
                    enter(q);
                    push(live, v);
                } else { push(live, entry); enter(c); }
            } else {
                push(live, entry);
                enter(c);
                if (h->init) var_c(h->init->var);
            }
            block_c(h->a);
            if (rethrow) { runtime("__cxa_rethrow", "__attribute__((noreturn)) void ", "(void)"); const Open q = open(true); w("__cxa_rethrow();\n"); close(q); }
            else leave_scope(base);
            live.n = base;
            at_node = n->up;
            w("}\n");
            if (h->next) { w("goto _a"); wu(n->id); w(";\n"); }
        }
        w("_a"); wu(n->id); w(":;\n");
        last_region = -1;
    }
    bool uses_alloca_try;
    uint32_t alloca_at;          // the last use of alloca in this function

    // ---- the end of a function
    __device__ __noinline__ uint32_t action(int32_t type_no, uint32_t next) {   // counts from 1
        for (uint32_t i = 0; i < actions.n; i++) if (actions.p[i] == ((uint64_t)(uint32_t)type_no | (uint64_t)next << 32)) return i + 1;
        push(actions, (uint64_t)(uint32_t)type_no | (uint64_t)next << 32);
        return actions.n;
    }
    __device__ __noinline__ uint32_t type_no(Name* info) {
        for (uint32_t i = 0; i < caught.n; i++) if (caught.p[i] == info) return i + 1;
        push(caught, info);
        return caught.n;
    }
    __device__ Name* caught_type(Stmt* h) { Type* t = h->var->t; return type_info((is_ref(t) ? t->base : t)->unq); }
    __device__ __noinline__ uint32_t actions_of(Node* n, bool clean) {
        if (!n) return eh_quiet ? action((int32_t)type_no(nullptr), 0) : clean ? action(0, 0) : 0;
        if (n->act[clean]) return n->act[clean] - 1;
        uint32_t a;
        if (n->k != N_TRY) a = actions_of(n->up, true);
        else {
            uint32_t count = 0;
            for (Stmt* h = n->handlers; h; h = h->next) count++;
            Stmt** l = make<Stmt*>(count + 1);
            count = 0;
            bool all = false;
            for (Stmt* h = n->handlers; h; h = h->next) { l[count++] = h; all = all || !h->var; }
            a = all ? 0 : actions_of(n->up, clean);
            while (count) { Stmt* h = l[--count]; a = action((int32_t)type_no(h->var ? caught_type(h) : nullptr), a); }
        }
        n->act[clean] = a + 1;
        return a;
    }
    __device__ __noinline__ bool caught_inside(Node* n) { for (; n; n = n->up) if (n->k == N_TRY) return true; return false; }
    __device__ __noinline__ void delete_part(Node* n) {   // the memory of a `new` whose constructor threw
        Expr* e = n->e;
        Func* d = e->fn2;
        use(d);
        wn(link_name(d)); w("((void*)");
        if (e->flag) { const uint64_t cookie = align_of(e->t2) > 8 ? align_of(e->t2) : 8; w("((char*)_t"); wu(n->id2); wc('-'); wu(cookie); wc(')'); } else { w("_t"); wu(n->id2); }
        if (e->n > 1 && d->t->nargs == e->n) for (uint32_t i = 1; i < e->n; i++) { w(",_t"); wu(e->ids[i]); }
        else if (d->t->nargs > 1) { wc(','); if (e->flag) { wu(align_of(e->t2) > 8 ? align_of(e->t2) : 8); wc('+'); w("((unsigned long*)_t"); wu(n->id2); w(")[-1]*"); wu(size_of(n->t)); } else wu(size_of(e->t2)); }
        w(");");
    }
    __device__ __noinline__ void node_c(Node* n, Func* f) {
        switch (n->k) {
            case N_VAR: destroy_c(n->v); return;
            case N_TEMP: { Func* d = dtor_of(n->t->cls); use(d); w("if(_d"); wu(n->id2); w("){_d"); wu(n->id2); w("=0;"); wn(link_name(d)); w("(&_t"); wu(n->id2); w(");}\n"); return; }
            case N_PARTS: { Func* d = dtor_of(n->t->cls); use(d); w("while(_n"); wu(n->mark); wc(')'); wn(link_name(d)); w("(_t"); wu(n->id2); w("+--_n"); wu(n->mark); w(");\n"); return; }
            case N_FREE: w("if(_n"); wu(n->mark); w("){_n"); wu(n->mark); w("=0;"); delete_part(n); w("}\n"); return;
            case N_EXCEPTION: w("if(_n"); wu(n->mark); w("){_n"); wu(n->mark); w("=0;__cxa_free_exception(_t"); wu(n->id2); w(");}\n"); return;
            case N_MEMBER: destroy_member(f, n->f); return;
            case N_SELF: { Func* d = dtor_of(f->cls); use(d); wn(link_name(d)); wc('('); wn(link_name(this_var(f))); w(");\n"); return; }
            case N_GUARD: w("__cxa_guard_abort(&"); wn(link_name(n->v)); w("_guard);\n"); return;
            case N_CAUGHT: w("__cxa_end_catch();\n"); return;
            default: {
                for (Stmt* h = n->handlers; h; h = h->next) {
                    if (h->var) { w("if(_es=="); wu(type_no(caught_type(h))); wc(')'); }
                    w("goto _h"); wu(n->id); wc('_'); wu(h->n); w(";\n");
                    if (!h->var) return;
                }
                return;
            }
        }
    }
    // Adds the landing pads to the code of a function; false if it does not need any
    __device__ __noinline__ bool landing_pads(Func* f) {
        bool any = false;
        for (uint32_t i = 0; i < regions.n; i++) {
            Region& r = regions.p[i];
            if (r.drop) continue;
            if (!r.none && eh_quiet && !caught_inside(r.at)) r.none = true;
            if (r.none || !r.at) continue;
            any = true;
            r.at->pad = true;
            for (Node* n = r.at; n && !n->code && !(eh_quiet && !caught_inside(n)); n = n->up) n->code = true;
        }
        if (!any) return false;
        if (alloca_at && uses_alloca_try) { fail(alloca_at, "gpucc does not know alloca in a function with 'try'"); return true; }
        Type* t = f->t->base;
        if (is_void(t) || f->kind == F_CTOR || f->kind == F_DTOR) w("return;\n");
        else if (by_pointer(t)) w("return _r;\n");
        else if (t->k == TY_CLASS) { w("{"); declare_c(t->unq, nullptr, nullptr, ++next_id); w(";return _t"); wu(next_id); w(";}\n"); }
        else { w("return ("); type(t); w(")0;\n"); }
        // a destructor that throws here ends the program
        const int32_t none = (int32_t)regions.n;
        { Region r{}; r.none = true; push(regions, r); }
        for (Node* n = nodes; n && !bad(); n = n->made) {   // from the inside to the outside
            if (!n->code) continue;
            if (n->pad) { n->mark2 = ++next_mark; w("_p"); wu(n->id); w(":;__gpucc_eh_mark("); wu(n->mark2); w(");__gpucc_eh_land(_ep,_es);"); mark(none); wc('\n'); }
            w("_c"); wu(n->id); w(":;\n");
            node_c(n, f);
            w("goto _c"); if (n->up && n->up->code) wu(n->up->id); else wc('0'); w(";\n");   // nothing is destroyed before the program ends
        }
        w("_c0:;");
        if (eh_quiet) { runtime("__cxa_begin_catch", "void* ", "(void*)"); runtime("_ZSt9terminatev", "__attribute__((noreturn)) void ", "(void)"); w("__cxa_begin_catch(_ep);_ZSt9terminatev();\n"); }
        else { runtime("_Unwind_Resume", "__attribute__((noreturn)) void ", "(void*)"); push(regions, Region{}); mark((int32_t)regions.n - 1); w("_Unwind_Resume(_ep);\n"); }
        return true;
    }
    // The code of a function, with the marks if it has a table
    __device__ __noinline__ void marked(const Buf& b, bool table, bool pads) {
        uint64_t from = 0;
        bool one = table && !pads;   // a function that ends the program if something is thrown is not put into another one
        for (uint64_t i = 0; i < b.n; i++) {
            const char how = b.p[i];
            if (how != 1 && how != 2) continue;
            ws(b.p + from, (uint32_t)(i - from));
            uint32_t r = 0;
            for (i++; b.p[i] != ';'; i++) r = r * 10 + (uint32_t)(b.p[i] - '0');
            from = i + 1;
            Region& q = regions.p[r];
            if (!table || (pads ? q.drop : !one)) continue;
            one = false;
            if (!q.mark) q.mark = ++next_mark;
            w(how == 1 ? "__gpucc_eh_mark(" : "({__gpucc_eh_mark("); wu(q.mark); w(how == 1 ? ");" : ");0;}),");
        }
        ws(b.p + from, (uint32_t)(b.n - from));
    }
    __device__ __noinline__ void table_c(Func* f, bool pads) {
        // actions and types first: they count what they find
        const uint32_t n = pads ? regions.n : 0;
        for (uint32_t i = 0; i < n; i++) if (regions.p[i].mark && regions.p[i].at && !regions.p[i].none) actions_of(regions.p[i].at, false);
        uint32_t count = 0;
        for (uint32_t i = 0; i < n; i++) count += regions.p[i].mark != 0;
        w("static const void*const _eh"); wu(++next_id); w("[] __attribute__((section(\".gpucc_eh\"),used))={(void*)"); wn(link_name(f));
        word_c(count); word_c(actions.n); word_c(caught.n);
        for (uint32_t i = 0; i < n; i++) {
            const Region& r = regions.p[i];
            if (!r.mark) continue;
            word_c(r.mark | (uint64_t)(r.none ? 0xffffffffu : r.at ? r.at->mark2 : 0u) << 32);
            word_c(r.none || !r.at ? 0 : actions_of(r.at, false));
        }
        for (uint32_t i = 0; i < actions.n; i++) word_c(actions.p[i]);
        for (uint32_t i = 0; i < caught.n; i++) if (caught.p[i]) { w(",&"); wn(caught.p[i]); } else w(",0");
        w("};\n");
    }
    __device__ void word_c(uint64_t v) { w(",(void*)"); wu(v); w("UL"); }
