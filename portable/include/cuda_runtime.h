// The part of the CUDA language and runtime API that gpucc uses, on top of gpurt.
// Found instead of NVIDIA's header because portable/include comes first in the include path.
#pragma once
// Standard headers first: several use __noinline__ and friends as attribute names.
#if defined(__GPUCC__)  // compiles the kernels, but not the driver with its containers
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <type_traits>
#else
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <math.h>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <condition_variable>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <memory>
#include <mutex>
#include <queue>
#include <sstream>
#include <string>
#include <string_view>
#include <thread>
#include <type_traits>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#if defined(__x86_64__)
#include <immintrin.h>
#endif
#endif
#include "gpurt.h"
#if defined(_WIN32)
#include <malloc.h>
#endif

#define GPUCC_PORTABLE 1
#define GPUCC_LEX_OFFLOAD 1  // see lex_offload.h

// ---------------------------------------------------------------- language
#define __host__
#define __device__
#define __global__
#define __constant__
#define __shared__ static thread_local
#define __forceinline__ inline
#define __noinline__ __attribute__((noinline))
#define __launch_bounds__(...)

#define threadIdx (::gpurt::tls.cur->tid)
#define blockIdx  (::gpurt::tls.block_idx)
#define blockDim  (::gpurt::tls.block_dim)
#define gridDim   (::gpurt::tls.grid_dim)

using dim3 = gpurt::Dim3;
struct alignas(8)  uint2 { uint32_t x, y; };
struct alignas(8)  int2  { int32_t x, y; };
struct alignas(16) uint4 { uint32_t x, y, z, w; };
struct alignas(16) int4  { int32_t x, y, z, w; };
struct alignas(16) ulonglong2 { unsigned long long x, y; };
static inline uint2 make_uint2(uint32_t x, uint32_t y) { return {x, y}; }
static inline uint4 make_uint4(uint32_t x, uint32_t y, uint32_t z, uint32_t w) { return {x, y, z, w}; }
static inline int4  make_int4(int32_t x, int32_t y, int32_t z, int32_t w) { return {x, y, z, w}; }
static inline ulonglong2 make_ulonglong2(unsigned long long x, unsigned long long y) { return {x, y}; }

// ---------------------------------------------------------------- scalar intrinsics
template <class T> static inline T __ldg(const T* p) { return *p; }
static inline int __popc(uint32_t v)     { return __builtin_popcount(v); }
static inline int __popcll(uint64_t v)   { return __builtin_popcountll(v); }
static inline int __clz(uint32_t v)      { return v ? __builtin_clz(v) : 32; }
static inline int __clzll(uint64_t v)    { return v ? __builtin_clzll(v) : 64; }
static inline int __ffs(int v)           { return __builtin_ffs(v); }
static inline int __ffsll(long long v)   { return __builtin_ffsll(v); }
static inline uint32_t __funnelshift_r(uint32_t lo, uint32_t hi, uint32_t s) {
    return static_cast<uint32_t>(((static_cast<uint64_t>(hi) << 32) | lo) >> (s & 31));
}
static inline unsigned long long clock64() { return gpurt::ticks(); }
static inline void __nanosleep(uint32_t ns) { gpurt::relax(ns); }
static inline void __threadfence()       { __atomic_thread_fence(__ATOMIC_SEQ_CST); }

// ---------------------------------------------------------------- collectives
static inline void __syncthreads() { gpurt::block_barrier(); }
static inline void __syncwarp(uint32_t = 0xFFFFFFFFu) { gpurt::warp_collective(0, false, gpurt::OP_SYNC); }
static inline int __syncthreads_or(int pred) {
    if (pred) gpurt::tls.blk.acc[gpurt::tls.blk.gen & 1] |= 1;
    const uint32_t p = gpurt::block_barrier();
    return static_cast<int>(gpurt::tls.blk.acc[p]);
}
static inline uint32_t __ballot_sync(uint32_t mask, int pred) {
    const uint32_t p = gpurt::warp_collective(0, pred != 0, gpurt::OP_BALLOT);
    return gpurt::tls.cur->warp->pred[p] & mask;
}
static inline int __any_sync(uint32_t mask, int pred) { return __ballot_sync(mask, pred) != 0; }
static inline int __all_sync(uint32_t mask, int pred) { return __ballot_sync(mask, !pred) == 0; }

