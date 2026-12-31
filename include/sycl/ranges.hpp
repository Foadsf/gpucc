// range, id, item, nd_item, group. Part of <sycl/sycl.hpp>.
// The last dimension is the fastest in SYCL; in OpenCL it is dimension 0. Only device_item() and device_nd_item() know that.
#ifndef _GPUCC_SYCL_RANGES
#define _GPUCC_SYCL_RANGES

extern "C" {
size_t __gpucc_cl_get_global_id(unsigned);
size_t __gpucc_cl_get_global_size(unsigned);
size_t __gpucc_cl_get_local_id(unsigned);
size_t __gpucc_cl_get_local_size(unsigned);
size_t __gpucc_cl_get_group_id(unsigned);
size_t __gpucc_cl_get_num_groups(unsigned);
void   __gpucc_cl_barrier(unsigned);
}

namespace sycl {
template <int D = 1> class id;
template <int D = 1> class range;

#define _GPUCC_SYCL_OP(C, op) \
    friend C operator op(const C& a, const C& b) { C r = a; for (int i = 0; i < D; i++) r.v[i] = a.v[i] op b.v[i]; return r; } \
    template <class N, class = std::enable_if_t<std::is_integral<N>::value>> friend C operator op(const C& a, N b) { C r = a; for (int i = 0; i < D; i++) r.v[i] = a.v[i] op (size_t)b; return r; } \
    template <class N, class = std::enable_if_t<std::is_integral<N>::value>> friend C operator op(N a, const C& b) { C r = b; for (int i = 0; i < D; i++) r.v[i] = (size_t)a op b.v[i]; return r; } \
    friend C& operator op##=(C& a, const C& b) { for (int i = 0; i < D; i++) a.v[i] = a.v[i] op b.v[i]; return a; } \
    template <class N, class = std::enable_if_t<std::is_integral<N>::value>> friend C& operator op##=(C& a, N b) { for (int i = 0; i < D; i++) a.v[i] = a.v[i] op (size_t)b; return a; }
#define _GPUCC_SYCL_COORDS(C) \
    static_assert(D >= 1 && D <= 3, "1, 2 or 3 dimensions"); \
    size_t v[D]; \
public: \
    static constexpr int dimensions = D; \
    C(const C&) = default; \
    C& operator=(const C&) = default; \
    template <int N = D, std::enable_if_t<N == 1, int> = 0> C(size_t a) { v[0] = a; } \
    template <int N = D, std::enable_if_t<N == 2, int> = 0> C(size_t a, size_t b) { v[0] = a; v[1] = b; } \
    template <int N = D, std::enable_if_t<N == 3, int> = 0> C(size_t a, size_t b, size_t c) { v[0] = a; v[1] = b; v[2] = c; } \
    size_t get(int i) const { return v[i]; } \
    size_t& operator[](int i) { return v[i]; } \
    size_t operator[](int i) const { return v[i]; } \
    friend bool operator==(const C& a, const C& b) { for (int i = 0; i < D; i++) if (a.v[i] != b.v[i]) return false; return true; } \
    friend bool operator!=(const C& a, const C& b) { return !(a == b); } \
    _GPUCC_SYCL_OP(C, +) _GPUCC_SYCL_OP(C, -) _GPUCC_SYCL_OP(C, *) _GPUCC_SYCL_OP(C, /) _GPUCC_SYCL_OP(C, %)

template <int D> class range {
    _GPUCC_SYCL_COORDS(range)
    range() { for (int i = 0; i < D; i++) v[i] = 0; }
    size_t size() const { size_t n = 1; for (int i = 0; i < D; i++) n *= v[i]; return n; }
};
range(size_t) -> range<1>;
range(size_t, size_t) -> range<2>;
range(size_t, size_t, size_t) -> range<3>;

template <int D> class id {
    _GPUCC_SYCL_COORDS(id)
    id() { for (int i = 0; i < D; i++) v[i] = 0; }
    id(const range<D>& r) { for (int i = 0; i < D; i++) v[i] = r[i]; }
    template <int N = D, class = std::enable_if_t<N == 1>> operator size_t() const { return v[0]; }
};
id(size_t) -> id<1>;
id(size_t, size_t) -> id<2>;
id(size_t, size_t, size_t) -> id<3>;
#undef _GPUCC_SYCL_COORDS
#undef _GPUCC_SYCL_OP

namespace detail {
template <int D> size_t linear(const id<D>& i, const range<D>& r) {
    size_t n = i[0];
    for (int d = 1; d < D; d++) n = n * r[d] + i[d];
    return n;
}
template <int D> id<D> from_linear(size_t n, const range<D>& r) {
    id<D> i;
    for (int d = D - 1; d > 0; d--) { i[d] = n % r[d]; n /= r[d]; }
    i[0] = n;
    return i;
}
struct maker;
void host_barrier();
}

template <int D = 1, bool WithOffset = false> class item {
    id<D> at;
    range<D> all;
    friend struct detail::maker;
    item(const id<D>& i, const range<D>& r) : at(i), all(r) {}
public:
    static constexpr int dimensions = D;
    id<D> get_id() const { return at; }
    size_t get_id(int d) const { return at[d]; }
    size_t operator[](int d) const { return at[d]; }
    range<D> get_range() const { return all; }
    size_t get_range(int d) const { return all[d]; }
    size_t get_linear_id() const { return detail::linear(at, all); }
    operator id<D>() const { return at; }
    template <int N = D, class = std::enable_if_t<N == 1>> operator size_t() const { return at[0]; }
};

template <int D = 1> class nd_range {
    range<D> global, local;
public:
    static constexpr int dimensions = D;
    nd_range(range<D> g, range<D> l) : global(g), local(l) {}
    range<D> get_global_range() const { return global; }
    range<D> get_local_range() const { return local; }
    range<D> get_group_range() const { return global / local; }
};
template <int D> nd_range(range<D>, range<D>) -> nd_range<D>;

enum class memory_order { relaxed, acquire, release, acq_rel, seq_cst };
enum class memory_scope { work_item, sub_group, work_group, device, system };
inline constexpr memory_order memory_order_relaxed = memory_order::relaxed, memory_order_acquire = memory_order::acquire, memory_order_release = memory_order::release,
                              memory_order_acq_rel = memory_order::acq_rel, memory_order_seq_cst = memory_order::seq_cst;
inline constexpr memory_scope memory_scope_work_item = memory_scope::work_item, memory_scope_sub_group = memory_scope::sub_group, memory_scope_work_group = memory_scope::work_group,
                              memory_scope_device = memory_scope::device, memory_scope_system = memory_scope::system;
namespace access {
enum class fence_space { local_space = 1, global_space = 2, global_and_local = 3 };
enum class address_space { global_space, local_space, constant_space, private_space, generic_space };
enum class decorated { no, yes, legacy };
}

template <int D = 1> class group {
    id<D> at;
    range<D> all, local, groups;
    id<D> own;
    friend struct detail::maker;
    group(const id<D>& a, const range<D>& g, const range<D>& l, const range<D>& n, const id<D>& o) : at(a), all(g), local(l), groups(n), own(o) {}
public:
    using id_type = id<D>;
    using range_type = range<D>;
    using linear_id_type = size_t;
    static constexpr int dimensions = D;
    static constexpr memory_scope fence_scope = memory_scope::work_group;
    id<D> get_group_id() const { return at; }
    size_t get_group_id(int d) const { return at[d]; }
    id<D> get_id() const { return at; }
    size_t get_id(int d) const { return at[d]; }
    size_t operator[](int d) const { return at[d]; }
    range<D> get_global_range() const { return all; }
    range<D> get_local_range() const { return local; }
    size_t get_local_range(int d) const { return local[d]; }
    size_t get_local_linear_range() const { return local.size(); }
    range<D> get_group_range() const { return groups; }
    size_t get_group_range(int d) const { return groups[d]; }
    size_t get_group_linear_range() const { return groups.size(); }
    size_t get_group_linear_id() const { return detail::linear(at, groups); }
    size_t get_linear_id() const { return detail::linear(at, groups); }
    id<D> get_local_id() const { return own; }
    size_t get_local_linear_id() const { return detail::linear(own, local); }
    bool leader() const { return get_local_linear_id() == 0; }
};
template <int D> void group_barrier(const group<D>&, memory_scope = memory_scope::work_group) {
    if (__builtin_gpucc_device()) __gpucc_cl_barrier(3);
    else detail::host_barrier();
}

template <int D = 1> class nd_item {
    id<D> global, local, at;
    range<D> all, size, groups;
    friend struct detail::maker;
    nd_item(const id<D>& g, const id<D>& l, const id<D>& a, const range<D>& ga, const range<D>& la, const range<D>& na) : global(g), local(l), at(a), all(ga), size(la), groups(na) {}
public:
    static constexpr int dimensions = D;
    id<D> get_global_id() const { return global; }
    size_t get_global_id(int d) const { return global[d]; }
    size_t get_global_linear_id() const { return detail::linear(global, all); }
    id<D> get_local_id() const { return local; }
    size_t get_local_id(int d) const { return local[d]; }
    size_t get_local_linear_id() const { return detail::linear(local, size); }
    group<D> get_group() const { return detail::maker::make_group(at, all, size, groups, local); }
    size_t get_group(int d) const { return at[d]; }
    size_t get_group_linear_id() const { return detail::linear(at, groups); }
    range<D> get_group_range() const { return groups; }
    size_t get_group_range(int d) const { return groups[d]; }
    range<D> get_global_range() const { return all; }
    size_t get_global_range(int d) const { return all[d]; }
    range<D> get_local_range() const { return size; }
    size_t get_local_range(int d) const { return size[d]; }
    nd_range<D> get_nd_range() const { return nd_range<D>(all, size); }
    void barrier(access::fence_space = access::fence_space::global_and_local) const { group_barrier(get_group()); }
};

namespace detail {
struct maker {
    template <int D> static item<D> make_item(const id<D>& i, const range<D>& r) { return item<D>(i, r); }
    template <int D> static group<D> make_group(const id<D>& a, const range<D>& g, const range<D>& l, const range<D>& n, const id<D>& o) { return group<D>(a, g, l, n, o); }
    template <int D> static nd_item<D> make_nd_item(const id<D>& g, const id<D>& l, const id<D>& a, const range<D>& ga, const range<D>& la, const range<D>& na) { return nd_item<D>(g, l, a, ga, la, na); }
    template <int D> static item<D> device_item() {
        id<D> i;
        range<D> r;
        for (int d = 0; d < D; d++) { i[d] = __gpucc_cl_get_global_id(D - 1 - d); r[d] = __gpucc_cl_get_global_size(D - 1 - d); }
        return item<D>(i, r);
    }
    template <int D> static nd_item<D> device_nd_item() {
        id<D> g, l, a;
        range<D> ga, la, na;
        for (int d = 0; d < D; d++) {
            const unsigned k = D - 1 - d;
            g[d] = __gpucc_cl_get_global_id(k); l[d] = __gpucc_cl_get_local_id(k); a[d] = __gpucc_cl_get_group_id(k);
            ga[d] = __gpucc_cl_get_global_size(k); la[d] = __gpucc_cl_get_local_size(k); na[d] = __gpucc_cl_get_num_groups(k);
        }
        return nd_item<D>(g, l, a, ga, la, na);
    }
};
}
}
#endif
