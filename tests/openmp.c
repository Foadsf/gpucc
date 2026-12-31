// OpenMP. The results do not depend on the number of threads; gcc -fopenmp must agree.
#include <omp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int bad, checks;
#define CHECK(e) do { checks++; if (!(e)) { bad++; printf("FAIL line %d: %s\n", __LINE__, #e); } } while (0)
#define N 1000
#define CHUNK 7
#define PRAGMA(x) _Pragma(#x)

static int counter;
static int tp_a = 5;
static double tp_b[3];
#pragma omp threadprivate(tp_a, tp_b)
int hits[N];

static void clear(void) { memset(hits, 0, sizeof hits); }
static int once(void) { int ok = 1; for (int i = 0; i < N; i++) ok &= hits[i] == 1; clear(); return ok; }

static void regions(void) {
    int n = 0, first = 10, priv = 3, shared = 0, other = 0; double arr[4] = {1, 2, 3, 4}; struct { int a; double b; char c[20]; } st = {1, 2.5, "abc"};
    #pragma omp parallel num_threads(4) firstprivate(first, arr, st) private(priv) shared(shared, other) reduction(+:n)
    {
        priv = omp_get_thread_num(); first += priv; arr[1] += priv; st.a += priv; st.c[0] = 'x';
        n += first == 10 + priv && arr[1] == 2 + priv && arr[3] == 4 && st.a == 1 + priv && st.b == 2.5 && !strcmp(st.c, "xbc");
        #pragma omp barrier
        n += first == 10 + priv && arr[1] == 2 + priv;
        #pragma omp critical
        shared += 1;
        #pragma omp critical (named)
        { other += 1; }
    }
    CHECK(n == 8); CHECK(shared == 4 && other == 4); CHECK(first == 10 && priv == 3 && arr[1] == 2 && st.a == 1 && st.c[0] == 'a');
    int threads = 0;
    #pragma omp parallel if (n == 0) reduction(+:threads)
    threads++;
    CHECK(threads == 1);
    #pragma omp parallel if (parallel: n) num_threads(3) default(none) shared(threads)
    #pragma omp master
    threads = omp_get_num_threads();
    CHECK(threads == 3); CHECK(!omp_in_parallel());
    int both = 0;
    #pragma omp parallel num_threads(2)
    {
        int mine = 1;
        #pragma omp parallel num_threads(2) firstprivate(mine)
        {
            mine++;
            #pragma omp atomic
            both += mine;
        }
        #pragma omp atomic
        both += mine * 100;
    }
    CHECK(both == 200 + 4 || both == 200 + 8);
    if (n) 
        #pragma omp parallel num_threads(2)
        n = 1;
    else n = 77;
    CHECK(n == 1);
}

static void copies(void) {
    int sum = 0; tp_a = 5; tp_b[2] = 0;
    #pragma omp parallel num_threads(4) copyin(tp_a) reduction(+:sum)
    { sum += tp_a; tp_a = omp_get_thread_num(); tp_b[2] = tp_a; }
    CHECK(sum == 20); sum = 0;
    #pragma omp parallel num_threads(4) reduction(+:sum)
    sum += tp_a == omp_get_thread_num() && tp_b[2] == tp_a;
    CHECK(sum == 4); int got = 0;
    #pragma omp parallel num_threads(4) reduction(+:got)
    {
        int v = -1, w[2] = {0, 0};
        #pragma omp single copyprivate(v, w)
        { v = 42; w[1] = 6; }
        got += v + w[1];
        #pragma omp single nowait
        counter++;
    }
    CHECK(got == 4 * 48); CHECK(counter == 1);
}

