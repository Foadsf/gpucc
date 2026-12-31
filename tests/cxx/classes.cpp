// Members, constructors, destructors, operators, copies and moves, statics, inheritance, new and delete
#include <stdio.h>
#include <stddef.h>
#include <string.h>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

static char trace[4096];
static void note(const char* s, int i) { char b[32]; snprintf(b, sizeof b, "%s%d ", s, i); strcat(trace, b); }
static bool said(const char* s) { const bool ok = strcmp(trace, s) == 0; if (!ok) printf("got: %s\n", trace); trace[0] = 0; return ok; }

struct Loud {
    int id;
    explicit Loud(int i) : id(i) { note("+", id); }
    Loud(const Loud& o) : id(o.id + 100) { note("c", id); }
    Loud(Loud&& o) : id(o.id + 1000) { o.id = -1; note("m", id); }
    Loud& operator=(const Loud& o) { id = o.id; note("=", id); return *this; }
    ~Loud() { note("-", id); }
    int get() const { return id; }
};

struct Point {
    int x = 1, y = 2;
    int sum() const { return x + y; }
    Point& move(int dx, int dy) { x += dx; this->y += dy; return *this; }
    static int made;
    static Point make(int a, int b) { made++; return Point{a, b}; }
    bool operator==(const Point& o) const { return x == o.x && y == o.y; }
    int& operator[](int i) { return i ? y : x; }
    const int& operator[](int i) const { return i ? y : x; }
    int operator()(int k) const { return k * x; }
    explicit operator bool() const { return x || y; }
};
int Point::made = 0;
static Point operator+(const Point& a, const Point& b) { return {a.x + b.x, a.y + b.y}; }
static Point operator-(Point a) { a.x = -a.x; a.y = -a.y; return a; }

class Counter {
public:
    Counter() = default;
    Counter(int start) : n(start), step(2) {}
    Counter(int start, int s) : Counter(start) { step = s; }
    int next();
    Counter& operator++() { n += step; return *this; }
    Counter operator++(int) { Counter old = *this; ++*this; return old; }
    operator int() const { return n; }
private:
    int n = 5;
    int step = 1;
};
int Counter::next() { return n += step; }

struct Base { int b = 7; int twice() const { return 2 * b; } };
struct Derived : Base { int d = 8; Derived() { b = 9; } int all() { return twice() + d; } };
static int take_base(const Base& x) { return x.b; }
static int take_base_pointer(const Base* x) { return x->b; }

struct Holder { Loud a{1}; Loud b; int tail; Holder(int i) : b(i), tail(i) { note("H", i); } ~Holder() { note("h", tail); } };
struct Bits { unsigned a : 3; unsigned b : 5; int c : 4; bool d : 1; };
struct Mixed { char c; union { int i; float f; }; struct { short s, t; }; double d; };
struct alignas(32) Aligned { int x; };
struct Unique {
    int* p = nullptr;
    Unique() {}
    explicit Unique(int* q) : p(q) {}
    Unique(const Unique&) = delete;
    Unique& operator=(const Unique&) = delete;
    Unique(Unique&& o) : p(o.p) { o.p = nullptr; }
    Unique& operator=(Unique&& o) { delete p; p = o.p; o.p = nullptr; return *this; }
    ~Unique() { delete p; }
};
static Unique make_unique(int v) { Unique u(new int(v)); return u; }
static Loud make_loud(int i) { return Loud(i); }
static int eat(Loud l) { return l.id; }
static int look(const Loud& l) { return l.id; }
static int leave_early(int k) { Loud a(1); for (int i = 0; i < 3; i++) { Loud b(20 + i); if (i == k) return b.id; if (i == 1) break; } Loud c(3); return 0; }

// Members that change in constant objects
struct Counted { int v; mutable int hits; int get() const { hits++; return v; } };
static const Counted counted{5, 0}, several[2] = {{1, 2}, {3, 4}};

// Default values that use other members of an aggregate
struct Linked { int a; int b = a * 2; int* p = &b; int c = *p + 1; };
static Linked linked{4};
struct Doubled { int a; int b = a * 2; };
constexpr Doubled doubled{5}; static_assert(doubled.b == 10);

