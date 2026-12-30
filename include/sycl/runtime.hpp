// The runtime: OpenCL by dlopen, or this processor. Part of <sycl/sycl.hpp>. Everything here is for one host thread at a time.
#ifndef _GPUCC_SYCL_RUNTIME
#define _GPUCC_SYCL_RUNTIME

extern "C" void __gpucc_sycl_switch(void** from, void* to);
asm(".pushsection .text\n.weak __gpucc_sycl_switch\n.type __gpucc_sycl_switch,@function\n__gpucc_sycl_switch:\n"
    "pushq %rbp\npushq %rbx\npushq %r12\npushq %r13\npushq %r14\npushq %r15\nmovq %rsp,(%rdi)\nmovq %rsi,%rsp\n"
    "popq %r15\npopq %r14\npopq %r13\npopq %r12\npopq %rbx\npopq %rbp\nret\n.size __gpucc_sycl_switch,.-__gpucc_sycl_switch\n.popsection\n");

namespace sycl {
enum class errc : unsigned {
    success = 0, runtime, kernel, accessor, nd_range, event, kernel_argument, build, invalid, memory_allocation, platform, profiling, feature_not_supported, kernel_not_supported, backend_mismatch
};
class exception : public std::exception {
    errc why;
    char text[256];
public:
    exception(errc c, const char* s = "", int cl = 0) : why(c) { if (cl) snprintf(text, sizeof text, "%s (OpenCL error %d)", s, cl); else snprintf(text, sizeof text, "%s", s); }
    exception(errc c, const std::string& s) : why(c) { snprintf(text, sizeof text, "%s", s.c_str()); }
    errc code() const noexcept { return why; }
    const char* what() const noexcept override { return text; }
};
struct exception_list {};
using async_handler = void (*)(exception_list);

namespace detail {
// What the address of a function with __attribute__((gpucc_kernel)) points to. `arg`: pairs of the offset of a pointer in the
// object of the kernel and its memory, 1 for global and 2 for local
struct _kernel { const char* name; const unsigned* module; unsigned long module_size, object_size, args; const unsigned long* arg; };
struct opencl {
    int   (*clGetPlatformIDs)(unsigned, void**, unsigned*);
    int   (*clGetPlatformInfo)(void*, unsigned, size_t, void*, size_t*);
    int   (*clGetDeviceIDs)(void*, unsigned long, unsigned, void**, unsigned*);
    int   (*clGetDeviceInfo)(void*, unsigned, size_t, void*, size_t*);
    void* (*clCreateContext)(const long*, unsigned, void* const*, void*, void*, int*);
    void* (*clCreateCommandQueue)(void*, void*, unsigned long, int*);
    void* (*clCreateBuffer)(void*, unsigned long, size_t, void*, int*);
    int   (*clReleaseMemObject)(void*);
    void* (*clCreateProgramWithIL)(void*, const void*, size_t, int*);
    int   (*clBuildProgram)(void*, unsigned, void* const*, const char*, void*, void*);
    int   (*clGetProgramBuildInfo)(void*, void*, unsigned, size_t, void*, size_t*);
    void* (*clCreateKernel)(void*, const char*, int*);
    int   (*clSetKernelArg)(void*, unsigned, size_t, const void*);
    int   (*clSetKernelExecInfo)(void*, unsigned, size_t, const void*);
    int   (*clEnqueueNDRangeKernel)(void*, void*, unsigned, const size_t*, const size_t*, const size_t*, unsigned, void* const*, void**);
    int   (*clEnqueueReadBuffer)(void*, void*, unsigned, size_t, size_t, void*, unsigned, void* const*, void**);
    int   (*clEnqueueWriteBuffer)(void*, void*, unsigned, size_t, size_t, const void*, unsigned, void* const*, void**);
    void* (*clSVMAlloc)(void*, unsigned long, size_t, unsigned);
    void  (*clSVMFree)(void*, void*);
    int   (*clEnqueueSVMMap)(void*, unsigned, unsigned long, void*, size_t, unsigned, void* const*, void**);
    int   (*clEnqueueSVMUnmap)(void*, void*, unsigned, void* const*, void**);
    int   (*clWaitForEvents)(unsigned, void* const*);
    int   (*clRetainEvent)(void*);
    int   (*clReleaseEvent)(void*);
    int   (*clReleaseCommandQueue)(void*);
    int   (*clFlush)(void*);
    int   (*clFinish)(void*);
};
inline opencl cl;

// A pointer into the memory of malloc_shared and so on. `kind`: 0 host, 1 device, 2 shared
struct usm { void* p; size_t n; int kind; usm* next; };
struct loaded { const _kernel* d; void* kernel; loaded* next; };
struct device_impl {
    int      kind;                 // 0 this processor, 1 GPU, 2 CPU, 3 accelerator, in OpenCL
    void    *platform, *id, *context, *queue;   // the queue is for copies
    bool     fp64, svm;
    char     name[128];
    usm*     memory;
    loaded*  kernels;
    device_impl* next;
};

inline void check(int e, const char* what, errc c = errc::runtime) { if (e) throw exception(c, what, e); }
inline bool same_letters(const char* text, const char* part) {   // is `part` in the text?
    for (; *text; text++) {
        size_t i = 0;
        while (part[i] && tolower((unsigned char)text[i]) == tolower((unsigned char)part[i])) i++;
        if (!part[i]) return true;
    }
    return false;
}
inline bool load_opencl() {
    const char* own = getenv("GPUCC_OPENCL");
    void* lib = dlopen(own ? own : "libOpenCL.so.1", RTLD_NOW);
    if (!lib && !own) lib = dlopen("libOpenCL.so", RTLD_NOW);
    if (!lib) return false;
    static const char* const names[] = {"clGetPlatformIDs", "clGetPlatformInfo", "clGetDeviceIDs", "clGetDeviceInfo", "clCreateContext", "clCreateCommandQueue", "clCreateBuffer", "clReleaseMemObject",
        "clCreateProgramWithIL", "clBuildProgram", "clGetProgramBuildInfo", "clCreateKernel", "clSetKernelArg", "clSetKernelExecInfo", "clEnqueueNDRangeKernel", "clEnqueueReadBuffer", "clEnqueueWriteBuffer",
        "clSVMAlloc", "clSVMFree", "clEnqueueSVMMap", "clEnqueueSVMUnmap", "clWaitForEvents", "clRetainEvent", "clReleaseEvent", "clReleaseCommandQueue", "clFlush", "clFinish"};
    static_assert(sizeof names == sizeof(opencl), "one name for each function");
    void** to = (void**)(void*)&cl;
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) if (!(to[i] = dlsym(lib, names[i]))) return false;
    return true;
}
template <class T> T device_number(void* id, unsigned what) { T v = 0; return cl.clGetDeviceInfo(id, what, sizeof v, &v, nullptr) ? T(0) : v; }

// All devices that can run the kernels: those of OpenCL that take SPIR-V, and at the end this processor.
inline device_impl* find_devices() {
    device_impl *first = nullptr, **last = &first;
    const char* want = getenv("GPUCC_SYCL");
    if (want && !*want) want = nullptr;
    const bool only_host = want && !strcmp(want, "host");
    const int only = !want ? 0 : !strcmp(want, "gpu") ? 1 : !strcmp(want, "cpu") ? 2 : 0;
    void* platforms[16];
    unsigned np = 0;
    if (!only_host && load_opencl() && cl.clGetPlatformIDs(16, platforms, &np)) np = 0;
    for (unsigned i = 0; i < np && i < 16; i++) {
        void* ids[16];
        unsigned nd = 0;
        if (cl.clGetDeviceIDs(platforms[i], 0xFFFFFFFFul, 16, ids, &nd)) continue;
        for (unsigned j = 0; j < nd && j < 16; j++) {
            char il[256];
            il[0] = 0;
            if (cl.clGetDeviceInfo(ids[j], 0x105B, sizeof il, il, nullptr) || !strstr(il, "SPIR-V")) continue;   // CL_DEVICE_IL_VERSION
            const unsigned long type = device_number<unsigned long>(ids[j], 0x1000);
            device_impl* d = new device_impl();
            d->kind = type & 4 ? 1 : type & 2 ? 2 : 3;
            d->platform = platforms[i]; d->id = ids[j];
            d->fp64 = device_number<unsigned long>(ids[j], 0x1032) != 0;
            d->svm = device_number<unsigned long>(ids[j], 0x1053) & 1;
            cl.clGetDeviceInfo(ids[j], 0x102B, sizeof d->name, d->name, nullptr);
            if (want && (only ? d->kind != only : !same_letters(d->name, want))) { delete d; continue; }
            *last = d; last = &d->next;
        }
    }
    if (want && !only_host && !first) {
        char text[200];
        snprintf(text, sizeof text, "GPUCC_SYCL=%.100s: no such device takes SPIR-V", want);
        throw exception(errc::runtime, text);
    }
    if (!want || only_host) {
        device_impl* d = new device_impl();
        d->fp64 = d->svm = true;
        strcpy(d->name, "gpucc host device");
        *last = d;
    }
    return first;
}
inline device_impl* devices() { static device_impl* first = find_devices(); return first; }

inline void open(device_impl* d) {
    if (!d->kind || d->context) return;
    int e = 0;
    void* c = cl.clCreateContext(nullptr, 1, &d->id, nullptr, nullptr, &e);
    check(e, "no context for the device");
    d->queue = cl.clCreateCommandQueue(c, d->id, 0, &e);
    check(e, "no command queue");
    d->context = c;
}
inline void* kernel_of(device_impl* d, const _kernel* k) {
    for (loaded* l = d->kernels; l; l = l->next) if (l->d == k) return l->kernel;
    int e = 0;
    void* p = cl.clCreateProgramWithIL(d->context, k->module, k->module_size, &e);
    check(e, "the driver does not take the SPIR-V of a kernel", errc::build);
    e = cl.clBuildProgram(p, 1, &d->id, "", nullptr, nullptr);
    if (e) {
        char log[180];
        log[0] = 0;
        cl.clGetProgramBuildInfo(p, d->id, 0x1183, sizeof log, log, nullptr);
        char text[250];
        snprintf(text, sizeof text, "a kernel cannot be built: %s", log);
        throw exception(errc::build, text, e);
    }
    loaded* l = new loaded();
    l->d = k; l->next = d->kernels;
    l->kernel = cl.clCreateKernel(p, k->name, &e);
    check(e, "the driver does not find a kernel in its SPIR-V", errc::kernel);
    d->kernels = l;
    return l->kernel;
}

struct event_ref {   // a cl_event, or none if there is nothing to wait for
    void* e = nullptr;
    event_ref() {}
    event_ref(const event_ref& o) : e(o.e) { if (e) cl.clRetainEvent(e); }
    event_ref& operator=(const event_ref& o) { if (o.e) cl.clRetainEvent(o.e); drop(); e = o.e; return *this; }
    ~event_ref() { drop(); }
    void drop() { if (e) cl.clReleaseEvent(e); e = nullptr; }
    void wait() { if (e) check(cl.clWaitForEvents(1, &e), "a kernel failed"); }
};

struct buffer_impl {
    int          refs = 1;
    char*        host = nullptr;
    size_t       bytes = 0;
    bool         own = false, host_ok = true, dev_ok = false, back = true;
    void*        to = nullptr;     // set_final_data
    device_impl* dev = nullptr;
    void*        mem = nullptr;
    event_ref    last;             // the last kernel that uses it
    void to_host(bool writes) {
        if (!host_ok) {
            check(cl.clEnqueueReadBuffer(dev->queue, mem, 1, 0, bytes, host, last.e ? 1 : 0, last.e ? &last.e : nullptr, nullptr), "a buffer cannot be read");
            host_ok = true;
        }
        if (writes) dev_ok = false;
    }
    void* to_device(device_impl* d, bool reads, bool writes) {
        if (!d->kind) { to_host(writes); return host; }
        if (mem && dev != d) { to_host(false); cl.clReleaseMemObject(mem); mem = nullptr; dev_ok = false; last.drop(); }
        if (!mem) {
            int e = 0;
            mem = cl.clCreateBuffer(d->context, 1, bytes ? bytes : 1, nullptr, &e);
            check(e, "no memory for a buffer", errc::memory_allocation);
            dev = d;
        }
        if (!dev_ok && reads && bytes) check(cl.clEnqueueWriteBuffer(d->queue, mem, 1, 0, bytes, host, last.e ? 1 : 0, last.e ? &last.e : nullptr, nullptr), "a buffer cannot be written");
        dev_ok = true;
        if (writes) host_ok = false;
        return mem;
    }
    ~buffer_impl() {
        if (back && (!own || to) && !host_ok) cl.clEnqueueReadBuffer(dev->queue, mem, 1, 0, bytes, host, last.e ? 1 : 0, last.e ? &last.e : nullptr, nullptr);
        if (back && to && to != host) memcpy(to, host, bytes);
        if (mem) cl.clReleaseMemObject(mem);
        if (own) ::free(host);
    }
    static void release(buffer_impl* b) { if (b && --b->refs == 0) delete b; }
};

struct queue_impl {
    int          refs = 1;
    device_impl* dev;
    void*        q = nullptr;
    bool         in_order;
    queue_impl(device_impl* d, bool o) : dev(d), in_order(o) {
        open(d);
        int e = 0;
        if (d->kind) q = cl.clCreateCommandQueue(d->context, d->id, 0, &e);   // its commands run in their order, which SYCL allows
        check(e, "no command queue");
    }
    ~queue_impl() { if (q) { cl.clFinish(q); cl.clReleaseCommandQueue(q); } }
    void finish() { if (q) check(cl.clFinish(q), "a kernel failed"); }
};

inline usm* find_usm(device_impl* d, const void* p) {
    for (usm* u = d->memory; u; u = u->next) if ((const char*)p >= (const char*)u->p && (const char*)p < (const char*)u->p + u->n) return u;
    return nullptr;
}
inline void* allocate(device_impl* d, size_t n, size_t align, int kind) {
    if (!n) return nullptr;
    void* p = nullptr;
    if (!d->kind) return posix_memalign(&p, align < 64 ? 64 : align, n) ? nullptr : p;
    open(d);
    if (!d->svm) throw exception(errc::feature_not_supported, "this device shares no memory with the program");
    p = cl.clSVMAlloc(d->context, 1, n, (unsigned)align);
    if (!p) return nullptr;
    if (kind != 1 && cl.clEnqueueSVMMap(d->queue, 1, 3, p, n, 0, nullptr, nullptr)) { cl.clSVMFree(d->context, p); return nullptr; }
    usm* u = new usm();
    u->p = p; u->n = n; u->kind = kind; u->next = d->memory;
    d->memory = u;
    return p;
}
inline void release(device_impl* d, void* p) {
    if (!d->kind) { ::free(p); return; }
    for (usm** u = &d->memory; *u; u = &(*u)->next) {
        if ((*u)->p != p) continue;
        usm* gone = *u;
        *u = gone->next;
        cl.clFinish(d->queue);
        cl.clSVMFree(d->context, p);
        delete gone;
        return;
    }
}
// Memory of the device that the program itself reads or writes for a moment
struct opened {
    device_impl* d;
    usm* u;
    opened(device_impl* dev, const void* p) : d(dev), u(dev->kind ? find_usm(dev, p) : nullptr) {
        if (u && u->kind != 1) u = nullptr;
        if (u) check(cl.clEnqueueSVMMap(d->queue, 1, 3, u->p, u->n, 0, nullptr, nullptr), "memory of the device cannot be reached");
    }
    ~opened() { if (u) { cl.clEnqueueSVMUnmap(d->queue, u->p, 0, nullptr, nullptr); cl.clFinish(d->queue); } }
};

// Starts a kernel in OpenCL. Its object holds the cl_mem of an accessor, or the size of a local one, where its pointer is.
inline event_ref start(queue_impl* q, const _kernel* k, const void* object, int dims, const size_t* global, const size_t* local, void* const* deps, unsigned ndeps) {
    device_impl* d = q->dev;
    void* kernel = kernel_of(d, k);
    if (k->object_size) check(cl.clSetKernelArg(kernel, 0, k->object_size, object), "the object of a kernel does not fit", errc::kernel_argument);
    for (unsigned i = 0; i < k->args; i++) {
        void* const* at = (void* const*)(const void*)((const char*)object + k->arg[2 * i]);
        const int e = k->arg[2 * i + 1] == 2 ? cl.clSetKernelArg(kernel, i + 1, (size_t)*at, nullptr) : cl.clSetKernelArg(kernel, i + 1, sizeof(void*), at);
        check(e, "an accessor of a kernel does not fit", errc::kernel_argument);
    }
    bool shared = false;
    size_t n = 0;
    for (usm* u = d->memory; u; u = u->next) n++;
    if (n) {
        void** all = new void*[n];
        n = 0;
        for (usm* u = d->memory; u; u = u->next) { all[n++] = u->p; if (u->kind != 1) { shared = true; cl.clEnqueueSVMUnmap(d->queue, u->p, 0, nullptr, nullptr); } }
        const int e = cl.clSetKernelExecInfo(kernel, 0x11B6, n * sizeof(void*), all);
        delete[] all;
        cl.clFinish(d->queue);
        check(e, "the driver refuses the shared memory");
    }
    size_t g[3] = {1, 1, 1}, l[3] = {1, 1, 1};
    for (int i = 0; i < dims; i++) { g[i] = global[dims - 1 - i]; if (local) l[i] = local[dims - 1 - i]; }
    event_ref r;
    const int e = cl.clEnqueueNDRangeKernel(q->q, kernel, dims, nullptr, g, local ? l : nullptr, ndeps, ndeps ? deps : nullptr, &r.e);
    if (!e) cl.clFlush(q->q);
    if (shared) {   // the program may use this memory as soon as the kernel is ready
        const int f = cl.clFinish(q->q);
        for (usm* u = d->memory; u; u = u->next) if (u->kind != 1) cl.clEnqueueSVMMap(d->queue, 1, 3, u->p, u->n, 0, nullptr, nullptr);
        check(e ? 0 : f, "a kernel failed");
    }
    check(e, "a kernel cannot start", e == -54 || e == -55 || e == -63 ? errc::nd_range : errc::runtime);
    return r;
}

// ---- the items of a group on this processor. One stack runs item after item; an item that waits at a barrier keeps its stack.
struct fibers {
    static constexpr size_t STACK = 256 << 10;
    void*  main_sp;
    char** stacks;
    void** sp;
    bool*  waits;
    size_t cap, used, now, next, count;
    void (*body)(void*, size_t);
    void*  with;
};
inline fibers& group_now() { static fibers f; return f; }
inline void host_barrier() {
    fibers& f = group_now();
    f.waits[f.now] = true;
    __gpucc_sycl_switch(&f.sp[f.now], f.main_sp);
}
inline void fiber_main() {
    fibers& f = group_now();
    while (f.next < f.count) f.body(f.with, f.next++);
    f.waits[f.now] = false;
    __gpucc_sycl_switch(&f.sp[f.now], f.main_sp);
}
inline void run_group(size_t n, void (*body)(void*, size_t), void* with) {
    fibers& f = group_now();
    if (f.cap < n) {
        char** s = new char*[n];
        for (size_t i = 0; i < n; i++) s[i] = i < f.cap ? f.stacks[i] : nullptr;
        delete[] f.stacks; delete[] f.sp; delete[] f.waits;
        f.stacks = s; f.sp = new void*[n]; f.waits = new bool[n]; f.cap = n;
    }
    f.count = n; f.next = 0; f.used = 0; f.body = body; f.with = with;
    while (f.next < n) {
        const size_t i = f.used++;
        if (!f.stacks[i] && !(f.stacks[i] = (char*)malloc(fibers::STACK))) throw exception(errc::memory_allocation, "no memory for the stacks of a group");
        void** top = (void**)(((size_t)f.stacks[i] + fibers::STACK) & ~(size_t)15) - 1;
        *top = nullptr;
        *--top = (void*)fiber_main;
        for (int r = 0; r < 6; r++) *--top = nullptr;
        f.now = i;
        __gpucc_sycl_switch(&f.main_sp, top);
    }
    for (bool any = true; any;) {   // from barrier to barrier
        any = false;
        for (size_t i = 0; i < f.used; i++) if (f.waits[i]) { any = true; f.now = i; __gpucc_sycl_switch(&f.main_sp, f.sp[i]); }
    }
}
}
}
#endif
