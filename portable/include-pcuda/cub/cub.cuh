// Device-wide scans for PCUDA devices: through host memory for now, so correct but not fast.
#pragma once
#include <cuda_runtime.h>
#include <vector>
namespace cub {
struct DeviceScan {
    template <class I, class O, class Op, class T, class N>
    static cudaError_t ExclusiveScan(void* tmp, size_t& bytes, const I* in, O* out, Op op, T init, N n) {
        if (!tmp) { bytes = 1; return cudaSuccess; }
        std::vector<I> hi(n);
        std::vector<O> ho(n);
        cudaError_t e = cudaMemcpy(hi.data(), in, sizeof(I) * (size_t)n, cudaMemcpyDeviceToHost);
        if (e != cudaSuccess) return e;
        O acc = static_cast<O>(init);
        for (N i = 0; i < n; i++) { ho[i] = acc; acc = op(acc, static_cast<O>(hi[i])); }
        return cudaMemcpy(out, ho.data(), sizeof(O) * (size_t)n, cudaMemcpyHostToDevice);
    }
    template <class I, class O, class N>
    static cudaError_t ExclusiveSum(void* tmp, size_t& bytes, const I* in, O* out, N n) {
        return ExclusiveScan(tmp, bytes, in, out, [](const O& a, const O& b) { return static_cast<O>(a + b); }, O(0), n);
    }
};
}  // namespace cub
