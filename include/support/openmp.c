// The functions behind `#pragma omp` and <omp.h>, up to OpenMP 4.5: teams of threads, loops, tasks, locks, places. gpucc's
// linker compiles this file for programs with -fopenmp when there is no libgomp. Names and meanings are those of GNU
// libgomp, as far as gpucc's own code calls them (src/host_omp.hpp, gen_outlined in src/gpu_func_codegen.cuh).
//
// How it works
// * A thread has a Thread for good and is a Member of the team that it works in. `self` is that Member. Outside of parallel
//   regions, a thread is the only member of a team of its own.
// * Threads that are out of work wait for the next region ("docked"). They spin for a while and then sleep.
// * Tasks wait in a queue per member. The owner takes the newest, others take the oldest.
// * Whoever waits, at a barrier or for tasks, runs tasks meanwhile: at a barrier any, elsewhere descendants of its own
//   task only. (OpenMP demands it: else a task could wait for a lock that a task below it on the same stack holds.)
// * In a team of one thread, tasks run at once.
#define _GNU_SOURCE   // glibc needs this to show aligned_alloc to C99
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>

typedef unsigned long u64;
typedef unsigned int u32;

#define SUPPORT __attribute__((weak))
#define EVERYONE 0x7fffffff

#define get(p)       __atomic_load_n(p, __ATOMIC_ACQUIRE)
#define peek(p)      __atomic_load_n(p, __ATOMIC_RELAXED)
#define put(p, v)    __atomic_store_n(p, v, __ATOMIC_RELEASE)
#define add(p, v)    __atomic_add_fetch(p, v, __ATOMIC_SEQ_CST)
#define sub(p, v)    __atomic_sub_fetch(p, v, __ATOMIC_SEQ_CST)
#define swap(p, v)   __atomic_exchange_n(p, v, __ATOMIC_SEQ_CST)
#define cas(p, was, v) __atomic_compare_exchange_n(p, was, v, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)

// ---------------------------------------------------------------- waiting

// A system call leaves errno alone here, as a barrier must.
enum { FUTEX_WAIT_PRIVATE = 128, FUTEX_WAKE_PRIVATE = 129 };
#ifdef __aarch64__
enum { SYS_FUTEX = 98, SYS_SETAFFINITY = 122, SYS_GETAFFINITY = 123 };
static void pause_cpu(void) { __asm__ volatile("isb"); }   // takes about as long as `pause` of x86; `yield` takes no time
static long call(long n, long a, long b, long c) {
    register long x8 __asm__("x8") = n;
    register long x0 __asm__("x0") = a;
    register long x1 __asm__("x1") = b;
    register long x2 __asm__("x2") = c;
    register long x3 __asm__("x3") = 0;
    __asm__ volatile("svc 0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3) : "memory", "cc");
    return x0;
}
#else
enum { SYS_FUTEX = 202, SYS_SETAFFINITY = 203, SYS_GETAFFINITY = 204 };
static void pause_cpu(void) { __asm__ volatile("pause"); }
static long call(long n, long a, long b, long c) {
    long r;
    register long none __asm__("r10") = 0;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(none) : "rcx", "r11", "memory");
    return r;
}
#endif

static int processors = 1;
static int running = 1;          // threads in teams
static int looking;              // threads without work that are not asleep, but for the first moments
static long spin = 300000, spin_crowded = 100;   // how often to look before going to sleep; the second if there are more threads than processors

static long patience(void) { return peek(&running) > processors ? spin_crowded : spin; }

// Something to sleep at. A sleeper counts itself and looks once more; a waker changes the condition and then looks for
// sleepers. So one of them sees the other.
typedef struct { int ticks, asleep; } Bell;

static void ring(Bell* b, int how_many) {
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    if (!peek(&b->asleep)) return;
    add(&b->ticks, 1);
    call(SYS_FUTEX, (long)&b->ticks, FUTEX_WAKE_PRIVATE, how_many);
}

#define WAIT_UNTIL(bell, condition)                                                             \
    for (long left_ = patience(); !(condition);) {                                              \
        if (left_ > 0) { left_--; pause_cpu(); continue; }                                      \
        add(&(bell)->asleep, 1);                                                                \
        const int ticks_ = __atomic_load_n(&(bell)->ticks, __ATOMIC_SEQ_CST);                   \
        if (!(condition)) call(SYS_FUTEX, (long)&(bell)->ticks, FUTEX_WAIT_PRIVATE, ticks_);    \
        sub(&(bell)->asleep, 1);                                                                \
    }

// 0: free, 1: taken, 2: taken, and somebody sleeps
static int try_lock(int* l) { int was = 0; return peek(l) == 0 && cas(l, &was, 1); }
static void lock(int* l) {
    if (try_lock(l)) return;
    for (int left = peek(&running) > processors ? 50 : 1000; left > 0; left--) {
        pause_cpu();
        if (try_lock(l)) return;
    }
    while (swap(l, 2) != 0) call(SYS_FUTEX, (long)l, FUTEX_WAIT_PRIVATE, 2);
}
static void unlock(int* l) { if (swap(l, 0) == 2) call(SYS_FUTEX, (long)l, FUTEX_WAKE_PRIVATE, 1); }

// ---------------------------------------------------------------- data

typedef struct {   // what the omp_set_ functions change, for one task and those that it makes
    int threads, max_active, dynamic, schedule, chunk, device;
} Settings;

typedef struct Group { struct Group* outer; long count; } Group;   // a taskgroup, and its unfinished tasks
struct Task;
typedef struct Follower { struct Task* task; struct Follower* next; } Follower;   // a task that waits for another one
typedef struct { void* address; struct Task* writer; struct Task** readers; int n, cap; } Use;   // the last tasks that named an address
typedef struct { Use* use; u32 cap, used; } Uses;

#define REFERENCE (1l << 32)
#define CHILDREN(links) ((u32)(links))
#define FINISHED ((Follower*)1)
enum { INLINE_BYTES = 128, INLINE_FOLLOWERS = 3 };

typedef struct Task {
    void (*run)(void*);
    void* data;
    struct Task* parent;         // valid as long as this task is, even if the parent has finished
    u32 parent_life, life;       // `life` changes when the memory becomes another task
    struct Task *newer, *older;  // in a queue; `newer` also links free ones
    Group* group;
    Follower* followers;         // FINISHED once the task has
    Uses* uses;                  // the `depend` clauses of its children
    long links;                  // low half: unfinished children; high half: other references, one of them its own until it has finished
    int blockers;                // tasks to wait for
    int depth, priority;
    char deferred, final, is_wait, big, named;   // named: the parent's `uses` has it, so other tasks may wait for it
    Settings set;
    struct Thread* home;         // where the memory goes back to
    Follower spare[INLINE_FOLLOWERS];
    __attribute__((aligned(16))) char bytes[INLINE_BYTES];
} __attribute__((aligned(64))) Task;

enum { STATIC = 1, DYNAMIC = 2, GUIDED = 3, AUTO = 4 };
typedef struct Share {           // a loop, `sections` or `single` that a team has come to
    struct Share* next;          // the one after it, once a thread has got there
    int left, claimed, kind;     // threads that have gone on to the next; one of them makes the next
    long start, step;
    u64 count, chunk;
    __attribute__((aligned(64))) u64 at;     // the first iteration that nobody has
    __attribute__((aligned(64))) u64 turn;   // ordered: the first iteration that is not done
    Bell bell;
} __attribute__((aligned(64))) Share;

typedef struct Member {
    struct Team* team;
    int id;
    struct Thread* thread;
    Task* current;
    Share* share;                // the last one it came to
    u64 from, to, trip;          // its chunk
    int place, first, places;    // where it runs, and the places for its team
    int victim;
    Task implicit;
    __attribute__((aligned(64))) int lock;   // the queue
    int queued;
    Task *newest, *oldest;
    u64 made, done;              // tasks that this thread has put off, and those that it has finished
} __attribute__((aligned(128))) Member;

