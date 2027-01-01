// Complex floating-point numbers: C99, 6.2.5, 6.3.1, 6.5 and annex G
#include <complex.h>
#include <float.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

typedef float complex F;
typedef double complex D;
typedef long double complex L;

static int failures;
#define CHECK(c) do { if (!(c)) { failures++; printf("line %d: %s\n", __LINE__, #c); } } while (0)
#define IS(z, re, im) (__real__ (z) == (re) && __imag__ (z) == (im))
#define KIND(x) _Generic((x), F: 1, D: 2, L: 3, float: 4, double: 5, long double: 6, default: 0)
static int same(double a, double b) { return !memcmp(&a, &b, 8); }   // tells zeros apart

static void types(void) {
    F f = 1; D d = 2; L l = 3; int i = 4; float r = 5;
    CHECK(sizeof(F) == 8 && _Alignof(F) == 4 && sizeof(D) == 16 && _Alignof(D) == 8 && sizeof(L) == 2 * sizeof(long double) && sizeof(_Complex) == 16);
    CHECK(KIND(f) == 1 && KIND(d) == 2 && KIND(l) == 3 && KIND(f + i) == 1 && KIND(f + 1.0) == 2 && KIND(f * r) == 1 && KIND(d + l) == 3 && KIND(-f) == 1);
    CHECK(KIND(__real__ f) == 4 && KIND(__imag__ d) == 5 && KIND(1.0i) == 2 && KIND(1.0fi) == 1 && KIND(2.0if) == 1 && KIND(i ? f : 1.0) == 2 && KIND(I) == 1);
    CHECK(sizeof(f + d) == 16 && sizeof(-f) == 8 && sizeof(__imag__ d) == 8);
    double _Complex a = 1; complex double b = 2; __complex__ float c = 3;
    CHECK(a == 1 && b == 2 && c == 3);
}

static void operators(void) {
    volatile double two = 2;
    D z = 1 + two * I, w = 3 - 4.0i;
    F f = z;
    CHECK(IS(z + w, 4, -2) && IS(z - w, -2, 6) && IS(z * w, 11, 2) && IS(w / z, -1, -2) && IS(-z, -1, -2) && IS(~z, 1, -2) && IS(+z, 1, 2));
    CHECK(IS(z + 1, 2, 2) && IS(1 - z, 0, -2) && IS(z * two, 2, 4) && IS(3 * z, 3, 6) && IS(z / 2, 0.5, 1) && IS(5 / z, 1, -2) && IS(f * f, -3, 4) && IS(f / 2.0f, 0.5f, 1));
    CHECK(z == f && z != w && !(z == 1) && (D)3 == 3 && 3 == (D)3 && z != 1 && (z ? 1 : 0) && !(z - z) && (0.0i || z) && !(0.0i && z));
    CHECK((int)w == 3 && (float)w == 3.0f && (_Bool)(two * I) && (unsigned char)(w * w + 260) == 253 && __real__ 5 == 5 && __imag__ 5 == 0);
    z += w; CHECK(IS(z, 4, -2));
    z -= 1; CHECK(IS(z, 3, -2));
    z *= z; CHECK(IS(z, 5, -12));
    z /= 2; CHECK(IS(z, 2.5, -6));
    w = z++; CHECK(IS(w, 2.5, -6) && IS(z, 3.5, -6)); w = ++z; CHECK(IS(w, 4.5, -6)); w = z--; CHECK(IS(w, 4.5, -6)); w = --z; CHECK(IS(w, 2.5, -6) && IS(z, 2.5, -6));
    w = 3 - 4.0i;
    f += 1.5; CHECK(IS(f, 2.5f, 2));
    double r = 1; r += w; CHECK(r == 4);
    int i = 7; i -= w; CHECK(i == 4);
    __real__ z = 1; __imag__ z += 7; CHECK(IS(z, 1, 1));
    double *part = &__imag__ z; *part = 9; CHECK(((double *)&z)[1] == 9);
    (__real__ f)++; CHECK(IS(f, 3.5f, 2));
    CHECK(IS(two == 2 ? z : 0, 1, 9) && IS(two == 2 ? 1 : z, 1, 0) && IS((two, w), 3, -4) && IS(z ?: w, 1, 9));
    L l = z; l = l * 2 - 1.0i; l -= w; CHECK(IS(l, -1, 21) && IS((D)l, -1, 21) && l == (F)l);
    CHECK(IS(({ D y = w; y * y; }), -7, -24) && IS(creal(w) + cimag(w) * I, 3, -4) && IS(conj(w), 3, 4) && cabs(w) == 5 && IS(CMPLX(two, -0.0), 2, 0));
}