static void loops(void) {
    int i, j, k; long s = 0;
    #pragma omp parallel for
    for (i = 0; i < N; i++) hits[i]++;
    CHECK(once());
    #pragma omp parallel for schedule(static, CHUNK) num_threads(3)
    for (i = N - 1; i >= 0; --i) hits[i]++;
    CHECK(once());
    #pragma omp parallel for schedule(dynamic)
    for (int i = 1; i <= N; i += 1) { if (i % 3 == 0) { hits[i - 1]++; continue; } hits[i - 1]++; }
    CHECK(once());
    #pragma omp parallel for schedule(guided, CHUNK) num_threads(4)
    for (int i = 0; N > i; i = i + 1) hits[i]++;
    CHECK(once());
    omp_set_schedule(omp_sched_dynamic, 5);
    #pragma omp parallel
    {
        #pragma omp for schedule(runtime) nowait
        for (size_t i = 0; i < N; ++i) {
            #pragma omp atomic
            hits[i]++;
        }
        #pragma omp for schedule(monotonic: dynamic, 3)
        for (int *p = hits; p < hits + N; p++) {
            #pragma omp atomic update
            (*p)++;
        }
    }
    for (i = 0; i < N; i++) s += hits[i]; CHECK(s == 2 * N); clear();
    #pragma omp parallel for
    for (unsigned char *p = (unsigned char *)hits + sizeof hits; p > (unsigned char *)hits; p -= 4) p[-4]++;
    CHECK(once());
    int count = 0, last = -1, step = 3, lo = -20, x = 0;
    #pragma omp parallel for reduction(+:count) lastprivate(last, i) firstprivate(x)
    for (i = lo; i < 100; i += step) { count++; last = i; x++; }
    CHECK(count == 40); CHECK(last == 97); CHECK(i == 100); CHECK(x == 0);
    #pragma omp parallel for lastprivate(last) schedule(dynamic, 2) reduction(+:count)
    for (long q = 10; q > -5; q -= 2) { last = q; count++; }
    CHECK(last == -4 && count == 48);
    #pragma omp parallel for reduction(+:count)
    for (unsigned u = 5; u < 5; u++) count += 1000;
    #pragma omp parallel for reduction(+:count)
    for (int z = 5; z < -3; z++) count += 1000;
    CHECK(count == 48);
    static int grid[6][7][5]; int wrong = 0;
    #pragma omp parallel for collapse(3) schedule(static, 4) private(j, k)
    for (i = 0; i < 6; i++)
        for (j = 6; j >= 0; j--) {
            for (k = 0; k < 5; k += 2) grid[i][j][k] += i * 100 + j * 10 + k + 1;
        }
    for (i = 0; i < 6; i++) for (j = 0; j < 7; j++) for (k = 0; k < 5; k++) wrong += grid[i][j][k] != (k % 2 ? 0 : i * 100 + j * 10 + k + 1);
    CHECK(wrong == 0); count = 0;
    #pragma omp parallel for collapse(2) reduction(+:count) schedule(dynamic, 3)
    for (int a = 0; a < 10; a++) for (int b = 0; b < 0; b++) count++;
    CHECK(count == 0);
    char order[27] = {0}; int at = 0;
    #pragma omp parallel for ordered schedule(dynamic, 1) num_threads(4)
    for (int c = 0; c < 26; c++) {
        int letter = 'a' + c;
        #pragma omp ordered
        order[at++] = letter;
    }
    CHECK(!strcmp(order, "abcdefghijklmnopqrstuvwxyz")); at = 0;
    #pragma omp parallel for ordered num_threads(3)
    for (int c = 0; c < 26; c++) {
        #pragma omp ordered
        { order[at++] = 'z' - c; }
    }
    CHECK(!strcmp(order, "zyxwvutsrqponmlkjihgfedcba"));
    int lin = 5; count = 0;
    #pragma omp parallel for linear(lin:2) reduction(+:count)
    for (int c = 0; c < 50; c++) { count += lin == 5 + 2 * c; lin += 2; }
    CHECK(count == 50); CHECK(lin == 105);
    #pragma omp simd reduction(+:count) private(x) safelen(8)
    for (i = 0; i < 10; i++) { x = i; count += x; }
    CHECK(count == 95); CHECK(x == 0);
    #pragma omp parallel for simd reduction(+:count) aligned(hits:4) \
                                  schedule(simd: static)   // goes on
    for (i = 0; i < 10; i++) count += i; /* and
    ends */
    CHECK(count == 140);
}

static void reductions(void) {
    int a = 1, m = 3, land = 1, lor = 0, x = 5, big = -100, small = 7; unsigned all = 0xFF0F, any = 1; long long wide = 1LL << 40; double d = 0.5, hi = -1e300, lo = 1e300; float f = 1; short sh = 2; unsigned char uc = 250;
    #pragma omp parallel for reduction(+:a, d, wide, f) reduction(*:m) reduction(&&:land) reduction(||:lor) reduction(^:x) reduction(max:big, hi) reduction(min:small, lo) reduction(&:all) reduction(|:any) reduction(-:sh) reduction(+:uc)
    for (int i = 1; i <= 64; i++) {
        a += i; d += i * 0.5; wide += i; f += 1; if (i % 16 == 0) m *= 2; land = land && i != 40; lor = lor || i == 64; x ^= i; if (i * 3 > big) big = i * 3; if (hi < i - 100.5) hi = i - 100.5;
        if (-i < small) small = -i; lo = lo < i ? lo : i; all &= ~(1u << (i % 3)); any |= 1u << (i % 20); sh -= 1; uc += 1;
    }
    CHECK(a == 2081); CHECK(d == 1040.5); CHECK(wide == (1LL << 40) + 2080); CHECK(f == 65); CHECK(m == 48); CHECK(!land); CHECK(lor); CHECK(x == (5 ^ 64)); CHECK(big == 192); CHECK(hi == -36.5);
    CHECK(small == -64); CHECK(lo == 1); CHECK(all == 0xFF08); CHECK(any == 0xFFFFF); CHECK(sh == -62); CHECK(uc == (unsigned char)(250 + 64));
    int hist[8] = {1}, grid[2][3] = {{0}}, *dyn = calloc(20, sizeof(int)); double low[3] = {9, 9, 9};
    #pragma omp parallel for reduction(+:hist, grid, dyn[2:10]) reduction(min:low[:3])
    for (int i = 0; i < 80; i++) { hist[i % 8]++; grid[i % 2][i % 3] += i; dyn[2 + i % 10] += 2; if (low[i % 3] > i) low[i % 3] = i; }
    int ok = hist[0] == 11, sum = 0; for (int i = 1; i < 8; i++) ok &= hist[i] == 10; for (int i = 0; i < 6; i++) sum += grid[i / 3][i % 3]; CHECK(ok); CHECK(sum == 79 * 40); CHECK(grid[1][0] == 3 + 9 + 15 + 21 + 27 + 33 + 39 + 45 + 51 + 57 + 63 + 69 + 75);
    ok = dyn[0] == 0 && dyn[1] == 0 && dyn[12] == 0; for (int i = 2; i < 12; i++) ok &= dyn[i] == 16; CHECK(ok); CHECK(low[0] == 0 && low[1] == 1 && low[2] == 2); free(dyn);
}