typedef struct Team {
    int n, cap, level, active;
    Member* parent;
    void (*run)(void*);
    void* data;
    void* copies;                // copyprivate
    Share* root;                 // where all threads start
    int users;                   // members 1 to users - 1 may still be on their way out
    int bind;
    struct Team* next;
    Settings set;
    __attribute__((aligned(64))) int arrived;   // threads at the barrier
    __attribute__((aligned(64))) u32 phase;  // changes when the barrier opens
    int has_tasks;
    int waiting;                 // threads that sleep, but not at the barrier
    Bell bell;
    __attribute__((aligned(64))) int share_lock;
    Share* shares;               // unused
    Member member[];
} __attribute__((aligned(128))) Team;

typedef struct Block { struct Block* next; __attribute__((aligned(64))) Task task[16]; } Block;

typedef struct Thread {
    __attribute__((aligned(64))) int busy;   // set by the primary thread of a team, cleared by this one
    Bell bell;
    Member* job;
    struct Thread* next;         // among the idle ones
    int bound;                   // its place, or -1
    struct Thread** kept;        // the threads of its last region, which will be those of its next one
    int nkept, cap;
    Team* teams;                 // unused
    Team* root;                  // for work outside of parallel regions
    Task* tasks;                 // unused
    Block* blocks;
    Group* groups;               // unused
    __attribute__((aligned(64))) Task* returned;   // unused, from other threads
} Thread;

static __thread Member* self;

static int  idle_lock;
static Thread* idle;
static pthread_key_t key;
static pthread_attr_t attributes;
static Settings initial = { 1, 1, 0, DYNAMIC, 1, 0 };
static int  thread_limit = EVERYONE, max_priority, policy = -1;
enum { MAX_LEVELS = 255, LIST = 16 };
static int  threads_list[LIST], nthreads_list, bind_list[LIST], nbind_list;

static void fail(const char* what) { dprintf(2, "OpenMP: %s\n", what); abort(); }
static void* memory(size_t bytes, size_t align) {
    void* p = aligned_alloc(align, (bytes + align - 1) & ~(align - 1));
    if (!p) fail("out of memory");
    return p;
}

// ---------------------------------------------------------------- places: OMP_PLACES and OMP_PROC_BIND

enum { MAX_CPUS = 1024, WORDS = MAX_CPUS / 64 };
typedef struct { u64 bits[WORDS]; } Cpus;
static Cpus available;
static Cpus* place;
static int nplaces;

static int  has(const Cpus* c, long i) { return i >= 0 && i < MAX_CPUS && c->bits[i / 64] >> (i % 64) & 1; }
static void include(Cpus* c, long i) { c->bits[i / 64] |= 1ul << (i % 64); }
static int  size(const Cpus* c) { int n = 0; for (int i = 0; i < WORDS; i++) n += __builtin_popcountl(c->bits[i]); return n; }

static void add_place(const Cpus* c) {
    Cpus* p = realloc(place, (nplaces + 1) * sizeof *p);
    if (!p) fail("out of memory");
    place = p;
    place[nplaces++] = *c;
}

static void blanks(const char** s) { while (**s == ' ' || **s == '\t' || **s == '\n') ++*s; }
static int  sign(const char** s, char c) { blanks(s); if (**s != c) return 0; ++*s; return 1; }
static int  number(const char** s, long* v) {
    char* end;
    blanks(s);
    *v = strtol(*s, &end, 10);
    if (end == *s) return 0;
    *s = end;
    return 1;
}
static int word(const char** s, const char* w) {
    blanks(s);
    const size_t n = strlen(w);
    for (size_t i = 0; i < n; i++) if (((*s)[i] | 32) != w[i]) return 0;
    const char c = (*s)[n];
    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_') return 0;
    *s += n;
    return 1;
}
static int at_end(const char** s) { blanks(s); return !**s; }

// The processors that share a core or a socket with processor i, itself included
static Cpus neighbours(int i, const char* what, const char* old_name) {
    Cpus c = { { 0 } };
    char text[1024];
    for (int k = 0; k < 2; k++) {
        snprintf(text, sizeof text, "/sys/devices/system/cpu/cpu%d/topology/%s", i, k ? old_name : what);
        FILE* f = fopen(text, "r");
        if (!f) continue;
        const char* s = fgets(text, sizeof text, f);
        fclose(f);
        long a, b;
        while (s && number(&s, &a)) {
            b = a;
            if (sign(&s, '-')) number(&s, &b);
            for (; a <= b; a++) if (has(&available, a)) include(&c, a);
            if (!sign(&s, ',')) break;
        }
        break;
    }
    if (!has(&c, i)) include(&c, i);
    return c;
}

static void named_places(const char* what, const char* old_name, long most) {
    Cpus seen = { { 0 } };
    for (int i = 0; i < MAX_CPUS && nplaces < most; i++) {
        if (!has(&available, i) || has(&seen, i)) continue;
        Cpus c = { { 0 } };
        if (what) c = neighbours(i, what, old_name); else include(&c, i);
        for (int k = 0; k < WORDS; k++) seen.bits[k] |= c.bits[k];
        add_place(&c);
    }
}

// `threads`, `cores(4)`, or a list as `{0,1},{2:2},{4:2}:3:2`: first:number:distance, of processors and of places
static int read_places(const char* s) {
    static const struct { const char *name, *file, *old_name; } NAMES[] = {
        { "threads", 0, 0 }, { "cores", "core_cpus_list", "thread_siblings_list" }, { "sockets", "package_cpus_list", "core_siblings_list" } };
    for (int k = 0; k < 3; k++) {
        if (!word(&s, NAMES[k].name)) continue;
        long most = EVERYONE;
        if (sign(&s, '(') && (!number(&s, &most) || most < 1 || !sign(&s, ')'))) return 0;
        if (!at_end(&s)) return 0;
        named_places(NAMES[k].file, NAMES[k].old_name, most);
        return 1;
    }
    do {
        long list[MAX_CPUS], n = 0, count = 1, step = 1;
        if (sign(&s, '{')) {
            do {
                long from, k = 1, by = 1;
                const int out = sign(&s, '!');
                if (!number(&s, &from) || (sign(&s, ':') && (!number(&s, &k) || (sign(&s, ':') && !number(&s, &by))))) return 0;
                if (from < 0 || k < 1 || k > MAX_CPUS) return 0;
                for (long i = 0; i < k; i++) {
                    if (out) { for (long j = 0; j < n; j++) if (list[j] == from + i * by) list[j] = -MAX_CPUS * 2l; }
                    else if (n < MAX_CPUS) list[n++] = from + i * by;
                }
            } while (sign(&s, ','));
            if (!sign(&s, '}')) return 0;
        } else if (!number(&s, &list[n++])) {
            return 0;
        }
        if (sign(&s, ':') && (!number(&s, &count) || (sign(&s, ':') && !number(&s, &step)))) return 0;
        if (count < 1 || count > MAX_CPUS) return 0;
        for (long i = 0; i < count; i++) {
            Cpus c = { { 0 } };
            for (long j = 0; j < n; j++) if (has(&available, list[j] + i * step)) include(&c, list[j] + i * step);
            if (size(&c)) add_place(&c);
        }
    } while (sign(&s, ','));
    return at_end(&s);
}

static void run_at(Thread* t, int where) {
    if (where < 0 || where == t->bound) return;
    t->bound = where;
    call(SYS_SETAFFINITY, 0, sizeof(Cpus), (long)&place[where]);
}

// Part number i of n parts of `whole`, the first of which are one larger if that is needed
static int part(int whole, int n, int i) { return whole / n * i + (i < whole % n ? i : whole % n); }

// Where thread `id` of a team of n goes. `p` is the primary thread as it was before the region.
enum { ANYWHERE = 0, ANY_PLACE = 1, PRIMARY = 2, CLOSE = 3, SPREAD = 4 };
static void choose_place(Member* m, const Member* p, int n, int bind) {
    m->first = p->first;
    m->places = p->places;
    m->place = p->place;
    if (p->place < 0 || bind == ANYWHERE || bind == PRIMARY) return;
    const int of = p->places, here = p->place - p->first;
    if (n > of) {   // several threads for a place, next to each other
        int to = 0;
        while (to + 1 < of && part(n, of, to + 1) <= m->id) to++;
        m->place = p->first + (here + to) % of;
        if (bind == SPREAD) { m->first = m->place; m->places = 1; }
    } else if (bind == SPREAD) {
        int mine = 0;
        while (mine + 1 < n && part(of, n, mine + 1) <= here) mine++;
        mine = (mine + m->id) % n;
        m->first = p->first + part(of, n, mine);
        m->places = part(of, n, mine + 1) - part(of, n, mine);
        if (m->id) m->place = m->first;
    } else {
        m->place = p->first + (here + m->id) % of;
    }
}

