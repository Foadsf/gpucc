// Virtual functions and types at run time, as in the Itanium C++ ABI. Part of cxx::Compiler.
// Not known: virtual base classes, and thunks of functions with `...`.

    // ---- which functions are virtual, and where they stand
    __device__ static bool overrides(Func* f, Func* g) {   // may f in a derived class take the place of g?
        if (f->kind == F_DTOR || g->kind == F_DTOR) return f->kind == g->kind;
        return f->name == g->name && f->kind == g->kind && f->op == g->op && same_params(f->t, g->t) && (f->kind != F_CONV || f->t->base == g->t->base);
    }
    __device__ __noinline__ Func* overridden(Class* c, Func* f) {   // the function of a base that f overrides
        Deeper deeper(this);
        for (uint32_t i = 0; i < c->nfields && !bad(); i++) if (c->fields[i]->is_base) {
            Class* b = c->fields[i]->t->cls;
            for (uint32_t k = 0; k < b->methods.n; k++) if (b->methods.p[k]->is_virtual && overrides(f, b->methods.p[k])) return b->methods.p[k];
            if (Func* g = overridden(b, f)) return g;
        }
        return nullptr;
    }
    // Before the layout: does the class have a pointer to a table, and is it that of a base?
    __device__ __noinline__ void find_virtual(Class* c) {
        for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base && c->fields[i]->t->cls->dynamic) { c->dynamic = true; if (!c->primary) c->primary = c->fields[i]; }
        for (uint32_t i = 0; i < c->methods.n; i++) {
            Func* f = c->methods.p[i];
            Func* g = c->dynamic ? overridden(c, f) : nullptr;
            if (g) {
                if (g->is_final) { fail(f->tok, "this function overrides one that is final:", f->name); return; }
                if (f->kind != F_DTOR && !f->is_deleted && !f->nothrow_at && !g->nothrow_at && nothrow(g) && !nothrow(f)) { fail(f->tok, "this function overrides one that is noexcept:", f->name); return; }
                f->is_virtual = true;
            } else if (f->is_override || (f->is_final && !f->is_virtual)) { fail(f->tok, "this function overrides nothing:", f->name); return; }
            if (f->is_pure && !f->is_virtual) { fail(f->tok, "only a virtual function can be pure:", f->name); return; }
        }
        for (uint32_t i = 0; i < c->methods.n; i++) if (c->methods.p[i]->is_virtual) c->dynamic = true;
        if (c->dynamic && c->is_union) fail(c->tok, "a union cannot have virtual functions");
    }
    // What has to be added to the result of f where the caller expects that of g
    __device__ __noinline__ int64_t result_offset(Func* f, Func* g) {
        Type *a = f->t->base, *b = g->t->base;
        if (a == b || f->kind == F_DTOR) return 0;
        const bool like = a->k == b->k && (a->k == TY_PTR || is_ref(a)) && a->base->k == TY_CLASS && b->base->k == TY_CLASS && !(a->base->cv & ~b->base->cv);
        if (like && a->base->cls == b->base->cls) return 0;
        uint32_t off = 0;
        if (like && a->base->cls != b->base->cls && base_path(a->base->cls, b->base->cls, off)) return off;
        fail(f->tok, "the result does not fit to that of the function which this one overrides:", f->name);
        return 0;
    }
    __device__ __noinline__ void vslot(Class* c, Func* sig, Func* f, uint8_t part) { VSlot s{}; s.sig = sig; s.fn = f; s.part = part; push(c->slots, s); }
    // The table of the class, when its layout is known
    __device__ __noinline__ void make_vtable(Class* c) {
        if (!c->dynamic || bad()) return;
        if (c->primary) { Class* b = c->primary->t->cls; for (uint32_t i = 0; i < b->slots.n; i++) push(c->slots, b->slots.p[i]); }
        if (!c->dtor) {   // the destructor of a base is virtual?
            Func probe{};
            probe.kind = F_DTOR;
            if (overridden(c, &probe)) { Func* d = dtor_of(c); d->is_virtual = true; push(c->methods, d); }
        }
        const uint32_t inherited = c->slots.n;
        for (uint32_t i = 0; i < c->methods.n && !bad(); i++) {
            Func* f = c->methods.p[i];
            if (!f->is_virtual) continue;
            bool placed = false;
            for (uint32_t k = 0; k < inherited; k++) {
                VSlot& s = c->slots.p[k];
                if (!overrides(f, s.sig)) continue;
                s.fn = f;
                if (result_offset(f, s.sig) || placed) { if (f->kind != F_DTOR) continue; }
                if (!placed) f->vslot = k;
                placed = true;
            }
            if (placed) continue;
            f->vslot = c->slots.n;
            vslot(c, f, f, 0);
            if (f->kind == F_DTOR) vslot(c, f, f, 1);
        }
        for (uint32_t i = 0; i < c->methods.n && !c->key && !c->tm; i++) { Func* f = c->methods.p[i]; if (f->is_virtual && !f->is_pure && !f->is_inline && !f->synth && !f->is_deleted) c->key = f; }
        Field* path[64];
        add_table(c, path, 0, c, 0);
        more_tables(c, path, 0, c, 0);
        if (bad()) return;
        for (uint32_t i = 0; i < c->table.n; i++) if (c->table.p[i].fn && c->table.p[i].fn->is_pure) c->abstract = true;
        if (!c->ctors) {
            Func* f = synth_function(c, SY_DEFAULT, c->name ? c->name : intern("make"), F_CTOR, func_type(basic[TY_VOID], nullptr, 0, false), nullptr, 0);
            declare(c->scope, intern("{}"), D_FUNC, c->tok)->fn = f;
            c->ctors = true;
        }
    }
    // The part of the table for the base s, which stands at `off` in c; `path` leads there
    __device__ __noinline__ void add_table(Class* c, Field** path, uint32_t depth, Class* s, uint64_t off) {
        VEntry e{};
        e.k = VE_NUMBER; e.v = -(int64_t)off; push(c->table, e);
        e.k = VE_TYPE; e.v = 0; push(c->table, e);
        VPoint at{};
        at.off = off; at.index = c->table.n;
        push(c->points, at);
        for (uint32_t i = 0; i < s->slots.n && !bad(); i++) {
            const VSlot& q = s->slots.p[i];
            Func* f = nullptr;
            Class* in = c;
            uint64_t at_off = 0;
            for (uint32_t d = 0;; d++) {   // the first class on the way down that overrides it
                for (uint32_t k = 0; k < in->methods.n && !f; k++) if (in->methods.p[k]->is_virtual && overrides(in->methods.p[k], q.sig)) f = in->methods.p[k];
                if (f || d == depth) break;
                at_off += path[d]->off;
                in = path[d]->t->cls;
            }
            if (!f) f = q.fn;
            VEntry v{};
            v.k = VE_FUNC; v.fn = f; v.part = q.part; v.adjust = (int64_t)at_off - (int64_t)off; v.result = result_offset(f, q.sig);
            push(c->table, v);
        }
    }
    __device__ __noinline__ void more_tables(Class* c, Field** path, uint32_t depth, Class* s, uint64_t off) {
        if (depth >= 63) { fail(c->tok, "too many base classes"); return; }
        for (uint32_t i = 0; i < s->nfields && !bad(); i++) {
            Field* b = s->fields[i];
            if (!b->is_base || !b->t->cls->dynamic) continue;
            path[depth] = b;
            if (b != s->primary) add_table(c, path, depth + 1, b->t->cls, off + b->off);
            more_tables(c, path, depth + 1, b->t->cls, off + b->off);
        }
    }

    // ---- the tables in C
    __device__ __noinline__ Name* abi_name(const char* start, Type* t) {
        Buf b{};
        Buf* was = o;
        o = &b;
        nsubs = 0;
        w(start); mangle(t);
        o = was;
        return intern(b.p, (uint32_t)b.n);
    }
    // extern const void*const NAME[n];  for something of another file
    __device__ __noinline__ void outside(Name* n) {
        for (uint32_t i = 0; i < outsiders.n; i++) if (outsiders.p[i] == n) return;
        push(outsiders, n);
        Buf* was = o;
        o = &text_protos;
        w("extern const void*const "); wn(n); w("[];\n");
        o = was;
    }
    List<Name*> outsiders;
    __device__ void outside(const char* n) { outside(intern(n)); }
    // Where the parts of the ABI of a class are: 0 in another file, 1 here for all, 2 in each file that needs it, 3 for this file only
    __device__ __noinline__ int home_of(Class* c) {
        if (hidden_scope(c->scope) || c->closure) return 3;
        if (!c->key || c->key->is_inline) return 2;
        return c->key->body || c->key->synth ? 1 : 0;
    }
    __device__ __noinline__ void data_head(int home, Name* n, uint64_t count) {
        Buf* was = o;
        o = &text_protos;
        const char* kind = home == 3 ? "static " : home == 2 ? "extern __attribute__((weak)) " : "extern ";
        w(kind); w("const void*const "); wn(n); wc('['); wu(count); w("];\n");
        o = was;
        w(home == 3 ? "static " : home == 2 ? "__attribute__((weak)) " : ""); w("const void*const "); wn(n); wc('['); wu(count); w("]={");
    }
    __device__ __noinline__ Name* vtable_of(Class* c) {
        if (c->vtable) return c->vtable;
        const int home = home_of(c);
        c->vtable = home == 3 ? numbered(intern("_vtable"), ++next_id) : abi_name("_ZTV", c->t);
        if (home == 0) { outside(c->vtable); return c->vtable; }
        Buf text{};
        Buf* was = o;
        o = &text;
        Name* type = type_info(c->t);
        data_head(home, c->vtable, c->table.n);
        for (uint32_t i = 0; i < c->table.n && !bad(); i++) {
            const VEntry& e = c->table.p[i];
            if (i) wc(',');
            w("(const void*)");
            if (e.k == VE_NUMBER) { if (e.v < 0) { w("-"); wu((uint64_t)-e.v); w("L"); } else { wu((uint64_t)e.v); w("L"); } }
            else if (e.k == VE_TYPE) wn(type);
            else if (e.fn->is_pure || e.fn->is_deleted) { const char* n = e.fn->is_pure ? "__cxa_pure_virtual" : "__cxa_deleted_virtual"; runtime(n, "void ", "(void)"); w(n); }
            else wn(entry_name(e));
        }
        w("};\n");
        o = &text_vars;
        ws(text.p, (uint32_t)text.n);
        o = was;
        return c->vtable;
    }
    // A function of the C++ library
    __device__ __noinline__ void runtime(const char* n, const char* before, const char* behind) {
        Name* m = intern(n);
        for (uint32_t i = 0; i < outsiders.n; i++) if (outsiders.p[i] == m) return;
        push(outsiders, m);
        Buf* was = o;
        o = &text_protos;
        w(before); w(n); w(behind); w(";\n");
        o = was;
    }
    __device__ __noinline__ Name* entry_name(const VEntry& e) {
        if (e.adjust || e.result) return thunk(e.fn, e.part, e.adjust, e.result);
        if (e.part) return deleting(e.fn);
        use(e.fn);
        return link_name(e.fn);
    }
    __device__ static bool defined_here(Func* f) { return f->body || f->synth; }
    // The destructor that also frees the memory
    __device__ __noinline__ Name* deleting(Func* f) {
        if (f->deleter) return f->deleter;
        const bool shown = !defined_here(f) || (visible(f) && !hidden_scope(f->scope));
        if (shown) { Buf b{}; Buf* was = o; o = &b; nsubs = 0; w("_Z"); dtor_part = 1; encoding(f, false); dtor_part = 0; o = was; f->deleter = intern(b.p, (uint32_t)b.n); }
        else f->deleter = numbered(intern("_delete"), ++next_id);
        use(f);
        Buf* was = o;
        o = &text_protos;
        signature(f, false, f->deleter); w(";\n");
        if (defined_here(f)) {
            o = &text_code;
            Expr* args[2] = { ex(E_NULL, ptr(basic[TY_VOID]), 0, f->tok), int_ex((int64_t)f->cls->size, basic[TY_ULONG], f->tok) };
            Func* d = deallocator(f->cls, K_DELETE, args, 2, f->tok);
            if (d) {
                use(d);
                signature(f, true, f->deleter);
                wc('{'); wn(link_name(f)); wc('('); wn(link_name(this_var(f))); w(");");
                wn(link_name(d)); w("((void*)"); wn(link_name(this_var(f))); if (d->t->nargs > 1) { wc(','); wu(f->cls->size); } w(");}\n");
            }
        }
        o = was;
        return f->deleter;
    }
    uint8_t dtor_part;          // which destructor `unqualified` names: 0 D1, 1 D0
    struct Thunk { Func* f; uint8_t part; int64_t adjust, result; Name* name; };
    List<Thunk> thunks;
    __device__ __noinline__ void offset_name(int64_t v) { wc('h'); if (v < 0) { wc('n'); v = -v; } wu((uint64_t)v); wc('_'); }
    // Calls f with another `this`, and changes the result
    __device__ __noinline__ Name* thunk(Func* f, uint8_t part, int64_t adjust, int64_t result) {
        for (uint32_t i = 0; i < thunks.n; i++) { const Thunk& q = thunks.p[i]; if (q.f == f && q.part == part && q.adjust == adjust && q.result == result) return q.name; }
        Name* target;
        if (part) target = deleting(f); else { use(f); target = link_name(f); }
        Thunk q{};
        q.f = f; q.part = part; q.adjust = adjust; q.result = result;
        const bool here = defined_here(f);
        if (!here || (visible(f) && !hidden_scope(f->scope))) {
            Buf b{};
            Buf* was = o;
            o = &b;
            nsubs = 0;
            w("_ZT");
            if (result) { wc('c'); offset_name(adjust); offset_name(result); } else offset_name(adjust);
            dtor_part = part; encoding(f, false); dtor_part = 0;
            o = was;
            q.name = intern(b.p, (uint32_t)b.n);
        } else q.name = numbered(intern("_thunk"), ++next_id);
        push(thunks, q);
        if (bad()) return q.name;
        if (f->t->variadic) { fail(f->tok, "gpucc does not know '...' here, in a function that overrides one of a second base:", f->name); return q.name; }
        Buf* was = o;
        o = &text_protos;
        signature(f, false, q.name); w(";\n");
        if (here) {
            o = &text_code;
            signature(f, true, q.name);
            wc('{');
            const bool mem_ret = by_pointer(f->t->base);
            if (result) { type(f->t->base); w(" _x="); } else if (!is_void(f->t->base)) w("return ");
            wn(target); wc('(');
            if (mem_ret) w("_r,");
            w("(void*)((char*)"); wn(link_name(this_var(f))); if (adjust < 0) { wc('-'); wu((uint64_t)-adjust); } else { wc('+'); wu((uint64_t)adjust); } wc(')');
            for (uint32_t i = 0; i < f->nparams; i++) if (!no_argument(f->t->args[i])) { wc(','); if (f->params[i].var) wn(link_name(f->params[i].var)); else { w("_a"); wu(i); } }
            w(");");
            if (result) { w("return "); if (!is_ref(f->t->base)) w("!_x?_x:"); w("(void*)((char*)_x+"); wu((uint64_t)result); w(");"); }
            w("}\n");
        }
        o = was;
        return q.name;
    }
    // What other files expect from the one that defines f
    __device__ __noinline__ void for_others(Func* f) {
        Class* c = f->cls;
        if (!f->is_virtual || !visible(f) || hidden_scope(f->scope) || bad()) return;
        if (f->kind == F_DTOR) deleting(f);
        for (uint32_t i = 0; i < c->table.n && !bad(); i++) { const VEntry& e = c->table.p[i]; if (e.k == VE_FUNC && e.fn == f && (e.adjust || e.result)) thunk(f, e.part, e.adjust, e.result); }
        if (c->key == f) vtable_of(c);
    }
    // In a constructor, behind the bases, and at the start of a destructor
    __device__ __noinline__ void set_tables(Func* f) {
        Class* c = f->cls;
        if (!c->dynamic || not_in_kernel(f->tok, "an object with virtual functions")) return;
        Name* n = vtable_of(c);
        for (uint32_t i = 0; i < c->points.n; i++) {
            w("*(const void**)((char*)"); wn(link_name(this_var(f))); wc('+'); wu(c->points.p[i].off); w(")=&"); wn(n); wc('['); wu(c->points.p[i].index); w("];\n");
        }
    }
    // (R(*)(C*, ...)) for a function of the table
    __device__ __noinline__ void method_pointer(Func* f) {
        need_type(f->t->base, true);
        for (uint32_t i = 0; i < f->t->nargs; i++) need_type(f->t->args[i], true);
        const bool mem_ret = by_pointer(f->t->base);
        type(f->t->base);
        if (mem_ret) wc('*');
        w("(*)(");
        if (mem_ret) { type(f->t->base); w("*,"); }
        tag(f->cls); wc('*');
        for (uint32_t i = 0; i < f->t->nargs; i++) { if (no_argument(f->t->args[i])) continue; wc(','); type(f->t->args[i]); if (by_pointer(f->t->args[i])) wc('*'); }
        if (f->t->variadic) w(",...");
        wc(')');
    }
    // Is the class of this object known here, although the function is virtual?
    __device__ static bool exact(Expr* obj, Func* f) {
        if (f->is_final || f->cls->is_final) return true;
        return obj->k == E_ADDR && ((obj->a->k == E_VAR && obj->a->var->t->k == TY_CLASS) || obj->a->k == E_TEMP) && obj->a->t->cls == f->cls;
    }

    // ---- types at run time
    __device__ __noinline__ static bool in_library(Type* t) {   // the C++ library has the type_info of these
        if (t->k == TY_PTR) { t = t->base; if (t->cv & CV_VOLATILE) return false; t = t->unq; }
        else if (t->cv) return false;
        return (t->k >= TY_VOID && t->k <= TY_NULLPTR) && !(t->k == TY_I128 || t->k == TY_U128);
    }
    __device__ __noinline__ void type_entry(const char* kind) { outside(kind); w("&"); w(kind); w("[2]"); }
    __device__ __noinline__ static bool twice(Class* top, Class* c, Class* seen, uint32_t& count) {
        for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) { if (c->fields[i]->t->cls == seen) count++; twice(top, c->fields[i]->t->cls, seen, count); }
        return count > 1;
    }
    __device__ __noinline__ bool repeated(Class* top, Class* c) {
        for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) { uint32_t n = 0; if (twice(top, top, c->fields[i]->t->cls, n) || repeated(top, c->fields[i]->t->cls)) return true; }
        return false;
    }
    __device__ __noinline__ static bool hidden_type(Type* t) {
        while (t->k == TY_PTR || t->k == TY_ARRAY || is_ref(t)) t = t->base;
        return t->k == TY_CLASS ? hidden_scope(t->cls->scope) || t->cls->closure : t->k == TY_ENUM && hidden_scope(t->en->scope);
    }
    __device__ __noinline__ static bool unfinished(Type* t) { while (t->k == TY_PTR) t = t->base; return t->k == TY_CLASS && !t->cls->complete; }
    __device__ __noinline__ Name* type_info(Type* t) {
        t = is_ref(t) ? t->base->unq : t->unq;
        for (uint32_t i = 0; i < infos.n; i++) if (infos.p[i].t == t) return infos.p[i].name;
        if (t->k == TY_CLASS) complete(t->cls);
        Info q{};
        q.t = t;
        int home = 2;
        if (in_library(t)) home = 0;
        else if (hidden_type(t) || unfinished(t)) home = 3;
        else if (t->k == TY_CLASS && t->cls->dynamic) home = home_of(t->cls);
        q.name = home == 3 ? numbered(intern("_type"), ++next_id) : abi_name("_ZTI", t);
        push(infos, q);
        if (home == 0) { outside(q.name); return q.name; }
        Name* text = home == 3 ? numbered(intern("_typename"), ++next_id) : abi_name("_ZTS", t);
        Name* plain = abi_name(hidden_type(t) ? "*" : "", t);
        Buf* was = o;
        o = &text_vars;
        w(home == 3 ? "static " : home == 2 ? "__attribute__((weak)) " : ""); w("const char "); wn(text); wc('['); wu(plain->len + 1); w("]=\""); wn(plain); w("\";\n");
        Buf b{};
        o = &b;
        if (t->k == TY_PTR) {
            const uint32_t flags = (t->base->cv & CV_CONST ? 1u : 0u) | (t->base->cv & CV_VOLATILE ? 2u : 0u) | (unfinished(t->base) ? 8u : 0u);
            Name* to = type_info(t->base);
            data_head(home, q.name, 4);
            type_entry("_ZTVN10__cxxabiv119__pointer_type_infoE"); wc(','); wn(text); w(",(const void*)"); wu(flags); w("L,"); wn(to);
        } else if (t->k == TY_CLASS) {
            Class* c = t->cls;
            uint32_t n = 0;
            Field* one = nullptr;
            for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) { n++; one = c->fields[i]; }
            if (n == 0) { data_head(home, q.name, 2); type_entry("_ZTVN10__cxxabiv117__class_type_infoE"); wc(','); wn(text); }
            else if (n == 1 && one->is_public && !one->off) { Name* up = type_info(one->t); data_head(home, q.name, 3); type_entry("_ZTVN10__cxxabiv120__si_class_type_infoE"); wc(','); wn(text); wc(','); wn(up); }
            else {
                for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) type_info(c->fields[i]->t);
                data_head(home, q.name, 3 + 2 * (uint64_t)n);
                type_entry("_ZTVN10__cxxabiv121__vmi_class_type_infoE"); wc(','); wn(text); w(",(const void*)"); wu((uint64_t)n << 32 | (repeated(c, c) ? 1 : 0)); w("L");
                for (uint32_t i = 0; i < c->nfields; i++) if (c->fields[i]->is_base) { wc(','); wn(type_info(c->fields[i]->t)); w(",(const void*)"); wu((uint64_t)c->fields[i]->off << 8 | (c->fields[i]->is_public ? 2 : 0)); w("L"); }
            }
        } else {
            data_head(home, q.name, 2);
            type_entry(t->k == TY_ENUM ? "_ZTVN10__cxxabiv116__enum_type_infoE" : t->k == TY_ARRAY ? "_ZTVN10__cxxabiv117__array_type_infoE" : t->k == TY_FUNC ? "_ZTVN10__cxxabiv120__function_type_infoE" : "_ZTVN10__cxxabiv123__fundamental_type_infoE");
            wc(','); wn(text);
        }
        w("};\n");
        o = &text_vars;
        ws(b.p, (uint32_t)b.n);
        o = was;
        return q.name;
    }
    struct Info { Type* t; Name* name; };
    List<Info> infos;
    // typeid(type) and typeid(expression)
    __device__ __noinline__ Expr* typeid_expr() {
        const uint32_t tok = p;
        p++;
        if (kind() != P_LPAR) return wrong(p, "expected '('");
        const uint32_t end = match[p];
        p++;
        Decl* s = find(global, intern("std"));
        Decl* d = s && s->k == D_NS ? find_in_ns(s->ns, intern("type_info")) : nullptr;
        if (!d || d->k != D_TYPE) return wrong(tok, "typeid needs #include <typeinfo>");
        Type* result = qual(d->t, CV_CONST);
        Expr* e = ex(E_TYPEID, result, 1, tok);
        if (type_ahead()) e->t2 = type_id_();
        else {
            const uint32_t from = p;
            unevaluated++;
            Expr* a = expression();
            unevaluated--;
            if (bad()) return error(tok);
            if (a->vc && a->t->k == TY_CLASS) complete(a->t->cls);
            if (a->k != E_OVERLOADS && a->vc && a->t->k == TY_CLASS && a->t->cls->dynamic) { p = from; e->a = expression(); }   // this time it counts
            else if (a->k == E_OVERLOADS) return wrong(tok, "this has no type");
            e->t2 = a->t;
        }
        if (bad()) return error(tok);
        if (p != end) return wrong(p, "expected ')'");
        p++;
        return e;
    }
    __device__ __noinline__ void typeid_c(Expr* e) {   // its address
        if (not_in_kernel(e->tok, "`typeid`")) return;
        need_type(e->t, true);
        w("((const "); type(e->t->unq); w("*)");
        if (e->a) {
            runtime("__cxa_bad_typeid", "void ", "(void)");
            const uint32_t id = new_temp(ptr(basic[TY_VOID]));
            w("((_t"); wu(id); w("=(void*)"); addr(e->a); w(")?0:(__cxa_bad_typeid(),0),(*(const void***)_t"); wu(id); w(")[-1])");
        } else wn(type_info(e->t2));
        wc(')');
    }
    __device__ __noinline__ Expr* dynamic_cast_(Expr* e, Type* t, uint32_t tok) {
        const bool ref = is_ref(t);
        if (bad()) return error(tok);
        if (!ref && t->k != TY_PTR) return wrong(tok, "dynamic_cast makes a pointer or a reference");
        if (!ref) { e = rv(e); if (bad()) return error(tok); if (e->t->k != TY_PTR) return wrong(tok, "dynamic_cast needs a pointer here"); }
        else if (e->k == E_OVERLOADS || e->k == E_LIST) return wrong(tok, "this has no type");
        else e = address(materialize(e));
        Type *from = e->t->base, *to = t->base;
        if (from->k != TY_CLASS || (to->k != TY_CLASS && (ref || to->k != TY_VOID))) return wrong(tok, "dynamic_cast is for classes");
        complete(from->cls);
        if (to->k == TY_CLASS) { complete(to->cls); if (!to->cls->complete) return wrong(tok, "this needs the definition of", to->cls->name); }
        if (from->cv & ~to->cv) return wrong(tok, "dynamic_cast cannot remove const");
        Expr* r;
        if (to->k == TY_CLASS && (to->cls == from->cls || derives(from->cls, to->cls))) r = to->cls == from->cls ? cast(e, ptr(to)) : base_pointer(e, ptr(to));
        else {
            if (!from->cls->dynamic) return wrong(tok, "dynamic_cast needs a class with virtual functions:", from->cls->name);
            r = ex(E_DYNAMIC, ptr(to), 0, tok, e);
            r->flag = ref;
        }
        return ref ? ex(E_DEREF, to, t->k == TY_LREF ? 1 : 2, tok, r) : r;
    }
    __device__ __noinline__ void public_paths(Class* c, Class* to, bool open, uint64_t off, uint32_t& n, int64_t& at) {
        for (uint32_t i = 0; i < c->nfields; i++) {
            Field* b = c->fields[i];
            if (!b->is_base) continue;
            if (b->t->cls == to && open && b->is_public) { n++; at = (int64_t)(off + b->off); }
            public_paths(b->t->cls, to, open && b->is_public, off + b->off, n, at);
        }
    }
    __device__ __noinline__ void dynamic_c(Expr* e) {
        if (not_in_kernel(e->tok, "`dynamic_cast`")) return;
        const uint32_t id = new_temp(ptr(basic[TY_VOID]));
        need_type(e->t->base, false);
        w("(_t"); wu(id); w("=(void*)"); val(e->a); w(",("); type(e->t); w(")(_t"); wu(id); w("?");
        if (is_void(e->t->base)) { w("(void*)((char*)_t"); wu(id); w("+(*(long**)_t"); wu(id); w(")[-2]):0))"); return; }
        runtime("__dynamic_cast", "void*", "(const void*,const void*,const void*,long)");
        uint32_t n = 0;
        int64_t at = 0;
        public_paths(e->t->base->cls, e->a->t->base->cls, true, 0, n, at);
        Name *a = type_info(e->a->t->base), *b = type_info(e->t->base);
        const uint32_t out = e->flag ? new_temp(ptr(basic[TY_VOID])) : 0;
        if (e->flag) { runtime("__cxa_bad_cast", "void ", "(void)"); w("((_t"); wu(out); wc('='); }
        w("__dynamic_cast(_t"); wu(id); wc(','); wn(a); wc(','); wn(b); wc(',');
        if (n == 1) wu((uint64_t)at); else w(n ? "-3" : "-2");
        wc(')');
        if (e->flag) { w(")?0:(__cxa_bad_cast(),0),_t"); wu(out); w(")"); }
        w(":0))");
    }
