// The C library's header. glibc leaves CMPLX out for C99 and for compilers that do not define __GNUC__.
#ifndef _GPUCC_COMPLEX_H
#define _GPUCC_COMPLEX_H 1
#include_next <complex.h>
#if !defined CMPLX && !defined __cplusplus
#define CMPLX(x, y) __builtin_complex((double)(x), (double)(y))
#define CMPLXF(x, y) __builtin_complex((float)(x), (float)(y))
#define CMPLXL(x, y) __builtin_complex((long double)(x), (long double)(y))
#endif
#endif
