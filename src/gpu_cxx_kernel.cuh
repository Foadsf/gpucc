// SYCL: the C text of the kernels, which src/gpu_spirv.cuh reads. Part of struct Compiler; docs/sycl.md has the design.
//
// A function with __attribute__((gpucc_kernel)) and one argument, an object with everything that the kernel needs, is one.
// In the host text its address is that of its description:
//     struct _kernel { const char* name; const unsigned* module; unsigned long module_size, object_size, args; const unsigned long* arg; };
// `arg` has two numbers for each pointer that is an argument of its own: its offset in the object, and 1 (global) or 2 (local).
// After the host text, each kernel gets a text with only what it uses. `era` tells which text the marks are about that
// something has been written already.
    bool        device;         // the text is that of a kernel
    uint32_t    era;
    List<Func*> kernels;

    __device__ __noinline__ Name* kernel_name(Func* f) { return numbered(intern("_kernel"), f->kernel); }
    __device__ __noinline__ void use_kernel(Func* f) {
        f->proto = true;
        if (f->nparams != 1 || f->is_method || !is_void(f->t->base) || f->t->args[0]->k != TY_CLASS) { fail(f->tok, "a function with gpucc_kernel returns void and takes one object:", f->name); return; }
        need_body(f);
        push(kernels, f);
        f->kernel = kernels.n;
        Buf* was = o;
        o = &text_protos;
        w("static const struct _kernel "); wn(kernel_name(f)); w("[1];\n");
        o = was;
    }
    __device__ __noinline__ bool not_in_kernel(uint32_t tok, const char* what) {
        if (!device || bad()) return device;
        char m[120];
        uint32_t n = copy_text(m, "a kernel cannot have ");
        copy_text(m + n, what);
        fail(tok, m);
        return true;
    }
    // Variables outside of functions are in constant memory on the device
    __device__ __noinline__ bool constant_everywhere(Var* v, bool constant) {
        Type* e = v->t;
        while (e->k == TY_ARRAY) e = e->base;
        if (constant && (e->cv & CV_CONST) && !is_ref(e) && !has_mutable(e)) return true;
        fail(v->tok, "a kernel can use only variables that are constant:", v->name);
        return false;
    }
    // An `if` with __builtin_gpucc_device() has one side in each text
    __device__ __noinline__ bool one_side(Stmt* s) {
        bool turned = false;
        const Expr* e = s->e;
        for (; e && (e->k == E_CAST || (e->k == E_UN && e->op == P_NOT)); e = e->a) if (e->k == E_UN) turned = !turned;
        if (!e || e->k != E_BUILTIN || !is_word_(e->name, "__builtin_gpucc_device")) return false;
        Stmt* only = device != turned ? s->a : s->b;
        if (only) body_c(only);
        last_region = -1;
        return true;
    }

    // The members that are arguments of their own. what: 0 their offsets for the host, 1 the parameters, 2 the assignments
    __device__ __noinline__ void kernel_arguments(Type* t, Place* at, uint64_t off, uint32_t what, uint32_t& n, uint32_t tok) {
        Deeper deeper(this);
        if (bad() || t->k != TY_CLASS) return;
        Class* c = t->cls;
        complete(c);
        if (c->dynamic) { fail(tok, "a kernel cannot use a class with virtual functions:", c->name); return; }
        for (uint32_t i = 0; i < c->nfields && !bad(); i++) {
            Field* f = c->fields[i];
            if (is_ref(f->t)) { fail(tok, c->closure ? "a kernel cannot refer to variables of the host: use [=] instead of [&]" : "an object for a kernel cannot have a reference as a member:", f->name); return; }
            Place q{};
            q.k = PL_FIELD; q.up = at; q.f = f;
            if (f->argument) {
                if (what == 0) { wu(off + f->off); w(f->argument == 1 ? ",1," : ",2,"); }
                else if (what == 1) { wc(','); w(f->argument == 1 ? "__attribute__((address_space(1))) void*_a" : "__attribute__((address_space(3))) void*_a"); wu(n); }
                else { place(&q); w("=_a"); wu(n); w(";"); }
                n++;
                continue;
            }
            Type* e = f->t;
            uint64_t many = 1;
            while (e->k == TY_ARRAY) { many *= (uint64_t)e->n; e = e->base; }
            if (e->k != TY_CLASS) continue;
            if (f->t->k != TY_ARRAY) { kernel_arguments(e, &q, off + f->off, what, n, tok); continue; }
            uint32_t inside = 0;   // looked at only if the elements have such members
            Buf unused{};
            Buf* was = o;
            o = &unused;
            kernel_arguments(e, &q, 0, 0, inside, tok);
            o = was;
            if (!inside) continue;
            if (f->t->base->k == TY_ARRAY || many > 64) { fail(tok, "too many accessors in an array:", f->name); return; }
            for (uint64_t k = 0; k < many; k++) {
                Place item{};
                item.k = PL_ITEM; item.up = &q; item.i = k;
                kernel_arguments(e, &item, off + f->off + k * size_of(e), what, n, tok);
            }
        }
    }
    __device__ bool no_object(Func* f) { return no_argument(f->t->args[0]); }
    __device__ __noinline__ void kernel_descriptions() {
        if (!kernels.n || bad()) return;
        o = &text_vars;
        for (uint32_t i = 0; i < kernels.n && !bad(); i++) {
            Func* f = kernels.p[i];
            Type* t = f->t->args[0];
            const uint32_t tok = t->cls->closure ? t->cls->tok : f->tok;
            if (by_pointer(t)) { fail(tok, "the object of a kernel has to be copied like bytes, so it cannot have members with copy constructors or destructors:", t->cls->name); return; }
            w("static const unsigned long _args"); wu(f->kernel); w("[]={");
            uint32_t n = 0;
            kernel_arguments(t, nullptr, 0, 0, n, tok);
            w("0};\nstatic const struct _kernel "); wn(kernel_name(f)); w("[1]={{\""); wn(function_name(f, false)); w("\",_module"); wu(f->kernel);
            w(",sizeof _module"); wu(f->kernel); wc(','); wu(no_object(f) ? 0 : size_of(t)); wc(','); wu(n); w(",_args"); wu(f->kernel); w("}};\n");
        }
    }
    __device__ __noinline__ void write_kernel(Func* f, KernelText& to) {
        era++;
        text_types = text_protos = text_vars = text_code = text_start = Buf{};
        startup = uses_atexit = uses_guard = false;
        addressed.n = 0; file_asm.n = 0; writing = nullptr;
        use(f);
        write_wanted();
        if (bad()) return;
        Type* t = f->t->args[0];
        Buf entry{};
        o = &entry;
        w("__attribute__((__cl_kernel)) void "); wn(function_name(f, false)); wc('(');
        const bool none = no_object(f);
        if (none) w("void");
        else {
            need_type(t, true);
            type(t); w(" _k");
            uint32_t n = 0;
            kernel_arguments(t, nullptr, 0, 1, n, f->tok);
        }
        w("){\n");
        if (!none) {
            type(t); w(" _t0=_k;\n");
            Place at{};
            at.k = PL_TEMP;
            uint32_t n = 0;
            kernel_arguments(t, &at, 0, 2, n, f->tok);
        }
        wn(link_name(f)); w(none ? "();}\n" : "(_t0);}\n");
        if (startup && !bad()) fail(f->tok, "a kernel can use only variables that are constant");
        Buf all{};
        o = &all;
        ws(text_types.p, (uint32_t)text_types.n);
        ws(text_protos.p, (uint32_t)text_protos.n);
        ws(text_vars.p, (uint32_t)text_vars.n);
        ws(text_code.p, (uint32_t)text_code.n);
        ws(entry.p, (uint32_t)entry.n);
        to.out = (uint64_t)(all.p - mem); to.out_len = all.n;
        to.at = toks[t->cls->closure || t->cls->tok ? t->cls->tok : f->tok].off;
    }
    __device__ __noinline__ void write_kernels() {
        if (!kernels.n || bad()) return;
        KernelText* k = make<KernelText>(kernels.n);
        if (!k) return;
        device = true;
        no_exceptions = true;
        for (uint32_t i = 0; i < kernels.n && !bad(); i++) write_kernel(kernels.p[i], k[i]);
        res->kernels = (uint64_t)((char*)k - mem);
        res->num_kernels = kernels.n;
    }
