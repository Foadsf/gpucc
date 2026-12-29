// gpurt: executes the CUDA dialect used by gpucc on any host CPU.
//
// Execution model (matches what the kernels rely on, not just the syntax):
//   grid  -> a pool of threads, one block at a time per worker, dynamic schedule
//   block -> one cooperative fiber per CUDA thread, all on the same OS thread
//   warp  -> 32 fibers; shuffles, ballots and barriers are real 32-lane collectives
//   __shared__ -> static thread_local, valid because a worker runs one block at a time
#pragma once
#include <stddef.h>
#include <stdint.h>

namespace gpurt {

struct Dim3 {
    uint32_t x, y, z;
    Dim3() = default;  // trivial, so that thread-local state needs no constructor
    constexpr Dim3(uint32_t x_, uint32_t y_ = 1, uint32_t z_ = 1) : x(x_), y(y_), z(z_) {}
};

struct Warp {
    uint32_t gen, arrived, live, kind;
    uint32_t present[2];   // lanes that took part in the collective of this parity
    uint32_t pred[2];      // ballot bits
    uint64_t slot[2][32];  // shuffle payloads
};

struct Fiber {
    void*    sp;
    Dim3     tid;
    uint32_t index, lane;
    Warp*    warp;
    uint32_t wait_kind;    // 0 runnable, 1 warp collective, 2 block barrier
    uint32_t wait_gen;
    bool     done;
};

struct Block {
    uint32_t n, live, gen, arrived;
    int64_t  acc[2];       // block-wide OR / SUM accumulator
    uint64_t* scratch;     // block-wide scan slots
    bool     scanned;      // scratch holds the prefix sums for generation scan_gen
    uint32_t scan_gen;
    uint64_t scan_total;
};

struct Tls {
    Fiber* cur;
    Block  blk;
    Dim3   block_idx, block_dim, grid_dim;
    uint32_t worker;
};

extern __thread Tls tls;

typedef void (*KernelFn)(void*);
void     run_grid(Dim3 grid, Dim3 block, KernelFn fn, void* arg, const char* name);
enum : uint32_t { OP_SYNC, OP_SHUFFLE, OP_BALLOT, OP_MATCH };
uint32_t warp_collective(uint64_t value, bool pred, uint32_t kind);  // returns the parity to read back
uint32_t block_barrier();                             // returns the parity that completed
void     relax(uint32_t ns);
uint32_t worker_count();
uint64_t ticks();
uint64_t memory_total();
uint64_t memory_free();

// Arguments are evaluated once by the caller and copied into every CUDA thread, as in CUDA.
template <class K> struct Launcher {
    Dim3 grid, block;
    const char* name;
    K kernel;
    template <class... A> void operator()(A... args) const {
        auto body = [&]() { kernel(args...); };
        run_grid(grid, block, [](void* p) { (*static_cast<decltype(body)*>(p))(); }, &body, name);
    }
};
template <class K>
Launcher<K> launch(const char* name, K k, Dim3 grid, Dim3 block, size_t = 0, const void* = nullptr) {
    return Launcher<K>{grid, block, name, k};
}

}  // namespace gpurt
