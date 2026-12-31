    // Included inside struct Compiler of gpu_cxx.cuh: names of the Itanium ABI, and the C text.

    Buf  text_types, text_protos, text_vars, text_code, text_start;   // the parts of the C file, in this order
    Buf* o;                     // where the text goes

    __device__ __noinline__ void room(Buf& b, uint64_t more) {
        if (b.n + more <= b.cap) return;
        uint64_t c = b.cap ? b.cap * 2 : 4096;
        while (c < b.n + more) c *= 2;
        char* q = make<char>(c);
        if (b.n) memcpy(q, b.p, b.n);
        b.p = q; b.cap = c;
    }
    __device__ __noinline__ void ws(const char* s, uint32_t n) { if (res->error == 2) return; room(*o, n + 1); if (n) memcpy(o->p + o->n, s, n); o->n += n; }
    __device__ void w(const char* s) { ws(s, text_len(s)); }
    __device__ void wc(char c) { ws(&c, 1); }
    __device__ __noinline__ void wu(uint64_t v) { char t[24]; int n = 24; do { t[--n] = (char)('0' + v % 10); v /= 10; } while (v); ws(t + n, (uint32_t)(24 - n)); }
    __device__ __noinline__ void wx(uint64_t v) { char t[20]; int n = 20; do { const int d = (int)(v & 15); t[--n] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v >>= 4; } while (v); ws(t + n, (uint32_t)(20 - n)); }
    __device__ void wn(Name* n) { ws(n->s, n->len); }

    // ---- names of the ABI
    struct Sub { uint8_t k; const void* p; };   // what S_, S0_ ... stand for
    Sub      subs[64]; uint32_t nsubs;
    __device__ __noinline__ bool sub(uint8_t k, const void* q) {
        for (uint32_t i = 0; i < nsubs; i++) if (subs[i].k == k && subs[i].p == q) {
            wc('S');
            if (i) { uint32_t v = i - 1; char t[8]; int n = 8; do { const uint32_t d = v % 36; t[--n] = (char)(d < 10 ? '0' + d : 'A' + d - 10); v /= 36; } while (v); ws(t + n, (uint32_t)(8 - n)); }
            wc('_');
            return true;
        }
        return false;
    }
    __device__ void add_sub(uint8_t k, const void* q) { if (nsubs < 64) { subs[nsubs].k = k; subs[nsubs].p = q; nsubs++; } }
    __device__ void source_name(Name* n) { wu(n->len); wn(n); }
    __device__ static Scope* around(Scope* s) { while (s && (s->k == S_PARAMS || s->k == S_BLOCK)) s = s->parent; return s; }
    __device__ bool is_std(Scope* s) const { return s && s->k == S_NS && s->parent == global && s->name && s->name->len == 3 && differ(s->name->s, "std", 3) == 0; }
    __device__ __noinline__ void prefix_of(Scope* s) {   // the namespaces and classes around a name
        s = around(s);
        if (!s || s == global) return;
        if (is_std(s)) { w("St"); return; }
        if (s->k == S_CLASS) { class_prefix(s->cls); return; }
        if (sub(1, s)) return;
        prefix_of(s->parent);
        if (s->name) source_name(s->name); else w("12_GLOBAL__N_1");
        add_sub(1, s);
    }
    __device__ __noinline__ void class_prefix(Class* c) {
        if (sub(2, c)) return;
        if (c->tm) { if (!sub(3, c->tm)) { prefix_of(c->scope->parent); source_name(c->name); add_sub(3, c->tm); } template_names(c->targs, c->ntargs); }
        else { prefix_of(c->scope->parent); source_name(c->name ? c->name : c->typedef_name ? c->typedef_name : intern("_unnamed")); }
        add_sub(2, c);
    }
    __device__ static bool nested(Scope* s, Scope* g) { s = around(s); return s && s != g; }
    __device__ __noinline__ void class_name(Class* c) {
        Scope* s = around(c->scope->parent);
        if (s && s != global && !is_std(s)) { if (sub(2, c)) return; wc('N'); class_prefix(c); wc('E'); }
        else class_prefix(c);
    }
    __device__ __noinline__ void template_names(TArg* a, uint32_t n) {
        wc('I');
        for (uint32_t i = 0; i < n; i++) template_name(a[i]);
        wc('E');
    }
    __device__ __noinline__ void template_name(const TArg& a) {
        if (a.k == TArg::TYPE) { mangle(a.t); return; }
        if (a.k == TArg::PACK) { wc('J'); for (uint32_t i = 0; i < a.n; i++) template_name(a.pack[i]); wc('E'); return; }
        if (a.k == TArg::TEMPLATE) { if (!sub(3, a.tm)) { prefix_of(a.tm->scope); source_name(a.tm->name); add_sub(3, a.tm); } return; }
        wc('L');
        mangle(a.t);
        if (a.v < 0 && !is_unsigned(a.t)) { wc('n'); wu(0 - (uint64_t)a.v); } else wu((uint64_t)a.v);
        wc('E');
    }
    __device__ __noinline__ void mangle(Type* t) {
        if (t->cv && t->k != TY_ARRAY) {
            if (sub(4, t)) return;
            if (t->cv & CV_VOLATILE) wc('V');
            if (t->cv & CV_CONST) wc('K');
            mangle(t->unq);
            add_sub(4, t);
            return;
        }
        static constexpr char CODES[] = "?vbcahDsDiwstijlmxynofdeDn";
        (void)CODES;
        switch (t->k) {
            case TY_VOID: wc('v'); return; case TY_BOOL: wc('b'); return; case TY_CHAR: wc('c'); return; case TY_SCHAR: wc('a'); return; case TY_UCHAR: wc('h'); return;
            case TY_CHAR16: w("Ds"); return; case TY_CHAR32: w("Di"); return; case TY_WCHAR: wc('w'); return; case TY_SHORT: wc('s'); return; case TY_USHORT: wc('t'); return;
            case TY_INT: wc('i'); return; case TY_UINT: wc('j'); return; case TY_LONG: wc('l'); return; case TY_ULONG: wc('m'); return; case TY_LLONG: wc('x'); return; case TY_ULLONG: wc('y'); return;
            case TY_I128: wc('n'); return; case TY_U128: wc('o'); return; case TY_FLOAT: wc('f'); return; case TY_DOUBLE: wc('d'); return; case TY_LDOUBLE: wc('e'); return; case TY_NULLPTR: w("Dn"); return;
            case TY_CLASS: class_name(t->cls); return;
            case TY_ENUM: {
                Enum* e = t->en;
                Scope* s = around(e->scope);
                if (sub(5, e)) return;
                const bool in = s && s != global && !is_std(s);
                if (in) wc('N');
                prefix_of(s);
                source_name(e->name ? e->name : intern("_unnamed"));
                if (in) wc('E');
                add_sub(5, e);
                return;
            }
            default: break;
        }
        if (sub(4, t)) return;
        switch (t->k) {
            case TY_PTR: wc('P'); mangle(t->base); break;
            case TY_LREF: wc('R'); mangle(t->base); break;
            case TY_RREF: wc('O'); mangle(t->base); break;
            case TY_ARRAY: wc('A'); if (t->n >= 0) wu((uint64_t)t->n); wc('_'); mangle(t->base); break;
            case TY_FUNC: wc('F'); mangle(t->base); parameter_names(t); wc('E'); break;
            case TY_PARAM: wc('T'); if (t->n) wu((uint64_t)t->n - 1); wc('_'); break;
            default: wc('?'); break;
        }
        add_sub(4, t);
    }
    __device__ __noinline__ static bool plain_pattern(Type* t) {   // names nothing that depends on a parameter in a way unknown here
        if (!t->dep) return true;
        if (t->k == TY_PARAM) return !t->pack;
        if (t->k == TY_PTR || t->k == TY_LREF || t->k == TY_RREF) return plain_pattern(t->base);
        if (t->k != TY_FUNC || !plain_pattern(t->base)) return false;
        for (uint32_t i = 0; i < t->nargs; i++) if (!plain_pattern(t->args[i])) return false;
        return true;
    }
    // Is this type the same in all files that declare it?
    __device__ __noinline__ static bool common_type(Type* t) {
        for (; t; t = t->base) {
            if (t->k == TY_CLASS) return common_class(t->cls);
            if (t->k == TY_ENUM) return t->en->name && !hidden_scope(t->en->scope);
            for (uint32_t i = 0; t->k == TY_FUNC && i < t->nargs; i++) if (!common_type(t->args[i])) return false;
        }
        return true;
    }
    __device__ __noinline__ static bool common_class(Class* c) { return !c->closure && c->name && !hidden_scope(c->scope) && common_args(c->targs, c->ntargs); }
    __device__ __noinline__ static bool common_args(TArg* a, uint32_t n) {
        for (uint32_t i = 0; i < n; i++) if ((a[i].k == TArg::TYPE && !common_type(a[i].t)) || (a[i].k == TArg::PACK && !common_args(a[i].pack, a[i].n))) return false;
        return true;
    }
    // Inline and template functions are private to a file here. If a program takes the address of one, that has to be the same
    // in all files, so there it is a function with the name of the ABI that calls the private one.
    List<Func*> addressed;
    __device__ __noinline__ Name* address_name(Func* f) {
        use(f);
        if (f->at.kernel && !device) return kernel_name(f);
        if (device && !bad()) fail(writing ? writing->tok : f->tok, "a kernel cannot use the address of a function:", f->name);
        Name* own = link_name(f);
        if (f->address) return f->address;
        const bool shared = (f->tm || f->is_inline) && !(f->is_static && !f->cls) && !f->synth && f->body && !f->is_extern_c && !f->at.asm_label && !f->t->variadic && f->kind != F_CTOR && f->kind != F_DTOR &&
                            !hidden_scope(f->scope) && (!f->cls || common_class(f->cls)) && common_type(f->t) && common_args(f->targs, f->tm ? f->ntargs : 0);
        if (!shared || bad()) return f->address = own;
        f->address = function_name(f, false);
        push(addressed, f);
        Buf* was = o;
        o = &text_protos;
        signature(f, false, f->address);
        w(";\n");
        o = was;
        return f->address;
    }
    __device__ __noinline__ void parameter_names(Type* t) {
        if (!t->nargs && !t->variadic) wc('v');
        for (uint32_t i = 0; i < t->nargs; i++) mangle(t->args[i]);
        if (t->variadic) wc('z');
    }
    __device__ __noinline__ void unqualified(Func* f, bool base) {
        if (f->kind == F_CTOR) { w(base ? "C2" : "C1"); return; }
        if (f->kind == F_DTOR) { w(dtor_part ? "D0" : base ? "D2" : "D1"); return; }
        if (f->kind == F_CONV) { w("cv"); mangle(f->t->base); return; }
        if (f->kind != F_OP) { source_name(f->name); return; }
        const uint32_t n = f->t->nargs + (f->is_method ? 1 : 0);
        const char* s = "??";
        switch (f->op) {
            case P_LPAR: s = "cl"; break; case P_LBR: s = "ix"; break; case P_ARROW: s = "pt"; break; case P_ARROWSTAR: s = "pm"; break; case P_PLUS: s = n == 1 ? "ps" : "pl"; break; case P_MINUS: s = n == 1 ? "ng" : "mi"; break;
            case P_STAR: s = n == 1 ? "de" : "ml"; break; case P_SLASH: s = "dv"; break; case P_PCT: s = "rm"; break; case P_XOR: s = "eo"; break; case P_AND: s = n == 1 ? "ad" : "an"; break; case P_OR: s = "or"; break;
            case P_TILDE: s = "co"; break; case P_NOT: s = "nt"; break; case P_ASSIGN: s = "aS"; break; case P_LT: s = "lt"; break; case P_GT: s = "gt"; break; case P_LE: s = "le"; break; case P_GE: s = "ge"; break;
            case P_EQ: s = "eq"; break; case P_NE: s = "ne"; break; case P_LAND: s = "aa"; break; case P_LOR: s = "oo"; break; case P_SHL: s = "ls"; break; case P_SHR: s = "rs"; break;
            case P_PLUSEQ: s = "pL"; break; case P_MINUSEQ: s = "mI"; break; case P_STAREQ: s = "mL"; break; case P_SLASHEQ: s = "dV"; break; case P_PCTEQ: s = "rM"; break; case P_XOREQ: s = "eO"; break;
            case P_ANDEQ: s = "aN"; break; case P_OREQ: s = "oR"; break; case P_SHLEQ: s = "lS"; break; case P_SHREQ: s = "rS"; break; case P_INC: s = "pp"; break; case P_DEC: s = "mm"; break; case P_COMMA: s = "cm"; break;
            case K_NEW: s = "nw"; break; case K_AUTO: s = "na"; break; case K_DELETE: s = "dl"; break; case K_VOID: s = "da"; break;
            default: break;
        }
        w(s);
    }
    __device__ __noinline__ Name* function_name(Func* f, bool base) {
        Buf b{};
        Buf* was = o;
        o = &b;
        nsubs = 0;
        w("_Z");
        encoding(f, base);
        o = was;
        return intern(b.p, (uint32_t)b.n);
    }
    __device__ __noinline__ void encoding(Func* f, bool base) {
        Scope* s = around(f->scope);
        if (s && s != global && !is_std(s)) { wc('N'); if (f->is_method && f->t->is_const_fn) wc('K'); prefix_of(s); unqualified(f, base); if (f->tm) { add_sub(5, f->tm); template_names(f->targs, f->ntargs); } wc('E'); }
        else { if (is_std(s)) w("St"); unqualified(f, base); if (f->tm) { add_sub(5, f->tm); template_names(f->targs, f->ntargs); } }
        // A template function is named after the types as the template declares them, with T_ for a parameter.
        Type* t = f->tm && f->tm->pat && plain_pattern(f->tm->pat->t) ? f->tm->pat->t : f->t;
        if (f->tm) mangle(t->base);
        parameter_names(t);
    }
    __device__ static bool hidden_scope(Scope* s) { for (; s; s = s->parent) if (s->anon || s->k == S_BLOCK) return true; return false; }
    __device__ __noinline__ Name* asm_name(uint32_t tok) {   // the C library writes it as "" "name"
        uint32_t len = 0, n = 0;
        for (uint32_t i = tok; toks[i].k == T_STR; i++) len += toks[i].len;
        char* s = make<char>(len + 1);   // the name keeps it
        if (!s) return intern("");
        for (; toks[tok].k == T_STR; tok++) for (uint32_t i = 1; i + 1 < toks[tok].len; i++) s[n++] = src[toks[tok].off + i];
        return intern(s, n);
    }
    __device__ __noinline__ Name* token_text(uint32_t tok) {   // of a string, without the quotes
        const Tok& t = toks[tok];
        return t.k == T_STR && t.len >= 2 ? intern(src + t.off + 1, t.len - 2) : intern("");
    }
    // Functions that other files can see get their name from the ABI, all others a number.
    __device__ static bool visible(Func* f) { return !f->is_inline && !f->tm && !(f->is_static && !f->cls) && (!f->synth || f->outside) && !f->scope->anon; }
    __device__ __noinline__ Name* link_name(Func* f) {
        if (f->link) return f->link;
        if (f->at.asm_label) return f->link = asm_name(f->at.asm_label);
        const bool plain = f->is_extern_c || (f->kind == F_PLAIN && f->scope == global && is_word_(f->name, "main"));
        const bool own = f->body || f->synth;   // defined here
        if (!own || (visible(f) && !hidden_scope(f->scope))) return f->link = plain ? f->name : function_name(f, false);
        return f->link = numbered(f->kind == F_PLAIN ? f->name : f->kind == F_CTOR ? f->cls->name : nullptr, ++next_id);
    }
    __device__ __noinline__ Name* numbered(Name* n, uint32_t id) {
        Buf b{};
        Buf* was = o;
        o = &b;
        if (n) wn(n);
        wc('_'); wu(id);
        o = was;
        return intern(b.p, (uint32_t)b.n);
    }
    __device__ __noinline__ static bool of_template(Scope* s) { for (; s; s = s->parent) if (s->k == S_PARAMS || (s->k == S_CLASS && s->cls->tm)) return true; return false; }
    __device__ __noinline__ Name* link_name(Var* v) {
        if (v->link) return v->link;
        if (v->fn && !v->is_static) return v->link = numbered(v->name, v->id);
        if (v->at.asm_label) return v->link = asm_name(v->at.asm_label);
        if (v->no_name) return v->link = numbered(v->name, v->id);
        if (v->fn) {   // static in a function
            if (!v->fn->is_inline && !v->fn->tm) return v->link = numbered(v->name, v->id);
            if (hidden_scope(v->fn->scope) || (v->fn->is_static && !v->fn->cls)) return v->link = numbered(v->name, v->id);
            Buf b{};
            Buf* was = o;
            o = &b;
            nsubs = 0;
            w("_ZZ"); encoding(v->fn, false); wc('E'); source_name(v->name);
            uint32_t n = 0;
            for (uint32_t i = 0; i < v->fn->nstatics; i++) { if (v->fn->statics[i] == v) break; if (v->fn->statics[i]->name == v->name) n++; }
            if (n > 10) { w("__"); wu(n - 1); wc('_'); } else if (n) { wc('_'); wu(n - 1); }
            o = was;
            return v->link = intern(b.p, (uint32_t)b.n);
        }
        if ((v->is_static && !v->cls) || hidden_scope(v->scope)) return v->link = numbered(v->name, v->id);
        if (v->c_name || (v->scope == global && !v->cls)) return v->link = v->name;
        Buf b{};
        Buf* was = o;
        o = &b;
        nsubs = 0;
        const bool in_std = is_std(v->scope) && !v->cls;
        w(in_std ? "_Z" : "_ZN"); prefix_of(v->scope); source_name(v->name);
        if (v->scope->k == S_PARAMS && v->scope->tm && v->scope->tm->k == 3) template_names(v->scope->targs, v->scope->ntargs);
        if (!in_std) wc('E');
        o = was;
        return v->link = intern(b.p, (uint32_t)b.n);
    }

    // ---- types in C
    __device__ void tag(Class* c) { w(c->is_union ? "union C" : "struct C"); wu(c->id); if (c->name) { wc('_'); wn(c->name); } }
    __device__ __noinline__ void need_type(Type* t, bool whole) {
        while (t->k == TY_PTR || is_ref(t)) { t = t->base; whole = false; }
        if (t->k == TY_ENUM) return;
        if (t->k == TY_CLASS) { need_class(t->cls, whole); return; }
        if (t->k != TY_ARRAY && t->k != TY_FUNC) return;
        need_type(t->base, t->k == TY_ARRAY);
        for (uint32_t i = 0; t->k == TY_FUNC && i < t->nargs; i++) need_type(t->args[i], false);
        t = t->unq;
        if ((t->cname && t->era == era) || t->base == nullptr) return;
        t->era = era;
        if (!t->cname) t->cname = ++next_id;
        Buf* was = o;
        o = &text_types;
        w("typedef ");
        if (t->k == TY_ARRAY && t->base->k == TY_CLASS && t->base->cls == va_class) { w("__builtin_va_list T"); wu(t->cname); w(";\n"); o = was; return; }
        if (t->k == TY_ARRAY) { type(t->base); w(" T"); wu(t->cname); wc('['); wu(t->n < 0 ? 0 : (uint64_t)t->n); w("];\n"); }
        else { const bool mem_ret = by_pointer_now(t->base); type(t->base); if (mem_ret) wc('*'); w(" T"); wu(t->cname); parameter_types(t, mem_ret); w(";\n"); }
        o = was;
    }
    __device__ bool by_pointer_now(Type* t) { return t->k == TY_CLASS && (complete(t->cls), t->cls->complete) && by_pointer(t); }
    // An empty object is no argument in the ABI: C gets neither the parameter nor the value
    __device__ bool no_argument(Type* t) { return t->k == TY_CLASS && (complete(t->cls), t->cls->complete) && t->cls->empty && !by_pointer(t); }
    __device__ __noinline__ void parameter_types(Type* t, bool mem_ret) {
        wc('(');
        bool any = false;
        if (mem_ret) { type(t->base); wc('*'); any = true; }
        for (uint32_t i = 0; i < t->nargs; i++) if (!no_argument(t->args[i])) { if (any) wc(','); type(t->args[i]); if (by_pointer_now(t->args[i])) wc('*'); any = true; }
        if (t->variadic) w(any ? ",..." : ""); else if (!any) w("void");
        wc(')');
    }
    __device__ __noinline__ void need_class(Class* c, bool whole) {
        if (c == va_class) return;
        if (c->era != era) { c->era = era; c->emitted = 0; }
        if (!c->emitted) { c->emitted = 1; Buf* was = o; o = &text_types; tag(c); w(";\n"); o = was; }
        if (!whole || c->emitted == 2) return;
        complete(c);
        if (!c->complete) { if (!bad()) fail(c->tok, "this class is needed, but has no definition:", c->name); return; }
        c->emitted = 2;
        for (uint32_t i = 0; i < c->nfields; i++) need_type(c->fields[i]->t, true);
        // An address space makes another type from the one behind the pointer, which has to be known then.
        for (uint32_t i = 0; i < c->nfields; i++) if (device && c->fields[i]->argument) need_type(c->fields[i]->t->base, true);
        for (uint32_t i = 0; i < c->nfields; i++) if (tucked(c->fields[i]) == 1) need_part(c->fields[i]->t->cls);
        Buf* was = o;
        o = &text_types;
        tag(c);
        w("{");
        bool packed = false;
        const bool pointer = c->dynamic && !c->primary;
        uint32_t natural = pointer ? 8 : 1;
        uint64_t bits = pointer ? 64 : 0;
        uint32_t pads = 0;
        if (pointer) w("const void**_vptr;");
        for (uint32_t i = 0; i < c->nfields; i++) {
            Field* f = by_place(c, i);
            const uint8_t tuck = tucked(f);
            if (tuck == 2) continue;
            const uint32_t a = is_ref(f->t) ? 8 : align_of(f->t);
            if (!f->is_bits) {
                if (f->off % a) packed = true;
                const uint64_t end = (bits + 7) / 8, m = f->align > a ? f->align : a;
                if (c->odd && f->off > (end + m - 1) / m * m) pad_c(f->off - end, pads++);
                bits = 8 * ((uint64_t)f->off + (tuck ? f->t->cls->used : size_of(f->t)));
            } else if (f->width) bits = 8 * (uint64_t)f->off + f->bit + f->width;
            else bits = (bits + 8 * size_of(f->t) - 1) / (8 * size_of(f->t)) * (8 * size_of(f->t));
            if (a > natural) natural = a;
            field_c(f, tuck == 1);
            if (tuck == 1 && !(f->off % a) && f->align <= a) { w(" __attribute__((aligned("); wu(a); w(")))"); }
            if (f->align > a) { w(" __attribute__((aligned("); wu(f->align); w(")))"); if (f->align > natural) natural = f->align; }
            wc(';');
        }
        if (!c->nfields && !pointer) w("char e;");
        else if (natural > c->align) packed = true;
        const uint64_t end = (bits + 7) / 8;
        if (c->odd && (end + c->align - 1) / c->align * c->align < c->size) pad_c(c->used - end, pads);
        wc('}');
        if (packed) w("__attribute__((packed))");
        if (c->align > natural || packed) { w("__attribute__((aligned("); wu(c->align); w(")))"); }
        w(";\n");
        if (check_layout) { w("_Static_assert(sizeof("); tag(c); w(")=="); wu(c->size); w(",\"size of "); if (c->name) wn(c->name); w("\");\n"); }
        o = was;
    }
    __device__ __noinline__ void field_c(Field* f, bool part) {
        if (device && f->argument) w(f->argument == 1 ? "__attribute__((address_space(1))) " : "__attribute__((address_space(3))) ");
        if (part) { tag(f->t->cls); w("_part "); field_name(f); } else declare_c(f->t, nullptr, f, 0);
        if (f->is_bits) { wc(':'); wu(f->width); }
    }
    __device__ void pad_c(uint64_t n, uint32_t no) { w("char _pad"); wu(no); wc('['); wu(n); w("];"); }
    // Where others use the padding of a class, its place in their struct has another type: the same members, and nothing
    // behind them. Its objects are accessed through a pointer to the class itself, see sub_begin.
    __device__ __noinline__ void need_part(Class* c) {
        if (c->part) return;
        c->part = 1;
        for (uint32_t i = 0; i < c->nfields; i++) if (tucked(c->fields[i]) == 1) need_part(c->fields[i]->t->cls);
        Buf* was = o;
        o = &text_types;
        tag(c); w("_part{");
        const bool pointer = c->dynamic && !c->primary;
        uint64_t bits = pointer ? 64 : 0;
        uint32_t pads = 0;
        if (pointer) w("const void**_vptr;");
        for (uint32_t i = 0; i < c->nfields; i++) {
            Field* f = by_place(c, i);
            const uint8_t tuck = tucked(f);
            if (tuck == 2 || (f->is_bits && !f->width)) continue;
            const uint64_t at = 8 * (uint64_t)f->off + (f->is_bits ? f->bit : 0);
            if (c->is_union) bits = at;
            if (at > bits && (bits + 7) / 8 * 8 < at) pad_c((at - bits) / 8, pads++); else if (at > bits) w("char:0;");
            field_c(f, tuck == 1);
            wc(';');
            const uint64_t end = at + (f->is_bits ? f->width : 8 * (tuck ? f->t->cls->used : is_ref(f->t) ? 8 : f->t->k == TY_ARRAY && f->t->n == 0 ? 0 : size_of(f->t)));
            if (end > bits) bits = end;
        }
        if ((bits + 7) / 8 < c->used) pad_c(c->used - (bits + 7) / 8, pads);
        w("}__attribute__((packed));\n");
        o = was;
    }
    // Around the C code of the object that has the member f
    __device__ __noinline__ void sub_begin(Field* f) {
        const uint8_t tuck = tucked(f);
        if (!tuck) return;
        w("(*("); type(f->t); w("*)"); w(tuck == 2 ? "((char*)&" : "&");
    }
    __device__ __noinline__ void sub_end(Field* f) {
        const uint8_t tuck = tucked(f);
        if (tuck == 2) { wc('+'); wu(f->off); w("))"); return; }
        wc('.'); field_name(f);
        if (tuck) wc(')');
    }
    __device__ static bool by_name(Class* c) { return c->is_union || c->odd || c->used < c->size; }   // its struct can have padding of its own
    __device__ static bool left_out(Field* f) { return (f->is_bits && !f->name) || tucked(f) == 2; }    // no part of a list of values
    bool check_layout;
    __device__ __noinline__ void type(Type* t) {
        const char* s = nullptr;
        switch (t->k) {
            case TY_VOID: s = "void"; break; case TY_BOOL: s = "_Bool"; break; case TY_CHAR: s = "char"; break; case TY_SCHAR: s = "signed char"; break; case TY_UCHAR: s = "unsigned char"; break;
            case TY_CHAR16: case TY_USHORT: s = "unsigned short"; break; case TY_SHORT: s = "short"; break; case TY_WCHAR: case TY_INT: s = "int"; break; case TY_CHAR32: case TY_UINT: s = "unsigned"; break;
            case TY_LONG: s = "long"; break; case TY_ULONG: s = "unsigned long"; break; case TY_LLONG: s = "long long"; break; case TY_ULLONG: s = "unsigned long long"; break;
            case TY_I128: s = "__int128"; break; case TY_U128: s = "unsigned __int128"; break; case TY_FLOAT: s = "float"; break; case TY_DOUBLE: s = "double"; break; case TY_LDOUBLE: s = "long double"; break;
            case TY_NULLPTR: s = "void*"; break;
            case TY_ENUM: type(t->en->under); break;
            case TY_CLASS: need_class(t->cls, false); if (t->cls == va_class) w("struct __va_list_tag"); else tag(t->cls); break;
            case TY_ARRAY: case TY_FUNC: need_type(t, false); wc('T'); wu(t->unq->cname); break;
            case TY_PTR: case TY_LREF: case TY_RREF:
                if (t->base->k == TY_CLASS && t->base->cls == va_class) { w("__builtin_va_list"); return; }
                type(t->base); wc('*');
                break;
            default: fail(p, "this type is not known in the generated code"); break;
        }
        if (s) w(s);
        if (t->cv & CV_VOLATILE) w(" volatile");
    }
    // `type name`, with the lengths of arrays behind it
    __device__ __noinline__ void declare_c(Type* t, Name* n, Field* f, uint32_t num) {
        Type* e = t;
        while (e->k == TY_ARRAY && !(e->base->k == TY_CLASS && e->base->cls == va_class)) e = e->base;
        type(e);
        wc(' ');
        if (f) field_name(f); else if (n) wn(n); else { w("_t"); wu(num); }
        for (Type* q = t; q != e; q = q->base) { wc('['); wu(q->n < 0 ? 0 : (uint64_t)q->n); wc(']'); }
    }
    __device__ __noinline__ void field_name(Field* f) { if (f->is_bits && !f->name) return; if (f->name) { wn(f->name); wc('_'); } else { w("_f"); wu(f->index); } }

    // ---- what the code uses
    Func *wanted_first, *wanted_last;
    __device__ __noinline__ void use(Func* f) {
        if (f->era != era) { f->era = era; if (f->wanted || !f->emitted) f->proto = f->wanted = f->emitted = false; }   // not those of builtin()
        if (f->proto || bad()) return;
        if (f->at.kernel && !device) { use_kernel(f); return; }
        f->proto = true;
        const bool own = f->body || f->synth;
        if (!own && (f->tm || f->cls) && !f->at.asm_label && (f->tm || of_template(f->scope))) { fail(f->tok, "this function is used, but has no definition:", f->name); return; }
        if (own) {
            if (f->synth && !f->code) synthesize(f);
            else need_body(f);
            if (wanted_last) wanted_last->wnext = f; else wanted_first = f;
            wanted_last = f; f->wnext = nullptr;
            f->wanted = true;
        } else if (f->auto_ret) { fail(f->tok, "this function needs a definition first:", f->name); return; }
        Buf* was = o;
        o = &text_protos;
        signature(f, false);
        w(";\n");
        o = was;
    }
    __device__ __noinline__ void attributes_c(Attrs& a, bool function) {
        if (a.weak) w("__attribute__((weak)) ");
        if (a.used) w("__attribute__((used)) ");
        if (a.section) { w("__attribute__((section(\""); wn(token_text(a.section)); w("\"))) "); }
        if (a.visibility) { w("__attribute__((visibility(\""); wn(token_text(a.visibility)); w("\"))) "); }
        if (a.alias) { w("__attribute__((alias(\""); wn(token_text(a.alias)); w("\"))) "); }
        if (function && a.noinline_) w("__attribute__((noinline)) ");
        if (function && a.always_inline) w("__attribute__((always_inline)) ");
        if (function && a.noreturn) w("__attribute__((noreturn)) ");
    }
    __device__ __noinline__ void signature(Func* f, bool names, Name* as = nullptr) {
        Type* t = f->t;
        need_type(t->base, true);
        for (uint32_t i = 0; i < t->nargs; i++) need_type(t->args[i], true);
        const bool own = f->body || f->synth;
        if (as && as == f->address) w("__attribute__((weak)) ");
        else if (own && (!visible(f) || hidden_scope(f->scope)) && !f->at.alias) w(f->is_inline && !f->at.noinline_ && !f->at.constructor ? "static inline " : "static ");
        attributes_c(f->at, true);
        const bool mem_ret = by_pointer(t->base);
        type(t->base);
        if (mem_ret) wc('*');
        wc(' ');
        wn(as ? as : link_name(f));
        wc('(');
        bool any = false;
        if (mem_ret) { type(t->base); w("*"); if (names) w(" _r"); any = true; }
        if (f->is_method) { if (any) wc(','); need_class(f->cls, true); tag(f->cls); wc('*'); if (names) { wc(' '); wn(link_name(this_var(f))); } any = true; }
        for (uint32_t i = 0; i < t->nargs; i++) {
            Type* a = t->args[i];
            if (no_argument(a)) continue;
            if (any) wc(',');
            type(a);
            if (by_pointer(a)) wc('*');
            if (names) { wc(' '); if (f->params[i].var) wn(link_name(f->params[i].var)); else { w("_a"); wu(i); } }
            any = true;
        }
        if (t->variadic) w(any ? ",..." : ""); else if (!any) w("void");
        wc(')');
    }
    __device__ __noinline__ void use(Var* v) {
        if (v->era != era) { v->era = era; v->emitted = 0; }
        if (v->emitted || (v->fn && !v->is_static)) return;
        if (bad()) return;
        read_member_value(v);
        if (bad()) return;
        v->emitted = 1;
        if (v->fn && v->is_static) return;   // written where it is declared
        need_type(v->t, v->defined || v->t->k != TY_CLASS);
        const bool own = v->defined || v->is_inline;
        if (!own && device) { fail(v->tok, "a kernel can use only variables that are constant:", v->name); return; }
        Buf *was = o, *decls = temps_to;   // a function may be in the middle of its code
        List<Temp>* ends = pending;
        const bool eh = eh_on;
        const int32_t region = open_region;
        eh_on = false; open_region = -1;
        if (!own) {
            o = &text_protos;
            w("extern ");
            if (v->is_tls) w("__thread ");
            attributes_c(v->at, false);
            Type* t = v->t;
            if (t->k == TY_ARRAY && t->n < 0) { type(t->base); wc(' '); wn(link_name(v)); w("[]"); } else declare_c(t, link_name(v), nullptr, 0);
            w(";\n");
        } else define(v);
        o = was; temps_to = decls; pending = ends; eh_on = eh; open_region = region;
    }
    // The definition of a variable that exists all the time
    __device__ __noinline__ void define(Var* v) {
        if (v->ext) use_hidden(v->ext);
        need_type(v->t, true);
        Buf init{};
        o = &init;
        bool constant = !v->e || fixed(v->e, v->t);
        if (!constant && v->constant == 1) { init.n = 0; constant = cells_c(v->cells, v->t); }
        if (!constant && !bad()) { int64_t* q = cells_of(v->t) < (1u << 22) ? make<int64_t>(cells_of(v->t)) : nullptr; init.n = 0; constant = q && !is_ref(v->t) && evaluate(v->e, q) && cells_c(q, v->t); }
        const bool shared = (v->is_inline && !(v->is_static && !v->cls)) || (v->cls && of_template(v->scope)) || (v->fn && v->fn->is_inline);
        const bool internal = !shared && ((v->is_static && !v->cls) || hidden_scope(v->scope) || v->no_name);
        const bool dtor = !trivial_dtor(v->t);
        if (device && !bad() && !constant_everywhere(v, constant && !dtor)) return;
        // so that functions can use it before
        o = &text_protos;
        w(internal ? "static " : "extern ");
        definition_head(v, shared, constant && !dtor);
        w(";\n");
        o = &text_vars;
        if (internal) w("static ");
        definition_head(v, shared, constant && !dtor);
        if (constant && v->e) { wc('='); ws(init.p, (uint32_t)init.n); }
        else if (!v->e && v->t->cv & CV_CONST) w("={0}");
        w(";\n");
        if ((!constant || dtor) && !bad()) {
            if (v->is_tls) { fail(v->tok, "gpucc knows only constant initial values for thread_local:", v->name); return; }
            if (v->fn) { v->dynamic_init = true; return; }   // when the function gets there
            begin_startup();
            if (shared) { w("if(!"); wn(link_name(v)); w("_done){"); wn(link_name(v)); w("_done=1;"); }
            Place at{};
            at.k = PL_VAR; at.v = v;
            if (!constant) { put(&at, v->e); w(";\n"); finish_temps(startup_temps); }
            if (dtor) register_dtor(v);
            if (shared) { w("}"); Buf* b = o; o = &text_vars; w("__attribute__((weak)) char "); wn(link_name(v)); w("_done;\n"); o = b; }
        }
    }
    __device__ void use_hidden(Var* h) { Buf* was = o; use(h); o = was; }
    __device__ __noinline__ bool has_mutable(Type* t) {   // a constant of this class still has to be in writable memory
        while (t->k == TY_ARRAY) t = t->base;
        if (t->k != TY_CLASS) return false;
        for (uint32_t i = 0; i < t->cls->nfields; i++) if (t->cls->fields[i]->is_mutable || has_mutable(t->cls->fields[i]->t)) return true;
        return false;
    }
    __device__ __noinline__ void definition_head(Var* v, bool shared, bool constant) {
        if (shared && !v->at.weak) w("__attribute__((weak)) ");
        attributes_c(v->at, false);
        if (v->is_tls) w("__thread ");
        if (device) w("__attribute__((address_space(2))) ");
        Type* e = v->t;
        while (e->k == TY_ARRAY) e = e->base;
        if (constant && (e->cv & CV_CONST) && v->e && !has_mutable(e)) w("const ");
        if (v->at.align) { w("__attribute__((aligned("); wu(v->at.align); w("))) "); }
        declare_c(v->t, link_name(v), nullptr, 0);
    }
    __device__ __noinline__ void register_dtor(Var* v) {
        Type* e = v->t;
        while (e->k == TY_ARRAY) e = e->base;
        Func* d = dtor_of(e->cls);
        use(d);
        uses_atexit = true;
        if (e == v->t) { w("__cxa_atexit((void(*)(void*))"); wn(link_name(d)); w(",&"); wn(link_name(v)); w(",&__dso_handle);\n"); return; }
        const uint32_t id = ++next_id;
        Buf* was = o;
        o = &text_vars;
        w("static void _all"); wu(id); w("(void*_p){for(unsigned long _n="); wu(objects_in(v->t)); w(";_n--;)"); wn(link_name(d)); w("(("); type(ptr(e)); w(")_p+_n);}\n");
        o = was;
        w("__cxa_atexit(_all"); wu(id); w(",&"); wn(link_name(v)); w(",&__dso_handle);\n");
    }
    bool uses_atexit, startup;
    struct Temp { uint32_t id; Type* t; };
    Buf  startup_decls;
    List<Temp> startup_temps;
    __device__ void begin_startup() { startup = true; o = &text_start; temps_to = &startup_decls; pending = &startup_temps; }

    // ---- constant initial values in C
    // Writes the initial value for a static variable, if C can have it as a constant
    __device__ __noinline__ bool fixed(Expr* e, Type* t) {
        if (bad()) return false;
        if (e->k == E_AGG) {
            if (e->c) return false;
            if (e->fn) { int64_t* q = make<int64_t>(cells_of(t)); return evaluate(e, q) && cells_c(q, t); }
            wc('{');
            bool any = false;
            if (e->t->k == TY_ARRAY) {
                for (uint32_t i = 0; i < e->n; i++) { if (any) wc(','); if (!fixed(e->list[i], e->t->base)) return false; any = true; }
                if (!any) wc('0');
                wc('}');
                return true;
            }
            Class* c = e->t->cls;
            for (uint32_t i = 0; i < c->nfields && i < e->n; i++) {
                Field* f = c->fields[i];
                if (left_out(f)) continue;
                if (c->is_union && !e->list[i]) continue;
                if (any) wc(',');
                if (by_name(c)) { wc('.'); field_name(f); wc('='); }
                if (!e->list[i]) zero_c(f->t); else if (!fixed(e->list[i], f->t)) return false;
                any = true;
            }
            if (!any) wc('0');
            wc('}');
            return true;
        }
        if (e->k == E_ZERO) { zero_c(e->t); return true; }
        if (e->k == E_STR && e->t->k == TY_ARRAY && !e->vc) { string_c(e); return true; }
        if (t->k == TY_CLASS || t->k == TY_ARRAY) {
            if (cells_of(t) > (1u << 20)) return false;
            int64_t* q = make<int64_t>(cells_of(t));
            return evaluate(e, q) && cells_c(q, t);
        }
        if (is_ref(t) || t->k == TY_PTR) return is_static_address(e) && (address_c(e), true);
        int64_t v;
        if (!constant_try(e, v)) return false;
        cell_c(v, e->t->unq);
        return true;
    }
    __device__ __noinline__ void zero_c(Type* t) {
        if (t->k == TY_CLASS || t->k == TY_ARRAY) {
            wc('{');
            Type* f = t->k == TY_ARRAY ? t->base : nullptr;
            if (t->k == TY_CLASS) for (uint32_t i = 0; i < t->cls->nfields && !f; i++) if (!left_out(t->cls->fields[i])) { f = t->cls->fields[i]->t; if (by_name(t->cls) && !is_ref(f) && !(f->k == TY_ARRAY && f->n == 0)) { wc('.'); field_name(t->cls->fields[i]); wc('='); } }
            if (f && !is_ref(f) && !(f->k == TY_ARRAY && f->n == 0)) zero_c(f); else wc('0');
            wc('}');
        }
        else wc('0');
    }
    __device__ __noinline__ void cell_c(int64_t v, Type* t) {
        if (is_float(t)) { float_c(double_of(v), t); return; }
        int_c(v, t);
    }
    __device__ __noinline__ void int_c(int64_t v, Type* t) {
        if (t->k == TY_ENUM) t = t->en->under;
        switch (t->k) {
            case TY_UINT: case TY_CHAR32: wu((uint32_t)v); wc('u'); return;
            case TY_ULONG: wu((uint64_t)v); w("ul"); return;
            case TY_ULLONG: wu((uint64_t)v); w("ull"); return;
            case TY_LONG: case TY_LLONG: case TY_I128: case TY_U128: {
                const char* s = t->k == TY_LONG ? "l" : "ll";
                if (t->k == TY_I128) w("(__int128)"); else if (t->k == TY_U128) w("(unsigned __int128)");
                if (v == INT64_MIN) { w("(-9223372036854775807"); w(s); w("-1)"); return; }
                if (v < 0) { w("(-"); wu(0 - (uint64_t)v); w(s); wc(')'); } else { wu((uint64_t)v); w(s); }
                return;
            }
            default:
                if (v == INT32_MIN) { w("(-2147483647-1)"); return; }
                if (v < 0) { w("(-"); wu(0 - (uint64_t)v); wc(')'); } else wu((uint64_t)v);
                return;
        }
    }
    __device__ __noinline__ void float_c(double d, Type* t) {   // 0x1.8p+1
        const uint64_t b = (uint64_t)bits_of(d);
        const int e = (int)(b >> 52 & 2047);
        uint64_t m = b & 0xFFFFFFFFFFFFFull;
        if (e == 2047) { w(m ? "(__builtin_nan(\"\"))" : b >> 63 ? "(-__builtin_inf())" : "(__builtin_inf())"); return; }
        w(b >> 63 ? "(-0x" : "0x");
        wc(e ? '1' : '0');
        if (m) { wc('.'); int digits = 13; while (!(m & 15)) { m >>= 4; digits--; } while (digits > 0) { digits--; const int h = (int)(m >> (4 * digits) & 15); wc((char)(h < 10 ? '0' + h : 'a' + h - 10)); } }
        const int x = e ? e - 1023 : b << 1 ? -1022 : 0;
        w(x < 0 ? "p-" : "p+");
        wu((uint64_t)(x < 0 ? -x : x));
        if (t->k == TY_FLOAT) wc('f'); else if (t->k == TY_LDOUBLE) wc('L');
        if (b >> 63) wc(')');
    }
    __device__ __noinline__ bool cells_c(int64_t* q, Type* t) {
        if (is_ref(t) || t->k == TY_PTR || t->k == TY_NULLPTR) { if (*q) return false; wc('0'); return true; }
        if (t->k == TY_ARRAY) {
            const uint64_t each = cells_of(t->base);
            uint64_t n = (uint64_t)(t->n < 0 ? 0 : t->n);
            while (n > 1) { bool z = true; for (uint64_t i = 0; i < each && z; i++) z = q[(n - 1) * each + i] == 0; if (!z) break; n--; }
            wc('{');
            for (uint64_t i = 0; i < n; i++) { if (i) wc(','); if (!cells_c(q + i * each, t->base)) return false; }
            if (!n) wc('0');
            wc('}');
            return true;
        }
        if (t->k == TY_CLASS) {
            Class* c = t->cls;
            if (c->dynamic) return false;
            cells_of(t);
            wc('{');
            bool any = false;
            for (uint32_t i = 0; i < c->nfields; i++) {
                if (left_out(c->fields[i])) continue;
                if (c->is_union && c->nfields > 1) { bool z = true; for (uint64_t k = 0; k < c->cells; k++) z = z && !q[k]; if (!z) return false; }   // which member?
                if (any) wc(',');
                if (by_name(c)) { wc('.'); field_name(c->fields[i]); wc('='); }
                if (!cells_c(q + c->fields[i]->cell, c->fields[i]->t)) return false;
                any = true;
                if (c->is_union) break;
            }
            if (!any) wc('0');
            wc('}');
            return true;
        }
        if (t->k == TY_LDOUBLE || size_of(t) > 8) return false;
        cell_c(*q, t);
        return true;
    }
    // Is this the address of something static, or null, known when the program is linked?
    __device__ __noinline__ bool is_static_address(Expr* e) {
        switch (e->k) {
            case E_NULL: return true;
            case E_BOUND: return is_static_object(e->a);
            case E_ADDR: case E_DECAY: return e->a->k == E_FUNC || is_static_object(e->a);
            case E_CAST: return e->a->t->k == TY_PTR && e->t->k == TY_PTR && is_static_address(e->a);
            case E_BIN: { int64_t v; return e->t->k == TY_PTR && e->a->t->k == TY_PTR && (e->op == P_PLUS || e->op == P_MINUS) && is_static_address(e->a) && constant_try(e->b, v); }
            default: return false;
        }
    }
    __device__ __noinline__ bool is_static_object(Expr* e) {
        switch (e->k) {
            case E_STR: case E_FUNC: return true;
            case E_VAR: return (!e->var->fn || e->var->is_static) && !e->var->is_param && !is_ref(e->var->t) && !e->var->is_tls;
            case E_MEMBER: return is_static_object(e->a) && !is_ref(e->field->t);
            case E_DEREF: return !is_ref(e->a->t) && is_static_address(e->a);
            default: return false;
        }
    }
    __device__ __noinline__ void address_c(Expr* e) {
        switch (e->k) {
            case E_NULL: wc('0'); return;
            case E_BIN: { int64_t v = 0; constant_try(e->b, v); wc('('); address_c(e->a); w(e->op == P_PLUS ? "+" : "-"); int_c(v, basic[TY_LONG]); wc(')'); return; }
            case E_CAST: w("(("); type(e->t); wc(')'); address_c(e->a); wc(')'); return;
            case E_DECAY: object_c(e->a); return;
            default: if (e->a->k == E_STR) { w("("); type(e->t); w(")"); } if (e->a->k != E_STR && e->a->k != E_FUNC) wc('&'); object_c(e->a); return;
        }
    }
    __device__ __noinline__ void object_c(Expr* e) {
        switch (e->k) {
            case E_STR: string_c(e); return;
            case E_FUNC: { Buf* was = o; Name* n = address_name(e->fn); o = was; wn(n); return; }
            case E_VAR: { Buf* was = o; use(e->var); o = was; wn(link_name(e->var)); return; }
            case E_MEMBER: sub_begin(e->field); object_c(e->a); sub_end(e->field); return;
            default: w("(*"); address_c(e->a); wc(')'); return;
        }
    }
    __device__ __noinline__ void string_c(Expr* e) {
        if (e->name) { wc('"'); wn(e->name); wc('"'); return; }
        for (uint32_t k = 0; k < e->n; k++) {
            const Tok& t = toks[e->tok + k];
            uint32_t i = t.off;
            const uint32_t end = t.off + t.len;
            if (k) wc(' ');
            while (src[i] != '"' && src[i] != 'R') wc(src[i++]);
            if (src[i] != 'R') { ws(src + i, end - i); continue; }
            uint32_t j = i + 2;   // R"x( )x"
            while (src[j] != '(') j++;
            const uint32_t d = j - i - 2;
            wc('"');
            for (j++; j < end - d - 2; j++) {
                const char c = src[j];
                if (c == '\n') w("\\n"); else if (c == '"' || c == '\\') { wc('\\'); wc(c); } else if (c == '?') w("\\?"); else wc(c);
            }
            wc('"');
        }
    }

    // ---- places: where an object is being made
    enum { PL_VAR, PL_TEMP, PL_FIELD, PL_ITEM, PL_LOOP, PL_THIS, PL_RESULT, PL_PTR };
    struct Place { Place* up; Field* f; Var* v; uint64_t i; uint8_t k; };
    __device__ __noinline__ void place(Place* q) {
        switch (q->k) {
            case PL_VAR: wn(link_name(q->v)); return;
            case PL_TEMP: w("_t"); wu(q->i); return;
            case PL_FIELD: sub_begin(q->f); place(q->up); sub_end(q->f); return;
            case PL_ITEM: place(q->up); wc('['); wu(q->i); wc(']'); return;
            case PL_LOOP: place(q->up); w("[_i"); wu(q->i); wc(']'); return;
            case PL_THIS: w("(*"); wn(link_name(this_var(q->v->fn))); wc(')'); return;
            case PL_PTR: w("(*_t"); wu(q->i); wc(')'); return;
            default: w("(*_r)"); return;
        }
    }
    List<Temp>* pending;        // objects of this expression that need their destructor
    Buf*     temps_to;          // where the temporary variables are declared
    __device__ __noinline__ uint32_t new_temp(Type* t) {
        need_type(t, true);
        const uint32_t id = ++next_id;
        Buf* was = o;
        o = temps_to;
        declare_c(is_ref(t) ? t : t->unq, nullptr, nullptr, id);
        w(";");
        o = was;
        return id;
    }
    // C code that makes the value e in a new temporary object, behind it a comma
    __device__ __noinline__ uint32_t to_temp(Expr* e) {
        const uint32_t id = new_temp(e->t);
        Place at{};
        at.k = PL_TEMP; at.i = id;
        put(&at, e);
        wc(',');
        if (!is_ref(e->t) && !trivial_dtor(e->t)) {
            Buf* was = o;
            o = temps_to;
            w("_Bool _d"); wu(id); w("=0;");
            o = was;
            w("_d"); wu(id); w("=1,");
            Temp q{};
            q.id = id; q.t = e->t;
            push(*pending, q);
            if (eh_on && open_region >= 0) { Node* n = part(N_TEMP); n->id2 = id; n->t = e->t; }
        }
        return id;
    }
    __device__ __noinline__ void finish_temps(List<Temp>& l, uint32_t from = 0) {
        while (l.n > from) {
            const Temp q = l.p[--l.n];
            finish_temp(q.id, q.t);
        }
    }
    __device__ __noinline__ void finish_temp(uint32_t id, Type* t) {
        w("if(_d"); wu(id); w("){_d"); wu(id); w("=0;");
        Type* e = t;
        while (e->k == TY_ARRAY) e = e->base;
        Func* d = dtor_of(e->cls);
        use(d);
        if (t->k == TY_ARRAY) { w("for(unsigned long _n="); wu(objects_in(t)); w(";_n--;)"); }
        wn(link_name(d));
        if (t->k == TY_ARRAY) { w("(("); type(ptr(e)); w(")_t"); wu(id); w("+_n"); } else { w("(&_t"); wu(id); }
        w(");}\n");
    }
    // Can `e` stand in the braces of a declaration?
    __device__ __noinline__ bool simple(Expr* e) {
        if (e->k == E_AGG) {
            if (e->c || e->fn) return false;
            if (e->t->k == TY_CLASS) { Class* c = e->t->cls; for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->t->k == TY_ARRAY && c->fields[i]->t->n == 0) return false; }
            if (e->n > 4096) return false;
            for (uint32_t i = 0; i < e->n; i++) if (e->list[i] && !simple(e->list[i])) return false;
            return true;
        }
        if (e->k == E_STR || e->k == E_ZERO) return true;
        return is_scalar(e->t);
    }
    __device__ __noinline__ void braces(Expr* e) {
        if (e->k == E_ZERO) { zero_c(e->t); return; }
        if (e->k == E_STR && !e->vc) { string_c(e); return; }
        if (e->k != E_AGG) { val(e); return; }
        wc('{');
        bool any = false;
        if (e->t->k == TY_ARRAY) for (uint32_t i = 0; i < e->n; i++) { if (any) wc(','); braces(e->list[i]); any = true; }
        else {
            Class* c = e->t->cls;
            for (uint32_t i = 0; i < c->nfields && i < e->n; i++) {
                Field* f = c->fields[i];
                if (left_out(f) || (c->is_union && !e->list[i])) continue;
                if (any) wc(',');
                if (by_name(c)) { wc('.'); field_name(f); wc('='); }
                if (e->list[i]) braces(e->list[i]); else zero_c(f->t);
                any = true;
            }
        }
        if (!any) wc('0');
        wc('}');
    }
    __device__ __noinline__ void clear(Place* at) { w("__builtin_memset(&"); place(at); w(",0,sizeof("); place(at); w("))"); }
    // An expression in C that makes the value of e at a place
    __device__ __noinline__ void put(Place* at, Expr* e) {
        Type* t = e->t;
        if (bad()) return;
        if (e->k == E_THROW) { throw_c(e); return; }
        // An empty object may have the address of another one: nothing is written
        if (t->k == TY_CLASS && t->cls->empty && !(e->k == E_CTOR || e->k == E_COMMA || e->k == E_COND || (e->k == E_CALL && by_pointer(t)) || (e->k == E_AGG && !simple(e)))) {
            need_type(t, true);
            wc('('); if (e->k == E_AGG || e->k == E_ZERO) wc('0'); else if (e->k == E_COPY) { lval(e->a); w(",0"); } else effect(e); wc(')');
            return;
        }
        switch (e->k) {
            case E_CTOR: {
                use(e->fn);
                if (e->post) { wc('('); clear(at); wc(','); }
                before_call(e);
                wn(link_name(e->fn)); w("(&"); place(at);
                rest_of_args(e, true);
                if (e->post) wc(')');
                return;
            }
            case E_CALL: if (by_pointer(t)) { call_c(e, at); return; } break;
            case E_ZERO: if (t->k == TY_CLASS || t->k == TY_ARRAY) { clear(at); return; } break;
            case E_COMMA: if (t->k == TY_CLASS && !e->vc) { wc('('); effect(e->a); wc(','); put(at, e->b); wc(')'); return; } break;
            case E_COND: if (t->k == TY_CLASS && !e->vc) { wc('('); val(e->a); w("?("); put(at, e->b); w(",0):("); put(at, e->c); w(",0))"); return; } break;
            case E_STR:
                if (t->k == TY_ARRAY && !e->vc) {
                    w("(");
                    clear(at);
                    w(",__builtin_memcpy(&"); place(at); wc(','); string_c(e); wc(',');
                    Expr* q = e;
                    uint64_t n = 1;
                    if (q->name) n += q->name->len;
                    else for (uint32_t k = 0; k < q->n; k++) { uint32_t i = toks[q->tok + k].off; const uint32_t end = i + toks[q->tok + k].len - 1; bool narrow = true; if (src[i] == 'L' || src[i] == 'U') { narrow = false; i++; } else if (src[i] == 'u') { i++; if (src[i] == '8') i++; else narrow = false; } n += string_part(i, end, narrow, nullptr); }
                    if (n > (uint64_t)t->n) n = (uint64_t)t->n;
                    wu(n * size_of(t->base)); w("))");
                    return;
                }
                break;
            case E_COPY: if (t->k == TY_ARRAY) { w("__builtin_memcpy(&"); place(at); w(",&"); lval(e->a); w(",sizeof("); place(at); w("))"); return; } break;
            case E_AGG: {
                if (simple(e) && t->k == TY_CLASS && !t->cls->is_union) { need_type(t, true); place(at); w("=("); type(t); wc(')'); braces(e); return; }
                if (e->fn) { need_type(t, true); w("({"); type(e->fn->this_var->t); wc(' '); wn(link_name(e->fn->this_var)); w("=&"); place(at); wc(';'); }
                wc('(');
                bool any = false, rest = false;
                List<Node*> ready{};
                uint32_t last = 0;   // up to this one there are parts to clean up
                if (eh_on && open_region >= 0 && !trivial_parts(e)) for (uint32_t i = 0; i < e->n; i++) if (e->list[i] && throws(e->list[i])) last = i;
                if (t->k == TY_CLASS) {
                    Class* c = t->cls;
                    for (uint32_t i = 0; i < c->nfields; i++) rest = rest || !(i < e->n && e->list[i]);
                    if ((rest || !c->nfields) && !c->empty) { clear(at); any = true; }
                    for (uint32_t i = 0; i < c->nfields && i < e->n; i++) {
                        if (!e->list[i]) continue;
                        if (any) wc(',');
                        Place q{};
                        q.k = PL_FIELD; q.up = at; q.f = c->fields[i];
                        put(&q, e->list[i]);
                        if (i < last && cleans(c->fields[i]->t)) push(ready, part_done(&q, c->fields[i]->t));
                        any = true;
                    }
                } else {
                    if ((uint64_t)t->n > e->n && !e->c && !uninit_ok(e)) { clear(at); any = true; }
                    const bool more = e->c && (uint64_t)t->n > e->n && throws(e->c);
                    Node* have = nullptr;
                    for (uint32_t i = 0; i < e->n; i++) {
                        if (any) wc(',');
                        Place q{};
                        q.k = PL_ITEM; q.up = at; q.i = i;
                        put(&q, e->list[i]);
                        if ((i < last || more) && cleans(t->base)) {
                            if (!have) push(ready, have = part_done(&q, t->base));
                            else { w(",_n"); wu(have->mark); w("+="); wu(objects_in(t->base)); }
                        }
                        any = true;
                    }
                    const bool many = more && cleans(t->base);
                    if (many && !have) {
                        have = parts_of(t);
                        push(ready, have);
                        if (any) wc(',');
                        w("_t"); wu(have->id2); w("=("); type(ptr(have->t)); w(")&"); place(at);
                        any = true;
                    }
                    if (e->c && (uint64_t)t->n > e->n) {
                        if (any) wc(',');
                        const uint32_t id = ++next_id;
                        w("({for(unsigned long _i"); wu(id); wc('='); wu(e->n); w(";_i"); wu(id); wc('<'); wu((uint64_t)t->n); w(";_i"); wu(id); w("++){");
                        Place q{};
                        q.k = PL_LOOP; q.up = at; q.i = id;
                        put(&q, e->c);
                        if (many) { w(";_n"); wu(have->mark); w("+="); wu(objects_in(t->base)); }
                        w(";}0;})");
                        any = true;
                    }
                }
                if (!any) wc('0');
                for (uint32_t i = 0; i < ready.n; i++) parts_over(ready.p[i]);
                wc(')');
                if (e->fn) w(";0;})");
                return;
            }
            default: break;
        }
        place(at); wc('=');
        val(e);
    }
    __device__ static bool uninit_ok(Expr* e) { (void)e; return false; }
    __device__ __noinline__ bool trivial_parts(Expr* e) {
        if (e->t->k == TY_ARRAY) return trivial_dtor(e->t);
        for (uint32_t i = 0; i < e->t->cls->nfields; i++) if (!trivial_dtor(e->t->cls->fields[i]->t)) return false;
        return true;
    }

    // ---- expressions
    __device__ __noinline__ void rest_of_args(Expr* e, bool any) {   // , a, b)
        for (uint32_t i = 0; i < e->n; i++) if (!no_argument(e->list[i]->t)) { if (any) wc(','); argument(e->list[i]); any = true; }
        wc(')');
        if (e->flag) wc(')');
    }
    // In front of a call: what makes the empty arguments, which are not passed
    __device__ __noinline__ void before_call(Expr* e) {
        e->flag = false;
        for (uint32_t i = 0; i < e->n; i++) if (no_argument(e->list[i]->t) && (e->list[i]->k == E_CTOR || e->list[i]->k == E_CALL || e->list[i]->k == E_COMMA || e->list[i]->k == E_COND || (e->list[i]->k == E_AGG && !simple(e->list[i])) || (e->list[i]->k == E_COPY && has_effects(e->list[i]->a)))) {
            if (!e->flag) wc('(');
            e->flag = true;
            effect(e->list[i]); wc(',');
        }
    }
    __device__ __noinline__ void argument(Expr* e) {
        if (by_pointer(e->t)) { wc('('); const uint32_t id = to_temp(e); w("&_t"); wu(id); wc(')'); return; }
        val(e);
    }
    __device__ __noinline__ void call_c(Expr* e, Place* at) {
        const bool mem_ret = by_pointer(e->t);
        before_call(e);
        if (e->fn && e->arrow && !exact(e->a, e->fn)) {   // through the table
            if (not_in_kernel(e->tok, "a virtual call")) return;
            need_class(e->fn->cls, true);
            const uint32_t id = new_temp(ptr(e->fn->cls->t));
            w("(_t"); wu(id); wc('='); val(e->a); w(",(("); method_pointer(e->fn); w(")(*(const void***)_t"); wu(id); w(")["); wu(e->fn->vslot); w("])(");
            if (mem_ret) { wc('&'); place(at); wc(','); }
            w("_t"); wu(id);
            rest_of_args(e, true);
            wc(')');
            return;
        }
        if (e->fn) { use(e->fn); if (e->t->k == TY_CLASS) need_type(e->t, true); wn(link_name(e->fn)); } else { need_type(e->t, true); val(e->b); }
        wc('(');
        bool any = false;
        if (mem_ret) { wc('&'); place(at); any = true; }
        if (e->a) { if (any) wc(','); val(e->a); any = true; }
        rest_of_args(e, any);
    }
    __device__ __noinline__ void effect(Expr* e) {   // for what it does, not its value
        if (e->t->k == TY_CLASS && !e->vc && (by_pointer(e->t) || e->k == E_AGG)) { wc('('); to_temp(e); w("0)"); return; }
        if (e->k == E_OVERLOADS) return;
        if (e->vc == 1 && !has_effects(e) && !(e->t->cv & CV_VOLATILE)) { w("(void)0"); return; }
        val(e);
    }
    __device__ __noinline__ void val(Expr* e) {
        Deeper deeper(this);
        if (bad()) return;
        switch (e->k) {
            case E_INT: int_c(e->v, e->t); return;
            case E_FLOAT: { const Tok& t = toks[e->tok]; for (uint32_t i = 0; i < t.len; i++) if (src[t.off + i] != '\'') wc(src[t.off + i]); return; }
            case E_NULL: w("(("); type(e->t); w(")0)"); return;
            case E_ZERO:
                if (e->t->k == TY_CLASS) { need_type(e->t, true); w("(("); type(e->t); wc(')'); zero_c(e->t); wc(')'); }
                else { w("(("); type(e->t); w(")0)"); }
                return;
            case E_FUNC: wn(address_name(e->fn)); return;
            case E_VAR: { if (is_ref(e->t) && is_ref(e->var->t)) { name_c(e->var); return; } if (e->var->is_param && by_pointer(e->var->t)) { lval(e); return; } name_c(e->var); return; }
            case E_ADDR: case E_BOUND: addr(e->a); return;
            case E_DECAY:
                if (e->a->k == E_STR) string_c(e->a);
                else lval(e->a);
                return;
            case E_COPY: lval(e->a); return;
            case E_UN: wc('('); wc(e->op == P_NOT ? '!' : e->op == P_MINUS ? '-' : '~'); val(e->a); wc(')'); return;
            case E_BIN: stepped(e->a->t); stepped(e->b->t); wc('('); val(e->a); w(op_text(e->op)); val(e->b); wc(')'); return;
            case E_CAST:
                if (is_void(e->t)) { w("((void)("); effect(e->a); w("))"); return; }
                w("(("); type(e->t); wc(')'); val(e->a); wc(')');
                return;
            case E_COND: wc('('); val(e->a); wc('?'); if (is_void(e->t)) { effect(e->b); wc(':'); effect(e->c); } else { if (e->b->k == E_THROW) throw_as(e->b, e->t, false); else val(e->b); wc(':'); if (e->c->k == E_THROW) throw_as(e->c, e->t, false); else val(e->c); } wc(')'); return;
            case E_THROW: throw_c(e); return;
            case E_COMMA: wc('('); effect(e->a); wc(','); if (is_void(e->t)) effect(e->b); else val(e->b); wc(')'); return;
            case E_ASSIGN: if (partial(e)) { w("(*"); addr(e); wc(')'); return; }
                if (e->op != P_ASSIGN) stepped(e->a->t); wc('('); lval(e->a); w(op_text(e->op)); val(e->b); wc(')'); return;
            case E_INCDEC: stepped(e->a->t); wc('('); if (!e->post) w(e->op == P_INC ? "++" : "--"); lval(e->a); if (e->post) w(e->op == P_INC ? "++" : "--"); wc(')'); return;
            case E_CALL:
                if (by_pointer(e->t)) break;
                call_c(e, nullptr);
                return;
            case E_AGG:
                if (e->t->k == TY_CLASS && simple(e) && !e->t->cls->is_union) { need_type(e->t, true); w("(("); type(e->t); wc(')'); braces(e); wc(')'); return; }
                break;
            case E_STMTS: statements_c(e); return;
            case E_BUILTIN: builtin_c(e); return;
            case E_NEW: new_c(e); return;
            case E_SHIFT: shift_c(e); return;
            case E_DYNAMIC: dynamic_c(e); return;
            case E_TYPEID: lval(e); return;
            case E_DELETE: delete_c(e); return;
            case E_MEMBER: case E_DEREF: case E_TEMP: lval(e); return;
            case E_STR: string_c(e); return;
            default: break;
        }
        if (e->t->k == TY_CLASS || e->t->k == TY_ARRAY) { wc('('); const uint32_t id = to_temp(e); w("_t"); wu(id); wc(')'); return; }
        fail(e->tok, "gpucc cannot write this expression");
    }
    __device__ __noinline__ static const char* op_text(uint8_t op) {
        switch (op) {
            case P_PLUS: return "+"; case P_MINUS: return "-"; case P_STAR: return "*"; case P_SLASH: return "/"; case P_PCT: return "%"; case P_XOR: return "^"; case P_AND: return "&"; case P_OR: return "|";
            case P_SHL: return "<<"; case P_SHR: return ">>"; case P_LT: return "<"; case P_GT: return ">"; case P_LE: return "<="; case P_GE: return ">="; case P_EQ: return "=="; case P_NE: return "!=";
            case P_LAND: return "&&"; case P_LOR: return "||"; case P_ASSIGN: return "="; case P_PLUSEQ: return "+="; case P_MINUSEQ: return "-="; case P_STAREQ: return "*="; case P_SLASHEQ: return "/=";
            case P_PCTEQ: return "%="; case P_XOREQ: return "^="; case P_ANDEQ: return "&="; case P_OREQ: return "|="; case P_SHLEQ: return "<<="; case P_SHREQ: return ">>="; default: return "?";
        }
    }
    __device__ __noinline__ void name_c(Var* v) { Buf* was = o; use(v); o = was; wn(link_name(v)); }
    __device__ void stepped(Type* t) { if (t->k == TY_PTR && t->base->k == TY_CLASS && t->base->cls->complete) need_type(t->base, true); }   // a pointer in a calculation
    // The object of a glvalue
    __device__ __noinline__ void lval(Expr* e) {
        if (bad()) return;
        switch (e->k) {
            case E_VAR: if (e->var->is_param && by_pointer(e->var->t)) { w("(*"); wn(link_name(e->var)); wc(')'); } else name_c(e->var); return;
            case E_FUNC: wn(address_name(e->fn)); return;
            case E_STR: string_c(e); return;
            case E_DEREF: {
                Expr* a = e->a;
                need_type(e->t, e->t->k == TY_CLASS || e->t->k == TY_ARRAY);
                if (a->k == E_ADDR || a->k == E_BOUND) { lval(a->a); return; }
                if (a->k == E_BIN && a->op == P_PLUS && a->a->t->k == TY_PTR) { if (a->a->k == E_DECAY) lval(a->a->a); else val(a->a); wc('['); val(a->b); wc(']'); return; }
                w("(*"); val(a); wc(')');
                return;
            }
            case E_MEMBER: {
                need_type(e->a->t, true);
                Expr* a = e->a;
                if (a->k == E_DEREF && a->a->k == E_VAR && !tucked(e->field)) { val(a->a); w("->"); field_name(e->field); return; }
                sub_begin(e->field); lval(a); sub_end(e->field);
                return;
            }
            default: w("(*"); addr(e); wc(')'); return;
        }
    }
    // An assignment to an object that may be a part of another one, which has something in the padding
    __device__ static bool partial(Expr* e) { return e->op == P_ASSIGN && e->vc && e->a->t->k == TY_CLASS && e->a->k != E_VAR && (e->a->t->cls->empty || e->a->t->cls->used < e->a->t->cls->size); }
    // Its address
    __device__ __noinline__ void addr(Expr* e) {
        Deeper deeper(this);
        if (bad()) return;
        switch (e->k) {
            case E_VAR: if (e->var->is_param && by_pointer(e->var->t)) { wn(link_name(e->var)); return; } wc('&'); name_c(e->var); return;
            case E_FUNC: wn(address_name(e->fn)); return;
            case E_STR: w("(("); type(ptr(e->t)); wc(')'); string_c(e); wc(')'); return;
            case E_DEREF: val(e->a); return;
            case E_TYPEID: typeid_c(e); return;
            case E_MEMBER: w("(&"); lval(e); wc(')'); return;
            case E_TEMP: { wc('('); const uint32_t id = to_temp(e->a); w("&_t"); wu(id); wc(')'); return; }
            case E_COND: if (!e->vc) break; wc('('); val(e->a); wc('?'); if (e->b->k == E_THROW) throw_as(e->b, e->t, true); else addr(e->b); wc(':'); if (e->c->k == E_THROW) throw_as(e->c, e->t, true); else addr(e->c); wc(')'); return;
            case E_COMMA: if (!e->vc) break; wc('('); effect(e->a); wc(','); addr(e->b); wc(')'); return;
            case E_ASSIGN: case E_INCDEC: {
                if (!e->vc) break;
                const uint32_t id = new_temp(ptr(e->a->t));
                if (e->k == E_ASSIGN && partial(e)) {
                    w("(_t"); wu(id); wc('='); addr(e->a); wc(',');
                    if (e->b->vc) {   // from where it is; a temporary would be destroyed later
                        const uint32_t at = new_temp(ptr(e->a->t));
                        w("_t"); wu(at); w("=(void*)"); addr(e->b); wc(',');
                        if (!e->a->t->cls->empty) { w("__builtin_memmove(_t"); wu(id); w(",_t"); wu(at); wc(','); wu(e->a->t->cls->used); w("),"); }
                        w("_t"); wu(id); wc(')');
                        return;
                    }
                    const uint32_t from = to_temp(e->b);
                    if (!e->a->t->cls->empty) { w("__builtin_memcpy(_t"); wu(id); w(",&_t"); wu(from); wc(','); wu(e->a->t->cls->used); w("),"); }
                    w("_t"); wu(id); wc(')');
                    return;
                }
                w("(_t"); wu(id); wc('='); addr(e->a); wc(',');
                if (e->k == E_INCDEC) w(e->op == P_INC ? "++" : "--");
                w("*_t"); wu(id);
                if (e->k == E_ASSIGN) { w(op_text(e->op)); val(e->b); }
                w(",_t"); wu(id); wc(')');
                return;
            }
            default: break;
        }
        wc('('); const uint32_t id = to_temp(e); w("&_t"); wu(id); wc(')');
    }
    __device__ __noinline__ void statements_c(Expr* e) {
        w("({");
        const uint32_t base = live.n;
        Node* const node_was = at_node;
        const int32_t region = open_region;
        const uint32_t parts_were = parts.n;
        const uint32_t from_was = open_from;
        if (region >= 0) at_node = with_parts(open_from);
        last_region = -1;
        List<Temp>* const outer = pending;
        List<Temp> mine{};
        pending = &mine;
        for (Stmt* s = e->body->a; s; s = s->next) {
            if (!s->next && s->k == ST_EXPR && s->tok2 && !is_void(e->t)) {
                const uint32_t id = new_temp(e->t);
                Place at{};
                at.k = PL_TEMP; at.i = id;
                const Open q = open(throws(s->e));
                put(&at, s->e); wc(';');
                finish_temps(mine);
                close(q);
                leave_scope(base);
                mark(region);
                w("_t"); wu(id); wc(';');
            } else stmt(s);
        }
        if (is_void(e->t)) { leave_scope(base); mark(region); }
        live.n = base;
        at_node = node_was; parts.n = parts_were; open_from = from_was; last_region = -1;
        pending = outer;
        w("})");
    }
    __device__ __noinline__ void builtin_c(Expr* e) {
        Name* n = e->name;
        if (is_word_(n, "__builtin_alloca")) alloca_at = e->tok;
        if (is_word_(n, "__builtin_is_constant_evaluated")) { wc('0'); return; }
        if (is_word_(n, "__builtin_gpucc_device")) { wc(device ? '1' : '0'); return; }
        wn(n); wc('(');
        if (is_word_(n, "__builtin_va_arg")) { lval(e->a); wc(','); need_type(e->t2, true); type(e->t2); wc(')'); return; }
        const bool va = n->len > 12 && differ(n->s, "__builtin_va", 12) == 0;
        for (uint32_t i = 0; i < e->n; i++) { if (i) wc(','); if (va) lval(e->list[i]); else val(e->list[i]); }
        wc(')');
    }
    __device__ __noinline__ void new_c(Expr* e) {
        if (not_in_kernel(e->tok, "`new`")) return;
        need_type(e->t2, true);
        const uint32_t id = new_temp(e->t);
        w("({");
        uint32_t count = 0;
        const uint64_t cookie = e->flag ? (align_of(e->t2) > 8 ? align_of(e->t2) : 8) : 0;
        if (e->a) { count = new_temp(basic[TY_ULONG]); w("_t"); wu(count); wc('='); val(e->a); wc(';');
            int64_t known;
            const uint64_t most = (0x7ffffffffffffffful - cookie) / (uint64_t)(e->v ? e->v : 1);
            if (!constant_try(e->a, known) || (uint64_t)known > most) { runtime("__cxa_throw_bad_array_new_length", "__attribute__((noreturn)) void ", "(void)"); w("if(_t"); wu(count); wc('>'); wu(most); w("ul)__cxa_throw_bad_array_new_length();"); }
        }
        w("_t"); wu(id); w("=(void*)"); use(e->fn); wn(link_name(e->fn)); wc('(');
        wu((uint64_t)e->v);
        if (e->a) { w("*_t"); wu(count); if (cookie) { wc('+'); wu(cookie); } }
        const bool may = e->b && e->fn2 && eh_on && open_region >= 0 && throws(e->b);
        const bool again = may && e->n > 1 && e->fn2->t->nargs == e->n;   // the matching `delete` gets the same arguments
        if (again) e->ids = make<uint32_t>(e->n);
        for (uint32_t i = 1; i < e->n; i++) {
            wc(',');
            if (!again) { argument(e->list[i]); continue; }
            if (!is_scalar(e->list[i]->t) && !is_ref(e->list[i]->t)) { fail(e->tok, "gpucc does not know this kind of 'new' with a constructor that may throw"); return; }
            e->ids[i] = new_temp(e->list[i]->t);
            w("(_t"); wu(e->ids[i]); wc('='); argument(e->list[i]); wc(')');
        }
        w(");");
        const bool maybe = nothrow(e->fn) && !(e->n == 2 && e->fn->t->args[1] == ptr(basic[TY_VOID]));   // null if there is no memory
        if (maybe) { w("if(_t"); wu(id); w("){"); }
        if (cookie) { w("_t"); wu(id); w("=(void*)((char*)_t"); wu(id); wc('+'); wu(cookie); w(");((unsigned long*)_t"); wu(id); w(")[-1]=_t"); wu(count); if (e->t2->k == TY_ARRAY) { wc('*'); wu(objects_in(e->t2)); } wc(';'); }
        if (e->b) {
            Place q{}, item{};
            q.k = PL_PTR; q.i = id;
            uint32_t f = 0;
            if (may) {
                f = flag();
                Node* n = part(N_FREE);
                n->mark = f; n->id2 = id; n->e = e; n->t = t_class(e->t2)->t;
                w("_n"); wu(f); w("=1;");
            }
            Node* have = nullptr;
            if (e->a && may && cleans(e->t2)) { have = parts_of(e->t2); w("_t"); wu(have->id2); w("=(void*)_t"); wu(id); wc(';'); }
            if (e->a) {
                const uint32_t i = new_temp(e->t);
                w("for(_t"); wu(i); w("=_t"); wu(id); w(";_t"); wu(i); w("!=_t"); wu(id); w("+_t"); wu(count); w(";_t"); wu(i); w("++)");
                item.k = PL_PTR; item.i = i;
                if (have) wc('{');
                put(&item, e->b);
                if (have) { w(";_n"); wu(have->mark); w("+="); wu(objects_in(e->t2)); w(";}"); }
            } else put(&q, e->b);
            wc(';');
            if (have) { w("_n"); wu(have->mark); w("=0;"); }
            if (may) { w("_n"); wu(f); w("=0;"); }
        }
        if (maybe) wc('}');
        w("_t"); wu(id); w(";})");
    }
    // A pointer to a base or a derived class, or null
    __device__ __noinline__ void shift_c(Expr* e) {
        const uint32_t id = new_temp(ptr(basic[TY_VOID]));
        w("(_t"); wu(id); w("=(void*)"); val(e->a); w(",("); type(e->t); w(")(_t"); wu(id); w("?(void*)((char*)_t"); wu(id);
        if (e->v < 0) { wc('-'); wu((uint64_t)-e->v); } else { wc('+'); wu((uint64_t)e->v); }
        w("):0))");
    }
    __device__ __noinline__ void delete_c(Expr* e) {
        if (not_in_kernel(e->tok, "`delete`")) return;
        const uint32_t id = new_temp(e->a->t);
        w("({_t"); wu(id); wc('='); val(e->a); w(";if(_t"); wu(id); w("){");
        if (e->flag && !e->post && e->t2->cls->dtor && e->t2->cls->dtor->is_virtual && !e->t2->cls->is_final) {
            w("((void(*)(void*))(*(const void***)_t"); wu(id); w(")["); wu(e->t2->cls->dtor->vslot + 1); w("])((void*)_t"); wu(id); w(");}(void)0;})");
            return;
        }
        if (e->flag) {
            Type* one = e->t2;
            while (one->k == TY_ARRAY) one = one->base;
            Func* d = dtor_of(one->cls);
            use(d);
            if (e->post) {
                const uint64_t cookie = align_of(e->t2) > 8 ? align_of(e->t2) : 8;
                w("for(unsigned long _n=((unsigned long*)_t"); wu(id); w(")[-1];_n--;)"); wn(link_name(d)); w("(("); type(ptr(one)); w(")_t"); wu(id); w("+_n);");
                use(e->fn); wn(link_name(e->fn)); w("((char*)_t"); wu(id); wc('-'); wu(cookie);
                if (e->fn->t->nargs > 1) { wc(','); wu(cookie); w("+((unsigned long*)_t"); wu(id); w(")[-1]*"); wu(size_of(one)); }
                w(");");
                w("}(void)0;})");
                return;
            }
            wn(link_name(d)); w("(_t"); wu(id); w(");");
        }
        use(e->fn); wn(link_name(e->fn)); w("((void*)_t"); wu(id); if (e->fn->t->nargs > 1) { wc(','); wu(size_of(e->t2)); } w(");}(void)0;})");
    }

    // ---- statements
    // Variables with destructors, from the outside to the inside; without a variable: the end of a `catch`
    struct Node;                // see gpu_cxx_throw.cuh
    struct Live { Var* v; Node* up; bool may; };   // what is left without it; its end may throw
    List<Live> live;
    __device__ __noinline__ void alive(Var* v) {
        Live l{};
        l.v = v; l.up = at_node; l.may = eh_on && !nothrow_dtor(v->t);
        push(live, l);
        if (eh_on) { Node* n = node(N_VAR); n->v = v; enter(n); }
    }
    struct Loop { uint32_t base; bool sw; Node* in; };
    List<Loop> loops;
    Func*    writing;
    __device__ __noinline__ void leave_scope(uint32_t base) {   // the destructors, without forgetting the variables
        Node* const was = at_node;
        for (uint32_t i = live.n; i > base; i--) leave(live.p[i - 1]);
        at_node = was;
    }
    __device__ __noinline__ void leave(Live l) {
        at_node = l.up;
        const Open q = open(l.may);
        if (l.v) destroy_c(l.v); else w("__cxa_end_catch();\n");
        close(q);
    }
    __device__ __noinline__ void destroy_c(Var* v) {
        Type* e = v->t;
        uint64_t n = 1;
        while (e->k == TY_ARRAY) { n *= (uint64_t)e->n; e = e->base; }
        Func* d = dtor_of(e->cls);
        use(d);
        if (v->t->k != TY_ARRAY) { wn(link_name(d)); w("(&"); wn(link_name(v)); w(");\n"); return; }
        w("for(unsigned long _n="); wu(n); w(";_n--;)"); wn(link_name(d)); w("(("); type(ptr(e)); wc(')'); wn(link_name(v)); w("+_n);\n");
    }
    // e as a condition or another value; its temporary objects end with it
    __device__ __noinline__ void whole_value(Expr* e) {
        if (!eh_on || !throws(e)) { whole_value_c(e); return; }
        wc('(');
        const Open q = open(true, 2);
        whole_value_c(e);
        close(q);
        regions.p[q.region].drop = false;
        last_region = -1;
        wc(')');
    }
    __device__ __noinline__ void whole_value_c(Expr* e) {
        const uint64_t from = o->n;
        const uint32_t n = pending->n;
        val(e);
        if (pending->n == n) return;
        const uint32_t id = new_temp(e->t);
        const uint64_t len = o->n - from;
        char* copy = make<char>(len + 1);
        memcpy(copy, o->p + from, len);
        o->n = from;
        w("({_t"); wu(id); wc('='); ws(copy, (uint32_t)len); wc(';');
        finish_temps(*pending, n);
        w("_t"); wu(id); w(";})");
    }
    __device__ __noinline__ void block_c(Stmt* s) {   // s: a block
        w("{\n");
        const uint32_t base = live.n;
        Node* const was = at_node;
        bool goes_on = true;
        for (Stmt* q = s->a; q; q = q->next) { stmt(q); goes_on = !(q->k == ST_RETURN || q->k == ST_BREAK || q->k == ST_CONTINUE || q->k == ST_GOTO); }
        if (goes_on) leave_scope(base);
        live.n = base; at_node = was;
        w("}\n");
    }
    __device__ __noinline__ void var_c(Var* v) {
        if (v->ext) var_c(v->ext);
        if (v->is_static) { static_local(v); return; }
        need_type(v->t, true);
        const bool dtor = !is_ref(v->t) && !trivial_dtor(v->t);
        const Open region = open(v->e && eh_on && throws(v->e));
        if (v == in_result) {
            if (v->e) { Place at{}; at.k = PL_RESULT; put(&at, v->e); w(";\n"); finish_temps(*pending); }
            close(region);
            if (dtor) alive(v);
            return;
        }
        if (eh_on && dtor) {   // the landing pads have to see it
            Buf* was = o;
            o = temps_to;
            if (v->at.align) { w("__attribute__((aligned("); wu(v->at.align); w("))) "); }
            declare_c(v->t, link_name(v), nullptr, 0); w(";\n");
            o = was;
            if (v->e) { Place at{}; at.k = PL_VAR; at.v = v; put(&at, v->e); w(";\n"); finish_temps(*pending); }
            close(region);
            alive(v);
            return;
        }
        if (v->at.align) { w("__attribute__((aligned("); wu(v->at.align); w("))) "); }
        declare_c(is_ref(v->t) ? v->t : v->t, link_name(v), nullptr, 0);
        Expr* e = v->e;
        if (e && e->t->k == TY_ARRAY && e->k == E_AGG && e->n == 0 && !e->c) { w("={0};\n"); }
        else if (e && (simple(e) || (is_scalar(v->t)))) { wc('='); if (e->k == E_AGG || e->k == E_ZERO || (e->k == E_STR && !e->vc)) braces(e); else val(e); w(";\n"); finish_temps(*pending); }
        else if (e && !by_pointer(v->t) && v->t->k == TY_CLASS && (e->k == E_COPY || e->k == E_CALL)) { wc('='); val(e); w(";\n"); finish_temps(*pending); }
        else if (e) { w(";\n"); Place at{}; at.k = PL_VAR; at.v = v; put(&at, e); w(";\n"); finish_temps(*pending); }
        else w(";\n");
        close(region);
        if (dtor) alive(v);
    }
    __device__ __noinline__ void static_local(Var* v) {
        Func* f = v->fn;
        if (f && !device) { Var** l = make<Var*>(f->nstatics + 1); for (uint32_t i = 0; i < f->nstatics; i++) l[i] = f->statics[i]; l[f->nstatics++] = v; f->statics = l; }
        if (v->ext) v->ext->fn = v->fn;
        v->emitted = 1; v->era = era;
        Buf* was = o;
        define(v);
        o = was;
        if (!v->dynamic_init) return;
        // the first time the function gets here
        Buf* b = o;
        o = &text_vars;
        const bool shared = f && f->is_inline;
        w(shared ? "__attribute__((weak)) " : "static "); w("long "); wn(link_name(v)); w("_guard;\n");
        o = &text_protos;
        w(shared ? "extern __attribute__((weak)) " : "static "); w("long "); wn(link_name(v)); w("_guard;\n");
        o = b;
        uses_guard = true;
        w("if(!*(char*)&"); wn(link_name(v)); w("_guard&&__cxa_guard_acquire(&"); wn(link_name(v)); w("_guard)){");
        Place at{};
        at.k = PL_VAR; at.v = v;
        last_region = -1;
        if (v->e) {
            Node* const was = at_node;
            const bool may = eh_on && throws(v->e);
            if (may) { runtime("__cxa_guard_abort", "void ", "(long*)"); Node* n = node(N_GUARD); n->v = v; enter(n); }
            const Open q = open(may);
            put(&at, v->e); w(";\n"); finish_temps(*pending);
            close(q);
            at_node = was;
        }
        if (!trivial_dtor(v->t)) register_dtor(v);
        w("__cxa_guard_release(&"); wn(link_name(v)); w("_guard);}\n");
        last_region = -1;
    }
    bool uses_guard;
    __device__ __noinline__ void stmt(Stmt* s) {
        Deeper deeper(this);
        if (bad()) return;
        switch (s->k) {
            case ST_EXPR: { const Open q = open(eh_on && throws(s->e)); effect(s->e); w(";\n"); finish_temps(*pending); close(q); if (s->e->k == E_THROW) last_region = -1; return; }
            case ST_TRY: try_c(s); return;
            case ST_VAR: var_c(s->var); return;
            case ST_BLOCK: block_c(s); return;
            case ST_IF: if (one_side(s)) return; w("if("); whole_value(s->e); wc(')'); body_c(s->a); if (s->b) { w("else "); body_c(s->b); } last_region = -1; return;
            case ST_WHILE: case ST_FOR: case ST_DO: {
                Loop l{};
                l.base = live.n;
                push(loops, l);
                if (s->k == ST_DO) { w("do "); body_c(s->a); w("while("); whole_value(s->e); w(");\n"); }
                else {
                    if (s->k == ST_WHILE) { w("while("); whole_value(s->e); wc(')'); }
                    else { w("for(;"); if (s->e) whole_value(s->e); wc(';'); if (s->e2) { const uint32_t n = pending->n; const uint64_t from = o->n; const Open q = open(eh_on && throws(s->e2), 2); effect(s->e2); if (pending->n != n) { const uint64_t len = o->n - from; char* c = make<char>(len + 1); memcpy(c, o->p + from, len); o->n = from; w("({"); ws(c, (uint32_t)len); wc(';'); finish_temps(*pending, n); w("0;})"); } close(q); if (q.region >= 0) { regions.p[q.region].drop = false; last_region = -1; } } wc(')'); }
                    body_c(s->a);
                }
                loops.n--;
                last_region = -1;
                return;
            }
            case ST_SWITCH: { Loop l{}; l.base = live.n; l.sw = true; l.in = in_try(); push(loops, l); w("switch("); whole_value(s->e); wc(')'); body_c(s->a); loops.n--; last_region = -1; return; }
            case ST_CASE: case ST_DEFAULT:
                if (loops.n && loops.p[loops.n - 1].sw && loops.p[loops.n - 1].in != in_try()) { fail(s->tok, "this jumps into a 'try' block"); return; }
                last_region = -1;
                if (s->k == ST_DEFAULT) { w("default:;\n"); return; }
                w("case "); int_c(s->lo, s->e->t); if (s->hi != s->lo) { w(" ... "); int_c(s->hi, s->e->t); } w(":;\n"); return;
            case ST_BREAK: if (!loops.n) { fail(s->tok, "'break' outside of a loop or switch"); return; } leave_scope(loops.p[loops.n - 1].base); w("break;\n"); return;
            case ST_CONTINUE: {
                uint32_t i = loops.n;
                while (i && loops.p[i - 1].sw) i--;
                if (!i) { fail(s->tok, "'continue' outside of a loop"); return; }
                leave_scope(loops.p[i - 1].base);
                w("continue;\n");
                return;
            }
            case ST_RETURN: return_c(s); last_region = -1; return;
            case ST_GOTO: if (live.n) { fail(s->tok, "gpucc does not know goto beside objects with destructors"); return; } push(jumps, Jump{s->name, in_try(), s->tok, false}); w("goto "); wn(s->name); w("_l;\n"); return;
            case ST_LABEL: if (live.n) { fail(s->tok, "gpucc does not know goto beside objects with destructors"); return; } push(jumps, Jump{s->name, in_try(), s->tok, true}); last_region = -1; wn(s->name); w("_l:;\n"); return;
            case ST_ASM: asm_c(s); return;
            default: return;
        }
    }
    __device__ __noinline__ void body_c(Stmt* s) { last_region = -1; if (s->k == ST_BLOCK) block_c(s); else { w("{\n"); stmt(s); w("}\n"); } }
    // A local variable that all return statements return is made in the place of the result, without a copy.
    Var* in_result;
    __device__ static Var* returned_variable(Expr* e) {
        if (!e || e->k != E_CTOR || e->n != 1) return nullptr;
        Expr* a = e->list[0];
        while (a->k == E_BOUND || (a->k == E_CAST && is_ref(a->t)) || (a->k == E_DEREF && is_ref(a->a->t))) a = a->a;
        if (a->k != E_VAR) return nullptr;
        Var* v = a->var;
        return v->fn && !v->is_static && !v->is_param && !v->at.align && v->t == e->t ? v : nullptr;
    }
    // Returns false if there is another return statement.
    __device__ __noinline__ static bool find_result(Stmt* s, Var*& v) {
        for (; s; s = s->next) {
            if (s->k == ST_RETURN) { Var* x = returned_variable(s->e); if (!x || (v && v != x)) return false; v = x; }
            if ((s->a && !find_result(s->a, v)) || (s->b && !find_result(s->b, v))) return false;
        }
        return true;
    }
    __device__ __noinline__ void return_c(Stmt* s) {
        if (in_ctor_handler) { fail(s->tok, "a handler around a constructor cannot return"); return; }
        Type* t = writing->t->base;
        if (in_result) {
            if (returned_variable(s->e) != in_result) { fail(s->tok, "gpucc does not know this return inside an expression"); return; }
            Node* const was = at_node;
            for (uint32_t i = live.n; i > 0; i--) if (live.p[i - 1].v != in_result) leave(live.p[i - 1]);
            at_node = was;
            w("return _r;\n");
            return;
        }
        const Open region = open(eh_on && s->e && throws(s->e));
        if (!s->e || is_void(t)) {
            if (s->e) { effect(s->e); w(";\n"); finish_temps(*pending); }
            close(region);
            leave_scope(0);
            w("return;\n");
            return;
        }
        if (by_pointer(t)) {
            Place at{};
            at.k = PL_RESULT;
            put(&at, s->e); w(";\n");
            finish_temps(*pending);
            close(region);
            leave_scope(0);
            w("return _r;\n");
            return;
        }
        const uint64_t from = o->n;
        val(s->e);
        if (!live.n && !pending->n) {
            const uint64_t len = o->n - from;
            room(*o, 8);
            move_bytes(o->p + from + 7, o->p + from, len);
            memcpy(o->p + from, "return ", 7);
            o->n += 7;
            w(";\n");
            close(region);
            return;
        }
        const uint64_t len = o->n - from;
        char* c = make<char>(len + 1);
        memcpy(c, o->p + from, len);
        o->n = from;
        const uint32_t id = new_temp(t);
        w("_t"); wu(id); wc('='); ws(c, (uint32_t)len); w(";\n");
        finish_temps(*pending);
        close(region);
        leave_scope(0);
        w("return _t"); wu(id); w(";\n");
    }
    __device__ __noinline__ void asm_c(Stmt* s) {
        if (not_in_kernel(s->tok, "assembly")) return;
        uint32_t v = 0;
        for (uint32_t q = s->tok; q <= s->tok2; q++) {
            const Tok& t = toks[q];
            if (t.k == P_LPAR && q > s->tok + 1 && toks[q - 1].k != K_VOLATILE && toks[q - 1].k != K_ASM && toks[q - 1].k != K_INLINE && v < s->n) { wc('('); Expr* e = s->list[v++]; if (e->vc) lval(e); else val(e); wc(')'); q = match[q]; continue; }
            if (t.k == P_SCOPE) { w(": :"); continue; }
            ws(src + t.off, t.len); wc(' ');
        }
        w(";\n");
    }

    // ---- functions
    // Destructors, copies and so on, which the program does not write out
    __device__ __noinline__ void synthesize(Func* f) {
        if (f->synth == SY_INVOKER) { need_body(f->outer); return; }
        Class* c = f->cls;
        complete(c);
        const State s = save();
        fn = f; sc = c->scope;
        List<Stmt*> l{};
        const uint32_t tok = c->tok;
        for (uint32_t i = 0; i < f->nparams; i++) if (!f->params[i].var) f->params[i].var = param_var(f, f->params[i]);
        Expr* self = this_object(tok);
        Expr* other = f->nparams ? var_ex(f->params[0].var, tok) : nullptr;
        if (other) { Expr* q = make<Expr>(); *q = *other; q->vc = f->synth == SY_MOVE || f->synth == SY_MOVE_ASSIGN ? 2 : 1; other = q; }
        if (f->synth == SY_COPY || f->synth == SY_MOVE) {
            f->ctor_inits = make<Expr*>(c->nfields + 1); f->nctor_inits = c->nfields;
            for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
                Field* m = c->fields[i];
                if (m->is_bits && !m->name) continue;
                Expr* x = ex(E_MEMBER, is_ref(m->t) ? m->t : qual(m->t, other->t->cv), other->vc, tok, other);
                x->field = m;
                abstract_ok = m->is_base;
                f->ctor_inits[i] = is_ref(m->t) ? ex(E_BOUND, m->t, 0, tok, object(x)) : m->t->k == TY_ARRAY ? array_copy(x, m->t, tok) : convert(x, m->t->unq);
                abstract_ok = false;
            }
        } else if (f->synth == SY_DEFAULT) constructor_inits(f);
        else if (f->synth == SY_ASSIGN || f->synth == SY_MOVE_ASSIGN) {
            const bool was = no_dispatch;
            no_dispatch = true;
            for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
                Field* m = c->fields[i];
                if (m->is_bits && !m->name) continue;
                Expr* x = field_or_base(other, m, tok); x->vc = other->vc;
                Expr* y = field_or_base(self, m, tok);
                if (is_ref(m->t)) { fail(tok, "this class cannot be assigned:", c->name); break; }
                if (m->t->k == TY_ARRAY) array_assign(l, y, x, m->t, tok);
                else push(l, st(ST_EXPR, tok, assign(P_ASSIGN, y, x, tok)));
            }
            no_dispatch = was;
            Stmt* r = st(ST_RETURN, tok, ex(E_BOUND, f->t->base, 0, tok, self));
            if (!is_void(f->t->base)) push(l, r);
        }
        f->code = chain(l, tok);
        const bool fl = failed;
        restore(s);
        failed = failed || fl;
    }
    __device__ __noinline__ Expr* field_or_base(Expr* obj, Field* m, uint32_t tok) { Expr* x = ex(E_MEMBER, is_ref(m->t) ? m->t : qual(m->t, obj->t->cv), 1, tok, obj); x->field = m; return x; }
    __device__ __noinline__ Expr* item(Expr* x, uint32_t i, uint32_t tok) {   // x[i], of the same kind as x
        Expr* it = ex(E_DEREF, x->t->base, x->vc, tok, ex(E_BIN, ptr(x->t->base), 0, tok, ex(E_DECAY, ptr(x->t->base), 0, tok, x), int_ex(i, basic[TY_LONG], tok)));
        it->a->op = P_PLUS;
        return it;
    }
    __device__ __noinline__ void array_assign(List<Stmt*>& l, Expr* to, Expr* from, Type* t, uint32_t tok) {
        if (trivial_assign(t)) { push(l, st(ST_EXPR, tok, bytes(to, from, t, tok))); return; }
        for (uint32_t i = 0; i < (uint32_t)t->n && !bad(); i++) {
            if (t->base->k == TY_ARRAY) array_assign(l, item(to, i, tok), item(from, i, tok), t->base, tok);
            else push(l, st(ST_EXPR, tok, assign(P_ASSIGN, item(to, i, tok), item(from, i, tok), tok)));
        }
    }
    __device__ __noinline__ Expr* array_copy(Expr* x, Type* t, uint32_t tok) {
        if (trivial_copy(t)) return ex(E_COPY, t->unq, 0, tok, x);
        Expr* e = ex(E_AGG, t->unq, 0, tok);
        e->n = (uint32_t)t->n; e->list = make<Expr*>(e->n + 1);
        for (uint32_t i = 0; i < e->n && !bad(); i++) {
            Expr* it = item(x, i, tok);
            e->list[i] = t->base->k == TY_ARRAY ? array_copy(it, t->base, tok) : convert(it, t->base->unq);
        }
        return e;
    }
    __device__ __noinline__ Expr* bytes(Expr* to, Expr* from, Type* t, uint32_t tok) {
        Expr* f = find(global, intern("__builtin_memcpy")) ? nullptr : builtin(intern("__builtin_memcpy"), tok);
        if (!f || f->k != E_OVERLOADS) { f = ex(E_OVERLOADS, basic[TY_VOID], 0, tok); f->d = find(global, intern("__builtin_memcpy")); f->name = intern("__builtin_memcpy"); }
        Expr* a[3] = { address(to), address(from), int_ex((int64_t)size_of(t), basic[TY_ULONG], tok) };
        return call_expr(f, a, 3, tok);
    }
    __device__ __noinline__ void destroy_member(Func* f, Field* m) {
        Type* e = m->t;
        uint64_t n = 1;
        while (e->k == TY_ARRAY) { n *= (uint64_t)e->n; e = e->base; }
        Func* d = dtor_of(e->cls);
        use(d);
        if (m->t->k == TY_ARRAY) { w("for(unsigned long _n="); wu(n); w(";_n--;)"); }
        wn(link_name(d)); w("(("); type(ptr(e)); w(")&"); sub_begin(m); w("(*"); wn(link_name(this_var(f))); wc(')'); sub_end(m); w(m->t->k == TY_ARRAY ? "+_n);\n" : ");\n");
    }
    __device__ __noinline__ void write_function(Func* f) {
        if (f->emitted || bad()) return;
        f->emitted = true;
        writing = f;
        Buf body{}, decls{};
        List<Temp> temps{};
        temps_to = &decls; pending = &temps;
        live.n = 0; loops.n = 0; jumps.n = 0; in_ctor_handler = false;
        eh_on = !no_exceptions; eh_quiet = nothrow(f); uses_alloca_try = false; alloca_at = 0;
        at_node = nodes = nullptr; open_region = last_region = -1;
        regions.n = 0; parts.n = 0; actions.n = 0; caught.n = 0;
        in_result = nullptr;
        if (f->code && by_pointer(f->t->base) && find_result(f->whole ? f->whole : f->code, in_result)) { if (in_result) in_result->link = intern("(*_r)"); }
        else in_result = nullptr;
        o = &body;
        if (f->synth == SY_INVOKER) {
            use(f->outer);
            const bool mem_ret = by_pointer(f->t->base);
            if (!is_void(f->t->base)) w("return ");
            wn(link_name(f->outer)); wc('(');
            if (mem_ret) w("_r,");
            w("(void*)0");
            for (uint32_t i = 0; i < f->nparams; i++) if (!no_argument(f->t->args[i])) { w(",_a"); wu(i); }
            w(");\n");
        } else {
            Node* whole = nullptr;
            if (f->whole) begin_try(whole = node(N_TRY), f->whole);
            Node* const outside_all = at_node;
            if (f->kind == F_CTOR) {
                Var self{};
                self.fn = f;
                Place at{};
                at.k = PL_THIS; at.v = &self;
                bool tables = !f->ret_expr && f->cls->dynamic;
                if (f->ret_expr) {
                    const Open r = open(eh_on && throws(f->ret_expr));
                    put(&at, f->ret_expr); w(";\n"); finish_temps(temps);
                    close(r);
                    if (eh_on && !trivial_dtor(f->cls->t)) enter(node(N_SELF));
                }
                else for (uint32_t i = 0; i < f->nctor_inits; i++) if (f->ctor_inits[i]) {
                    if (tables && !f->cls->fields[i]->is_base) { set_tables(f); tables = false; }
                    Place q{};
                    q.k = PL_FIELD; q.up = &at; q.f = f->cls->fields[i];
                    const Open r = open(eh_on && throws(f->ctor_inits[i]));
                    put(&q, f->ctor_inits[i]); w(";\n");
                    finish_temps(temps);
                    close(r);
                    if (eh_on && !f->cls->is_union && !is_ref(q.f->t) && !trivial_dtor(q.f->t)) { Node* n = node(N_MEMBER); n->f = q.f; enter(n); }
                }
                if (tables) set_tables(f);
            }
            if (f->kind == F_DTOR) {
                set_tables(f);
                if (eh_on && (!eh_quiet || whole)) for (uint32_t i = 0; i < f->cls->nfields && !f->cls->is_union; i++) { Field* m = f->cls->fields[i]; if (!is_ref(m->t) && !trivial_dtor(m->t)) { Node* n = node(N_MEMBER); n->f = m; enter(n); } }
            }
            if (f->code) block_c(f->code);
            if (f->kind == F_DTOR) {
                Class* c = f->cls;
                for (uint32_t i = c->is_union ? 0 : c->nfields; i > 0; i--) {
                    Field* m = c->fields[i - 1];
                    if (is_ref(m->t) || trivial_dtor(m->t)) continue;
                    if (at_node && at_node->k == N_MEMBER) at_node = at_node->up;
                    const Open r = open(eh_on && !nothrow_dtor(m->t));
                    destroy_member(f, m);
                    close(r);
                }
            }
            at_node = outside_all;
            if (whole) end_try(whole, f->kind == F_CTOR || f->kind == F_DTOR);
            if (is_word_(f->name, "main") && f->scope == global && !f->cls) w("return 0;\n");
        }
        if (bad()) return;
        check_jumps();
        const bool pads = landing_pads(f), table = pads || (eh_quiet && regions.n != 0);
        eh_on = false; open_region = -1;
        if (bad()) return;
        o = &text_code;
        signature(f, true);
        w("{\n");
        for (uint32_t i = 0; i < f->nparams; i++) if (f->params[i].var && no_argument(f->t->args[i])) { declare_c(f->t->args[i]->unq, link_name(f->params[i].var), nullptr, 0); w(";\n"); }
        ws(decls.p, (uint32_t)decls.n);
        if (pads || uses_alloca_try) w("void*_ep;long _es;");
        if (decls.n) wc('\n');
        marked(body, table, pads);
        w("}\n");
        if (table) table_c(f, pads);
        if (f->at.constructor) { w("static void(*const _init"); wu(++next_id); w(")(void) __attribute__((section(\".init_array\"),used))="); wn(link_name(f)); w(";\n"); }
        // a constructor or destructor that a class of another file derives from
        for_others(f);
        if ((f->kind == F_CTOR || f->kind == F_DTOR) && visible(f) && !hidden_scope(f->scope)) {
            signature(f, true, function_name(f, true));
            wc('{'); wn(link_name(f)); wc('('); wn(link_name(this_var(f)));
            for (uint32_t i = 0; i < f->nparams; i++) if (!no_argument(f->t->args[i])) { wc(','); wn(link_name(f->params[i].var)); }
            w(");}\n");
        }
    }
    __device__ __noinline__ static bool dependent(Func* f) { return f->tm != nullptr || of_template(f->scope) || (f->cls && f->cls->tm); }
    // Reads all the functions that are no templates, so that their errors are found
    __device__ __noinline__ void check_all() {
        for (uint32_t i = 0; i < globals.n && !bad(); i++) if (!globals.p[i]->checked && globals.p[i]->init) read_member_value(globals.p[i]);
        Func* done = nullptr;
        while (all_functions != done && !bad()) {
            Func* first = all_functions;
            uint32_t n = 0;
            for (Func* f = first; f != done; f = f->next) n++;
            Func** l = make<Func*>(n + 1);
            for (Func* f = first; f != done; f = f->next) l[--n] = f;
            for (uint32_t i = 0; l[i] && !bad(); i++) if (l[i]->body && !dependent(l[i])) need_body(l[i]);
            done = first;
        }
    }
    __device__ __noinline__ void write_all() {
        trial = 0; failed = false; pack_at = -1;
        Buf unused{};
        List<Temp> none{};
        temps_to = &unused; pending = &none;
        for (uint32_t i = 0; i < globals.n && !bad(); i++) {   // in this order they get their values
            Var* v = globals.p[i];
            const bool internal = v->is_static || hidden_scope(v->scope);
            if (v->defined && !v->is_inline && (!internal || v->at.used || (v->e && !trivial_start(v)) || !trivial_dtor(v->t))) use(v);
        }
        uint32_t n = 0;
        for (Func* f = all_functions; f; f = f->next) n++;
        Func** l = make<Func*>(n + 1);
        for (Func* f = all_functions; f; f = f->next) l[--n] = f;
        for (uint32_t i = 0; l[i] && !bad(); i++) if ((l[i]->body || l[i]->outside) && !dependent(l[i]) && ((visible(l[i]) && !hidden_scope(l[i]->scope)) || l[i]->at.used || l[i]->at.constructor)) use(l[i]);
        write_wanted();
        o = &text_code;
        for (uint32_t i = 0; i < addressed.n && !bad(); i++) {
            Func* f = addressed.p[i];
            signature(f, true, f->address);
            w("{");
            if (!is_void(f->t->base)) w("return ");
            wn(link_name(f)); wc('(');
            bool any = false;
            if (by_pointer(f->t->base)) { w("_r"); any = true; }
            if (f->is_method) { if (any) wc(','); wn(link_name(this_var(f))); any = true; }
            for (uint32_t k = 0; k < f->nparams; k++) if (!no_argument(f->t->args[k])) { if (any) wc(','); if (f->params[k].var) wn(link_name(f->params[k].var)); else { w("_a"); wu(k); } any = true; }
            w(");}\n");
        }
        if (bad()) return;
        kernel_descriptions();
        Buf all{};
        o = &all;
        ws(text_types.p, (uint32_t)text_types.n);
        if (uses_atexit) w("int __cxa_atexit(void(*)(void*),void*,void*);extern char __dso_handle __attribute__((visibility(\"hidden\")));\n");
        if (uses_guard) w("int __cxa_guard_acquire(long*);void __cxa_guard_release(long*);\n");
        ws(text_protos.p, (uint32_t)text_protos.n);
        ws(text_vars.p, (uint32_t)text_vars.n);
        ws(text_code.p, (uint32_t)text_code.n);
        for (uint32_t i = 0; i < file_asm.n; i++) { w("__asm__("); for (uint32_t q = file_asm.p[i] + 1; q < match[file_asm.p[i]]; q++) { ws(src + toks[q].off, toks[q].len); wc(' '); } w(");\n"); }
        if (startup) {
            w("static void _startup(void){\n");
            ws(startup_decls.p, (uint32_t)startup_decls.n);
            wc('\n');
            ws(text_start.p, (uint32_t)text_start.n);
            w("}\nstatic void(*const _startup_at)(void) __attribute__((section(\".init_array\"),used))=_startup;\n");
        }
        wc('\n');
        res->out = (uint64_t)(all.p - mem); res->out_len = all.n;
        write_kernels();
    }
    __device__ __noinline__ void write_wanted() {
        while (wanted_first && !bad()) { Func* f = wanted_first; wanted_first = f->wnext; if (!wanted_first) wanted_last = nullptr; write_function(f); }
    }
    __device__ __noinline__ bool trivial_start(Var* v) {   // the value needs no code
        Buf b{};
        Buf* was = o;
        o = &b;
        const bool ok = !v->t || is_scalar(v->t) ? is_static_address(v->e) || fixed_quietly(v) : fixed_quietly(v);
        o = was;
        return ok;
    }
    __device__ __noinline__ bool fixed_quietly(Var* v) {
        if (v->constant == 1) return true;
        int64_t* q = is_ref(v->t) || cells_of(v->t) > (1u << 22) ? nullptr : make<int64_t>(cells_of(v->t));
        if (q && evaluate(v->e, q)) return true;
        return is_const_tree(v->e);
    }
    __device__ __noinline__ bool is_const_tree(Expr* e) {
        if (e->k == E_AGG) { if (e->c) return false; for (uint32_t i = 0; i < e->n; i++) if (e->list[i] && !is_const_tree(e->list[i])) return false; return true; }
        if (e->k == E_ZERO || e->k == E_STR || is_static_address(e)) return true;
        int64_t v;
        return constant_try(e, v);
    }
