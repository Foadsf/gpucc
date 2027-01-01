#ifndef _GPUCC_STDDEF_H
#define _GPUCC_STDDEF_H

typedef unsigned long size_t;
typedef long ptrdiff_t;
#if !defined(__wchar_t_defined) && !defined(__cplusplus)
#define __wchar_t_defined 1
#ifdef __WCHAR_TYPE__
typedef __WCHAR_TYPE__ wchar_t;
#else
typedef int wchar_t;
#endif
#endif
typedef struct {
    long long __ll;
    long double __ld;
} max_align_t;
#ifdef __cplusplus
namespace std { typedef decltype(nullptr) nullptr_t; }
using std::nullptr_t;
#endif

#ifndef NULL
#ifdef __cplusplus
#define NULL 0L
#else
#define NULL ((void *)0)
#endif
#endif

#define offsetof(type, member) __builtin_offsetof(type, member)

#endif
