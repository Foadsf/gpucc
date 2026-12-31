#define _GNU_SOURCE
#include <stdio.h>
#include <math.h>

#include <fenv.h>
#include <stdint.h>
#include <string.h>

#undef sin
#undef cos
static uint64_t h;
static void H(double d) {
    uint64_t u;
    if(d!=d) d=NAN;
    memcpy(&u,&d,8);
    if(d!=d) u=0x7ff8000000000000;
    h=(h^u)*1099511628211ull;
    h^=h>>29;
}
static double xs[400];
static int nx;
#define T1(FN) { h=1; for(int i=0;i<nx;i++){ H((FN)(xs[i])); } printf(#FN " %016llx",(unsigned long long)h); h=1; for(int i=0;i<nx;i++) H((FN##f)((float)xs[i])); printf(" %016llx",(unsigned long long)h); h=1; for(int i=0;i<nx;i++) H((FN##l)(xs[i])); printf(" %016llx\n",(unsigned long long)h); }
#define T2(FN) { h=1; for(int i=0;i<nx;i++) for(int j=0;j<nx;j+=3) H((FN)(xs[i],xs[j])); printf(#FN " %016llx",(unsigned long long)h); h=1; for(int i=0;i<nx;i++) for(int j=0;j<nx;j+=3) H((FN##f)(xs[i],xs[j])); printf(" %016llx",(unsigned long long)h);  h=1; for(int i=0;i<nx;i++) for(int j=0;j<nx;j+=3) H((FN##l)(xs[i],xs[j])); printf(" %016llx\n",(unsigned long long)h); }

int main(void) {
    double v[]={0,-0.0,1,-1,0.5,-0.5,2,-2,3.7,-3.7,1e-10,1e10,-1e10,1e300,-1e300,1e-300,5e-324,INFINITY,-INFINITY,NAN,0.1,0.9,1.1,-0.99999,3.14159265358979,1.5707963267949,709.7,-745.1,100.5,1e5,123456.789,4503599627370497.5,9007199254740993.0,1e22};
    for(int i=0;i<34;i++) xs[nx++]=v[i];
    double r=0.37;
    for(int i=0;i<200;i++) {
        r=r*3.9*(1-r);
        xs[nx++]=(r-.5)*(i%5==0?1000:i%5==1?1e-3:i%5==2?10:i%5==3?1:1e8);
    }
    T1(sin) T1(cos) T1(tan) T1(asin) T1(acos) T1(atan) T1(sinh) T1(cosh) T1(tanh) T1(asinh) T1(acosh) T1(atanh) T1(exp) T1(exp2) T1(expm1) T1(log) T1(log2) T1(log10) T1(log1p) T1(sqrt) T1(cbrt) T1(erf) T1(erfc) T1(tgamma) T1(lgamma) T1(floor) T1(ceil) T1(trunc) T1(round) T1(rint) T1(nearbyint) T1(fabs) T1(logb) T1(exp10)  T2(pow) T2(fmod) T2(atan2) T2(hypot) T2(remainder) T2(copysign) T2(nextafter) T2(fdim) T2(fmin) T2(fmax)  h=1;
    for(int i=0;i<nx;i++) {
        H((j0)(xs[i]));
        H((j1)(xs[i]));
        H((y0)(xs[i]));
        H((y1)(xs[i]));
        H((jn)(3,xs[i]));
        H((yn)(2,xs[i]));
        int e;
        H((frexp)(xs[i],&e));
        if(isfinite(xs[i])&&xs[i]) H(e);
        double ip;
        H((modf)(xs[i],&ip));
        H(ip);
        H((ldexp)(xs[i],-3));
        H((scalbln)(xs[i],900));
        if(fabs(xs[i])<1e9) {
            H((lrint)(xs[i]));
            H((llround)(xs[i]));
            H((ilogb)(xs[i]?xs[i]:1));
        }
    }
    printf("misc %016llx\n",(unsigned long long)h);
    h=1;
    for(int i=0;i<nx;i++) for(int j=0;j<nx;j+=5) for(int k=0;k<nx;k+=31) {
        H((fma)(xs[i],xs[j],xs[k]));
        H((fmaf)(xs[i],xs[j],xs[k]));
    }
    printf("fma %016llx\n",(unsigned long long)h);
    int md[]={FE_TONEAREST,FE_DOWNWARD,FE_UPWARD,FE_TOWARDZERO};
    for(int i=0;i<4;i++) {
        printf("%d ",fesetround(md[i]));
        volatile double a=1,b=3;
        printf("%.17g %.17g %g %g %ld\n",a/b,-a/b,(rint)(2.5),(rint)(-1.5),(lrint)(1.2));
    }
    fesetround(FE_TONEAREST);
    feclearexcept(FE_ALL_EXCEPT);
    volatile double z=0;
    volatile double q=1/z;
    printf("%d %d\n",!!fetestexcept(FE_DIVBYZERO),!!fetestexcept(FE_INVALID));
    feraiseexcept(FE_INVALID);
    printf("%d\n",!!fetestexcept(FE_INVALID));
    fenv_t en;
    feholdexcept(&en);
    printf("%d\n",fetestexcept(FE_ALL_EXCEPT));
    feupdateenv(&en);
    printf("%d\n",!!fetestexcept(FE_INVALID));
    return 0;
}
