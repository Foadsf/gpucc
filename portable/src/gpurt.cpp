#include "gpurt.h"
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <mutex>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <thread>
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <sched.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#endif
#if defined(__APPLE__) || defined(__FreeBSD__)
#include <sys/sysctl.h>
#include <sys/types.h>
#endif

// How to switch between fibers: Windows has its own, the common processors get a few lines of assembly,
// everything else uses ucontext.
#if defined(_WIN32)
#define GPURT_WINFIBER 1
#elif !defined(GPURT_UCONTEXT) && !defined(__x86_64__) && !defined(__aarch64__) && !(defined(__riscv) && __riscv_xlen == 64 && defined(__riscv_float_abi_double)) && !(defined(__powerpc64__) && defined(__LITTLE_ENDIAN__) && _CALL_ELF == 2)
#define GPURT_UCONTEXT 1
#endif
#if GPURT_UCONTEXT
#include <ucontext.h>
#endif
#ifndef MAP_NORESERVE
#define MAP_NORESERVE 0
#endif

#if defined(__SANITIZE_ADDRESS__)
#include <sanitizer/common_interface_defs.h>
#endif

namespace gpurt {

__thread Tls tls;

#if defined(__APPLE__)
// A thread gets a copy of all sections with thread-local variables, which starts with the first one, at a multiple of 16.
// zig's linker aligns that section only for its own variables, so one of them needs the alignment that __shared__ arrays have.
alignas(16) __attribute__((used)) __thread char first_section[16] = {1};
#endif

static constexpr uint32_t WARP          = 32;
static constexpr size_t   STACK_LEAD    = 64u << 20;  // lane 0: 1-thread blocks recurse deeply
static constexpr size_t   STACK_DEFAULT = 2u << 20;
static constexpr size_t   GUARD         = 16384;  // a page on every system

// ---------------------------------------------------------------- context switch
#if GPURT_WINFIBER
static void ctx_switch(void**, void* to) { SwitchToFiber(to); }
#elif GPURT_UCONTEXT
static void ctx_switch(void** save, void* to) {
    ucontext_t self;
    *save = &self;
    swapcontext(&self, static_cast<ucontext_t*>(to));
}
#else
// Saves the registers that a call preserves on the current stack, stores the stack pointer in *save, and
// continues on the stack `to`. FRAME is the number of bytes it pops there, RETURN_AT where the return address is.
extern "C" void gpurt_ctx_switch(void** save, void* to);
#if defined(__APPLE__)
#define ASM_BEGIN ".text\n.p2align 4\n.globl _gpurt_ctx_switch\n_gpurt_ctx_switch:\n"
#define ASM_END   ""
#else
#define ASM_BEGIN ".text\n.p2align 4\n.globl gpurt_ctx_switch\n.hidden gpurt_ctx_switch\n.type gpurt_ctx_switch,%function\ngpurt_ctx_switch:\n"
#define ASM_END   ".size gpurt_ctx_switch,.-gpurt_ctx_switch\n"
#endif
#if defined(__x86_64__)
static constexpr size_t FRAME = 56, RETURN_AT = 48;
asm(ASM_BEGIN R"(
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
)" ASM_END);
#elif defined(__aarch64__)
static constexpr size_t FRAME = 160, RETURN_AT = 88;
asm(ASM_BEGIN R"(
    sub  sp, sp, #160
    stp  x19, x20, [sp, #0]
    stp  x21, x22, [sp, #16]
    stp  x23, x24, [sp, #32]
    stp  x25, x26, [sp, #48]
    stp  x27, x28, [sp, #64]
    stp  x29, x30, [sp, #80]
    stp  d8,  d9,  [sp, #96]
    stp  d10, d11, [sp, #112]
    stp  d12, d13, [sp, #128]
    stp  d14, d15, [sp, #144]
    mov  x9, sp
    str  x9, [x0]
    mov  sp, x1
    ldp  x19, x20, [sp, #0]
    ldp  x21, x22, [sp, #16]
    ldp  x23, x24, [sp, #32]
    ldp  x25, x26, [sp, #48]
    ldp  x27, x28, [sp, #64]
    ldp  x29, x30, [sp, #80]
    ldp  d8,  d9,  [sp, #96]
    ldp  d10, d11, [sp, #112]
    ldp  d12, d13, [sp, #128]
    ldp  d14, d15, [sp, #144]
    add  sp, sp, #160
    ret
)" ASM_END);
#elif defined(__powerpc64__)
// ELFv2: r14-r31 at 32, f14-f31 at 176, v20-v31 at 320, the return address at 512, the condition register at 520.
// r12 holds the address that is jumped to, as a function's global entry expects.
static constexpr size_t FRAME = 528, RETURN_AT = 512;
#define EACH_GPR(op) \
    op " 14,32(1)\n" op " 15,40(1)\n" op " 16,48(1)\n" op " 17,56(1)\n" op " 18,64(1)\n" op " 19,72(1)\n" \
    op " 20,80(1)\n" op " 21,88(1)\n" op " 22,96(1)\n" op " 23,104(1)\n" op " 24,112(1)\n" op " 25,120(1)\n" \
    op " 26,128(1)\n" op " 27,136(1)\n" op " 28,144(1)\n" op " 29,152(1)\n" op " 30,160(1)\n" op " 31,168(1)\n"
#define EACH_FPR(op) \
    op " 14,176(1)\n" op " 15,184(1)\n" op " 16,192(1)\n" op " 17,200(1)\n" op " 18,208(1)\n" op " 19,216(1)\n" \
    op " 20,224(1)\n" op " 21,232(1)\n" op " 22,240(1)\n" op " 23,248(1)\n" op " 24,256(1)\n" op " 25,264(1)\n" \
    op " 26,272(1)\n" op " 27,280(1)\n" op " 28,288(1)\n" op " 29,296(1)\n" op " 30,304(1)\n" op " 31,312(1)\n"
#define ONE_VR(op, n, at) "li 11," #at "\n" op " " #n ",11,1\n"
#define EACH_VR(op) \
    ONE_VR(op, 20, 320) ONE_VR(op, 21, 336) ONE_VR(op, 22, 352) ONE_VR(op, 23, 368) ONE_VR(op, 24, 384) ONE_VR(op, 25, 400) \
    ONE_VR(op, 26, 416) ONE_VR(op, 27, 432) ONE_VR(op, 28, 448) ONE_VR(op, 29, 464) ONE_VR(op, 30, 480) ONE_VR(op, 31, 496)
asm(ASM_BEGIN "mflr 0\nmfcr 12\nstdu 1,-528(1)\nstd 0,512(1)\nstd 12,520(1)\n" EACH_GPR("std") EACH_FPR("stfd") EACH_VR("stvx")
    "std 1,0(3)\nmr 1,4\n" EACH_GPR("ld") EACH_FPR("lfd") EACH_VR("lvx")
    "ld 0,520(1)\nmtcrf 0x38,0\nld 12,512(1)\nmtlr 12\naddi 1,1,528\nblr\n" ASM_END);
#else  // riscv64 with double-precision registers
static constexpr size_t FRAME = 208, RETURN_AT = 0;
#define EACH_REG(op) \
    op " ra, 0(sp)\n" op " s0, 8(sp)\n" op " s1, 16(sp)\n" op " s2, 24(sp)\n" op " s3, 32(sp)\n" op " s4, 40(sp)\n" \
    op " s5, 48(sp)\n" op " s6, 56(sp)\n" op " s7, 64(sp)\n" op " s8, 72(sp)\n" op " s9, 80(sp)\n" op " s10, 88(sp)\n" \
    op " s11, 96(sp)\n" "f" op " fs0, 104(sp)\n" "f" op " fs1, 112(sp)\n" "f" op " fs2, 120(sp)\n" "f" op " fs3, 128(sp)\n" \
    "f" op " fs4, 136(sp)\n" "f" op " fs5, 144(sp)\n" "f" op " fs6, 152(sp)\n" "f" op " fs7, 160(sp)\n" \
    "f" op " fs8, 168(sp)\n" "f" op " fs9, 176(sp)\n" "f" op " fs10, 184(sp)\n" "f" op " fs11, 192(sp)\n"
asm(ASM_BEGIN "addi sp, sp, -208\n" EACH_REG("sd") "sd sp, 0(a0)\nmv sp, a1\n" EACH_REG("ld") "addi sp, sp, 208\nret\n" ASM_END);
#endif
static inline void ctx_switch(void** save, void* to) { gpurt_ctx_switch(save, to); }
#endif

#if GPURT_WINFIBER
static void WINAPI winfiber_main(void*);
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
    const void* main_stack = nullptr;  // for AddressSanitizer
    size_t    main_size = 0;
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
#if GPURT_WINFIBER
            if (!main_sp) main_sp = ConvertThreadToFiberEx(nullptr, FIBER_FLAG_FLOAT_SWITCH);
            void* p = CreateFiberEx(64 << 10, stack_size(i), FIBER_FLAG_FLOAT_SWITCH, winfiber_main, nullptr);
            if (!main_sp || !p) { fprintf(stderr, "gpurt: CreateFiberEx: error %lu\n", GetLastError()); abort(); }
#else
            void* p = mmap(nullptr, stack_size(i) + GUARD, PROT_READ | PROT_WRITE,
                           MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
            if (p == MAP_FAILED) { perror("gpurt: fiber stack"); abort(); }
            mprotect(p, GUARD, PROT_NONE);
#endif
            stacks[i] = static_cast<char*>(p);
        }
        cap = n;
    }
};
static thread_local Worker worker;

// All switches go through here, so that AddressSanitizer knows which stack is in use.
static inline void enter(Worker& w, void** save, const Fiber* to) {
#if defined(__SANITIZE_ADDRESS__)
    if (to) __sanitizer_start_switch_fiber(nullptr, w.stacks[to->index] + GUARD, Worker::stack_size(to->index));
    else __sanitizer_start_switch_fiber(nullptr, w.main_stack, w.main_size);
#endif
    ctx_switch(save, to ? to->sp : w.main_sp);
#if defined(__SANITIZE_ADDRESS__)
    __sanitizer_finish_switch_fiber(nullptr, nullptr, nullptr);
#endif
}

// ---------------------------------------------------------------- scheduler
static inline bool runnable(const Fiber& f) {
    if (f.done) return false;
    if (f.wait_kind == 1) return f.warp->gen != f.wait_gen;
    if (f.wait_kind == 2) return tls.blk.gen != f.wait_gen;
    return true;
}

// Which fiber runs next. Kernels are written for lanes in lockstep: after a barrier, all lanes
// read shared state before lane 0, the usual writer, changes it. So the leader of a warp runs
// after the other lanes of the warp, and thread 0 after all other threads of the block.
static Fiber* pick(Worker& w, const Fiber* self) {
    const uint32_t n = tls.blk.n, warps = (n + WARP - 1) / WARP, w0 = self->index / WARP;
    // Nearly always the next lane can run. No division on this path: it is taken once per thread and barrier.
    if (self->lane + 1 < WARP && self->index + 1 < n && runnable(w.fibers[self->index + 1])) return &w.fibers[self->index + 1];
    for (uint32_t k = 0, wi = w0; k < warps; k++, wi = (wi + 1 == warps) ? 0 : wi + 1) {
        const uint32_t base = wi * WARP;
        const uint32_t lanes = (n - base < WARP) ? n - base : WARP;
        uint32_t lane = k ? 0 : self->lane;
        for (uint32_t j = 0; j < lanes; j++) {
            if (++lane == lanes) lane = 0;
            Fiber& f = w.fibers[base + lane];
            if (lane && &f != self && runnable(f)) return &f;
        }
        if (base && &w.fibers[base] != self && runnable(w.fibers[base])) return &w.fibers[base];
    }
    return (self->index && runnable(w.fibers[0])) ? &w.fibers[0] : nullptr;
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
    enter(w, &self->sp, next);
}

// The last arrival completes a collective. If that is a leader, the others go first.
static void yield_leader(Fiber* self) {
    if (self->lane) return;
    if (Fiber* next = pick(worker, self)) {
        tls.cur = next;
        enter(worker, &self->sp, next);
    }
}

[[noreturn]] static void diverged(const Warp& w, uint32_t kind) {
    static const char* const names[] = {"__syncwarp", "a shuffle", "a ballot", "a match"};
    fprintf(stderr, "gpurt: kernel %s, block %u: lane %u reached %s while its warp is at %s\n", worker.name,
            tls.block_idx.x, tls.cur->lane, names[kind], names[w.kind]);
    abort();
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

uint32_t warp_collective(uint64_t value, bool pred, uint32_t kind) {
    Fiber* f = tls.cur;
    Warp& w = *f->warp;
    const uint32_t g = w.gen, p = g & 1;
    if (!w.arrived) w.kind = kind;
    else if (w.kind != kind) diverged(w, kind);
    w.slot[p][f->lane] = value;
    w.present[p] |= 1u << f->lane;
    if (pred) w.pred[p] |= 1u << f->lane;
    if (++w.arrived == w.live) { warp_complete(w); yield_leader(f); return p; }
    f->wait_kind = 1; f->wait_gen = g;
    suspend(f);
    f->wait_kind = 0;
    return p;
}

uint32_t block_barrier() {
    Fiber* f = tls.cur;
    Block& b = tls.blk;
    const uint32_t g = b.gen;
    if (++b.arrived == b.live) { block_complete(b); yield_leader(f); return g & 1; }
    f->wait_kind = 2; f->wait_gen = g;
    suspend(f);
    f->wait_kind = 0;
    return g & 1;
}

static void fiber_body() {
    Worker& w = worker;
#if defined(__SANITIZE_ADDRESS__)
    // The first fiber of a block comes from the worker's own stack: note where that is.
    const void* from; size_t size;
    __sanitizer_finish_switch_fiber(nullptr, &from, &size);
    if (tls.blk.n > 1 ? tls.cur->index == 1 : true) { w.main_stack = from; w.main_size = size; }
#endif
    w.fn(w.arg);
    Fiber* f = tls.cur;
    f->done = true;
    // An exited thread no longer takes part in collectives, as on the GPU.
    Warp& wp = *f->warp;
    if (--wp.live && wp.arrived == wp.live) warp_complete(wp);
    Block& b = tls.blk;
    if (--b.live && b.arrived == b.live) block_complete(b);
    if (!b.live) { enter(w, &f->sp, nullptr); return; }
    Fiber* next = pick(w, f);
    if (!next) deadlock(w);
    tls.cur = next;
    enter(w, &f->sp, next);
}
// With assembly or ucontext a finished fiber starts over from its boot frame. A Windows fiber continues
// after its last switch when the next block runs it.
[[noreturn]] static void fiber_main() { for (;;) fiber_body(); }
#if GPURT_WINFIBER
static void WINAPI winfiber_main(void*) { fiber_main(); }
#endif

static void* fiber_boot(Worker& w, uint32_t i) {
#if GPURT_WINFIBER
    return w.stacks[i];
#else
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
    // After the switch the stack is aligned as a call leaves it: 8 bytes past 16 on x86-64, 16 elsewhere.
    // The caller's area above it is for what PowerPC functions store there.
    char* top = base + Worker::stack_size(i) - 128;
#if defined(__x86_64__)
    top -= 8;
#endif
    char* sp = top - FRAME;
    memset(sp, 0, FRAME + 8);
    void (*entry)() = fiber_main;
    memcpy(sp + RETURN_AT, &entry, sizeof entry);
    return sp;
#endif
#endif
}

static void run_block(Worker& w, Dim3 block, uint32_t n) {
    for (uint32_t wi = 0; wi * WARP < n; wi++) {
        Warp& wp = w.warps[wi];
        wp.gen = wp.arrived = 0;
        wp.live = (n - wi * WARP < WARP) ? n - wi * WARP : WARP;
        wp.present[0] = wp.present[1] = wp.pred[0] = wp.pred[1] = 0;
    }
    Dim3 tid(0, 0, 0);
    for (uint32_t i = 0; i < n; i++) {
        Fiber& f = w.fibers[i];
        f.tid = tid;
        if (++tid.x == block.x) { tid.x = 0; if (++tid.y == block.y) { tid.y = 0; tid.z++; } }
        f.index = i;
        f.lane = i % WARP;
        f.warp = &w.warps[i / WARP];
        f.wait_kind = f.wait_gen = 0;
        f.done = false;
        f.sp = fiber_boot(w, i);
    }
    tls.blk = Block{n, n, 0, 0, {0, 0}, w.scratch, false, 0, 0};
    tls.cur = &w.fibers[n > 1 ? 1 : 0];
    enter(w, &w.main_sp, tls.cur);
}

uint32_t worker_count() {
    static const uint32_t n = [] {
        const char* e = getenv("GPURT_WORKERS");
        const int v = e ? atoi(e) : static_cast<int>(std::thread::hardware_concurrency());
        return static_cast<uint32_t>(v > 0 ? (v < 1024 ? v : 1024) : 1);
    }();
    return n;
}

static inline void cpu_pause() {
#if defined(__x86_64__)
    asm volatile("pause");
#elif defined(__aarch64__)
    asm volatile("yield");
#endif
}

// One kernel at a time. The launching thread is worker 0; the others sleep between launches, after a short
// spin, because one compilation launches hundreds of small kernels.
struct Pool {
    std::mutex launch;            // held for a whole grid
    std::mutex m;
    std::condition_variable wake, idle;
    std::atomic<uint32_t> epoch{0};
    std::atomic<uint32_t> busy{0};
    std::atomic<uint64_t> next{0};
    uint32_t threads = 0, wanted = 0, sleeping = 0;
    Dim3 grid{0, 0, 0}, block{0, 0, 0};
    uint64_t blocks = 0;
    KernelFn fn = nullptr;
    void* arg = nullptr;
    const char* name = "";

    void work(uint32_t id) {
        const uint32_t n = block.x * block.y * block.z;
        Worker& w = worker;
        w.ensure(n);
        w.fn = fn; w.arg = arg; w.name = name;
        tls.block_dim = block;
        tls.grid_dim = grid;
        tls.worker = id;
        for (uint64_t b; (b = next.fetch_add(1, std::memory_order_relaxed)) < blocks;) {
            const uint64_t row = b / grid.x;
            tls.block_idx = Dim3(static_cast<uint32_t>(b - row * grid.x), static_cast<uint32_t>(row % grid.y),
                                 static_cast<uint32_t>(row / grid.y));
            run_block(w, block, n);
        }
    }
    void loop(uint32_t id, uint32_t seen) {
        for (;;) {
            for (int spin = 0; spin < 4000 && epoch.load(std::memory_order_acquire) == seen; spin++) cpu_pause();
            if (epoch.load(std::memory_order_acquire) == seen) {
                std::unique_lock<std::mutex> lock(m);
                sleeping++;
                wake.wait(lock, [&] { return epoch.load(std::memory_order_acquire) != seen; });
                sleeping--;
            }
            seen = epoch.load(std::memory_order_acquire);
            if (id < wanted) work(id);
            if (busy.fetch_sub(1, std::memory_order_acq_rel) == 1) {
                std::lock_guard<std::mutex> lock(m);
                idle.notify_one();
            }
        }
    }
    void run() {
        const uint32_t most = worker_count();
        wanted = static_cast<uint32_t>(blocks < most ? blocks : most);
        next.store(0, std::memory_order_relaxed);
        if (wanted <= 1) { work(0); return; }
        while (threads + 1 < wanted) {
            const uint32_t id = ++threads, seen = epoch.load();
            std::thread([this, id, seen] { loop(id, seen); }).detach();
        }
        busy.store(threads, std::memory_order_relaxed);
        {
            std::lock_guard<std::mutex> lock(m);
            epoch.fetch_add(1, std::memory_order_release);
            if (sleeping) wake.notify_all();
        }
        work(0);
        for (int spin = 0; spin < 4000 && busy.load(std::memory_order_acquire); spin++) cpu_pause();
        if (busy.load(std::memory_order_acquire)) {
            std::unique_lock<std::mutex> lock(m);
            idle.wait(lock, [&] { return busy.load(std::memory_order_acquire) == 0; });
        }
    }
};

void run_grid(Dim3 grid, Dim3 block, KernelFn fn, void* arg, const char* name) {
    static const bool trace = getenv("GPURT_TRACE") != nullptr;
    static Pool& pool = *new Pool;  // never destroyed: its threads run until the process ends
    const uint64_t blocks = static_cast<uint64_t>(grid.x) * grid.y * grid.z;
    if (!blocks || !block.x || !block.y || !block.z) return;
    const auto t0 = std::chrono::steady_clock::now();
    {
        std::lock_guard<std::mutex> lock(pool.launch);
        pool.grid = grid; pool.block = block; pool.blocks = blocks;
        pool.fn = fn; pool.arg = arg; pool.name = name;
        pool.run();
    }
    if (trace) fprintf(stderr, "[gpurt] %-36s %6llu x %-4u %9.3f ms\n", name, (unsigned long long)blocks, block.x * block.y * block.z,
                       std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count());
}

// Back-off inside a spin loop: let sibling threads of the block run, otherwise give the core away.
void relax(uint32_t ns) {
    Fiber* self = tls.cur;
    if (self) {
        if (Fiber* next = pick(worker, self)) {
            tls.cur = next;
            enter(worker, &self->sp, next);
            return;
        }
    }
    if (ns < 1000) { std::this_thread::yield(); return; }
    std::this_thread::sleep_for(std::chrono::nanoseconds(ns));
}

uint64_t ticks() {
#if defined(__x86_64__)
    uint32_t low, high;
    asm volatile("rdtsc" : "=a"(low), "=d"(high));
    return static_cast<uint64_t>(high) << 32 | low;
#else
    return static_cast<uint64_t>(std::chrono::steady_clock::now().time_since_epoch().count());
#endif
}

uint64_t memory_total() {
#if defined(_WIN32)
    MEMORYSTATUSEX st{};
    st.dwLength = sizeof st;
    return GlobalMemoryStatusEx(&st) ? st.ullTotalPhys : 0;
#elif defined(__APPLE__)
    uint64_t v = 0;
    size_t n = sizeof v;
    return sysctlbyname("hw.memsize", &v, &n, nullptr, 0) == 0 ? v : 0;
#else
    return static_cast<uint64_t>(sysconf(_SC_PHYS_PAGES)) * static_cast<uint64_t>(sysconf(_SC_PAGESIZE));
#endif
}

uint64_t memory_free() {
#if defined(_WIN32)
    MEMORYSTATUSEX st{};
    st.dwLength = sizeof st;
    return GlobalMemoryStatusEx(&st) ? st.ullAvailPhys : 0;
#elif defined(_SC_AVPHYS_PAGES)
    return static_cast<uint64_t>(sysconf(_SC_AVPHYS_PAGES)) * static_cast<uint64_t>(sysconf(_SC_PAGESIZE));
#else
    return memory_total() / 2;
#endif
}

}  // namespace gpurt
