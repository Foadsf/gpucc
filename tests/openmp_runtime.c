// What the OpenMP runtime library has to do: gpucc's own (include/support/openmp.c) and GNU libgomp must both pass.
#include <omp.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int bad, checks;
#define CHECK(e) do { checks++; if (!(e)) { bad++; printf("FAIL line %d: %s\n", __LINE__, #e); } } while (0)
#define ADD(x, v) __atomic_fetch_add(&(x), v, __ATOMIC_RELAXED)

static void spend(int n) { for (volatile int i = 0; i < n; i++) {} }

static void levels(void) {
    int wrong = 0, inner = 0;
    omp_set_max_active_levels(3);
    CHECK(omp_get_max_active_levels() == 3 && omp_get_level() == 0 && !omp_in_parallel());
    CHECK(omp_get_ancestor_thread_num(0) == 0 && omp_get_team_size(0) == 1 && omp_get_ancestor_thread_num(1) == -1 && omp_get_team_size(-1) == -1);
    #pragma omp parallel num_threads(3) reduction(+:wrong, inner)
    {
        const int me = omp_get_thread_num();
        omp_set_num_threads(me + 1);   // for this thread's next regions only
        wrong += omp_get_level() != 1 || omp_get_num_threads() != 3 || omp_get_max_threads() != me + 1;
        #pragma omp parallel reduction(+:wrong, inner)
        {
            inner++;
            wrong += omp_get_num_threads() != me + 1 || omp_get_level() != 2 || omp_get_active_level() != 1 + (me > 0);
            wrong += omp_get_ancestor_thread_num(1) != me || omp_get_team_size(1) != 3 || omp_get_ancestor_thread_num(2) != omp_get_thread_num();
            #pragma omp parallel num_threads(2) reduction(+:wrong)
            {
                wrong += omp_get_level() != 3 || omp_get_team_size(2) != me + 1 || omp_get_ancestor_thread_num(1) != me;
                #pragma omp parallel num_threads(2) reduction(+:wrong)   // more levels than allowed, if all are active
                wrong += omp_get_num_threads() != (me > 0 ? 1 : 2) || omp_get_level() != 4;
            }
            #pragma omp barrier
        }
        wrong += omp_get_level() != 1 || omp_get_thread_num() != me;
    }
    CHECK(wrong == 0); CHECK(inner == 1 + 2 + 3);
    omp_set_max_active_levels(1);
    #pragma omp parallel num_threads(2) reduction(+:wrong)
    #pragma omp parallel num_threads(2) reduction(+:wrong)
    wrong += omp_get_num_threads() != 1 || !omp_in_parallel();
    CHECK(wrong == 0);
    int ran = 0;
    for (int k = 0; k < 200; k++) {   // teams of changing size, with tasks that others run
        #pragma omp parallel num_threads(1 + k * 7 % 5)
        {
            #pragma omp single nowait
            for (int i = 0; i < 10; i++) {
                #pragma omp task shared(ran)
                { spend(50); ADD(ran, 1); }
            }
            #pragma omp barrier
            if (ran != 10 * (k + 1)) ADD(wrong, 1);
        }
    }
    CHECK(wrong == 0 && ran == 2000);
    omp_sched_t kind; int chunk;
    omp_set_schedule(omp_sched_guided, 5); omp_get_schedule(&kind, &chunk); CHECK(kind == omp_sched_guided && chunk == 5);
    omp_set_schedule(omp_sched_static, 0); omp_get_schedule(&kind, &chunk); CHECK(kind == omp_sched_static && chunk == 0);
}

static int kept;
#pragma omp threadprivate(kept)
static void threads_stay(void) {
    int wrong = 0;
    omp_set_dynamic(0);
    #pragma omp parallel num_threads(4)
    kept = omp_get_thread_num() + 100;
    for (int k = 0; k < 50; k++) {
        #pragma omp parallel num_threads(4) reduction(+:wrong)
        wrong += kept != omp_get_thread_num() + 100;
    }
    CHECK(wrong == 0);
}

// Threads may be many constructs apart.
static void far_apart(void) {
    static int seen[40][64]; int singles = 0, wrong = 0;
    #pragma omp parallel num_threads(4)
    for (int k = 0; k < 40; k++) {
        if (omp_get_thread_num() == 1) spend(20000);
        #pragma omp for schedule(dynamic, 3) nowait
        for (int i = 0; i < 64; i++) ADD(seen[k][i], 1);
        #pragma omp single nowait
        ADD(singles, 1);
    }
    for (int k = 0; k < 40; k++) for (int i = 0; i < 64; i++) wrong += seen[k][i] != 1;
    CHECK(wrong == 0); CHECK(singles == 40);
}