static void sharing(void) {
    int parts = 0, last = 0, count = 0;
    #pragma omp parallel sections reduction(+:parts) lastprivate(last)
    {
        { parts += 1; last = 1; }
        #pragma omp section
        parts += 10;
        #pragma omp section
        { parts += 100; last = 3; }
    }
    CHECK(parts == 111); CHECK(last == 3);
    #pragma omp parallel num_threads(4)
    {
        #pragma omp sections nowait
        {
            #pragma omp section
            #pragma omp atomic
            count++;
            #pragma omp section
            { for (int i = 0; i < 5; i++) { if (i == 3) break;
                #pragma omp atomic
                count++; } }
        }
        #pragma omp single
        {
            #pragma omp atomic
            count += 10;
        }
    }
    CHECK(count == 14);
}

static void atomics(void) {
    int x = 0, up = 0, seen = 0, v; double d = 0; long sum = 0; short s = 0; int arr[4] = {0}; unsigned char order[4001] = {0}; float half = 1024;
    #pragma omp parallel for private(v) reduction(+:sum) num_threads(4)
    for (int i = 0; i < 4000; i++) {
        #pragma omp atomic
        x++;
        #pragma omp atomic update
        d += 0.25;
        #pragma omp atomic
        arr[i % 4] = arr[i % 4] + 2;
        #pragma omp atomic
        s = 3 + s;
        #pragma omp atomic capture
        v = up++;
        order[v]++;
        #pragma omp atomic capture seq_cst
        { v = seen; seen = 1; }
        sum += v == 0;
        #pragma omp atomic read
        v = x;
        if (v < 0) sum += 1000;
    }
    CHECK(x == 4000); CHECK(d == 1000); CHECK(arr[0] == 2000 && arr[3] == 2000); CHECK(s == 12000); CHECK(up == 4000); CHECK(sum == 1); int ok = 1; for (int i = 0; i < 4000; i++) ok &= order[i] == 1; CHECK(ok);
    #pragma omp parallel for num_threads(3)
    for (int i = 0; i < 9; i++) {
        #pragma omp atomic
        half = half / 2;
    }
    CHECK(half == 2); x = 10;
    #pragma omp atomic
    x = 100 - x;
    CHECK(x == 90);
    #pragma omp atomic capture
    { x -= 40; v = x; }
    CHECK(v == 50 && x == 50);
    #pragma omp atomic capture
    v = x = x * 3;
    CHECK(v == 150);
    #pragma omp atomic capture
    { v = x; x /= 5; }
    CHECK(v == 150 && x == 30);
    #pragma omp atomic capture
    v = ++x;
    CHECK(v == 31);
    #pragma omp atomic write
    x = v + 1;
    CHECK(x == 32);
    #pragma omp flush (x)
}

