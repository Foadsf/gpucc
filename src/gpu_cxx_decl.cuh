    // Included inside struct Compiler of gpu_cxx.cuh: declarations, classes and templates.

    struct State { uint32_t p; Scope* sc; Func* fn; int pack_at, trial; bool pattern, failed, no_gt; Class* list_for; };
    uint32_t generic_lambdas;   // how many there are
    // The name of the template parameter that the `auto` at a token stands for
    __device__ __noinline__ Name* auto_name(uint32_t tok) {
        char s[16];
        uint32_t n = 0;
        s[n++] = '#';
        for (uint32_t v = tok; v; v /= 10) s[n++] = (char)('0' + v % 10);
        char* q = make<char>(n + 1);
        memcpy(q, s, n);
        return intern(q, n);
    }
    bool no_gt;                 // inside template arguments, > ends the expression
    int  c_linkage;
    __device__ State save() const { State s{}; s.p = p; s.sc = sc; s.fn = fn; s.pack_at = pack_at; s.trial = trial; s.pattern = pattern; s.failed = failed; s.no_gt = no_gt; return s; }
    __device__ void restore(const State& s) { p = s.p; sc = s.sc; fn = s.fn; pack_at = s.pack_at; trial = s.trial; pattern = s.pattern; failed = s.failed; no_gt = s.no_gt; }
    // For something that belongs elsewhere in the file and is not part of what is being tried.
    __device__ void go_to(uint32_t at, Scope* s) { p = at; sc = s; pack_at = -1; trial = 0; pattern = false; no_gt = false; failed = false; }

    struct Specs {
        Type*    t;
        bool     is_typedef, is_static, is_extern, is_inline, is_constexpr, is_tls, is_friend, is_virtual, is_explicit, is_mutable, no_type;
        Attrs    at;
        uint32_t tok;
    };
    struct QName {
        Scope*   in;             // the scope named before the last ::
        Name*    name;
        TArg*    targs; uint32_t ntargs;
        bool     has_targs, dep, qualified;
        uint8_t  kind, op;       // FnKind
        Type*    conv;
        uint32_t tok;
        Decl*    d;              // what it names, if it was looked up on the way
    };
    struct Declr {
        QName    q;
        uint32_t nothrow_at;
        bool     named, is_fn, no_throw, is_const, is_mutable, deleted, defaulted, has_params, is_override, is_final;
        Type*    t;
        Param*   params; uint32_t nparams;
        Attrs    at;
    };

    // ---- attributes
    __device__ __noinline__ void attribute(Attrs& a) {
        const Tok& t = toks[p];
        const char* s = src + t.off;
        uint32_t n = t.len;
        while (n > 4 && s[0] == '_' && s[1] == '_' && s[n - 1] == '_' && s[n - 2] == '_') { s += 2; n -= 4; }
        auto is = [&](const char* w) { return text_len(w) == n && differ(w, s, n) == 0; };
        const uint32_t arg = kind(1) == P_LPAR ? p + 2 : 0;
        if (is("aligned")) {
            if (!arg) a.align = 16;
            else { p = arg; const int64_t v = constant(); if (v > 0 && (uint64_t)v > a.align) a.align = (uint32_t)v; if (kind() != P_RPAR) fail("expected ')'"); p++; return; }
        }
        else if (is("packed")) a.packed = true;
        else if (is("no_unique_address")) a.no_unique = true;
        else if (is("noinline")) a.noinline_ = true;
        else if (is("always_inline")) a.always_inline = true;
        else if (is("weak")) a.weak = true;
        else if (is("used")) a.used = true;
        else if (is("noreturn")) a.noreturn = true;
        else if (is("constructor")) a.constructor = true;
        else if (is("unused") || is("maybe_unused")) a.unused = true;
        else if (is("section")) a.section = arg;
        else if (is("alias")) a.alias = arg;
        else if (is("gpucc_kernel")) a.kernel = true;
        else if (is("gpucc_argument")) a.argument = arg && src[toks[arg].off] == '2' ? 2 : 1;
        else if (is("visibility")) a.visibility = arg;
        else if (is("cleanup") || is("vector_size") || is("ext_vector_type") || is("mode")) { if (!in_c_header()) fail("gpucc does not know this attribute in C++:", t.name); }
        p++;
        if (kind() == P_LPAR) skip();
    }
    __device__ bool in_c_header() const { return c_linkage > 0; }
    __device__ __noinline__ void attributes(Attrs& a) {
        for (;;) {
            if (kind() == K_ATTRIBUTE && kind(1) == P_LPAR && kind(2) == P_LPAR) {
                const uint32_t end = match[p + 1] + 1;
                p += 3;
                while (kind() != P_RPAR && kind() != T_EOF) { if (!accept(P_COMMA)) { if (toks[p].name) attribute(a); else { fail("expected the name of an attribute"); return; } } }
                p = end;
            } else if (kind() == P_LBR && kind(1) == P_LBR) {
                const uint32_t end = match[p] + 1;
                p += 2;
                while (kind() != P_RBR && kind() != T_EOF) {
                    if (accept(P_COMMA)) continue;
                    if (!toks[p].name) { fail("expected the name of an attribute"); return; }
                    if (kind(1) == P_SCOPE) p += 2;
                    attribute(a);
                }
                p = end;
            } else if (kind() == K_ALIGNAS) {
                p++;
                expect(P_LPAR, "expected '('");
                const int64_t v = type_ahead() ? (int64_t)align_of(type_id_()) : constant();
                expect(P_RPAR, "expected ')'");
                if (v > 0 && (uint64_t)v > a.align) a.align = (uint32_t)v;
            } else if (kind() == K_EXTENSION) p++;
            else return;
        }
    }
    __device__ __noinline__ void asm_label(Attrs& a) {
        if (kind() == K_ASM && kind(1) == P_LPAR) { p++; a.asm_label = p + 1; skip(); }
    }

    // ---- names
    __device__ __noinline__ Name* op_name(uint8_t op) {
        const char* s = "operator?";
        switch (op) {
            case P_LPAR: s = "operator()"; break; case P_LBR: s = "operator[]"; break; case P_ARROW: s = "operator->"; break; case P_ARROWSTAR: s = "operator->*"; break;
            case P_PLUS: s = "operator+"; break; case P_MINUS: s = "operator-"; break; case P_STAR: s = "operator*"; break; case P_SLASH: s = "operator/"; break;
            case P_PCT: s = "operator%"; break; case P_XOR: s = "operator^"; break; case P_AND: s = "operator&"; break; case P_OR: s = "operator|"; break;
            case P_TILDE: s = "operator~"; break; case P_NOT: s = "operator!"; break; case P_ASSIGN: s = "operator="; break; case P_LT: s = "operator<"; break;
            case P_GT: s = "operator>"; break; case P_LE: s = "operator<="; break; case P_GE: s = "operator>="; break; case P_EQ: s = "operator=="; break; case P_NE: s = "operator!="; break;
            case P_LAND: s = "operator&&"; break; case P_LOR: s = "operator||"; break; case P_SHL: s = "operator<<"; break; case P_SHR: s = "operator>>"; break;
            case P_PLUSEQ: s = "operator+="; break; case P_MINUSEQ: s = "operator-="; break; case P_STAREQ: s = "operator*="; break; case P_SLASHEQ: s = "operator/="; break;
            case P_PCTEQ: s = "operator%="; break; case P_XOREQ: s = "operator^="; break; case P_ANDEQ: s = "operator&="; break; case P_OREQ: s = "operator|="; break;
            case P_SHLEQ: s = "operator<<="; break; case P_SHREQ: s = "operator>>="; break; case P_INC: s = "operator++"; break; case P_DEC: s = "operator--"; break; case P_COMMA: s = "operator,"; break;
            case K_NEW: s = "operator new"; break; case K_DELETE: s = "operator delete"; break; case K_AUTO: s = "operator new[]"; break; case K_VOID: s = "operator delete[]"; break;
            default: break;
        }
        return intern(s);
    }
    __device__ __noinline__ void operator_name(QName& q) {   // behind `operator`
        const uint8_t k = kind();
        q.kind = F_OP; q.op = k;
        if (k == K_NEW || k == K_DELETE) { p++; if (kind() == P_LBR) { p += 2; q.op = k == K_NEW ? K_AUTO : K_VOID; } }
        else if (k == P_LPAR || k == P_LBR) p += 2;
        else if (k == P_GT && toks[p].glued && kind(1) == P_GT) { p += 2; q.op = P_SHR; }
        else if (k == P_GT && toks[p].glued && kind(1) == P_GE) { p += 2; q.op = P_SHREQ; }
        else if (k >= P_PLUS && k <= P_DEC) p++;
        else if (k == P_TILDE || k == P_NOT || k == P_ARROW || k == P_ARROWSTAR || k == P_COMMA) p++;
        else if (k == T_STR) { fail("gpucc does not know user-defined literals"); return; }
        else {
            q.kind = F_CONV; q.op = 0;
            Specs s{};
            specifiers(s, false);
            Type* t = s.t;
            while (kind() == P_STAR || kind() == P_AND || kind() == P_LAND || kind() == K_CONST || kind() == K_VOLATILE) t = pointer_part(t);
            q.conv = t;
            q.name = intern("operator ");
            return;
        }
        q.name = op_name(q.op);
    }
    uint32_t constructor_at;   // the second X of X::X()
    // x, a::b, ::c, d<int>::e, ~f, operator+. Template arguments are read if the name is a template.
    __device__ __noinline__ bool qualified_name(QName& q, bool declaring = false) {
        q.tok = p;
        if (accept(P_SCOPE)) { q.in = global; q.qualified = true; }
        for (;;) {
            q.tok = p; q.d = nullptr; q.has_targs = false;
            if (constructor_at && p == constructor_at) return true;
            accept(K_TEMPLATE);
            if (kind() == K_OPERATOR) { p++; operator_name(q); return !bad(); }
            if (kind() == P_TILDE) { p++; if (kind() == K_DECLTYPE) { p++; skip(); } else if (!accept(T_ID)) fail("expected the name of a class"); if (kind() == P_LT) { const uint32_t e = angle_end(p); if (e) p = e; } q.kind = F_DTOR; q.name = intern("~"); return !bad(); }
            if (kind() != T_ID) { fail("expected a name"); return false; }
            q.name = toks[p].name;
            p++;
            if (kind() != P_LT && kind() != P_SCOPE) return true;
            const bool more = kind() == P_SCOPE;
            Decl* d = q.dep ? nullptr : q.in ? find_member_of(q.in, q.name) : lookup(q.name, more);
            if (more && d) d = as_type(d);
            if (kind() == P_LT) {
                Decl* f = d;
                while (f && f->k != D_TEMPLATE) f = f->next;
                Template* t = f ? f->tm : nullptr;
                if (!t && d && d->k == D_TYPE && d->t->k == TY_CLASS && d->t->cls->tm) t = d->t->cls->tm;   // the class by its own name
                if (!t && !q.dep) return true;   // a < b
                if (declaring && t && t->k == 0) { }
                const uint32_t e = angle_end(p);
                if (!t) { if (!e) return true; p = e; q.has_targs = true; }
                else {
                    if (t->k == 0 && !e) return true;
                    template_args(q.targs, q.ntargs);
                    q.has_targs = true;
                    if (bad()) return false;
                    if (t->k == 1 || t->k == 2) { Type* ty = instance_type(t, q.targs, q.ntargs); if (!ty) return false; q.d = make<Decl>(); q.d->k = D_TYPE; q.d->t = ty; q.d->name = q.name; d = q.d; }
                }
                if (kind() != P_SCOPE) { if (!q.d) q.d = d; return true; }
            }
            if (kind() == P_SCOPE && (kind(1) == P_STAR)) { fail("gpucc does not know pointers to members"); return false; }
            p++;
            q.qualified = true;
            if (q.dep) continue;
            if (!d) { fail(q.tok, "this name is not declared:", q.name); return false; }
            if (d->k == D_NS) q.in = d->ns;
            else if (d->k == D_TYPE && d->t->k == TY_CLASS) { if (!d->t->cls->completing) complete(d->t->cls); q.in = d->t->cls->scope; }
            else if (d->k == D_TYPE && d->t->k == TY_ENUM) q.in = d->t->en->items ? d->t->en->items : d->t->en->scope;
            else if (d->k == D_TYPE && d->t->dep) q.dep = true;
            else { fail(q.tok, "this is not a class or namespace:", q.name); return false; }
        }
    }
    __device__ Decl* resolve(QName& q, bool want_type = false) {
        if (q.d) return q.d;
        if (q.dep || !q.name) return nullptr;
        Decl* d = q.in ? find_member_of(q.in, q.name) : lookup(q.name, want_type);
        if (want_type) d = as_type(d);
        return q.d = d;
    }
    __device__ static bool is_type_pack(Decl* d) { return d && d->k == D_PACK && d->val == TArg::TYPE; }
    // Behind the name of a class template without arguments: is this `C c(1);`, `C(1)` or `C{1}`?
    __device__ bool argument_free_ahead(uint32_t at = 0) { return kind(at) == T_ID || kind(at) == P_LPAR || kind(at) == P_LBC; }
    __device__ bool guide_ahead() { const uint32_t at = p + (kind() == K_EXPLICIT); return kind_at(at) == T_ID && kind_at(at + 1) == P_LPAR && kind_at(match[at + 1] + 1) == P_ARROW; }
    __device__ bool underlying_ahead() { return kind() == T_ID && kind(1) == P_LPAR && is_word_(toks[p].name, "__underlying_type"); }
    // Does a type start at the current token?
    __device__ __noinline__ bool type_ahead() {
        switch (kind()) {
            case K_AUTO: case K_BOOL: case K_CHAR: case K_CHAR16: case K_CHAR32: case K_CLASS: case K_CONST: case K_DECLTYPE: case K_DOUBLE: case K_ENUM: case K_FLOAT: case K_INT:
            case K_INT128: case K_LONG: case K_SHORT: case K_SIGNED: case K_STRUCT: case K_TYPENAME: case K_TYPEOF: case K_UNION: case K_UNSIGNED: case K_VOID: case K_VOLATILE: case K_WCHAR: return true;
            case T_ID: {
                if (underlying_ahead()) return true;
                if (kind(1) != P_SCOPE && kind(1) != P_LT) { Decl* d = lookup(toks[p].name); return d && (d->k == D_TYPE || is_type_pack(d) || (d->k == D_TEMPLATE && d->tm->k == 1 && argument_free_ahead(1))); }
                break;
            }
            case P_SCOPE: break;
            default: return false;
        }
        const State s = save();
        const uint32_t end_used = p;
        trial++;
        QName q{};
        const bool ok = qualified_name(q);
        Decl* d = ok && q.kind == F_PLAIN ? resolve(q) : nullptr;
        const bool yes = ok && ((d && (d->k == D_TYPE || (d->k == D_TEMPLATE && d->tm->k == 1 && !q.has_targs && argument_free_ahead()))) || (q.dep && pattern));
        trial--;
        restore(s);
        (void)end_used;
        return yes;
    }
    __device__ __noinline__ bool declaration_ahead() {
        switch (kind()) {
            case K_STATIC: case K_EXTERN: case K_TYPEDEF: case K_CONSTEXPR: case K_INLINE: case K_REGISTER: case K_THREAD_LOCAL: case K_ALIGNAS: case K_USING: case K_STATIC_ASSERT: case K_STRUCT: case K_CLASS: case K_UNION: case K_ENUM: case K_MUTABLE: return true;
            case K_ATTRIBUTE: { const uint32_t at = p; Attrs a{}; attributes(a); const bool yes = declaration_ahead(); p = at; return yes; }
            case P_LBR: return false;
            case K_EXTENSION: { p++; const bool yes = declaration_ahead(); p--; return yes; }
            default: break;
        }
        if (!type_ahead()) return false;
        // T(x), T{...} and T::f() are expressions
        if (kind() == T_ID || kind() == P_SCOPE || (kind() >= K_ALIGNAS && kind(1) == P_LPAR) || kind(1) == P_LBC) {
            const State s = save();
            trial++;
            if (kind() == T_ID || kind() == P_SCOPE) { QName q{}; qualified_name(q); }
            else if (kind() == K_DECLTYPE || kind() == K_TYPEOF) { p++; skip(); }
            else p++;
            bool yes = true;
            if (kind() == P_LBC) yes = false;
            else if (kind() == P_LPAR) {
                uint32_t q = p + 1;
                while (kind_at(q) == P_STAR || kind_at(q) == P_AND || kind_at(q) == P_LAND || kind_at(q) == K_CONST || kind_at(q) == K_VOLATILE || kind_at(q) == K_RESTRICT) q++;
                // T (*), T (&)[n]: a parameter without a name. T (*x)(...): most likely a declaration
                yes = q > p + 1 && (q == match[p] || (kind_at(q) == T_ID && (kind_at(match[p] + 1) == P_LPAR || kind_at(match[p] + 1) == P_LBR)));
            }
            trial--;
            restore(s);
            return yes;
        }
        return true;
    }

    // ---- types
    // X( in class X, X::X( or X::~X(
    __device__ __noinline__ bool constructor_ahead() {
        if (kind() == T_ID && kind(1) == P_LPAR) { Class* c = class_around(sc); return c && sc->k != S_BLOCK && c->name == toks[p].name; }
        uint32_t q = p;
        if (kind_at(q) == P_SCOPE) q++;
        Name* before = nullptr;
        while (kind_at(q) == T_ID) {
            before = toks[q].name;
            q++;
            if (kind_at(q) == P_LT) { const uint32_t e = angle_end(q); if (!e) return false; q = e; }
            if (kind_at(q) != P_SCOPE) return false;
            q++;
            if (kind_at(q) == P_TILDE) return true;
            if (kind_at(q) == K_OPERATOR) { const uint8_t k = kind_at(q + 1); return k == T_ID || (k >= K_ALIGNAS && k != K_NEW && k != K_DELETE); }
            if (kind_at(q) == T_ID && toks[q].name == before && kind_at(q + 1) == P_LPAR) return true;
        }
        return false;
    }
    __device__ __noinline__ void specifiers(Specs& s, bool storage = true) {
        uint32_t longs = 0;
        bool is_short = false, is_signed = false, is_uns = false, any = false;
        uint8_t base = 0, cv = 0;
        s.tok = p;
        for (;;) {
            const uint8_t k = kind();
            switch (k) {
                case K_CONST: cv |= CV_CONST; p++; continue;
                case K_VOLATILE: cv |= CV_VOLATILE; p++; continue;
                case K_RESTRICT: case K_EXTENSION: p++; continue;
                case K_ATTRIBUTE: case K_ALIGNAS: attributes(s.at); continue;
                case P_LBR: if (kind(1) == P_LBR && !any && !s.t) { attributes(s.at); continue; } break;
                case K_LONG: longs++; any = true; p++; continue;
                case K_SHORT: is_short = any = true; p++; continue;
                case K_SIGNED: is_signed = any = true; p++; continue;
                case K_UNSIGNED: is_uns = any = true; p++; continue;
                case K_BOOL: base = TY_BOOL; any = true; p++; continue;
                case K_CHAR: base = TY_CHAR; any = true; p++; continue;
                case K_CHAR16: base = TY_CHAR16; any = true; p++; continue;
                case K_CHAR32: base = TY_CHAR32; any = true; p++; continue;
                case K_WCHAR: base = TY_WCHAR; any = true; p++; continue;
                case K_INT: if (!base) base = TY_INT; any = true; p++; continue;
                case K_INT128: base = TY_I128; any = true; p++; continue;
                case K_FLOAT: base = TY_FLOAT; any = true; p++; continue;
                case K_DOUBLE: base = TY_DOUBLE; any = true; p++; continue;
                case K_VOID: base = TY_VOID; any = true; p++; continue;
                case K_AUTO: {
                    Decl* d = generic_lambdas ? lookup(auto_name(p)) : nullptr;   // a parameter of a generic lambda
                    if (d && d->k == D_PACK) s.t = pack_element(d).t; else s.t = d ? d->t : t_auto;
                    p++;
                    continue;
                }
                case K_TYPENAME: p++; continue;
                default: break;
            }
            if (storage) switch (k) {
                case K_TYPEDEF: s.is_typedef = true; p++; continue;
                case K_STATIC: s.is_static = true; p++; continue;
                case K_EXTERN: s.is_extern = true; p++; continue;
                case K_INLINE: s.is_inline = true; p++; continue;
                case K_CONSTEXPR: s.is_constexpr = true; p++; continue;
                case K_THREAD_LOCAL: s.is_tls = true; p++; continue;
                case K_FRIEND: s.is_friend = true; p++; continue;
                case K_VIRTUAL: s.is_virtual = true; p++; continue;
                case K_EXPLICIT: s.is_explicit = true; p++; if (kind() == P_LPAR) skip(); continue;
                case K_MUTABLE: s.is_mutable = true; p++; continue;
                case K_REGISTER: p++; continue;
                default: break;
            }
            if (any || s.t) break;
            if (k == K_STRUCT || k == K_CLASS || k == K_UNION) { s.t = class_specifier(s); if (!s.t) return; continue; }
            if (k == K_ENUM) { s.t = enum_specifier(); if (!s.t) return; continue; }
            if (k == K_DECLTYPE || k == K_TYPEOF) {
                p++;
                if (kind() != P_LPAR) { fail("expected '('"); return; }
                const uint32_t end = match[p];
                p++;
                if (k == K_DECLTYPE && kind() == K_AUTO) { s.t = t_auto_as_is; p = end + 1; continue; }
                if (pattern) { s.t = t_dep; p = end + 1; continue; }
                if (k == K_TYPEOF && type_ahead()) s.t = unref(type_id_());
                else {
                    unevaluated++;
                    Expr* e = expression();
                    unevaluated--;
                    e = no_code(e);
                    if (bad()) return;
                    if (k == K_TYPEOF) s.t = e->t->unq;
                    else s.t = decltype_of(e);
                }
                if (p != end) { fail("expected ')'"); return; }
                p++;
                continue;
            }
            if (underlying_ahead()) {
                const uint32_t end = match[p + 1];
                p += 2;
                Type* t = type_id_();
                if (bad()) return;
                if (p != end) { fail("expected ')'"); return; }
                p++;
                if (pattern && t->dep) { s.t = t_dep; continue; }
                if (t->k != TY_ENUM) { fail(end, "this is not an enumeration"); return; }
                s.t = t->en->under;
                continue;
            }
            if ((k == T_ID || k == P_SCOPE) && !constructor_ahead()) {
                const uint32_t at = p;
                if (k == T_ID && kind(1) != P_SCOPE && kind(1) != P_LT) { Decl* d = lookup(toks[p].name); if (is_type_pack(d)) { s.t = pack_element(d).t; p++; continue; } }
                QName q{};
                if (!qualified_name(q)) return;
                if (q.dep) { s.t = t_dep; continue; }
                Decl* d = resolve(q, true);
                if (d && d->k == D_TYPE) { s.t = d->t; continue; }
                if (d && d->k == D_TEMPLATE && d->tm->k == 1 && !q.has_targs && argument_free_ahead()) { Type w{}; w.k = TY_AUTO; w.tm = d->tm; s.t = make_type(w); continue; }
                if (d && d->k == D_TEMPLATE && d->tm->k == 1) { fail(at, "this template needs its arguments:", q.name); return; }
                p = at;
                if (d || lookup(q.name)) break;
                fail(at, "this type is not declared:", q.name);
                return;
            }
            break;
        }
        if (any) {
            uint8_t k = base ? base : (uint8_t)TY_INT;
            if (k == TY_CHAR) k = is_uns ? TY_UCHAR : is_signed ? TY_SCHAR : TY_CHAR;
            else if (k == TY_I128) k = is_uns ? TY_U128 : TY_I128;
            else if (k == TY_DOUBLE) k = longs ? TY_LDOUBLE : TY_DOUBLE;
            else if (k == TY_INT) k = is_short ? (is_uns ? TY_USHORT : TY_SHORT) : longs > 1 ? (is_uns ? TY_ULLONG : TY_LLONG) : longs ? (is_uns ? TY_ULONG : TY_LONG) : is_uns ? TY_UINT : TY_INT;
            s.t = basic[k];
        }
        if (s.t && cv) s.t = qual(s.t, cv);
        if (!s.t) s.no_type = true;
        if (s.is_constexpr) s.is_inline = s.is_inline || false;
    }
    __device__ __noinline__ Type* pointer_part(Type* t) {
        const uint8_t k = kind();
        p++;
        if (k == P_STAR) { if (is_ref(t)) { fail("there are no pointers to references"); return t; } return ptr(t); }
        if (k == P_AND) return lref(t);
        if (k == P_LAND) return rref(t);
        if (k == K_CONST) return qual(t, CV_CONST);
        if (k == K_VOLATILE) return qual(t, CV_VOLATILE);
        return t;
    }
    // Is this ( the start of parameters, and not of an initial value?
    __device__ __noinline__ bool parameters_ahead() {
        const uint32_t at = p;
        p++;
        bool yes = kind() == P_RPAR || kind() == P_ELL || kind() == K_ATTRIBUTE || kind() == K_REGISTER;
        if (!yes && type_ahead()) {
            yes = true;
            if (kind() == T_ID || kind() == P_SCOPE || (kind() >= K_ALIGNAS && (kind(1) == P_LPAR || kind(1) == P_LBC))) yes = declaration_ahead();
        }
        p = at;
        return yes;
    }
    __device__ __noinline__ Type* parameter_type(Type* t) {
        if (t->k == TY_ARRAY) return ptr(t->base);
        if (t->k == TY_FUNC) return ptr(t);
        return t;
    }
    // Ends of an argument or parameter that is a pack expansion: x..., or 0
    __device__ __noinline__ uint32_t expansion_end(uint32_t q, uint8_t close) {
        for (; q < ntoks; q++) {
            const uint8_t k = toks[q].k;
            if (k == P_LPAR || k == P_LBR || k == P_LBC) q = match[q];
            else if (k == P_LT && toks[q - 1].k == T_ID) { const uint32_t e = angle_end(q); if (e) q = e - 1; }
            else if (k == P_COMMA || k == close || k == P_RPAR || k == P_RBC || k == P_RBR || k == P_SEMI || k == T_EOF) return toks[q - 1].k == P_ELL && toks[q - 2].k != P_LPAR ? q - 1 : 0;
        }
        return 0;
    }
    // How many elements the packs in a range of tokens have, or -1 if there is none
    __device__ __noinline__ int64_t pack_size(uint32_t from, uint32_t to) {
        for (uint32_t q = from; q < to; q++) {
            if (toks[q].k == K_SIZEOF && toks[q + 1].k == P_ELL && match[q + 2]) { q = match[q + 2]; continue; }
            if (q + 1 < to && toks[q + 1].k == P_ELL) continue;   // these have an expansion of their own
            if ((toks[q].k != T_ID && !(toks[q].k == K_AUTO && generic_lambdas)) || toks[q - 1].k == P_DOT || toks[q - 1].k == P_ARROW) continue;
            Decl* d = lookup(toks[q].k == K_AUTO ? auto_name(q) : toks[q].name);
            if (d && (d->k == D_PACK || d->k == D_VARPACK)) return d->pack->n;
        }
        return -1;
    }
    __device__ __noinline__ void parameters(Declr& d) {   // behind (
        List<Param> l{};
        bool variadic = false;
        Scope* inner = new_scope(S_BLOCK, sc);
        Scope* outer = sc;
        sc = inner;
        if (kind() == K_VOID && kind(1) == P_RPAR) p++;
        while (kind() != P_RPAR && !bad()) {
            if (accept(P_ELL)) { variadic = true; break; }
            const uint32_t start = p;
            uint32_t next = start;
            // A... args: one parameter for each element
            int64_t many = 1;
            uint32_t ell = 0;
            for (uint32_t q = p; q < ntoks; q++) {
                const uint8_t k = toks[q].k;
                if (k == P_LPAR || k == P_LBR || k == P_LBC) { q = match[q]; continue; }
                if (k == P_LT && toks[q - 1].k == T_ID) { const uint32_t e = angle_end(q); if (e) q = e - 1; continue; }
                if (k == P_ELL) { ell = q; break; }
                if (k == P_COMMA || k == P_RPAR || k == P_ASSIGN || k == T_EOF) break;
            }
            const int before = pack_at;
            // In the pattern of a template its own packs stay open, those of the class around it are known.
            const int64_t known = ell ? pack_size(start, ell) : -1;
            const bool now = ell && (!pattern || known >= 0);
            if (now) { many = known; if (many < 0) { fail(ell, "'...' without a pack in front of it"); break; } }
            Name* pack_name = nullptr;
            const uint32_t first = l.n;
            for (int64_t i = 0; i < (many ? many : 1) && !bad(); i++) {
                p = start;
                if (now) pack_at = many ? (int)i : 0;
                Specs s{};
                if (ell && !many) {   // no parameter at all
                    p = ell + 1;
                    if (kind() == T_ID) { pack_name = toks[p].name; p++; }
                    next = p;
                    break;
                }
                specifiers(s);
                if (!s.t) { if (!bad()) fail("expected a parameter"); break; }
                Declr dd{};
                Type* t = s.t;
                declarator(dd, t, true);
                if (bad()) break;
                Param q{};
                q.name = dd.named ? dd.q.name : nullptr;
                pack_name = q.name;
                q.t = parameter_type(dd.t);
                q.tok = start;
                q.pack = ell && !now;
                if (kind() == P_ASSIGN) { p++; q.def = p; skip_value(); }
                push(l, q);
                if (q.name) { Decl* v = declare(inner, q.name, D_VAR, p); v->var = make<Var>(); v->var->t = q.t; v->var->name = q.name; v->var->is_param = true; v->t = q.t; }
                next = p;
            }
            pack_at = before;
            p = next;
            if (ell && !pattern && pack_name) for (uint32_t i = first; i < l.n; i++) { l.p[i].name = pack_name; l.p[i].pack = true; }
            if (ell && !pattern && !many && pack_name) { Param q{}; q.name = pack_name; q.pack = true; q.t = nullptr; push(l, q); }   // an empty pack, removed below
            if (!accept(P_COMMA)) { if (accept(P_ELL)) variadic = true; break; }
        }
        sc = outer;
        expect(P_RPAR, "expected ')' behind the parameters");
        // empty packs stay as parameters without a type at the end of the array, behind nparams
        List<Type*> ts{};
        for (uint32_t i = 0; i < l.n; i++) if (l.p[i].t) push(ts, l.p[i].t->unq);
        Param* ps = make<Param>(l.n + 1);
        uint32_t n = 0;
        for (uint32_t i = 0; i < l.n; i++) if (l.p[i].t) ps[n++] = l.p[i];
        d.nparams = n;
        for (uint32_t i = 0; i < l.n; i++) if (!l.p[i].t) ps[n++] = l.p[i];
        d.params = ps;
        for (;;) {
            if (accept(K_CONST)) d.is_const = true;
            else if (accept(K_MUTABLE)) d.is_mutable = true;
            else if (kind() == K_VOLATILE || kind() == K_CONSTEXPR || kind() == P_AND || kind() == P_LAND) p++;
            else if (accept(K_NOEXCEPT)) { if (kind() == P_LPAR) { d.nothrow_at = p; skip(); } else d.no_throw = true; }
            else if (kind() == K_THROW && kind(1) == P_LPAR) { p++; if (kind(1) != P_RPAR) fail("C++17 has no lists of exceptions behind a function, only noexcept"); skip(); d.no_throw = true; }
            else if (kind() == K_ATTRIBUTE || (kind() == P_LBR && kind(1) == P_LBR)) attributes(d.at);
            else break;
        }
        asm_label(d.at);
        attributes(d.at);
        if (accept(P_ARROW)) {
            Scope* was = sc;
            sc = inner;
            if (pattern) { Type* r = type_id_(); d.t = r; }
            else d.t = type_id_();
            sc = was;
        }
        while (kind() == T_ID && (is_name(p, "override") || is_name(p, "final"))) { if (is_name(p, "final")) d.is_final = true; else d.is_override = true; p++; }
        if (d.t) d.t = func_type(d.t, ts.p, ts.n, variadic, d.is_const);
    }
    __device__ void skip_value() {   // up to , ) ; or } at this level
        while (kind() != P_COMMA && kind() != P_RPAR && kind() != P_SEMI && kind() != P_RBC && kind() != T_EOF) {
            if (kind() == P_LT && toks[p - 1].k == T_ID) { const uint32_t e = angle_end(p); if (e) { p = e; continue; } }
            skip();
        }
    }
    __device__ __noinline__ void suffixes(Declr& d) {
        if (kind() == P_LPAR && (d.has_params || parameters_ahead())) {
            d.is_fn = true;
            p++;
            parameters(d);
            return;
        }
        if (kind() == P_LBR && kind(1) != P_LBR) {
            p++;
            int64_t n = -1;
            if (kind() != P_RBR) {
                if (pattern) {
                    Decl* v = kind() == T_ID && kind(1) == P_RBR ? lookup(toks[p].name) : nullptr;
                    if (v && v->k == D_CONST && v->t == t_dep && v->val >= 0) { n = -2 - v->val; p++; }
                    else if (range_depends(p, match[p - 1])) { n = -1; p = match[p - 1]; d.t = t_dep; }
                    else n = constant();
                } else {
                    n = constant();
                    if (!bad() && n < 0) fail("an array needs a positive length");
                }
            }
            expect(P_RBR, "expected ']'");
            suffixes(d);
            if (d.t && !d.t->dep && (is_ref(d.t) || is_void(d.t) || d.t->k == TY_FUNC)) fail("there are no arrays of this type");
            if (d.t) d.t = array(d.t, n);
        }
    }
    __device__ __noinline__ bool range_depends(uint32_t from, uint32_t to) {
        for (uint32_t q = from; q < to; q++) if (toks[q].k == T_ID) { Decl* d = lookup(toks[q].name); if (d && (d->k == D_CONST || d->k == D_TYPE) && d->t && d->t->dep) return true; }
        return false;
    }
    // `*x[3]`, `(*f)(int)`, `&r`. Without a name if `abstract` allows it.
    __device__ __noinline__ void declarator(Declr& d, Type* t, bool abstract = false) {
        for (;;) {
            const uint8_t k = kind();
            if (k == P_STAR || k == P_AND || k == P_LAND || k == K_CONST || k == K_VOLATILE || k == K_RESTRICT) t = pointer_part(t);
            else if (k == K_ATTRIBUTE) attributes(d.at);
            else if (k == P_ELL) p++;
            else break;
        }
        d.t = t;
        if (kind() == P_LPAR && !(abstract && parameters_ahead())) {
            const uint32_t open = p, close = match[p];
            p = close + 1;
            Declr outer{};
            outer.t = t;
            suffixes(outer);
            const uint32_t end = p;
            p = open + 1;
            declarator(d, outer.t, abstract);
            if (p != close) { fail("expected ')'"); return; }
            if (outer.is_fn && !d.is_fn && d.t == outer.t) { d.is_fn = true; d.params = outer.params; d.nparams = outer.nparams; d.is_const = outer.is_const; }
            p = end;
            return;
        }
        if (kind() == T_ID || kind() == P_SCOPE || kind() == K_OPERATOR || kind() == P_TILDE) {
            if (!qualified_name(d.q, true)) return;
            d.named = true;
            d.q.d = nullptr;
            attributes(d.at);
        } else if (!abstract) { fail("expected a name"); return; }
        Scope* was = sc;
        if (d.q.in && d.q.in != sc) sc = d.q.in;
        suffixes(d);
        sc = was;
        if (d.q.kind == F_CONV && d.is_fn) d.t = func_type(d.q.conv, nullptr, 0, false, d.is_const);
    }
    __device__ __noinline__ Type* type_id_() {
        Specs s{};
        specifiers(s, false);
        if (!s.t) { if (!bad()) fail("expected a type"); return basic[TY_INT]; }
        Declr d{};
        declarator(d, s.t, true);
        if (!bad() && d.named) fail("a type has no name here");
        return bad() ? basic[TY_INT] : d.t;
    }

    // ---- enum
    __device__ __noinline__ Type* enum_specifier() {
        p++;
        bool scoped = accept(K_CLASS) || accept(K_STRUCT);
        Attrs at{};
        attributes(at);
        Name* n = nullptr;
        const uint32_t tok = p;
        if (kind() == T_ID) {
            if (kind(1) == P_SCOPE) { QName q{}; if (!qualified_name(q)) return nullptr; Decl* d = resolve(q, true); if (!d || d->k != D_TYPE) { fail(tok, "this enum is not declared:", q.name); return nullptr; } return d->t; }
            n = toks[p].name; p++;
        }
        Type* under = nullptr;
        if (kind() == P_COLON && (kind(1) != T_NUM)) { p++; Specs s{}; specifiers(s, false); if (bad()) return nullptr; under = s.t ? s.t->unq : nullptr; }
        Scope* home = sc;
        while (home->k == S_PARAMS) home = home->parent;
        Decl* old = n ? (kind() == P_LBC || kind() == P_SEMI ? find(home, n) : lookup(n, true)) : nullptr;
        old = as_type(old);
        Enum* en;
        if (old && old->k == D_TYPE && old->t->k == TY_ENUM && (kind() != P_LBC || !old->t->en->complete)) en = old->t->en;
        else {
            if (kind() != P_LBC && !under && !scoped) { fail(tok, "this enum is not declared:", n); return nullptr; }
            en = make<Enum>();
            en->name = n; en->scope = home; en->id = ++next_id; en->scoped = scoped;
            en->under = under ? under : basic[scoped ? TY_INT : TY_UINT];
            Type w{}; w.k = TY_ENUM; w.en = en;
            en->t = make_type(w);
            if (n) declare(home, n, D_TYPE, tok)->t = en->t;
            if (scoped) { en->items = new_scope(S_NS, home); en->items->name = n; }
        }
        if (kind() != P_LBC) return en->t;
        const uint32_t end = match[p];
        p++;
        Scope* to = en->items ? en->items : home;
        Scope* was = sc;
        if (en->items) { en->items->parent = sc; sc = en->items; }
        int64_t v = -1, lo = 0, hi = 0;
        bool big = false;   // above the largest long
        Type* vt = nullptr;
        List<Decl*> l{};
        Type* temp = under ? under : basic[TY_INT];
        while (kind() == T_ID && !bad()) {
            Name* m = toks[p].name;
            const uint32_t at_tok = p;
            p++;
            attributes(at);
            v++;
            if (accept(P_ASSIGN)) { Expr* e = conditional(); v = constant_of(e, at_tok); vt = e ? e->t : nullptr; if (vt && vt->k == TY_ENUM) vt = vt->en->under; big = vt && is_unsigned(vt) && v < 0; }
            if (big) hi = INT64_MAX;
            else { if (v < lo) lo = v; if (v > hi) hi = v; }
            Decl* d = declare(to, m, D_CONST, at_tok);
            d->val = v; d->t = under || scoped ? en->t : vt && (v > INT32_MAX || v < INT32_MIN || is_unsigned(vt)) ? vt->unq : v > INT32_MAX || v < INT32_MIN ? basic[TY_LONG] : temp;
            push(l, d);
            if (!accept(P_COMMA)) break;
        }
        sc = was;
        if (p != end) { fail("expected ',' or '}'"); return nullptr; }
        p++;
        if (!under && !scoped) en->under = basic[big ? TY_ULONG : lo < 0 ? (lo >= INT32_MIN && hi <= INT32_MAX ? TY_INT : TY_LONG) : hi <= (int64_t)UINT32_MAX ? TY_UINT : hi <= INT64_MAX ? TY_ULONG : TY_ULONG];
        if (!under && !scoped) en->prom = !big && lo >= INT32_MIN && hi <= INT32_MAX ? basic[TY_INT] : en->under;
        for (uint32_t i = 0; i < l.n; i++) l.p[i]->t = en->t;
        en->complete = true;
        return en->t;
    }

    // ---- classes
    __device__ __noinline__ Class* new_class(Name* n, Scope* parent, uint32_t tok) {
        Class* c = make<Class>();
        c->name = n; c->tok = tok; c->id = ++next_id; c->align = 1;
        c->scope = new_scope(S_CLASS, parent);
        c->scope->cls = c; c->scope->name = n;
        c->t = class_type(c);
        c->in_fn = fn;
        c->local = fn != nullptr;
        if (n) declare(c->scope, n, D_TYPE, tok)->t = c->t;
        return c;
    }
    __device__ __noinline__ Type* class_specifier(Specs& s) {
        const uint8_t key = kind();
        p++;
        Attrs at{};
        attributes(at);
        const uint32_t tok = p;
        Name* n = nullptr;
        QName q{};
        if (kind() == T_ID) {
            if (kind(1) == P_SCOPE || kind(1) == P_LT) {
                if (!qualified_name(q)) return nullptr;
                if (q.dep) return t_dep;
                Decl* d = resolve(q, true);
                if (!d || d->k != D_TYPE) { fail(tok, "this class is not declared:", q.name); return nullptr; }
                if (kind() != P_LBC) return d->t;
                if (d->t->k != TY_CLASS || d->t->cls->complete) { fail(tok, "this class is defined twice:", q.name); return nullptr; }
                class_body(d->t->cls, at, key);
                return bad() ? nullptr : d->t;
            }
            n = toks[p].name; p++;
        }
        const bool last = is_name(p, "final") && (kind(1) == P_LBC || kind(1) == P_COLON);
        if (last) p++;
        const bool body = kind() == P_LBC || (kind() == P_COLON && !bad());
        Scope* home = sc;
        while (home->k == S_PARAMS) home = home->parent;
        Decl* old = n ? as_type(body || (kind() == P_SEMI && !s.is_friend) ? find(home, n) : lookup(n, true)) : nullptr;
        if (old && old->k == D_TYPE && old->t->k != TY_CLASS) { fail(tok, "this is not a class:", n); return nullptr; }
        if (old && old->k != D_TYPE) old = nullptr;
        Class* c = old ? old->t->cls : nullptr;
        if (c && body && c->complete) { fail(tok, "this class is defined twice:", n); return nullptr; }
        if (!c) {
            // struct X in a parameter or a friend declares it in the namespace around
            if (!body && (kind() != P_SEMI || s.is_friend)) while (home->k != S_NS) home = home->parent;
            c = new_class(n, home, tok);
            c->is_union = key == K_UNION; c->is_struct = key == K_STRUCT;
            if (n) declare(home, n, D_TYPE, tok)->t = c->t;
        }
        if (body) { c->is_final = last; class_body(c, at, key); if (bad()) return nullptr; if (at.align > c->align) c->align = at.align; }
        return c->t;
    }
    __device__ __noinline__ Field* add_field(Class* c, Name* n, Type* t, uint32_t tok) {
        Type* whole = t;   // no reference and no pointer: the class of the member has to be known now, and is not `c` itself
        while (whole->k == TY_ARRAY) whole = whole->base;
        if (whole->k == TY_CLASS) { complete(whole->cls); if (!whole->cls->complete) fail(tok, "this needs the definition of", whole->cls->name); }
        if (c->nfields == c->cap_fields) {
            Field** old = c->fields;
            c->cap_fields = c->cap_fields ? c->cap_fields * 2 : 8;
            c->fields = make<Field*>(c->cap_fields);
            for (uint32_t i = 0; i < c->nfields; i++) c->fields[i] = old[i];
        }
        Field* f = make<Field>();
        f->name = n; f->t = t; f->cls = c; f->index = c->nfields;
        if (c->hiding) c->hides = true;
        c->fields[c->nfields++] = f;
        if (n) { if (Decl* d = find(c->scope, n)) if (d->k == D_FIELD) fail(tok, "this member is declared twice:", n); declare(c->scope, n, D_FIELD, tok)->field = f; }
        return f;
    }
    // The body of a class, from the bases or the `{`
    __device__ __noinline__ void class_body(Class* c, Attrs& at, uint8_t key) {
        c->completing = true;
        c->is_union = key == K_UNION; c->is_struct = key == K_STRUCT;
        if (accept(P_COLON)) {
            do {
                bool open = c->is_struct;
                while (kind() == K_PUBLIC || kind() == K_PRIVATE || kind() == K_PROTECTED || kind() == K_VIRTUAL) { if (kind() == K_VIRTUAL) fail("gpucc does not know virtual base classes"); else open = kind() == K_PUBLIC; p++; }
                const uint32_t tok = p;
                Specs s{};
                specifiers(s, false);
                if (bad()) return;
                const uint32_t ell = kind() == P_ELL ? p : 0;
                if (ell) { fail("gpucc does not know packs of base classes"); return; }
                if (!s.t || s.t->k != TY_CLASS) { fail(tok, "a base has to be a class"); return; }
                complete(s.t->cls);
                if (!s.t->cls->complete) { fail(tok, "this needs the definition of", s.t->cls->name); return; }
                Field* base = add_field(c, nullptr, s.t->unq, tok);
                if (s.t->cls->is_final) { fail(tok, "this class is final:", s.t->cls->name); return; }
                if (bad()) return;
                base->is_base = base->shares = true; base->is_public = open;
            } while (accept(P_COMMA));
        }
        if (kind() != P_LBC) { fail("expected '{'"); return; }
        c->hiding = !c->is_struct && !c->is_union;
        const uint32_t end = match[p];
        p++;
        Scope* was = sc;
        c->scope->parent = sc;
        sc = c->scope;
        Func* fn_was = fn;
        while (p < end && !bad()) member(c);
        sc = was; fn = fn_was;
        if (bad()) return;
        p = end + 1;
        attributes(at);
        find_virtual(c);
        if (bad()) return;
        layout(c, at);
        c->completing = false;
        c->complete = true;
        make_vtable(c);
    }
    __device__ __noinline__ void member(Class* c) {
        const uint8_t k = kind();
        if (k == P_SEMI) { p++; return; }
        if (k == K_PUBLIC || k == K_PRIVATE || k == K_PROTECTED) { c->hiding = k != K_PUBLIC; p++; expect(P_COLON, "expected ':'"); return; }
        if (k == K_USING) { using_declaration(); return; }
        if (k == K_STATIC_ASSERT) { static_assertion(); return; }
        if (k == K_TEMPLATE) { template_declaration(c); return; }
        Specs s{};
        specifiers(s);
        if (bad()) return;
        if (s.is_friend) {
            if (kind() == P_SEMI) { p++; return; }
            Declr d{};
            if (!s.t) { fail("expected a type"); return; }
            Scope* was = sc;
            declarator(d, s.t);
            if (bad()) return;
            if (!d.is_fn) { fail(s.tok, "a friend is a class or a function"); return; }
            Scope* home = sc;
            while (home->k != S_NS) home = home->parent;
            Func* f = declare_function(s, d, d.q.in ? d.q.in : home, nullptr);
            if (f && kind() == P_LBC) { f->def_scope = was; f->is_inline = true; }
            function_end(f);
            return;
        }
        if (accept(P_SEMI)) {
            if (s.t && s.t->k == TY_CLASS && !s.t->cls->name && !s.is_typedef) anonymous_member(c, s.t, s.tok);
            return;
        }
        for (bool first = true;; first = false) {
            Declr d{};
            if (kind() == P_COLON && s.t) { p++; const int64_t w = constant(); Field* f = add_field(c, nullptr, s.t, p); f->is_bits = true; f->width = (uint32_t)w; if (accept(P_COMMA)) continue; semi(); return; }
            const uint32_t tok = p;
            if (!s.t) {   // constructor, destructor, conversion
                if (kind() == T_ID && c->name == toks[p].name && kind(1) == P_LPAR) { d.q.kind = F_CTOR; d.q.name = c->name; d.q.tok = p; d.named = true; d.t = basic[TY_VOID]; d.has_params = true; p++; suffixes(d); }
                else if (kind() == P_TILDE || kind() == K_OPERATOR) { d.has_params = true; declarator(d, basic[TY_VOID]); }
                else { fail("expected a member"); return; }
            } else declarator(d, s.t);
            if (bad()) return;
            if (s.is_typedef) { add_typedef(c->scope, d, s, tok); }
            else if (d.is_fn) {
                Func* f = declare_function(s, d, c->scope, c);
                if (first && f && (kind() == P_LBC || kind() == P_COLON || kind() == P_ASSIGN || kind() == K_TRY)) { const bool was = f->is_inline; f->is_inline = true; function_end(f); if (f->is_pure) f->is_inline = was; return; }
            } else if (s.is_static) {
                Var* v = new_var(d.q.name, d.t, d.q.tok);
                v->cls = c; v->scope = c->scope; v->is_static = true; v->is_inline = s.is_inline || s.is_constexpr; v->is_constexpr = s.is_constexpr; v->is_tls = s.is_tls; v->at = s.at;
                if (s.is_constexpr) v->t = qual(v->t, CV_CONST);
                v->defined = v->is_inline;
                declare(c->scope, d.q.name, D_VAR, d.q.tok)->var = v;
                if (kind() == P_ASSIGN || kind() == P_LBC) {   // later, when the class is complete
                    v->init = p; v->init_scope = sc; v->in_template = true;
                    if (kind() == P_ASSIGN) p++;
                    skip_value();
                }
            } else {
                if (d.t->k == TY_AUTO) { fail(tok, "a member has a type"); return; }
                Field* f = add_field(c, d.q.name, d.t, tok); f->is_mutable = s.is_mutable; f->shares = s.at.no_unique || d.at.no_unique; f->argument = s.at.argument | d.at.argument;
                f->align = s.at.align > d.at.align ? s.at.align : d.at.align;
                if (accept(P_COLON)) { f->is_bits = true; f->width = (uint32_t)constant(); if (f->width > size_of(f->t) * 8) fail(tok, "this bit field is wider than its type:", d.q.name); }
                if (kind() == P_ASSIGN || kind() == P_LBC) { f->init = p; c->defaults = true; if (kind() == P_ASSIGN) p++; skip_value(); }
            }
            attributes(s.at);
            if (!accept(P_COMMA)) break;
        }
        semi();
    }
    __device__ __noinline__ void anonymous_member(Class* c, Type* t, uint32_t tok) {
        Field* f = add_field(c, nullptr, t, tok);
        f->anon = true;
        Class* in = t->cls;
        if (in->defaults) c->defaults = true;
        for (uint32_t i = 0; i < in->scope->cap; i++)
            for (Decl* d = in->scope->tab[i]; d; d = d->hnext) if (d->k == D_FIELD) { if (find(c->scope, d->name)) fail(tok, "this member is declared twice:", d->name); declare(c->scope, d->name, D_FIELD, tok)->field = d->field; }
    }
    // As the System V ABI and the C compiler behind this do it
    // The layout is that of the Itanium C++ ABI. An empty base takes no room, and what follows a base may begin in the
    // padding at its end; but no two objects of the same empty class have the same address.
    __device__ static uint8_t tucked(Field* f) {   // 0: a plain member in C, 1: it shares its padding, 2: it is empty
        if (!f->shares || f->t->k != TY_CLASS) return 0;
        const Class* c = f->t->cls;
        return c->empty ? 2 : c->used < c->size ? 1 : 0;
    }
    __device__ __noinline__ bool occupied(Class* c, uint32_t n, Class* e, uint64_t at) {   // is there an e at this offset?
        Deeper deeper(this);
        for (uint32_t i = 0; i < n && !bad(); i++) {
            Field* f = c->fields[i];
            if (f->is_bits || at < f->off) continue;
            uint64_t rel = at - f->off;
            Type* t = f->t;
            while (t->k == TY_ARRAY && t->base->k == TY_ARRAY) t = t->base;
            if (t->k == TY_ARRAY && t->base->k == TY_CLASS) { if (rel >= size_of(f->t)) continue; rel %= t->base->cls->size; t = t->base; }
            if (t->k == TY_CLASS && ((t->cls == e && !rel) || (rel < t->cls->size && occupied(t->cls, t->cls->nfields, e, rel)))) return true;
        }
        return false;
    }
    // Would t at `off` put an empty object where one of the first n members has the same one? Those end at `ext`.
    __device__ __noinline__ bool clash(Class* c, uint32_t n, Type* t, uint64_t off, uint64_t ext) {
        Deeper deeper(this);
        if (off >= ext || bad()) return false;
        if (t->k == TY_ARRAY) {
            const uint64_t each = t->n > 0 ? size_of(t->base) : 0;
            for (uint64_t i = 0; each && i < (uint64_t)t->n && off + i * each < ext; i++) if (clash(c, n, t->base, off + i * each, ext)) return true;
            return false;
        }
        if (t->k != TY_CLASS) return false;
        if (t->cls->empty && occupied(c, n, t->cls, off)) return true;
        for (uint32_t i = 0; i < t->cls->nfields; i++) if (!t->cls->fields[i]->is_bits && clash(c, n, t->cls->fields[i]->t, off + t->cls->fields[i]->off, ext)) return true;
        return false;
    }
    // The members as they follow each other in memory: the base with the pointer to the table is the first one
    __device__ static Field* by_place(Class* c, uint32_t i) {
        if (!c->primary || i > c->primary->index) return c->fields[i];
        return i ? c->fields[i - 1] : c->primary;
    }
    __device__ __noinline__ void layout(Class* c, Attrs& at) {
        const bool pointer = c->dynamic && !c->primary;   // to the table, in front of all
        uint64_t bits = pointer ? 64 : 0, most = bits, ext = bits / 8;   // ext: the end with the empty objects
        uint32_t al = pointer ? 8 : 1;
        bool pod = !(c->dynamic || c->provided || c->user_dtor || c->defaults || c->hides);
        c->empty = !c->is_union && !c->dynamic;
        for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
            Field* f = by_place(c, i);
            Type* t = f->t;
            if (t->k == TY_ARRAY && t->n < 0) { if (i + 1 != c->nfields) { fail(c->tok, "only the last member can be an array without a length"); return; } t = t->base; f->t = array(t, 0); }
            if (is_void(t) || t->k == TY_FUNC) { fail(c->tok, "a member cannot have this type:", f->name); return; }
            if (c->is_union) f->shares = false;
            const uint8_t tuck = tucked(f);
            const uint64_t size = is_ref(t) ? 8 : f->t->k == TY_ARRAY && f->t->n == 0 ? 0 : tuck == 1 ? t->cls->used : size_of(t);
            Type* e = t;
            while (e->k == TY_ARRAY) e = e->base;
            const bool loose = at.packed && !f->is_base && (e->k != TY_CLASS || e->cls->pod);
            uint32_t a = loose ? 1 : is_ref(t) ? 8 : align_of(t);
            if (f->align > a) a = f->align;
            if (f->is_base || is_ref(t) || (e->k == TY_CLASS && !e->cls->pod)) pod = false;
            if (tuck) c->odd = true;
            if (tuck != 2 && !(f->is_bits && !f->width)) c->empty = false;
            if (c->is_union) bits = 0;
            if (f->is_bits) {
                const uint64_t unit = size * 8;
                if (f->width == 0) { bits = (bits + unit - 1) / unit * unit; continue; }
                if (!at.packed && bits / unit != (bits + f->width - 1) / unit) bits = (bits + unit - 1) / unit * unit;
                f->off = (uint32_t)(bits / unit * size); f->bit = (uint32_t)(bits % unit);
                bits += f->width;
                if (!f->name) a = 1;
            } else {
                uint64_t off = ((bits + 7) / 8 + a - 1) / a * a;
                if (tuck == 2 && !clash(c, f->index, t, 0, ext)) off = 0;
                else while (!c->is_union && clash(c, f->index, t, off, ext)) off += a;
                f->off = (uint32_t)off;
                if (tuck != 2) bits = (off + size) * 8;
                if (off + size > ext) ext = off + size;
            }
            if (a > al) al = a;
            if (bits > most) most = bits;
        }
        if (at.align > al) al = at.align;
        uint64_t bytes = (most + 7) / 8;
        if (ext > bytes) bytes = ext;
        c->align = al;
        c->size = (bytes + al - 1) / al * al;
        if (c->size == 0) c->size = al;   // C++ has no empty objects
        c->pod = pod;
        c->used = pod || !bytes ? c->size : bytes;
    }
    __device__ __noinline__ void complete(Class* c) {
        if (c->complete || c->completing || !c->tm || bad()) return;
        Deeper deeper(this);
        if (bad()) return;
        Template* t = c->tm;
        const State s = save();
        uint32_t body = t->body;
        Scope* names = nullptr;
        Template::Special* best = nullptr;
        TArg* best_args = nullptr;
        for (Template::Special* sp = t->special; sp; sp = sp->next) {
            TArg* got = make<TArg>(sp->n + 1);
            for (uint32_t i = 0; i < sp->n; i++) got[i].k = TArg::UNKNOWN;
            if (sp->nfull != c->ntargs) continue;
            bool fits = true;
            for (uint32_t i = 0; i < sp->nfull && fits; i++) fits = deduce_arg(sp->full[i], c->targs[i], got);
            for (uint32_t i = 0; i < sp->n && fits; i++) fits = got[i].k != TArg::UNKNOWN || sp->params[i].pack;
            if (fits && (!best || sp->n == 0 || sp->n <= best->n)) { best = sp; best_args = got; }
        }
        if (best) { body = best->body; names = bind(best->params, best->n, best_args, t->scope, t); }
        else names = bind(t->params, t->n, c->targs, t->scope, t);
        if (!body) return;
        names->targs = c->targs; names->ntargs = c->ntargs; names->tm = t;
        go_to(body, names);
        fn = nullptr;
        Attrs at{};
        // class behind the attributes, from its key on
        const uint8_t key = kind();
        p++;
        attributes(at);
        while (kind() != P_LBC && kind() != P_COLON && kind() != T_EOF) { if (kind() == P_LT) { const uint32_t e = angle_end(p); if (e) { p = e; continue; } } p++; }
        class_body(c, at, key);
        restore(s);
    }

    // ---- templates
    __device__ __noinline__ Scope* bind(TParam* ps, uint32_t n, TArg* args, Scope* parent, Template* tm) {
        Scope* s = make<Scope>();
        s->k = S_PARAMS; s->parent = parent; s->targs = args; s->ntargs = n; s->tm = tm;
        for (uint32_t i = 0; i < n; i++) if (ps[i].name) bind_one(s, ps[i], args[i], i);
        return s;
    }
    __device__ __noinline__ void bind_one(Scope* s, const TParam& q, const TArg& a, uint32_t i) {
        if (!q.name) return;
        if (a.k == TArg::PACK) { Decl* d = declare(s, q.name, D_PACK, p); d->pack = make<TArg>(); *d->pack = a; d->val = q.k; }
        else if (a.k == TArg::TYPE) declare(s, q.name, D_TYPE, p)->t = a.t;
        else if (a.k == TArg::TEMPLATE) declare(s, q.name, D_TEMPLATE, p)->tm = a.tm;
        else { Decl* d = declare(s, q.name, D_CONST, p); d->t = a.k == TArg::VALUE ? a.t : t_dep; d->val = a.k == TArg::VALUE ? a.v : a.k == TArg::PARAM ? (int64_t)a.n : -1; }
        (void)i;
    }
    __device__ __noinline__ TArg* own_args(TParam* ps, uint32_t n) {   // the parameters as their own arguments
        TArg* a = make<TArg>(n + 1);
        for (uint32_t i = 0; i < n; i++) {
            if (ps[i].k == TArg::TYPE) { Type w{}; w.k = TY_PARAM; w.n = i; w.pack = ps[i].pack; a[i].k = TArg::TYPE; a[i].t = make_type(w); }
            else if (ps[i].k == TArg::TEMPLATE && !ps[i].pack && i < 16) {   // the same one for each declaration
                if (!stand_ins[i]) { Template* t = stand_ins[i] = make<Template>(); t->k = 1; t->n = 1; t->stands_in = true; t->at = i; t->scope = global; t->id = ++next_id; }
                a[i].k = TArg::TEMPLATE; a[i].tm = stand_ins[i];
            }
            else { a[i].k = TArg::PARAM; a[i].n = i; a[i].v = ps[i].pack; }
        }
        return a;
    }
    Template* stand_ins[16];
    __device__ __noinline__ TArg pack_element(Decl* d) {
        if (pack_at >= 0 && (uint32_t)pack_at < d->pack->n) return d->pack->pack[pack_at];
        fail("a pack needs '...' here:", d->name);
        TArg a{}; a.k = TArg::TYPE; a.t = basic[TY_INT];
        return a;
    }
    __device__ __noinline__ bool made_value() {   // T(1) or T{}, at the type
        const State s = save();
        trial++;
        Specs sp{};
        specifiers(sp, false);
        bool yes = !bad() && (kind() == P_LBC || (kind() == P_LPAR && kind(1) != P_RPAR && kind(1) != P_STAR && kind(1) != P_AND && kind(1) != P_LAND && kind(1) != P_ELL));
        if (yes && kind() == P_LPAR) { p++; yes = !type_ahead(); }
        trial--;
        restore(s);
        return yes;
    }
    __device__ __noinline__ TArg template_arg() {
        TArg a{};
        Decl* d = kind() == T_ID ? lookup(toks[p].name) : nullptr;
        const bool alone = kind(1) == P_COMMA || kind(1) == P_GT || kind(1) == P_ELL;
        if (d && d->k == D_PACK && alone && !pattern) { a = pack_element(d); p++; return a; }
        if (d && d->k == D_TEMPLATE && d->tm->k == 1 && alone) { a.k = TArg::TEMPLATE; a.tm = d->tm; p++; return a; }
        if (type_ahead() && !made_value()) {
            // T() is a function type here, T{} and T(1) are values
            a.k = TArg::TYPE; a.t = type_id_();
            return a;
        }
        if (pattern) {
            if (d && d->k == D_CONST && d->t == t_dep && d->val >= 0 && alone) { a.k = TArg::PARAM; a.n = (uint32_t)d->val; a.v = kind(1) == P_ELL; p++; return a; }
            if (range_depends(p, arg_end())) { a.k = TArg::UNKNOWN; p = arg_end(); return a; }
        }
        const bool was = no_gt;
        no_gt = true;
        Expr* e = conditional();
        no_gt = was;
        a.k = TArg::VALUE;
        a.v = constant_of(e, p);
        a.t = e ? e->t->unq : basic[TY_INT];
        return a;
    }
    __device__ __noinline__ uint32_t arg_end() {
        uint32_t q = p;
        for (; q < ntoks; q++) {
            const uint8_t k = toks[q].k;
            if (k == P_LPAR || k == P_LBR || k == P_LBC) q = match[q];
            else if (k == P_LT) { const uint32_t e = angle_end(q); if (e) q = e - 1; }
            else if (k == P_COMMA || k == P_GT || k == P_SEMI || k == T_EOF) break;
        }
        return q;
    }
    __device__ __noinline__ void template_args(TArg*& out, uint32_t& n) {   // at <
        p++;
        List<TArg> l{};
        while (kind() != P_GT && !bad()) {
            const uint32_t end = arg_end();
            if (toks[end - 1].k == P_ELL && end > p + 1) {
                const uint32_t start = p;
                if (pattern) {   // A...: the parameter itself, or something that depends
                    const bool simple = end == p + 2;
                    TArg a{};
                    Decl* d = simple && kind() == T_ID ? lookup(toks[p].name) : nullptr;
                    if (d && d->k == D_PACK && d->pack->k == TArg::PACK) {   // of an alias
                        for (uint32_t i = 0; i < d->pack->n; i++) push(l, d->pack->pack[i]);
                        p = end;
                        if (!accept(P_COMMA)) break;
                        continue;
                    }
                    if (simple) a = template_arg(); else { a.k = TArg::UNKNOWN; a.v = 1; }
                    push(l, a);
                } else {
                    const int64_t many = pack_size(start, end - 1);
                    if (many < 0) { fail(end - 1, "'...' without a pack in front of it"); return; }
                    const int before = pack_at;
                    for (int64_t i = 0; i < many && !bad(); i++) { p = start; pack_at = (int)i; push(l, template_arg()); }
                    pack_at = before;
                }
                p = end;
            } else push(l, template_arg());
            if (!accept(P_COMMA)) break;
        }
        if (kind() == P_GE) { fail("write '> =' here"); return; }
        expect(P_GT, "expected '>' behind the template arguments");
        out = l.p ? l.p : make<TArg>(1); n = l.n;
    }
    __device__ static bool depends(const TArg& a) {
        if (a.k == TArg::PARAM || a.k == TArg::UNKNOWN) return true;
        if (a.k == TArg::TYPE) return a.t->dep;
        if (a.k == TArg::TEMPLATE) return a.tm->stands_in;
        for (uint32_t i = 0; a.k == TArg::PACK && i < a.n; i++) if (depends(a.pack[i])) return true;
        return false;
    }
    // Completes the arguments with the defaults, and collects packs. In `got`, arguments that are known already.
    __device__ __noinline__ TArg* full_args(Template* t, TParam* ps, uint32_t n, TArg* given, uint32_t ngiven, bool deducing) {
        TArg* a = make<TArg>(n + 1);
        Scope* s = make<Scope>();
        s->k = S_PARAMS; s->parent = t->scope; s->tm = t; s->targs = a; s->ntargs = n;
        uint32_t at = 0;
        for (uint32_t i = 0; i < n && !bad(); i++) {
            if (ps[i].pack) {
                if (deducing) { a[i] = given[i]; if (a[i].k == TArg::UNKNOWN) { a[i].k = TArg::PACK; a[i].n = 0; } }
                else { a[i].k = TArg::PACK; a[i].n = ngiven > at ? ngiven - at : 0; a[i].pack = make<TArg>(a[i].n + 1); for (uint32_t j = 0; j < a[i].n; j++) a[i].pack[j] = given[at++]; }
            }
            else if (deducing ? given[i].k != TArg::UNKNOWN : at < ngiven) {
                a[i] = given[deducing ? i : at++];
                if (a[i].k != ps[i].k && !depends(a[i])) { if (ps[i].k == TArg::TYPE) fail("this template argument has to be a type:", ps[i].name); else fail("this template argument has to be a value:", ps[i].name); return a; }
            } else if (ps[i].def) {
                const State st = save();
                p = ps[i].def; sc = s; no_gt = false; pack_at = -1;
                if (ps[i].k == TArg::TYPE) { a[i].k = TArg::TYPE; a[i].t = type_id_(); }
                else { a[i] = template_arg(); }
                const bool f = failed;
                restore(st);
                failed = failed || f;
            } else { fail(deducing ? "a template argument cannot be deduced:" : "this template needs more arguments:", deducing ? ps[i].name : t->name); return a; }
            if (ps[i].k == TArg::VALUE && (a[i].k == TArg::VALUE || (a[i].k == TArg::PACK && a[i].n)) && ps[i].type && !bad()) {   // the type may not exist: enable_if
                const State st = save();
                p = ps[i].type; sc = s; no_gt = false;
                Specs sp{};
                specifiers(sp, false);
                if (sp.t && !sp.t->dep && sp.t->k != TY_AUTO) {
                    while (kind() == P_STAR) sp.t = pointer_part(sp.t);
                    TArg* v = a[i].k == TArg::PACK ? make<TArg>(a[i].n) : &a[i];
                    if (a[i].k == TArg::PACK) { for (uint32_t j = 0; j < a[i].n; j++) v[j] = a[i].pack[j]; a[i].pack = v; }
                    for (uint32_t j = 0; j < (a[i].k == TArg::PACK ? a[i].n : 1); j++) if (v[j].k == TArg::VALUE) { v[j].t = sp.t->unq; v[j].v = wrap(v[j].v, v[j].t); }
                }
                const bool f = failed;
                restore(st);
                failed = failed || f;
            }
            bind_one(s, ps[i], a[i], i);
        }
        if (!deducing && at < ngiven) fail("too many template arguments for", t->name);
        return a;
    }
    __device__ __noinline__ Type* instance_type(Template* t, TArg* args, uint32_t n) {
        if (t->n == 0 && t->k != 2) { fail("this is no template:", t->name); return nullptr; }
        bool dep = t->stands_in;
        for (uint32_t i = 0; i < n; i++) dep = dep || depends(args[i]);
        if (dep && t->k == 1) { Type w{}; w.k = TY_SPEC; w.tm = t; w.targs = args; w.nargs = n; return make_type(w); }
        TArg* a = full_args(t, t->params, t->n, args, n, false);
        if (bad()) return nullptr;
        if (t->k == 2) {
            const State s = save();
            Scope* names = bind(t->params, t->n, a, t->scope, t);
            p = t->tok; sc = names; pack_at = -1; no_gt = false;
            const bool pat = pattern;
            pattern = dep;
            Type* r = type_id_();
            pattern = pat;
            const bool f = failed;
            restore(s);
            failed = failed || f;
            return bad() ? nullptr : r;
        }
        for (Template::Inst* i = t->inst; i; i = i->next) if (same_args(i->args, i->n, a, t->n)) return i->cls->t;
        Class* c = new_class(t->name, t->scope, t->tok);
        c->tm = t; c->targs = a; c->ntargs = t->n; c->local = false; c->in_fn = nullptr;
        Template::Inst* in = make<Template::Inst>();
        in->args = a; in->n = t->n; in->cls = c; in->next = t->inst; t->inst = in;
        return c->t;
    }
    __device__ __noinline__ bool set_arg(TArg& to, const TArg& v) {
        if (to.k == TArg::UNKNOWN) { to = v; return true; }
        if (to.k == TArg::VALUE && v.k == TArg::VALUE) return to.v == v.v;
        return same_arg(to, v);
    }
    __device__ __noinline__ bool deduce_arg(const TArg& P, const TArg& A, TArg* out) {
        if (P.k == TArg::PARAM) return A.k == TArg::VALUE && set_arg(out[P.n], A);   // P.v: it is a pack
        if (P.k == TArg::UNKNOWN) return true;
        if (P.k == TArg::TYPE && P.t->k == TY_PARAM && P.t->pack && A.k == TArg::PACK) return set_arg(out[P.t->n], A);
        if (P.k == TArg::PACK && A.k == TArg::PACK) {
            if (P.n) {   // the last one may be a pack, for all the others
                const TArg& last = P.pack[P.n - 1];
                const uint32_t own = P.n - 1;
                const bool type = last.k == TArg::TYPE && last.t->k == TY_PARAM && last.t->pack, unknown = last.k == TArg::UNKNOWN && last.v;
                if (type || unknown || (last.k == TArg::PARAM && last.v)) {
                    if (A.n < own) return false;
                    for (uint32_t i = 0; i < own; i++) if (!deduce_arg(P.pack[i], A.pack[i], out)) return false;
                    TArg rest{}; rest.k = TArg::PACK; rest.n = A.n - own; rest.pack = A.pack + own;
                    return unknown || set_arg(out[type ? last.t->n : last.n], rest);
                }
            }
            if (P.n != A.n) return false;
            for (uint32_t i = 0; i < P.n; i++) if (!deduce_arg(P.pack[i], A.pack[i], out)) return false;
            return true;
        }
        if (P.k != A.k) return false;
        if (P.k == TArg::TYPE) return P.t->dep ? deduce(P.t, A.t, out, true) : P.t == A.t;
        if (P.k == TArg::TEMPLATE) return P.tm->stands_in ? set_arg(out[P.tm->at], A) : P.tm == A.tm;
        return P.v == A.v;
    }
    // Finds the template arguments that make P the type A. `exact`: qualifiers have to agree.
    __device__ __noinline__ bool deduce(Type* P, Type* A, TArg* out, bool exact) {
        if (!P->dep) return exact ? P == A : true;
        if (P->k == TY_DEP) return true;
        if (P->k == TY_PARAM) {
            if (exact && (P->cv & ~A->cv)) return false;
            TArg v{};
            v.k = TArg::TYPE;
            Type w = *A->unq;
            w.cv = A->cv & (uint8_t)~P->cv; w.cname = 0;
            v.t = w.cv ? make_type(w) : A->unq;
            if (A->k == TY_ARRAY) v.t = A;
            return set_arg(out[P->n], v);
        }
        if (P->k == TY_SPEC) {
            if (A->k != TY_CLASS) return false;
            Class* c = A->cls;
            if (P->tm->stands_in) { TArg v{}; v.k = TArg::TEMPLATE; v.tm = c->tm; if (!c->tm || !set_arg(out[P->tm->at], v)) return false; }
            else if (c->tm != P->tm) {
                complete(c);
                for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base && deduce(P, c->fields[i]->t, out, exact)) return true;
                return false;
            }
            // the arguments one by one, those in packs too
            uint32_t n = 0, at = 0;
            for (uint32_t i = 0; i < c->ntargs; i++) n += c->targs[i].k == TArg::PACK ? c->targs[i].n : 1;
            TArg* flat = make<TArg>(n + 1);
            for (uint32_t i = 0; i < c->ntargs; i++) {
                if (c->targs[i].k != TArg::PACK) { flat[at++] = c->targs[i]; continue; }
                for (uint32_t j = 0; j < c->targs[i].n; j++) flat[at++] = c->targs[i].pack[j];
            }
            at = 0;
            for (uint32_t i = 0; i < P->nargs; i++) {
                const TArg& q = P->targs[i];
                if (q.k == TArg::UNKNOWN && q.v) return true;
                const bool types = q.k == TArg::TYPE && q.t->k == TY_PARAM && q.t->pack;
                if (types || (q.k == TArg::PARAM && q.v)) {
                    TArg v{}; v.k = TArg::PACK; v.n = n > at ? n - at : 0; v.pack = flat + at;
                    return set_arg(out[types ? q.t->n : q.n], v);
                }
                if (at >= n || !deduce_arg(q, flat[at], out)) return false;
                at++;
            }
            return at == n || !c->tm->params[c->tm->n - 1].pack;   // the others have a default
        }
        if (P->k != A->k) return false;
        switch (P->k) {
            case TY_PTR: case TY_LREF: case TY_RREF: return deduce(P->base, A->base, out, true);
            case TY_ARRAY:
                if (P->n <= -2) { TArg v{}; v.k = TArg::VALUE; v.t = basic[TY_ULONG]; v.v = A->n; if (!set_arg(out[-2 - P->n], v)) return false; }
                else if (P->n >= 0 && P->n != A->n) return false;
                return deduce(P->base, A->base, out, true);
            case TY_FUNC: {
                if (!deduce(P->base, A->base, out, true)) return false;
                for (uint32_t i = 0; i < P->nargs; i++) {
                    if (P->args[i]->k == TY_PARAM && P->args[i]->pack) {
                        TArg v{}; v.k = TArg::PACK; v.n = A->nargs > i ? A->nargs - i : 0; v.pack = make<TArg>(v.n + 1);
                        for (uint32_t j = 0; j < v.n; j++) { v.pack[j].k = TArg::TYPE; v.pack[j].t = A->args[i + j]; }
                        return set_arg(out[P->args[i]->n], v);
                    }
                    if (i >= A->nargs || !deduce(P->args[i], A->args[i], out, true)) return false;
                }
                return P->nargs == A->nargs;
            }
            default: return false;
        }
    }
    __device__ __noinline__ Func* function_instance(Template* t, TArg* args) {
        for (Template::Inst* i = t->inst; i; i = i->next) if (same_args(i->args, i->n, args, t->n)) return i->fn;
        const State s = save();
        Scope* names = bind(t->params, t->n, args, t->scope, t);
        Func* f = nullptr;
        // Only the declaration can fail without an error.
        p = t->tok; sc = names; pack_at = -1; no_gt = false; pattern = false;
        fn = t->pat ? t->pat->outer : nullptr;
        Specs sp{};
        Declr d{};
        if (template_head(t, sp, d) && !bad() && !(d.is_fn && d.t && d.t->k == TY_FUNC)) fail("expected a function");
        if (!bad()) {
            f = new_function(sp, d, t->scope, t->cls);
            if (t->is_friend) while (f->scope->k != S_NS) f->scope = f->scope->parent;
            f->def_scope = names;
            f->tm = t; f->targs = args; f->ntargs = t->n;
            f->is_inline = true;
            f->outer = t->pat ? t->pat->outer : nullptr;
            f->is_mutable_lambda = d.is_mutable;
            // Default arguments can come from an earlier declaration.
            if (t->pat && t->pat->nparams == f->nparams) for (uint32_t i = 0; i < f->nparams; i++) if (!f->params[i].def) f->params[i].def = t->pat->params[i].def;
            function_tail(f, true);
        }
        const bool bad_now = bad(), fl = failed;
        restore(s);
        failed = failed || fl;
        if (bad_now || !f) return nullptr;
        Template::Inst* in = make<Template::Inst>();
        in->args = args; in->n = t->n; in->fn = f; in->next = t->inst; t->inst = in;
        return f;
    }
    // Reads the declaration of a function template again.
    __device__ __noinline__ bool template_head(Template* t, Specs& sp, Declr& d) {
        Class* c = t->cls;
        if (t->generic_of) { lambda_head(d); return !bad(); }
        if (t->builds) { guide_head(d); return !bad(); }
        if (guide_ahead()) { accept(K_EXPLICIT); guide_head(d); return !bad(); }
        specifiers(sp);
        if (bad()) return false;
        if (!sp.t) {
            if (c && kind() == T_ID && c->name == toks[p].name && kind(1) == P_LPAR) { d.q.kind = F_CTOR; d.q.name = c->name; d.q.tok = p; d.named = true; d.t = basic[TY_VOID]; d.has_params = true; p++; suffixes(d); }
            else if (kind() == K_OPERATOR) { d.has_params = true; declarator(d, basic[TY_VOID]); }
            else { fail("expected a declaration"); return false; }
        } else declarator(d, sp.t);
        return !bad();
    }
    __device__ __noinline__ TParam* template_params(uint32_t& n) {   // at <
        List<TParam> l{};
        p++;
        while (kind() != P_GT && !bad()) {
            TParam q{};
            if (kind() == K_TEMPLATE) {
                p++;
                const uint32_t e = angle_end(p);
                if (!e) { fail("expected '<'"); break; }
                p = e;
                if (!accept(K_CLASS)) expect(K_TYPENAME, "expected 'class'");
                q.k = TArg::TEMPLATE;
            } else if ((kind() == K_CLASS || kind() == K_TYPENAME) && (kind(1) == T_ID || kind(1) == P_ELL || kind(1) == P_COMMA || kind(1) == P_GT || kind(1) == P_ASSIGN) && kind(2) != P_SCOPE && kind(2) != P_LT) { p++; q.k = TArg::TYPE; }
            else {
                q.k = TArg::VALUE; q.type = p;
                // over the type, up to the name
                while (kind() != T_EOF && kind() != P_ELL && kind() != P_COMMA && kind() != P_GT && kind() != P_ASSIGN && !(kind() == T_ID && (kind(1) == P_COMMA || kind(1) == P_GT || kind(1) == P_ASSIGN) && p != q.type && toks[p - 1].k != P_SCOPE && toks[p - 1].k != K_TYPENAME)) {
                    if (kind() == P_LT) { const uint32_t e = angle_end(p); if (e) { p = e; continue; } }
                    skip();
                }
            }
            if (accept(P_ELL)) q.pack = true;
            if (kind() == T_ID) { q.name = toks[p].name; p++; }
            if (accept(P_ASSIGN)) { q.def = p; p = arg_end(); }
            push(l, q);
            if (!accept(P_COMMA)) break;
        }
        expect(P_GT, "expected '>' behind the template parameters");
        n = l.n;
        return l.p ? l.p : make<TParam>(1);
    }
    __device__ __noinline__ Template* new_template(Name* n, uint8_t k, TParam* ps, uint32_t np, uint32_t tok, Class* c) {
        Template* t = make<Template>();
        t->name = n; t->k = k; t->params = ps; t->n = np; t->tok = tok; t->scope = sc; t->cls = c; t->id = ++next_id;
        return t;
    }
    __device__ __noinline__ void template_declaration(Class* c) {
        p++;
        if (kind() != P_LT) { fail("gpucc does not know explicit instantiations"); return; }
        uint32_t n = 0;
        TParam* ps = template_params(n);
        if (bad()) return;
        if (kind() == K_TEMPLATE) { fail("members of class templates have to be defined inside the class"); return; }
        const uint32_t tok = p;
        Attrs at{};
        attributes(at);
        if (kind() == K_FRIEND && (kind(1) == K_CLASS || kind(1) == K_STRUCT)) {   // nothing checks private yet
            while (kind() != P_SEMI && kind() != T_EOF) p++;
            semi();
            return;
        }
        if (kind() == K_USING) {
            p++;
            Name* name = kind() == T_ID ? toks[p].name : nullptr;
            expect(T_ID, "expected a name");
            attributes(at);
            expect(P_ASSIGN, "expected '='");
            Template* t = new_template(name, 2, ps, n, p, c);
            if (bad()) return;
            declare(sc, name, D_TEMPLATE, tok)->tm = t;
            while (kind() != P_SEMI && kind() != T_EOF) skip();
            semi();
            return;
        }
        if (kind() == K_STRUCT || kind() == K_CLASS || kind() == K_UNION) {
            const uint32_t key = p;
            uint32_t q = p + 1;
            { const uint32_t was = p; p = q; attributes(at); q = p; p = was; }
            Name* name = kind_at(q) == T_ID ? toks[q].name : nullptr;
            uint32_t e = q + 1;
            const bool special = kind_at(e) == P_LT;
            if (special) e = angle_end(e);
            if (name && e && is_name(e, "final")) e++;
            if (name && e && (kind_at(e) == P_LBC || kind_at(e) == P_SEMI || kind_at(e) == P_COLON)) {
                const bool body = kind_at(e) != P_SEMI;
                Decl* d = find(sc, name);
                while (d && d->k != D_TEMPLATE) d = d->next;
                Template* t = d ? d->tm : nullptr;
                if (special) {
                    if (!t) { fail(q, "this template is not declared:", name); return; }
                    p = q + 1;
                    Template::Special* sp = make<Template::Special>();
                    sp->params = ps; sp->n = n; sp->tok = q; sp->body = body ? key : 0;
                    Scope* was = sc;
                    const bool pat = pattern;
                    sc = bind(ps, n, own_args(ps, n), sc, t);
                    pattern = n > 0;
                    TArg* a = nullptr; uint32_t na = 0;
                    template_args(a, na);
                    // the arguments of the template itself: with its packs and defaults
                    if (!bad()) sp->full = full_args(t, t->params, t->n, a, na, false);
                    sp->nfull = t->n;
                    pattern = pat; sc = was;
                    if (bad()) return;
                    sp->next = t->special; t->special = sp;
                } else {
                    if (!t) { t = new_template(name, 1, ps, n, q, c); declare(sc, name, D_TEMPLATE, q)->tm = t; }
                    else if (body && t->body) { fail(q, "this template is defined twice:", name); return; }
                    else for (uint32_t i = 0; i < n && i < t->n; i++) if (!ps[i].def) ps[i].def = t->params[i].def;
                    if (body || !t->body) t->params = ps;
                    if (body) t->body = key;
                }
                p = e;
                while (kind() != P_LBC && kind() != P_SEMI && kind() != T_EOF) p++;
                if (kind() == P_LBC) skip();
                semi();
                return;
            }
        }
        // a function or a variable
        Scope* home = sc;
        const bool pat = pattern;
        Template* t = new_template(nullptr, 0, ps, n, tok, c);
        sc = bind(ps, n, own_args(ps, n), sc, t);
        pattern = true;
        Specs s{};
        Declr d{};
        p = tok;
        const bool ok = template_head(t, s, d);
        sc = home; pattern = pat;
        if (!ok) return;
        t->name = d.q.name;
        const bool guide = kind_at(tok + (kind_at(tok) == K_EXPLICIT) + 1) == P_LPAR && d.q.kind == F_PLAIN && kind_at(tok) != K_DECLTYPE && !s.t;
        if (d.q.in && d.q.in != home) { fail(tok, "gpucc does not know member templates defined outside of their class:", d.q.name); return; }
        if (d.q.dep) { fail(tok, "gpucc does not know members of class templates defined outside of the class:", d.q.name); return; }
        if (!d.is_fn) {
            t->k = 3; t->tok = tok;
            declare(home, d.q.name, D_TEMPLATE, tok)->tm = t;
            while (kind() != P_SEMI && kind() != T_EOF) skip();
            semi();
            return;
        }
        if (n == 0) {   // template <> void f<int>(int)
            explicit_function(s, d, home, tok);
            return;
        }
        if (s.is_friend && c) {   // it belongs to the namespace, but sees the names of the class
            t->cls = c = nullptr;
            while (home->k != S_NS) home = home->parent;
        }
        Func* f = make<Func>();
        f->name = d.q.name; f->t = d.t; f->params = d.params; f->nparams = d.nparams; f->kind = d.q.kind; f->op = d.q.op; f->is_static = s.is_static; f->is_explicit = s.is_explicit;
        f->is_template = true; f->tok = d.q.tok; f->cls = c;
        f->is_method = c && !s.is_static;
        t->pat = f;
        t->is_friend = s.is_friend;
        if (guide) { Decl* g = make<Decl>(); g->k = D_TEMPLATE; g->tm = t; add_guide(d.q.name, g, tok); semi(); return; }
        if (d.q.kind == F_CTOR) c->ctors = c->provided = true;
        // The same template declared before?
        Decl* old = find(home, f->name);
        for (Decl* o = old; o; o = o->next) if (o->k == D_TEMPLATE && o->tm->k == 0 && o->tm->n == n && o->tm->pat->t == f->t && !o->tm->pat->body) {
            for (uint32_t i = 0; i < n; i++) if (!ps[i].def) ps[i].def = o->tm->params[i].def;
            for (uint32_t i = 0; i < f->nparams; i++) if (!f->params[i].def) f->params[i].def = o->tm->pat->params[i].def;
            *o->tm = *t; t = o->tm; old = nullptr; break;
        }
        const uint32_t names_before = d.q.kind == F_CTOR ? 1 : 0;
        (void)names_before;
        if (kind() == P_LBC || kind() == P_COLON || kind() == K_TRY) f->body = p;
        bool known = false;
        for (Decl* o = find(home, d.q.kind == F_CTOR ? intern("{}") : f->name); o; o = o->next) known = known || (o->k == D_TEMPLATE && o->tm == t);
        if (!known) declare(home, d.q.kind == F_CTOR ? intern("{}") : f->name, D_TEMPLATE, tok)->tm = t;
        skip_body();
    }
    __device__ __noinline__ void add_guide(Name* n, Decl* g, uint32_t tok) {
        Decl* d = lookup(n);
        if (!d || d->k != D_TEMPLATE || d->tm->k != 1) { fail(tok, "this class template is not declared:", n); return; }
        g->next = d->tm->guides; d->tm->guides = g;
    }
    // Which class `C(args)` or `C c(args)` means, if C is a template
    __device__ __noinline__ Type* class_for(Type* t, Expr** args, uint32_t n, uint32_t tok, Expr* l = nullptr) {   // l: the list with the arguments
        Template* c = t->tm;
        if (bad()) return t;
        if (n == 1 && args[0]->k != E_LIST && args[0]->k != E_OVERLOADS && args[0]->t->k == TY_CLASS && args[0]->t->cls->tm == c) return qual(args[0]->t->unq, t->cv);
        if (!c->looked) constructor_guides(c);
        Set s{};
        if (l && n) for (Decl* d = c->guides; d && !bad(); d = d->next) if (takes_list(d->k == D_FUNC ? d->fn : d->tm->pat)) candidate(s, d, nullptr, nullptr, &l, 1, true);
        if (s.l.n) { args = &l; n = 1; }
        else for (Decl* d = c->guides; d && !bad(); d = d->next) candidate(s, d, nullptr, nullptr, args, n, true);
        Func* f = best_of(s, args, tok, c->name, true);
        if (!f && s.l.n) {   // of two that fit equally well, a written guide goes before a constructor
            Set own{};
            for (uint32_t i = 0; i < s.l.n; i++) if (!s.l.p[i].f->tm || !s.l.p[i].f->tm->builds) push(own.l, s.l.p[i]);
            f = best_of(own.l.n ? own : s, args, tok, c->name);
        }
        if (bad()) return t;
        if (!f) { fail(tok, "the arguments of this template do not follow from the values:", c->name); return t; }
        Type* r = f->t->base;
        if (f->tm && f->tm->builds) {
            List<TArg> l{};
            for (uint32_t i = 0; i < f->ntargs; i++) {
                if (f->targs[i].k != TArg::PACK) { push(l, f->targs[i]); continue; }
                for (uint32_t j = 0; j < f->targs[i].n; j++) push(l, f->targs[i].pack[j]);
            }
            r = instance_type(c, l.p, l.n);
        }
        if (!r || r->k != TY_CLASS) { if (!bad()) fail(tok, "this is not a class:", c->name); return t; }
        return qual(r->unq, t->cv);
    }
    // Every constructor in the class that is no template itself is such a function too.
    __device__ __noinline__ void constructor_guides(Template* c) {
        c->looked = true;
        uint32_t q = c->body;
        while (q && kind_at(q) != P_LBC && kind_at(q) != T_EOF) q++;
        if (!q || kind_at(q) != P_LBC) return;
        const uint32_t end = match[q];
        uint8_t before = P_LBC;
        for (q++; q < end; q++) {
            const uint8_t k = kind_at(q);
            if (k == P_LBC || k == P_LBR) { q = match[q]; before = kind_at(q); continue; }
            if (k == T_ID && toks[q].name == c->name && kind_at(q + 1) == P_LPAR && (before == P_LBC || before == P_RBC || before == P_SEMI || before == P_COLON || before == K_CONSTEXPR || before == K_EXPLICIT || before == K_INLINE)) {
                const State s = save();
                trial++;
                Template* t = new_template(c->name, 0, c->params, c->n, q, nullptr);
                t->scope = c->scope; t->builds = c;
                sc = bind(c->params, c->n, own_args(c->params, c->n), c->scope, t);
                pattern = true; p = q;
                Specs sp{};
                Declr d{};
                const bool ok = template_head(t, sp, d) && !bad();
                trial--;
                restore(s);
                if (ok) {
                    Func* f = make<Func>();
                    f->name = c->name; f->t = d.t; f->params = d.params; f->nparams = d.nparams; f->tok = q; f->is_template = true;
                    t->pat = f;
                    Decl* g = make<Decl>();
                    g->k = D_TEMPLATE; g->tm = t; g->next = c->guides; c->guides = g;
                }
            }
            if (k == P_LPAR) q = match[q];
            before = k;
        }
    }
    __device__ __noinline__ void explicit_function(Specs& s, Declr& d, Scope* home, uint32_t tok) {
        for (Decl* o = d.q.in ? find_member_of(d.q.in, d.q.name) : find(home, d.q.name); o; o = o->next) {
            if (o->k != D_TEMPLATE || o->tm->k != 0) continue;
            Template* t = o->tm;
            TArg* got = make<TArg>(t->n + 1);
            for (uint32_t i = 0; i < t->n; i++) got[i].k = TArg::UNKNOWN;
            for (uint32_t i = 0; i < d.q.ntargs && i < t->n; i++) got[i] = d.q.targs[i];
            const State st = save();
            trial++;
            TArg* a = deduce(t->pat->t, d.t, got, true) ? full_args(t, t->params, t->n, got, t->n, true) : nullptr;
            if (bad()) a = nullptr;
            trial--;
            restore(st);
            if (!a) continue;
            Func* f = new_function(s, d, home, t->cls);
            f->tm = t; f->targs = a; f->ntargs = t->n;
            function_tail(f, false);
            Template::Inst* in = make<Template::Inst>();
            in->args = a; in->n = t->n; in->fn = f; in->next = t->inst; t->inst = in;
            if (kind() == P_SEMI) p++;
            return;
        }
        fail(tok, "no template fits this specialization:", d.q.name);
    }
    // Over `;`, or the initializers and the body of a function
    __device__ __noinline__ void skip_body() {
        const bool handlers = accept(K_TRY);
        if (kind() == P_COLON) {
            p++;
            for (;;) {   // a(1), b{2}, c<int>(3)... {
                while (kind() == T_ID || kind() == P_SCOPE || kind() == P_LT) { if (kind() == P_LT) { const uint32_t e = angle_end(p); if (!e) break; p = e; } else p++; }
                if (kind() == P_LPAR || kind() == P_LBC) skip(); else { fail("expected '(' or '{'"); return; }
                accept(P_ELL);
                if (!accept(P_COMMA)) break;
            }
        }
        if (kind() == P_LBC) {
            body_at = p;
            skip();
            while (handlers && kind() == K_CATCH && !bad()) { p++; if (kind() == P_LPAR) skip(); if (kind() == P_LBC) skip(); else fail("expected '{'"); }
            return;
        }
        if (kind() == P_ASSIGN) p += 2;
        semi();
    }
    uint32_t body_at;           // the { that skip_body found

    // ---- functions and variables
    __device__ __noinline__ Func* new_function(Specs& s, Declr& d, Scope* home, Class* c) {
        Func* f = make<Func>();
        f->name = d.q.name; f->t = d.t; f->params = d.params; f->nparams = d.nparams; f->cls = c;
        f->scope = home; f->def_scope = home; f->kind = d.q.kind; f->op = d.q.op; f->tok = d.q.tok;
        f->is_virtual = s.is_virtual; f->is_override = d.is_override; f->is_final = d.is_final;
        if (s.is_virtual && (!c || s.is_static || d.q.kind == F_CTOR)) fail(d.q.tok, "this function cannot be virtual:", d.q.name);
        f->is_static = s.is_static; f->is_inline = s.is_inline || s.is_constexpr; f->is_constexpr = s.is_constexpr; f->is_explicit = s.is_explicit;
        f->is_extern_c = c_linkage > 0 && !c && d.q.kind == F_PLAIN;
        f->no_throw = d.no_throw; f->nothrow_at = d.nothrow_at;
        f->is_method = c && !s.is_static && !(d.q.kind == F_OP && (d.q.op == K_NEW || d.q.op == K_DELETE || d.q.op == K_AUTO || d.q.op == K_VOID));
        f->at = s.at;
        merge(f->at, d.at);
        f->auto_ret = d.t->k == TY_FUNC && bare(d.t->base)->k == TY_AUTO;
        for (uint32_t i = 0; i < d.t->nargs && d.t->k == TY_FUNC; i++) if (bare_auto(d.t->args[i])) { fail(d.q.tok, "gpucc knows parameters with the type auto only in lambdas:", d.q.name); return f; }
        f->outer = fn;
        push_function(f);
        return f;
    }
    Func* all_functions;
    __device__ void push_function(Func* f) { f->next = all_functions; all_functions = f; }
    __device__ static void merge(Attrs& a, const Attrs& b) {
        if (b.align > a.align) a.align = b.align;
        a.packed = a.packed || b.packed; a.noinline_ = a.noinline_ || b.noinline_; a.always_inline = a.always_inline || b.always_inline; a.weak = a.weak || b.weak; a.used = a.used || b.used;
        a.noreturn = a.noreturn || b.noreturn; a.constructor = a.constructor || b.constructor; a.unused = a.unused || b.unused;
        if (b.section) a.section = b.section;
        if (b.alias) a.alias = b.alias;
        if (b.visibility) a.visibility = b.visibility;
        if (b.asm_label) a.asm_label = b.asm_label;
    }
    __device__ __noinline__ static bool same_params(Type* a, Type* b) {
        if (a->nargs != b->nargs || a->variadic != b->variadic || a->is_const_fn != b->is_const_fn) return false;
        for (uint32_t i = 0; i < a->nargs; i++) if (a->args[i] != b->args[i]) return false;
        return true;
    }
    // Declares the function, or finds the earlier declaration of the same one
    __device__ __noinline__ Func* declare_function(Specs& s, Declr& d, Scope* home, Class* c) {
        Name* key = d.q.kind == F_CTOR ? intern("{}") : d.q.name;
        if (d.t->k != TY_FUNC) { fail(d.q.tok, "expected a function"); return nullptr; }
        if (d.t->base->k == TY_ARRAY || d.t->base->k == TY_FUNC) { fail(d.q.tok, "a function cannot return this type:", d.q.name); return nullptr; }
        Decl* instead = nullptr;
        for (Decl* o = find(home, key); o; o = o->next) {
            if (o->k == D_TYPE || o->k == D_TEMPLATE) continue;
            if (o->k != D_FUNC) { fail(d.q.tok, "this name is something else already:", d.q.name); return nullptr; }
            Func* f = o->fn;
            if (!same_params(f->t, d.t) || (d.q.kind == F_CONV && f->t != d.t)) continue;
            if (c_linkage > 0 && !f->is_extern_c && !f->cls && f->scope != home) continue;
            if (c && f->cls != c) { instead = o; continue; }   // `using` brought the one of a base, which this one hides
            if (f->t->base != d.t->base && !f->auto_ret) { fail(d.q.tok, "this function was declared with another result:", d.q.name); return nullptr; }
            if (d.no_throw != f->no_throw && !d.nothrow_at && !f->nothrow_at && !f->is_extern_c && d.q.kind != F_DTOR && d.q.kind != F_OP && !f->synth) { fail(d.q.tok, d.no_throw ? "this function was declared without noexcept:" : "this function was declared noexcept:", d.q.name); return nullptr; }
            const bool def = kind() == P_LBC || kind() == P_COLON;
            if (f->cls && home->cls && home->cls->completing) { fail(d.q.tok, "this function is declared twice:", d.q.name); return nullptr; }
            if (def && (f->body || f->synth)) { fail(d.q.tok, "this function is defined twice:", d.q.name); return nullptr; }
            for (uint32_t i = 0; i < f->nparams; i++) if (f->params[i].def && !d.params[i].def) { d.params[i].def = f->params[i].def; }
            if (def || !f->body) f->params = d.params;
            merge(f->at, s.at); merge(f->at, d.at);
            f->is_inline = f->is_inline || s.is_inline || s.is_constexpr; f->is_constexpr = f->is_constexpr || s.is_constexpr;
            f->is_static = f->is_static || (s.is_static && !f->cls);
            if (def) f->tok = d.q.tok;
            return f;
        }
        Func* f = new_function(s, d, home, c);
        f->declared_inline = f->is_inline;
        Decl* e = instead ? instead : declare(home, key, D_FUNC, d.q.tok);
        e->fn = f;
        if (c && !bad()) { special_member(f); if (f->is_method && f->kind != F_CTOR) push(c->methods, f); }
        return f;
    }
    __device__ __noinline__ void special_member(Func* f) {
        Class* c = f->cls;
        if (f->kind == F_CTOR) { c->ctors = true; if (kind() != P_ASSIGN || f->is_explicit) c->provided = true; if (copies(f)) c->user_copy = true; }
        else if (f->kind == F_DTOR) { c->dtor = f; c->user_dtor = true; }
        else if (f->kind == F_OP && f->op == P_ASSIGN && copies(f)) { c->user_assign = true; if (kind() != P_ASSIGN) c->provided = true; }
    }
    __device__ __noinline__ static bool copies(Func* f) {   // takes a reference to its own class
        if (f->t->nargs < 1 || !is_ref(f->t->args[0]) || f->t->args[0]->base->k != TY_CLASS || f->t->args[0]->base->cls != f->cls) return false;
        for (uint32_t i = 1; i < f->nparams; i++) if (!f->params[i].def) return false;
        return true;
    }
    // Behind the declarator: `;`, `= default;`, or the body, which is read when it is needed
    __device__ __noinline__ void function_tail(Func* f, bool in_template) {
        (void)in_template;
        if (kind() == P_ASSIGN) {
            p++;
            if (accept(K_DEFAULT)) {
                f->is_defaulted = true;
                f->outside = f->cls && !f->cls->completing && !f->is_inline;
                if (f->kind == F_DTOR) { f->synth = SY_DTOR; if (!f->outside) f->cls->user_dtor = false; }
                else if (f->kind == F_CTOR) { f->synth = !copies(f) ? SY_DEFAULT : f->t->args[0]->k == TY_RREF ? SY_MOVE : SY_COPY; if (f->synth != SY_DEFAULT && !f->outside) f->cls->user_copy = false; }
                else if (f->kind == F_OP && f->op == P_ASSIGN) { f->synth = f->t->args[0]->k == TY_RREF ? SY_MOVE_ASSIGN : SY_ASSIGN; if (!f->outside) f->cls->user_assign = false; }
                else fail("this function cannot be defaulted:", f->name);
            }
            else if (accept(K_DELETE)) f->is_deleted = true;
            else if (kind() == T_NUM && toks[p].len == 1 && src[toks[p].off] == '0' && f->cls) { p++; f->is_pure = true; }
            else fail("expected 'default' or 'delete'");
            return;
        }
        if (kind() == K_TRY) f->try_at = p;
        const uint32_t start = f->try_at ? p + 1 : p;
        if (kind_at(start) == P_COLON) f->inits = start;
        if (f->try_at || kind() == P_COLON || kind() == P_LBC) {
            skip_body();
            f->body = body_at;
        }
    }
    __device__ __noinline__ void function_end(Func* f) {
        if (bad()) return;
        if (!f) { skip_body(); return; }
        function_tail(f, false);
        if (!f->body || kind_at(p - 1) != P_RBC || (match[p - 1] != f->body && !f->try_at)) semi();
    }
    uint32_t next_var;
    __device__ __noinline__ Var* new_var(Name* n, Type* t, uint32_t tok) {
        Var* v = make<Var>();
        v->name = n; v->t = t; v->tok = tok; v->id = ++next_var; v->fn = fn; v->scope = sc;
        return v;
    }
    __device__ __noinline__ void add_typedef(Scope* home, Declr& d, Specs& s, uint32_t tok) {
        if (Decl* o = find(home, d.q.name)) if (o->k == D_TYPE && o->t != d.t && o->t->k != TY_CLASS) { fail(tok, "this name is another type already:", d.q.name); return; }
        Type* t = d.t;
        if (d.at.align > align_of_known(t) || s.at.align > align_of_known(t)) { if (t->k != TY_CLASS || t->cls->name) { if (!in_c_header()) fail(tok, "gpucc knows alignas for variables, members and classes only"); } }
        if (t->k == TY_CLASS && !t->cls->name) t->cls->typedef_name = d.q.name;
        declare(home, d.q.name, D_TYPE, tok)->t = t;
    }
    __device__ uint32_t align_of_known(Type* t) { return t->k == TY_VOID || t->k == TY_FUNC || (t->k == TY_CLASS && !t->cls->complete) ? 1u << 30 : align_of(t); }

    __device__ __noinline__ void static_assertion() {
        const uint32_t tok = p;
        p++;
        expect(P_LPAR, "expected '('");
        const uint32_t end = p ? match[p - 1] : p;
        Expr* e = conditional();
        const int64_t v = truth_constant(e, tok);
        if (!bad() && !v) { fail(tok, "this static_assert is false"); return; }
        if (accept(P_COMMA) && kind() != T_STR) fail("expected a text");
        while (kind() == T_STR) p++;
        if (p != end) { fail("expected ')'"); return; }
        p++;
        semi();
    }
    __device__ __noinline__ void using_declaration() {
        p++;
        if (accept(K_NAMESPACE)) {
            QName q{};
            if (!qualified_name(q)) return;
            Decl* d = resolve(q, true);
            if (!d || d->k != D_NS) { fail(q.tok, "this is not a namespace:", q.name); return; }
            use_namespace(sc, d->ns);
            semi();
            return;
        }
        if (kind() == T_ID && (kind(1) == P_ASSIGN || kind(1) == K_ATTRIBUTE || kind(1) == P_LBR)) {
            Name* n = toks[p].name;
            const uint32_t tok = p;
            p++;
            Attrs at{};
            attributes(at);
            expect(P_ASSIGN, "expected '='");
            Type* t = type_id_();
            if (bad()) return;
            Decl* o = find(sc, n);
            if (o && o->k == D_TYPE && o->t != t) { fail(tok, "this name is another type already:", n); return; }
            declare(sc, n, D_TYPE, tok)->t = t;
            semi();
            return;
        }
        do {
            accept(K_TYPENAME);
            QName q{};
            if (!qualified_name(q)) return;
            Decl* d = resolve(q);
            if (!d) { fail(q.tok, "this name is not declared:", q.name); return; }
            // a constructor of a base
            if (sc->k == S_CLASS && q.in && q.in->k == S_CLASS && q.in->cls->name == q.name) { fail(q.tok, "gpucc does not know inherited constructors"); return; }
            for (Decl* o = d; o; o = o->next) {
                bool there = false;
                for (Decl* h = find(sc, q.name); h; h = h->next) there = there || (h->k == o->k && h->fn == o->fn && h->tm == o->tm && h->t == o->t && h->var == o->var);
                if (sc->k == S_CLASS && o->k == D_FUNC) for (Decl* h = find(sc, q.name); h; h = h->next) there = there || (h->k == D_FUNC && h->fn->cls == sc->cls && same_params(h->fn->t, o->fn->t));   // hidden
                if (there) continue;
                Decl* c = declare(sc, q.name, o->k, q.tok);
                c->t = o->t; c->val = o->val; c->fn = o->fn; c->var = o->var; c->tm = o->tm; c->ns = o->ns; c->field = o->field;
            }
        } while (accept(P_COMMA));
        semi();
    }
    __device__ __noinline__ void use_namespace(Scope* s, Scope* ns) {
        for (uint32_t i = 0; i < s->nused; i++) if (s->used[i] == ns) return;
        Scope** l = make<Scope*>(s->nused + 1);
        for (uint32_t i = 0; i < s->nused; i++) l[i] = s->used[i];
        l[s->nused++] = ns;
        s->used = l;
    }
    __device__ __noinline__ void namespace_declaration(bool is_inline) {
        p++;
        Attrs at{};
        attributes(at);
        Scope* was = sc;
        if (kind() == T_ID && kind(1) == P_ASSIGN) {
            Name* n = toks[p].name;
            const uint32_t tok = p;
            p += 2;
            QName q{};
            if (!qualified_name(q)) return;
            Decl* d = resolve(q, true);
            if (!d || d->k != D_NS) { fail(q.tok, "this is not a namespace:", q.name); return; }
            declare(sc, n, D_NS, tok)->ns = d->ns;
            semi();
            return;
        }
        do {
            Name* n = kind() == T_ID ? toks[p].name : nullptr;
            const uint32_t tok = p;
            if (n) p++;
            attributes(at);
            Decl* d = find(sc, n ? n : intern("(anonymous)"));
            if (d && d->k != D_NS) { fail(tok, "this name is something else already:", n); return; }
            if (!d) {
                Scope* s = new_scope(S_NS, sc);
                s->name = n; s->anon = !n || sc->anon; s->inline_ns = is_inline;
                d = declare(sc, n ? n : intern("(anonymous)"), D_NS, tok);
                d->ns = s;
                if (!n || is_inline) use_namespace(sc, s);
            }
            sc = d->ns;
        } while (accept(P_SCOPE));
        if (kind() != P_LBC) { fail("expected '{'"); return; }
        const uint32_t end = match[p];
        p++;
        while (p < end && !bad()) declaration();
        if (!bad()) p = end + 1;
        sc = was;
    }
    __device__ __noinline__ void declaration() {
        switch (kind()) {
            case P_SEMI: p++; return;
            case K_EXTENSION: p++; return;
            case K_TYPEDEF:   // the C library declares complex types that nothing here can use
                for (uint32_t q = p; toks[q].k != P_SEMI && toks[q].k != T_EOF; q++) if (toks[q].k == T_ID && is_word_(toks[q].name, "_Complex")) { p = q; while (kind() != P_SEMI && kind() != T_EOF) skip(); semi(); return; }
                break;
            case K_NAMESPACE: namespace_declaration(false); return;
            case K_USING: using_declaration(); return;
            case K_TEMPLATE: template_declaration(nullptr); return;
            case K_STATIC_ASSERT: static_assertion(); return;
            case K_INLINE: if (kind(1) == K_NAMESPACE) { p++; namespace_declaration(true); return; } break;
            case K_ASM: { p++; const uint32_t at = p; skip(); semi(); uint32_t v = at; push(file_asm, v); return; }
            case K_EXTERN:
                if (kind(1) == K_TEMPLATE) { while (kind() != P_SEMI && kind() != T_EOF) skip(); semi(); return; }
                if (kind(1) == T_STR) {
                    const bool c = src[toks[p + 1].off + 1] == 'C' && toks[p + 1].len == 3;
                    p += 2;
                    const int was = c_linkage;
                    c_linkage = c ? c_linkage + 1 : 0;
                    if (kind() == P_LBC) {
                        const uint32_t end = match[p];
                        p++;
                        while (p < end && !bad()) declaration();
                        if (!bad()) p = end + 1;
                    } else { extern_once = true; declaration(); }
                    c_linkage = was;
                    return;
                }
                break;
            case T_ID: case K_EXPLICIT:
                if (guide_ahead()) {
                    accept(K_EXPLICIT);
                    const uint32_t at = p;
                    Specs s{};
                    Declr d{};
                    guide_head(d);
                    if (bad()) return;
                    Decl* g = make<Decl>();
                    g->k = D_FUNC; g->fn = new_function(s, d, sc, nullptr);
                    add_guide(d.q.name, g, at);
                    semi();
                    return;
                }
                break;
            default: break;
        }
        simple_declaration(nullptr);
    }
    List<uint32_t> file_asm;
    bool extern_once;           // extern "C" int x; is only a declaration
    List<Var*> globals;

    // Declarations of variables, functions and types. In a function, the statements go to `out`.
    __device__ __noinline__ void simple_declaration(List<Stmt*>* out) {
        const uint32_t start = p;
        const bool once = extern_once;
        extern_once = false;
        Specs s{};
        specifiers(s);
        if (bad()) return;
        if (accept(P_SEMI)) {
            if (s.no_type && !out) fail(start, "this declares nothing");
            if (s.t && s.t->k == TY_CLASS && !s.t->cls->name && s.t->cls->is_union && out) fail(start, "gpucc does not know anonymous unions here");
            return;
        }
        if (s.t && s.t->k == TY_AUTO && (kind() == P_LBR || ((kind() == P_AND || kind() == P_LAND) && kind(1) == P_LBR))) {
            if (!out) { fail("structured bindings belong into functions"); return; }
            binding(s, *out);
            return;
        }
        for (bool first = true;; first = false) {
            Declr d{};
            const uint32_t tok = p;
            if (!s.t) {   // X::X(), X::~X(), X::operator int()
                uint32_t q = p, last = p;
                while (kind_at(q) != P_LPAR && kind_at(q) != T_EOF) { if (kind_at(q) == P_SCOPE) last = q + 1; if (kind_at(q) == K_OPERATOR) break; q++; }
                if (last == p || !constructor_ahead()) { fail(tok, kind() == T_ID ? "expected a type instead of" : "expected a declaration", toks[tok].name); return; }
                if (kind_at(last) == T_ID) {
                    constructor_at = last;   // read the class only
                    qualified_name(d.q, true);
                    constructor_at = 0;
                    if (bad()) return;
                    d.q.kind = F_CTOR; d.q.name = toks[last].name; d.q.tok = last; d.named = true; d.t = basic[TY_VOID]; d.has_params = true;
                    p = last + 1;
                    Scope* was = sc;
                    sc = d.q.in;
                    suffixes(d);
                    sc = was;
                } else { d.has_params = true; declarator(d, basic[TY_VOID]); }
            } else declarator(d, s.t);
            if (bad()) return;
            asm_label(d.at);
            attributes(d.at);
            if (s.is_typedef) add_typedef(sc, d, s, tok);
            else if (d.is_fn && d.t->k == TY_FUNC) {
                Scope* home = d.q.in ? d.q.in : sc;
                while (home->k == S_BLOCK) home = home->parent && home->parent->k != S_BLOCK && home->parent->k != S_NS ? home->parent : home->parent;
                while (home->k != S_NS && !d.q.in) home = home->parent;
                Class* c = home->k == S_CLASS ? home->cls : nullptr;
                Func* f = nullptr;
                if (c) {   // defined outside of its class
                    Name* key = d.q.kind == F_CTOR ? intern("{}") : d.q.name;
                    for (Decl* o = find(home, key); o; o = o->next) if (o->k == D_FUNC && same_params(o->fn->t, d.t)) f = o->fn;
                    if (!f) { fail(d.q.tok, "the class has no such member function:", d.q.name); return; }
                    if (f->body || f->synth) { fail(d.q.tok, "this function is defined twice:", d.q.name); return; }
                    for (uint32_t i = 0; i < f->nparams; i++) if (f->params[i].def) d.params[i].def = f->params[i].def;
                    f->params = d.params; f->tok = d.q.tok;
                    if (s.is_inline || s.is_constexpr) f->is_inline = true;
                    else if (!f->is_constexpr && !f->tm && !f->declared_inline) f->is_inline = false;
                    merge(f->at, d.at); merge(f->at, s.at);
                } else {
                    if (out && fn) { Func* was = fn; fn = nullptr; f = declare_function(s, d, home, nullptr); fn = was; if (f && home != sc) declare(sc, d.q.name, D_FUNC, tok)->fn = f; }
                    else f = declare_function(s, d, home, nullptr);
                }
                if (bad() || !f) return;
                if (first && (kind() == P_LBC || kind() == P_COLON || kind() == P_ASSIGN || kind() == K_TRY)) {
                    if (out) { fail("a function cannot be defined inside another one"); return; }
                    function_end(f);
                    return;
                }
            } else variable(s, d, tok, once, out);
            if (bad()) return;
            if (!accept(P_COMMA)) break;
        }
        semi();
    }
    __device__ __noinline__ void variable(Specs& s, Declr& d, uint32_t tok, bool once, List<Stmt*>* out) {
        Type* t = d.t;
        Attrs at = s.at;
        merge(at, d.at);
        if (is_void(t)) { fail(tok, "a variable cannot have the type void:", d.q.name); return; }
        const bool has_init = kind() == P_ASSIGN || kind() == P_LBC || kind() == P_LPAR;
        if (s.is_constexpr) t = qual(t, CV_CONST);
        Scope* const before = sc;
        Scope* home = d.q.in ? d.q.in : sc;
        Var* v = nullptr;
        const bool file = !out || !fn;
        if (d.q.in && home->k == S_CLASS) {   // a static member
            Decl* o = find(home, d.q.name);
            if (!o || o->k != D_VAR) { fail(d.q.tok, "the class has no such static member:", d.q.name); return; }
            v = o->var; v->defined = true; v->at = at;
            if (v->t->k == TY_ARRAY && v->t->n < 0) v->t = t;
            sc = home;
        } else {
            for (Decl* o = find(home, d.q.name); o; o = o->next) {
                if (o->k == D_TYPE) continue;
                if (o->k != D_VAR || !(file || s.is_extern) || (o->var->defined && has_init) || !same_decl(o->var->t, t)) { fail(d.q.tok, "this name is declared twice:", d.q.name); return; }
                v = o->var;
                if (v->t->k == TY_ARRAY && v->t->n < 0) v->t = t;
                merge(v->at, at);
                break;
            }
        }
        const bool fresh = !v;
        if (!v) {
            v = new_var(d.q.name, t, d.q.tok);
            v->at = at; v->scope = home;
            v->is_static = s.is_static; v->is_constexpr = s.is_constexpr; v->is_tls = s.is_tls;
            v->is_inline = s.is_inline;
            v->c_name = c_linkage > 0;
            // const at namespace scope is internal
            if (file && !s.is_extern && !once && !s.is_inline && (t->cv & CV_CONST || (t->k == TY_ARRAY && t->base->cv & CV_CONST)) && !(t->cv & CV_VOLATILE)) v->is_static = true;
        }
        v->is_extern = s.is_extern && !has_init;
        if (file) { if (!((s.is_extern || once) && !has_init)) v->defined = true; if (fresh) { push(globals, v); v->fn = nullptr; } }
        // the name can be used in its own initial value
        if (fresh && t->k != TY_AUTO && !(t->k == TY_LREF && t->base->k == TY_AUTO)) declare(home, d.q.name, D_VAR, d.q.tok)->var = v;
        if (!file && s.is_extern) { v->fn = nullptr; push(globals, v); return; }
        if (v->is_extern) return;
        if (file && once && !has_init) return;
        if (!file && v->is_static) { v->label = 0; }
        initial_value(v);
        if (bad()) return;
        if (fresh && (t->k == TY_AUTO || (is_ref(t) && t->base->k == TY_AUTO) || bare_auto(t))) declare(home, d.q.name, D_VAR, d.q.tok)->var = v;
        sc = before;
        if (out && fn) { Stmt* st = make<Stmt>(); st->k = ST_VAR; st->var = v; st->tok = tok; push(*out, st); }
    }
    __device__ static bool bare_auto(Type* t) { while (t->k == TY_PTR || is_ref(t)) t = t->base; return t->k == TY_AUTO; }
    __device__ static bool same_decl(Type* a, Type* b) { return a == b || (a->k == TY_ARRAY && b->k == TY_ARRAY && a->base == b->base && (a->n < 0 || b->n < 0)); }
