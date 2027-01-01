// Atomic operations: values, types and order in one thread, then lost updates between threads.
// Needs -pthread with an old C library.
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>

static int bad, checks;
#define CHECK(e) do { checks++; if (!(e)) { bad++; printf("FAIL line %d: %s\n", __LINE__, #e); } } while (0)

struct item { int key; _Atomic long uses; atomic_uchar tag; struct item *_Atomic next; };
static atomic_int gi = 5;
static _Atomic(unsigned short) gs = 65530;
static _Atomic double gd = 1.5;
static _Atomic float gf;
static struct item items[3];
static atomic_int table[8];
static int arr[10];
static int calls;
static int one(void) { calls++; return 1; }
static atomic_int *where(void) { calls++; return &gi; }

static void operators(void) {
    CHECK(gi++ == 5); CHECK(gi == 6); CHECK(++gi == 7); CHECK(gi-- == 7); CHECK(--gi == 5);
    CHECK((gi += 10) == 15); CHECK((gi -= 5) == 10); CHECK((gi *= 7) == 70); CHECK((gi /= 3) == 23); CHECK((gi %= 5) == 3);
    CHECK((gi <<= 4) == 48); CHECK((gi >>= 2) == 12); CHECK((gi |= 3) == 15); CHECK((gi &= 6) == 6); CHECK((gi ^= 15) == 9);
    CHECK((gi = 77) == 77); CHECK(gi + 1 == 78); CHECK(-gi == -77); CHECK(gi > 76 && gi < 78);
    gs += 10; CHECK(gs == 4); gs--; CHECK(gs == 3); gs -= 4; CHECK(gs == 65535); CHECK(++gs == 0);
    gd *= 3; CHECK(gd == 4.5); CHECK(gd++ == 4.5); CHECK(gd == 5.5); gd -= 0.25; CHECK(gd == 5.25); CHECK((gd += 1) == 6.25);
    gf = 2; gf /= 8; CHECK(gf == 0.25f); CHECK(gf-- == 0.25f); CHECK(gf == -0.75f);
    calls = 0; *where() += one(); CHECK(calls == 2); CHECK(gi == 78); (*where())++; CHECK(calls == 3); CHECK(gi == 79);
    atomic_bool b = 0; b = 42; CHECK(b == 1); b ^= 1; CHECK(b == 0); CHECK(!b);
    gi = 1; gi += gi; CHECK(gi == 2); gi = gi * 21; CHECK(gi == 42);
    unsigned char narrow = 200; atomic_schar sc = 0; sc = narrow; CHECK(sc == -56); sc += 100; CHECK(sc == 44);
    long wide = 1L << 40; atomic_long al = wide; al |= 1; CHECK(al == (1L << 40) + 1); al = -1; CHECK(al == -1 && al < 0);
    gi += 2.75; CHECK(gi == 44);
}

static void objects(void) {
    struct item *p = &items[1];
    p->uses = 3; p->uses++; items[1].uses += 4; CHECK(p->uses == 8 && items[0].uses == 0 && items[2].uses == 0);
    p->tag = 255; p->tag++; CHECK(p->tag == 0 && p->key == 0);
    p->next = &items[0]; p->next++; CHECK(p->next == &items[1]); p->next += 1; CHECK(p->next == &items[2]); CHECK(p->next->key == 0);
    int i = 2; table[i] = 4; table[i++]++; CHECK(i == 3 && table[2] == 5 && table[3] == 0); atomic_int *t = table; *++t = 9; CHECK(table[1] == 9);
    atomic_int local = 3, *q = &local; local++; *q *= 2; CHECK(local == 8); for (atomic_int k = 0; k < 3; k++) local += k; CHECK(local == 11);
    atomic_int row[3] = {1, 2, 3}; row[1] += 5; CHECK(row[0] == 1 && row[1] == 7 && row[2] == 3);
    int *_Atomic ap = arr; ap++; CHECK(ap == arr + 1); CHECK(ap++ == arr + 1); ap += 3; CHECK(ap - arr == 5); *ap = 6; CHECK(arr[5] == 6);
    CHECK(sizeof(atomic_int) == 4 && sizeof(atomic_long) == 8 && sizeof(struct item) == 32);
    static atomic_int st = 4; st++; CHECK(st == 5);
    _Atomic(int *) other = arr; CHECK(other == arr);
    const _Atomic int c = 6; CHECK(c == 6); volatile atomic_int v = 1; v++; CHECK(v == 2);
}

