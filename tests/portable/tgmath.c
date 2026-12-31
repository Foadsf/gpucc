// <tgmath.h>: the function follows from the types of the arguments
#include <tgmath.h>
#include <stdio.h>

static int failures;
#define CHECK(c) do { if (!(c)) { failures++; printf("line %d: %s\n", __LINE__, #c); } } while (0)
#define KIND(x) _Generic((x), float _Complex: 1, double _Complex: 2, long double _Complex: 3, float: 4, double: 5, long double: 6, int: 7, long: 8, default: 0)

int main(void) {
    float f = 4; double d = 9; int i = 16; float complex cf = 3 + 4 * I; double complex cd = -4;
    CHECK(KIND(sqrt(f)) == 4 && KIND(sqrt(d)) == 5 && KIND(sqrt(i)) == 5 && KIND(sqrt(cf)) == 1 && KIND(sqrt(cd)) == 2 && KIND(sqrt(1.0L)) == 6);
    CHECK(KIND(pow(f, i)) == 5 && KIND(pow(f, f)) == 4 && KIND(pow(f, cf)) == 1 && KIND(pow(cf, d)) == 2 && KIND(fabs(cf)) == 4 && KIND(carg(f)) == 4 && KIND(fma(f, f, f)) == 4);
    CHECK(KIND(lround(f)) == 8 && KIND(ilogb(f)) == 7 && KIND(creal(cd)) == 5 && KIND(atan2(f, 1)) == 5 && KIND(ldexp(f, 2)) == 4 && KIND(conj(cf)) == 1);
    CHECK(sqrt(f) == 2 && sqrt(d) == 3 && sqrt(i) == 4 && fabs(cf) == 5 && fabs(-d) == 9 && creal(sqrt(cd)) == 0 && cimag(sqrt(cd)) == 2);
    CHECK(pow(2, 10) == 1024 && fmax(f, 7) == 7 && ldexp(f, 3) == 32 && floor(2.5f) == 2 && creal(exp(cd * 0)) == 1 && carg(f) == 0 && fma(2, 3, 4) == 10);
    if (failures) printf("%d failed\n", failures); else puts("tgmath: passed");
    return failures != 0;
}
