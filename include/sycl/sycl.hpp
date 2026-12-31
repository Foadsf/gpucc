// SYCL 2020 for gpucc: the part that docs/sycl.md lists. Kernels are SPIR-V inside the program; the rest is in these headers.
#ifndef _GPUCC_SYCL
#define _GPUCC_SYCL
#ifndef __GPUCC__
#error "this <sycl/sycl.hpp> belongs to gpucc"
#endif
#define SYCL_LANGUAGE_VERSION 202012L
#define SYCL_IMPLEMENTATION_GPUCC 1
#define SYCL_EXTERNAL

#include <cctype>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <exception>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

#include <sycl/ranges.hpp>
#include <sycl/runtime.hpp>
#include <sycl/math.hpp>

namespace sycl {
template <class To, class From> To bit_cast(const From& v) {
    static_assert(sizeof(To) == sizeof(From), "both types need one size");
    union { From f; To t; } u;
    u.f = v;
    return u.t;
}
// ---- devices
enum class aspect { cpu, gpu, accelerator, custom, emulated, host_debuggable, fp16, fp64, atomic64, image, online_compiler, online_linker, queue_profiling,
    usm_device_allocations, usm_host_allocations, usm_atomic_host_allocations, usm_shared_allocations, usm_atomic_shared_allocations, usm_system_allocations };
enum class backend { opencl, host };
namespace info {
enum class device_type { cpu, gpu, accelerator, custom, automatic, host, all };
namespace device {
#define _GPUCC_SYCL_INFO(name, type, number, value) struct name { using return_type = type; static constexpr unsigned cl = number; static type host() { return value; } }
_GPUCC_SYCL_INFO(name, std::string, 0x102B, "gpucc host device");
_GPUCC_SYCL_INFO(vendor, std::string, 0x102C, "gpucc");
_GPUCC_SYCL_INFO(version, std::string, 0x102F, "1");
_GPUCC_SYCL_INFO(driver_version, std::string, 0x102D, "1");
_GPUCC_SYCL_INFO(vendor_id, unsigned, 0x1001, 0);
_GPUCC_SYCL_INFO(max_compute_units, unsigned, 0x1002, 1);
_GPUCC_SYCL_INFO(max_work_item_dimensions, unsigned, 0x1003, 3);
_GPUCC_SYCL_INFO(max_work_group_size, size_t, 0x1004, 4096);
_GPUCC_SYCL_INFO(max_clock_frequency, unsigned, 0x100C, 0);
_GPUCC_SYCL_INFO(max_mem_alloc_size, uint64_t, 0x1010, (uint64_t)1 << 40);
_GPUCC_SYCL_INFO(global_mem_size, uint64_t, 0x101F, (uint64_t)1 << 40);
_GPUCC_SYCL_INFO(local_mem_size, uint64_t, 0x1023, (uint64_t)1 << 30);
#undef _GPUCC_SYCL_INFO
struct device_type { using return_type = info::device_type; };
}
namespace platform {
struct name { using return_type = std::string; static constexpr unsigned cl = 0x0902; };
struct vendor { using return_type = std::string; static constexpr unsigned cl = 0x0903; };
struct version { using return_type = std::string; static constexpr unsigned cl = 0x0901; };
}
}
class platform;
class device {
    detail::device_impl* d;
    friend class platform; friend class context; friend class queue;
    friend void* detail_allocate(const device&, size_t, size_t, int);
    friend void detail_release(const device&, void*);
    explicit device(detail::device_impl* x) : d(x) {}
public:
    device() : d(detail::devices()) { choose(default_score); }
    template <class S, class = std::enable_if_t<std::is_invocable_v<const S&, const device&>>> explicit device(const S& selector) : d(nullptr) { choose(selector); }
    static int default_score(const device& x) { return x.d->kind == 1 ? 3 : x.d->kind == 0 ? 2 : 1; }
    template <class S> void choose(const S& selector) {
        int best = -1;
        d = nullptr;
        for (detail::device_impl* i = detail::devices(); i; i = i->next) {
            const int score = selector(device(i));
            if (score > best) { best = score; d = i; }
        }
        if (!d) throw exception(errc::runtime, "no device fits the selector");
    }
    friend bool operator==(const device& a, const device& b) { return a.d == b.d; }
    friend bool operator!=(const device& a, const device& b) { return a.d != b.d; }
    bool is_cpu() const { return d->kind == 2 || d->kind == 0; }
    bool is_gpu() const { return d->kind == 1; }
    bool is_accelerator() const { return d->kind == 3; }
    backend get_backend() const { return d->kind ? backend::opencl : backend::host; }
    bool has(aspect a) const {
        switch (a) {
            case aspect::cpu: return is_cpu();
            case aspect::gpu: return is_gpu();
            case aspect::accelerator: return is_accelerator();
            case aspect::fp64: return d->fp64;
            case aspect::usm_device_allocations: case aspect::usm_host_allocations: case aspect::usm_shared_allocations: return d->svm;
            case aspect::usm_system_allocations: case aspect::host_debuggable: return d->kind == 0;
            case aspect::online_compiler: case aspect::online_linker: return d->kind != 0;
            default: return false;
        }
    }
    platform get_platform() const;
    template <class P> typename P::return_type get_info() const {
        using T = typename P::return_type;
        if constexpr (std::is_same_v<T, info::device_type>) return is_gpu() ? info::device_type::gpu : is_cpu() ? info::device_type::cpu : info::device_type::accelerator;
        else if constexpr (std::is_same_v<T, std::string>) {
            if (!d->kind) return P::host();
            char text[256];
            text[0] = 0;
            detail::cl.clGetDeviceInfo(d->id, P::cl, sizeof text, text, nullptr);
            return std::string(text);
        } else return d->kind ? detail::device_number<T>(d->id, P::cl) : P::host();
    }
    static std::vector<device> get_devices(info::device_type t = info::device_type::all) {
        std::vector<device> l;
        for (detail::device_impl* i = detail::devices(); i; i = i->next) {
            const device x(i);
            if (t == info::device_type::all || t == x.get_info<info::device::device_type>()) l.push_back(x);
        }
        return l;
    }
};
class platform {
    device first;
    friend class device;
    explicit platform(const device& d) : first(d) {}
public:
    platform() {}
    friend bool operator==(const platform& a, const platform& b) { return a.first.d->platform == b.first.d->platform; }
    friend bool operator!=(const platform& a, const platform& b) { return !(a == b); }
    backend get_backend() const { return first.get_backend(); }
    std::vector<device> get_devices(info::device_type t = info::device_type::all) const {
        std::vector<device> l, all = device::get_devices(t);
        for (size_t i = 0; i < all.size(); i++) if (all[i].d->platform == first.d->platform) l.push_back(all[i]);
        return l;
    }
    static std::vector<platform> get_platforms() {
        std::vector<platform> l;
        for (detail::device_impl* i = detail::devices(); i; i = i->next) {
            const platform p{device(i)};
            bool known = false;
            for (size_t k = 0; k < l.size(); k++) known = known || l[k] == p;
            if (!known) l.push_back(p);
        }
        return l;
    }
    template <class P> std::string get_info() const {
        if (!first.d->kind) return "gpucc host platform";
        char text[256];
        text[0] = 0;
        detail::cl.clGetPlatformInfo(first.d->platform, P::cl, sizeof text, text, nullptr);
        return std::string(text);
    }
};
inline platform device::get_platform() const { return platform(*this); }
class context {
    device d;
public:
    context() {}
    explicit context(const device& x) : d(x) {}
    std::vector<device> get_devices() const { std::vector<device> l; l.push_back(d); return l; }
    platform get_platform() const { return d.get_platform(); }
    backend get_backend() const { return d.get_backend(); }
};

struct default_selector { int operator()(const device& d) const { return device::default_score(d); } };
struct gpu_selector { int operator()(const device& d) const { return d.is_gpu() ? 1 : -1; } };
struct cpu_selector { int operator()(const device& d) const { return d.is_cpu() ? 1 : -1; } };
struct accelerator_selector { int operator()(const device& d) const { return d.is_accelerator() ? 1 : -1; } };
inline constexpr default_selector default_selector_v{};
inline constexpr gpu_selector gpu_selector_v{};
inline constexpr cpu_selector cpu_selector_v{};
inline constexpr accelerator_selector accelerator_selector_v{};

namespace detail { struct property { unsigned bit; constexpr property(unsigned b) : bit(b) {} }; }
namespace property {
struct no_init : detail::property { constexpr no_init() : detail::property(1) {} };
namespace queue {
struct in_order : detail::property { constexpr in_order() : detail::property(2) {} };
struct enable_profiling : detail::property { constexpr enable_profiling() : detail::property(4) {} };
}
namespace buffer { struct use_host_ptr : detail::property { constexpr use_host_ptr() : detail::property(8) {} }; }
}
class property_list {
    unsigned bits;
public:
    property_list() : bits(0) {}
    property_list(detail::property a) : bits(a.bit) {}
    property_list(detail::property a, detail::property b) : bits(a.bit | b.bit) {}
    property_list(detail::property a, detail::property b, detail::property c) : bits(a.bit | b.bit | c.bit) {}
    bool has_bit(unsigned b) const { return bits & b; }
};
inline constexpr property::no_init no_init{};

// ---- buffers and accessors
enum class access_mode { read, write, read_write, discard_write, discard_read_write, atomic };
enum class target { device, host_task, constant_buffer, local, host_buffer, global_buffer = device };
namespace access {
using mode = access_mode;
using target = sycl::target;
enum class placeholder { false_t, true_t };
}
template <access_mode M> struct mode_tag_t {};
template <access_mode M, target T> struct mode_target_tag_t {};
inline constexpr mode_tag_t<access_mode::read> read_only{};
inline constexpr mode_tag_t<access_mode::read_write> read_write{};
inline constexpr mode_tag_t<access_mode::write> write_only{};

class handler;
template <class T, int D = 1, access_mode M = std::is_const<T>::value ? access_mode::read : access_mode::read_write, target G = target::device, access::placeholder P = access::placeholder::false_t> class accessor;
template <class T, int D = 1, access_mode M = std::is_const<T>::value ? access_mode::read : access_mode::read_write> class host_accessor;

template <class T, int D = 1, class A = void> class buffer {
    static_assert(std::is_trivially_copyable<T>::value, "the elements of a buffer are copied to the device as bytes");
    detail::buffer_impl* b;
    range<D> r;
    template <class T2, int D2, access_mode M2, target G2, access::placeholder P2> friend class accessor;
    template <class T2, int D2, access_mode M2> friend class host_accessor;
    void make(const T* data, bool own) {
        b = new detail::buffer_impl();
        b->bytes = r.size() * sizeof(T);
        b->own = own;
        if (!own) { b->host = (char*)(void*)const_cast<T*>(data); return; }
        b->host = (char*)malloc(b->bytes ? b->bytes : 1);
        if (!b->host) throw exception(errc::memory_allocation, "no memory for a buffer");
        if (data) memcpy(b->host, data, b->bytes);
    }
public:
    using value_type = T;
    using reference = T&;
    static constexpr int dimensions = D;
    explicit buffer(const range<D>& n, const property_list& = {}) : r(n) { make(nullptr, true); }
    buffer(T* data, const range<D>& n, const property_list& = {}) : r(n) { make(data, false); }
    buffer(const T* data, const range<D>& n, const property_list& = {}) : r(n) { make(data, true); }
    // a container: its elements are changed when the buffer ends, unless they are const
    template <class C, int N = D, class E = decltype(std::declval<C&>().data()), class = std::enable_if_t<N == 1>> buffer(C& c, const property_list& = {}) : r(c.size()) { make(c.data(), std::is_const<std::remove_pointer_t<E>>::value); }
    template <int N = D, class = std::enable_if_t<N == 1>> buffer(const T* first, const T* last, const property_list& = {}) : r((size_t)(last - first)) { make(first, true); }
    buffer(const buffer& o) : b(o.b), r(o.r) { b->refs++; }
    buffer& operator=(const buffer& o) { o.b->refs++; detail::buffer_impl::release(b); b = o.b; r = o.r; return *this; }
    ~buffer() { detail::buffer_impl::release(b); }
    friend bool operator==(const buffer& a, const buffer& c) { return a.b == c.b; }
    range<D> get_range() const { return r; }
    size_t size() const { return r.size(); }
    size_t get_count() const { return r.size(); }
    size_t byte_size() const { return b->bytes; }
    size_t get_size() const { return b->bytes; }
    bool is_sub_buffer() const { return false; }
    void set_final_data(T* p) { b->to = p; b->back = true; if (!p) b->back = false; }
    void set_final_data(decltype(nullptr)) { b->back = false; }
    void set_write_back(bool yes = true) { b->back = yes; }
    template <access_mode M, target G = target::device> accessor<T, D, M, G> get_access(handler& h) { return accessor<T, D, M, G>(*this, h); }
    template <access_mode M> host_accessor<T, D, M> get_access() { return host_accessor<T, D, M>(*this); }
    template <class Tag = mode_tag_t<access_mode::read_write>> auto get_host_access(Tag t = {}) { return host_accessor(*this, t); }
};
template <class T, int D> buffer(T*, range<D>) -> buffer<T, D>;
template <class T, int D> buffer(const T*, range<D>) -> buffer<T, D>;
template <class T, int D> buffer(T*, range<D>, const property_list&) -> buffer<T, D>;
template <class T, int D> buffer(const T*, range<D>, const property_list&) -> buffer<T, D>;
template <class C, class T = typename C::value_type> buffer(C&) -> buffer<std::remove_const_t<T>, 1>;
template <class C, class T = typename C::value_type> buffer(C&, const property_list&) -> buffer<std::remove_const_t<T>, 1>;

class event {
    detail::event_ref e;
    friend class handler; friend class queue;
public:
    event() {}
    void wait() { e.wait(); }
    void wait_and_throw() { e.wait(); }
    static void wait(const std::vector<event>& l) { for (size_t i = 0; i < l.size(); i++) { event x = l[i]; x.wait(); } }
    static void wait_and_throw(const std::vector<event>& l) { wait(l); }
    friend bool operator==(const event& a, const event& b) { return a.e.e == b.e.e; }
    friend bool operator!=(const event& a, const event& b) { return a.e.e != b.e.e; }
};

namespace detail {
template <class T, access_mode M> using element = std::conditional_t<M == access_mode::read, const T, T>;
// a[i] of two or three dimensions: the first index. Local memory has a type of its own, because a member of a class can
// point into one kind of memory only.
template <class T, int D, int Left, bool Local = false> struct partial;
template <class T, int D, bool Local> struct partial<T, D, 1, Local> {
    T* p; range<D> all; size_t at;
    T& operator[](size_t i) const { return p[at * all[D - 1] + i]; }
};
template <class T, bool Local> struct partial<T, 3, 2, Local> {
    T* p; range<3> all; size_t at;
    partial<T, 3, 1, Local> operator[](size_t i) const { return partial<T, 3, 1, Local>{p, all, at * all[1] + i}; }
};
// The kernel functions
template <class F> __attribute__((gpucc_kernel)) void kernel_single(F f) { f(); }
template <class F, int D> __attribute__((gpucc_kernel)) void kernel_range(F f) { f(maker::device_item<D>()); }
template <class F, int D> __attribute__((gpucc_kernel)) void kernel_nd_range(F f) { f(maker::device_nd_item<D>()); }
template <class F, int D> struct group_run { F* f; id<D> g; range<D> all, local, groups; };
template <class F, int D> void one_item(void* with, size_t i) {
    group_run<F, D>& r = *(group_run<F, D>*)with;
    const id<D> l = from_linear(i, r.local);
    F own = *r.f;   // each item has its own copy, as in the kernel
    own(maker::make_nd_item<D>(r.g * r.local + l, l, r.g, r.all, r.local, r.groups));
}
}

class handler {
    detail::queue_impl* q;
    struct use { detail::buffer_impl* b; use* next; };
    use* uses = nullptr;
    std::vector<event> deps;
    detail::event_ref done;
    bool ran = false;
    friend class queue;
    template <class T2, int D2, access_mode M2, target G2, access::placeholder P2> friend class accessor;
    explicit handler(detail::queue_impl* x) : q(x) {}
    handler(const handler&) = delete;
    ~handler() { while (uses) { use* n = uses->next; delete uses; uses = n; } }
    void* need(detail::buffer_impl* b, access_mode m, bool fresh) {
        use* u = new use(); u->b = b; u->next = uses; uses = u;
        return b->to_device(q->dev, !fresh && m != access_mode::discard_write && m != access_mode::discard_read_write, m != access_mode::read);
    }
    template <class F> void check_object(const detail::_kernel* k) {
        if (ran) throw exception(errc::invalid, "a command group has one command");
        ran = true;
        if (k->object_size && k->object_size != sizeof(F))   // 0: it is empty
             throw exception(errc::kernel, "the kernel has another object");
    }
    void start(const detail::_kernel* k, const void* object, int dims, const size_t* global, const size_t* local) {
        std::vector<void*> all;
        for (size_t i = 0; i < deps.size(); i++) if (deps[i].e.e) all.push_back(deps[i].e.e);
        for (use* u = uses; u; u = u->next) if (u->b->last.e) all.push_back(u->b->last.e);
        done = detail::start(q, k, object, dims, global, local, all.data(), (unsigned)all.size());
        for (use* u = uses; u; u = u->next) u->b->last = done;
    }
    template <int D> static void sizes(const range<D>& r, size_t* to) { for (int i = 0; i < D; i++) to[i] = r[i]; }
    template <class F, int D> void run(const range<D>& r, F f) {
        const detail::_kernel* k = (const detail::_kernel*)(const void*)&detail::kernel_range<F, D>;
        check_object<F>(k);
        const size_t n = r.size();
        if (!n) return;
        if (q->dev->kind) { size_t g[3]; sizes(r, g); start(k, &f, D, g, nullptr); return; }
        id<D> i;
        for (size_t c = 0; c < n; c++) {
            f(detail::maker::make_item(i, r));
            for (int d = D - 1; d >= 0; d--) { if (++i[d] < r[d] || d == 0) break; i[d] = 0; }
        }
    }
    template <class F, int D> void run_nd(const nd_range<D>& r, F f) {
        const detail::_kernel* k = (const detail::_kernel*)(const void*)&detail::kernel_nd_range<F, D>;
        check_object<F>(k);
        const range<D> all = r.get_global_range(), local = r.get_local_range();
        for (int d = 0; d < D; d++) if (!local[d] || all[d] % local[d]) throw exception(errc::nd_range, "the global range is no multiple of the local one");
        if (!all.size()) return;
        if (q->dev->kind) { size_t g[3], l[3]; sizes(all, g); sizes(local, l); start(k, &f, D, g, l); return; }
        std::vector<void*> memory;
        for (unsigned a = 0; a < k->args; a++) if (k->arg[2 * a + 1] == 2) {
            void** at = (void**)(void*)((char*)(void*)&f + k->arg[2 * a]);
            void* p = nullptr;
            if (posix_memalign(&p, 64, (size_t)*at + 1)) throw exception(errc::memory_allocation, "no local memory");
            *at = p;
            memory.push_back(p);
        }
        detail::group_run<F, D> g{&f, id<D>(), all, local, r.get_group_range()};
        const size_t n = g.groups.size(), items = local.size();
        for (size_t i = 0; i < n; i++) { g.g = detail::from_linear(i, g.groups); detail::run_group(items, detail::one_item<F, D>, &g); }
        for (size_t i = 0; i < memory.size(); i++) ::free(memory[i]);
    }
    void wait_for_deps() { for (size_t i = 0; i < deps.size(); i++) deps[i].wait(); q->finish(); if (ran) throw exception(errc::invalid, "a command group has one command"); ran = true; }
public:
    void depends_on(const event& e) { deps.push_back(e); }
    void depends_on(const std::vector<event>& l) { for (size_t i = 0; i < l.size(); i++) deps.push_back(l[i]); }
    template <class K = void, class F> void single_task(F f) {
        const detail::_kernel* k = (const detail::_kernel*)(const void*)&detail::kernel_single<F>;
        check_object<F>(k);
        if (!q->dev->kind) { f(); return; }
        const size_t one = 1;
        start(k, &f, 1, &one, nullptr);
    }
    template <class K = void, class F> void parallel_for(range<1> r, F f) { run<F, 1>(r, f); }
    template <class K = void, class F> void parallel_for(range<2> r, F f) { run<F, 2>(r, f); }
    template <class K = void, class F> void parallel_for(range<3> r, F f) { run<F, 3>(r, f); }
    template <class K = void, int D, class F> void parallel_for(nd_range<D> r, F f) { run_nd<F, D>(r, f); }
    void memcpy(void* to, const void* from, size_t n) {
        wait_for_deps();
        detail::opened a(q->dev, to), b(q->dev, from);
        ::memcpy(to, from, n);
    }
    void memset(void* p, int v, size_t n) { wait_for_deps(); detail::opened a(q->dev, p); ::memset(p, v, n); }
    template <class T> void copy(const T* from, T* to, size_t n) { memcpy(to, from, n * sizeof(T)); }
    template <class T> void fill(void* p, const T& v, size_t n) { wait_for_deps(); detail::opened a(q->dev, p); T* t = (T*)p; for (size_t i = 0; i < n; i++) t[i] = v; }
    template <class T, int D, access_mode M, target G> void fill(accessor<T, D, M, G> a, const T& v) { const T x = v; run<decltype(fill_with(a, x)), D>(a.get_range(), fill_with(a, x)); }
private:
    template <class A, class T> static auto fill_with(A a, T v) { return [=](const auto& i) { a[i.get_id()] = v; }; }
};

template <class T, int D, access_mode M, target G, access::placeholder P> class accessor {
    using E = detail::element<T, M>;
    using U = std::remove_const_t<T>;
    __attribute__((gpucc_argument(1))) E* p;   // while the kernel is not yet running, this is its cl_mem
    range<D> all, part;
    id<D> from;
    void make(buffer<U, D>& b, handler& h, const range<D>& r, const id<D>& o, bool fresh) {
        for (int d = 0; d < D; d++) if (o[d] + r[d] > b.r[d]) throw exception(errc::accessor, "an accessor is larger than its buffer");
        p = (E*)h.need(b.b, M, fresh && r == b.r);
        all = b.r; part = r; from = o;
    }
public:
    using value_type = E;
    using reference = E&;
    static constexpr int dimensions = D;
    accessor(buffer<U, D>& b, handler& h, const property_list& l = {}) { make(b, h, b.r, id<D>(), l.has_bit(1)); }
    accessor(buffer<U, D>& b, handler& h, range<D> r, const property_list& l = {}) { make(b, h, r, id<D>(), l.has_bit(1)); }
    accessor(buffer<U, D>& b, handler& h, range<D> r, id<D> o, const property_list& l = {}) { make(b, h, r, o, l.has_bit(1)); }
    template <access_mode X> accessor(buffer<U, D>& b, handler& h, mode_tag_t<X>, const property_list& l = {}) { make(b, h, b.r, id<D>(), l.has_bit(1)); }
    template <access_mode X> accessor(buffer<U, D>& b, handler& h, range<D> r, mode_tag_t<X>, const property_list& l = {}) { make(b, h, r, id<D>(), l.has_bit(1)); }
    template <access_mode X> accessor(buffer<U, D>& b, handler& h, range<D> r, id<D> o, mode_tag_t<X>, const property_list& l = {}) { make(b, h, r, o, l.has_bit(1)); }
    range<D> get_range() const { return part; }
    id<D> get_offset() const { return from; }
    size_t size() const { return part.size(); }
    size_t get_count() const { return part.size(); }
    size_t byte_size() const { return part.size() * sizeof(T); }
    bool empty() const { return part.size() == 0; }
    E& operator[](id<D> i) const { return p[detail::linear(from + i, all)]; }
    template <int N = D, class = std::enable_if_t<(N > 1)>> detail::partial<E, D, D - 1> operator[](size_t i) const { return detail::partial<E, D, D - 1>{p + detail::linear(from, all), all, i}; }
    E* get_pointer() const { return p; }
};
template <class T, int D> accessor(buffer<T, D>&, handler&) -> accessor<T, D, access_mode::read_write>;
template <class T, int D, access_mode M> accessor(buffer<T, D>&, handler&, mode_tag_t<M>) -> accessor<T, D, M>;
template <class T, int D, access_mode M> accessor(buffer<T, D>&, handler&, mode_tag_t<M>, const property_list&) -> accessor<T, D, M>;
template <class T, int D> accessor(buffer<T, D>&, handler&, range<D>) -> accessor<T, D, access_mode::read_write>;
template <class T, int D, access_mode M> accessor(buffer<T, D>&, handler&, range<D>, mode_tag_t<M>) -> accessor<T, D, M>;
template <class T, int D> accessor(buffer<T, D>&, handler&, range<D>, id<D>) -> accessor<T, D, access_mode::read_write>;
template <class T, int D, access_mode M> accessor(buffer<T, D>&, handler&, range<D>, id<D>, mode_tag_t<M>) -> accessor<T, D, M>;

template <class T, int D = 1> class local_accessor {
    __attribute__((gpucc_argument(2))) T* p;   // while the kernel is not yet running, this is the size
    range<D> all;
public:
    using value_type = T;
    using reference = T&;
    static constexpr int dimensions = D;
    local_accessor(range<D> r, handler&, const property_list& = {}) : p((T*)(r.size() * sizeof(T))), all(r) {}
    range<D> get_range() const { return all; }
    size_t size() const { return all.size(); }
    size_t byte_size() const { return all.size() * sizeof(T); }
    T& operator[](id<D> i) const { return p[detail::linear(i, all)]; }
    template <int N = D, class = std::enable_if_t<(N > 1)>> detail::partial<T, D, D - 1, true> operator[](size_t i) const { return detail::partial<T, D, D - 1, true>{p, all, i}; }
    T* get_pointer() const { return p; }
};

template <class T, int D, access_mode M> class host_accessor {
    using E = detail::element<T, M>;
    using U = std::remove_const_t<T>;
    buffer<U, D> b;
    E* p;
public:
    using value_type = E;
    using reference = E&;
    static constexpr int dimensions = D;
    host_accessor(buffer<U, D>& x, const property_list& = {}) : b(x) { b.b->to_host(M != access_mode::read); p = (E*)(void*)b.b->host; }
    template <access_mode X> host_accessor(buffer<U, D>& x, mode_tag_t<X>, const property_list& = {}) : b(x) { b.b->to_host(M != access_mode::read); p = (E*)(void*)b.b->host; }
    range<D> get_range() const { return b.r; }
    size_t size() const { return b.r.size(); }
    size_t byte_size() const { return b.r.size() * sizeof(T); }
    bool empty() const { return size() == 0; }
    E& operator[](id<D> i) const { return p[detail::linear(i, b.r)]; }
    template <int N = D, class = std::enable_if_t<(N > 1)>> detail::partial<E, D, D - 1> operator[](size_t i) const { return detail::partial<E, D, D - 1>{p, b.r, i}; }
    E* get_pointer() const { return p; }
    E* data() const { return p; }
    E* begin() const { return p; }
    E* end() const { return p + size(); }
};
template <class T, int D> host_accessor(buffer<T, D>&) -> host_accessor<T, D, access_mode::read_write>;
template <class T, int D, access_mode M> host_accessor(buffer<T, D>&, mode_tag_t<M>) -> host_accessor<T, D, M>;
template <class T, int D, access_mode M> host_accessor(buffer<T, D>&, mode_tag_t<M>, const property_list&) -> host_accessor<T, D, M>;

// ---- queue
class queue {
    detail::queue_impl* q;
    device dev;
    void make(const property_list& l) { q = new detail::queue_impl(dev.d, l.has_bit(2)); }
public:
    explicit queue(const property_list& l = {}) { make(l); }
    explicit queue(const async_handler&, const property_list& l = {}) { make(l); }
    explicit queue(const device& d, const property_list& l = {}) : dev(d) { make(l); }
    queue(const context&, const device& d, const property_list& l = {}) : dev(d) { make(l); }
    template <class S, class = std::enable_if_t<std::is_invocable_v<const S&, const device&>>> explicit queue(const S& selector, const property_list& l = {}) : dev(selector) { make(l); }
    template <class S, class H, class = std::enable_if_t<std::is_invocable_v<const S&, const device&> && std::is_invocable_v<const H&, exception_list>>> queue(const S& selector, const H&, const property_list& l = {}) : dev(selector) { make(l); }
    queue(const queue& o) : q(o.q), dev(o.dev) { q->refs++; }
    queue& operator=(const queue& o) { o.q->refs++; drop(); q = o.q; dev = o.dev; return *this; }
    ~queue() { drop(); }
    void drop() { if (--q->refs == 0) delete q; }
    friend bool operator==(const queue& a, const queue& b) { return a.q == b.q; }
    friend bool operator!=(const queue& a, const queue& b) { return a.q != b.q; }
    device get_device() const { return dev; }
    context get_context() const { return context(dev); }
    backend get_backend() const { return dev.get_backend(); }
    bool is_in_order() const { return q->in_order; }
    void wait() { q->finish(); }
    void wait_and_throw() { q->finish(); }
    void throw_asynchronous() {}

