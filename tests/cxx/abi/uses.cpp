#include "abi.h"
#include "shared.h"
#include <stdio.h>
static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)
static int cb(int a, char c) { return a + c; }
static Point turn(Point* p, Point& q) { return Point{p->y, q.x * 10}; }
namespace virt {
int Late::late() { return three * 3; }
int Late::two() const { return three * 2; }
Late::Late() : three(5) { }
struct Outer : Square { Outer() : Square(6) { } int area() const override { return Square::area() + 1; } int version() override { return 8; } Big big(Big b, int k) override { b.v[1] = 5000 + k; return b; } };
struct Two : Named, Holder<short> { Two() : Holder<short>(3) { } };
}
namespace thrown {
int between(int what, int (*f)(int)) { Noisy a(2), b[2] = {Noisy(3), Noisy(4)}; int r = f(what); return r + a.id + b[1].id; }
int catcher(int what, int (*f)(int)) {
    try { Noisy n(5); return between(what, f); }
    catch (int i) { return i; }
    catch (double d) { return (int)(d * 100); }
    catch (const Side& s) { return s.side() * 1000 + (int)s.s; }
    catch (Base b) { return b.id() + 40; }
    catch (const Base* b) { return b ? b->id() : -1; }   // nullptr is any pointer
    catch (Plain& p) { return p.c[39]; }
    catch (const char* t) { return t[1]; }
    catch (Kind k) { return (int)k + 60; }
    catch (int (*g)(int)) { return g(20); }
}
int quiet(int what, int (*f)(int)) noexcept { try { return catcher(what, f); } catch (...) { return -1; } }
int run() {
    static const int right[] = {7, 250, 43, 3005, 24, 9, 'e', 64, 120, -1, 116};
    int failures = 0;
    const int alive = Noisy::alive;
    for (int i = 0; i < 11; i++) CHECK(quiet(i, thrower) == right[i]);
    try { try { between(3, thrower); } catch (Base& b) { b.n = 6; throw; } } catch (Both& b) { CHECK(b.id() == 16 && b.side() == 3); }
    CHECK(Noisy::alive == alive);
    return failures;
}
}

int run_virtual() {
    using namespace virt;
    int failures = 0;
    gone = 0;
    CHECK(sizeof(Shape) == 16 && sizeof(Named) == 24 && sizeof(Square) == 48 && sizeof(Deep) == 64 && sizeof(Late) == 40 && sizeof(Lead) == 24 && sizeof(Two) == 48);
    for (int kind = 0; kind < 2; kind++) {
        Shape* s = make_shape(kind, 7);
        CHECK(s->area() == 49 && s->tag == 1);
        Shape* t = s->twin();
        CHECK(t->area() == (kind ? 64 : 289));
        Big b{{1, 2, 3, 4, 5}, 0.5};
        Big c = s->big(b, 3);
        CHECK(c.v[0] == 1 && c.v[1] == 10 && c.d == 0.5 && b.v[1] == 2);
        CHECK(is_square(s) == !kind && (dynamic_cast<Deep*>(s) != nullptr) == (kind == 1) && dynamic_cast<Square*>(s) != nullptr);
        Named* n = dynamic_cast<Named*>(s);
        CHECK(n && n->id == 77 && n->c == 5 && n->name()[0] == (kind ? 'd' : 's') && n == static_cast<Square*>(s));
        Inline* i = dynamic_cast<Inline*>(s);
        CHECK((i != nullptr) == (kind == 1) && cross(s) == i && (!i || (i->one() == 700 && i->x == 7 && dynamic_cast<Shape*>(i) == s)));
        CHECK(static_cast<Square*>(s)->extra(2.0f, 3.5) == 14);
        delete t;
        delete n;
    }
    CHECK(gone == 444);
    CHECK(make_named(1)->version() == 8 && make_named(2)->version() == 8 && make_named(0)->version() == 1 && make_named(3)->name()[1] == 'e');
    CHECK(static_cast<Holder<double>*>(make_named(1))->get() == 1.5);
    Holder<Named*> h(nullptr);
    CHECK(dynamic_cast<Holder<Named*>*>(make_named(2)) != nullptr && dynamic_cast<Holder<double>*>(make_named(2)) == nullptr);
    Late* l = make_late();
    CHECK(l->late() == 15 && l->two() == 10 && l->Inline::two() == 2 && static_cast<Inline*>(l)->one() == 1 && static_cast<Inline*>(l)->two() == 10);
    Outer o;
    CHECK(visit(o, &o, make_inline(0)) == 37 * 1000 + 800 + 's' + 2 && visit(*make_shape(1, 2), make_named(1), make_inline(3)) == 4000 + 800 + 'n' + 600);
    const Shape& so = o;
    CHECK(typeid(so) == typeid(Outer) && typeid(so) != type_of(0) && type_of(0) == typeid(Square) && type_of(1) == typeid(Shape) && type_of(2) == typeid(Deep*) && type_of(3) == typeid(Holder<double>));
    CHECK(type_of(4) == typeid(Late) && type_of(5) == typeid(Kind) && type_of(6) == typeid(int (*)(char)) && type_of(7) == typeid(Inline) && type_of(8) == typeid(int));
    CHECK(static_cast<Shape&>(o).big(Big{}, 4).v[1] == 5004 && Lead().f() == 42);
    Two two;
    CHECK(two.Holder<short>::get() == 3 && static_cast<Named*>(static_cast<Holder<short>*>(&two))->version() == 2 && dynamic_cast<Two*>(static_cast<Holder<short>*>(&two)) == &two);
    return failures;
}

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
    failures += run_virtual() + thrown::run();
    printf(failures ? "%d failed\n" : "abi ok\n", failures);
    return failures != 0;
}
