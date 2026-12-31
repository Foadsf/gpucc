// Local variables with a large alignment
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>

static int failures;
#define CHECK(c) do { if (!(c)) { printf("line %d: %s\n", __LINE__, #c); failures++; } } while (0)
#define ON(p, n) (((uintptr_t)(p) & ((n) - 1)) == 0)

struct wide { _Alignas(32) double v[4]; };
typedef struct { int a, b; } __attribute__((aligned(64))) line;

// Forms of a type's alignment. The attribute of a typedef does not change the size.
typedef struct { char c; int b; } __attribute__((packed)) tight;
typedef struct __attribute__((packed, aligned(2))) { char c; int b; } tight2;
typedef struct { int a, b; } on_name __attribute__((aligned(64)));
typedef int wide_int __attribute__((aligned(32)));
struct with_wide { char c; wide_int i; char d; };
_Static_assert(sizeof(tight) == 5 && sizeof(tight2) == 6 && sizeof(on_name) == 8 && _Alignof(on_name) == 64 && sizeof(wide_int) == 4, "");
_Static_assert(sizeof(struct with_wide) == 64 && _Alignof(line) == 64, "");

// Variables outside of functions
_Alignas(64) char global_a = 1, global_b = 2;
static _Alignas(256) int global_c[3];
__attribute__((aligned(128))) const char global_d[] = "text";
int global_e __attribute__((aligned(512))) = 5;
static int globals(void) {
    static _Alignas(1024) char inside = 7;
    static __attribute__((aligned(64))) const double constant = 0.5;
    CHECK(ON(&global_a, 64) && ON(&global_b, 64) && ON(global_c, 256) && ON(global_d, 128) && ON(&global_e, 512) && ON(&inside, 1024) && ON(&constant, 64));
    return global_a + global_b + global_c[1] + global_e + inside + (constant == 0.5);
}

static double sum(const struct wide *w) { CHECK(ON(w, 32)); return w->v[0] + w->v[1] + w->v[2] + w->v[3]; }

// What _Alignof says about variables, and the forms of the operand of _Alignas
extern _Alignas(32) short global_f;
_Alignas(double) char global_g[3];
_Static_assert(__alignof__(global_a) == 64 && __alignof__(global_f) == 32 && __alignof__(global_g) == 8 && __alignof__(global_c) == 256, "");
static void questions(void) {
    static _Alignas(128) char inside[2];
    _Alignas(64) char a[3]; _Alignas(16) char b; char c[5] __attribute__((aligned)), d; _Alignas(struct wide) char e; double f;
    _Alignas(__alignof__(a)) char like_a[2]; char like_f __attribute__((aligned(_Alignof(f)))), as_large __attribute__((aligned(sizeof(struct wide)))); (void)f;
    _Static_assert(__alignof__(a) == 64 && __alignof__(global_a) == 64 && __alignof__(global_f) == 32 && __alignof__(global_g) == 8 && __alignof__(inside) == 128, "");
    volatile size_t is[] = { __alignof__(a), __alignof__(b), __alignof__ d, __alignof__(e), __alignof__(like_a), __alignof__(like_f), __alignof__(as_large), __alignof__((c)), __alignof__(global_e), __alignof__(a[0]) };
    const size_t want[] = { 64, 16, 1, 32, 64, 8, 32, 16, 512, 1 };
    for (int i = 0; i < 10; i++) if (is[i] != want[i]) { printf("alignment %d: %zu\n", i, is[i]); failures++; }
    CHECK(ON(a, 64) && ON(&b, 16) && ON(&e, 32) && ON(like_a, 64) && ON(&like_f, 8) && ON(&as_large, 32) && ON(inside, 128) && ON(global_g, 8));
}

