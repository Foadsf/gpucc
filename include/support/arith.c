// The functions that a program needs for operations which take more than a few instructions: division of 128-bit integers,
// their conversion from and to floating-point numbers, multiplication and division of complex numbers. The names and
// meanings are those of libgcc, whose functions take their place where it is linked. gpucc's linker compiles this file
// when a program refers to one of them and no library has it.
//
// gpucc computes with a long double as with a double, so there are no functions for long double.
typedef __int128 i128;
typedef unsigned __int128 u128;
typedef unsigned long u64;
typedef unsigned int u32;

#define SUPPORT __attribute__((weak))
#define LOW(x) ((u64)(x))
#define HIGH(x) ((u64)((x) >> 64))

static u64 bits_of(double x) { union { double d; u64 u; } v = { x }; return v.u; }
static double of_bits(u64 x) { union { u64 u; double d; } v = { x }; return v.d; }

// ---- 128-bit integers

// (high:low) / by, for high < by. Two digits of 32 bits, as by hand (Knuth, 4.3.1, algorithm D).
static u64 divide_long(u64 high, u64 low, u64 by, u64 *rest) {
    const int s = __builtin_clzll(by);
    by <<= s;
    if (s) high = high << s | low >> (64 - s);
    low <<= s;
    const u64 b1 = by >> 32, b0 = (u32)by, digits[2] = { low >> 32, (u32)low };
    u64 q = 0;
    for (int i = 0; i < 2; i++) {
        u64 d = high / b1, r = high % b1;
        while (d >> 32 || d * b0 > (r << 32 | digits[i])) {
            d--;
            r += b1;
            if (r >> 32) break;
        }
        high = (high << 32 | digits[i]) - d * by;
        q = q << 32 | d;
    }
    *rest = high >> s;
    return q;
}

static u128 divide(u128 a, u128 b, u128 *rest) {
    u64 r;
    if (HIGH(b) == 0) {
        const u64 by = LOW(b), high = HIGH(a) / by;  // a division by 0 ends the program here
        if (HIGH(a) == 0) { *rest = LOW(a) % by; return LOW(a) / by; }
        const u64 low = divide_long(HIGH(a) % by, LOW(a), by, &r);
        *rest = r;
        return (u128)high << 64 | low;
    }
    if (a < b) { *rest = a; return 0; }
    // The quotient has at most 64 bits. Dividing by the first 64 bits of b gives it, or one more.
    const int s = __builtin_clzll(HIGH(b));
    const u128 half = a >> 1;
    u64 q = s ? divide_long(HIGH(half), LOW(half), HIGH(b << s), &r) >> (63 - s) : divide_long(HIGH(half), LOW(half), HIGH(b), &r) >> 63;
    if (q) q--;
    a -= b * q;
    if (a >= b) { a -= b; q++; }
    *rest = a;
    return q;
}

SUPPORT u128 __udivti3(u128 a, u128 b) { u128 r; return divide(a, b, &r); }
SUPPORT u128 __umodti3(u128 a, u128 b) { u128 r; divide(a, b, &r); return r; }
SUPPORT i128 __divti3(i128 a, i128 b) {
    u128 r;
    const u128 q = divide(a < 0 ? -(u128)a : a, b < 0 ? -(u128)b : b, &r);
    return (a < 0) != (b < 0) ? -q : q;
}
SUPPORT i128 __modti3(i128 a, i128 b) {
    u128 r;
    divide(a < 0 ? -(u128)a : a, b < 0 ? -(u128)b : b, &r);
    return a < 0 ? -r : r;
}

// The first 64 bits of a, with all lost ones in the last: rounding that rounds a itself.
static u64 leading(u128 a, int *shift) {
    *shift = 0;
    if (HIGH(a) == 0) return LOW(a);
    const int s = __builtin_clzll(HIGH(a));
    *shift = 64 - s;
    a <<= s;
    return HIGH(a) | (LOW(a) != 0);
}
static double power(int n) { return of_bits((u64)(1023 + n) << 52); }

SUPPORT double __floatuntidf(u128 a) { int s; const u64 top = leading(a, &s); return (double)top * power(s); }
SUPPORT float __floatuntisf(u128 a) { int s; const u64 top = leading(a, &s); return (float)top * (float)power(s); }
SUPPORT double __floattidf(i128 a) { return a < 0 ? -__floatuntidf(-(u128)a) : __floatuntidf(a); }
SUPPORT float __floattisf(i128 a) { return a < 0 ? -__floatuntisf(-(u128)a) : __floatuntisf(a); }

SUPPORT u128 __fixunsdfti(double x) {
    if (!(x >= 1.0)) return 0;
    const u64 b = bits_of(x);
    const int e = (int)(b >> 52) - 1075;
    const u64 m = (b & 0xFFFFFFFFFFFFFul) | 1ul << 52;
    return e < 0 ? m >> -e : e < 76 ? (u128)m << e : ~(u128)0;
}
SUPPORT i128 __fixdfti(double x) {
    const int minus = x < 0;
    if (minus) x = -x;
    if (x >= power(127)) return minus ? (i128)((u128)1 << 127) : (i128)~((u128)1 << 127);
    const u128 v = __fixunsdfti(x);
    return minus ? -v : v;
}
SUPPORT u128 __fixunssfti(float x) { return __fixunsdfti(x); }
SUPPORT i128 __fixsfti(float x) { return __fixdfti(x); }

// ---- Complex numbers: C99, annex G. A result that is not a number in both parts is wrong if an operand is infinite.

