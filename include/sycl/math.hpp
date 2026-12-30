// The functions of numbers. Part of <sycl/sycl.hpp>. The names of the C library mean those of OpenCL in a kernel.
#ifndef _GPUCC_SYCL_MATH
#define _GPUCC_SYCL_MATH

namespace sycl {
#define _GPUCC_SYCL_1(name) \
    inline float name(float x) { return ::name##f(x); } \
    inline double name(double x) { return ::name(x); } \
    template <class T, class = std::enable_if_t<std::is_integral<T>::value>> double name(T x) { return ::name((double)x); }
#define _GPUCC_SYCL_2(name) \
    inline float name(float x, float y) { return ::name##f(x, y); } \
    inline double name(double x, double y) { return ::name(x, y); }
_GPUCC_SYCL_1(acos) _GPUCC_SYCL_1(acosh) _GPUCC_SYCL_1(asin) _GPUCC_SYCL_1(asinh) _GPUCC_SYCL_1(atan) _GPUCC_SYCL_1(atanh) _GPUCC_SYCL_1(cbrt) _GPUCC_SYCL_1(ceil) _GPUCC_SYCL_1(cos)
_GPUCC_SYCL_1(cosh) _GPUCC_SYCL_1(erf) _GPUCC_SYCL_1(erfc) _GPUCC_SYCL_1(exp) _GPUCC_SYCL_1(exp2) _GPUCC_SYCL_1(expm1) _GPUCC_SYCL_1(fabs) _GPUCC_SYCL_1(floor) _GPUCC_SYCL_1(log)
_GPUCC_SYCL_1(log10) _GPUCC_SYCL_1(log1p) _GPUCC_SYCL_1(log2) _GPUCC_SYCL_1(rint) _GPUCC_SYCL_1(round) _GPUCC_SYCL_1(sin) _GPUCC_SYCL_1(sinh) _GPUCC_SYCL_1(sqrt) _GPUCC_SYCL_1(tan)
_GPUCC_SYCL_1(tanh) _GPUCC_SYCL_1(tgamma) _GPUCC_SYCL_1(trunc)
_GPUCC_SYCL_2(atan2) _GPUCC_SYCL_2(copysign) _GPUCC_SYCL_2(fdim) _GPUCC_SYCL_2(fmax) _GPUCC_SYCL_2(fmin) _GPUCC_SYCL_2(fmod) _GPUCC_SYCL_2(hypot) _GPUCC_SYCL_2(nextafter)
_GPUCC_SYCL_2(pow) _GPUCC_SYCL_2(remainder)
#undef _GPUCC_SYCL_1
#undef _GPUCC_SYCL_2
inline float  fma(float a, float b, float c) { return ::fmaf(a, b, c); }
inline double fma(double a, double b, double c) { return ::fma(a, b, c); }
inline float  ldexp(float x, int k) { return ::ldexpf(x, k); }
inline double ldexp(double x, int k) { return ::ldexp(x, k); }
inline float  pown(float x, int k) { return ::powf(x, (float)k); }
inline double pown(double x, int k) { return ::pow(x, (double)k); }
inline float  powr(float x, float y) { return ::powf(x, y); }
inline double powr(double x, double y) { return ::pow(x, y); }
inline float  rsqrt(float x) { return 1.0f / ::sqrtf(x); }
inline double rsqrt(double x) { return 1.0 / ::sqrt(x); }
inline float  exp10(float x) { return ::powf(10.0f, x); }
inline double exp10(double x) { return ::pow(10.0, x); }
template <class T> T mad(T a, T b, T c) { return a * b + c; }
template <class T> T mix(T a, T b, T t) { return a + (b - a) * t; }
template <class T> T degrees(T x) { return x * (T)57.295779513082320876; }
template <class T> T radians(T x) { return x * (T)0.017453292519943295769; }
template <class T> T sign(T x) { return x > 0 ? (T)1 : x < 0 ? (T)-1 : x == 0 ? x : (T)0; }
template <class T> T step(T edge, T x) { return x < edge ? (T)0 : (T)1; }
template <class T> T smoothstep(T a, T b, T x) { T t = (x - a) / (b - a); t = t < 0 ? (T)0 : t > 1 ? (T)1 : t; return t * t * (3 - 2 * t); }
template <class T> bool isnan(T x) { return x != x; }
template <class T> bool isfinite(T x) { return x - x == 0; }
template <class T> bool isinf(T x) { return x == x && !(x - x == 0); }

template <class T> T min(T a, T b) { return b < a ? b : a; }
template <class T> T max(T a, T b) { return a < b ? b : a; }
template <class T> T clamp(T x, T low, T high) { return x < low ? low : high < x ? high : x; }
template <class T> auto abs(T x) { return x < 0 ? (T)-x : x; }
template <class T> std::make_unsigned_t<T> abs_diff(T a, T b) { return a < b ? (std::make_unsigned_t<T>)b - (std::make_unsigned_t<T>)a : (std::make_unsigned_t<T>)a - (std::make_unsigned_t<T>)b; }
template <class T> T mul24(T a, T b) { return a * b; }
template <class T> T mad24(T a, T b, T c) { return a * b + c; }
template <class T> T rotate(T x, T by) {
    using U = std::make_unsigned_t<T>;
    const int n = sizeof(T) * 8, k = (int)((U)by % n);
    return k ? (T)(((U)x << k) | ((U)x >> (n - k))) : x;
}
template <class T> T popcount(T x) { std::make_unsigned_t<T> u = x; int n = 0; for (; u; u &= u - 1) n++; return (T)n; }
template <class T> T clz(T x) { std::make_unsigned_t<T> u = x; int n = sizeof(T) * 8; for (; u; u >>= 1) n--; return (T)n; }
template <class T> T ctz(T x) { std::make_unsigned_t<T> u = x; int n = 0; if (!u) return (T)(sizeof(T) * 8); for (; !(u & 1); u >>= 1) n++; return (T)n; }
template <class T> T select(T a, T b, bool c) { return c ? b : a; }

// native:: and half_precision:: may be less exact; here they are not
namespace native { using sycl::cos; using sycl::exp; using sycl::exp2; using sycl::log; using sycl::log2; using sycl::log10; using sycl::powr; using sycl::rsqrt; using sycl::sin; using sycl::sqrt; using sycl::tan;
    template <class T> T divide(T a, T b) { return a / b; } template <class T> T recip(T a) { return 1 / a; } }
namespace half_precision { using sycl::cos; using sycl::exp; using sycl::exp2; using sycl::log; using sycl::log2; using sycl::log10; using sycl::powr; using sycl::rsqrt; using sycl::sin; using sycl::sqrt; using sycl::tan;
    template <class T> T divide(T a, T b) { return a / b; } template <class T> T recip(T a) { return 1 / a; } }
}
#endif
