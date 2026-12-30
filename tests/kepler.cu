// Shows an error of ptxas (CUDA 11.8) for Kepler cards on the card itself, and that gpucc's way around it works:
//   nvcc -rdc=true -arch=sm_35 -ccbin g++-11 tests/kepler.cu -o kepler && ./kepler
// scripts/kepler.py finds it in the machine code. With --ptxas-options=-O0 it does not appear.
#include <cuda_runtime.h>
#include <stdint.h>
#include <stdio.h>

// An atomic addition in a function that calls itself: one thread adds for all, the others do not wait for the result.
__device__ __noinline__ uint32_t add(uint32_t* p, uint32_t v) { return atomicAdd(p, v); }

template <bool APART> struct Numbers {
    uint32_t *count, *given;
    const uint32_t* next;
    uint32_t sum;
    __device__ __noinline__ uint32_t take(uint32_t v, int depth) {
        if (next[v] == 0) return v;
        const uint32_t end = take(next[v], depth + 1);
        const uint32_t id = APART ? add(count, 1u) : atomicAdd(count, 1u);
        if (id < 4096) { given[id] += 1; sum += id; }
        return end;
    }
};
template <bool APART> __global__ void numbers(uint32_t* count, uint32_t* given, const uint32_t* next, uint32_t* out) {
    Numbers<APART> n{count, given, next, 0};
    out[threadIdx.x] = n.take(threadIdx.x % 7 + 1, 0) + n.sum;
}

static uint32_t *out, *data;

template <bool APART> static bool test_numbers() {
    uint32_t host[4096] = {}, want = 0, right = 0;
    const uint32_t next[9] = {0, 8, 1, 2, 3, 4, 5, 6, 0};   // from v there are v steps to the end
    cudaMemset(data, 0, 8192 * sizeof(uint32_t));
    cudaMemcpy(data + 8000, next, sizeof next, cudaMemcpyHostToDevice);
    numbers<APART><<<1, 32>>>(data + 4096, data, data + 8000, out);
    if (cudaMemcpy(host, data, sizeof host, cudaMemcpyDeviceToHost) != cudaSuccess) return false;
    for (int i = 0; i < 32; i++) want += i % 7 + 1;
    for (uint32_t i = 0; i < want; i++) right += host[i] == 1;
    printf("atomicAdd %s: %u of %u numbers given once\n", APART ? "in its own function " : "in the recursive one", right, want);
    return right == want;
}
int main() {
    cudaDeviceSetLimit(cudaLimitStackSize, 16384);
    if (cudaMalloc(&out, 256) != cudaSuccess || cudaMalloc(&data, 8192 * sizeof(uint32_t)) != cudaSuccess) { puts("no card"); return 2; }
    test_numbers<false>();
    const bool ok = test_numbers<true>();
    puts(ok ? "kepler: passed" : "kepler: FAILED");
    return !ok;
}