static void schedules(void) {
    static const omp_sched_t KIND[] = { omp_sched_static, omp_sched_dynamic, omp_sched_guided, omp_sched_auto };
    int wrong = 0;
    for (int k = 0; k < 4; k++) for (int chunk = 0; chunk < 9; chunk += 4) for (int n = 0; n < 40; n += 13) for (int t = 1; t < 6; t++) {
        int hits[40] = {0}, last = -1, order = 1;
        omp_set_schedule(KIND[k], chunk);
        #pragma omp parallel for schedule(runtime) num_threads(t)
        for (int i = 0; i < n; i++) ADD(hits[i], 1);
        #pragma omp parallel for schedule(runtime) ordered num_threads(t)
        for (int i = 0; i < n; i++) {
            ADD(hits[i], 1);
            if (i % 3 == 0) continue;   // not every iteration has the block
            #pragma omp ordered
            { order &= last < i; last = i; }
        }
        for (int i = 0; i < n; i++) wrong += hits[i] != 2;
        wrong += !order;
    }
    CHECK(wrong == 0);
    long sum = 0;
    #pragma omp parallel for schedule(dynamic, 1l << 62) reduction(+:sum) num_threads(4)   // where a sum of chunks is too large
    for (long i = 0; i < 5; i++) sum++;
    CHECK(sum == 5);
}

static long fib(int n) {
    long a, b;
    if (n < 2) return n;
    #pragma omp task shared(a)
    a = fib(n - 1);
    #pragma omp task shared(b)
    b = fib(n - 2);
    #pragma omp taskwait
    return a + b;
}

static int tree(int depth) {   // nobody waits for the children but the taskgroup far above
    static int n;
    ADD(n, 1);
    if (depth > 0) for (int i = 0; i < 3; i++) {
        #pragma omp task firstprivate(depth)
        tree(depth - 1);
    }
    return n;
}

static void tasks(void) {
    long f = 0; int after = 0, wrong = 0, chain = 0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    f = fib(18);
    CHECK(f == 2584);
    f = fib(12);   // outside of a parallel region
    CHECK(f == 144);
    #pragma omp parallel num_threads(4)
    #pragma omp single nowait
    {
        #pragma omp taskgroup
        tree(6);
        #pragma omp atomic write
        after = 1;
        wrong += tree(-1) != 1093 + 1;
    }
    CHECK(wrong == 0 && after == 1);
    // A child may outlive its parent; the barrier waits for it.
    #pragma omp parallel num_threads(3)
    {
        #pragma omp task shared(chain)
        {
            #pragma omp task shared(chain)
            { spend(3000); 
              #pragma omp task shared(chain)
              { spend(3000); ADD(chain, 1); } }
        }
        #pragma omp barrier
        if (__atomic_load_n(&chain, __ATOMIC_RELAXED) != 3) ADD(wrong, 1);
    }
    CHECK(wrong == 0);
    // Copies of large and of aligned variables
    struct { char c[300]; int i; } large; _Alignas(64) char aligned[64];
    memset(&large, 7, sizeof large); memset(aligned, 3, sizeof aligned);
    #pragma omp parallel num_threads(4)
    #pragma omp single
    for (int i = 0; i < 200; i++) {
        large.i = i; aligned[5] = (char)i;
        #pragma omp task firstprivate(large, aligned, i) shared(wrong)
        if (large.i != i || large.c[299] != 7 || aligned[5] != (char)i || (unsigned long)aligned % 64) ADD(wrong, 1);
    }
    CHECK(wrong == 0);
    // final, if: the thread that comes to the task runs it at once
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        int now = 0;
        const int me = omp_get_thread_num();
        #pragma omp task shared(now) if(0)
        now += omp_get_thread_num() == me && !omp_in_final();
        #pragma omp task shared(now) final(1)
        {
            now += omp_in_final();
            #pragma omp task shared(now)
            now += omp_in_final();
            now *= 10;
        }
        #pragma omp taskwait
        wrong += now != 30 && now != 21;
    }
    CHECK(wrong == 0);
    int yields = 0;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    for (int i = 0; i < 100; i++) {
        #pragma omp task shared(yields)
        { 
            #pragma omp taskyield
            ADD(yields, 1);
        }
    }
    CHECK(yields == 100);
}

