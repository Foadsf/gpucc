#include "abi.h"
#include "shared.h"
#include <stdio.h>
static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)
static int cb(int a, char c) { return a + c; }
static Point turn(Point* p, Point& q) { return Point{p->y, q.x * 10}; }
int main() {
    Point p = Point::make(1, 2), q = Point::make(3, 4);
    CHECK(Point::made == 2 && p.sum() == 3 && (p + q) == Point{4, 6} && p.move(5).move(1, Kind::b).sum() == 16);
    char s[] = "ab"; char* sp = s;
    CHECK(plain(1, 200, "xy", &sp, 5LL, 6ul, true, 1.5f, 2.5, L'\x10', u'\x20', (signed char)-3) == 1 + 200 + 'y' + 'a' + 5 + 6 + 1 + 4 + 16 + 32 - 3);
    int a = 1, arr[4] = {1, 2, 3, 4}; const int three[3] = {7, 8, 9}; int* ap = &a;
    CHECK(pointers(&a, &a, &ap, &a, a, 10L, 20, cb, arr, &three, turn, nullptr) == 2 + 2 + 2 + 1 + 2 + 10 + 20 + 3 + 'a' + 4 + 9 + 12);
    Kind k = Kind::b; Point* pp = &q; Big b{{1, 2, 3, 4, 5}, 1.5};
    CHECK(repeated(q, &q, &q, q, q, Kind::a, &k, &pp, b, &b) == 3 + 4 + 3 + 4 + 3 + 3 + 4 + 4 + 5 + 1);
    Big r = big(b, 9);
    CHECK(r.v[0] == 10 && r.v[4] == 5 && r.d == 3 && b.v[0] == 1);
    Mixed m = mixed({1.5f, 2, 3.5}, {1, 2, 3}, q);
    CHECK(m.f == 5.5f && m.i == 6 && m.d == 5.5);
    Floats f = floats(2, {1, 2, 3});
    CHECK(f.a == 2 && f.b == 2 && f.c == 5);
    {
        Noisy n(3), o(4);
        Noisy t = noisy(n, o, 5);
        CHECK(t.id == 445 && Noisy::alive == 3 && n(2, 'a') == 6 + 'a' && o[3] == 7 && (long)t == 445);
        n = o;
        CHECK(n.id == 4 && noisy(noisy(n, n, 0), Noisy(1), 2).id == 54012);
    }
    CHECK(Noisy::alive == 0);
    CHECK(variadic("idib", 1, 2.5, 3, &b) == 8);
    CHECK(global_number == 12 && in_namespace == 77 && origin.y == 5 && c_name(q) == 12);
    deep::Array<int, 3> x{{1, 2, 3}}; deep::Array<deep::Array<char, 2>, 4> y{}; y.v[3].v[1] = 9;
    CHECK(deep::first(x, &y) == 12 && deep::inner({21}, nullptr) == 42);
    {
        using namespace shared;
        const void* const mine[] = SHARED_FUNCTIONS;
        CHECK(shared_count == sizeof mine / sizeof *mine);
        for (int i = 0; i < shared_count; i++) CHECK(mine[i] == shared_functions[i]);
    }
    {
        Tight t = tight(5), s = t;
        CHECK(sizeof(Tight) == 12 && t.sum() == 10 && t.c == 4);
        CHECK(empties(Nothing(), 1, Nothing(), 2.0, t, half(1), pads(6), Nothing()) == 6341021);
        Closed o; o.a = 7; o.b = 1; o.hide(1);
        copy_base(s, o);
        CHECK(s.c == 4 && s.sum() == 9);
        static_cast<Closed&>(t) = o;
        CHECK(t.c == 4 && t.sum() == 9);
        CHECK(through([](Nothing, int x, Half h) { return x * 100 + (int)(h.f * 10 + h.d); }, 2) == 218);
    }
    printf(failures ? "%d failed\n" : "abi ok\n", failures);
    return failures != 0;
}
