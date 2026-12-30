// Arrays whose length is only known at run time: sizes, access, parameters, pointers, blocks and parallel regions.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stddef.h>
#ifdef _OPENMP
#include <omp.h>
#endif

static int checks, failed;
#define CHECK(value, want) do { \
    long long got_ = (long long)(value), want_ = (long long)(want); checks++; \
    if (got_ != want_) { failed++; printf("line %d: %s is %lld, not %lld\n", __LINE__, #value, got_, want_); } } while (0)

enum { hidden = 2, FOUR = 4 };
int global_n = 3;
struct pair { int a; double b; };
typedef struct pair pair;

static double trace(int n, double m[n][n]) { double s = 0; for (int i = 0; i < n; i++) s += m[i][i]; return s; }
static double corner(int n, double m[][n], int row) { return m[row][n - 1]; }
static double pointer(int n, double (*m)[n], int row) { return (*(m + row))[0] + m[row][1]; }
static int cube(int a, int b, int c, int m[restrict static a][b][c + 1]) { return m[a - 1][b - 1][c] + (int)sizeof m[0]; }
static int shadow(int hidden, int m[][hidden]) { return m[1][0] * 100 + (int)sizeof *m; }
static int by_global(int m[][global_n]) { return m[1][0]; }
static int fixed_inside(int n, int m[n][FOUR]) { return m[n - 1][FOUR - 1]; }
static int variable_inside(int n, int m[FOUR][n]) { return m[FOUR - 1][n - 1]; }
static int reversed(int m[*][*], int n);
static int reversed(int m[3][3], int n) { return m[n][n]; }
int elsewhere(int, int n, int m[n][n]);
int elsewhere(int x, int k, int m[k][k]) { return m[x][k - 1]; }
static void multiply(int n, int m, int p, const double a[n][m], const double b[m][p], double c[n][p]) {
    for (int i = 0; i < n; i++)
        for (int j = 0; j < p; j++) {
            c[i][j] = 0;
            for (int k = 0; k < m; k++) c[i][j] += a[i][k] * b[k][j];
        }
}

static void sizes(int n) {
    int a[n], b[n + 1], c;
    int m[n][2 * n], r[n][FOUR], s[FOUR][n];
    char (*p)[n] = 0;
    char* names[n];
    typedef short row[n];
    row one, many[3];
    unsigned char k = (unsigned char)n;
    long long big[k];
    c = 1;
    CHECK(sizeof a, 4 * n);
    CHECK(sizeof(b) / sizeof(b[0]), n + 1);
    CHECK(sizeof b / sizeof *b, n + 1);
    CHECK(sizeof m, 8 * n * n);
    CHECK(sizeof m[0], 8 * n);
    CHECK(sizeof m[0][0], 4);
    CHECK(sizeof r, 16 * n);
    CHECK(sizeof r[1], 16);
    CHECK(sizeof s, 16 * n);
    CHECK(sizeof *s, 4 * n);
    CHECK(sizeof p, 8);
    CHECK(sizeof *p, n);
    CHECK(sizeof names, 8 * n);
    CHECK(sizeof(row), 2 * n);
    CHECK(sizeof one + sizeof many, 8 * n);
    CHECK(sizeof(int[n]), 4 * n);
    CHECK(sizeof(int[n][n + 1]), 4 * n * (n + 1));
    CHECK(sizeof(int (*)[n]), 8);
    CHECK(sizeof(*(double (*)[n])0), 8 * n);
    CHECK(sizeof(struct pair[n]), 16 * n);
    CHECK(sizeof big, 8 * n);
    CHECK(_Alignof(double[n]), 8);
    int before = n;
    n = 100;  // the sizes stay
    CHECK(sizeof a, 4 * before);
    CHECK(sizeof m[0], 8 * before);
    CHECK(sizeof(row), 2 * before);
    int i = 2;
    CHECK(sizeof(int[i++]), 8);
    CHECK(i, 3);
    CHECK(sizeof(i++), 4);
    CHECK(i, 3);
    CHECK(c, 1);
    CHECK(({ typeof(m) copy; sizeof copy; }), 8 * before * before);
}

static void access(int n) {
    int m[n][n + 1], v[n], *q = v;
    pair z[n][n];
    char* names[n][2];
    float f[n][3][n];
    for (int i = 0; i < n; i++) {
        v[i] = 7 * i;
        for (int j = 0; j <= n; j++) m[i][j] = 100 * i + j;
        for (int j = 0; j < n; j++) { z[i][j].a = i - j; z[i][j].b = i + j / 2.0; f[i][2][j] = f[i][0][j] = (float)(i * j); }
        names[i][1] = "xyz" + i % 3;
    }
    CHECK(m[n - 1][n], 100 * (n - 1) + n);
    CHECK(m[1][0], 100);
    CHECK((n - 1)[m][2], 100 * (n - 1) + 2);
    CHECK(*(*(m + 2) + 1), 201);
    CHECK((*m)[3], 3);
    CHECK(**m, 0);
    CHECK(v[2] + q[1], 21);
    CHECK(z[2][1].a + z[1][2].a, 0);
    CHECK((&z[1][0])->b * 2, 2);
    CHECK(z[n - 1][n - 1].b * 2, 3 * (n - 1));
    CHECK(names[1][1][0], 'y');
    CHECK(f[n - 1][2][n - 1], (n - 1) * (n - 1));
    CHECK(f[1][0][2], 2);
    CHECK((char*)&m[1] - (char*)m, 4 * (n + 1));
    CHECK((char*)(&m + 1) - (char*)&m, 4 * n * (n + 1));
    int (*p)[n + 1] = m, (*e)[n + 1] = m + n;
    CHECK(e - p, n);
    CHECK(&m[2] - &m[0], 2);
    CHECK((*p++)[1], 1);
    CHECK((*p)[1], 101);
    CHECK((*++p)[1], 201);
    CHECK((*--p)[1], 101);
    CHECK((*p--)[0], 100);
    p += 2; CHECK(p[0][3], 203);
    p -= 1; CHECK(p[1][3], 203);
    CHECK((p - 1)[0][2], 2);
    CHECK((1 + p)[0][2], 202);
    CHECK((n > 2 ? p : 0)[0][2], 102);
    int s = 0;
    for (p = m; p < m + n; p++) s += (*p)[0];
    CHECK(s, 100 * (n * (n - 1) / 2));
    for (p = &m[n - 1]; p != m; --p) s -= (*p)[0];
    CHECK(s, 0);
    int (*list[2])[n + 1] = { m, m + 1 };
    CHECK(list[1][0][1], 101);
    CHECK((*list)[1][1], 101);
    struct { int (*unused)[4]; int x; } plain = { 0, 5 };
    CHECK(plain.x, 5);
    memset(m, 0, sizeof m);
    CHECK(m[n - 1][n] + m[0][1], 0);
    m[1][2] = 5; m[1][2] += 3; m[1][2]++; ++m[1][2]; m[1][2] <<= 1;
    CHECK(m[1][2]--, 20);
    CHECK(m[1][2], 19);
    int* flat = &m[0][0];
    CHECK(flat[n + 1 + 2], 19);
    int last = n - 1;
    m[last][last] = 4;
    CHECK(((int (*)[n + 1])flat)[last][last], 4);
    CHECK((*(int (*)[n][n + 1])flat)[last][last], 4);
}

static void parameters(int n) {
    double m[n][n];
    int c[2][3][5], i4[n][FOUR], v4[FOUR][n], sh[2][5] = { { 1, 2, 3, 4, 5 }, { 6, 7, 8, 9, 10 } };
    for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) m[i][j] = 10 * i + j;
    for (int i = 0; i < n; i++) for (int j = 0; j < 4; j++) { i4[i][j] = 10 * i + j; v4[j][i] = 10 * i + j; }
    for (int i = 0; i < 30; i++) c[0][0][i] = i;
    CHECK(trace(n, m), 11 * n * (n - 1) / 2);
    CHECK(corner(n, m, 1), 10 + n - 1);
    CHECK(pointer(n, m, 2), 41);
    CHECK(pointer(n, m + 1, 1), 41);
    CHECK(cube(2, 3, 4, c), 29 + 60);
    CHECK(shadow(5, sh), 620);
    CHECK(shadow(2, (int (*)[2])sh), 308);
    CHECK(by_global((int (*)[3])sh), 4);
    CHECK(fixed_inside(n, i4), 10 * (n - 1) + 3);
    CHECK(variable_inside(n, v4), 10 * (n - 1) + 3);
    CHECK(reversed((int (*)[3])c, 2), 8);
    CHECK(elsewhere(1, 5, sh), 10);
    double (*f)(int, double (*)[n]) = 0;
    CHECK(f == 0, 1);
    double (*a)[n + 1] = malloc(sizeof(double[n][n + 1])), (*b)[2] = malloc((n + 1) * sizeof *b), r[n][2];
    for (int i = 0; i < n; i++) for (int j = 0; j <= n; j++) a[i][j] = i + j;
    for (int j = 0; j <= n; j++) { b[j][0] = 1; b[j][1] = j; }
    multiply(n, n + 1, 2, a, b, r);
    int want = 0;
    for (int j = 0; j <= n; j++) want += (n - 1 + j) * j;
    CHECK(r[n - 1][1], want);
    CHECK(r[0][0], n * (n + 1) / 2);
    free(a); free(b);
}

static int early(int n, int stop) {
    for (int i = 0; ; i++) {
        int a[n];
        a[n - 1] = i;
        if (i == stop) return a[n - 1] + n;
    }
}
static double early_double(int n) { double a[n]; a[0] = n; { double b[n]; b[0] = 0.5; return a[0] + b[0]; } }
static pair early_struct(int n) { pair a[n]; a[1] = (pair){ n, 2.5 }; return a[1]; }
static int recursive(int n) { int a[n][n]; a[n - 1][n - 1] = n; return n == 1 ? 1 : recursive(n - 1) + a[n - 1][n - 1]; }

// Every pass takes and returns memory: without the second, a stack of 8 MB would not be enough.
static void blocks(int n) {
    long s = 0;
    for (int i = 0; i < 20000; i++) {
        double a[1000 + i % n][2];
        a[999][1] = i;
        if (i % 5 == 1) continue;
        { char b[n + i % 7]; b[n - 1] = 1; s += b[n - 1]; }
        if (i == 19990) break;
        s += (long)a[999][1] & 1;
    }
    CHECK(s, 23989);
    int i = 0;
    while (i < 5000) { int a[n * 1000]; a[n * 1000 - 1] = ++i; switch (i & 1) { case 0: { int b[n]; b[0] = 1; s += b[0]; break; } default: ; } }
    do { int a[n * 1000]; a[0] = i--; } while (i);
    CHECK(i, 0);
    CHECK(5 + ({ int a[n]; a[1] = 2; a[1]; }) * 3, 11);
    CHECK(n * ({ int a[n][n]; a[1][1] = 2; a[1][1] + ({ int b[n]; b[0] = 1; b[0]; }); }) + n, 4 * n);
    CHECK(early(n, 6000), 6000 + n);
    CHECK(early_double(n) * 2, 2 * n + 1);
    CHECK(early_struct(n).a + early_struct(n).b * 2, n + 5);
    CHECK(recursive(n), n * (n + 1) / 2);
    int x = n;
    { int n = 2, a[x][n]; a[1][1] = 3; CHECK(sizeof a, 8 * x); CHECK(a[1][1], 3); }
}

static int in_switch(int n, int k) {
    switch (k) {
        case 1: { int a[n][n]; a[1][1] = k; return a[1][1] + (int)sizeof a; }
        case 2: { char b[n]; b[1] = 9; k += b[1]; } break;
        default: k = 0;
    }
    return k;
}
static int next_argument(int n, ...) {
    __builtin_va_list ap;
    __builtin_va_start(ap, n);
    int (*p)[n] = __builtin_va_arg(ap, int (*)[n]);
    __builtin_va_end(ap);
    return p[1][0];
}
static int old_style(n, m) int n; int m[n][n]; { return m[1][1]; }

struct word { char c; int v[3]; };

static void rare(int n) {
    long s = 0;
    int i = 0;
again: { int a[n * 1000]; a[n * 1000 - 1] = i; s += a[n * 1000 - 1]; if (++i < 5000) goto again; }
    CHECK(s, 5000L * 4999 / 2);
    s = 0;
    for (i = 0; i < 5000; i++) {
        int b[n * 500];
        b[0] = 1;
        { int a[n * 500]; a[0] = i; if (i & 1) goto next; { char c[n]; c[0] = 1; if (i & 2) goto out; s += c[0]; } }
    out: s += b[0];
    next: ;
    }
    CHECK(s, 3750);
    CHECK(in_switch(n, 1), 1 + 4 * n * n);
    CHECK(in_switch(n, 2), 11);
    CHECK(in_switch(n, 3), 0);
    int m[n][n];
    for (i = 0; i < n * n; i++) m[0][i] = i;
    CHECK(next_argument(1, m), 1);
    CHECK(next_argument(n, m), n);
    CHECK(old_style(n, m), n + 1);
    CHECK(({ pair a[n]; a[1].a = n; a[1].b = 1; a[1]; }).a + ({ pair a[n]; a[1].b = 4; a[1]; }).b, n + 4);
    _Alignas(64) int wide[n];
    CHECK((unsigned long)wide % 64, 0);
    struct { int x, y; } point[n];
    point[n - 1].y = 3;
    CHECK(point[n - 1].y, 3);
    long double ld[n]; _Bool yes[n]; float f[n][n];
    ld[n - 1] = 1.5L; yes[1] = 5; f[1][2] = 2.5f; f[1][2] *= 2;
    CHECK(ld[n - 1] * 2, 3);
    CHECK(yes[1], 1);
    CHECK(f[1][2], 5);
    int* w[n];
    w[n - 1] = &i;
    *w[n - 1] = 6;
    CHECK(i, 6);
    CHECK((sizeof m) > 5 ? -(int)sizeof m[1] + 20 : 0, 20 - 4 * n);
    // sizeof of a compound literal
    CHECK((sizeof(struct word){ 'a', { 1, 2, 3 } }), 16);
    CHECK((sizeof(int[]){ 1, 2, 3 } / sizeof(int)), 3);
    CHECK((sizeof(int){ 1 }), 4);
    CHECK((sizeof(struct word){ 'a' }.v), 12);
}

#ifdef _OPENMP
static void parallel(int n) {
    double (*a)[n] = malloc(sizeof(double[n][n])), b[n][n], sum = 0;
    int row[n];
    typedef int line[n];
#pragma omp parallel for collapse(2)
    for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) { a[i][j] = i * j; b[j][i] = i - j; }
    for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) if (a[i][j] != i * j || b[j][i] != i - j) sum = 1e9;