// The variables of threads and tasks are aligned as those that they are copies of.
static void copies(void) {
    _Alignas(64) char a[70] = "copy"; _Alignas(256) int v = 3; line l = {1, 2}; _Alignas(16) char s[3] = "s"; int sum = 0;
#pragma omp parallel num_threads(3) firstprivate(a, l, s) private(v) reduction(+:sum)
    {
        char odd[3] = "";
        v = odd[0];
        CHECK(ON(a, 64) && ON(&v, 256) && ON(&l, 64) && ON(s, 16) && a[0] == 'c' && l.b == 2);
#pragma omp task firstprivate(a, l, s) if(0)
        CHECK(ON(a, 64) && ON(&l, 64) && ON(s, 16) && a[3] == 'y' && l.b == 2 && s[0] == 's');
#pragma omp task firstprivate(a, l, s)
        {
#pragma omp task firstprivate(a, l)
            CHECK(ON(a, 64) && ON(&l, 64) && ON(s, 16) && a[3] == 'y' && l.a == 1);
        }
        sum++;
    }
    CHECK(sum >= 1 && a[0] == 'c');
}

static int recursive(int n) {
    char shift[3];
    _Alignas(128) int here = n;
    shift[0] = (char)n;
    CHECK(ON(&here, 128));
    int below = n ? recursive(n - 1) : 0;
    CHECK(here == n && shift[0] == (char)n);
    here += below;
    return here;
}

// Jumps behind the declaration
static int jump(int n) {
    int r = 0;
    switch (n) {
        _Alignas(64) int x;
        case 0: x = 5; CHECK(ON(&x, 64)); r += x; break;
        case 1: x = 7; r += x; x++; r += x; break;
        default: goto in;
    }
    return r;
    {
        _Alignas(32) int y = 9;
in:     y = n;
        r += y + ON(&y, 32);
    }
    return r;
}

static int arrays(int n) {
    __attribute__((aligned(4096))) unsigned char page[5000] = {1, 2, 3}, *p = page;
    _Alignas(64) int t[4] = {n, n + 1, n + 2, n + 3}, u[] = {4, 5, 6}, *q = t;
    _Alignas(64) const char text[] = "text";
    CHECK(ON(page, 4096) && ON(t, 64) && ON(u, 64) && ON(text, 64) && page[2] == 3 && page[4999] == 0 && sizeof u == 12 && sizeof text == 5);
    for (int i = 0; i < 4; i++) { t[i] *= 2; q[i]++; }
    p[4999] = 8;
    return t[0] + t[3] + u[2] + page[4999] + text[1];
}

static int structs(void) {
    struct wide w = {{1, 2, 3, 4}}, v = w, *self = &v;
    line l = {1, 2}, two[2] = {{3, 4}, {5, 6}}, m;
    m = two[1]; l.a += m.b;
    CHECK(ON(&w, 32) && ON(&v, 32) && ON(&l, 64) && ON(two, 64) && ON(&two[1], 64) && ON(&m, 64) && sizeof(line) == 64);
    w.v[1] = 10;
    return (int)(sum(&w) + sum(self)) + l.a + l.b;
}

static int own_address(void) {
    struct node { _Alignas(64) struct node *next; int v; } a = {&a, 3};
    CHECK(ON(&a, 64) && a.next == &a && a.next->next->v == 3);
    return a.next->v;
}

static int loop(void) {
    int r = 0;
    for (int i = 0; i < 5; i++) {
        _Alignas(32) float f = (float)i;
        _Alignas(256) long long wide = i;
        float *p = &f;
        *p += 1; wide <<= 1;
        CHECK(ON(p, 32) && ON(&wide, 256));
        r += (int)f + (int)wide;
    }
    return r;
}

int main(void) {
    CHECK(recursive(10) == 55);
    CHECK(jump(0) == 5 && jump(1) == 15 && jump(20) == 21);
    CHECK(arrays(3) == 7 + 13 + 6 + 8 + 'e');
    CHECK(structs() == 18 + 10 + 7 + 2);
    CHECK(own_address() == 3);
    CHECK(loop() == 15 + 20);
    CHECK(globals() == 16);
    questions();
    copies();
#ifdef _OPENMP
    {
        _Alignas(64) int shared = 0, own = 4;
        #pragma omp parallel for reduction(+ : shared) firstprivate(own)
        for (int i = 0; i < 100; i++) shared += own;
        CHECK(shared == 400 && ON(&shared, 64));
        _Alignas(64) int table[8] = {0};
        #pragma omp parallel for shared(table)
        for (int i = 0; i < 8; i++) table[i] = i;
        CHECK(table[7] == 7 && table[1] == 1);
    }
#endif
    if (failures) printf("%d failed\n", failures); else puts("align: passed");
    return failures != 0;
}
