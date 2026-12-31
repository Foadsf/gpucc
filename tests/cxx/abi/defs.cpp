#include "abi.h"
#include <stdarg.h>
int shapes::Point::made = 0;
int shapes::Point::sum() const { return x + y; }
shapes::Point shapes::Point::make(int a, int b) { made++; return Point{a, b}; }
shapes::Point& shapes::Point::move(int dx, Kind k) { x += dx; y += (int)k; return *this; }
int shapes::Noisy::alive = 0;
namespace shapes {
Noisy::Noisy(int i) : id(i) { alive++; }
Noisy::Noisy(const Noisy& o) : id(o.id + 1) { alive++; }
Noisy::~Noisy() { alive--; id = -1; }
Noisy& Noisy::operator=(const Noisy& o) { id = o.id; return *this; }
int Noisy::operator()(int a, char c) const { return id * a + c; }
int Noisy::operator[](size_t i) const { return id + (int)i; }
Noisy::operator long() const { return id; }
Point operator+(const Point& a, const Point& b) { return Point{a.x + b.x, a.y + b.y}; }
bool operator==(Point a, Point b) { return a.x == b.x && a.y == b.y; }
extern const int in_namespace = 77;
Point origin = {4, 5};
namespace deep {
int first(const Array<int, 3>& a, Array<Array<char, 2>, 4>* b) { return a.v[2] + b->v[3].v[1]; }
long inner(Outer<short>::Inner i, Outer<short>*) { return i.t * 2; }
}
}
int global_number = 12;
int plain(int a, unsigned char b, const char* c, char* const* d, long long e, unsigned long f, bool g, float h, double i, wchar_t k, char16_t l, signed char m) {
    return (int)(a + b + c[1] + d[0][0] + e + (long long)f + g + h + i + k + l + m);
}
int pointers(int* a, const int* b, int* const* c, const volatile void* d, int& e, const long& f, int&& g, int (*h)(int, char), int (&i)[4], const int (*j)[3], Point (*k)(Point*, Point&), decltype(nullptr)) {
    e++;
    Point p{1, 2};
    return *a + *b + **c + (d != nullptr) + e + (int)f + g + h(3, 'a') + i[3] + (*j)[2] + k(&p, p).sum();
}
int repeated(const Point& a, const Point* b, Point* c, Point d, const Point& e, Kind f, Kind* g, Point** h, const Big& i, const Big* j) {
    return a.x + b->y + c->x + d.y + e.x + (int)f + (int)*g + (*h)->y + (int)i.v[4] + (int)j->d;
}
Big big(Big b, int i) { b.v[0] += i; b.d *= 2; return b; }
Mixed mixed(Mixed m, Floats f, Point p) { m.f += f.a + f.c; m.i += p.y; m.d += f.b; return m; }
Floats floats(float x, Floats f) { f.a = x; f.c += x; return f; }
Noisy noisy(Noisy a, const Noisy& b, int i) { Noisy r(a.id * 100 + b.id * 10 + i); return r; }
int variadic(const char* s, ...) { va_list ap; va_start(ap, s); int r = 0; for (; *s; s++) r += *s == 'i' ? va_arg(ap, int) : *s == 'd' ? (int)va_arg(ap, double) : (int)va_arg(ap, Big*)->v[1]; va_end(ap); return r; }
extern "C" int c_name(Point p) { return p.x * p.y; }

#include "shared.h"
using namespace shared;
const void* const shared_functions[] = SHARED_FUNCTIONS;
const int shared_count = sizeof shared_functions / sizeof *shared_functions;

int empties(Nothing, int a, Nothing, double d, Tight t, Half h, Pads p, Nothing) { return a + (int)d * 10 + t.sum() * 100 + t.c * 10000 + (int)(h.f + h.d) * 100000 + (int)p.l * 1000000; }
Tight tight(int a) { Tight t; t.a = a; t.b = 2; t.hide(3); t.c = 4; return t; }
Half half(float f) { Half h; h.f = f; h.d = 2 * f; return h; }
Pads pads(long l) { Pads p; p.l = l; return p; }
void copy_base(Closed& to, const Closed& from) { to = from; }
int through(int (*f)(Nothing, int, Half), int x) { return f(Nothing(), x, half(1.5f)); }

namespace virt {
int gone;
Shape::~Shape() { gone += 1; }
Named::~Named() { gone += 10; }
const char* Named::name() const { return "named"; }
Square::Square(int n) : side(n) { }
Square::~Square() { gone += 100; }
int Square::area() const { return side * side; }
Square* Square::twin() const { return new Square(side + 10); }
Big Square::big(Big b, int k) { b.v[1] = b.v[0] * k + side; return b; }
const char* Square::name() const { return "square"; }
int Square::extra(float f, double d) const { return (int)(f * d) + side; }
Lead::Lead() : d(2.5) { plain = 4; }
int Lead::f() const { return plain * 10 + (int)d; }
Shape* make_shape(int kind, int n) { if (kind) return new Deep(n); return new Square(n); }
Named* make_named(int kind) { if (kind == 0) return new Named; if (kind == 1) return new Holder<double>(1.5); if (kind == 2) return new Holder<Named*>(nullptr); return new Deep(3); }
Inline* make_inline(int n) { if (n) return new Deep(n); return new Inline; }
Late* make_late() { return new Late; }
int visit(const Shape& s, Named* n, Inline* i) { return s.area() * 1000 + n->version() * 100 + n->name()[0] + i->one() * i->two(); }
const std::type_info& type_of(int which) { static const Square s(1); const Shape& r = s; switch (which) { case 0: return typeid(r); case 1: return typeid(Shape); case 2: return typeid(Deep*); case 3: return typeid(const Holder<double>); case 4: return typeid(Late); case 5: return typeid(Kind); case 6: return typeid(int (*)(char)); case 7: return typeid(Inline); default: return typeid(int); } }
bool is_square(Shape* s) { return typeid(*s) == typeid(Square); }
Inline* cross(Shape* s) { return dynamic_cast<Inline*>(s); }
}

namespace thrown {
Base::~Base() { }
int Base::id() const { return n; }
Side::~Side() { }
int Side::side() const { return 3; }
int Both::id() const { return n * 2 + inside.id; }
int thrower(int what) {
    Noisy n(1);
    switch (what) {
        case 0: throw 7;
        case 1: throw 2.5;
        case 2: throw Base(3);
        case 3: throw Both(4);
        case 4: { static const struct Kept : Side, Base { Kept() : Base(8) { } int id() const override { return 24; } } kept; throw static_cast<const Base*>(&kept); }
        case 5: { Plain p{}; p.c[39] = 9; throw p; }
        case 6: throw "text";
        case 7: throw Kind::b;
        case 8: throw static_cast<int (*)(int)>(thrower);
        case 9: throw nullptr;
    }
    return 100 + what;
}
}