// ---------------------------------------------------------------- the start of a program

static const char* variable(const char* name) {
    const char* s = getenv(name);
    if (!s) return 0;
    const char* p = s;
    return at_end(&p) ? 0 : s;
}
static void wrong(const char* name) { dprintf(2, "OpenMP: the value of %s is not valid: %s\n", name, getenv(name)); }

static int read_number(const char* name, long least, long most, int* to) {
    const char* s = variable(name);
    long v;
    if (!s) return 0;
    if (!number(&s, &v) || !at_end(&s) || v < least) { wrong(name); return 0; }
    *to = v > most ? most : v;
    return 1;
}
static int read_truth(const char* name, int* to) {
    const char* s = variable(name);
    if (!s) return 0;
    if (word(&s, "true") && at_end(&s)) *to = 1;
    else if (word(&s, "false") && at_end(&s)) *to = 0;
    else { wrong(name); return 0; }
    return 1;
}

static void read_schedule(void) {
    const char* s = variable("OMP_SCHEDULE");
    if (!s) return;
    if ((word(&s, "monotonic") || word(&s, "nonmonotonic")) && !sign(&s, ':')) { wrong("OMP_SCHEDULE"); return; }
    const int kind = word(&s, "static") ? STATIC : word(&s, "dynamic") ? DYNAMIC : word(&s, "guided") ? GUIDED : word(&s, "auto") ? AUTO : 0;
    long chunk = kind == STATIC || kind == AUTO ? 0 : 1;
    if (!kind || (sign(&s, ',') && (!number(&s, &chunk) || chunk < 1 || chunk > EVERYONE)) || !at_end(&s)) { wrong("OMP_SCHEDULE"); return; }
    initial.schedule = kind;
    initial.chunk = chunk;
}

static size_t stack_size(void) {
    const char *name = variable("OMP_STACKSIZE") ? "OMP_STACKSIZE" : "GOMP_STACKSIZE", *s = variable(name);
    long v;
    if (s) {
        if (number(&s, &v) && v > 0) {
            blanks(&s);
            const char unit = *s ? *s | 32 : 'k';
            const int shift = unit == 'b' ? 0 : unit == 'k' ? 10 : unit == 'm' ? 20 : unit == 'g' ? 30 : -1;
            if (*s) s++;
            if (shift >= 0 && at_end(&s) && v <= (1l << 46 >> shift)) return (((size_t)v << shift) + 65535) & ~65535ul;
        }
        wrong(name);
    }
    struct rlimit r;   // else as much as the first thread has
    if (getrlimit(RLIMIT_STACK, &r) != 0 || r.rlim_cur == RLIM_INFINITY || r.rlim_cur < (1 << 17)) return 8 << 20;
    return (r.rlim_cur + 4095) & ~4095ul;
}

static void display(const char* s) {
    static const char *const BIND[] = { "FALSE", "TRUE", "MASTER", "CLOSE", "SPREAD" }, *const KIND[] = { "", "STATIC", "DYNAMIC", "GUIDED", "AUTO" };
    size_t stack;
    if (!word(&s, "true") && !word(&s, "verbose")) return;
    pthread_attr_getstacksize(&attributes, &stack);
    dprintf(2, "\nOPENMP DISPLAY ENVIRONMENT BEGIN\n  _OPENMP = '201511'\n  OMP_DYNAMIC = '%s'\n  OMP_NUM_THREADS = '%d", initial.dynamic ? "TRUE" : "FALSE", initial.threads);
    for (int i = 1; i < nthreads_list; i++) dprintf(2, ",%d", threads_list[i]);
    dprintf(2, "'\n  OMP_SCHEDULE = '%s", KIND[initial.schedule]);
    if (initial.chunk > (initial.schedule != STATIC)) dprintf(2, ",%d", initial.chunk);
    dprintf(2, "'\n  OMP_PROC_BIND = '%s", BIND[bind_list[0]]);
    for (int i = 1; i < nbind_list; i++) dprintf(2, ",%s", BIND[bind_list[i]]);
    dprintf(2, "'\n  OMP_PLACES = '");
    for (int i = 0; i < nplaces; i++) {
        const char* between = i ? ",{" : "{";
        for (int c = 0; c < MAX_CPUS; c++) if (has(&place[i], c)) { dprintf(2, "%s%d", between, c); between = ","; }
        dprintf(2, "}");
    }
    dprintf(2, "'\n  OMP_STACKSIZE = '%zuB'\n  OMP_WAIT_POLICY = '%s'\n  OMP_THREAD_LIMIT = '%d'\n  OMP_MAX_ACTIVE_LEVELS = '%d'\n  OMP_CANCELLATION = 'FALSE'\n"
               "  OMP_DEFAULT_DEVICE = '%d'\n  OMP_MAX_TASK_PRIORITY = '%d'\nOPENMP DISPLAY ENVIRONMENT END\n",
            stack, policy > 0 ? "ACTIVE" : "PASSIVE", thread_limit, initial.max_active, initial.device, max_priority);
}

static void goodbye(void*);
static void after_fork(void);

static void begin(void) {
    const long bytes = call(SYS_GETAFFINITY, 0, sizeof available, (long)&available);
    processors = bytes > 0 ? size(&available) : sysconf(_SC_NPROCESSORS_ONLN);
    if (processors < 1) processors = 1;
    initial.threads = processors;

    const char* s = variable("OMP_NUM_THREADS");
    if (s) {
        long v;
        int n = 0;
        do {
            if (!number(&s, &v) || v < 1) { n = 0; break; }
            if (n < LIST) threads_list[n++] = v > 65536 ? 65536 : v;
        } while (sign(&s, ','));
        if (!n || !at_end(&s)) wrong("OMP_NUM_THREADS");
        else { nthreads_list = n; initial.threads = threads_list[0]; }
    }
    s = variable("OMP_PROC_BIND");
    int bind_given = 0;
    if (s) {
        int n = 0, bad = 0;
        do {
            const int b = word(&s, "false") ? ANYWHERE : word(&s, "true") ? ANY_PLACE : word(&s, "master") || word(&s, "primary") ? PRIMARY : word(&s, "close") ? CLOSE : word(&s, "spread") ? SPREAD : -1;
            if (b < 0) bad = 1; else if (n < LIST) bind_list[n++] = b;
        } while (!bad && sign(&s, ','));
        if (bad || !at_end(&s)) { wrong("OMP_PROC_BIND"); bind_list[0] = ANYWHERE; }
        else { nbind_list = n; bind_given = 1; }
    }
    s = variable("OMP_PLACES");
    if (s && (!bind_given || bind_list[0] != ANYWHERE)) {
        if (!read_places(s) || !nplaces) { wrong("OMP_PLACES"); nplaces = 0; }
        else if (!bind_given) { bind_list[0] = ANY_PLACE; nbind_list = 1; }
    }
    if (nbind_list && bind_list[0] != ANYWHERE && !nplaces) named_places(0, 0, EVERYONE);

    int nested = 0;
    read_truth("OMP_DYNAMIC", &initial.dynamic);
    if (read_truth("OMP_NESTED", &nested)) initial.max_active = nested ? MAX_LEVELS : 1;
    else if (nthreads_list > 1 || nbind_list > 1) initial.max_active = MAX_LEVELS;
    read_number("OMP_MAX_ACTIVE_LEVELS", 0, MAX_LEVELS, &initial.max_active);
    read_number("OMP_THREAD_LIMIT", 1, EVERYONE, &thread_limit);
    read_number("OMP_MAX_TASK_PRIORITY", 0, EVERYONE, &max_priority);
    read_number("OMP_DEFAULT_DEVICE", 0, EVERYONE, &initial.device);
    read_schedule();

    s = variable("OMP_WAIT_POLICY");
    if (s) {
        if (word(&s, "active")) policy = 1; else if (word(&s, "passive")) policy = 0;
        if (policy < 0 || !at_end(&s)) wrong("OMP_WAIT_POLICY");
    }
    if (policy == 1) { spin = 30000000000l; spin_crowded = 1000; }
    if (policy == 0) spin = spin_crowded = 0;
    s = variable("GOMP_SPINCOUNT");
    if (s) {
        long v;
        if (word(&s, "infinite") || word(&s, "infinity")) spin = 1l << 62;
        else if (number(&s, &v) && v >= 0 && at_end(&s)) spin = v;
        else wrong("GOMP_SPINCOUNT");
        if (spin_crowded > spin) spin_crowded = spin;
    }

    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    if (pthread_attr_setstacksize(&attributes, stack_size()) != 0) wrong("OMP_STACKSIZE");
    pthread_key_create(&key, goodbye);
    pthread_atfork(0, 0, after_fork);
    s = variable("OMP_DISPLAY_ENV");
    if (s) display(s);
}

