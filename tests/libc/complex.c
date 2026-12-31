// The functions of <complex.h>, with gpucc's own support functions, since there is no libgcc here.
#include <complex.h>
#include <math.h>
#include <stdio.h>

static double part(double x) { return fabs(x) < 1e-300 ? 0 : x; }
static void show(const char *name, double complex z) { printf(" %s %.13g,%.13g", name, part(creal(z)), part(cimag(z))); }
static void showf(const char *name, float complex z) { printf(" %s %.5g,%.5g", name, part(crealf(z)), part(cimagf(z))); }

#define ALL(X) X(cacos) X(cacosh) X(casin) X(casinh) X(catan) X(catanh) X(ccos) X(ccosh) X(cexp) X(clog) X(conj) X(cproj) X(csin) X(csinh) X(csqrt) X(ctan) X(ctanh)
#define CALL(name) show(#name, name(z)); showf(#name "f", name##f((float complex)z)); show(#name "l", name##l(z));
#define REAL(name) printf(" %s %.13g %.5g %.13g", #name, part(name(z)), part(name##f(z)), part((double)name##l(z)));

int main(void) {
    static const double complex points[] = { 0.5 + 0.25 * I, -1.5 + 2.0 * I, 3.0 - 0.75 * I, -0.125 - 0.5 * I, 1.0, 2.0 * I, __builtin_complex(-4.0, -0.0), __builtin_complex(-4.0, 0.0), 30.0 + 30.0 * I };
    for (unsigned i = 0; i < sizeof points / sizeof points[0]; i++) {
        const double complex z = points[i];
        show("z", z);
        ALL(CALL)
        REAL(cabs) REAL(carg) REAL(creal) REAL(cimag)
        show("cpow", cpow(z, 1.5 - 0.5 * I)); showf("cpowf", cpowf(z, 2.0f)); show("cpowl", cpowl(z, 0.5L * I));
        show("quotient", (1.0 - 2.0 * I) / (z + 1e-3)); showf("quotientf", (1.0f - 2.0fi) / (float complex)(z + 1e-3f)); show("square", z * z);
        printf("\n");
    }
    // Infinities, zeros and what is not a number
    static const double special[] = { 0.0, -0.0, 1.0, -INFINITY, INFINITY, NAN };
    for (int i = 0; i < 36; i++) {
        const double complex z = __builtin_complex(special[i / 6], special[i % 6]), a = csqrt(z), b = cproj(z), c = z * __builtin_complex((double)INFINITY, 1.0), d = 1.0 / z, e = z / __builtin_complex(-(double)INFINITY, 2.0);
        const double v[] = { creal(a), cimag(a), creal(b), cimag(b), creal(c), cimag(c), creal(d), cimag(d), creal(e), cimag(e), cabs(z) };
        for (int k = 0; k < 11; k++) printf(isnan(v[k]) ? " nan" : " %g", v[k]);
        printf("\n");
    }
    // 128-bit integers
    __int128 n = 1;
    for (int i = 0; i < 30; i++) n = n * -17 + i;
    unsigned __int128 u = n;
    printf("%.17g %.9g %lx %lx %lx\n", (double)n, (float)u, (long)(n / 1000003), (long)(u % (u >> 70)), (long)(__int128)-1.5e20);
    return 0;
}