#pragma omp parallel for reduction(+ : sum)
    for (int i = 0; i < n; i++) { double mine[n]; for (int j = 0; j < n; j++) mine[j] = a[i][j]; for (int j = 0; j < n; j++) sum += mine[j]; }
    CHECK(sum, (n * (n - 1) / 2) * (n * (n - 1) / 2));
#pragma omp parallel for private(row)
    for (int i = 0; i < n; i++) { for (int j = 0; j < n; j++) row[j] = i; for (int j = 0; j < n; j++) a[i][j] = row[j] + (int)sizeof(row); }
    CHECK(a[n - 1][0] + a[1][n - 1], n + 8 * n);
    int wrong = 0;
#pragma omp parallel reduction(+ : wrong)
    { line mine; mine[n - 1] = 1; if (sizeof mine != 4 * n || sizeof b[0] != 8 * n || sizeof(line) != 4 * n) wrong++;
#pragma omp parallel for reduction(+ : wrong)
      for (int i = 0; i < n; i++) if (b[1][i] != i - 1 || sizeof *a != 8 * n) wrong++; }
    CHECK(wrong, 0);
#pragma omp parallel
#pragma omp single
    for (int i = 0; i < n; i++) {
#pragma omp task
        for (int j = 0; j < n; j++) a[i][j] = i + 2 * j;
    }
    CHECK(a[n - 1][n - 1] + a[2][1], 3 * (n - 1) + 4);
    free(a);
}
#endif

