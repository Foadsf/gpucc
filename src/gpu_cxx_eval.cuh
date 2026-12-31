    // Included inside struct Compiler of gpu_cxx.cuh: constant expressions. An interpreter for the trees.
    //
    // A value is a row of cells of 64 bits: one for each number or pointer, for a class those of its members one after the
    // other. A double is stored as its bits, a pointer as the address of a cell. Writing is only possible in the memory of the
    // interpreter, reading in all the memory of this file, so a wrong program cannot damage anything.

    int64_t* ev_mem; uint64_t ev_used, ev_cap;
    uint32_t ev_steps, ev_depth;
    struct Local { Var* v; int64_t* at; };
    Local*   ev_vars; uint32_t ev_nvars, ev_base;
    const char* constant_problem;

    __device__ __noinline__ static int64_t bits_of(double d) { int64_t v; memcpy(&v, &d, 8); return v; }
    __device__ __noinline__ static double double_of(int64_t v) { double d; memcpy(&d, &v, 8); return d; }
    // The value as the type holds it
    __device__ __noinline__ int64_t wrap(int64_t v, Type* t) {
        if (t->k == TY_ENUM) t = t->en->under;
        switch (t->k) {
            case TY_BOOL: return v != 0; case TY_CHAR: case TY_SCHAR: return (int8_t)v; case TY_UCHAR: return (uint8_t)v; case TY_SHORT: return (int16_t)v;
            case TY_USHORT: case TY_CHAR16: return (uint16_t)v; case TY_INT: case TY_WCHAR: return (int32_t)v; case TY_UINT: case TY_CHAR32: return (uint32_t)v;
            default: return v;
        }
    }
    __device__ __noinline__ uint64_t cells_of(Type* t) {
        if (t->k == TY_ARRAY) return t->n <= 0 ? 1 : cells_of(t->base) * (uint64_t)t->n;
        if (t->k != TY_CLASS) return 1;
        Class* c = t->cls;
        complete(c);
        if (c->cells) return c->cells;
        uint64_t n = 0;
        for (uint32_t i = 0; i < c->nfields; i++) {
            Field* f = c->fields[i];
            f->cell = (uint32_t)(c->is_union ? 0 : n);
            const uint64_t k = is_ref(f->t) ? 1 : cells_of(f->t);
            if (c->is_union) { if (k > n) n = k; } else n += k;
            if (n > (1u << 28)) { n = 1u << 28; break; }
        }
        return c->cells = n ? n : 1;
    }
    __device__ __noinline__ int64_t* ev_alloc(uint64_t n) {
        if (n > ev_cap || ev_used + n > ev_cap) return nullptr;
        int64_t* q = ev_mem + ev_used;
        ev_used += n;
        for (uint64_t i = 0; i < n; i++) q[i] = 0;
        return q;
    }
    __device__ bool ev_readable(const int64_t* q, uint64_t n) const { const uint64_t a = (uint64_t)q, m = (uint64_t)mem; return !(a & 7) && a >= m && a < m + cap && n <= cap / 8 && a + n * 8 <= m + cap; }
    __device__ bool ev_writable(const int64_t* q, uint64_t n) const { const uint64_t a = (uint64_t)q, m = (uint64_t)ev_mem; return !(a & 7) && a >= m && a < m + ev_used * 8 && n <= ev_used && a + n * 8 <= m + ev_used * 8; }
    __device__ __noinline__ bool ev_store(int64_t* to, const int64_t* from, uint64_t n) {
        if (!to || !from || !ev_writable(to, n) || !ev_readable(from, n)) return false;
        if (to < from) for (uint64_t i = 0; i < n; i++) to[i] = from[i];
        else for (uint64_t i = n; i-- > 0;) to[i] = from[i];
        return true;
    }
    __device__ __noinline__ int64_t* ev_string(Expr* e) {
        if (e->cells) return e->cells;
        const uint64_t n = cells_of(e->t);
        int64_t* q = make<int64_t>(n + 1);
        if (e->name) for (uint32_t i = 0; i < e->name->len && i < n; i++) q[i] = (int8_t)e->name->s[i];
        uint64_t at = 0;
        for (uint32_t k = 0; !e->name && k < e->n; k++) {
            uint32_t i = toks[e->tok + k].off;
            const uint32_t end = i + toks[e->tok + k].len - 1;
            bool narrow = true;
            if (src[i] == 'L' || src[i] == 'U') { narrow = false; i++; } else if (src[i] == 'u') { i++; if (src[i] == '8') i++; else narrow = false; }
            const uint64_t part = string_part(i, end, narrow, nullptr);
            if (at + part > n) break;
            at += string_part(i, end, narrow, q + at);
        }
        return e->cells = q;
    }
    __device__ __noinline__ int64_t* ev_local(Var* v) { for (uint32_t i = ev_nvars; i > ev_base; i--) if (ev_vars[i - 1].v == v) return ev_vars[i - 1].at; return nullptr; }
    __device__ __noinline__ bool ev_bind(Var* v, int64_t* at) {
        if (ev_nvars >= 4096) return false;
        ev_vars[ev_nvars].v = v; ev_vars[ev_nvars].at = at; ev_nvars++;
        return true;
    }
    // Address of a glvalue
    __device__ __noinline__ int64_t* ev_addr(Expr* e) {
        if (++ev_steps > 20000000u || ev_depth > 300) { constant_problem = "this constant takes too long to compute:"; return nullptr; }
        switch (e->k) {
            case E_VAR: { int64_t* q = ev_local(e->var); return q ? q : var_cells(e->var); }
            case E_STR: return ev_string(e);
            case E_DEREF: { int64_t v; return ev_num(e->a, v) ? (int64_t*)v : nullptr; }
            case E_MEMBER: { int64_t* o = ev_addr(e->a); if (!o) return nullptr; cells_of(e->a->t); return o + e->field->cell; }
            case E_TEMP: { int64_t* q = ev_alloc(cells_of(e->t)); return q && ev(e->a, q) ? q : nullptr; }
            case E_COND: { int64_t c; if (!ev_num(e->a, c)) return nullptr; return ev_addr(c ? e->b : e->c); }
            case E_COMMA: return ev_drop(e->a) ? ev_addr(e->b) : nullptr;
            case E_ASSIGN: case E_INCDEC: { if (e->k == E_INCDEC && e->post) break; int64_t* q = ev_alloc(cells_of(e->t)); if (!q || !ev(e, q)) return nullptr; return ev_addr(e->a); }
            default: break;
        }
        int64_t* q = ev_alloc(cells_of(e->t));
        return q && !e->vc && ev(e, q) ? q : nullptr;
    }
    __device__ __noinline__ bool ev_drop(Expr* e) {
        const uint64_t mark = ev_used;
        if (is_void(e->t)) { int64_t none; const bool ok = ev(e, &none); return ok; }
        int64_t* q = ev_alloc(e->t->k == TY_FUNC ? 1 : cells_of(e->t));
        const bool ok = q && ev(e, q);
        if (ok) ev_used = mark;
        return ok;
    }
    __device__ bool ev_num(Expr* e, int64_t& v) {
        if (e->k == E_INT) { v = e->v; return true; }
        int64_t* q = ev_alloc(1);
        if (!q || !ev(e, q)) return false;
        v = *q;
        ev_used = (uint64_t)(q - ev_mem);
        return true;
    }
    __device__ __noinline__ bool ev_cast(int64_t v, Type* f, Type* t, int64_t& out) {
        if (t->k == TY_LDOUBLE || f->k == TY_LDOUBLE || t->k == TY_I128 || t->k == TY_U128 || f->k == TY_I128 || f->k == TY_U128) return false;
        if (is_float(f)) {
            const double d = double_of(v);
            if (is_float(t)) { out = bits_of(t->k == TY_FLOAT ? (double)(float)d : d); return true; }
            if (t->k == TY_BOOL) { out = d != 0; return true; }
            if (!(d > -9.3e18 && d < 1.8446744073709551e19)) return false;
            out = wrap(d >= 9223372036854775808.0 ? (int64_t)(uint64_t)d : (int64_t)d, t);
            return true;
        }
        if (is_float(t)) { const double d = is_unsigned(f) ? (double)(uint64_t)v : (double)v; out = bits_of(t->k == TY_FLOAT ? (is_unsigned(f) ? (double)(float)(uint64_t)v : (double)(float)v) : d); return true; }
        if (f->k == TY_PTR && t->k != TY_PTR && t->k != TY_BOOL) return false;
        if (t->k == TY_PTR && f->k != TY_PTR && f->k != TY_NULLPTR) return v == 0 ? (out = 0, true) : false;
        out = wrap(v, t);
        return true;
    }
    __device__ __noinline__ bool ev_binary(uint8_t op, int64_t a, int64_t b, Type* ta, Type* tb, Type* t, int64_t& r) {
        if (size_of(ta) > 8 || size_of(tb) > 8) return false;
        if (ta->k == TY_PTR && (op == P_PLUS || op == P_MINUS)) {
            const int64_t n = (int64_t)cells_of(ta->base);
            if (tb->k == TY_PTR) { r = (a - b) / 8 / n; return true; }
            r = a + (op == P_PLUS ? b : -b) * n * 8;
            return true;
        }
        if (tb->k == TY_PTR && op == P_PLUS) { r = b + a * (int64_t)cells_of(tb->base) * 8; return true; }
        if (is_float(ta)) {
            const double x = double_of(a), y = double_of(b);
            double z = 0;
            switch (op) {
                case P_PLUS: z = x + y; break; case P_MINUS: z = x - y; break; case P_STAR: z = x * y; break; case P_SLASH: if (y == 0) return false; z = x / y; break;
                case P_LT: r = x < y; return true; case P_GT: r = x > y; return true; case P_LE: r = x <= y; return true; case P_GE: r = x >= y; return true; case P_EQ: r = x == y; return true; case P_NE: r = x != y; return true;
                default: return false;
            }
            r = bits_of(t->k == TY_FLOAT ? (double)(float)z : z);
            return true;
        }
        const bool u = is_unsigned(ta);
        const uint64_t x = (uint64_t)a, y = (uint64_t)b;
        switch (op) {
            case P_PLUS: r = (int64_t)(x + y); break; case P_MINUS: r = (int64_t)(x - y); break; case P_STAR: r = (int64_t)(x * y); break;
            case P_SLASH: case P_PCT:
                if (!b) { constant_problem = "division by zero in the value of"; return false; }
                if (u) r = (int64_t)(op == P_SLASH ? x / y : x % y);
                else if (b == -1) r = op == P_SLASH ? (int64_t)(0 - x) : 0;
                else r = op == P_SLASH ? a / b : a % b;
                break;
            case P_AND: r = a & b; break; case P_OR: r = a | b; break; case P_XOR: r = a ^ b; break;
            case P_SHL: case P_SHR: {
                if (b < 0 || (uint64_t)b >= size_of(ta) * 8) { constant_problem = "a shift by too many bits in the value of"; return false; }
                r = op == P_SHL ? (int64_t)(x << b) : u ? (int64_t)(x >> b) : a >> b;
                break;
            }
            case P_LT: r = u ? x < y : a < b; return true; case P_GT: r = u ? x > y : a > b; return true;
            case P_LE: r = u ? x <= y : a <= b; return true; case P_GE: r = u ? x >= y : a >= b; return true;
            case P_EQ: r = a == b; return true; case P_NE: r = a != b; return true;
            default: return false;
        }
        const int64_t w = wrap(r, t);
        if (!u && w != r && op != P_SHL) { constant_problem = "a number is too large in the value of"; return false; }
        r = w;
        return true;
    }
    // Writes the value of e to `out`
    __device__ __noinline__ bool ev(Expr* e, int64_t* out) {
        if (++ev_steps > 20000000u) { constant_problem = "this constant takes too long to compute:"; return false; }
        if (bad() || e->t->cv & CV_VOLATILE) return false;
        if (e->vc && e->k != E_FUNC && e->k != E_ASSIGN && e->k != E_INCDEC) {   // read it
            int64_t* q = ev_addr(e);
            const uint64_t n = cells_of(e->t);
            if (!q || !ev_readable(q, n)) return false;
            for (uint64_t i = 0; i < n; i++) out[i] = q[i];
            return true;
        }
        switch (e->k) {
            case E_INT: out[0] = e->v; return size_of(e->t) <= 8;
            case E_FLOAT: out[0] = bits_of(e->f); return e->t->k != TY_LDOUBLE;
            case E_NULL: out[0] = 0; return true;
            case E_STR: { const int64_t* q = ev_string(e); const uint64_t n = cells_of(e->t); for (uint64_t i = 0; i < n; i++) out[i] = q[i]; return true; }
            case E_FUNC: return false;
            case E_VAR: case E_MEMBER: case E_DEREF: case E_COPY: {
                Expr* o = e->k == E_COPY ? e->a : e;
                int64_t* q = ev_addr(o);
                const uint64_t n = is_ref(e->t) ? 1 : cells_of(e->t);
                if (!q || !ev_readable(q, n)) return false;
                for (uint64_t i = 0; i < n; i++) out[i] = q[i];
                return true;
            }
            case E_ADDR: case E_DECAY: case E_BOUND: { if (e->a->k == E_FUNC) return false; int64_t* q = ev_addr(e->a); out[0] = (int64_t)q; return q != nullptr; }
            case E_TEMP: return ev(e->a, out);
            case E_UN: {
                int64_t v;
                if (!ev_num(e->a, v) || size_of(e->t) > 8) return false;
                if (e->op == P_NOT) out[0] = !v;
                else if (is_float(e->t)) out[0] = bits_of(-double_of(v));
                else out[0] = wrap(e->op == P_MINUS ? (int64_t)(0 - (uint64_t)v) : ~v, e->t);
                return e->t->k != TY_LDOUBLE;
            }
            case E_BIN: {
                int64_t a, b;
                if (!ev_num(e->a, a)) return false;
                if (e->op == P_LAND || e->op == P_LOR) { if ((a != 0) == (e->op == P_LOR)) { out[0] = a != 0; return true; } if (!ev_num(e->b, b)) return false; out[0] = b != 0; return true; }
                return ev_num(e->b, b) && ev_binary(e->op, a, b, e->a->t, e->b->t, e->t, out[0]);
            }
            case E_CAST: {
                if (is_void(e->t)) return ev_drop(e->a);
                int64_t v;
                return ev_num(e->a, v) && ev_cast(v, e->a->t->unq, e->t, out[0]);
            }
            case E_COND: { int64_t c; if (!ev_num(e->a, c)) return false; Expr* q = c ? e->b : e->c; return q->k != E_THROW && ev(q, out); }
            case E_COMMA: return ev_drop(e->a) && ev(e->b, out);
            case E_ASSIGN: {
                const uint64_t n = cells_of(e->t);
                int64_t* v = ev_alloc(n);
                if (!v || !ev(e->b, v)) return false;
                int64_t* q = ev_addr(e->a);
                if (!q || !ev_writable(q, n)) return false;
                if (e->op != P_ASSIGN) {
                    int64_t a = *q, r;
                    Type *ta = e->a->t->unq, *c = e->t2;
                    if (ta->k != TY_PTR && !ev_cast(a, ta, c, a)) return false;
                    if (!ev_binary(plain_op(e->op), a, *v, ta->k == TY_PTR ? ta : c, e->b->t, c, r)) return false;
                    if (ta->k != TY_PTR && !ev_cast(r, c, ta, r)) return false;
                    *v = r;
                }
                if (e->a->k == E_MEMBER && e->a->field->is_bits) *v = ev_field(e->a->field, *v);
                for (uint64_t i = 0; i < n; i++) { q[i] = v[i]; out[i] = v[i]; }
                return true;
            }
            case E_INCDEC: {
                int64_t* q = ev_addr(e->a);
                if (!q || !ev_writable(q, 1)) return false;
                const int64_t was = *q;
                int64_t r;
                Type* t = e->a->t->unq;
                if (is_float(t)) r = bits_of(double_of(was) + (e->op == P_INC ? 1 : -1));
                else if (!ev_binary(e->op == P_INC ? P_PLUS : P_MINUS, was, 1, t, basic[TY_INT], t, r)) return false;
                if (e->a->k == E_MEMBER && e->a->field->is_bits) r = ev_field(e->a->field, r);
                *q = r;
                out[0] = e->post ? was : r;
                return true;
            }
            case E_ZERO: { const uint64_t n = cells_of(e->t); for (uint64_t i = 0; i < n; i++) out[i] = 0; return true; }
            case E_AGG: {
                const uint64_t n = cells_of(e->t);
                for (uint64_t i = 0; i < n; i++) out[i] = 0;
                if (e->t->k == TY_ARRAY) {
                    const uint64_t each = cells_of(e->t->base);
                    for (uint32_t i = 0; i < e->n; i++) if (!ev(e->list[i], out + each * i)) return false;
                    if (e->c) for (uint64_t i = e->n; i < (uint64_t)e->t->n; i++) if (!ev(e->c, out + each * i)) return false;
                    return true;
                }
                Class* c = e->t->cls;
                if (e->fn) { int64_t* q = ev_alloc(1); if (!q || !ev_bind(e->fn->this_var, q)) return false; *q = (int64_t)out; }
                for (uint32_t i = 0; i < e->n && i < c->nfields; i++) if (e->list[i]) { if (!ev(e->list[i], out + c->fields[i]->cell)) return false; if (c->fields[i]->is_bits) out[c->fields[i]->cell] = ev_field(c->fields[i], out[c->fields[i]->cell]); }
                return true;
            }
            case E_SHIFT: { int64_t v; if (!ev_num(e->a, v)) return false; if (!v) { out[0] = 0; return true; } return ev(e->b, out); }
            case E_CTOR: { const uint64_t n = cells_of(e->t); for (uint64_t i = 0; i < n; i++) out[i] = 0; return ev_call(e->fn, out, e->list, e->n, nullptr); }
            case E_CALL: {
                if (!e->fn || (e->arrow && !exact(e->a, e->fn))) return false;
                int64_t self = 0;
                if (e->a && !ev_num(e->a, self)) return false;
                return ev_call(e->fn, (int64_t*)self, e->list, e->n, out);
            }
            case E_BUILTIN: if (is_word_(e->name, "__builtin_is_constant_evaluated")) { out[0] = 1; return true; } return false;
            default: return false;
        }
    }
    __device__ __noinline__ static int64_t ev_field(Field* f, int64_t v) {
        if (f->width >= 64) return v;
        const uint32_t s = 64 - f->width;
        Type* t = f->t->k == TY_ENUM ? f->t->en->under : f->t;
        return is_unsigned(t) ? (int64_t)((uint64_t)v << s >> s) : (int64_t)((uint64_t)v << s) >> s;
    }
    __device__ __noinline__ bool ev_builtin(Func* f, Expr** args, uint32_t n, int64_t* out, bool& known) {
        int64_t v = 0;
        const char* s = f->name->s;
        const uint32_t l = f->name->len;
        known = l > 10 && differ(s, "__builtin_", 10) == 0;
        if (!known) return false;
        auto is = [&](const char* w) { return text_len(w) == l - 10 && differ(w, s + 10, l - 10) == 0; };
        if (n && !ev_num(args[0], v)) return false;
        const uint64_t u = (uint64_t)v;
        if (is("expect")) { out[0] = v; return true; }
        if (is("popcount") || is("popcountl") || is("popcountll")) { int c = 0; for (uint64_t x = u; x; x &= x - 1) c++; out[0] = c; return true; }
        if (is("ctz") || is("ctzl") || is("ctzll")) { if (!u) return false; int c = 0; while (!(u >> c & 1)) c++; out[0] = c; return true; }
        if (is("clz")) { if (!u) return false; int c = 31; while (!(u >> c & 1)) c--; out[0] = 31 - c; return true; }
        if (is("clzl") || is("clzll")) { if (!u) return false; int c = 63; while (!(u >> c & 1)) c--; out[0] = 63 - c; return true; }
        if (is("bswap32") || is("bswap64") || is("bswap16")) { const int b = s[l - 1] == '2' ? 4 : s[l - 1] == '4' ? 8 : 2; uint64_t r = 0; for (int i = 0; i < b; i++) r = r << 8 | (u >> (8 * i) & 255); out[0] = (int64_t)r; return true; }
        if (is("strlen")) { int64_t* q = (int64_t*)v; int64_t c = 0; while (ev_readable(q + c, 1) && q[c]) { if (++ev_steps > 20000000u) return false; c++; } if (!ev_readable(q + c, 1)) return false; out[0] = c; return true; }
        return false;
    }
    enum { DO_NEXT, DO_BREAK, DO_CONTINUE, DO_RETURN, DO_FAIL };
    int64_t* ev_result;
    __device__ __noinline__ bool ev_call(Func* f, int64_t* self, Expr** args, uint32_t n, int64_t* out) {
        bool known;
        if (f->link && f->state == 2 && !f->code) return ev_builtin(f, args, n, out, known);
        if (!f->is_constexpr && f->synth == SY_NONE) { constant_problem = "a function that is not constexpr is called for the value of"; return false; }
        if (f->t->variadic || ev_depth > 200) return false;
        if (f->synth == SY_INVOKER) return ev_call(f->outer, nullptr, args, n, out);
        if (f->synth == SY_DTOR) return false;
        if (!f->synth) need_body(f); else if (!f->code) synthesize(f);
        if (bad() || (f->state != 2 && !f->synth) || !f->code) return false;
        Local* const vars = ev_vars;
        const uint32_t base = ev_base, count = ev_nvars;
        const uint64_t mark = ev_used;
        for (uint32_t i = 0; i < f->nparams; i++) {   // evaluated in the frame of the caller
            int64_t* q = ev_alloc(is_ref(f->params[i].t) ? 1 : cells_of(f->params[i].t));
            if (!q || i >= n || !ev(args[i], q)) return false;
            if (ev_nvars >= 4000) return false;
            ev_vars[ev_nvars].v = nullptr; ev_vars[ev_nvars].at = q; ev_nvars++;
        }
        ev_base = count;
        for (uint32_t i = 0; i < f->nparams; i++) ev_vars[count + i].v = f->params[i].var;
        if (f->is_method || f->kind == F_CTOR) { int64_t* q = ev_alloc(1); if (!q || !ev_bind(this_var(f), q)) return false; *q = (int64_t)self; }
        int64_t* const result = ev_result;
        const uint64_t nr = is_void(f->t->base) ? 0 : is_ref(f->t->base) ? 1 : cells_of(f->t->base);
        ev_result = ev_alloc(nr ? nr : 1);
        ev_depth++;
        bool ok = ev_result != nullptr;
        if (ok && f->kind == F_CTOR) {
            Class* c = f->cls;
            cells_of(c->t);
            if (f->ret_expr) ok = ev_into(f->ret_expr, self);
            else for (uint32_t i = 0; i < f->nctor_inits && ok; i++) if (f->ctor_inits[i]) ok = ev_into(f->ctor_inits[i], self + c->fields[i]->cell);
        }
        const int how = ok ? ev_run(f->code) : (int)DO_FAIL;
        ok = how == DO_RETURN || (how == DO_NEXT && !nr);
        if (ok && out) for (uint64_t i = 0; i < nr; i++) out[i] = ev_result[i];
        ev_depth--;
        ev_result = result;
        ev_vars = vars; ev_base = base; ev_nvars = count;
        if (ok && !(out && (uint64_t)out >= (uint64_t)(ev_mem + mark) && (uint64_t)out < (uint64_t)(ev_mem + ev_used))) ev_used = mark;
        return ok;
    }
    __device__ __noinline__ bool ev_into(Expr* e, int64_t* to) {
        const uint64_t n = is_ref(e->t) ? 1 : cells_of(e->t);
        if (e->k == E_CTOR || e->k == E_AGG) return ev_writable(to, n) && ev(e, to);
        int64_t* q = ev_alloc(n);
        return q && ev(e, q) && ev_store(to, q, n);
    }
    __device__ __noinline__ static bool nested_case(Stmt* s, bool top) {
        for (; s; s = s->next) {
            if (!top && (s->k == ST_CASE || s->k == ST_DEFAULT)) return true;
            if (s->k == ST_SWITCH) continue;
            if (nested_case(s->a, false) || nested_case(s->b, false)) return true;
        }
        return false;
    }
    __device__ __noinline__ int ev_list(Stmt* s) {
        for (; s; s = s->next) { const int r = ev_run(s); if (r != DO_NEXT) return r; }
        return DO_NEXT;
    }
    __device__ __noinline__ int ev_loop(int r, bool& leave) { leave = r == DO_BREAK || r == DO_RETURN || r == DO_FAIL; return r == DO_BREAK || r == DO_CONTINUE ? (int)DO_NEXT : r; }
    __device__ __noinline__ int ev_run(Stmt* s) {
        if (++ev_steps > 20000000u) { constant_problem = "this constant takes too long to compute:"; return DO_FAIL; }
        int64_t c = 1;
        bool leave = false;
        const uint32_t vars = ev_nvars;
        const uint64_t mark = ev_used;
        switch (s->k) {
            case ST_EMPTY: case ST_CASE: case ST_DEFAULT: case ST_LABEL: return DO_NEXT;
            case ST_EXPR: return ev_drop(s->e) ? DO_NEXT : DO_FAIL;
            case ST_VAR: {
                Var* v = s->var;
                if (v->is_static && !v->is_constexpr) return DO_FAIL;
                if (v->ext) { int64_t* h = ev_alloc(cells_of(v->ext->t)); if (!h || !ev(v->ext->e, h) || !ev_bind(v->ext, h)) return DO_FAIL; }
                int64_t* q = ev_alloc(is_ref(v->t) ? 1 : cells_of(v->t));
                if (!q || (v->e && !ev(v->e, q)) || !ev_bind(v, q)) return DO_FAIL;
                return DO_NEXT;
            }
            case ST_BLOCK: { const int r = ev_list(s->a); ev_nvars = vars; if (r != DO_FAIL) ev_used = mark; return r; }
            case ST_IF: if (!ev_num(s->e, c)) return DO_FAIL; return c ? ev_run(s->a) : s->b ? ev_run(s->b) : (int)DO_NEXT;
            case ST_WHILE:
                for (;;) { if (!ev_num(s->e, c)) return DO_FAIL; if (!c) return DO_NEXT; const int r = ev_loop(ev_run(s->a), leave); if (leave) return r; ev_used = mark; }
            case ST_DO:
                for (;;) { const int r = ev_loop(ev_run(s->a), leave); if (leave) return r; if (!ev_num(s->e, c)) return DO_FAIL; if (!c) return DO_NEXT; ev_used = mark; }
            case ST_FOR:
                for (;;) {
                    if (s->e && !ev_num(s->e, c)) return DO_FAIL;
                    if (!c) return DO_NEXT;
                    const int r = ev_loop(ev_run(s->a), leave);
                    if (leave) return r;
                    if (s->e2 && !ev_drop(s->e2)) return DO_FAIL;
                    ev_used = mark;
                }
            case ST_SWITCH: {
                if (!ev_num(s->e, c)) return DO_FAIL;
                if (nested_case(s->a->a, true)) return DO_FAIL;
                Stmt* to = nullptr;
                const bool u = is_unsigned(s->e->t);
                for (Stmt* q = s->a->a; q && !to; q = q->next) if (q->k == ST_CASE && (u ? (uint64_t)c >= (uint64_t)q->lo && (uint64_t)c <= (uint64_t)q->hi : c >= q->lo && c <= q->hi)) to = q;
                for (Stmt* q = s->a->a; q && !to; q = q->next) if (q->k == ST_DEFAULT) to = q;
                const int r = ev_list(to);
                ev_nvars = vars;
                return r == DO_BREAK ? (int)DO_NEXT : r;
            }
            case ST_BREAK: return DO_BREAK;
            case ST_CONTINUE: return DO_CONTINUE;
            case ST_RETURN: return !s->e || is_void(s->e->t) ? (!s->e || ev_drop(s->e) ? DO_RETURN : DO_FAIL) : ev(s->e, ev_result) ? DO_RETURN : DO_FAIL;
            default: return DO_FAIL;
        }
    }
    // Runs `ev` from the outside
    __device__ __noinline__ bool evaluate(Expr* e, int64_t* out) {
        if (!ev_mem) {
            ev_cap = cap / 128;
            ev_mem = (int64_t*)(mem + used);
            if (used + ev_cap * 8 + (1u << 25) > cap) { ev_mem = nullptr; return false; }
            used += ev_cap * 8;
            ev_vars = make<Local>(4096);
        }
        const uint32_t vars = ev_nvars, base = ev_base, dp = ev_depth, steps_was = ev_steps;
        const uint64_t mark = ev_used;
        int64_t* const result = ev_result;
        ev_base = ev_nvars;
        if (!ev_depth) ev_steps = 0;
        const uint64_t n = is_ref(e->t) ? 1 : cells_of(e->t);
        int64_t* q = ev_alloc(n);
        const bool ok = q && !bad() && ev(e, q) && !bad();
        for (uint64_t i = 0; ok && i < n; i++) out[i] = q[i];
        if (ev_depth) ev_steps += steps_was;
        ev_nvars = vars; ev_base = base; ev_depth = dp; ev_used = mark; ev_result = result;
        return ok;
    }
    // The cells of a variable with a constant value, or nullptr
    __device__ __noinline__ int64_t* var_cells(Var* v) {
        if (v->constant == 1) return v->cells;
        if (v->constant == 2 || v->is_param) return nullptr;
        if (!v->is_constexpr && !((v->t->cv & CV_CONST) && (is_int(v->t) || v->t->k == TY_ENUM))) return nullptr;
        if (!v->checked) read_member_value(v);
        if (!v->checked || v->evaluating || bad() || !v->e) return nullptr;
        if (is_ref(v->t)) return nullptr;
        v->evaluating = true;
        const uint64_t n = cells_of(v->t);
        int64_t* q = n < (1u << 24) ? make<int64_t>(n) : nullptr;
        const bool ok = q && evaluate(v->e, q);
        v->evaluating = false;
        for (uint64_t i = 0; ok && i < n; i++) if ((uint64_t)q[i] >= (uint64_t)ev_mem && (uint64_t)q[i] < (uint64_t)(ev_mem + ev_cap)) { v->constant = 2; return nullptr; }   // points to something that is gone
        v->constant = ok ? 1 : 2;
        v->cells = q;
        return ok ? q : nullptr;
    }
    __device__ bool constant_var(Var* v, int64_t& out) { int64_t* q = is_scalar(v->t) && !is_ref(v->t) ? var_cells(v) : nullptr; if (q) out = *q; return q != nullptr; }
    __device__ __noinline__ bool constant_try(Expr* e, int64_t& v) {
        if (bad() || e->k == E_LIST || e->k == E_OVERLOADS || !is_scalar(e->t)) return false;
        if (e->k == E_INT) { v = e->v; return true; }
        const char* why = constant_problem;
        const bool ok = evaluate(e, &v);
        constant_problem = why;
        return ok;
    }
    __device__ __noinline__ int64_t constant_of(Expr* e, uint32_t tok) {
        if (bad()) return 0;
        e = scalar(e);
        if (bad()) return 0;
        if (!is_int(e->t) && e->t->k != TY_ENUM) { fail(tok, "this has to be a constant whole number"); return 0; }
        int64_t v = 0;
        if (!constant_try(e, v) && !bad()) fail(tok, "this has to be constant");
        return v;
    }
    __device__ int64_t constant() { const uint32_t tok = p; return constant_of(conditional(), tok); }
    __device__ __noinline__ int64_t truth_constant(Expr* e, uint32_t tok) { return constant_of(boolean(e), tok); }
