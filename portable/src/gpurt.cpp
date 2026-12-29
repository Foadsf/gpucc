#include "gpurt.h"
#include <omp.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#if !defined(__x86_64__) && !defined(GPURT_UCONTEXT)
#define GPURT_UCONTEXT 1
#endif
#if GPURT_UCONTEXT
#include <ucontext.h>
#endif

namespace gpurt {

__thread Tls tls;

static constexpr uint32_t WARP          = 32;
static constexpr size_t   STACK_LEAD    = 64u << 20;  // lane 0: 1-thread blocks recurse deeply
static constexpr size_t   STACK_DEFAULT = 1u << 20;
static constexpr size_t   GUARD         = 4096;

// ---------------------------------------------------------------- context switch
#if GPURT_UCONTEXT
static void ctx_switch(void** save, void* to) {
    ucontext_t self;
    *save = &self;
    swapcontext(&self, static_cast<ucontext_t*>(to));
}
#else
extern "C" void gpurt_ctx_switch(void** save, void* to);
asm(R"(
.text
.p2align 4
.type gpurt_ctx_switch,@function
gpurt_ctx_switch:
    pushq %rbp
    pushq %rbx
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    movq  %rsp, (%rdi)
    movq  %rsi, %rsp
    popq  %r15
    popq  %r14
    popq  %r13
    popq  %r12
    popq  %rbx
    popq  %rbp
    ret
.size gpurt_ctx_switch,.-gpurt_ctx_switch
)");
static inline void ctx_switch(void** save, void* to) { gpurt_ctx_switch(save, to); }
#endif

struct Worker {
    Fiber*    fibers = nullptr;
    Warp*     warps  = nullptr;
    char**    stacks = nullptr;
    uint64_t* scratch = nullptr;
#if GPURT_UCONTEXT
    ucontext_t* boot = nullptr;
#endif
    uint32_t  cap = 0;
    void*     main_sp = nullptr;
    KernelFn  fn = nullptr;
    void*     arg = nullptr;
    const char* name = "";

    static size_t stack_size(uint32_t i) { return i == 0 ? STACK_LEAD : STACK_DEFAULT; }

