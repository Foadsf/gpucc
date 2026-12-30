// The stack of kernels that recurse as deeply as the program they compile: C++ and SPIR-V.
#pragma once
#include "common.cuh"

// Between two checks of the depth, a compiler uses less stack than this.
constexpr uint32_t GPU_STACK_RESERVE = 24576;

// The address below which the stack must not grow, for a thread that has this many bytes; 0 if the size is not known.
static __device__ __forceinline__ uintptr_t gpu_stack_floor(const void* top, uint32_t bytes) {
    return bytes ? (uintptr_t)top - bytes + GPU_STACK_RESERVE : 0;
}

// Up to half of the free memory is stack for as long as this lives. Make it after the memory of the kernel is allocated.
struct GpuDeepStack {
    uint32_t bytes = 0;
#if !defined(GPUCC_PORTABLE)
    GpuDeepStack() {
        size_t free_bytes = 0, total = 0;
        CUDA_CHECK(cudaMemGetInfo(&free_bytes, &total));
        const size_t threads = (size_t)gpu_dev_info().sm_count * 2048;   // the driver keeps a stack for every thread that can run
        bytes = (uint32_t)(std::min<size_t>(std::max<size_t>(free_bytes / 2 / threads, GPU_STACK), 511 << 10) & ~(size_t)1023);
        CUDA_CHECK(cudaDeviceSetLimit(cudaLimitStackSize, bytes));
    }
    ~GpuDeepStack() { CUDA_CHECK(cudaDeviceSetLimit(cudaLimitStackSize, GPU_STACK)); }
#else
    GpuDeepStack() {}
#endif
    GpuDeepStack(const GpuDeepStack&) = delete;
    GpuDeepStack& operator=(const GpuDeepStack&) = delete;
};
