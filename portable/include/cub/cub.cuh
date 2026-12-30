// The CUB primitives that gpucc uses. Device-wide ones keep CUB's two-call protocol
// (temp == nullptr asks for the temp size); sorts are stable, as in CUB.
#pragma once
#include <cuda_runtime.h>
#if !defined(__GPUCC__)
#include <algorithm>
#include <type_traits>
#include <vector>
#endif

namespace cub {

#if !defined(__GPUCC__)  // gpucc has no std::vector yet, and compiles only kernels with this

struct DeviceScan {
    template <class I, class O, class Op, class T, class N>
    static cudaError_t ExclusiveScan(void* tmp, size_t& bytes, const I* in, O* out, Op op, T init, N n) {
        if (!tmp) { bytes = 1; return cudaSuccess; }
        O acc = static_cast<O>(init);
        for (N i = 0; i < n; i++) { const O v = static_cast<O>(in[i]); out[i] = acc; acc = op(acc, v); }
        return cudaSuccess;
    }
    template <class I, class O, class N>
    static cudaError_t ExclusiveSum(void* tmp, size_t& bytes, const I* in, O* out, N n) {
        return ExclusiveScan(tmp, bytes, in, out, [](const O& a, const O& b) { return static_cast<O>(a + b); }, O(0), n);
    }
};

struct DeviceReduce {
    template <class I, class O, class N>
    static cudaError_t Sum(void* tmp, size_t& bytes, const I* in, O* out, N n) {
        if (!tmp) { bytes = 1; return cudaSuccess; }
        O acc = 0;
        for (N i = 0; i < n; i++) acc = static_cast<O>(acc + in[i]);
        *out = acc;
        return cudaSuccess;
    }
};

struct DeviceRadixSort {
    template <class K, class V, class N>
    static cudaError_t SortPairs(void* tmp, size_t& bytes, const K* ki, K* ko, const V* vi, V* vo, N n, int lo = 0, int hi = sizeof(K) * 8) {
        return sort<false>(tmp, bytes, ki, ko, vi, vo, n, lo, hi);
    }
    template <class K, class V, class N>
    static cudaError_t SortPairsDescending(void* tmp, size_t& bytes, const K* ki, K* ko, const V* vi, V* vo, N n, int lo = 0, int hi = sizeof(K) * 8) {
        return sort<true>(tmp, bytes, ki, ko, vi, vo, n, lo, hi);
    }
    template <class K, class N>
    static cudaError_t SortKeys(void* tmp, size_t& bytes, const K* ki, K* ko, N n, int lo = 0, int hi = sizeof(K) * 8) {
        return sort<false, K, char, N>(tmp, bytes, ki, ko, nullptr, nullptr, n, lo, hi);
    }

private:
    // Stable LSD radix sort on bits [lo, hi) of unsigned keys, 8 bits per pass.
    template <bool Desc, class K, class V, class N>
    static cudaError_t sort(void* tmp, size_t& bytes, const K* ki, K* ko, const V* vi, V* vo, N n_, int lo, int hi) {
        static_assert(std::is_unsigned<K>::value, "gpurt sorts unsigned keys");
        if (!tmp) { bytes = 1; return cudaSuccess; }
        const size_t n = static_cast<size_t>(n_);
        std::vector<K> ka(ki, ki + n), kb(n);
        std::vector<V> va, vb;
        if (vi) { va.assign(vi, vi + n); vb.resize(n); }
        for (int s = lo; s < hi; s += 8) {
            const int bits = (hi - s < 8) ? hi - s : 8;
            const K m = static_cast<K>((1u << bits) - 1u);
            auto digit = [&](K k) { K d = static_cast<K>((k >> s) & m); return static_cast<size_t>(Desc ? static_cast<K>(m - d) : d); };
            size_t cnt[257] = {};
            for (size_t i = 0; i < n; i++) cnt[digit(ka[i]) + 1]++;
            for (int d = 0; d < 256; d++) cnt[d + 1] += cnt[d];
            for (size_t i = 0; i < n; i++) {
                const size_t at = cnt[digit(ka[i])]++;
                kb[at] = ka[i];
                if (vi) vb[at] = va[i];
            }
            ka.swap(kb);
            va.swap(vb);
        }
        std::copy(ka.begin(), ka.end(), ko);
        if (vi) std::copy(va.begin(), va.end(), vo);
        return cudaSuccess;
    }
};

#endif

// Block-wide collectives: every thread of the block calls them.
template <class T, int N> struct BlockScan {
    struct TempStorage { char unused; };
    TempStorage& ts;
    explicit BlockScan(TempStorage& t) : ts(t) {}
    void ExclusiveSum(T in, T& out) { T total; ExclusiveSum(in, out, total); }
    void ExclusiveSum(T in, T& out, T& total) { T own; scan(in, out, own, total); }
    void InclusiveSum(T in, T& out) { T ex, total; scan(in, ex, out, total); }
private:
    static void scan(T in, T& ex, T& inc, T& total) {
        uint64_t* s = gpurt::tls.blk.scratch;
        const uint32_t me = gpurt::tls.cur->index, n = gpurt::tls.blk.n;
        s[me] = static_cast<uint64_t>(in);
        gpurt::block_barrier();
        // The first thread to get here computes the prefix sums of all threads, in place.
        gpurt::Block& b = gpurt::tls.blk;
        if (!b.scanned || b.scan_gen != b.gen) {
            T acc = 0;
            for (uint32_t i = 0; i < n; i++) {
                const T v = static_cast<T>(s[i]);
                s[i] = static_cast<uint64_t>(acc);
                acc = static_cast<T>(acc + v);
            }
            b.scan_total = static_cast<uint64_t>(acc);
            b.scan_gen = b.gen;
            b.scanned = true;
        }
        ex = static_cast<T>(s[me]);
        inc = static_cast<T>(ex + in);
        total = static_cast<T>(b.scan_total);
        gpurt::block_barrier();
    }
};
template <class T, int N> struct BlockReduce {
    struct TempStorage { char unused; };
    TempStorage& ts;
    explicit BlockReduce(TempStorage& t) : ts(t) {}
    T Sum(T in) { T ex, total; BlockScan<T, N>(reinterpret_cast<typename BlockScan<T, N>::TempStorage&>(ts)).ExclusiveSum(in, ex, total); return total; }
};

}  // namespace cub