namespace gpurt {
template <class T> static inline T shuffle(T v, int src) {  // src out of range or absent -> own value
    static_assert(sizeof(T) <= 8 && std::is_trivially_copyable<T>::value, "shuffle payload");
    uint64_t raw = 0;
    memcpy(&raw, &v, sizeof(T));
    const uint32_t p = warp_collective(raw, false, OP_SHUFFLE);
    const Warp& w = *tls.cur->warp;
    if (src < 0 || src > 31 || !((w.present[p] >> src) & 1)) return v;
    memcpy(&v, &w.slot[p][src], sizeof(T));
    return v;
}
}  // namespace gpurt
template <class T> static inline T __shfl_sync(uint32_t, T v, int src) { return gpurt::shuffle(v, src & 31); }
template <class T> static inline T __shfl_up_sync(uint32_t, T v, uint32_t d) { return gpurt::shuffle(v, (int)gpurt::tls.cur->lane - (int)d); }
template <class T> static inline T __shfl_down_sync(uint32_t, T v, uint32_t d) { return gpurt::shuffle(v, (int)(gpurt::tls.cur->lane + d)); }
template <class T> static inline T __shfl_xor_sync(uint32_t, T v, uint32_t m) { return gpurt::shuffle(v, (int)((gpurt::tls.cur->lane ^ m) & 31)); }

// Mask of the lanes that hold the same value as the calling lane.
template <class T> static inline uint32_t __match_any_sync(uint32_t mask, T v) {
    static_assert(sizeof(T) <= 8 && std::is_trivially_copyable<T>::value, "match payload");
    uint64_t raw = 0;
    memcpy(&raw, &v, sizeof(T));
    const uint32_t p = gpurt::warp_collective(raw, false, gpurt::OP_MATCH);
    const gpurt::Warp& w = *gpurt::tls.cur->warp;
    uint32_t same = 0;
    for (uint32_t i = 0; i < 32; i++)
        if (((w.present[p] >> i) & 1) && w.slot[p][i] == raw) same |= 1u << i;
    return same & mask;
}

