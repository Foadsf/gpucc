// Values that random programs showed to be wrong once. Every line is checked against the C99 rules.
#include <stdio.h>
#include <string.h>

static int failed, checks;
#define CHECK(e, want) do { double g_ = (double)(e), w_ = (double)(want); checks++; \
    if (memcmp(&g_, &w_, 8)) { failed++; printf("line %d: %s is %.17g, not %.17g\n", __LINE__, #e, g_, w_); } } while (0)

struct Bits { signed char a; unsigned short b; long c; int f1 : 5; unsigned f2 : 11; long f3 : 40; unsigned f4 : 32; };
struct Mixed { float f; int k; };
struct Wide { double d; long l; unsigned long u; _Bool b; unsigned char c; };

// Constant expressions with floating point, in every kind of initializer
double third = 1.0f / 3, half = 1 / 2.0, cut = (int)1.9, single = (float)0.1, sum = 'a' + 0.5, neg0 = -0.0;
long scaled = (long)(double)126 * 1.25;
int either = 0.5 || 0, larger = 1.5 > 1;
_Bool yes = 0.5;
double big = 18446744073709551615u, minus1u = -1u;
unsigned long wrap[] = {-1u, -0x80000000, 1u - 2, 0.1f * 30};
struct Wide wide[] = {{7 / 2, 2.7, -1u, 0.25, 65.9}, {.u = 1ul << 63, .d = 1ul << 63}};
#define ROW 0.1f, 7 / 2, 1.0f / 3, -1u, (int)(1.5 * 3), 16777217 * 1.0f
double table[] = {ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW};
enum { FOUR = (int)(1.5 * 3), ALL = ~0u == 0xffffffffu, WRAPS = 1u - 2 > 5 };
char size1[sizeof((char)1 + 1)], size2[sizeof(1.0f * 2)], size3[sizeof(4294967296)];

static int calls;
static int call(int x) { calls++; return x; }

__attribute__((noinline)) static double mixed(struct Mixed w) {
    float x = w.f; double y = w.k; int i = 0;
again:
    if ((double)w.k != 98) return -1;
    if (++i < 3) goto again;
    return x + y;
}

static void constants(void) {
    static double s3 = 1.0f / 3; static int sor = 0.5 || 0, after = 7;
    static double st[] = {ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW, ROW};
    CHECK(third, 0.3333333432674407958984375); CHECK(half, 0.5); CHECK(cut, 1); CHECK(single, 0.100000001490116119384765625);
    CHECK(sum, 97.5); CHECK(1 / neg0 < 0, 1); CHECK(scaled, 157); CHECK(either, 1); CHECK(larger, 1); CHECK(yes, 1);
    CHECK(big, 18446744073709551616.0); CHECK(minus1u, 4294967295.0); CHECK(s3, third); CHECK(sor, 1); CHECK(after, 7);
    CHECK(wrap[0], 4294967295.0); CHECK(wrap[1], 2147483648.0); CHECK(wrap[2], 4294967295.0); CHECK(wrap[3], 3);
    CHECK(wide[0].d, 3); CHECK(wide[0].l, 2); CHECK(wide[0].u, 4294967295.0); CHECK(wide[0].b, 1); CHECK(wide[0].c, 65);
    CHECK(wide[1].d, 9223372036854775808.0); CHECK(wide[1].u, 9223372036854775808.0);
    for (int i = 0; i < 16; i++) {
        const double *t = i & 1 ? table + 6 * i : st + 6 * i;
        CHECK(t[0], single); CHECK(t[1], 3); CHECK(t[2], third); CHECK(t[3], 4294967295.0); CHECK(t[4], 4); CHECK(t[5], 16777216);
    }
    CHECK(FOUR, 4); CHECK(ALL, 1); CHECK(WRAPS, 1); CHECK(sizeof size1, 4); CHECK(sizeof size2, 4); CHECK(sizeof size3, 8);
    CHECK(~0u == 0xffffffffu, 1); CHECK((1u << 31) + (1u << 31) == 0, 1); CHECK(sizeof(1 ? 1 : 2L), 8);
    CHECK((1 ? -1 : 0u) > 0, 1); CHECK((0 ? 1.5 : 3) / 2, 1.5);
}

static void bitfields(void) {
    struct Bits s = {-3, 5, 7, -4, 1000, -9, 0xffffffffu};
    CHECK(s.f2 - 1001 < 0, 1);          // an unsigned field that fits into int is an int
    CHECK(-(long)(s.f1 - s.f2), 1004); CHECK(s.f4 + 1 == 0, 1); CHECK((s.f1 = 30) , -2); CHECK((s.f1 -= 1), -3); CHECK(s.f2 >> 1, 500);
    CHECK(s.f2 % -7 == 6, 1); CHECK(s.f1++ < 0u - 1, 1); CHECK(--s.f1, -3);
}

static void known_values(void) {
    signed char zero = 0x100000000; short wrapped = 0x7fffffff; _Bool one = 0x7fffffff; unsigned char byte = -1; int k = 5; unsigned long v = 2167420201u;
    CHECK(zero || 0, 0); if (zero) CHECK(1, 0); CHECK(wrapped, -1); CHECK(one / 1ul, 1); CHECK(byte == 255, 1);
    CHECK(k || call(1), 1); CHECK(v || (5 >> (v & 7)), 1); CHECK(!(k && 3u), 0); CHECK((v && 7) + 1, 2); CHECK(calls, 0);
    int p = call(3); calls = 0;
    CHECK((p < 2) && 7 || 0, 0); CHECK((p < 2) && 7 || p, 1); CHECK(p && 0 || p > 5, 0); CHECK(p == 3 || 0 && call(1), 1); CHECK(calls, 0);
}

static void floats(void) {
    double z = 0; float fz = 0; struct Mixed m = {25, 'b'};
    CHECK(1 / -z < 0, 1); CHECK(1 / -fz < 0, 1); CHECK(-z == 0, 1); CHECK(-(z - 2.5), 2.5); CHECK(mixed(m), 123);
}

int main(void) {
    constants(); bitfields(); known_values(); floats();
    if (failed) { printf("values: %d of %d wrong\n", failed, checks); return 1; }
    printf("values: passed\n");
}   // main without a return statement returns 0
