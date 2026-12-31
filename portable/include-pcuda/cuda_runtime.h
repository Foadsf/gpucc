// Adds what AdaptiveCpp's portable CUDA (PCUDA) lacks and gpucc's data-parallel kernels need.
// PCUDA compiles the same CUDA source to SPIR-V, PTX, AMD GCN or host code at run time.
// There are no warp shuffles or ballots here: warp size differs between devices, and
// OpenCL drivers such as rusticl offer no sub-group shuffles.
#pragma once
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <vector>
#include <string>
#include <functional>
#include <memory>
#include <sstream>
#include <fstream>
#include <unordered_map>
#include <algorithm>
#include <time.h>
#include_next <cuda_runtime.h>

#define GPUCC_PORTABLE 1
#define GPUCC_PCUDA 1
#ifndef __forceinline__
#define __forceinline__ inline __attribute__((always_inline))
#endif
#ifndef __noinline__
#define __noinline__ __attribute__((noinline))
#endif
#ifndef __constant__
#define __constant__
#endif
#define __launch_bounds__(...)

template <class T> static inline T __ldg(const T* p) { return *p; }
static inline int __popc(uint32_t v) { return __builtin_popcount(v); }
static inline int __ffs(int v)       { return v ? __builtin_ctz((unsigned)v) + 1 : 0; }
static inline int __clz(uint32_t v)  { return v ? __builtin_clz(v) : 32; }

enum cudaFuncAttribute { cudaFuncAttributePreferredSharedMemoryCarveout };
enum { cudaSharedmemCarveoutMaxL1 = 0 };
template <class F> static inline cudaError_t cudaFuncSetAttribute(F, cudaFuncAttribute, int) { return cudaSuccess; }

// PCUDA events carry no timestamps. Stage timings read as zero; nothing else depends on them.
static inline cudaError_t cudaEventElapsedTime(float* ms, cudaEvent_t, cudaEvent_t) { *ms = 0.0f; return cudaSuccess; }

// Try twice: the Haswell port of rusticl fails the first allocation of a size that is not a
// power of two, and then grants the same request.
template <class T> static inline cudaError_t gpucc_malloc_retry(T** p, size_t n) {
    void* q = nullptr;
    cudaError_t e = cudaMalloc(&q, n);
    if (e != cudaSuccess) e = cudaMalloc(&q, n);
    *p = static_cast<T*>(q);
    return e;
}
#undef cudaMalloc
#define cudaMalloc(p, n) gpucc_malloc_retry((p), (n))