// Tasks with `depend` have to run in an order in which every reader sees the last writer before it.
static void dependences(void) {
    static int cell[300], seen; int wrong = 0;
    for (int round = 0; round < 20; round++) {
        memset(cell, 0, sizeof cell); seen = 0;
        #pragma omp parallel num_threads(4)
        #pragma omp single
        for (int step = 0; step < 6; step++) {
            #pragma omp task depend(inout: cell[0]) shared(wrong)
            {
                if (seen != step * 7) ADD(wrong, 1);   // after all readers
                spend(500); cell[0]++;
            }
            for (int r = 0; r < 7; r++) {
                #pragma omp task depend(in: cell[0]) depend(out: cell[1 + r]) shared(wrong)
                { if (cell[0] != step + 1) ADD(wrong, 1); spend(100 * r); ADD(seen, 1); cell[1 + r] = step + 1; }
            }
            if (step == 3) {
                #pragma omp task if(0) depend(in: cell[1], cell[7]) shared(wrong)
                if (cell[1] != 4 || cell[7] != 4) ADD(wrong, 1);
            }
            if (step == 4) {
                #pragma omp taskwait
                if (seen != 35) ADD(wrong, 1);
            }
        }
    }
    CHECK(wrong == 0);
    // A wavefront: many addresses, several predecessors for each task
    enum { W = 40 };
    static int m[W + 1][W + 1];
    for (int i = 0; i <= W; i++) m[i][0] = m[0][i] = 1;
    #pragma omp parallel num_threads(4)
    #pragma omp master
    for (int i = 1; i <= W; i++) for (int j = 1; j <= W; j++) {
        #pragma omp task depend(in: m[i - 1][j], m[i][j - 1], m[i - 1][j - 1]) depend(out: m[i][j])
        m[i][j] = (m[i - 1][j] + m[i][j - 1] + m[i - 1][j - 1]) % 10007;
    }
    int right[W + 1][W + 1];
    for (int i = 0; i <= W; i++) for (int j = 0; j <= W; j++) right[i][j] = i && j ? (right[i - 1][j] + right[i][j - 1] + right[i - 1][j - 1]) % 10007 : 1;
    CHECK(memcmp(m, right, sizeof m) == 0);
    // In tasks of tasks: only siblings depend on each other.
    int x[8] = {0};
    #pragma omp parallel num_threads(4)
    #pragma omp single
    for (int k = 0; k < 8; k++) {
        #pragma omp task firstprivate(k) shared(x)
        {
            for (int i = 1; i <= 50; i++) {
                #pragma omp task depend(inout: x[k]) firstprivate(i)
                x[k] = x[k] * 3 + i;
            }
            #pragma omp taskwait
            x[k]++;
        }
    }
    unsigned want = 0;
    for (int i = 1; i <= 50; i++) want = want * 3 + i;
    int same = 1;
    for (int k = 0; k < 8; k++) same &= x[k] == (int)(want + 1);
    CHECK(same);
}

static void locks(void) {
    omp_lock_t l; omp_nest_lock_t n; int in = 0, wrong = 0, count = 0, got = 0;
    omp_init_lock(&l); omp_init_nest_lock(&n);
    #pragma omp parallel num_threads(6) shared(l, n)
    for (int i = 0; i < 300; i++) {
        if (i % 3) omp_set_lock(&l); else while (!omp_test_lock(&l)) spend(10);
        if (++in != 1) ADD(wrong, 1);
        spend(20); count++; in--;
        omp_unset_lock(&l);
        omp_set_nest_lock(&n);
        if (omp_test_nest_lock(&n) != 2) ADD(wrong, 1);
        got++;
        omp_unset_nest_lock(&n); omp_unset_nest_lock(&n);
    }
    CHECK(wrong == 0 && count == 1800 && got == 1800);
    omp_destroy_lock(&l); omp_destroy_nest_lock(&n);
}

static void* region(void* p) {
    long s = 0;
    for (int k = 0; k < 20; k++) {
        #pragma omp parallel for num_threads(3) reduction(+:s) schedule(dynamic)
        for (int i = 0; i < 30; i++) s += i;
        #pragma omp parallel num_threads(2)
        #pragma omp single
        s += fib(6);
    }
    *(long*)p = s;
    return 0;
}

// Threads that the program has made itself have teams of their own.
static void other_threads(void) {
    long s[5]; pthread_t t[5]; int right = 0;
    for (int round = 0; round < 4; round++) {
        for (int i = 0; i < 5; i++) pthread_create(&t[i], 0, region, &s[i]);
        for (int i = 0; i < 5; i++) { pthread_join(t[i], 0); right += s[i] == 20 * (435 + 8); }
    }
    CHECK(right == 20);
}

static void copies(void) {
    int wrong = 0;
    #pragma omp parallel num_threads(4) reduction(+:wrong)
    for (int k = 0; k < 100; k++) {
        int v = -1; double d = 0;
        #pragma omp single copyprivate(v, d)
        { v = k; d = k * 0.5; }
        wrong += v != k || d != k * 0.5;
    }
    CHECK(wrong == 0);
}

int main(void) {
    levels(); threads_stay(); far_apart(); schedules(); tasks(); dependences(); locks(); other_threads(); copies();
    void* p = omp_target_alloc(8, omp_get_initial_device());
    CHECK(p && omp_target_memcpy(p, "gpucc\0\0", 8, 0, 0, omp_get_initial_device(), omp_get_initial_device()) == 0 && !strcmp(p, "gpucc"));
    omp_target_free(p, omp_get_initial_device());
    double t = omp_get_wtime(); spend(100000); CHECK(omp_get_wtime() > t && omp_get_wtick() > 0 && omp_get_wtick() < 0.1);
    printf("openmp runtime: %d checks, %d failed\n", checks, bad);
    return bad != 0;
}
