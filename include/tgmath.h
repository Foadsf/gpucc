// Type-generic mathematics (C11, 7.25) with _Generic. An integer counts as a double.
#ifndef _GPUCC_TGMATH_H
#define _GPUCC_TGMATH_H 1
#include <math.h>
#include <complex.h>

// A zero of the type in which an argument takes part. The sum of two of them has the common type.
#define __TG_ZERO(x) _Generic((x), float: 0.0f, long double: 0.0L, float _Complex: (float _Complex)0.0f, \
    double _Complex: (double _Complex)0.0, long double _Complex: (long double _Complex)0.0L, default: 0.0)
#define __TG_REAL(t, name) _Generic((t), float: name##f, long double: name##l, default: name)
#define __TG_BOTH(t, name, z) _Generic((t), float: name##f, long double: name##l, float _Complex: z##f, \
    double _Complex: z, long double _Complex: z##l, default: name)
#define __TG_COMPLEX(t, z) _Generic((t), float: z##f, float _Complex: z##f, long double: z##l, \
    long double _Complex: z##l, default: z)

#undef fabs
#define fabs(x) __TG_BOTH(__TG_ZERO(x), fabs, cabs)(x)
#undef acos
#define acos(x) __TG_BOTH(__TG_ZERO(x), acos, cacos)(x)
#undef asin
#define asin(x) __TG_BOTH(__TG_ZERO(x), asin, casin)(x)
#undef atan
#define atan(x) __TG_BOTH(__TG_ZERO(x), atan, catan)(x)
#undef acosh
#define acosh(x) __TG_BOTH(__TG_ZERO(x), acosh, cacosh)(x)
#undef asinh
#define asinh(x) __TG_BOTH(__TG_ZERO(x), asinh, casinh)(x)
#undef atanh
#define atanh(x) __TG_BOTH(__TG_ZERO(x), atanh, catanh)(x)
#undef cos
#define cos(x) __TG_BOTH(__TG_ZERO(x), cos, ccos)(x)
#undef sin
#define sin(x) __TG_BOTH(__TG_ZERO(x), sin, csin)(x)
#undef tan
#define tan(x) __TG_BOTH(__TG_ZERO(x), tan, ctan)(x)
#undef cosh
#define cosh(x) __TG_BOTH(__TG_ZERO(x), cosh, ccosh)(x)
#undef sinh
#define sinh(x) __TG_BOTH(__TG_ZERO(x), sinh, csinh)(x)
#undef tanh
#define tanh(x) __TG_BOTH(__TG_ZERO(x), tanh, ctanh)(x)
#undef exp
#define exp(x) __TG_BOTH(__TG_ZERO(x), exp, cexp)(x)
#undef log
#define log(x) __TG_BOTH(__TG_ZERO(x), log, clog)(x)
#undef sqrt
#define sqrt(x) __TG_BOTH(__TG_ZERO(x), sqrt, csqrt)(x)
#undef pow
#define pow(x, y) __TG_BOTH(__TG_ZERO(x) + __TG_ZERO(y), pow, cpow)(x, y)

#undef cbrt
#define cbrt(x) __TG_REAL(__TG_ZERO(x), cbrt)(x)
#undef ceil
#define ceil(x) __TG_REAL(__TG_ZERO(x), ceil)(x)
#undef erf
#define erf(x) __TG_REAL(__TG_ZERO(x), erf)(x)
#undef erfc
#define erfc(x) __TG_REAL(__TG_ZERO(x), erfc)(x)
#undef exp2
#define exp2(x) __TG_REAL(__TG_ZERO(x), exp2)(x)
#undef expm1
#define expm1(x) __TG_REAL(__TG_ZERO(x), expm1)(x)
#undef floor
#define floor(x) __TG_REAL(__TG_ZERO(x), floor)(x)
#undef ilogb
#define ilogb(x) __TG_REAL(__TG_ZERO(x), ilogb)(x)
#undef lgamma
#define lgamma(x) __TG_REAL(__TG_ZERO(x), lgamma)(x)
#undef llrint
#define llrint(x) __TG_REAL(__TG_ZERO(x), llrint)(x)
#undef llround
#define llround(x) __TG_REAL(__TG_ZERO(x), llround)(x)
#undef log10
#define log10(x) __TG_REAL(__TG_ZERO(x), log10)(x)
#undef log1p
#define log1p(x) __TG_REAL(__TG_ZERO(x), log1p)(x)
#undef log2
#define log2(x) __TG_REAL(__TG_ZERO(x), log2)(x)
#undef logb
#define logb(x) __TG_REAL(__TG_ZERO(x), logb)(x)
#undef lrint
#define lrint(x) __TG_REAL(__TG_ZERO(x), lrint)(x)
#undef lround
#define lround(x) __TG_REAL(__TG_ZERO(x), lround)(x)
#undef nearbyint
#define nearbyint(x) __TG_REAL(__TG_ZERO(x), nearbyint)(x)
#undef rint
#define rint(x) __TG_REAL(__TG_ZERO(x), rint)(x)
#undef round
#define round(x) __TG_REAL(__TG_ZERO(x), round)(x)
#undef tgamma
#define tgamma(x) __TG_REAL(__TG_ZERO(x), tgamma)(x)
#undef trunc
#define trunc(x) __TG_REAL(__TG_ZERO(x), trunc)(x)
#undef atan2
#define atan2(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), atan2)(x, y)
#undef copysign
#define copysign(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), copysign)(x, y)
#undef fdim
#define fdim(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), fdim)(x, y)
#undef fmax
#define fmax(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), fmax)(x, y)
#undef fmin
#define fmin(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), fmin)(x, y)
#undef fmod
#define fmod(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), fmod)(x, y)
#undef hypot
#define hypot(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), hypot)(x, y)
#undef nextafter
#define nextafter(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), nextafter)(x, y)
#undef remainder
#define remainder(x, y) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), remainder)(x, y)
#undef frexp
#define frexp(x, p) __TG_REAL(__TG_ZERO(x), frexp)(x, p)
#undef ldexp
#define ldexp(x, n) __TG_REAL(__TG_ZERO(x), ldexp)(x, n)
#undef nexttoward
#define nexttoward(x, y) __TG_REAL(__TG_ZERO(x), nexttoward)(x, y)
#undef scalbn
#define scalbn(x, n) __TG_REAL(__TG_ZERO(x), scalbn)(x, n)
#undef scalbln
#define scalbln(x, n) __TG_REAL(__TG_ZERO(x), scalbln)(x, n)
#undef fma
#define fma(x, y, z) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y) + __TG_ZERO(z), fma)(x, y, z)
#undef remquo
#define remquo(x, y, q) __TG_REAL(__TG_ZERO(x) + __TG_ZERO(y), remquo)(x, y, q)

#undef carg
#define carg(z) __TG_COMPLEX(__TG_ZERO(z), carg)(z)
#undef cimag
#define cimag(z) __TG_COMPLEX(__TG_ZERO(z), cimag)(z)
#undef conj
#define conj(z) __TG_COMPLEX(__TG_ZERO(z), conj)(z)
#undef cproj
#define cproj(z) __TG_COMPLEX(__TG_ZERO(z), cproj)(z)
#undef creal
#define creal(z) __TG_COMPLEX(__TG_ZERO(z), creal)(z)
#endif