// ---------------------------------------------------------------- memory of tasks

static Task* new_task(Thread* t) {
    if (!t->tasks) t->tasks = swap(&t->returned, 0);
    if (!t->tasks) {
        Block* b = memory(sizeof *b, 64);
        b->next = t->blocks;
        t->blocks = b;
        for (int i = 0; i < 16; i++) { b->task[i].home = t; b->task[i].life = 1; b->task[i].newer = t->tasks; t->tasks = &b->task[i]; }
    }
    Task* k = t->tasks;
    t->tasks = k->newer;
    // Another thread may look at the task that this was, see descends
    __atomic_store_n(&k->life, k->life + 1, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_SEQ_CST);
    k->big = 0;
    return k;
}

static void old_task(Thread* t, Task* k) {
    if (k->big) { free(k->data); k->big = 0; }
    if (k->home == t) { k->newer = t->tasks; t->tasks = k; return; }
    Task* top = get(&k->home->returned);
    do k->newer = top; while (!cas(&k->home->returned, &top, k));
}

// The last reference is nobody else's business.
static void drop(Thread* t, Task* k) { if (get(&k->links) == REFERENCE || sub(&k->links, REFERENCE) == 0) old_task(t, k); }

static void begin_task(Task* k, Task* parent) {
    __atomic_store_n(&k->parent, parent, __ATOMIC_RELAXED);
    __atomic_store_n(&k->parent_life, parent ? parent->life : 0, __ATOMIC_RELAXED);
    k->group = parent ? parent->group : 0;
    k->followers = 0;
    k->uses = 0;
    k->links = REFERENCE;
    k->blockers = 1;
    k->depth = parent ? parent->depth + 1 : 0;
    k->priority = 0;
    k->deferred = k->is_wait = k->big = k->named = 0;
    k->final = parent && parent->final;
    if (parent) k->set = parent->set;
}

// ---------------------------------------------------------------- threads and teams

static void begin_member(Member* m, Team* t, int id, Thread* thread) {
    m->team = t;
    m->id = id;
    m->thread = thread;
    m->current = &m->implicit;
    m->share = t->root;
    m->victim = id;
    m->made = m->done = 0;   // their sums over a team are the same, but not those over the members of a smaller one
    begin_task(&m->implicit, 0);
    m->implicit.set = t->set;
}

static Team* new_team(int cap) {
    Team* t = memory(sizeof *t + cap * sizeof(Member), 128);
    memset(t, 0, sizeof *t + cap * sizeof(Member));
    t->cap = cap;
    t->root = memory(sizeof(Share), 64);
    memset(t->root, 0, sizeof(Share));
    return t;
}

static void free_team(Team* t) {
    while (t->shares) { Share* s = t->shares; t->shares = s->next; free(s); }
    free(t->root);
    free(t);
}

static Thread* new_thread(void) {
    Thread* t = memory(sizeof *t, 64);
    memset(t, 0, sizeof *t);
    t->bound = -1;
    return t;
}

static pthread_once_t once = PTHREAD_ONCE_INIT;

static __attribute__((noinline)) Member* first_time(void) {
    pthread_once(&once, begin);
    Thread* t = new_thread();
    Team* r = t->root = new_team(1);
    r->n = 1;
    r->set = initial;
    Member* m = &r->member[0];
    begin_member(m, r, 0, t);
    m->place = nplaces ? 0 : -1;
    m->places = nplaces;
    run_at(t, m->place);
    pthread_setspecific(key, t);
    return self = m;
}
static Member* me(void) { Member* m = self; return m ? m : first_time(); }

// Before main, so that threads which the program makes itself also find what it had been started with
__attribute__((constructor)) static void start(void) { me(); }

static void wait_docked(Team* t) {
    for (int i = 1; i < t->users; i++) { Thread* w = t->member[i].thread; WAIT_UNTIL(&w->bell, !get(&w->busy)); }
    t->users = 0;
}

static void give_back(Thread* w) {
    lock(&idle_lock);
    w->next = idle;
    idle = w;
    unlock(&idle_lock);
}

// A thread of the program ends
static void goodbye(void* p) {
    Thread* t = p;
    if (self && self->thread == t) self = 0;
    for (Team *k = t->teams, *next; k; k = next) { next = k->next; wait_docked(k); free_team(k); }
    for (int i = 0; i < t->nkept; i++) give_back(t->kept[i]);
    free_team(t->root);
    for (Block *b = t->blocks, *next; b; b = next) { next = b->next; free(b); }
    for (Group *g = t->groups, *next; g; g = next) { next = g->outer; free(g); }
    free(t->kept);
    free(t);
}

// A child process has only the thread that made it.
static void after_fork(void) {
    idle_lock = 0;
    idle = 0;
    running = 1;
    looking = 0;
    if (!self || self->team->level) return;
    self->thread->nkept = 0;
    self->thread->teams = 0;
}

static void barrier(Member* m);

// Waits for work. After a region with many threads, those that the next ones have no use for must not take the processors
// from the others.
static void dock(Thread* t) {
    int counted = 0;
    long looks = 0, left = patience();
    while (!get(&t->busy)) {
        if (left > 0) {
            left--;
            pause_cpu();
            if (++looks % 1024) continue;
            if (!counted) { counted = 1; add(&looking, 1); }
            if (peek(&running) + peek(&looking) > processors) left = 0;
            continue;
        }
        if (counted) { counted = 0; sub(&looking, 1); }
        add(&t->bell.asleep, 1);
        const int ticks = __atomic_load_n(&t->bell.ticks, __ATOMIC_SEQ_CST);
        if (!get(&t->busy)) call(SYS_FUTEX, (long)&t->bell.ticks, FUTEX_WAIT_PRIVATE, ticks);
        sub(&t->bell.asleep, 1);
    }
    if (counted) sub(&looking, 1);
}

static void* work(void* p) {
    Thread* t = p;
    for (;;) {
        dock(t);
        Member* m = t->job;
        begin_member(m, m->team, m->id, t);
        choose_place(m, m->team->parent, m->team->n, m->team->bind);
        run_at(t, m->place);
        self = m;
        m->team->run(m->team->data);
        barrier(m);
        __atomic_store_n(&t->busy, 0, __ATOMIC_SEQ_CST);
        ring(&t->bell, EVERYONE);
    }
    return 0;
}

static Thread* another_thread(void) {
    lock(&idle_lock);
    Thread* w = idle;
    if (w) idle = w->next;
    unlock(&idle_lock);
    if (w) return w;
    w = new_thread();
    pthread_t id;
    if (pthread_create(&id, &attributes, work, w) == 0) return w;
    free(w);
    return 0;
}