static void functions(void) {
    atomic_int x; atomic_init(&x, 10);
    CHECK(atomic_load(&x) == 10); atomic_store(&x, 11); CHECK(atomic_exchange(&x, 12) == 11);
    atomic_store_explicit(&x, 13, memory_order_relaxed); atomic_store_explicit(&x, atomic_load_explicit(&x, memory_order_acquire) + 1, memory_order_release); CHECK(x == 14);
    CHECK(atomic_fetch_add(&x, 6) == 14); CHECK(atomic_fetch_sub(&x, 4) == 20); CHECK(atomic_fetch_or(&x, 1) == 16);
    CHECK(atomic_fetch_and(&x, 1) == 17); CHECK(atomic_fetch_xor_explicit(&x, 3, memory_order_relaxed) == 1); CHECK(x == 2);
    int want = 1; CHECK(!atomic_compare_exchange_strong(&x, &want, 9)); CHECK(want == 2); CHECK(atomic_compare_exchange_strong(&x, &want, 9)); CHECK(x == 9 && want == 2);
    long lw = 4; atomic_long lx = 4; CHECK(atomic_compare_exchange_weak_explicit(&lx, &lw, 1L << 33, memory_order_acq_rel, memory_order_relaxed)); CHECK(lx == 1L << 33);
    unsigned char want8 = 1; atomic_uchar c8 = 7; unsigned char guard = 99; CHECK(!atomic_compare_exchange_strong(&c8, &want8, 8)); CHECK(want8 == 7 && guard == 99);
    int *_Atomic p = arr;
#if defined(__GPUCC__) || defined(__clang__)  // gcc counts in bytes here
    CHECK(atomic_fetch_add(&p, 2) == arr); CHECK(p == arr + 2); CHECK(atomic_fetch_sub(&p, 1) == arr + 2);
#endif
    CHECK(p >= arr);
    atomic_flag f = ATOMIC_FLAG_INIT; CHECK(!atomic_flag_test_and_set(&f)); CHECK(atomic_flag_test_and_set(&f)); atomic_flag_clear(&f); CHECK(!atomic_flag_test_and_set_explicit(&f, memory_order_acquire));
    atomic_thread_fence(memory_order_seq_cst); atomic_signal_fence(memory_order_seq_cst);
    // gcc's own functions, for ordinary objects
    int i = 5; short s = -3; unsigned long u = ~0ul; double d = 1.25, e = 0; char ch = 'a';
    CHECK(__atomic_fetch_add(&i, 2, __ATOMIC_SEQ_CST) == 5); CHECK(__atomic_add_fetch(&i, 2, __ATOMIC_RELAXED) == 9); CHECK(__atomic_sub_fetch(&s, 5, __ATOMIC_SEQ_CST) == -8);
    CHECK(__atomic_fetch_sub(&s, 1, __ATOMIC_SEQ_CST) == -8); CHECK(s == -9);
    CHECK(__atomic_nand_fetch(&i, 8, __ATOMIC_SEQ_CST) == ~8); CHECK(__atomic_fetch_nand(&i, 1, __ATOMIC_SEQ_CST) == ~8); CHECK(i == ~(~8 & 1));
    CHECK(__atomic_or_fetch(&u, 1, __ATOMIC_SEQ_CST) == ~0ul); CHECK(__atomic_and_fetch(&u, 0xF0, __ATOMIC_SEQ_CST) == 0xF0); CHECK(__atomic_xor_fetch(&u, 0xFF, __ATOMIC_SEQ_CST) == 0x0F);
    i = 3; CHECK(__sync_add_and_fetch(&i, 4) == 7); CHECK(__sync_fetch_and_sub(&i, 7) == 7); CHECK(__sync_or_and_fetch(&i, 6) == 6);
    CHECK(__sync_bool_compare_and_swap(&i, 6, 7)); CHECK(!__sync_bool_compare_and_swap(&i, 6, 8)); CHECK(__sync_val_compare_and_swap(&i, 7, 9) == 7); CHECK(__sync_val_compare_and_swap(&i, 7, 9) == 9);
    CHECK(__sync_lock_test_and_set(&ch, 'b') == 'a'); __sync_lock_release(&ch); CHECK(ch == 0); __sync_synchronize();
    __atomic_load(&d, &e, __ATOMIC_ACQUIRE); CHECK(e == 1.25); d = 2.5; __atomic_store(&e, &d, __ATOMIC_RELEASE); CHECK(e == 2.5); d = 8; double o; __atomic_exchange(&e, &d, &o, __ATOMIC_SEQ_CST); CHECK(o == 2.5 && e == 8);
    __atomic_store_n(&i, 21, __ATOMIC_RELAXED); CHECK(__atomic_load_n(&i, __ATOMIC_RELAXED) == 21); int w = 21, n = 22; CHECK(__atomic_compare_exchange(&i, &w, &n, 0, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)); CHECK(i == 22);
    _Bool flag = 0; CHECK(!__atomic_test_and_set(&flag, __ATOMIC_SEQ_CST)); CHECK(flag); __atomic_clear(&flag, __ATOMIC_SEQ_CST); CHECK(!flag);
    int *ip = arr; __atomic_fetch_add(&ip, 8, __ATOMIC_SEQ_CST); CHECK(ip == arr + 2);
    __typeof__(atomic_load(&x)) copy = 5; CHECK(sizeof(copy) == 4 && copy == 5);
    CHECK(sizeof(__atomic_load_n(&u, 0)) == 8 && sizeof(atomic_load(&c8)) == 1);
}