#define ABS(x) of_bits(bits_of(x) & ~(1ul << 63))
#define INFINITE(x) (ABS(x) == __builtin_inf())
#define FINITE(x) (ABS(x) < __builtin_inf())
static double sign_of(double x, double sign) { return of_bits((bits_of(x) & ~(1ul << 63)) | (bits_of(sign) & 1ul << 63)); }
#define UNIT(x) x = sign_of(INFINITE(x) ? 1.0 : 0.0, x)
#define NUMBER(x) if (x != x) x = sign_of(0.0, x)

SUPPORT _Complex double __muldc3(double a, double b, double c, double d) {
    const double ac = a * c, bd = b * d, ad = a * d, bc = b * c;
    double x = ac - bd, y = ad + bc;
    if (x != x && y != y) {
        int again = 0;
        if (INFINITE(a) || INFINITE(b)) { UNIT(a); UNIT(b); NUMBER(c); NUMBER(d); again = 1; }
        if (INFINITE(c) || INFINITE(d)) { UNIT(c); UNIT(d); NUMBER(a); NUMBER(b); again = 1; }
        if (!again && (INFINITE(ac) || INFINITE(bd) || INFINITE(ad) || INFINITE(bc))) { NUMBER(a); NUMBER(b); NUMBER(c); NUMBER(d); again = 1; }
        if (again) { x = __builtin_inf() * (a * c - b * d); y = __builtin_inf() * (a * d + b * c); }
    }
    return __builtin_complex(x, y);
}

// The products of floats are exact as doubles, but the rounding of each one belongs to the result.
SUPPORT _Complex float __mulsc3(float a, float b, float c, float d) {
    const float ac = a * c, bd = b * d, ad = a * d, bc = b * c;
    float x = ac - bd, y = ad + bc;
    if (x != x && y != y) {
        int again = 0;
        if (INFINITE(a) || INFINITE(b)) { UNIT(a); UNIT(b); NUMBER(c); NUMBER(d); again = 1; }
        if (INFINITE(c) || INFINITE(d)) { UNIT(c); UNIT(d); NUMBER(a); NUMBER(b); again = 1; }
        if (!again && (INFINITE(ac) || INFINITE(bd) || INFINITE(ad) || INFINITE(bc))) { NUMBER(a); NUMBER(b); NUMBER(c); NUMBER(d); again = 1; }
        if (again) { x = (float)__builtin_inf() * (a * c - b * d); y = (float)__builtin_inf() * (a * d + b * c); }
    }
    return __builtin_complex(x, y);
}

// What the usual formula leaves out: both parts are not numbers.
static void divide_special(double a, double b, double c, double d, double *x, double *y) {
    if (c == 0.0 && d == 0.0 && (a == a || b == b)) {
        *x = sign_of(__builtin_inf(), c) * a;
        *y = sign_of(__builtin_inf(), c) * b;
    } else if ((INFINITE(a) || INFINITE(b)) && FINITE(c) && FINITE(d)) {
        UNIT(a); UNIT(b);
        *x = __builtin_inf() * (a * c + b * d);
        *y = __builtin_inf() * (b * c - a * d);
    } else if ((INFINITE(c) || INFINITE(d)) && FINITE(a) && FINITE(b)) {
        UNIT(c); UNIT(d);
        *x = 0.0 * (a * c + b * d);
        *y = 0.0 * (b * c - a * d);
    }
}

// (a + b q) / n, where q = d / c. If q or b q is too small for a double, the factors go in another order.
static double quotient_part(double a, double b, double c, double d, double q, double n) {
    if (q == 0.0) return (a + d * (b / c)) / n;
    const double bq = b * q;
    return bq != 0.0 || b == 0.0 ? (a + bq) / n : a / n + (b / n) * q;
}

// Smith's method with the corrections of Baudin and Smith (A robust complex division in Scilab, 2012)
SUPPORT _Complex double __divdc3(double a, double b, double c, double d) {
    const double a0 = a, b0 = b, c0 = c, d0 = d, big = power(1022), small = power(-969), up = power(106);
    double scale = 1.0, x, y;
    const double ab = ABS(a) < ABS(b) ? ABS(b) : ABS(a), cd = ABS(c) < ABS(d) ? ABS(d) : ABS(c);
    if (ab >= big) { a *= 0.5; b *= 0.5; scale *= 2.0; }
    else if (ab <= small) { a *= up; b *= up; scale /= up; }
    if (cd >= big) { c *= 0.5; d *= 0.5; scale *= 0.5; }
    else if (cd <= small) { c *= up; d *= up; scale *= up; }
    if (ABS(d) <= ABS(c)) {
        const double q = d / c, n = c + d * q;
        x = quotient_part(a, b, c, d, q, n);
        y = quotient_part(b, -a, c, d, q, n);
    } else {
        const double q = c / d, n = d + c * q;
        x = quotient_part(b, a, d, c, q, n);
        y = quotient_part(-a, b, d, c, q, n);
    }
    x *= scale;
    y *= scale;
    if (x != x && y != y) divide_special(a0, b0, c0, d0, &x, &y);
    return __builtin_complex(x, y);
}

// Nothing overflows or gets lost when double does it.
SUPPORT _Complex float __divsc3(float a, float b, float c, float d) {
    const double n = (double)c * c + (double)d * d;
    double x = ((double)a * c + (double)b * d) / n, y = ((double)b * c - (double)a * d) / n;
    if (x != x && y != y) divide_special(a, b, c, d, &x, &y);
    return __builtin_complex((float)x, (float)y);
}