// Large functions are compiled in parts; the array after the parts must not make them disappear.
#define P1(k) if (s % 3 == 1) { int t = s; s = t * 3 + (k); f[1][2] = s & 7; } else s ^= (k) + 5; s += f[2][s & 1] * (k); f[(k) % 9][1] += s % 5;
#define P10(k) P1(k) P1(k + 1) P1(k + 2) P1(k + 3) P1(k + 4) P1(k + 5) P1(k + 6) P1(k + 7) P1(k + 8) P1(k + 9)
#define P100(k) P10(k) P10(k + 10) P10(k + 20) P10(k + 30) P10(k + 40) P10(k + 50) P10(k + 60) P10(k + 70) P10(k + 80) P10(k + 90)
static unsigned split(unsigned s, int f[9][9]) { P100(0) P100(100) P100(200) return s; }
static unsigned split_array(int n, unsigned s, int f[n][n]) {
    P100(0) P100(100) P100(200)
    int m[n][n];
    for (int i = 0; i < n; i++) m[i][n - 1] = f[i][1];
    return m[4][n - 1] == f[4][1] && sizeof m == n * n * sizeof(int) ? s : 0;
}
static void parts(int n) {
    int a[9][9], b[9][9];
    for (int i = 0; i < 81; i++) a[0][i] = b[0][i] = i;
    CHECK(split(5, a) == split_array(n, 5, b), 1);
    CHECK(memcmp(a, b, sizeof a), 0);
}

int main(int argc, char** argv) {
    parts(9);
    (void)argv;
    for (int n = argc + 2; n < 9; n += 2) {
        sizes(n); access(n); parameters(n); blocks(n); rare(n);
#ifdef _OPENMP
        parallel(n);
#endif
    }
    printf("vla: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}
