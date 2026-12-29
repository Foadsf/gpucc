// Runs gpucc's data-parallel lexer kernels on one device and prints a checksum of their results,
// so that every backend can be compared with the host backend.
//   lex <source.c> [device name substring]
#include "common.cuh"
#include "gpu_lexer.cuh"
#include <string>
#include <vector>

static bool select_device(const char* want) {
#ifdef GPUCC_PCUDA
    int nb = 0, np = 0, nd = 0;
    pcudaGetBackendCount(&nb);
    for (int b = 0; b < nb; b++) {
        if (pcudaSetBackend(b) != pcudaSuccess || pcudaGetPlatformCount(&np) != pcudaSuccess) continue;
        for (int l = 0; l < np; l++) {
            if (pcudaSetPlatform(l) != pcudaSuccess || cudaGetDeviceCount(&nd) != cudaSuccess) continue;
            for (int d = 0; d < nd; d++) {
                cudaDeviceProp p;
                if (cudaSetDevice(d) != cudaSuccess || cudaGetDeviceProperties(&p, d) != cudaSuccess) continue;
                if (strstr(p.name, want)) { printf("device: %s\n", p.name); return true; }
            }
        }
    }
    return false;
#else
    cudaDeviceProp p{};
    cudaGetDeviceProperties(&p, 0);
    printf("device: %s\n", p.name);
    return true;
#endif
}

template <class T> static uint64_t sum(const T* dev, size_t n, uint64_t h = 14695981039346656037ull) {
    std::vector<T> v(n);
    CUDA_CHECK(cudaMemcpy(v.data(), dev, n * sizeof(T), cudaMemcpyDeviceToHost));
    const unsigned char* p = (const unsigned char*)v.data();
    for (size_t i = 0; i < n * sizeof(T); i++) { h ^= p[i]; h *= 1099511628211ull; }
    return h;
}

int main(int argc, char** argv) {
    if (argc < 2) return 2;
    if (!select_device(argc > 2 ? argv[2] : "")) { fprintf(stderr, "no such device\n"); return 3; }
    std::vector<char> src;
    if (FILE* f = fopen(argv[1], "rb")) {
        char buf[65536];
        for (size_t k; (k = fread(buf, 1, sizeof buf, f)) > 0;) src.insert(src.end(), buf, buf + k);
        fclose(f);
    }
    src.push_back('\0');
    const uint32_t n = (uint32_t)src.size(), chunks = (n + LEX_CHUNK - 1) / LEX_CHUNK;
    src.resize(n + 64, '\0');

    char* d_src; uint64_t *d_trans, *d_prefix; uint32_t *d_starts, *d_counts, *d_offs;
    CUDA_CHECK(cudaMalloc((void**)&d_src, src.size()));
    CUDA_CHECK(cudaMalloc((void**)&d_trans, 8ul * (chunks + 1)));
    CUDA_CHECK(cudaMalloc((void**)&d_prefix, 8ul * (chunks + 1)));
    CUDA_CHECK(cudaMalloc((void**)&d_starts, 4ul * (chunks + 1)));
    CUDA_CHECK(cudaMalloc((void**)&d_counts, 4ul * (chunks + 1)));
    CUDA_CHECK(cudaMalloc((void**)&d_offs, 4ul * (chunks + 1)));
    CUDA_CHECK(cudaMemcpy(d_src, src.data(), src.size(), cudaMemcpyHostToDevice));
    CUDA_CHECK(cudaMemset(d_counts, 0, 4ul * (chunks + 1)));

    uint32_t total = 0;
    uint8_t* d_kind = nullptr; uint32_t *d_off = nullptr, *d_len = nullptr; uint16_t* d_flags = nullptr;
    const uint32_t bgrid = (chunks + LEX_BLOCK - 1) / LEX_BLOCK, grid = (chunks + 255) / 256;
    for (int rep = 0; rep < 4; rep++) {  // the first round includes run-time compilation
        size_t t1 = 0, t2 = 0;
        DfaComposeOp op;
        cudaDeviceSynchronize();
        timespec a, b;
        clock_gettime(CLOCK_MONOTONIC, &a);
        k_dfa_chunk_reduce<<<bgrid, LEX_BLOCK>>>(d_src, n, d_trans, chunks);
        CUDA_CHECK(cudaDeviceSynchronize());
        CUDA_CHECK(cub::DeviceScan::ExclusiveScan(&t1, t1, d_trans, d_prefix, op, DFA_IDENTITY, chunks));
        k_lex_find_starts<<<grid, 256>>>(d_src, n, d_prefix, d_starts, chunks);
        k_lex_count_chunks<<<grid, 256>>>(d_src, n, d_starts, d_counts, chunks);
        CUDA_CHECK(cudaDeviceSynchronize());
        CUDA_CHECK(cub::DeviceScan::ExclusiveSum(&t2, t2, d_counts, d_offs, chunks + 1));
        CUDA_CHECK(cudaMemcpy(&total, d_offs + chunks, 4, cudaMemcpyDeviceToHost));
        if (!d_kind) {
            CUDA_CHECK(cudaMalloc((void**)&d_kind, total + 16ul));
            CUDA_CHECK(cudaMalloc((void**)&d_off, 4ul * total + 16));
            CUDA_CHECK(cudaMalloc((void**)&d_len, 4ul * total + 16));
            CUDA_CHECK(cudaMalloc((void**)&d_flags, 2ul * total + 16));
        }
        k_lex_emit_chunks<<<bgrid, LEX_BLOCK>>>(d_src, n, d_starts, d_offs, chunks, d_kind, d_off, d_len, d_flags);
        CUDA_CHECK(cudaDeviceSynchronize());
        clock_gettime(CLOCK_MONOTONIC, &b);
        printf("round %d: %.2f ms\n", rep, (b.tv_sec - a.tv_sec) * 1e3 + (b.tv_nsec - a.tv_nsec) / 1e6);
    }
    printf("bytes %u tokens %u dfa %016llx starts %016llx tokens %016llx\n", n, total,
           (unsigned long long)sum(d_trans, chunks), (unsigned long long)sum(d_starts, chunks),
           (unsigned long long)sum(d_flags, total, sum(d_len, total, sum(d_off, total, sum(d_kind, total)))));
    return 0;
}
