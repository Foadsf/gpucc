// Labels that are jumped to although the code before them is not reached, or stands in a branch that is never taken
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

static int a(int t) { int r = 0; switch (t) { case 1: r = 10; if (0) { case 2: r = 20; } if (0) { case 3: r += 30; } r++; break; case 4: r = 5; } return r; }
static int b(int t) { int r = 0; switch (t) { case 1: if (1) r = 1; else case 2: r = 2; r += 10; } return r; }
static int c(int t) { int r = 0; switch (t) { case 1: r = 1; while (0) { case 2: r = 2; } r += 10; } return r; }
static int d(int t) { int r = 0; if (t) goto in; if (0) { in: r = 7; } return r; }
static int e(int t) { int r = 0; switch (t) { case 0: do { r++; case 1: r++; case 2: r++; } while (r < 6); } return r; }
static int f(int t) { int r = 0; switch (t) { for (; 0;) { default: r = 3; } r += 4; } return r; }
static int g(int t) { int r = 0; switch (t) { case 1: if (0) case 2: r = 9; r += 1; } return r; }
static int h(int t) { int r = 0; switch (t) { case 1: if (1) { r = 1; } else { int k; case 2: k = 5; r = k; } r *= 2; } return r; }
static int i(int t) { int r = 0; switch (t) { case 1: if (sizeof(int) == 4) { r = 1; if (0) { if (0) { case 7: r = 70; } r += 3; } } r *= 2; } return r; }
static int j(int t) { int r = 0; switch (t) { case 1: r = 1; if (t && 0) { case 2: r += 2; } if (t || 1) r += 100; else { case 3: r += 1000; } } return r; }
static const int want[9][10] = {
    {0, 0, 0, 0, 6, 7, 0, 0, 0, 0}, {11, 11, 11, 7, 8, 7, 1, 2, 2, 101}, {21, 12, 12, 7, 7, 7, 10, 10, 0, 102}, {31, 0, 0, 7, 0, 7, 0, 0, 0, 1000},
    {5, 0, 0, 7, 0, 7}, {0, 0, 0, 7, 0, 7}, {0, 0, 0, 7, 0, 7}, {0, 0, 0, 7, 0, 7, 0, 0, 146}, {0, 0, 0, 7, 0, 7}};

// Declarations that nothing reaches count for the code behind the label.
static int k(int m) { if (m) goto lab; return 1; int c = m; static int st = 5; lab: c = m + 1; if (c < 5) { m = c; goto lab; } return c + st; }
static int l(int m) { switch (m) { return 9; int y; case 1: y = 3; return y; case 2: y = 4; { return y; long z; default: z = 8; return z + 1; } } }
static int m(int m) {
    if (sizeof(int) == 4) return m * 2;
    int q = 3, *p = &q;
    for (p = &q; p; p = 0) if (*p) switch (*p) { case 3: goto common; common: q++; }
    return q;
}
static int n(int n) { goto in; return 0; extern int ext; typedef short T; T v[3]; in: v[1] = n; return v[1] + ext; }
int ext = 40;

int main(void) {
    int (*const all[])(int) = {a, b, c, d, e, f, g, h, i, j};
    for (int t = 0; t < 9; t++) for (int x = 0; x < 10; x++) if (all[x](t) != want[t][x]) { printf("%c(%d) is %d, not %d\n", 'a' + x, t, all[x](t), want[t][x]); failures++; }
    CHECK(k(0) == 1 && k(1) == 10 && l(1) == 3 && l(2) == 4 && l(3) == 9 && m(4) == 8 && n(2) == 42);
    if (failures) { printf("%d failures\n", failures); return 1; }
    puts("ok: labels in code that is not reached");
    return 0;
}
