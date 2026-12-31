    // Included inside struct Compiler of gpu_cxx.cuh: statements, function bodies, initial values and lambdas.

    __device__ __noinline__ Stmt* st(uint8_t k, uint32_t tok, Expr* e = nullptr) { Stmt* s = make<Stmt>(); s->k = k; s->tok = tok; s->e = e; return s; }
    __device__ __noinline__ Stmt* chain(List<Stmt*>& l, uint32_t tok) {
        Stmt* b = st(ST_BLOCK, tok);
        Stmt* last = nullptr;
        for (uint32_t i = 0; i < l.n; i++) { if (last) last->next = l.p[i]; else b->a = l.p[i]; last = l.p[i]; while (last->next) last = last->next; }
        return b;
    }
    __device__ __noinline__ Stmt* block(bool same = false) {   // at {; `same`: the names in it are beside those of the scope around it
        const uint32_t tok = p, end = match[p];
        p++;
        Scope* was = sc;
        if (!same) sc = new_scope(S_BLOCK, sc);
        List<Stmt*> l{};
        while (p < end && !bad()) statement(l);
        sc = was;
        if (!bad()) p = end + 1;
        return chain(l, tok);
    }
    __device__ __noinline__ Stmt* one() {   // the statement of an if or a loop, with its own scope
        const uint32_t tok = p;
        if (kind() == P_LBC) return block();
        Scope* was = sc;
        sc = new_scope(S_BLOCK, sc);
        List<Stmt*> l{};
        statement(l);
        sc = was;
        return chain(l, tok);
    }
    // Over one statement without reading it: the other branch of `if constexpr`
    __device__ __noinline__ void skip_statement() {
        Deeper d(this);
        while (kind() == P_LBR && kind(1) == P_LBR) skip();
        switch (kind()) {
            case P_LBC: skip(); return;
            case K_IF: p++; accept(K_CONSTEXPR); if (kind() == P_LPAR) skip(); skip_statement(); if (accept(K_ELSE)) skip_statement(); return;
            case K_FOR: case K_WHILE: case K_SWITCH: p++; if (kind() == P_LPAR) skip(); skip_statement(); return;
            case K_DO: p++; skip_statement(); if (accept(K_WHILE) && kind() == P_LPAR) skip(); semi(); return;
            default: break;
        }
        while (kind() != P_SEMI && kind() != T_EOF && kind() != P_RBC) skip();
        semi();
    }
    __device__ __noinline__ Expr* condition(List<Stmt*>& l) {   // an expression, or T x = value
        if (declaration_ahead()) {
            Specs s{};
            specifiers(s);
            Declr d{};
            if (bad() || !s.t) return error(p);
            const uint32_t tok = p;
            declarator(d, s.t);
            if (bad()) return error(tok);
            variable(s, d, tok, false, &l);
            if (bad()) return error(tok);
            return boolean(var_ex(l.p[l.n - 1]->var, tok));
        }
        return boolean(expression());
    }
    __device__ __noinline__ static bool has_semicolon(const Tok* t, uint32_t from, uint32_t to, const uint32_t* match) {
        for (uint32_t q = from; q < to; q++) { if (t[q].k == P_LPAR || t[q].k == P_LBR || t[q].k == P_LBC) q = match[q]; else if (t[q].k == P_SEMI) return true; }
        return false;
    }
    __device__ __noinline__ void statement(List<Stmt*>& l) {
        Deeper deeper(this);
        const uint32_t tok = p;
        if (++steps > 100000000u) { fail("this file is too large"); return; }
        while (kind() == P_LBR && kind(1) == P_LBR) { Attrs a{}; attributes(a); }
        switch (kind()) {
            case P_SEMI: p++; return;
            case P_LBC: push(l, block()); return;
            case T_ID:
                if (kind(1) == P_COLON) { Stmt* s = st(ST_LABEL, tok); s->name = toks[p].name; p += 2; push(l, s); if (kind() != P_RBC) statement(l); return; }
                break;
            case K_IF: {
                p++;
                const bool constant_if = accept(K_CONSTEXPR);
                if (kind() != P_LPAR) { fail("expected '('"); return; }
                const uint32_t end = match[p];
                p++;
                Scope* was = sc;
                sc = new_scope(S_BLOCK, sc);
                List<Stmt*> in{};
                if (has_semicolon(toks, p, end, match)) statement(in);
                Expr* c = condition(in);
                if (!bad() && p != end) fail("expected ')'");
                p = end + 1;
                if (bad()) return;
                if (constant_if) {
                    const int64_t v = constant_of(c, tok);
                    if (bad()) return;
                    if (v) in.p ? push(in, one()) : push(in, one()); else skip_statement();
                    if (accept(K_ELSE)) { if (!v) push(in, one()); else skip_statement(); }
                    sc = was;
                    push(l, chain(in, tok));
                    return;
                }
                Stmt* s = st(ST_IF, tok, c);
                s->a = one();
                if (accept(K_ELSE)) s->b = one();
                sc = was;
                if (in.n) { push(in, s); push(l, chain(in, tok)); } else push(l, s);
                return;
            }
            case K_WHILE: {
                p++;
                if (kind() != P_LPAR) { fail("expected '('"); return; }
                const uint32_t end = match[p];
                p++;
                Scope* was = sc;
                sc = new_scope(S_BLOCK, sc);
                List<Stmt*> in{};
                Expr* c = condition(in);
                if (!bad() && p != end) fail("expected ')'");
                p = end + 1;
                if (bad()) return;
                Stmt* s = st(ST_WHILE, tok, c);
                if (in.n) {   // a new variable each time
                    Stmt* q = st(ST_IF, tok, c);
                    q->a = one(); q->b = st(ST_BREAK, tok);
                    push(in, q);
                    s->e = int_ex(1, basic[TY_BOOL], tok);
                    s->a = chain(in, tok);
                } else s->a = one();
                sc = was;
                push(l, s);
                return;
            }
            case K_DO: {
                p++;
                Stmt* s = st(ST_DO, tok);
                s->a = one();
                expect(K_WHILE, "expected 'while'");
                expect(P_LPAR, "expected '('");
                s->e = boolean(expression());
                expect(P_RPAR, "expected ')'");
                semi();
                push(l, s);
                return;
            }
            case K_FOR: for_statement(l); return;
            case K_SWITCH: {
                p++;
                if (kind() != P_LPAR) { fail("expected '('"); return; }
                const uint32_t end = match[p];
                p++;
                Scope* was = sc;
                sc = new_scope(S_BLOCK, sc);
                List<Stmt*> in{};
                if (has_semicolon(toks, p, end, match)) statement(in);
                Expr* c;
                if (declaration_ahead()) { const uint32_t n = in.n; condition(in); if (bad()) return; c = var_ex(in.p[n]->var, tok); } else c = expression();
                c = scalar(c);
                if (!bad() && p != end) fail("expected ')'");
                p = end + 1;
                if (bad()) return;
                if (!is_int(c->t) && c->t->k != TY_ENUM) { fail(tok, "switch needs a whole number"); return; }
                c = cast(c, promoted(c->t));
                Type* before = switch_type;
                switch_type = c->t;
                Stmt* s = st(ST_SWITCH, tok, c);
                s->a = one();
                switch_type = before;
                sc = was;
                if (in.n) { push(in, s); push(l, chain(in, tok)); } else push(l, s);
                return;
            }
            case K_CASE: {
                p++;
                if (!switch_type) { fail(tok, "'case' without a switch"); return; }
                Stmt* s = st(ST_CASE, tok);
                Expr* e = convert(conditional(), switch_type);
                s->lo = s->hi = constant_of(e, tok);
                if (accept(P_ELL)) { e = convert(conditional(), switch_type); s->hi = constant_of(e, tok); }
                s->e = int_ex(s->lo, switch_type, tok); s->e2 = int_ex(s->hi, switch_type, tok);
                expect(P_COLON, "expected ':'");
                push(l, s);
                if (kind() != P_RBC) statement(l);
                return;
            }
            case K_DEFAULT:
                p++;
                if (!switch_type) { fail(tok, "'default' without a switch"); return; }
                expect(P_COLON, "expected ':'");
                push(l, st(ST_DEFAULT, tok));
                if (kind() != P_RBC) statement(l);
                return;
            case K_BREAK: p++; semi(); push(l, st(ST_BREAK, tok)); return;
            case K_CONTINUE: p++; semi(); push(l, st(ST_CONTINUE, tok)); return;
            case K_GOTO: {
                p++;
                if (kind() != T_ID) { fail("expected the name of a label"); return; }
                Stmt* s = st(ST_GOTO, tok);
                s->name = toks[p].name;
                p++;
                semi();
                push(l, s);
                return;
            }
            case K_RETURN: return_statement(l); return;
            case K_TRY: { Stmt* s = try_statement(); if (s) push(l, s); return; }
            case K_ASM: asm_statement(l); return;
            case K_USING: using_declaration(); return;
            case K_NAMESPACE: namespace_declaration(false); return;
            case K_STATIC_ASSERT: static_assertion(); return;
            default: break;
        }
        if (declaration_ahead()) { simple_declaration(&l); return; }
        Expr* e = expression();
        semi();
        if (e->k == E_OVERLOADS && !bad()) fail(tok, "expected a call:", e->name);
        if (e->k == E_BUILTIN && !e->flag) fail(tok, "expected a call:", e->name);
        push(l, st(ST_EXPR, tok, e));
    }
    Type* switch_type;
    __device__ __noinline__ void return_statement(List<Stmt*>& l) {
        const uint32_t tok = p;
        p++;
        Stmt* s = st(ST_RETURN, tok);
        if (!fn) { fail(tok, "'return' outside of a function"); return; }
        Expr* e = nullptr;
        if (kind() != P_SEMI) e = kind() == P_LBC ? list() : expression();
        semi();
        if (bad()) return;
        if (fn->auto_ret) {
            Type* t = e ? auto_type(fn->t->base, e) : basic[TY_VOID];
            if (bad()) return;
            fn->t = func_type(t, fn->t->args, fn->t->nargs, fn->t->variadic, fn->t->is_const_fn);
            fn->auto_ret = false;
        }
        Type* t = fn->t->base;
        if (!e) { if (!is_void(t) || fn->kind == F_CTOR) { if (!is_void(t)) fail(tok, "this function has to return a value:", fn->name); } }
        else if (is_void(t)) { if (e->k == E_LIST || !is_void(e->t)) fail(tok, "this function returns nothing:", fn->name); s->e = e; }
        else {
            // a local variable is moved
            if (t->k == TY_CLASS && e->k == E_VAR && e->vc == 1 && !e->var->is_static && e->var->fn == fn && e->t->k == TY_CLASS && !trivial_copy(e->t)) {
                Expr* m = make<Expr>(); *m = *e; m->vc = 2;
                if (rank(m, t) != C_NO) e = m;
            }
            s->e = convert(e, t);
        }
        push(l, s);
    }
    __device__ __noinline__ Type* decltype_of(Expr* e) {
        if (!e->paren && e->k == E_DEREF && e->a->k == E_VAR && is_ref(e->a->var->t)) return e->a->var->t;
        if (!e->paren && e->k == E_DEREF && e->a->k == E_MEMBER && is_ref(e->a->field->t)) return e->a->field->t;
        if (!e->paren && (e->k == E_VAR || e->k == E_MEMBER || e->k == E_FUNC)) return e->t;
        return e->vc == 1 ? lref(e->t) : e->vc == 2 ? rref(e->t) : e->t;
    }
    // The type for `auto` from the value; t is the declared type around it
    __device__ __noinline__ Type* auto_type(Type* t, Expr* e) {
        if (!bare_auto(t)) return t;
        if (t->k == TY_AUTO && t->tm) return class_for(t, &e, 1, e->tok);
        if (e->k == E_LIST) { if (e->n == 1 && t->k == TY_AUTO) return auto_type(t, e->list[0]); fail(e->tok, "'auto' needs one value"); return t; }
        if (e->k == E_OVERLOADS) { e = rv(e); if (bad()) return t; }
        if (t == t_auto_as_is) return decltype_of(e);
        if (t->k == TY_AUTO) { e = rv(e); if (is_void(e->t)) { if (fn && fn->auto_ret) return e->t; fail(e->tok, "a value is needed here, and this is void"); } return qual(e->t->unq, t->cv); }
        if (t->k == TY_LREF) return t->base->k == TY_AUTO ? lref(qual(e->t, t->base->cv)) : lref(auto_type(t->base, e));
        if (t->k == TY_RREF) return e->vc == 1 && t->base->k == TY_AUTO && !t->base->cv ? lref(e->t) : t->base->k == TY_AUTO ? rref(qual(e->t, t->base->cv)) : rref(auto_type(t->base, e));
        if (t->k == TY_PTR) {
            e = rv(e);
            if (e->t->k != TY_PTR) { fail(e->tok, "this is not a pointer"); return t; }
            Type* b = t->base->k == TY_AUTO ? qual(e->t->base, t->base->cv) : t->base;
            if (t->base->k == TY_PTR) { Expr d{}; d.k = E_VAR; d.t = e->t->base; d.vc = 0; d.tok = e->tok; b = auto_type(t->base, &d); }
            return qual(ptr(b), t->cv);
        }
        return t;
    }
    __device__ __noinline__ void for_statement(List<Stmt*>& l) {
        const uint32_t tok = p;
        p++;
        if (kind() != P_LPAR) { fail("expected '('"); return; }
        const uint32_t end = match[p];
        p++;
        Scope* was = sc;
        sc = new_scope(S_BLOCK, sc);
        List<Stmt*> in{};
        if (!has_semicolon(toks, p, end, match)) { range_for(in, end, tok); sc = was; push(l, chain(in, tok)); return; }
        if (kind() == P_SEMI) p++; else statement(in);
        Stmt* s = st(ST_FOR, tok);
        if (kind() != P_SEMI) s->e = boolean(expression());
        semi();
        if (p != end) s->e2 = expression();
        if (!bad() && p != end) fail("expected ')'");
        p = end + 1;
        if (bad()) return;
        s->a = one();
        sc = was;
        if (in.n) { push(in, s); push(l, chain(in, tok)); } else push(l, s);
    }
    __device__ __noinline__ Var* hidden(const char* name, Type* t, Expr* e, uint32_t tok, List<Stmt*>& l) {
        Var* v = new_var(intern(name), t, tok);
        v->e = e; v->checked = true; v->no_name = true;
        Stmt* s = st(ST_VAR, tok);
        s->var = v;
        push(l, s);
        extend(v);
        return v;
    }
    __device__ __noinline__ void range_for(List<Stmt*>& l, uint32_t end, uint32_t tok) {
        Specs s{};
        const uint32_t start = p;
        specifiers(s);
        if (bad() || !s.t) { if (!bad()) fail("expected a declaration"); return; }
        while (kind() != P_COLON && p < end) skip();
        if (p >= end) { fail(start, "expected ';' or ':'"); return; }
        p++;
        Expr* r = kind() == P_LBC ? list() : expression();
        if (!bad() && p != end) fail("expected ')'");
        if (bad()) return;
        if (r->k == E_LIST) { Type* t = list_type(r); if (bad()) return; r = from_list(r, t); if (bad()) return; }
        Type* rt = auto_type(rref(t_auto), r);
        Expr* o = var_ex(hidden("range", rt, bind_ref(r, rt), tok, l), tok);
        Expr *b, *e;
        if (o->t->k == TY_ARRAY) {
            b = rv(o);
            e = binary(P_PLUS, rv(o), int_ex(o->t->n, basic[TY_LONG], tok), tok);
        } else {
            if (o->t->k != TY_CLASS) { fail(tok, "this has no begin() and end()"); return; }
            Expr* f = member_functions(o, intern("begin"), tok);
            Expr* g = member_functions(o, intern("end"), tok);
            if (f && g) { b = call_expr(f, nullptr, 0, tok); e = call_expr(g, nullptr, 0, tok); }
            else {
                f = ex(E_OVERLOADS, basic[TY_VOID], 0, tok); f->name = intern("begin"); f->flag = true;
                g = ex(E_OVERLOADS, basic[TY_VOID], 0, tok); g->name = intern("end"); g->flag = true;
                b = call_expr(f, &o, 1, tok); e = call_expr(g, &o, 1, tok);
            }
        }
        if (bad()) return;
        Type *bt = auto_type(t_auto, b), *et = auto_type(t_auto, e);
        Var* bv = hidden("at", bt, convert(b, bt), tok, l);
        Var* ev = hidden("end", et, convert(e, et), tok, l);
        Stmt* w = st(ST_FOR, tok);
        w->e = boolean(binary(P_NE, var_ex(bv, tok), var_ex(ev, tok), tok));
        w->e2 = step(P_INC, var_ex(bv, tok), false, tok);
        List<Stmt*> body{};
        sc = new_scope(S_BLOCK, sc);
        Expr* item = unary(P_STAR, var_ex(bv, tok), tok);
        p = start;
        Specs s2{};
        specifiers(s2);
        if (kind() == P_LBR || ((kind() == P_AND || kind() == P_LAND) && kind(1) == P_LBR)) bind_names(s2, body, item);
        else {
            Declr d{};
            declarator(d, s2.t);
            if (bad()) return;
            Var* v = new_var(d.q.name, d.t, d.q.tok);
            v->t = auto_type(d.t, item);
            v->e = convert(item, v->t);
            v->checked = true;
            declare(sc, d.q.name, D_VAR, d.q.tok)->var = v;
            Stmt* q = st(ST_VAR, tok);
            q->var = v;
            push(body, q);
            extend(v);
        }
        if (bad()) return;
        if (kind() != P_COLON) { fail("expected ':'"); return; }
        p = end + 1;
        push(body, one());
        w->a = chain(body, tok);
        push(l, w);
    }
    // auto [a, b] = value;
    __device__ __noinline__ void binding(Specs& s, List<Stmt*>& l) {
        const uint32_t start = p;
        while (kind() != P_LBR) p++;
        p = match[p] + 1;
        if (kind() == P_LPAR || kind() == P_LBC) { const uint32_t end = match[p]; p++; Expr* e = expression(); if (!bad() && p != end) fail("expected one value"); p = start; bind_names(s, l, e); p = end + 1; }
        else {
            expect(P_ASSIGN, "expected '='");
            Expr* e = assignment();
            const uint32_t end = p;
            p = start;
            bind_names(s, l, e);
            p = end;
        }
        semi();
    }
    __device__ __noinline__ void bind_names(Specs& s, List<Stmt*>& l, Expr* e) {
        const uint32_t tok = p;
        Type* t = s.t;
        if (kind() != P_LBR) t = pointer_part(t);
        if (bad()) return;
        Type* vt = e->t->k == TY_ARRAY && t->k == TY_AUTO ? e->t->unq : auto_type(t, e);
        Var* v = hidden("parts", vt, e->t->k == TY_ARRAY && !is_ref(vt) ? ex(E_COPY, vt, 0, tok, e) : convert(e, vt), tok, l);
        Expr* o = var_ex(v, tok);
        if (bad()) return;
        const uint32_t end = match[p];
        p++;
        uint32_t i = 0;
        while (p < end && !bad()) {
            if (kind() != T_ID) { fail("expected a name"); return; }
            Name* n = toks[p].name;
            Expr* part = nullptr;
            if (o->t->k == TY_ARRAY) { if ((int64_t)i < o->t->n) part = index(o, int_ex(i, basic[TY_LONG], p), p); }
            else if (o->t->k == TY_CLASS) { uint32_t k = 0; Class* c = o->t->cls; for (uint32_t j = 0; j < c->nfields && !part; j++) if (c->fields[j]->name && k++ == i) part = field_of(o, c->fields[j], p); }
            if (!part) { if (!bad()) fail("there are more names than parts:", n); return; }
            // the name is a reference to the part
            Var* r = new_var(n, lref(part->t), p);
            r->e = ex(E_BOUND, r->t, 0, p, part);
            r->checked = true;
            Stmt* q = st(ST_VAR, p);
            q->var = r;
            push(l, q);
            declare(sc, n, D_VAR, p)->var = r;
            i++; p++;
            if (!accept(P_COMMA)) break;
        }
        if (!bad() && p != end) fail("expected ',' or ']'");
        p = end + 1;
    }
    __device__ __noinline__ void asm_statement(List<Stmt*>& l) {
        Stmt* s = st(ST_ASM, p);
        p++;
        while (kind() == K_VOLATILE || kind() == K_INLINE || kind() == K_GOTO) { if (kind() == K_GOTO) { fail("gpucc does not know asm goto in C++"); return; } p++; }
        if (kind() != P_LPAR) { fail("expected '('"); return; }
        const uint32_t end = match[p];
        List<Expr*> v{};
        p++;
        while (p < end && !bad()) {   // everything in parentheses is a value
            if (kind() == P_LPAR) { const uint32_t e2 = match[p]; p++; Expr* e = expression(); if (!bad() && p != e2) fail("expected ')'"); p = e2 + 1; push(v, e); }
            else p++;
        }
        p = end + 1;
        semi();
        s->tok2 = end; s->list = v.p; s->n = v.n;
        push(l, s);
    }

    // ---- initial values
    __device__ __noinline__ void extend(Var* v) {   // const T& r = value: the value lives as long as r
        Expr* o = v->e;
        if (!o) return;
        if (o->k == E_BOUND) { o = o->a; while (o->k == E_MEMBER) o = o->a; }
        else if (o->k == E_AGG && !is_ref(v->t) && listed(v->t) && o->list[0]->k == E_DECAY) o = o->list[0]->a;   // the array of an initializer_list, too
        else return;
        if (o->k != E_TEMP) return;
        const bool list = o->a->k == E_AGG && listed(o->t);
        if (v->fn && !v->is_static && trivial_dtor(o->t) && !list) return;
        Var* h = new_var(v->name, o->t->unq, v->tok);
        h->e = o->a; h->checked = true; h->no_name = true; h->is_static = v->is_static || !v->fn; h->fn = v->fn; h->defined = true; h->scope = v->scope;
        v->ext = h;
        o->k = E_VAR; o->var = h; o->a = nullptr; o->vc = 1;
        if (list) extend(h);
    }
    __device__ __noinline__ void initial_value(Var* v) {   // behind the declarator
        const uint32_t tok = v->tok;
        Type* t = v->t;
        const bool local = v->fn && !v->is_static;
        const uint8_t k = kind();
        Expr* e = nullptr;
        if (k == P_ASSIGN || k == P_LBC) {
            if (k == P_ASSIGN) p++;
            e = kind() == P_LBC ? list() : assignment();
            if (bad()) return;
            if (t->k == TY_AUTO && t->tm) t = e->k == E_LIST ? class_for(t, e->list, e->n, tok, e) : class_for(t, &e, 1, tok);
            else if (k == P_ASSIGN && e->k == E_LIST && t->k == TY_AUTO) t = qual(list_type(e), t->cv);
            else if (bare_auto(t)) { t = auto_type(t, e); if (e->k == E_LIST && e->n == 1) e = e->list[0]; }
            if (bad()) return;
            if (t->k == TY_ARRAY && e->k == E_STR && size_of(t->base) == size_of(e->t->base)) e = string_array(e, t);
            else if (t->k == TY_ARRAY && e->k != E_LIST && !(e->t->k == TY_ARRAY && !e->vc)) { fail(e->tok, "an array needs a list of values"); return; }
            else if (t->k != TY_ARRAY || e->k == E_LIST) e = k == P_LBC && t->k == TY_CLASS && e->k == E_LIST ? from_list(e, t->unq) : convert(e, t);
        } else if (k == P_LPAR) {
            List<Expr*> l{};
            argument_list(l);
            if (bad()) return;
            if (t->k == TY_AUTO && t->tm) t = class_for(t, l.p, l.n, tok);
            else if (bare_auto(t)) { if (l.n != 1) { fail(tok, "'auto' needs one value"); return; } t = auto_type(t, l.p[0]); }
            if (bad()) return;
            if (t->k == TY_CLASS) e = make_object(t, l.p, l.n, tok);
            else if (l.n != 1) { fail(tok, "expected one value"); return; }
            else { const bool was = explicit_ok; explicit_ok = true; e = convert(l.p[0], t); explicit_ok = was; }
        } else {
            if (t->k == TY_AUTO && t->tm) { t = class_for(t, nullptr, 0, tok); if (bad()) return; }
            if (bare_auto(t)) { fail(tok, "'auto' needs an initial value:", v->name); return; }
            if (is_ref(t)) { fail(tok, "this reference needs an initial value:", v->name); return; }
            Type* el = t;
            while (el->k == TY_ARRAY) el = el->base;
            if (el->k == TY_CLASS) { complete(el->cls); if (!el->cls->complete) { fail(tok, "this needs the definition of", el->cls->name); return; } }
            if (t->k == TY_ARRAY && t->n < 0) { fail(tok, "this array needs a length:", v->name); return; }
            e = default_init(t, tok);
            if (!bad() && ((el->cv & CV_CONST) || v->is_constexpr) && !e && !(el->k == TY_CLASS && el->cls->nfields == 0)) { fail(tok, "this constant needs a value:", v->name); return; }
        }
        if (bad()) return;
        if (t->k == TY_ARRAY && t->n < 0 && e) { t = array(t->base, e->t->n); }
        v->t = t;
        if (t->k == TY_CLASS || t->k == TY_ARRAY) size_of(t);
        v->e = e;
        v->checked = true;
        v->evaluating = false;
        extend(v);
        if (v->is_constexpr && !bad()) {
            const char* why = constant_problem;
            constant_problem = nullptr;
            if (!is_ref(t) && !var_cells(v) && !is_static_address(e)) fail(tok, constant_problem ? constant_problem : "the value of this constexpr variable is not constant:", v->name);
            constant_problem = why;
        }
        (void)local;
    }
    // Static members get their value when something needs it
    __device__ __noinline__ void read_member_value(Var* v) {
        Deeper deeper(this);
        if (bad()) return;
        if (v->checked || !v->init || v->evaluating || bad()) return;
        const State s = save();
        v->evaluating = true;
        Scope* where = v->init_scope;
        go_to(v->init, where);
        fn = nullptr;
        initial_value(v);
        v->evaluating = false;
        restore(s);
    }

    // ---- function bodies
    __device__ __noinline__ void need_body(Func* f) {
        if (f->state == 2 || bad()) return;
        if (f->state == 1) { if (f->auto_ret) fail(f->tok, "this function is used before its result type is known:", f->name); return; }
        if (!f->body) { if (f->auto_ret && !f->synth) fail("this function needs a definition first:", f->name); return; }
        const State s = save();
        Type* before = switch_type;
        switch_type = nullptr;
        const int un = unevaluated;
        const bool iu = in_user, eo = explicit_ok;
        const int cl = c_linkage, dp = depth;
        unevaluated = 0; in_user = explicit_ok = false; c_linkage = 0; depth = 0;
        f->state = 1;
        go_to(f->body, new_scope(S_BLOCK, f->def_scope));
        fn = f;
        sc->fn = f;
        for (uint32_t i = 0; i < f->nparams;) {
            Param& q = f->params[i];
            if (!q.pack) { q.var = param_var(f, q); if (q.name) { if (find(sc, q.name)) fail(q.tok, "this parameter is declared twice:", q.name); declare(sc, q.name, D_VAR, q.tok)->var = q.var; } i++; continue; }
            uint32_t n = 0;
            while (i + n < f->nparams && f->params[i + n].pack && f->params[i + n].name == q.name) n++;
            Decl* d = q.name ? declare(sc, q.name, D_VARPACK, q.tok) : nullptr;
            Var** vs = make<Var*>(n + 1);
            for (uint32_t j = 0; j < n; j++) vs[j] = f->params[i + j].var = param_var(f, f->params[i + j]);
            if (d) { d->vars = vs; d->pack = make<TArg>(); d->pack->k = TArg::PACK; d->pack->n = n; }
            i += n;
        }
        for (uint32_t i = f->nparams; f->params && f->params[i].pack && f->params[i].name; i++) { Decl* d = declare(sc, f->params[i].name, D_VARPACK, f->tok); d->pack = make<TArg>(); d->pack->k = TArg::PACK; d->vars = make<Var*>(1); }
        if (!bad() && f->kind == F_CTOR) constructor_inits(f);
        p = f->body;
        f->code = block(true);
        if (f->try_at && !bad()) {
            if (no_exceptions) fail(f->try_at, "exceptions are switched off by -fno-exceptions");
            f->whole = st(ST_TRY, f->try_at);
            handlers(f->whole);
        }
        if (f->auto_ret) { f->auto_ret = false; f->t = func_type(basic[TY_VOID], f->t->args, f->t->nargs, f->t->variadic, f->t->is_const_fn); }
        f->state = 2;
        restore(s);
        switch_type = before; unevaluated = un; in_user = iu; explicit_ok = eo; c_linkage = cl; depth = dp;
    }
    __device__ __noinline__ Var* param_var(Func* f, Param& q) {
        Var* v = new_var(q.name, q.t, q.tok);
        v->fn = f; v->is_param = true; v->checked = true;
        if (q.t->k == TY_CLASS) size_of(q.t);
        return v;
    }
    __device__ __noinline__ void constructor_inits(Func* f) {
        Class* c = f->cls;
        f->ctor_inits = make<Expr*>(c->nfields + 1);
        f->nctor_inits = c->nfields;
        bool* done = make<bool>(c->nfields + 1);
        bool any = false;
        if (f->inits) {
            p = f->inits + 1;
            for (;;) {
                const uint32_t tok = p;
                Field* to = nullptr;
                Decl* d = kind() == T_ID && kind(1) != P_SCOPE && kind(1) != P_LT ? find(c->scope, toks[p].name) : nullptr;
                Name* n = toks[p].name;
                bool self = false;
                if (d && d->k == D_FIELD) { to = d->field; p++; if (to->cls != c) { for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->anon && holds(c->fields[i]->t->cls, to->cls)) { fail(tok, "gpucc does not know initial values for members of anonymous unions:", n); return; } } }
                else {
                    Specs s{};
                    specifiers(s, false);
                    if (bad()) return;
                    if (s.t && s.t->k == TY_CLASS) { if (s.t->cls == c) self = true; for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base && c->fields[i]->t->cls == s.t->cls) to = c->fields[i]; }
                    if (!to && !self) { fail(tok, "the class has no such member:", n); return; }
                }
                Expr* v = nullptr;
                Type* t = self ? c->t : to->t;
                abstract_ok = self || to->is_base;
                if (kind() == P_LBC) { Expr* l = list(); if (bad()) return; v = is_ref(t) ? convert(l->n == 1 ? l->list[0] : l, t) : t->k == TY_CLASS || t->k == TY_ARRAY ? from_list(l, t->unq) : from_list(l, t->unq); }
                else if (kind() == P_LPAR) {
                    List<Expr*> l{};
                    argument_list(l);
                    if (bad()) return;
                    if (t->k == TY_CLASS) v = make_object(t, l.p, l.n, tok);
                    else if (l.n == 0) v = ex(E_ZERO, t->unq, 0, tok);
                    else if (l.n > 1 || t->k == TY_ARRAY) { fail(tok, "too many initial values"); return; }
                    else v = convert(l.p[0], t);
                } else { fail("expected '(' or '{'"); return; }
                abstract_ok = false;
                if (bad()) return;
                if (self) { f->ret_expr = v; return; }
                if (done[to->index]) { fail(tok, "this member gets two initial values:", n); return; }
                done[to->index] = true; any = true;
                f->ctor_inits[to->index] = v;
                if (!accept(P_COMMA)) break;
            }
        }
        for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
            Field* m = c->fields[i];
            if (done[i] || (c->is_union && any)) continue;
            if (m->init) { Func* self = f; f->ctor_inits[i] = field_default(m, self); }
            else if (is_ref(m->t)) fail(f->tok, "this reference needs an initial value:", m->name);
            else { abstract_ok = m->is_base; f->ctor_inits[i] = m->anon && m->t->cls->defaults ? value_init(m->t, f->tok, true) : default_init(m->t, f->tok); abstract_ok = false; }
        }
    }

    // ---- lambdas
    __device__ __noinline__ void lambda_head(Declr& d) {   // at the ( or the {
        d.named = true; d.q.name = op_name(P_LPAR); d.q.kind = F_OP; d.q.op = P_LPAR; d.q.tok = p;
        d.t = t_auto; d.is_fn = true; d.has_params = true;
        if (kind() == P_LPAR) { p++; parameters(d); }
        else d.t = func_type(t_auto, nullptr, 0, false);
        if (!bad() && d.t) d.t = func_type(d.t->base, d.t->args, d.t->nargs, d.t->variadic, !d.is_mutable);
    }
    __device__ __noinline__ void guide_head(Declr& d) {   // C(parameters) -> C<...>, or a constructor of a class template
        d.named = true; d.q.name = toks[p].name; d.q.kind = F_PLAIN; d.q.tok = p;
        d.t = basic[TY_VOID]; d.is_fn = true; d.has_params = true;
        p += 2;
        parameters(d);
    }
    __device__ __noinline__ Expr* lambda() {
        const uint32_t tok = p, end = match[p];
        Class* c = new_class(nullptr, sc, tok);
        c->closure = true; c->outer = sc; c->is_struct = true; c->lambda_no = ++closures;
        Scope* was = sc;
        sc = new_scope(S_BLOCK, sc);
        p++;
        if ((kind() == P_AND || kind() == P_ASSIGN) && (p + 1 == end || kind(1) == P_COMMA)) { c->cap_default = kind() == P_AND ? '&' : '='; p++; accept(P_COMMA); }
        while (p < end && !bad()) {
            if (kind() == K_THIS || (kind() == P_STAR && kind(1) == K_THIS)) {
                const bool copy = accept(P_STAR);
                p++;
                Expr* o = this_object(tok);
                if (!o) { fail(tok, "there is no 'this' here"); break; }
                if (copy) { fail(tok, "gpucc does not know [*this]"); break; }
                c->cap_this = add_field(c, nullptr, ptr(o->t), tok);
                capture_values(c, address(o));
            } else {
                const bool by_ref = accept(P_AND);
                accept(P_ELL);
                if (kind() != T_ID) { fail("expected the name of a variable"); break; }
                Name* n = toks[p].name;
                const uint32_t at = p;
                p++;
                if (kind() == P_ASSIGN || kind() == P_LBC || kind() == P_LPAR) {   // x = value
                    accept(P_ASSIGN);
                    Expr* e = kind() == P_LBC ? list() : assignment();
                    if (e->k == E_LIST && e->n == 1) e = e->list[0];
                    if (bad()) break;
                    Type* t = auto_type(by_ref ? lref(t_auto) : t_auto, e);
                    e = convert(e, t);
                    if (bad()) break;
                    Var* v = new_var(n, t, at);
                    v->fn = make<Func>();   // of no function, so that it is looked up in the closure
                    add_field(c, nullptr, t, at);
                    capture_values(c, e);
                    c->caps[c->ncaps - 1] = v;
                    declare(sc, n, D_VAR, at)->var = v;
                } else {
                    Decl* d = lookup(n);
                    if (d && d->k == D_VARPACK) { accept(P_ELL); for (uint32_t i = 0; i < d->pack->n && !bad(); i++) capture(c, d->vars[i], by_ref, at); }
                    else if (!d || d->k != D_VAR) { fail(at, "this is not a variable:", n); break; }
                    else if (d->var->fn && !d->var->is_static) capture(c, d->var, by_ref, at);
                }
            }
            if (!accept(P_COMMA)) break;
        }
        if (bad()) { sc = was; return error(tok); }
        if (p != end) { sc = was; return wrong(p, "expected ',' or ']'"); }
        p = end + 1;
        // parameters with `auto`?
        List<TParam> ps{};
        if (kind() == P_LT) { sc = was; return wrong(p, "gpucc does not know template parameters of lambdas"); }
        if (kind() == P_LPAR)
            for (uint32_t q = p + 1; q < match[p]; q++) {
                if (toks[q].k == P_LBC) { q = match[q]; continue; }
                if (toks[q].k != K_AUTO) continue;
                TParam t{};
                t.k = TArg::TYPE; t.name = auto_name(q);
                uint32_t e = q + 1;
                while (toks[e].k == P_AND || toks[e].k == P_LAND || toks[e].k == P_STAR || toks[e].k == K_CONST) e++;
                t.pack = toks[e].k == P_ELL;
                push(ps, t);
            }
        const uint32_t head = p;
        if (ps.n) {
            generic_lambdas++;
            c->generic = true;
            Template* t = new_template(op_name(P_LPAR), 0, ps.p, ps.n, head, c);
            t->generic_of = c;
            const bool pat = pattern;
            Scope* in = sc;
            sc = bind(ps.p, ps.n, own_args(ps.p, ps.n), sc, t);
            pattern = true;
            Declr d{};
            lambda_head(d);
            pattern = pat; sc = in;
            if (bad()) { sc = was; return error(tok); }
            if (kind() != P_LBC) { sc = was; return wrong(p, "expected '{'"); }
            Func* f = make<Func>();
            f->name = d.q.name; f->t = d.t; f->params = d.params; f->nparams = d.nparams; f->kind = F_OP; f->op = P_LPAR; f->is_template = true; f->tok = tok; f->cls = c; f->is_method = true; f->body = p; f->outer = fn;
            t->pat = f;
            declare(c->scope, f->name, D_TEMPLATE, tok)->tm = t;
            // The body is read later, for each set of types, but the closure has to be complete now.
            if (c->cap_default) for (uint32_t q = p; q < match[p] && !bad(); q++) {
                if (toks[q].k == K_THIS && !c->cap_this) { Func* in_fn = fn; Func probe{}; probe.cls = c; fn = &probe; this_object(q); fn = in_fn; }
                if (toks[q].k != T_ID || toks[q - 1].k == P_DOT || toks[q - 1].k == P_ARROW || toks[q - 1].k == P_SCOPE) continue;
                Decl* v = lookup(toks[q].name);
                if (v && v->k == D_FIELD && !c->cap_this && fn) { Func* in_fn = fn; Func probe{}; probe.cls = c; fn = &probe; this_object(q); fn = in_fn; }
                const uint32_t many = v && v->k == D_VAR ? 1 : v && v->k == D_VARPACK ? v->pack->n : 0;
                for (uint32_t j = 0; j < many; j++) {
                    Var* x = v->k == D_VAR ? v->var : v->vars[j];
                    if (!x->fn || x->is_static || x->is_constexpr) continue;
                    uint32_t i = 0;
                    while (i < c->ncaps && c->caps[i] != x) i++;
                    if (i == c->ncaps) capture(c, x, c->cap_default == '&', q);
                }
            }
            skip();
        } else {
            Specs s{};
            Declr d{};
            lambda_head(d);
            if (bad()) { sc = was; return error(tok); }
            if (kind() != P_LBC) { sc = was; return wrong(p, "expected '{'"); }
            Func* f = new_function(s, d, sc, c);
            f->is_mutable_lambda = d.is_mutable; f->is_method = true; f->is_constexpr = true;
            f->body = p; f->def_scope = sc; f->tok = tok;
            declare(c->scope, f->name, D_FUNC, tok)->fn = f;
            skip();
            need_body(f);
        }
        sc = was;
        c->captures_done = true;
        Attrs none{};
        if (bad()) return error(tok);
        layout(c, none);
        c->complete = true;
        Expr* e = ex(E_AGG, c->t, 0, tok);
        e->list = c->cap_init; e->n = c->ncaps;
        return e;
    }
    uint32_t closures;
    // The plain function behind a lambda without captures
    __device__ __noinline__ Func* invoker(Class* c, Type* t) {
        if (c->ncaps) return nullptr;
        Decl* d = find(c->scope, op_name(P_LPAR));
        if (!d) return nullptr;
        Func* f = nullptr;
        if (d->k == D_FUNC) f = d->fn;
        else {
            Expr** a = make<Expr*>(t->nargs + 1);
            for (uint32_t i = 0; i < t->nargs; i++) a[i] = ex(E_CALL, unref(t->args[i]), t->args[i]->k == TY_LREF ? 1 : 2, c->tok);
            f = deduce_call(d->tm, nullptr, a, t->nargs);
            if (f && f->auto_ret) need_body(f);
        }
        if (!f || f->t->nargs != t->nargs || f->t->base != t->base || f->t->variadic != t->variadic) return nullptr;
        for (uint32_t i = 0; i < t->nargs; i++) if (f->t->args[i] != t->args[i]) return nullptr;
        for (Func* g = all_functions; g; g = g->next) if (g->synth == SY_INVOKER && g->outer == f) return g;
        Func* g = make<Func>();
        g->name = intern("invoke"); g->t = t; g->scope = g->def_scope = c->scope; g->synth = SY_INVOKER; g->outer = f; g->invoker_of = c; g->is_static = g->is_inline = true; g->tok = c->tok;
        g->nparams = t->nargs; g->params = make<Param>(t->nargs + 1);
        for (uint32_t i = 0; i < t->nargs; i++) g->params[i].t = t->args[i];
        push_function(g);
        return g;
    }

    // ---- what is there from the start
    __device__ __noinline__ void prelude() {
        Class* c = new_class(intern("__va_list_tag"), global, 0);
        add_field(c, intern("gp_offset"), basic[TY_UINT], 0); add_field(c, intern("fp_offset"), basic[TY_UINT], 0);
        add_field(c, intern("overflow_arg_area"), ptr(basic[TY_VOID]), 0); add_field(c, intern("reg_save_area"), ptr(basic[TY_VOID]), 0);
        Attrs none{};
        layout(c, none);
        c->complete = true;
        va_class = c;
        declare(global, intern("__builtin_va_list"), D_TYPE, 0)->t = array(c->t, 1);
        declare(global, intern("__int128_t"), D_TYPE, 0)->t = basic[TY_I128];
        declare(global, intern("__uint128_t"), D_TYPE, 0)->t = basic[TY_U128];
        declare(global, intern("__float128"), D_TYPE, 0)->t = basic[TY_LDOUBLE];   // only for the declarations of the C library
        Type* vp = ptr(basic[TY_VOID]);
        for (int i = 0; i < 6; i++) {   // operator new, new[], delete, delete[], and the ones with a size
            Type* a[2] = { i < 2 ? basic[TY_ULONG] : vp, basic[TY_ULONG] };
            Func* f = make<Func>();
            const uint32_t n = i < 4 ? 1 : 2;
            f->op = i == 0 ? K_NEW : i == 1 ? K_AUTO : i % 2 == 0 ? K_DELETE : K_VOID;
            f->name = op_name(f->op); f->kind = F_OP; f->t = func_type(i < 2 ? vp : basic[TY_VOID], a, n, false); f->nparams = n; f->params = make<Param>(n + 1);
            f->params[0].t = a[0]; f->params[1].t = nullptr; if (n == 2) f->params[1].t = a[1];
            f->scope = f->def_scope = global;
            push_function(f);
            declare(global, f->name, D_FUNC, 0)->fn = f;
        }
    }
    Class* va_class;
