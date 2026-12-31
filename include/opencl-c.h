/* OpenCL C for gpucc. Included in front of every .cl file; the built-in functions are in the compiler. */
#ifndef __GPUCC_OPENCL_H
#define __GPUCC_OPENCL_H

#define __global   __attribute__((address_space(1)))
#define __constant __attribute__((address_space(2)))
#define __local    __attribute__((address_space(3)))
#define __private
#define __kernel   __attribute__((__cl_kernel))
#define global     __global
#define constant   __constant
#define local      __local
#define private    __private
#define kernel     __kernel

typedef unsigned char uchar;
typedef unsigned short ushort;
typedef unsigned int uint;
typedef unsigned long ulong;
#if defined(__VULKAN__) || defined(__OPENGL__)
typedef unsigned int size_t;
typedef int ptrdiff_t;
typedef int intptr_t;
typedef unsigned int uintptr_t;
#else
typedef unsigned long size_t;
typedef long ptrdiff_t;
typedef long intptr_t;
typedef unsigned long uintptr_t;
#endif

typedef __attribute__((ext_vector_type(2))) char char2; typedef __attribute__((ext_vector_type(3))) char char3; typedef __attribute__((ext_vector_type(4))) char char4; typedef __attribute__((ext_vector_type(8))) char char8; typedef __attribute__((ext_vector_type(16))) char char16;
typedef __attribute__((ext_vector_type(2))) unsigned char uchar2; typedef __attribute__((ext_vector_type(3))) unsigned char uchar3; typedef __attribute__((ext_vector_type(4))) unsigned char uchar4; typedef __attribute__((ext_vector_type(8))) unsigned char uchar8; typedef __attribute__((ext_vector_type(16))) unsigned char uchar16;
typedef __attribute__((ext_vector_type(2))) short short2; typedef __attribute__((ext_vector_type(3))) short short3; typedef __attribute__((ext_vector_type(4))) short short4; typedef __attribute__((ext_vector_type(8))) short short8; typedef __attribute__((ext_vector_type(16))) short short16;
typedef __attribute__((ext_vector_type(2))) unsigned short ushort2; typedef __attribute__((ext_vector_type(3))) unsigned short ushort3; typedef __attribute__((ext_vector_type(4))) unsigned short ushort4; typedef __attribute__((ext_vector_type(8))) unsigned short ushort8; typedef __attribute__((ext_vector_type(16))) unsigned short ushort16;
typedef __attribute__((ext_vector_type(2))) int int2; typedef __attribute__((ext_vector_type(3))) int int3; typedef __attribute__((ext_vector_type(4))) int int4; typedef __attribute__((ext_vector_type(8))) int int8; typedef __attribute__((ext_vector_type(16))) int int16;
typedef __attribute__((ext_vector_type(2))) unsigned int uint2; typedef __attribute__((ext_vector_type(3))) unsigned int uint3; typedef __attribute__((ext_vector_type(4))) unsigned int uint4; typedef __attribute__((ext_vector_type(8))) unsigned int uint8; typedef __attribute__((ext_vector_type(16))) unsigned int uint16;
typedef __attribute__((ext_vector_type(2))) long long2; typedef __attribute__((ext_vector_type(3))) long long3; typedef __attribute__((ext_vector_type(4))) long long4; typedef __attribute__((ext_vector_type(8))) long long8; typedef __attribute__((ext_vector_type(16))) long long16;
typedef __attribute__((ext_vector_type(2))) unsigned long ulong2; typedef __attribute__((ext_vector_type(3))) unsigned long ulong3; typedef __attribute__((ext_vector_type(4))) unsigned long ulong4; typedef __attribute__((ext_vector_type(8))) unsigned long ulong8; typedef __attribute__((ext_vector_type(16))) unsigned long ulong16;
typedef __attribute__((ext_vector_type(2))) float float2; typedef __attribute__((ext_vector_type(3))) float float3; typedef __attribute__((ext_vector_type(4))) float float4; typedef __attribute__((ext_vector_type(8))) float float8; typedef __attribute__((ext_vector_type(16))) float float16;
typedef __attribute__((ext_vector_type(2))) double double2; typedef __attribute__((ext_vector_type(3))) double double3; typedef __attribute__((ext_vector_type(4))) double double4; typedef __attribute__((ext_vector_type(8))) double double8; typedef __attribute__((ext_vector_type(16))) double double16;

