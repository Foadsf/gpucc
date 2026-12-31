// Device side only: maps the CUDA dialect to OpenCL's built-in functions, for
//   clang++ -x hip --offload=spirv64  ->  LLVM IR  ->  llvm-spirv  ->  portable SPIR-V.
// The result needs no vendor toolkit. Any OpenCL driver that takes SPIR-V can load it.
#pragma once
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <algorithm>
#include <string>
#include <vector>
#define GPUCC_PORTABLE 1
#define GPUCC_SPIRV 1
#define GPUCC_DEVICE_ONLY 1

#define __host__   __attribute__((host))
#define __device__ __attribute__((device))
#define __global__ __attribute__((global))
#define __shared__ __attribute__((shared))
#define __constant__ __attribute__((constant))
#define __forceinline__ inline __attribute__((always_inline))
#define __noinline__ __attribute__((noinline))
#define __launch_bounds__(...)

// OpenCL C built-ins under their mangled names; llvm-spirv turns them into SPIR-V built-ins.
extern "C" __device__ __attribute__((const)) size_t _Z12get_local_idj(uint32_t);
extern "C" __device__ __attribute__((const)) size_t _Z12get_group_idj(uint32_t);
extern "C" __device__ __attribute__((const)) size_t _Z14get_local_sizej(uint32_t);
extern "C" __device__ __attribute__((const)) size_t _Z14get_num_groupsj(uint32_t);
extern "C" __device__ __attribute__((convergent)) void _Z7barrierj(uint32_t);

#define GPUCC_DIM(NAME, FN) struct NAME { \
    __declspec(property(get = gx)) uint32_t x; __declspec(property(get = gy)) uint32_t y; __declspec(property(get = gz)) uint32_t z; \
    __device__ static __forceinline__ uint32_t gx() { return (uint32_t)FN(0); } \
    __device__ static __forceinline__ uint32_t gy() { return (uint32_t)FN(1); } \
    __device__ static __forceinline__ uint32_t gz() { return (uint32_t)FN(2); } }
GPUCC_DIM(gpucc_tid, _Z12get_local_idj);
GPUCC_DIM(gpucc_bid, _Z12get_group_idj);
GPUCC_DIM(gpucc_bdim, _Z14get_local_sizej);
GPUCC_DIM(gpucc_gdim, _Z14get_num_groupsj);
#define threadIdx (gpucc_tid{})
#define blockIdx  (gpucc_bid{})
#define blockDim  (gpucc_bdim{})
#define gridDim   (gpucc_gdim{})

__device__ __forceinline__ void __syncthreads() { _Z7barrierj(1u | 2u); }  // local and global memory
template <class T> __device__ __forceinline__ T __ldg(const T* p) { return *p; }
__device__ __forceinline__ int __popc(uint32_t v) { return __builtin_popcount(v); }
__device__ __forceinline__ int __ffs(int v)       { return v ? __builtin_ctz((unsigned)v) + 1 : 0; }
__device__ __forceinline__ int __clz(uint32_t v)  { return v ? __builtin_clz(v) : 32; }
__device__ __forceinline__ int __clzll(uint64_t v) { return v ? __builtin_clzll(v) : 64; }

extern "C" __device__ __attribute__((const)) double _Z5ldexpdi(double, int);
extern "C" __device__ __attribute__((const)) double _Z3powdd(double, double);
__device__ __forceinline__ double ldexp(double x, int e)   { return _Z5ldexpdi(x, e); }
__device__ __forceinline__ double pow(double x, double y)  { return _Z3powdd(x, y); }
__device__ __forceinline__ void* memcpy(void* d, const void* s, size_t n) { return __builtin_memcpy(d, s, n); }

// Only a hint for threads that wait; SPIR-V has nothing like it.
__device__ __forceinline__ void __nanosleep(unsigned) {}

// Host-side names that the shared headers mention. No host code is generated.
enum cudaError_t { cudaSuccess };
struct cudaDeviceProp { int multiProcessorCount, major, minor; size_t totalGlobalMem; };
enum cudaFuncAttribute { cudaFuncAttributePreferredSharedMemoryCarveout };
enum { cudaSharedmemCarveoutMaxL1 };
const char* cudaGetErrorString(cudaError_t);
cudaError_t cudaGetDevice(int*);
cudaError_t cudaGetDeviceProperties(cudaDeviceProp*, int);
cudaError_t cudaFuncSetAttribute(const void*, cudaFuncAttribute, int);