SUPPORT void GOMP_parallel(void (*run)(void*), void* data, u32 threads, u32 flags) {
    Member* m = me();
    Team* outer = m->team;
    Thread* thread = m->thread;
    const Settings* set = &m->current->set;
    int n = threads ? threads > 65536 ? 65536 : (int)threads : set->threads;
    if (outer->active >= set->max_active) n = 1;
    if (set->dynamic && n > processors) n = processors;
    if (n > 1) {
        const int all = add(&running, n - 1);
        if (all > thread_limit) {
            const int less = all - thread_limit < n - 1 ? all - thread_limit : n - 1;
            sub(&running, less);
            n -= less;
        }
    }

    Team **at = &thread->teams, *t;
    while (*at && (*at)->cap < n) at = &(*at)->next;
    if ((t = *at)) {
        *at = t->next;
        wait_docked(t);
    } else {
        int cap = 1;
        while (cap < n) cap *= 2;
        t = new_team(cap);
    }

    // The threads of an outermost region stay with this one. So they have their threadprivate variables in the next region too.
    const int keep = outer->active == 0;
    for (int i = 1; i < n; i++) {
        Thread* w = keep && i <= thread->nkept ? thread->kept[i - 1] : another_thread();
        if (!w) {
            static int told;
            if (!swap(&told, 1)) dprintf(2, "OpenMP: the system has started only %d of %d threads\n", i, n);
            sub(&running, n - i);
            n = i;
            break;
        }
        t->member[i].thread = w;
        if (keep && i > thread->nkept) {
            if (i > thread->cap) {
                thread->cap = i * 2;
                thread->kept = realloc(thread->kept, thread->cap * sizeof *thread->kept);
                if (!thread->kept) fail("out of memory");
            }
            thread->kept[thread->nkept++] = w;
        }
    }

    t->n = n;
    t->level = outer->level + 1;
    t->active = outer->active + (n > 1);
    t->parent = m;
    t->run = run;
    t->data = data;
    t->has_tasks = 0;
    t->set = *set;
    if (t->level < nthreads_list) t->set.threads = threads_list[t->level];
    t->bind = !nbind_list ? ANYWHERE : bind_list[t->level <= nbind_list ? t->level - 1 : nbind_list - 1];
    if (t->bind != ANYWHERE && (flags & 7)) t->bind = flags & 7;
    for (int i = 1; i < n; i++) {
        Thread* w = t->member[i].thread;
        WAIT_UNTIL(&w->bell, !get(&w->busy));
        t->member[i].team = t;
        t->member[i].id = i;
        w->job = &t->member[i];
        __atomic_store_n(&w->busy, 1, __ATOMIC_SEQ_CST);
        ring(&w->bell, EVERYONE);
    }
    t->users = n;

    Member* first = &t->member[0];
    begin_member(first, t, 0, thread);
    choose_place(first, m, n, t->bind);
    self = first;
    run(data);
    barrier(first);
    self = m;

    // All threads stand at the same construct, the last one. The next region starts there.
    t->root = first->share;
    t->root->next = 0;
    t->root->left = t->root->claimed = 0;
    if (n > 1) sub(&running, n - 1);
    if (!keep) {
        const int users = t->users;
        wait_docked(t);
        for (int i = 1; i < users; i++) give_back(t->member[i].thread);
    }
    t->next = thread->teams;
    thread->teams = t;
}

// ---------------------------------------------------------------- tasks

// Is a task in a queue, which is locked, a descendant of a task of this thread? Tasks between them may finish meanwhile, and
// their memory may be in use for another task; then its `life` is a different one, and the answer is no.
static int descends(const Task* k, const Task* from) {
    const Task* p = k->parent;
    u32 life = k->parent_life;
    for (int up = k->depth - from->depth; up > 0; up--) {
        if (p == from) return life == from->life;
        if (!p) return 0;
        const Task* next = __atomic_load_n(&p->parent, __ATOMIC_RELAXED);
        const u32 next_life = __atomic_load_n(&p->parent_life, __ATOMIC_RELAXED);
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&p->life, __ATOMIC_RELAXED) != life) return 0;
        p = next;
        life = next_life;
    }
    return 0;
}

// What a thread waits for
enum { BARRIER, TASKS, GROUP, OTHERS };
typedef struct { int what; u32 phase; Task* wait; } Until;

static int over(const Member* m, const Until* u) {
    switch (u->what) {
        case BARRIER: return get(&m->team->phase) != u->phase;
        case TASKS:   return CHILDREN(get(&m->current->links)) == 0;
        case GROUP:   return get(&m->current->group->count) == 0;
        default:      return get(&u->wait->blockers) == 0;
    }
}

static int may_run(const Member* m, const Until* u, const Task* k) {
    if (u->what == BARRIER || descends(k, m->current)) return 1;
    if (u->what == GROUP) for (const Group* g = k->group; g; g = g->outer) if (g == m->current->group) return 1;
    return 0;
}

static void enqueue(Member* m, Task* k) {
    lock(&m->lock);
    Task *newer = 0, *older = m->newest;
    while (older && older->priority > k->priority) { newer = older; older = older->older; }
    k->newer = newer;
    k->older = older;
    *(newer ? &newer->older : &m->newest) = k;
    *(older ? &older->newer : &m->oldest) = k;
    put(&m->queued, m->queued + 1);
    unlock(&m->lock);
    Team* t = m->team;
    if (!peek(&t->has_tasks)) put(&t->has_tasks, 1);
    // A thread that goes to sleep counts itself and then locks each queue, so it finds the task or is seen here.
    if (__atomic_load_n(&t->bell.asleep, __ATOMIC_SEQ_CST)) ring(&t->bell, peek(&t->waiting) ? EVERYONE : 1);
}

// A task for this thread out of the queue of `from`, or null. If `all` is not set, only the first one in line is tried.
static Task* take(Member* m, Member* from, const Until* u, int all) {
    if (!all && peek(&from->queued) == 0) return 0;
    if (all || from == m) lock(&from->lock); else if (!try_lock(&from->lock)) return 0;
    const int newest = from == m || max_priority;
    Task* k = newest ? from->newest : from->oldest;
    while (k && !may_run(m, u, k)) k = !all ? 0 : newest ? k->older : k->newer;
    if (k) {
        *(k->newer ? &k->newer->older : &from->newest) = k->older;
        *(k->older ? &k->older->newer : &from->oldest) = k->newer;
        put(&from->queued, from->queued - 1);
    }
    unlock(&from->lock);
    return k;
}

static Task* find(Member* m, const Until* u, int all) {
    Team* t = m->team;
    Task* k = take(m, m, u, all);
    for (int i = 0; !k && i < t->n; i++) {
        Member* from = &t->member[m->victim];
        if (from != m) k = take(m, from, u, all);
        if (!k && ++m->victim >= t->n) m->victim = 0;
    }
    return k;
}

static void open_barrier(Team* t) {
    __atomic_store_n(&t->arrived, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&t->phase, t->phase + 1, __ATOMIC_SEQ_CST);
    ring(&t->bell, EVERYONE);
}

// Opens the barrier if all threads are there and no task is left. Tasks only come from running tasks then. So if the number of
// finished ones, read first, is that of all that have been made, read afterwards, there was a moment without any.
static void try_open(Team* t, u32 phase) {
    int all = t->n;
    if (get(&t->arrived) != all) return;
    u64 done = 0, made = 0;
    for (int i = 0; i < t->n; i++) done += get(&t->member[i].done);
    for (int i = 0; i < t->n; i++) made += get(&t->member[i].made);
    if (done != made || get(&t->phase) != phase) return;
    if (cas(&t->arrived, &all, -1)) open_barrier(t);   // only one of those who see it
}

static void forget_uses(Thread* thread, Task* k) {
    Uses* s = k->uses;
    if (!s) return;
    k->uses = 0;
    for (u32 i = 0; i < s->cap; i++) {
        if (s->use[i].writer) drop(thread, s->use[i].writer);
        for (int r = 0; r < s->use[i].n; r++) drop(thread, s->use[i].readers[r]);
        free(s->use[i].readers);
    }
    free(s->use);
    free(s);
}

