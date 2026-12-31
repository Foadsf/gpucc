// Code that is not reached from above: a switch on a constant, labels in such code, assignments in it.
// `case` values have the type of the switch. A function with many addresses of variables.
#include <stdio.h>

static int take(int* p) { return *p; }
static int switch_a(int x) { int y = 0; switch (1) { case 1: if (x) break; case 2: y = 5; } return y; }
static int switch_b(int x) { int y = 0; switch (1) { case 1: if (x) return 9; case 2: y = 5; } return y; }
static int switch_c(int x) { int y = 0; switch (1) { case 1: { if (x) break; } default: y = 5; } return y; }
static int switch_d(int x) { int y = 0; switch (2) { { case 1: y = 1; break; case 2: y = 2; break; } default: y = 3; } return y; }
static int switch_e(int x) { int y = 0; switch (2) { default: y = 3; break; if (x) { case 2: y += 7; } y++; } return y; }
static int switch_f(int x) { int y = 0; switch (1) { case 1: while (x--) { if (x == 1) break; y++; } case 2: y += 50; break; case 3: y = 1; } return y; }
static int switch_g(int x) { int y = 0; switch (1) { int z; case 1: z = x; y = z + 1; case 2: y += 50; } return y; }
static int switch_h(int x) { for (int i = 0; i < 3; i++) switch (1) { case 1: if (i < x) continue; case 2: return i; } return 77; }
static int switch_i(int x) { switch (3u) { case -1: return 1; case 3: return 2; } return 3; }
static int switch_j(int x) { switch ((unsigned)-1) { case -1: return 1; case 3: return 2; } return 3; }
static int switch_k(int x) { switch ((char)300) { case 300: return 1; case 44: return 2; } return 3; }
static int switch_l(int x) { switch (4) { case 1 ... 3: return 1; case 4 ... 6: x++; } return x; }
static int switch_m(int x) { switch ((unsigned)x - 5) { case -5: return 1; case -4: return 2; case 0xfffffffeu: return 3; } return 4; }
static int switch_n(int x) { switch (-1) { case 0xffffffffu: return 1; default: switch (2) { case 2: if (x) return 5; default: x = 9; } } return x; }
static int label_a(int x) { if (x) goto l; if (5 > 7) { x = 9; l: x += 100; } return x; }
static int label_b(int x) { if (x) goto l; if (5 < 7) x = 1; else { { l: x += 100; } } return x; }
static int label_c(int x) { if (x) goto l; while (0) { l: x += 100; if (x > 300) break; } return x; }
static int label_d(int x) { if (x) goto l; for (; 0;) { x = 7; l: x += 100; } return x; }
static int label_e(int x) { if (x) goto l; return x; { x = 2; l: x += 100; } return x; }
static int label_f(int x) { if (x) goto l; switch (3) { case 2: { l: x += 100; } } return x; }
static int label_g(int x) { if (x) goto l; if (0) if (x) { l: x += 100; } else x = 3; return x; }
static int label_h(int x) { if (x) goto l; if (0) { while (x > 5) { x = 3; l: x += 100; break; } x++; } return x; }
static int dead_a(int q) { int t = 0; _Bool d = 0; int r = 25 > 7 ? q : (t = 5, d = 1, take(&t)); return r * 10 + d; }
static int dead_b(int q) { int t = 0, d = 0; int r = 25 < 7 ? (t = 5, d = 1, take(&t)) : q; return r * 10 + d; }
static int dead_c(int q) { int d = 0; int r = 1 || (d = 1); r += 0 && (d = 2); return r * 10 + d + q; }
static int dead_d(int q) { int d = 0; int r = q > 1 ? 3 : (d = 4); return r * 10 + d; }
#define TEN(m, d) m(d##0) m(d##1) m(d##2) m(d##3) m(d##4) m(d##5) m(d##6) m(d##7) m(d##8) m(d##9)
#define ALL(m) TEN(m, 1) TEN(m, 2) TEN(m, 3) TEN(m, 4) TEN(m, 5) TEN(m, 6) TEN(m, 7) TEN(m, 8) TEN(m, 9) TEN(m, 10) TEN(m, 11) TEN(m, 12) TEN(m, 13) TEN(m, 14) TEN(m, 15) TEN(m, 16) TEN(m, 17) TEN(m, 18) TEN(m, 19) TEN(m, 20)
#define VARIABLE(n) int v##n = q + n;
#define ADD(n) sum += take(&v##n) * n;
static int many(int q) { int sum = 0, i; ALL(VARIABLE) for (i = 0; i < 3; i++) { ALL(ADD) } return sum; }

static const struct { const char* name; int (*f)(int); int right[4]; } tests[] = {
    {"switch_a", switch_a, {5, 0, 0, 0}},
    {"switch_b", switch_b, {5, 9, 9, 9}},
    {"switch_c", switch_c, {5, 0, 0, 0}},
    {"switch_d", switch_d, {2, 2, 2, 2}},
    {"switch_e", switch_e, {8, 8, 8, 8}},
    {"switch_f", switch_f, {50, 51, 50, 51}},
    {"switch_g", switch_g, {51, 52, 53, 54}},
    {"switch_h", switch_h, {0, 1, 2, 77}},
    {"switch_i", switch_i, {2, 2, 2, 2}},
    {"switch_j", switch_j, {1, 1, 1, 1}},
    {"switch_k", switch_k, {2, 2, 2, 2}},
    {"switch_l", switch_l, {1, 2, 3, 4}},
    {"switch_m", switch_m, {1, 2, 4, 3}},
    {"switch_n", switch_n, {1, 1, 1, 1}},
    {"label_a", label_a, {0, 101, 102, 103}},
    {"label_b", label_b, {1, 101, 102, 103}},
    {"label_c", label_c, {0, 101, 102, 103}},
    {"label_d", label_d, {0, 101, 102, 103}},
    {"label_e", label_e, {0, 101, 102, 103}},
    {"label_f", label_f, {0, 101, 102, 103}},
    {"label_g", label_g, {0, 101, 102, 103}},
    {"label_h", label_h, {0, 102, 103, 104}},
    {"dead_a", dead_a, {0, 10, 20, 30}},
    {"dead_b", dead_b, {0, 10, 20, 30}},
    {"dead_c", dead_c, {10, 11, 12, 13}},
    {"dead_d", dead_d, {44, 44, 30, 30}},
    {"many", many, {9194100, 9259800, 9325500, 9391200}},
};
int main(void) {
    int failed = 0;
    for (unsigned i = 0; i < sizeof tests / sizeof *tests; i++)
        for (int q = 0; q < 4; q++) {
            const int got = tests[i].f(q);
            if (got != tests[i].right[q]) { printf("%s(%d) = %d, not %d\n", tests[i].name, q, got, tests[i].right[q]); failed++; }
        }
    if (!failed) puts("code that is not reached: right");
    return failed != 0;
}