    void ensure(uint32_t n) {
        if (n <= cap) return;
        fibers  = static_cast<Fiber*>(realloc(static_cast<void*>(fibers), n * sizeof(Fiber)));
        warps   = static_cast<Warp*>(realloc(warps, ((n + WARP - 1) / WARP) * sizeof(Warp)));
        stacks  = static_cast<char**>(realloc(stacks, n * sizeof(char*)));
        scratch = static_cast<uint64_t*>(realloc(scratch, n * sizeof(uint64_t)));
#if GPURT_UCONTEXT
        boot    = static_cast<ucontext_t*>(realloc(boot, n * sizeof(ucontext_t)));
#endif
        if (!fibers || !warps || !stacks || !scratch) { perror("gpurt: realloc"); abort(); }
        for (uint32_t i = cap; i < n; i++) {
            void* p = mmap(nullptr, stack_size(i) + GUARD, PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
            if (p == MAP_FAILED) { perror("gpurt: fiber stack"); abort(); }
            mprotect(p, GUARD, PROT_NONE);
            stacks[i] = static_cast<char*>(p);
        }
        cap = n;
    }
};
static thread_local Worker worker;

// ---------------------------------------------------------------- scheduler
static inline bool runnable(const Fiber& f) {
    if (f.done) return false;
    if (f.wait_kind == 1) return f.warp->gen != f.wait_gen;
    if (f.wait_kind == 2) return tls.blk.gen != f.wait_gen;
    return true;
}

static Fiber* pick(Worker& w, const Fiber* self) {
    const uint32_t n = tls.blk.n, i0 = self->index;
    const uint32_t base = i0 & ~(WARP - 1), lanes = (n - base < WARP) ? n - base : WARP;
    for (uint32_t k = 1; k < lanes; k++) {  // same warp first: keeps lockstep code in cache
        Fiber& f = w.fibers[base + (self->lane + k) % lanes];
        if (runnable(f)) return &f;
    }
    for (uint32_t k = 1; k < n; k++) {
        Fiber& f = w.fibers[(i0 + k) % n];
        if (runnable(f)) return &f;
    }
    return nullptr;
}

[[noreturn]] static void deadlock(Worker& w) {
    fprintf(stderr, "gpurt: deadlock in kernel %s, block %u: divergent collective\n", w.name, tls.block_idx.x);
    for (uint32_t i = 0; i < tls.blk.n; i++)
        if (!w.fibers[i].done && w.fibers[i].wait_kind)
            fprintf(stderr, "  thread %u waits at %s\n", i, w.fibers[i].wait_kind == 1 ? "a warp operation" : "__syncthreads");
    abort();
}

static void suspend(Fiber* self) {
    Worker& w = worker;
    if (runnable(*self)) return;
    Fiber* next = pick(w, self);
    if (!next) deadlock(w);
    tls.cur = next;
    ctx_switch(&self->sp, next->sp);
}

static inline void warp_complete(Warp& w) {
    w.gen++;
    w.arrived = 0;
    w.present[w.gen & 1] = 0;
    w.pred[w.gen & 1] = 0;
}
static inline void block_complete(Block& b) {
    b.gen++;
    b.arrived = 0;
    b.acc[b.gen & 1] = 0;
}

uint32_t warp_collective(uint64_t value, bool pred) {
    Fiber* f = tls.cur;
    Warp& w = *f->warp;
    const uint32_t g = w.gen, p = g & 1;
    w.slot[p][f->lane] = value;
    w.present[p] |= 1u << f->lane;
    if (pred) w.pred[p] |= 1u << f->lane;
    if (++w.arrived == w.live) { warp_complete(w); return p; }
    f->wait_kind = 1; f->wait_gen = g;
    suspend(f);
    f->wait_kind = 0;
    return p;
}

uint32_t block_barrier() {
    Fiber* f = tls.cur;
    Block& b = tls.blk;
    const uint32_t g = b.gen;
    if (++b.arrived == b.live) { block_complete(b); return g & 1; }
    f->wait_kind = 2; f->wait_gen = g;
    suspend(f);
    f->wait_kind = 0;
    return g & 1;
}

static void fiber_main() {
    Worker& w = worker;
    w.fn(w.arg);
    Fiber* f = tls.cur;
    f->done = true;
    // An exited thread no longer takes part in collectives, as on the GPU.
    Warp& wp = *f->warp;
    if (--wp.live && wp.arrived == wp.live) warp_complete(wp);
    Block& b = tls.blk;
    if (--b.live && b.arrived == b.live) block_complete(b);
    if (!b.live) { ctx_switch(&f->sp, w.main_sp); __builtin_unreachable(); }
    Fiber* next = pick(w, f);
    if (!next) deadlock(w);
    tls.cur = next;
    ctx_switch(&f->sp, next->sp);
    __builtin_unreachable();
}

static void* fiber_boot(Worker& w, uint32_t i) {
    char* base = w.stacks[i] + GUARD;
#if GPURT_UCONTEXT
    ucontext_t* u = &w.boot[i];
    getcontext(u);
    u->uc_stack.ss_sp = base;
    u->uc_stack.ss_size = Worker::stack_size(i);
    u->uc_link = nullptr;
    makecontext(u, fiber_main, 0);
    return u;
#else
    uint64_t* top = reinterpret_cast<uint64_t*>(base + Worker::stack_size(i)) - 2;  // 16-byte aligned
    top[1] = 0;
    top[0] = reinterpret_cast<uint64_t>(&fiber_main);
    for (int k = 1; k <= 6; k++) top[-k] = 0;
    return top - 6;
#endif
}

static void run_block(Worker& w, Dim3 block, uint32_t n) {
    for (uint32_t wi = 0; wi * WARP < n; wi++) {
        Warp& wp = w.warps[wi];
        wp.gen = wp.arrived = 0;
        wp.live = (n - wi * WARP < WARP) ? n - wi * WARP : WARP;
        wp.present[0] = wp.present[1] = wp.pred[0] = wp.pred[1] = 0;
    }
    for (uint32_t i = 0; i < n; i++) {
        Fiber& f = w.fibers[i];
        f.tid = Dim3(i % block.x, (i / block.x) % block.y, i / (block.x * block.y));
        f.index = i;
        f.lane = i % WARP;
        f.warp = &w.warps[i / WARP];
        f.wait_kind = f.wait_gen = 0;
        f.done = false;
        f.sp = fiber_boot(w, i);
    }
    tls.blk = Block{n, n, 0, 0, {0, 0}, w.scratch};
    tls.cur = &w.fibers[0];
    ctx_switch(&w.main_sp, w.fibers[0].sp);
}

uint32_t worker_count() {
    static const uint32_t n = [] {
        const char* e = getenv("GPURT_WORKERS");
        int v = e ? atoi(e) : omp_get_max_threads();
        return static_cast<uint32_t>(v > 0 ? v : 1);
    }();
    return n;
}

void run_grid(Dim3 grid, Dim3 block, KernelFn fn, void* arg, const char* name) {
    static const bool trace = getenv("GPURT_TRACE") != nullptr;
    const uint64_t blocks = static_cast<uint64_t>(grid.x) * grid.y * grid.z;
    const uint32_t n = block.x * block.y * block.z;
    if (!blocks || !n) return;
    const double t0 = trace ? omp_get_wtime() : 0;
    #pragma omp parallel num_threads(static_cast<int>(blocks < worker_count() ? blocks : worker_count()))
    {
        Worker& w = worker;
        w.ensure(n);
        w.fn = fn; w.arg = arg; w.name = name;
        tls.block_dim = block;
        tls.grid_dim = grid;
        tls.worker = static_cast<uint32_t>(omp_get_thread_num());
        #pragma omp for schedule(dynamic, 1)
        for (uint64_t b = 0; b < blocks; b++) {
            tls.block_idx = Dim3(static_cast<uint32_t>(b % grid.x), static_cast<uint32_t>((b / grid.x) % grid.y),
                                 static_cast<uint32_t>(b / (static_cast<uint64_t>(grid.x) * grid.y)));
            run_block(w, block, n);
        }
    }
    if (trace) fprintf(stderr, "[gpurt] %-36s %6llu x %-4u %9.3f ms\n", name, (unsigned long long)blocks, n, (omp_get_wtime() - t0) * 1e3);
}

// Back-off inside a spin loop: let sibling threads of the block run, otherwise give the core away.
void relax(uint32_t ns) {
    Fiber* self = tls.cur;
    if (self) {
        if (Fiber* next = pick(worker, self)) {
            tls.cur = next;
            ctx_switch(&self->sp, next->sp);
            return;
        }
    }
    if (ns < 1000) { sched_yield(); return; }
    timespec ts{0, static_cast<long>(ns)};
    nanosleep(&ts, nullptr);
}

uint64_t ticks() {
#if defined(__x86_64__)
    return __builtin_ia32_rdtsc();
#else
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ull + static_cast<uint64_t>(ts.tv_nsec);
#endif
}

}  // namespace gpurt