static void run_task(Member* m, Task* k) {
    Team* t = m->team;
    Thread* thread = m->thread;
    Task* before = m->current;
    m->current = k;
    k->run(k->data);
    m->current = before;
    forget_uses(thread, k);
    if (!k->deferred) { drop(thread, k); return; }

    int wake = 0;
    for (Follower *f = k->named ? swap(&k->followers, FINISHED) : 0, *next; f; f = next) {
        next = f->next;
        Task* w = f->task;
        const int is_wait = w->is_wait, own = f >= w->spare && f < w->spare + INLINE_FOLLOWERS;
        if (!own) free(f);
        if (sub(&w->blockers, 1) != 0) continue;
        if (is_wait) wake = 1; else enqueue(m, w);   // the memory of a wait is gone by now
    }
    if (k->group && sub(&k->group->count, 1) == 0) wake = 1;
    Task* parent = k->parent;
    const long links = sub(&parent->links, 1);
    if (links == 0) old_task(thread, parent); else if (CHILDREN(links) == 0) wake = 1;
    drop(thread, k);
    if (wake && __atomic_load_n(&t->waiting, __ATOMIC_SEQ_CST)) ring(&t->bell, EVERYONE);
    put(&m->done, m->done + 1);
}

static void attend(Member* m, const Until* u) {
    Team* t = m->team;
    long left = patience();
    while (!over(m, u)) {
        const int tasks = peek(&t->has_tasks);
        Task* k = tasks ? find(m, u, 0) : 0;
        if (!k && left > 0) {
            left -= tasks ? 1 + t->n / 4 : 1;
            pause_cpu();
            if (tasks && u->what == BARRIER) try_open(t, u->phase);
            continue;
        }
        if (!k) {
            if (u->what != BARRIER) add(&t->waiting, 1);
            add(&t->bell.asleep, 1);
            const int ticks = __atomic_load_n(&t->bell.ticks, __ATOMIC_SEQ_CST);
            __atomic_thread_fence(__ATOMIC_SEQ_CST);   // of two that have finished the last tasks, one has to see it
            if (u->what == BARRIER) try_open(t, u->phase);
            if (!over(m, u) && !(k = find(m, u, 1))) call(SYS_FUTEX, (long)&t->bell.ticks, FUTEX_WAIT_PRIVATE, ticks);
            sub(&t->bell.asleep, 1);
            if (u->what != BARRIER) sub(&t->waiting, 1);
        }
        if (k) { run_task(m, k); left = patience(); }
    }
}

static void barrier(Member* m) {
    Team* t = m->team;
    if (t->n == 1) return;
    const Until u = { BARRIER, t->phase, 0 };
    if (add(&t->arrived, 1) == t->n) try_open(t, u.phase);
    attend(m, &u);
    forget_uses(m->thread, m->current);
}

// ---- depend: tasks that name the same address

static void wait_for(Task* k, Task* other) {
    if (!other || other == k) return;
    Follower *f = 0, *top = get(&other->followers);
    if (top == FINISHED) return;
    for (int i = 0; i < INLINE_FOLLOWERS && !f; i++) if (!k->spare[i].task) f = &k->spare[i];
    if (!f && !(f = malloc(sizeof *f))) fail("out of memory");
    f->task = k;
    add(&k->blockers, 1);
    do {
        if (top == FINISHED) {
            sub(&k->blockers, 1);
            f->task = 0;
            if (f < k->spare || f >= k->spare + INLINE_FOLLOWERS) free(f);
            return;
        }
        f->next = top;
    } while (!cas(&other->followers, &top, f));
}

static int finished(Task* k) { return !k || get(&k->followers) == FINISHED; }

static void remove_finished(Thread* thread, Use* u) {
    int n = 0;
    for (int i = 0; i < u->n; i++) if (finished(u->readers[i])) drop(thread, u->readers[i]); else u->readers[n++] = u->readers[i];
    u->n = n;
}

static Use* use_of(Thread* thread, Uses* s, void* address) {
    if (s->used * 2 >= s->cap) {   // without those that nobody needs to wait for
        Uses old = *s;
        u32 alive = 0;
        for (u32 i = 0; i < old.cap; i++) {
            Use* u = &old.use[i];
            if (!u->address) continue;
            remove_finished(thread, u);
            if (u->n || !finished(u->writer)) { alive++; continue; }
            if (u->writer) drop(thread, u->writer);
            free(u->readers);
            u->address = 0;
        }
        s->used = 0;
        for (s->cap = 16; s->cap < alive * 4; s->cap *= 2) {}
        if (!(s->use = calloc(s->cap, sizeof *s->use))) fail("out of memory");
        for (u32 i = 0; i < old.cap; i++) if (old.use[i].address) *use_of(thread, s, old.use[i].address) = old.use[i];
        free(old.use);
    }
    u32 i = ((u64)address * 0x9e3779b97f4a7c15ul) >> 40;
    for (;; i++) {
        Use* u = &s->use[i & (s->cap - 1)];
        if (u->address == address) return u;
        if (u->address) continue;
        u->address = address;
        s->used++;
        return u;
    }
}

// list: the number of addresses, how many of them are for writing, these, the others. `k` waits for the tasks before it.
static void depend(Member* m, Task* k, void** list) {
    Thread* thread = m->thread;
    Task* parent = m->current;
    const u64 n = (u64)list[0], writes = (u64)list[1];
    for (int i = 0; i < INLINE_FOLLOWERS; i++) k->spare[i].task = 0;
    if (!parent->uses) {
        if (k->is_wait) return;
        if (!(parent->uses = calloc(1, sizeof *parent->uses))) fail("out of memory");
    }
    if (k->is_wait && !parent->uses->used) return;
    for (u64 i = 0; i < n; i++) {
        Use* u = use_of(thread, parent->uses, list[2 + i]);
        if (u->writer == k || (u->n && u->readers[u->n - 1] == k)) continue;   // named twice
        if (i < writes) for (int r = 0; r < u->n; r++) wait_for(k, u->readers[r]);
        if (i >= writes || !u->n) wait_for(k, u->writer);
        if (k->is_wait) continue;
        add(&k->links, REFERENCE);
        if (i < writes) {
            for (int r = 0; r < u->n; r++) drop(thread, u->readers[r]);
            u->n = 0;
            if (u->writer) drop(thread, u->writer);
            u->writer = k;
        } else {
            if (u->n == u->cap) remove_finished(thread, u);
            if (u->n * 2 >= u->cap) {
                u->cap = u->cap ? u->cap * 2 : 4;
                if (!(u->readers = realloc(u->readers, u->cap * sizeof *u->readers))) fail("out of memory");
            }
            u->readers[u->n++] = k;
        }
    }
}

static void wait_for_others(Member* m, void** list) {
    if (m->team->n == 1 || !m->current->uses) return;
    Task* k = new_task(m->thread);
    begin_task(k, m->current);
    k->is_wait = 1;
    depend(m, k, list);
    if (sub(&k->blockers, 1) != 0) { const Until u = { OTHERS, 0, k }; attend(m, &u); }
    drop(m->thread, k);
}

enum { FINAL = 2, DEPEND = 8, PRIORITY = 16 };

SUPPORT void GOMP_task(void (*run)(void*), void* data, void (*copy)(void*, void*), long bytes, long align, _Bool later, u32 flags, void** list, int priority, void* detach) {
    Member* m = me();
    Team* t = m->team;
    Task* parent = m->current;
    (void)copy; (void)detach;   // gpucc has no use for them
    if (!(flags & DEPEND)) list = 0;
    if (t->n == 1 || (flags & FINAL) || parent->final) later = 0;
    if (!list && peek(&m->queued) > 64 * t->n) later = 0;   // enough for the others to do
    if (list && !later) wait_for_others(m, list);
    Task* k = new_task(m->thread);
    begin_task(k, parent);
    k->run = run;
    k->data = data;
    if (flags & FINAL) k->final = 1;
    if (!later) { run_task(m, k); return; }

    if (bytes <= INLINE_BYTES && align <= 16) k->data = k->bytes;
    else { k->data = memory(bytes, align < 16 ? 16 : align); k->big = 1; }
    memcpy(k->data, data, bytes);
    k->deferred = 1;
    if (flags & PRIORITY) k->priority = priority < 0 ? 0 : priority > max_priority ? max_priority : priority;
    add(&parent->links, 1);
    if (k->group) add(&k->group->count, 1);
    put(&m->made, m->made + 1);
    if (list) {
        k->named = 1;
        depend(m, k, list);
        if (sub(&k->blockers, 1) != 0) return;   // the last task that it waits for puts it into a queue
    }
    enqueue(m, k);
}

SUPPORT void GOMP_taskwait(void) {
    Member* m = me();
    const Until u = { TASKS, 0, 0 };
    if (CHILDREN(get(&m->current->links))) attend(m, &u);
    forget_uses(m->thread, m->current);
}