static int fib(int n) {
    int x, y;
    if (n < 2) return n;
    #pragma omp task shared(x) if (n > 10)
    x = fib(n - 1);
    #pragma omp task shared(y) final(n < 5) untied
    y = fib(n - 2);
    #pragma omp taskwait
    return x + y;
}
struct node { int v; struct node *next; };
static void walk(struct node *p, int *sum) {
    while (p) {
        #pragma omp task
        {
            int v = p->v; p = 0;   // its own copy of p
            #pragma omp atomic
            *sum += v;
        }
        p = p->next;
    }
}
static void tasks(void) {
    int f = 0, sum = 0; struct node list[50]; for (int i = 0; i < 50; i++) list[i] = (struct node){i, i < 49 ? &list[i + 1] : 0};
    #pragma omp parallel num_threads(4)
    #pragma omp single
    f = fib(20);
    CHECK(f == 6765); CHECK(fib(10) == 55);
    #pragma omp parallel
    {
        #pragma omp single
        walk(list, &sum);
    }
    CHECK(sum == 49 * 25);
    int a = 0, b = 0, c = 0, trace[3] = {0}; char big[300]; memset(big, 7, sizeof big); int chain = 1;
    #pragma omp parallel num_threads(4)
    #pragma omp single
    {
        int local = 5; double dl = 2.5;
        #pragma omp task depend(out: a) shared(a)
        { for (volatile int i = 0; i < 100000; i++) ; a = 1; }
        #pragma omp task depend(in: a) depend(out: b) shared(a, b)
        b = a + 1;
        #pragma omp task depend(in: a, b) shared(a, b, c) firstprivate(local, dl) priority(3)
        { c = a + b + local + (int)(dl * 2); local = 0; }
        local = 100; dl = 100;
        #pragma omp task firstprivate(big) shared(trace)
        { int s = 0; for (int i = 0; i < 300; i++) s += big[i]; trace[0] = s; big[0] = 1; }
        for (int i = 0; i < 10; i++) {
            #pragma omp task depend(inout: chain) shared(chain)
            chain = chain * 2 + i;
        }
        #pragma omp taskgroup
        {
            #pragma omp task shared(trace)
            {
                #pragma omp task shared(trace)
                { for (volatile int i = 0; i < 100000; i++) ; trace[1] = 9; }
            }
        }
        trace[2] = trace[1];
        #pragma omp task depend(out: list[3:4]) if (0)
        ;
        #pragma omp taskwait
    }
    int want = 1; for (int i = 0; i < 10; i++) want = want * 2 + i;
    CHECK(b == 2); CHECK(c == 13); CHECK(trace[0] == 2100); CHECK(big[0] == 7); CHECK(trace[2] == 9); CHECK(chain == want);
    int last = 0, extra = 4, calls = 0;
    #pragma omp parallel
    #pragma omp single
    {
        #pragma omp taskloop grainsize(13) firstprivate(extra) lastprivate(last)
        for (int i = 0; i < N; i++) { hits[i] += extra - 3; last = i; }
        CHECK(last == N - 1);
        #pragma omp taskloop num_tasks(5) collapse(2) shared(calls)
        for (int i = 0; i < 4; i++) for (int j = 0; j < 6; j++) {
            #pragma omp atomic
            calls++;
        }
    }
    CHECK(once()); CHECK(calls == 24);
}

static void others(void) {
    int s = 0, nested = 0; omp_lock_t l; omp_nest_lock_t nl; omp_init_lock(&l); omp_init_nest_lock(&nl);
    PRAGMA(omp parallel for num_threads(4))
    for (int i = 0; i < 100; i++) { omp_set_lock(&l); s++; omp_unset_lock(&l); omp_set_nest_lock(&nl); omp_set_nest_lock(&nl); nested++; omp_unset_nest_lock(&nl); omp_unset_nest_lock(&nl); }
    CHECK(s == 100 && nested == 100); omp_destroy_lock(&l); omp_destroy_nest_lock(&nl);
    double a[100], b[100]; for (int i = 0; i < 100; i++) a[i] = i; double dot = 0;
    #pragma omp target teams distribute parallel for map(to: a) map(from: b) map(tofrom: dot) reduction(+:dot)
    for (int i = 0; i < 100; i++) { b[i] = a[i] * 2; dot += b[i]; }
    CHECK(dot == 9900);
    #pragma omp target data map(tofrom: b)
    {
        #pragma omp target update from(b)
        #pragma omp target map(tofrom: b[0:100])
        b[3] = 1;
    }
    CHECK(b[3] == 1);
    int vla_n = 10 + s % 7; int vla[vla_n]; int total = 0;
    #pragma omp parallel for
    for (int i = 0; i < vla_n; i++) vla[i] = i;
    #pragma omp parallel for reduction(+:total)
    for (int i = 0; i < vla_n; i++) total += vla[i];
    CHECK(total == vla_n * (vla_n - 1) / 2);
    static int kept = 1; int sw = 2;
    switch (sw) { case 2:
        #pragma omp parallel num_threads(2)
        {
            #pragma omp atomic
            kept++;
        }
        break; default: kept = 100; }
    CHECK(kept == 3); CHECK(omp_get_wtime() > 0); CHECK(_OPENMP >= 201511);
}

int main(void) {
    regions(); copies(); loops(); reductions(); sharing(); atomics(); tasks(); others();
    printf("openmp: %d checks, %d failed\n", checks, bad);
    return bad != 0;
}
