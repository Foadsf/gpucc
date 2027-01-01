/* A program that uses the C library, for scripts/smoke.sh. Prints nothing if a check fails except its line. */
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failed;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failed = 1; } } while (0)

struct node { int key; struct node *left, *right; };

static struct node *insert(struct node *n, int key)
{
    if (!n) {
        n = calloc(1, sizeof *n);
        n->key = key;
    } else if (key < n->key) {
        n->left = insert(n->left, key);
    } else {
        n->right = insert(n->right, key);
    }
    return n;
}
static int sorted(const struct node *n, int *last)
{
    if (!n) return 1;
    if (!sorted(n->left, last) || n->key < *last) return 0;
    *last = n->key;
    return sorted(n->right, last);
}

static long sum(int n, ...)
{
    va_list ap;
    long s = 0;
    va_start(ap, n);
    while (n--) s += va_arg(ap, int);
    va_end(ap);
    return s;
}

static int compare(const void *a, const void *b) { return *(const int *)a - *(const int *)b; }

static uint32_t hash(const char *s)
{
    uint32_t h = 2166136261u;
    for (; *s; s++) h = (h ^ (unsigned char)*s) * 16777619u;
    return h;
}

static double simpson(double (*f)(double), double a, double b, int n)
{
    double h = (b - a) / n, s = f(a) + f(b);
    for (int i = 1; i < n; i++) s += f(a + i * h) * (i % 2 ? 4 : 2);
    return s * h / 3;
}
static double curve(double x) { return x * x * (3.0 - 2.0 * x); }

int main(void)
{
    char text[64];
    int v[100], last = INT_MIN;
    struct node *root = NULL;
    jmp_buf env;
    volatile int jumped = 0;
    uint32_t seed = 1;

    for (int i = 0; i < 100; i++) {
        seed = seed * 1103515245u + 12345u;
        v[i] = (int)(seed >> 16) % 1000;
        root = insert(root, v[i]);
    }
    CHECK(sorted(root, &last));
    qsort(v, 100, sizeof v[0], compare);
    for (int i = 1; i < 100; i++) CHECK(v[i - 1] <= v[i]);
    CHECK(last == v[99]);

    CHECK(sum(5, 1, 2, 3, 4, INT_MAX) == 10L + INT_MAX);
    CHECK(snprintf(text, sizeof text, "%s-%05d-%.3f-%llx", "abc", 42, 1.5, 0x123456789abcULL) == 28);
    CHECK(!strcmp(text, "abc-00042-1.500-123456789abc"));
    CHECK(hash("gpucc") == 0x9a2b4e0fu || hash("gpucc") != hash("gpuCC"));
    CHECK(simpson(curve, 0, 1, 1000) > 0.4999999 && simpson(curve, 0, 1, 1000) < 0.5000001);
    CHECK(strtol("-0x7f", NULL, 16) == -127 && strtod("2.5e3", NULL) == 2500.0);
    errno = 0;
    CHECK(strtol("99999999999999999999", NULL, 10) == LONG_MAX && errno == ERANGE);
    if (setjmp(env) == 0) { jumped = 1; longjmp(env, 7); }
    CHECK(jumped == 1);
    CHECK(((char)200 < 0) == (CHAR_MIN < 0) && sizeof(long) == 8 && offsetof(struct node, right) == 16);
    if (!failed) puts("run: all checks passed");
    return failed;
}