typedef struct { ushort __bits; } half;  // only in memory: vload_half, vstore_half

#define bool  _Bool
#define true  1
#define false 0
#define NULL  ((void *)0)

#define CLK_LOCAL_MEM_FENCE  1
#define CLK_GLOBAL_MEM_FENCE 2
typedef uint cl_mem_fence_flags;

#define vec_step(x) (sizeof(x) / sizeof((x).s0))

#define CHAR_BIT  8
#define CHAR_MAX  SCHAR_MAX
#define CHAR_MIN  SCHAR_MIN
#define SCHAR_MAX 127
#define SCHAR_MIN (-127 - 1)
#define UCHAR_MAX 255
#define SHRT_MAX  32767
#define SHRT_MIN  (-32767 - 1)
#define USHRT_MAX 65535
#define INT_MAX   2147483647
#define INT_MIN   (-2147483647 - 1)
#define UINT_MAX  0xffffffffU
#define LONG_MAX  0x7fffffffffffffffL
#define LONG_MIN  (-0x7fffffffffffffffL - 1)
#define ULONG_MAX 0xffffffffffffffffUL

#define FLT_DIG        6
#define FLT_MANT_DIG   24
#define FLT_MAX_10_EXP 38
#define FLT_MAX_EXP    128
#define FLT_MIN_10_EXP (-37)
#define FLT_MIN_EXP    (-125)
#define FLT_RADIX      2
#define FLT_MAX        0x1.fffffep127f
#define FLT_MIN        0x1.0p-126f
#define FLT_EPSILON    0x1.0p-23f
#define MAXFLOAT       0x1.fffffep127f
#define HUGE_VALF      as_float(0x7f800000)
#define INFINITY       as_float(0x7f800000)
#define NAN            as_float(0x7fc00000)
#define DBL_MAX        0x1.fffffffffffffp1023
#define DBL_MIN        0x1.0p-1022
#define DBL_EPSILON    0x1.0p-52

#define M_E_F        2.71828182845904523536028747135266250f
#define M_LOG2E_F    1.44269504088896340735992468100189214f
#define M_LOG10E_F   0.434294481903251827651128918916605082f
#define M_LN2_F      0.693147180559945309417232121458176568f
#define M_LN10_F     2.30258509299404568401799145468436421f
#define M_PI_F       3.14159265358979323846264338327950288f
#define M_PI_2_F     1.57079632679489661923132169163975144f
#define M_PI_4_F     0.785398163397448309615660845819875721f
#define M_1_PI_F     0.318309886183790671537767526745028724f
#define M_2_PI_F     0.636619772367581343075535053490057448f
#define M_2_SQRTPI_F 1.12837916709551257389615890312154517f
#define M_SQRT2_F    1.41421356237309504880168872420969808f
#define M_SQRT1_2_F  0.707106781186547524400844362104849039f
#define M_E          2.71828182845904523536028747135266250
#define M_LN2        0.693147180559945309417232121458176568
#define M_LN10       2.30258509299404568401799145468436421
#define M_PI         3.14159265358979323846264338327950288
#define M_PI_2       1.57079632679489661923132169163975144
#define M_PI_4       0.785398163397448309615660845819875721
#define M_1_PI       0.318309886183790671537767526745028724
#define M_2_PI       0.636619772367581343075535053490057448
#define M_SQRT2      1.41421356237309504880168872420969808
#define M_SQRT1_2    0.707106781186547524400844362104849039

typedef int __gpucc_opencl; /* the file itself starts behind this */
#endif
