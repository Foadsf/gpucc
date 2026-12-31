// Static initial values with `c ? a : b`: addresses, strings, numbers with the type of both parts, long chains
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

static int v = 3, w = 4;
static int f1(void) { return 1; }
static int f2(void) { return 2; }
static const char *a = 0 ? "no" : "a", *b = 1 ? "b" : "no", *c = 0 ? "no" : 0 ? "no" : "c", *d = (0 ? "no" : (1 ? "d" : "no"));
static const char *e = 0 ? "no" : 1 ? "xe" + 1 : "no";
static int *p = 0 ? &v : &w, *q = 1 ? 0 : &w, *r = sizeof(int) == 4 ? &v : 0;
static int (*fp)(void) = 0 ? f1 : 0 ? f1 : f2;
static struct { const char *s; int *i; double x; } t[2] = { { 0 ? "no" : "s", 0 ? &v : 0 ? &v : &w, 0 ? 1 : 2.5 }, { 1 ? "t" + 0 : "no", 1 ? &v : &w, 1 ? 1 : 2.5 } };
static void *va = (void *)(0 ? (char *)&v : (char *)&w);
static long s1 = 0 ? 1u : -1, s2 = 1 ? -1 : 1u, s3 = 1 ? -1 : 1ul;
static double s4 = 1 ? 3 : 2.0, s5 = 5 ?: 7;
static int s6 = (int)(1 ? 2.75 : 1), s7 = (0 ? 5 : 6) + 1, s8[2] = { (1 ? 4 : 5) * 2, 0 ? 1 : 0 ? 2 : 3 };

#define N5(x)   0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : x
#define N25(x)  N5(0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : x)
#define TEN(x)  0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : x
#define TEN2(x) 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : x
#define TEN3(x) 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : 0 ? 1 : x
static int    long1 = TEN(TEN2(TEN3(N25(N5(7)))));
static double long2 = TEN(TEN2(TEN3(N25(N5(2.5)))));
enum { LONG3 = TEN(TEN2(TEN3(N25(N5(9))))) };

// Functions that are only used by each other, in a long chain
#define F(n, m)  static inline int f##n(void) { return 1 + f##m(); }
#define F10(n, m) F(n##0, m) F(n##1, n##0) F(n##2, n##1) F(n##3, n##2) F(n##4, n##3) F(n##5, n##4) F(n##6, n##5) F(n##7, n##6) F(n##8, n##7) F(n##9, n##8)
static inline int f_0(void) { return 0; }
F10(a, _0) F10(b, a9) F10(c, b9) F10(d, c9) F10(e, d9) F10(g, e9) F10(h, g9) F10(i, h9) F10(j, i9) F10(k, j9)

int main(void) {
    static const char *la = 0 ? "no" : 0 ? "no" : "la", *lt[2] = { 0 ? "no" : "l0", 0 ? "no" : 0 ? "no" : "l1" };
    static int *lp = 0 ? &v : 0 ? &v : &w;
    static double ld = TEN(TEN2(TEN3(N25(N5(2.5)))));
    CHECK(a && !strcmp(a, "a")); CHECK(b && !strcmp(b, "b")); CHECK(c && !strcmp(c, "c")); CHECK(d && !strcmp(d, "d")); CHECK(e && !strcmp(e, "e"));
    CHECK(p == &w); CHECK(q == 0); CHECK(r == &v); CHECK(fp && fp() == 2); CHECK(va == &w);
    CHECK(t[0].s && !strcmp(t[0].s, "s")); CHECK(t[1].s && !strcmp(t[1].s, "t")); CHECK(t[0].i == &w && t[1].i == &v); CHECK(t[0].x == 2.5 && t[1].x == 1);
    CHECK(s1 == 4294967295 && s2 == 4294967295 && s3 == -1); CHECK(s4 == 3 && s5 == 5); CHECK(s6 == 2 && s7 == 7 && s8[0] == 8 && s8[1] == 3);
    CHECK(la && !strcmp(la, "la")); CHECK(lt[0] && !strcmp(lt[0], "l0")); CHECK(lt[1] && !strcmp(lt[1], "l1")); CHECK(lp == &w);
    CHECK(long1 == 7); CHECK(long2 == 2.5); CHECK(LONG3 == 9); CHECK(ld == 2.5);
    CHECK(fk9() == 100);
    if (failures) printf("%d failed\n", failures); else puts("static_choice: passed");
    return failures != 0;
}
