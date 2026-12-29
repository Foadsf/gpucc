/* Initializers that are long, deep or far away. Exits with 0 if all are right. */
#include <stdio.h>
static int range[10000] = {[0 ... 9999] = 7};
static struct { short a; char b[3]; } pairs[6000] = {[10 ... 5999] = {3, "ab"}};
static int far_away[200000] = {[199999] = 5, [100000] = 6, 8};
struct d1 { struct { struct { struct { struct { struct { struct { struct { struct { struct {
    struct { struct { struct { struct { struct { struct { struct { struct { struct { struct {
    int x[2]; } s; } r; } q; } p; } o; } n; } m; } l; } k; } j; } i; } h; } g; } f; } e; } d; } c; } b; } a; };
static struct d1 deep = {{{{{{{{{{{{{{{{{{{{{41, 42}}}}}}}}}}}}}}}}}}}}};
static double table[3000] = {[0 ... 2999] = 0.5};
int main(void)
{
    static const char *names[5000] = {[4999] = "last", [0 ... 4998] = "other"};
    long s = 0;
    double d = 0;
    for (int i = 0; i < 10000; i++) s += range[i];
    if (s != 70000) return printf("init: range %ld\n", s), 1;
    if (pairs[9].a || pairs[10].a != 3 || pairs[5999].a != 3 || pairs[5999].b[1] != 'b') return puts("init: structs"), 2;
    if (far_away[199999] != 5 || far_away[100000] != 6 || far_away[100001] != 8 || far_away[0]) return puts("init: far"), 3;
    if (deep.a.b.c.d.e.f.g.h.i.j.k.l.m.n.o.p.q.r.s.x[1] != 42) return puts("init: deep"), 4;
    for (int i = 0; i < 3000; i++) d += table[i];
    if (d != 1500) return puts("init: doubles"), 5;
    if (names[4999][0] != 'l' || names[4998][0] != 'o' || names[4500][1] != 't') return puts("init: names"), 6;
    puts("init: passed");
    return 0;
}