int main() {
    { Linked l{3}, m{1, 1}; CHECK(l.b == 6 && l.p == &l.b && l.c == 7 && m.c == 2 && linked.c == 9 && linked.p == &linked.b); }
    { const Counted own{6, 1}; counted.hits = 3; several[1].hits++; CHECK(counted.get() + own.get() == 11 && counted.hits == 4 && own.hits == 2 && several[1].get() + several[1].hits == 9); }
    Point p;
    CHECK(p.sum() == 3 && p.move(1, 1).move(1, 0).sum() == 6);
    Point q{4}, r = {5, 6};
    CHECK(q.y == 2 && r.y == 6 && (q + r).x == 9 && (-r).sum() == -11);
    CHECK(Point::make(1, 2) == Point() && Point::made == 1 && p.made == 1);
    p[0] = 10; p[1]++;
    const Point cp = p;
    CHECK(cp[0] == 10 && cp[1] == 4 && cp(3) == 30 && (cp ? true : false) && !Point{0, 0});
    Counter c, c2(10), c3 = 20, c4(1, 9);
    CHECK(c.next() == 6 && c2.next() == 12 && c3 == 20 && c4.next() == 10 && c4++ == 10 && c4 == 19 && ++c4 + 1 == 29);
    Derived d;
    CHECK(d.all() == 26 && take_base(d) == 9 && take_base_pointer(&d) == 9 && static_cast<Derived&>(static_cast<Base&>(d)).d == 8);

    { Loud a(1); { Loud b(2); } Loud e = a; }
    CHECK(said("+1 +2 -2 c101 -101 -1 "));
    { CHECK(eat(make_loud(5)) == 5); note(".", 0); }
    CHECK(said("+5 -5 .0 "));
    { const Loud& l = make_loud(6); note(".", l.id); CHECK(look(Loud(7)) == 7); }
    CHECK(said("+6 .6 +7 -7 -6 "));
    CHECK(leave_early(0) == 20 && said("+1 +20 -20 -1 "));
    CHECK(leave_early(1) == 21 && said("+1 +20 -20 +21 -21 -1 "));
    CHECK(leave_early(5) == 0 && said("+1 +20 -20 +21 -21 +3 -3 -1 "));
    { Holder h(4); }
    CHECK(said("+1 +4 H4 h4 -4 -1 "));
    { Loud a(1), b(2); b = a; Loud e = static_cast<Loud&&>(a); CHECK(e.get() == 1001); }
    CHECK(said("+1 +2 =1 m1001 -1001 -1 --1 "));
    { Loud* l = new Loud(9); CHECK(l->get() == 9); delete l; int* v = new int[5](); CHECK(v[4] == 0); delete[] v; }
    CHECK(said("+9 -9 "));
    { Loud two[2] = {Loud(1), Loud(2)}; CHECK(two[1].id == 2); }
    CHECK(said("+1 +2 -2 -1 "));
    { bool b = look(Loud(1)) == 1 && look(Loud(2)) == 3 && look(Loud(3)) == 3; CHECK(!b); }
    CHECK(said("+1 +2 -2 -1 "));
    { Unique u = make_unique(42), w; w = static_cast<Unique&&>(u); CHECK(*w.p == 42 && !u.p); w = make_unique(43); CHECK(*w.p == 43); }

    Bits b{5, 17, -3, true};
    b.a += 4;
    CHECK(b.a == 1 && b.b == 17 && b.c == -3 && b.d && sizeof(Bits) == 4);
    Mixed m{};
    m.f = 1.0f; m.t = 5;
    CHECK(m.i == 0x3f800000 && m.t == 5 && sizeof(Mixed) == 24 && offsetof(Mixed, d) == 16 && offsetof(Mixed, t) == 10);
    Aligned al[2];
    CHECK((reinterpret_cast<size_t>(&al[1]) & 31) == 0 && sizeof(Aligned) == 32);
    struct Local { int v; int triple() { return 3 * v; } };
    CHECK(Local{5}.triple() == 15);
    static Point shared{3, 4};
    shared.x++;
    CHECK(shared.sum() == 8);
    printf(failures ? "%d failed\n" : "classes ok\n", failures);
    return failures != 0;
}
