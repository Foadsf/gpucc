// Initial values without inner braces, with designators, and with values that replace earlier ones; and sizeof in constants.
#include <stdio.h>
#include <string.h>
#include <stddef.h>

static int checks, failed;
#define CHECK(value, want) do { \
    long long got_ = (long long)(value), want_ = (long long)(want); checks++; \
    if (got_ != want_) { failed++; printf("line %d: %s is %lld, not %lld\n", __LINE__, #value, got_, want_); } } while (0)
// Compares arrays of int
#define SAME(array, ...) do { const int want_[] = { __VA_ARGS__ }; checks++; \
    if (sizeof want_ != sizeof(array) || memcmp(want_, array, sizeof want_)) { failed++; printf("line %d: %s is wrong\n", __LINE__, #array); } } while (0)

struct in { int p, q; };
struct out {
    int n; struct in in[2]; int i; const char *s;
    unsigned a : 3, : 2, b : 5;
    union { int u; float f; };
};
struct tail { int n; int more[]; };
int x, y;

// ---- the same lists outside functions, for static variables and for variables on the stack
#define LISTS(kind) \
    kind struct out r1 = { .n = 1, .i = 2, .in[1].q = 9, .in = { [0] = { 5, 6 } } }; \
    kind struct out r2 = { .a = 7, .b = 1, .a = 1, .s = "abc", .s = 0, .in = { { 1, 2 }, { 3, 4 } }, .in[0] = { 8 } }; \
    kind int r3[5] = { 1, 2, 3, [1] = 7, 8, [0] = 0 }; \
    kind int *r4[3] = { &x, &x, [0] = 0, [2] = &y, [2] = &x }; \
    kind struct in r5[2] = { { 1, 2 }, { 3, 4 }, [0] = { 9 } }; \
    kind struct in r6[3] = { [0].p = 1, 2, 3, 4 }; \
    kind int r7[2][2] = { 1, 2, 3, 4 }; \
    kind struct out r8 = { 1, 2, 3, 4, 5, 6, "s", 7, 8, 9 }; \
    kind struct out r9 = { .in[0].q = 2, 3, 4, 5, .b = 6, 7 }; \
    kind char r10[2][8] = { "abcdef", "x", [0] = "yz" }; \
    kind struct in r11[4] = { [0 ... 3] = { 1, 2 }, [1] = { .q = 5 }, 7 }; \
    kind struct out r12 = { .f = 1.5f, .u = 3 }; \
    kind int r13[2][3] = { 1, 2, 3, { 4 } }; \
    kind int r14[][3] = { { 1, 2, 3 }, 4, 5, [3][1] = 6, 7, 8 }; \
    kind struct in r15[] = { 1, 2, 3, 4, 5 }; \
    kind double r16[2][3][3] = { 0, 1, [1][2] = { 2, 3 }, }; \
    kind char r17[] = { "text" }; \
    kind char r18[4] = { { 'a' }, 'b' }; \
    kind wchar_t r19[] = L"wide", r20[6] = { L"ab" }; \
    kind struct { struct in a; union { struct in b; int c[2]; }; char t[3]; } r21 = { 1, 2, 3, 4, "xy" }, r22 = { .b.q = 4, "z" }; \
    kind struct out r23 = { .b = 31, .b = 0, .a = { 5 } }; \
    kind int r24[2][3] = { [0 ... 1][1 ... 2] = 4, [1][0] = 2 };
#define RESULTS \
    CHECK(r1.n * 100 + r1.i * 10 + r1.in[1].q, 120); CHECK(r1.in[0].p * 10 + r1.in[0].q, 56); \
    CHECK(r2.a * 10 + r2.b, 11); CHECK(r2.s == 0, 1); CHECK(r2.in[0].p * 1000 + r2.in[0].q * 100 + r2.in[1].p * 10 + r2.in[1].q, 8034); \
    SAME(r3, 0, 7, 8, 0, 0); \
    CHECK(r4[0] == 0 && r4[1] == &x && r4[2] == &x, 1); \
    SAME(r5, 9, 0, 3, 4); SAME(r6, 1, 2, 3, 4, 0, 0); SAME(r7, 1, 2, 3, 4); \
    CHECK(r8.in[1].q * 100 + r8.i * 10 + r8.a, 567); CHECK(r8.b * 10 + r8.u, 89); CHECK(r8.s[0], 's'); \
    CHECK(r9.in[0].p * 1000 + r9.in[0].q * 100 + r9.in[1].p * 10 + r9.in[1].q, 234); CHECK(r9.i * 100 + r9.b * 10 + r9.u, 567); \
    CHECK(strcmp(r10[0], "yz") | r10[0][3] | strcmp(r10[1], "x"), 0); \
    SAME(r11, 1, 2, 0, 5, 7, 2, 1, 2); CHECK(r12.u, 3); SAME(r13, 1, 2, 3, 4, 0, 0); SAME(r14, 1, 2, 3, 4, 5, 0, 0, 0, 0, 0, 6, 7, 8, 0, 0); \
    SAME(r15, 1, 2, 3, 4, 5, 0); CHECK(r16[0][0][1] * 100 + r16[1][2][0] * 10 + r16[1][2][1], 123); \
    CHECK(sizeof r17 * 10 + (strcmp(r17, "text") == 0), 51); CHECK(r18[0] + r18[1] + r18[2], 'a' + 'b'); \
    CHECK(sizeof r19 / sizeof *r19 * 1000 + r19[3], 5000 + 'e'); CHECK(r20[1] + r20[2] + r20[5], 'b'); \
    CHECK(r21.c[0] * 1000 + r21.b.q * 100 + r21.a.q * 10 + (r21.t[1] == 'y'), 3421); CHECK(r22.c[0] * 10 + r22.c[1], 4); CHECK(r22.t[0], 'z'); \
    CHECK(r23.a * 10 + r23.b, 50); SAME(r24, 0, 4, 4, 2, 4, 4)

LISTS()
static struct tail open_end = { .n = 3, .more = { 1, 2, 3 } };

#define T8(...) __VA_ARGS__, __VA_ARGS__, __VA_ARGS__, __VA_ARGS__, __VA_ARGS__, __VA_ARGS__, __VA_ARGS__, __VA_ARGS__
struct in big1[] = { T8(T8({ 1, 2 })), 3, 4, T8(T8(5, { 6 })) };
int big2[][2] = { T8(T8(1, 2, 3, 4)) };
int *big3[200] = { [0 ... 199] = &x, T8([5] = &y, 0), [5] = 0 };
struct out big4[80] = { [0 ... 79] = { 1, .s = "a", .b = 3 }, [7] = { .in[1].p = 4 }, [6].b = 2, [6].b = 1, [6].s = "c", T8(T8([8].n = 2, 3)) };
struct { int n; int t[100][2]; int *p; int last; } big5 = { 1, { T8(T8(1, 2)) }, &x, 6, .t[3] = { 9 }, .t[5][1] = 8, 7, .p = 0 };
int big6[300] = { T8(T8(1, 2, 3)), [10] = 4, [9] = 5, 6 };

// ---- sizeof without parentheses in constants
int t[9]; struct out one, many[7]; char *names[5]; short grid[3][4]; double (*rows)[6]; int function(void);
int s1 = sizeof t[0], s2 = sizeof t / sizeof t[0], s3 = sizeof *t, s4 = sizeof(t[0]), s5 = sizeof t;
int s6 = sizeof one.in, s7 = sizeof one.in[0].q, s8 = sizeof many / sizeof *many, s9 = sizeof names[1], s10 = sizeof *names[1], s11 = sizeof **names;
int s12 = sizeof grid[0], s13 = sizeof *grid / sizeof **grid, s14 = sizeof(grid)[0], s15 = sizeof &grid, s16 = sizeof rows[0], s17 = sizeof *rows + 1;
int s18 = sizeof(int) * 2, s19 = sizeof "abc", s20 = sizeof "abc"[0], s21 = sizeof(char)+1, s22 = sizeof -grid[0][0], s23 = sizeof function();
int s24 = sizeof(int[]){ 1, 2, 3 }, s25 = sizeof(struct in){ 1, 2 }, s26 = sizeof (&one)->in, s27 = sizeof 1.0f, s28 = sizeof 'a' * 2, s29 = sizeof sizeof t;
char by_size[sizeof t / sizeof t[0]], by_length[__builtin_strlen("four") + 1];
enum { COUNT = sizeof many / sizeof many[0] };

static int calls;
static int call(void) { return ++calls; }
static struct in make(int p) { return (struct in){ p, p + 1 }; }

static void on_stack(int v) {
    LISTS()
    RESULTS;
    struct in a = make(3), b[3] = { a, make(v), 7, 8 }, c[] = { a, a, v, v, { v } };
    SAME(b, 3, 4, v, v + 1, 7, 8);
    SAME(c, 3, 4, 3, 4, v, v, v, 0);
    struct { struct in z; int k; } d = { a, 5 }, e = { .z = make(1), .z.q = 9, 4 }, *f = &d, g = { f->z, f->k }, h = { (struct in){ 6 }, v };
    CHECK(d.z.q * 10 + d.k, 45); CHECK(e.z.q * 10 + e.k, 94); CHECK(g.z.p * 10 + g.k, 35); CHECK(h.z.p * 100 + h.z.q * 10 + h.k, 600 + v);
    int once[6] = { [1 ... 4] = call() };
    CHECK(calls, 1); SAME(once, 0, 1, 1, 1, 1, 0);
    struct in twice[3] = { [0 ... 2] = { call(), call() } };
    CHECK(calls, 3); SAME(twice, 2, 3, 2, 3, 2, 3);
    struct in part[3] = { [0 ... 1].q = call(), 8 };
    CHECK(calls, 4); SAME(part, 0, 4, 0, 4, 8, 0);
    enum { TWO = 2 };
    int by_enum[4] = { [TWO] = v }; static int fixed_enum[4] = { [TWO] = 3, 4 };
    SAME(by_enum, 0, 0, v, 0); SAME(fixed_enum, 0, 0, 3, 4);
    struct { int a[TWO + 1]; } local_length;
    CHECK(sizeof local_length, 12);
    const int *literal = (int[2][2]){ 1, 2, 3, [1] = { 4 } }[0];
    CHECK(literal[1] * 100 + literal[2] * 10 + literal[3], 240);
}
static void in_static(void) { LISTS(static) RESULTS; }

int main(int argc, char **argv) {
    (void)argv;
    RESULTS;
    on_stack(argc + 1);
    in_static();
    CHECK(open_end.more[2], 3);
    CHECK(sizeof big1 / sizeof *big1, 129); CHECK(big1[64].q * 100 + big1[65].p * 10 + big1[128].q, 456);
    CHECK(sizeof big2 / sizeof *big2, 128); CHECK(big2[127][0] * 10 + big2[127][1], 34);
    CHECK(big3[0] == &x && big3[5] == 0 && big3[6] == 0 && big3[7] == &x && big3[199] == &x, 1);
    CHECK(big4[7].n + big4[7].b + (big4[7].s != 0), 0); CHECK(big4[7].in[1].p, 4); CHECK(big4[79].b * 10 + big4[79].n, 31);
    CHECK(big4[6].b * 10 + big4[6].n, 11); CHECK(big4[6].s[0], 'c'); CHECK(big4[8].n * 10 + big4[8].in[0].p, 23); CHECK(big4[8].s[0], 'a');
    CHECK(big5.t[3][0] * 1000 + big5.t[3][1] * 100 + big5.t[5][1] * 10 + big5.t[6][0], 9087); CHECK(big5.last * 10 + (big5.p != 0), 60); CHECK(big5.t[63][1], 2);
    CHECK(big6[8] * 1000 + big6[9] * 100 + big6[10] * 10 + big6[11], 3563); CHECK(big6[191] * 10 + big6[192], 30);
    CHECK(s1, 4); CHECK(s2, 9); CHECK(s3, 4); CHECK(s4, 4); CHECK(s5, 36); CHECK(s6, 16); CHECK(s7, 4); CHECK(s8, 7); CHECK(s9, 8); CHECK(s10, 1); CHECK(s11, 1);
    CHECK(s12, 8); CHECK(s13, 4); CHECK(s14, 8); CHECK(s15, 8); CHECK(s16, 48); CHECK(s17, 49); CHECK(s18, 8); CHECK(s19, 4); CHECK(s20, 1); CHECK(s21, 2);
    CHECK(s22, 4); CHECK(s23, 4); CHECK(s24, 12); CHECK(s25, 8); CHECK(s26, 16); CHECK(s27, 4); CHECK(s28, 8); CHECK(s29, 8);
    CHECK(sizeof by_size, 9); CHECK(sizeof by_length, 5); CHECK(COUNT, 7);
    printf("lists: %d checks, %d failed\n", checks, failed);
    return failed != 0;
}
