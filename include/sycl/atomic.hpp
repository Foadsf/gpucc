// atomic_ref for types of 32 bits. Part of <sycl/sycl.hpp>.
#ifndef _GPUCC_SYCL_ATOMIC
#define _GPUCC_SYCL_ATOMIC

extern "C" {
int __gpucc_cl_atomic_add(volatile int*, int);
int __gpucc_cl_atomic_and(volatile int*, int);
int __gpucc_cl_atomic_or(volatile int*, int);
int __gpucc_cl_atomic_xor(volatile int*, int);
int __gpucc_cl_atomic_xchg(volatile int*, int);
int __gpucc_cl_atomic_cmpxchg(volatile int*, int, int);
}
namespace sycl {
template <class T, memory_order O = memory_order::seq_cst, memory_scope S = memory_scope::system, access::address_space A = access::address_space::generic_space> class atomic_ref {
    static_assert(sizeof(T) == 4 && std::is_arithmetic<T>::value, "gpucc knows atomic_ref for types of 32 bits");
    volatile int* p;
    union bits { T t; int i; };
    static int in(T v) { bits b; b.t = v; return b.i; }
    static T out(int v) { bits b; b.i = v; return b.t; }
    static int cas(volatile int* p, int old, int v) {
        if (__builtin_gpucc_device()) return __gpucc_cl_atomic_cmpxchg(p, old, v);
        else { const int was = *p; if (was == old) *p = v; return was; }
    }
#define _GPUCC_SYCL_CHANGE(expr) int was = *p; for (;;) { const T a = out(was); const int seen = cas(p, was, in(expr)); if (seen == was) return a; was = seen; }
public:
    using value_type = T;
    static constexpr memory_order default_read_order = memory_order::relaxed, default_write_order = memory_order::relaxed, default_read_modify_write_order = O;
    static constexpr memory_scope default_scope = S;
    explicit atomic_ref(T& x) : p((volatile int*)&x) {}
    T load(memory_order = O, memory_scope = S) const { return out(*p); }
    void store(T v, memory_order = O, memory_scope = S) const { if (__builtin_gpucc_device()) __gpucc_cl_atomic_xchg(p, in(v)); else *p = in(v); }
    T exchange(T v, memory_order = O, memory_scope = S) const { if (__builtin_gpucc_device()) return out(__gpucc_cl_atomic_xchg(p, in(v))); else { const int was = *p; *p = in(v); return out(was); } }
    bool compare_exchange_strong(T& old, T v, memory_order = O, memory_scope = S) const { const int want = in(old), was = cas(p, want, in(v)); if (was == want) return true; old = out(was); return false; }
    bool compare_exchange_weak(T& old, T v, memory_order o = O, memory_scope s = S) const { return compare_exchange_strong(old, v, o, s); }
    bool compare_exchange_strong(T& old, T v, memory_order o, memory_order, memory_scope s = S) const { return compare_exchange_strong(old, v, o, s); }
    bool compare_exchange_weak(T& old, T v, memory_order o, memory_order, memory_scope s = S) const { return compare_exchange_strong(old, v, o, s); }
    T fetch_add(T v, memory_order = O, memory_scope = S) const {
        if constexpr (std::is_integral<T>::value) { if (__builtin_gpucc_device()) return (T)__gpucc_cl_atomic_add(p, (int)v); else { const int was = *p; *p = (int)((unsigned)was + (unsigned)v); return (T)was; } }
        else { _GPUCC_SYCL_CHANGE(a + v) }
    }
    T fetch_sub(T v, memory_order = O, memory_scope = S) const {
        if constexpr (std::is_integral<T>::value) return fetch_add((T)(0u - (unsigned)v));
        else { _GPUCC_SYCL_CHANGE(a - v) }
    }
    T fetch_min(T v, memory_order = O, memory_scope = S) const { _GPUCC_SYCL_CHANGE(v < a ? v : a) }
    T fetch_max(T v, memory_order = O, memory_scope = S) const { _GPUCC_SYCL_CHANGE(a < v ? v : a) }
#undef _GPUCC_SYCL_CHANGE
#define _GPUCC_SYCL_BITS(name, op, cl) T name(T v, memory_order = O, memory_scope = S) const { \
        static_assert(std::is_integral<T>::value, "this needs an integer"); \
        if (__builtin_gpucc_device()) return (T)cl(p, (int)v); else { const int was = *p; *p = was op (int)v; return (T)was; } }
    _GPUCC_SYCL_BITS(fetch_and, &, __gpucc_cl_atomic_and)
    _GPUCC_SYCL_BITS(fetch_or, |, __gpucc_cl_atomic_or)
    _GPUCC_SYCL_BITS(fetch_xor, ^, __gpucc_cl_atomic_xor)
#undef _GPUCC_SYCL_BITS
    operator T() const { return load(); }
    T operator=(T v) const { store(v); return v; }
    T operator+=(T v) const { return fetch_add(v) + v; }
    T operator-=(T v) const { return fetch_sub(v) - v; }
    T operator++() const { return fetch_add(1) + 1; }
    T operator--() const { return fetch_sub(1) - 1; }
    T operator++(int) const { return fetch_add(1); }
    T operator--(int) const { return fetch_sub(1); }
    T operator&=(T v) const { return fetch_and(v) & v; }
    T operator|=(T v) const { return fetch_or(v) | v; }
    T operator^=(T v) const { return fetch_xor(v) ^ v; }
};
}
#endif