// ---------------------------------------------------------------- atomics
template <class T> using gpurt_id = typename std::enable_if<true, T>::type;
template <class T> static inline T atomicAdd(T* p, gpurt_id<T> v) { return __atomic_fetch_add(p, v, __ATOMIC_SEQ_CST); }
template <class T> static inline T atomicSub(T* p, gpurt_id<T> v) { return __atomic_fetch_sub(p, v, __ATOMIC_SEQ_CST); }
template <class T> static inline T atomicOr (T* p, gpurt_id<T> v) { return __atomic_fetch_or (p, v, __ATOMIC_SEQ_CST); }
template <class T> static inline T atomicAnd(T* p, gpurt_id<T> v) { return __atomic_fetch_and(p, v, __ATOMIC_SEQ_CST); }
template <class T> static inline T atomicExch(T* p, gpurt_id<T> v) { return __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST); }
template <class T> static inline T atomicCAS(T* p, gpurt_id<T> expect, gpurt_id<T> v) {
    __atomic_compare_exchange_n(p, &expect, v, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    return expect;
}
template <class T> static inline T atomicMax(T* p, gpurt_id<T> v) {
    T old = __atomic_load_n(p, __ATOMIC_SEQ_CST);
    while (old < v && !__atomic_compare_exchange_n(p, &old, v, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {}
    return old;
}
template <class T> static inline T atomicMin(T* p, gpurt_id<T> v) {
    T old = __atomic_load_n(p, __ATOMIC_SEQ_CST);
    while (v < old && !__atomic_compare_exchange_n(p, &old, v, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {}
    return old;
}

// ---------------------------------------------------------------- runtime API (synchronous)
enum cudaError_t { cudaSuccess = 0, cudaErrorInvalidValue = 1, cudaErrorMemoryAllocation = 2 };
static inline const char* cudaGetErrorString(cudaError_t e) {
    return e == cudaSuccess ? "no error" : e == cudaErrorMemoryAllocation ? "out of memory" : "invalid value";
}
enum cudaMemcpyKind { cudaMemcpyHostToHost, cudaMemcpyHostToDevice, cudaMemcpyDeviceToHost, cudaMemcpyDeviceToDevice, cudaMemcpyDefault };
typedef struct gpurt_stream* cudaStream_t;
#if defined(__GPUCC__)
struct gpurt_event { long t; };
#else
struct gpurt_event { std::chrono::steady_clock::time_point t; };
#endif
typedef gpurt_event* cudaEvent_t;
enum { cudaStreamNonBlocking = 1, cudaEventDisableTiming = 2, cudaHostRegisterDefault = 0 };
enum cudaLimit { cudaLimitStackSize };
enum cudaFuncAttribute { cudaFuncAttributePreferredSharedMemoryCarveout };
enum { cudaSharedmemCarveoutMaxL1 = 0 };

static inline cudaError_t gpurt_alloc(void** p, size_t n) {
#if defined(_WIN32)
    *p = _aligned_malloc(n ? n : 1, 256);
#elif defined(__SANITIZE_ADDRESS__)
    if (posix_memalign(p, 256, n ? n : 1)) *p = nullptr;  // exact size, to catch every overflow
#else
    n = (n + 255) & ~size_t(255);
    *p = aligned_alloc(256, n ? n : 256);
#endif
    return *p ? cudaSuccess : cudaErrorMemoryAllocation;
}
template <class T> static inline cudaError_t cudaMalloc(T** p, size_t n) { return gpurt_alloc((void**)p, n); }
template <class T> static inline cudaError_t cudaMallocHost(T** p, size_t n) { return gpurt_alloc((void**)p, n); }
#if defined(_WIN32)
static inline cudaError_t cudaFree(void* p)     { _aligned_free(p); return cudaSuccess; }
#else
static inline cudaError_t cudaFree(void* p)     { free(p); return cudaSuccess; }
#endif
static inline cudaError_t cudaFreeHost(void* p) { return cudaFree(p); }
static inline cudaError_t cudaHostRegister(void*, size_t, unsigned) { return cudaSuccess; }
static inline cudaError_t cudaHostUnregister(void*) { return cudaSuccess; }
static inline cudaError_t cudaMemcpy(void* d, const void* s, size_t n, cudaMemcpyKind) { if (n) memmove(d, s, n); return cudaSuccess; }
static inline cudaError_t cudaMemcpyAsync(void* d, const void* s, size_t n, cudaMemcpyKind k, cudaStream_t = nullptr) { return cudaMemcpy(d, s, n, k); }
static inline cudaError_t cudaMemset(void* d, int v, size_t n) { if (n) memset(d, v, n); return cudaSuccess; }
static inline cudaError_t cudaMemsetAsync(void* d, int v, size_t n, cudaStream_t = nullptr) { return cudaMemset(d, v, n); }

#if !defined(__GPUCC__)
static inline cudaError_t cudaEventCreate(cudaEvent_t* e) { *e = new gpurt_event{std::chrono::steady_clock::now()}; return cudaSuccess; }
static inline cudaError_t cudaEventCreateWithFlags(cudaEvent_t* e, unsigned) { return cudaEventCreate(e); }
static inline cudaError_t cudaEventDestroy(cudaEvent_t e) { delete e; return cudaSuccess; }
static inline cudaError_t cudaEventRecord(cudaEvent_t e, cudaStream_t = nullptr) { e->t = std::chrono::steady_clock::now(); return cudaSuccess; }
static inline cudaError_t cudaEventSynchronize(cudaEvent_t) { return cudaSuccess; }
static inline cudaError_t cudaEventElapsedTime(float* ms, cudaEvent_t a, cudaEvent_t b) {
    *ms = std::chrono::duration<float, std::milli>(b->t - a->t).count();
    return cudaSuccess;
}
#endif
static inline cudaError_t cudaStreamCreateWithFlags(cudaStream_t* s, unsigned) { *s = nullptr; return cudaSuccess; }
static inline cudaError_t cudaStreamSynchronize(cudaStream_t) { return cudaSuccess; }
static inline cudaError_t cudaStreamWaitEvent(cudaStream_t, cudaEvent_t, unsigned) { return cudaSuccess; }
static inline cudaError_t cudaDeviceSynchronize() { return cudaSuccess; }
static inline cudaError_t cudaDeviceSetLimit(cudaLimit, size_t) { return cudaSuccess; }
template <class F> static inline cudaError_t cudaFuncSetAttribute(F, cudaFuncAttribute, int) { return cudaSuccess; }
// One block at a time per worker, see gpurt.h.
template <class F> static inline cudaError_t cudaOccupancyMaxActiveBlocksPerMultiprocessor(int* n, F, int, size_t) { *n = 1; return cudaSuccess; }

struct cudaDeviceProp { char name[256]; int multiProcessorCount, major, minor; size_t totalGlobalMem; };
static inline cudaError_t cudaGetDevice(int* d) { *d = 0; return cudaSuccess; }
static inline cudaError_t cudaGetDeviceProperties(cudaDeviceProp* p, int) {
    snprintf(p->name, sizeof(p->name), "gpurt host (%u workers)", gpurt::worker_count());
    p->multiProcessorCount = (int)gpurt::worker_count();
    p->major = 0; p->minor = 0;
    p->totalGlobalMem = (size_t)gpurt::memory_total();
    return cudaSuccess;
}
static inline cudaError_t cudaMemGetInfo(size_t* free_b, size_t* total_b) {
    *free_b  = (size_t)gpurt::memory_free();
    *total_b = (size_t)gpurt::memory_total();
    return cudaSuccess;
}