    template <class F> event submit(F group) {
        handler h(q);
        group(h);
        event e;
        e.e = h.done;
        return e;
    }
    template <class K = void, class F> event single_task(F f) { return submit([&](handler& h) { h.single_task<K>(f); }); }
    template <class K = void, class F> event single_task(const event& d, F f) { return submit([&](handler& h) { h.depends_on(d); h.single_task<K>(f); }); }
    template <class K = void, class F> event single_task(const std::vector<event>& d, F f) { return submit([&](handler& h) { h.depends_on(d); h.single_task<K>(f); }); }
#define _GPUCC_SYCL_FOR(R, ...) \
    template <class K = void, __VA_ARGS__ class F> event parallel_for(R r, F f) { return submit([&](handler& h) { h.parallel_for<K>(r, f); }); } \
    template <class K = void, __VA_ARGS__ class F> event parallel_for(R r, const event& d, F f) { return submit([&](handler& h) { h.depends_on(d); h.parallel_for<K>(r, f); }); } \
    template <class K = void, __VA_ARGS__ class F> event parallel_for(R r, const std::vector<event>& d, F f) { return submit([&](handler& h) { h.depends_on(d); h.parallel_for<K>(r, f); }); }
    _GPUCC_SYCL_FOR(range<1>) _GPUCC_SYCL_FOR(range<2>) _GPUCC_SYCL_FOR(range<3>)
#define _GPUCC_SYCL_INT_D int D,
    _GPUCC_SYCL_FOR(nd_range<D>, _GPUCC_SYCL_INT_D)
#undef _GPUCC_SYCL_INT_D
#undef _GPUCC_SYCL_FOR
    event memcpy(void* to, const void* from, size_t n) { return submit([&](handler& h) { h.memcpy(to, from, n); }); }
    event memcpy(void* to, const void* from, size_t n, const event& d) { return submit([&](handler& h) { h.depends_on(d); h.memcpy(to, from, n); }); }
    event memset(void* p, int v, size_t n) { return submit([&](handler& h) { h.memset(p, v, n); }); }
    template <class T> event copy(const T* from, T* to, size_t n) { return submit([&](handler& h) { h.copy(from, to, n); }); }
    template <class T> event fill(void* p, const T& v, size_t n) { return submit([&](handler& h) { h.fill(p, v, n); }); }
};

// ---- memory that the program and the device share
namespace usm { enum class alloc { host, device, shared, unknown }; }
inline void* detail_allocate(const device& d, size_t n, size_t align, int kind) { return detail::allocate(d.d, n, align, kind); }
#define _GPUCC_SYCL_USM(name, kind) \
    inline void* name(size_t n, const queue& q) { return detail_allocate(q.get_device(), n, 0, kind); } \
    inline void* name(size_t n, const device& d, const context&) { return detail_allocate(d, n, 0, kind); } \
    template <class T> T* name(size_t n, const queue& q) { return (T*)detail_allocate(q.get_device(), n * sizeof(T), 0, kind); } \
    template <class T> T* name(size_t n, const device& d, const context&) { return (T*)detail_allocate(d, n * sizeof(T), 0, kind); }
_GPUCC_SYCL_USM(malloc_host, 0)
_GPUCC_SYCL_USM(malloc_device, 1)
_GPUCC_SYCL_USM(malloc_shared, 2)
#undef _GPUCC_SYCL_USM
inline void* aligned_alloc_host(size_t align, size_t n, const queue& q) { return detail_allocate(q.get_device(), n, align, 0); }
inline void* aligned_alloc_device(size_t align, size_t n, const queue& q) { return detail_allocate(q.get_device(), n, align, 1); }
inline void* aligned_alloc_shared(size_t align, size_t n, const queue& q) { return detail_allocate(q.get_device(), n, align, 2); }
inline void detail_release(const device& d, void* p) { detail::release(d.d, p); }
inline void free(void* p, const queue& q) { if (p) { queue x(q); x.wait(); detail_release(q.get_device(), p); } }
}
#include <sycl/atomic.hpp>
#endif