enum { THREADS = 4, ROUNDS = 100000 };
static atomic_int up; static _Atomic double sum; static _Atomic unsigned short small; static atomic_long mixed; static int plain, cas; static atomic_flag lock = ATOMIC_FLAG_INIT; static long guarded;
static struct { char pad; atomic_uint n; } in_struct;
static void *work(void *arg) {
    long id = (long)arg;
    for (int i = 0; i < ROUNDS; i++) {
        up++; sum += 0.5; small += 3; mixed += id; mixed--; in_struct.n++;
        __sync_fetch_and_add(&plain, 2);
        int seen = __atomic_load_n(&cas, __ATOMIC_RELAXED); while (!__atomic_compare_exchange_n(&cas, &seen, seen + 1, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) ;
        if (i % 8 == 0) { while (atomic_flag_test_and_set_explicit(&lock, memory_order_acquire)) ; guarded++; atomic_flag_clear_explicit(&lock, memory_order_release); }
    }
    return 0;
}
// What another thread sees of two objects. Processors of x86 keep this order by themselves, those of ARM only if they are told to.
enum { TRIALS = 200000 };
static atomic_int ready, store1[TRIALS], store2[TRIALS]; static _Atomic double level; static int store3[TRIALS], store4[TRIALS];
static int note[TRIALS * 2], wrong_note, seen1[TRIALS], seen2[TRIALS], seen3[TRIALS], seen4[TRIALS], start_line;
static void meet(void) { const int n = __atomic_fetch_add(&start_line, 1, __ATOMIC_SEQ_CST); while (__atomic_load_n(&start_line, __ATOMIC_ACQUIRE) < n / 2 * 2 + 2) ; }
static void *first(void *arg) {
    meet();
    for (int i = 0; i < TRIALS; i++) { note[i * 2] = i + 1; if (i & 1) ready = i + 1; else atomic_store_explicit(&ready, i + 1, memory_order_release); }
    meet();
    for (int i = 0; i < TRIALS; i++) { note[i * 2] = i + 2; atomic_store_explicit(&level, i + 1, memory_order_release); }
    meet();
    for (int i = 0; i < TRIALS; i++) { atomic_store(&store1[i], 1); seen1[i] = store2[i]; }
    meet();
    for (int i = 0; i < TRIALS; i++) { __sync_fetch_and_add(&store3[i], 1); seen3[i] = *(volatile int *)&store4[i]; }
    return 0;
}
static void *second(void *arg) {
    meet();
    for (int n = 0; n < TRIALS; ) { n = ready; if (n > 0 && note[(n - 1) * 2] != n) wrong_note++; }
    meet();
    for (int n = 0; n < TRIALS; ) { n = (int)level; if (n > 0 && note[(n - 1) * 2] != n + 1) wrong_note++; }
    meet();
    for (int i = 0; i < TRIALS; i++) { store2[i] = 1; seen2[i] = atomic_load(&store1[i]); }
    meet();
    for (int i = 0; i < TRIALS; i++) { CHECK(__sync_bool_compare_and_swap(&store4[i], 0, 1)); seen4[i] = *(volatile int *)&store3[i]; }
    return 0;
}
static void order(void) {
    pthread_t a, b; int both = 0, both_sync = 0;
    CHECK(pthread_create(&a, 0, first, 0) == 0); CHECK(pthread_create(&b, 0, second, 0) == 0); pthread_join(a, 0); pthread_join(b, 0);
    for (int i = 0; i < TRIALS; i++) { both += !seen1[i] && !seen2[i]; both_sync += !seen3[i] && !seen4[i]; }
    CHECK(wrong_note == 0); CHECK(both == 0); CHECK(both_sync == 0);
}
static void threads(void) {
    pthread_t t[THREADS];
    for (long i = 0; i < THREADS; i++) CHECK(pthread_create(&t[i], 0, work, (void *)i) == 0);
    for (int i = 0; i < THREADS; i++) pthread_join(t[i], 0);
    CHECK(up == THREADS * ROUNDS); CHECK(sum == THREADS * ROUNDS * 0.5); CHECK(small == (unsigned short)(3u * THREADS * ROUNDS)); CHECK(mixed == (0 + 1 + 2 + 3 - 4L) * ROUNDS);
    CHECK(plain == 2 * THREADS * ROUNDS); CHECK(cas == THREADS * ROUNDS); CHECK(guarded == THREADS * ROUNDS / 8); CHECK(in_struct.n == THREADS * ROUNDS);
}

int main(void) {
    operators(); objects(); functions(); threads(); order();
    printf("atomics: %d checks, %d failed\n", checks, bad);
    return bad != 0;
}