SUPPORT void GOMP_taskwait_depend(void** list) { wait_for_others(me(), list); }

SUPPORT void GOMP_taskyield(void) {
    Member* m = me();
    const Until u = { TASKS, 0, 0 };
    Task* k = peek(&m->team->has_tasks) ? find(m, &u, 0) : 0;
    if (k) run_task(m, k);
}

SUPPORT void GOMP_taskgroup_start(void) {
    Member* m = me();
    Group* g = m->thread->groups;
    if (g) m->thread->groups = g->outer; else if (!(g = malloc(sizeof *g))) fail("out of memory");
    g->count = 0;
    g->outer = m->current->group;
    m->current->group = g;
}

SUPPORT void GOMP_taskgroup_end(void) {
    Member* m = me();
    Group* g = m->current->group;
    const Until u = { GROUP, 0, 0 };
    attend(m, &u);
    m->current->group = g->outer;
    g->outer = m->thread->groups;
    m->thread->groups = g;
}

SUPPORT void GOMP_barrier(void) { barrier(me()); }

// ---------------------------------------------------------------- loops, sections, single

static Share* new_share(Team* t) {
    lock(&t->share_lock);
    Share* s = t->shares;
    if (s) t->shares = s->next;
    unlock(&t->share_lock);
    if (s) return s;
    s = memory(sizeof *s, 64);
    memset(s, 0, sizeof *s);
    return s;
}

static void old_share(Team* t, Share* s) {
    lock(&t->share_lock);
    s->next = t->shares;
    t->shares = s;
    unlock(&t->share_lock);
}

// Goes on to the next construct of the region, and says whether this thread is the first one there. That one describes the
// construct to the others.
static int next_share(Member* m, int kind, long start, long step, u64 count, u64 chunk) {
    Team* t = m->team;
    Share *from = m->share, *s = from;   // one thread needs only one
    int first = 1;
    if (t->n > 1) {
        s = get(&from->next);
        first = !s && !peek(&from->claimed) && !swap(&from->claimed, 1);
        if (first) s = new_share(t);
    }
    if (first) {
        s->next = 0;
        s->left = s->claimed = 0;
        s->kind = kind;
        s->start = start;
        s->step = step;
        s->count = count;
        s->chunk = chunk;
        s->at = s->turn = 0;
        if (t->n == 1) return 1;
        __atomic_store_n(&from->next, s, __ATOMIC_SEQ_CST);
        ring(&from->bell, EVERYONE);
    } else if (!s) {
        WAIT_UNTIL(&from->bell, (s = get(&from->next)));
    }
    m->share = s;
    if (add(&from->left, 1) == t->n) old_share(t, from);
    return first;
}

static _Bool next_chunk(Member* m, long* start, long* end) {
    Share* s = m->share;
    const u64 n = m->team->n, count = s->count, chunk = s->chunk;
    u64 a = 0, b = 0;
    if (s->kind == DYNAMIC && count < 1ul << 62 && chunk < (1ul << 61) / (n + 1)) {   // else the sum could be too large
        a = __atomic_fetch_add(&s->at, chunk, __ATOMIC_RELAXED);
        b = a >= count ? a : count - a > chunk ? a + chunk : count;
    } else if (s->kind == STATIC) {
        if (chunk) {
            if (m->trip <= (count - 1) / chunk && count) {
                a = m->trip * chunk;
                b = count - a > chunk ? a + chunk : count;
                m->trip = m->trip + n < m->trip ? ~0ul : m->trip + n;
            }
        } else if (m->trip != ~0ul) {
            const u64 each = count / n, more = count % n, id = m->id;
            a = each * id + (id < more ? id : more);
            b = a + each + (id < more);
            m->trip = ~0ul;
        }
    } else {
        a = peek(&s->at);
        do {
            if (a >= count) { b = a; break; }
            u64 q = s->kind == GUIDED ? (count - a - 1) / n + 1 : 0;
            if (q < chunk) q = chunk;
            b = count - a > q ? a + q : count;
        } while (!cas(&s->at, &a, b));
    }
    if (a >= b) return 0;
    m->from = a;
    m->to = b;
    *start = s->start + (long)a * s->step;
    *end = s->start + (long)b * s->step;
    return 1;
}

static _Bool start_loop(int kind, long start, long end, long step, long chunk, long* from, long* to) {
    Member* m = me();
    const u64 count = step > 0 ? start < end ? ((u64)end - start + step - 1) / step : 0 : start > end ? ((u64)start - end - step - 1) / -(u64)step : 0;
    if (kind == AUTO) { kind = STATIC; chunk = 0; }
    if (kind != STATIC && chunk < 1) chunk = 1;
    next_share(m, kind, start, step, count, chunk < 0 ? 0 : chunk);
    m->trip = m->share->kind == STATIC && m->share->chunk ? m->id : 0;
    return next_chunk(m, from, to);
}

static _Bool next_part(long* from, long* to) { return next_chunk(me(), from, to); }

SUPPORT void GOMP_ordered_start(void) {
    Member* m = me();
    if (m->team->n == 1) return;
    Share* s = m->share;
    WAIT_UNTIL(&s->bell, get(&s->turn) == m->from);
}
SUPPORT void GOMP_ordered_end(void) {}

// Chunks end in order, whether or not they had something to do in order.
static _Bool next_ordered(long* from, long* to) {
    Member* m = me();
    if (m->team->n > 1) {
        GOMP_ordered_start();
        Share* s = m->share;
        __atomic_store_n(&s->turn, m->to, __ATOMIC_SEQ_CST);
        ring(&s->bell, EVERYONE);
    }
    return next_chunk(m, from, to);
}

#define RUNTIME_KIND (me()->current->set.schedule & 7)
#define RUNTIME_CHUNK (me()->current->set.chunk)

SUPPORT _Bool GOMP_loop_dynamic_start(long a, long b, long step, long chunk, long* from, long* to) { return start_loop(DYNAMIC, a, b, step, chunk, from, to); }
SUPPORT _Bool GOMP_loop_guided_start(long a, long b, long step, long chunk, long* from, long* to) { return start_loop(GUIDED, a, b, step, chunk, from, to); }
SUPPORT _Bool GOMP_loop_runtime_start(long a, long b, long step, long* from, long* to) { return start_loop(RUNTIME_KIND, a, b, step, RUNTIME_CHUNK, from, to); }
SUPPORT _Bool GOMP_loop_dynamic_next(long* from, long* to) { return next_part(from, to); }
SUPPORT _Bool GOMP_loop_guided_next(long* from, long* to) { return next_part(from, to); }
SUPPORT _Bool GOMP_loop_runtime_next(long* from, long* to) { return next_part(from, to); }
SUPPORT _Bool GOMP_loop_ordered_static_start(long a, long b, long step, long chunk, long* from, long* to) { return start_loop(STATIC, a, b, step, chunk, from, to); }
SUPPORT _Bool GOMP_loop_ordered_dynamic_start(long a, long b, long step, long chunk, long* from, long* to) { return start_loop(DYNAMIC, a, b, step, chunk, from, to); }
SUPPORT _Bool GOMP_loop_ordered_guided_start(long a, long b, long step, long chunk, long* from, long* to) { return start_loop(GUIDED, a, b, step, chunk, from, to); }
SUPPORT _Bool GOMP_loop_ordered_runtime_start(long a, long b, long step, long* from, long* to) { return start_loop(RUNTIME_KIND, a, b, step, RUNTIME_CHUNK, from, to); }
SUPPORT _Bool GOMP_loop_ordered_static_next(long* from, long* to) { return next_ordered(from, to); }
SUPPORT _Bool GOMP_loop_ordered_dynamic_next(long* from, long* to) { return next_ordered(from, to); }
SUPPORT _Bool GOMP_loop_ordered_guided_next(long* from, long* to) { return next_ordered(from, to); }
SUPPORT _Bool GOMP_loop_ordered_runtime_next(long* from, long* to) { return next_ordered(from, to); }
SUPPORT void GOMP_loop_end_nowait(void) {}