static void special(void) {
    volatile double inf = INFINITY, zero = 0;
    // a real operand has no imaginary part, not one of 0
    D z = CMPLX(1.0, -0.0);
    CHECK(same(cimag(z + zero), -0.0) && same(cimag(zero - z), 0.0) && same(cimag(z * 1.0), -0.0) && same(cimag(-z), 0.0) && same(creal(-CMPLX(0.0, 1.0)), -0.0));
    z = CMPLX(inf, 2.0) * 2.0; CHECK(IS(z, inf, 4));
    // an infinity stays one (annex G)
    z = CMPLX(inf, inf) * CMPLX(1.0, 1.0); CHECK(isinf(creal(z)) || isinf(cimag(z)));
    volatile float none = NAN, half = 0.5f;
    F lost = CMPLXF(0.0f, half) * CMPLXF(none, none);
    CHECK(isnan(crealf(lost)) && isnan(cimagf(lost)));
    z = CMPLX(inf, NAN) * CMPLX(2.0, 1.0); CHECK(isinf(creal(z)) || isinf(cimag(z)));
    z = CMPLX(1.0, 1.0) / (zero * I); CHECK(isinf(creal(z)) || isinf(cimag(z)));
    z = CMPLX(1.0, 1.0) / CMPLX(inf, inf); CHECK(IS(z, 0, 0));
    F f = CMPLXF(INFINITY, 1.0f) * CMPLXF(INFINITY, 1.0f); CHECK(isinf(crealf(f)));
    // neither too large nor too small on the way
    z = CMPLX(DBL_MAX, DBL_MAX) / CMPLX(DBL_MAX, DBL_MAX); CHECK(IS(z, 1, 0));
    z = CMPLX(DBL_MIN, DBL_MIN) / CMPLX(DBL_MIN, DBL_MIN); CHECK(IS(z, 1, 0));
    CHECK(CMPLX(NAN, 0.0) != CMPLX(NAN, 0.0) && !(CMPLX(0.0, NAN) == 0) && CMPLX(NAN, 0.0));
}

struct One { F f; };
struct Two { D d; };
struct Mixed { F f; int i; };
struct Large { char c; F f; D d[2]; };
static F many(F a, float b, F c, double d, D e, F f, F g, F h, F i) { return a + 2 * b + 3 * c + 4 * d + 5 * e + 6 * f + 7 * g + 8 * h + 9 * i; }
static D full(double a, double b, double c, double d, double e, double f, double g, D x, D y, int i, L l) { return a + b + c + d + e + f + g + x * 2 + y * 3 + i + l; }
static struct One one(struct One a, struct Mixed b) { a.f = ~a.f + b.f * b.i; return a; }
static struct Two two(struct Two a) { a.d = -a.d; return a; }
static struct Large large(struct Large a) { D t = a.d[0]; a.d[0] = a.d[1]; a.d[1] = ~t; a.f *= 2; return a; }
static D product(D a, D b) { return a * b; }
static D sum(int n, ...) {
    va_list ap;
    D r = 0;
    va_start(ap, n);
    for (int i = 0; i < n; i++) {
        r = r * 2 + va_arg(ap, D) + va_arg(ap, int);
        r += va_arg(ap, F);
        r -= va_arg(ap, struct Mixed).f;
        r += va_arg(ap, struct Two).d;
    }
    va_end(ap);
    return r;
}
static void calls(void) {
    const F f = 1 + 2.0fi; const D d = 3 - 4.0i;
    CHECK(IS(many(f, 1, f, 2, d, f, f, f, f), 59, 48));
    CHECK(IS(full(1, 2, 3, 4, 5, 6, 7, d, d, 8, d), 54, -24));
    CHECK(IS(one((struct One){ f }, (struct Mixed){ f, 5 }).f, 6, 8) && IS(two((struct Two){ d }).d, -3, 4));
    struct Large l = { 1, f, { d, I } };
    l = large(l); CHECK(IS(l.f, 2, 4) && IS(l.d[0], 0, 1) && IS(l.d[1], 3, 4) && l.c == 1);
    D (*p)(D, D) = product;
    CHECK(IS(p(f, d), 11, 2) && IS(p(2, 3), 6, 0));
    const struct Mixed m = { f, 1 }; const struct Two t = { d };
    CHECK(IS(sum(3, d, 1, f, m, t, d, 2, f, m, t, d, 3, f, m, t), 53, -56));
}

static D fixed = 1.5 - 2.0i, list[3] = { 1, 2.0 * I, [2] = 3 + 4 * I };
static struct Large inside = { 1, 2.5f, { I, -I } };
static double re = __real__ (3.0 + 4.0i), im = __imag__ (3.0 + 4.0i);
static D folded = (1 + 2.0i) * (3 - 1.0i) / (1.0 + 2.0i), other = ~(1 + 2.0i), made = CMPLX(-0.0, 5);
static F narrow = 1.0f / 3 + 2.0fi;
static int equal = (1 + 0.0i) == 1;
static void constants(void) {
    static D local[] = { 1, -1.0i };
    CHECK(IS(fixed, 1.5, -2) && IS(list[0], 1, 0) && IS(list[1], 0, 2) && IS(list[2], 3, 4) && IS(inside.f, 2.5, 0) && IS(inside.d[0], 0, 1) && IS(inside.d[1], 0, -1));
    CHECK(re == 3 && im == 4 && IS(folded, 3, -1) && IS(other, 1, -2) && same(creal(made), -0.0) && cimag(made) == 5 && IS(narrow, 1.0f / 3, 2) && equal == 1);
    CHECK(IS(local[0], 1, 0) && IS(local[1], 0, -1));
    D open[3] = { fixed, 2 };
    CHECK(IS(open[0], 1.5, -2) && IS(open[1], 2, 0) && IS(open[2], 0, 0));
}

int main(void) {
    types();
    operators();
    special();
    calls();
    constants();
    if (failures) printf("%d failed\n", failures); else puts("complex: passed");
    return failures != 0;
}