SUPPORT _Bool GOMP_single_start(void) {
    Member* m = me();
    return next_share(m, 0, 0, 0, 0, 0);
}

// For copyprivate. One thread gets null. The others wait until it has called GOMP_single_copy_end, and get what it says.
SUPPORT void* GOMP_single_copy_start(void) {
    if (GOMP_single_start()) return 0;
    Member* m = me();
    barrier(m);
    return m->team->copies;
}
SUPPORT void GOMP_single_copy_end(void* copies) {
    Member* m = me();
    m->team->copies = copies;
    barrier(m);
}

// ---------------------------------------------------------------- locks

static __attribute__((aligned(64))) int critical_lock;
static __attribute__((aligned(64))) int atomic_lock;
SUPPORT void GOMP_critical_start(void) { lock(&critical_lock); }
SUPPORT void GOMP_critical_end(void) { unlock(&critical_lock); }
SUPPORT void GOMP_critical_name_start(void** name) { lock((int*)name); }
SUPPORT void GOMP_critical_name_end(void** name) { unlock((int*)name); }
SUPPORT void GOMP_atomic_start(void) { lock(&atomic_lock); }
SUPPORT void GOMP_atomic_end(void) { unlock(&atomic_lock); }

SUPPORT void omp_init_lock(int* l) { *l = 0; }
SUPPORT void omp_init_lock_with_hint(int* l, int hint) { (void)hint; *l = 0; }
SUPPORT void omp_destroy_lock(int* l) { (void)l; }
SUPPORT void omp_set_lock(int* l) { lock(l); }
SUPPORT void omp_unset_lock(int* l) { unlock(l); }
SUPPORT int  omp_test_lock(int* l) { return try_lock(l); }

typedef struct { int lock, count; Task* owner; } NestLock;   // a task owns it
SUPPORT void omp_init_nest_lock(NestLock* l) { memset(l, 0, sizeof *l); }
SUPPORT void omp_init_nest_lock_with_hint(NestLock* l, int hint) { (void)hint; memset(l, 0, sizeof *l); }
SUPPORT void omp_destroy_nest_lock(NestLock* l) { (void)l; }
SUPPORT void omp_set_nest_lock(NestLock* l) {
    Task* k = me()->current;
    if (peek(&l->owner) != k) { lock(&l->lock); __atomic_store_n(&l->owner, k, __ATOMIC_RELAXED); }
    l->count++;
}
SUPPORT void omp_unset_nest_lock(NestLock* l) {
    if (--l->count) return;
    __atomic_store_n(&l->owner, 0, __ATOMIC_RELAXED);
    unlock(&l->lock);
}
SUPPORT int omp_test_nest_lock(NestLock* l) {
    Task* k = me()->current;
    if (peek(&l->owner) != k) {
        if (!try_lock(&l->lock)) return 0;
        __atomic_store_n(&l->owner, k, __ATOMIC_RELAXED);
    }
    return ++l->count;
}

// ---------------------------------------------------------------- questions and settings

#define SET (me()->current->set)

SUPPORT int  omp_get_thread_num(void) { const Member* m = self; return m ? m->id : 0; }
SUPPORT int  omp_get_num_threads(void) { const Member* m = self; return m ? m->team->n : 1; }
SUPPORT int  omp_get_max_threads(void) { return SET.threads; }
SUPPORT void omp_set_num_threads(int n) { SET.threads = n < 1 ? 1 : n > 65536 ? 65536 : n; }
SUPPORT int  omp_get_num_procs(void) { me(); return processors; }
SUPPORT int  omp_in_parallel(void) { return me()->team->active > 0; }
SUPPORT void omp_set_dynamic(int on) { SET.dynamic = on != 0; }
SUPPORT int  omp_get_dynamic(void) { return SET.dynamic; }
SUPPORT int  omp_get_cancellation(void) { return 0; }
SUPPORT int  omp_get_thread_limit(void) { me(); return thread_limit; }
SUPPORT int  omp_get_supported_active_levels(void) { return MAX_LEVELS; }
SUPPORT void omp_set_max_active_levels(int n) { if (n >= 0) SET.max_active = n > MAX_LEVELS ? MAX_LEVELS : n; }
SUPPORT int  omp_get_max_active_levels(void) { return SET.max_active; }
SUPPORT void omp_set_nested(int on) { Settings* s = &SET; if (on) s->max_active = MAX_LEVELS; else if (s->max_active > 1) s->max_active = 1; }
SUPPORT int  omp_get_nested(void) { const Member* m = me(); return m->current->set.max_active > 1 && m->current->set.max_active > m->team->active; }
SUPPORT int  omp_get_level(void) { return me()->team->level; }
SUPPORT int  omp_get_active_level(void) { return me()->team->active; }

static const Member* ancestor(int level) {
    const Member* m = me();
    if (level < 0 || level > m->team->level) return 0;
    while (m->team->level > level) m = m->team->parent;
    return m;
}
SUPPORT int omp_get_ancestor_thread_num(int level) { const Member* m = ancestor(level); return m ? m->id : -1; }
SUPPORT int omp_get_team_size(int level) { const Member* m = ancestor(level); return m ? m->team->n : -1; }
SUPPORT int omp_in_final(void) { return me()->current->final; }

SUPPORT void omp_set_schedule(int kind, int chunk) {
    const int k = kind & 7;
    if (k < STATIC || k > AUTO) return;
    SET.schedule = kind;
    SET.chunk = k == AUTO ? 0 : chunk >= 1 ? chunk : k == STATIC ? 0 : 1;
}
SUPPORT void omp_get_schedule(int* kind, int* chunk) { *kind = SET.schedule; *chunk = SET.chunk; }

SUPPORT int  omp_get_proc_bind(void) { const int level = me()->team->level; return !nbind_list ? ANYWHERE : bind_list[level < nbind_list ? level : nbind_list - 1]; }
SUPPORT int  omp_get_num_places(void) { me(); return nplaces; }
SUPPORT int  omp_get_place_num(void) { return me()->place; }
SUPPORT int  omp_get_place_num_procs(int i) { me(); return i < 0 || i >= nplaces ? 0 : size(&place[i]); }
SUPPORT void omp_get_place_proc_ids(int i, int* ids) {
    me();
    if (i >= 0 && i < nplaces) for (int c = 0; c < MAX_CPUS; c++) if (has(&place[i], c)) *ids++ = c;
}
SUPPORT int  omp_get_partition_num_places(void) { return me()->places; }
SUPPORT void omp_get_partition_place_nums(int* nums) { const Member* m = me(); for (int i = 0; i < m->places; i++) nums[i] = m->first + i; }
SUPPORT int  omp_get_max_task_priority(void) { me(); return max_priority; }

SUPPORT double omp_get_wtime(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }
SUPPORT double omp_get_wtick(void) { struct timespec t; clock_getres(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

// ---- The only device is this computer.
SUPPORT void omp_set_default_device(int d) { SET.device = d < 0 ? 0 : d; }
SUPPORT int  omp_get_default_device(void) { return SET.device; }
SUPPORT int  omp_get_num_devices(void) { return 0; }
SUPPORT int  omp_get_initial_device(void) { return 0; }
SUPPORT int  omp_is_initial_device(void) { return 1; }
SUPPORT int  omp_get_num_teams(void) { return 1; }
SUPPORT int  omp_get_team_num(void) { return 0; }
SUPPORT void* omp_target_alloc(size_t n, int d) { return d == 0 ? malloc(n) : 0; }
SUPPORT void omp_target_free(void* p, int d) { if (d == 0) free(p); }
SUPPORT int  omp_target_is_present(const void* p, int d) { (void)p; return d == 0; }
SUPPORT int  omp_target_memcpy(void* to, const void* from, size_t n, size_t to_at, size_t from_at, int to_device, int from_device) {
    if (to_device != 0 || from_device != 0) return 22;   // EINVAL
    memcpy((char*)to + to_at, (const char*)from + from_at, n);
    return 0;
}
SUPPORT int omp_target_associate_ptr(const void* host, const void* device, size_t n, size_t at, int d) { (void)host; (void)device; (void)n; (void)at; (void)d; return 22; }
SUPPORT int omp_target_disassociate_ptr(const void* p, int d) { (void)p; (void)d; return 22; }
