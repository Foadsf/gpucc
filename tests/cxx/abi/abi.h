// Half of this program is compiled by gpucc and half by another compiler, both ways.
#include <stdint.h>
#include <stddef.h>
namespace shapes {
enum class Kind : uint8_t { a = 3, b };
struct Point { int x, y; int sum() const; static int made; static Point make(int, int); Point& move(int dx, Kind k = Kind::a); };
struct Big { long v[5]; double d; };
struct Mixed { float f; int i; double d; };
struct Floats { float a, b, c; };
class Noisy { public: int id; static int alive; explicit Noisy(int i); Noisy(const Noisy& o); ~Noisy(); Noisy& operator=(const Noisy&); int operator()(int, char) const; int operator[](size_t) const; operator long() const; };
namespace { struct Hidden { int x; }; }
namespace deep { template <class T, int N> struct Array { T v[N]; }; int first(const Array<int, 3>&, Array<Array<char, 2>, 4>*); template <class T> struct Outer { struct Inner { T t; }; }; long inner(Outer<short>::Inner, Outer<short>*); }
Point operator+(const Point&, const Point&);
bool operator==(Point, Point);
}
using namespace shapes;
int plain(int, unsigned char, const char*, char* const*, long long, unsigned long, bool, float, double, wchar_t, char16_t, signed char);
int pointers(int*, const int*, int* const*, const volatile void*, int&, const long&, int&&, int (*)(int, char), int (&)[4], const int (*)[3], Point (*)(Point*, Point&), decltype(nullptr));
int repeated(const Point&, const Point*, Point*, Point, const Point&, Kind, Kind*, Point**, const Big&, const Big*);
Big big(Big, int);
Mixed mixed(Mixed, Floats, Point);
Floats floats(float, Floats);
Noisy noisy(Noisy, const Noisy&, int);
int variadic(const char*, ...);
extern int global_number;
namespace shapes { extern const int in_namespace; extern Point origin; }
extern "C" int c_name(Point);
int run_calls();

// Classes that share the padding of their bases, and empty ones, in registers and in memory
struct Nothing { };
class Closed { public: int a; char b; int sum() const { return a + b + hidden; } void hide(short x) { hidden = x; } private: short hidden; };
struct Tight : Closed, Nothing { char c; };
struct Half : Nothing { float f; double d; };
struct Pads { [[no_unique_address]] Nothing n; long l; };
int empties(Nothing, int a, Nothing, double d, Tight t, Half h, Pads p, Nothing);
Tight tight(int a);
Half half(float f);
Pads pads(long l);
void copy_base(Closed& to, const Closed& from);
int through(int (*f)(Nothing, int, Half), int x);

// Virtual functions: tables, thunks and types at run time. defs.cpp defines the key functions of the first ones, uses.cpp the others'.
#include <typeinfo>
namespace virt {
struct Shape { virtual ~Shape(); virtual int area() const = 0; virtual Shape* twin() const = 0; virtual Big big(Big b, int k) { b.v[0] += k + tag; return b; } int tag = 1; };
struct Named { virtual const char* name() const; virtual int version() { return 1; } virtual ~Named(); long id = 77; char c = 5; };
struct Square : Shape, Named { int side; short s = 9; explicit Square(int n); ~Square() override; int area() const override; Square* twin() const override; Big big(Big b, int k) override; const char* name() const override; virtual int extra(float f, double d) const; };
struct Inline { virtual int one() { return 1; } virtual int two() const { return 2; } int x = 6; };          // no key function: a table in each file
struct Deep : Square, Inline { Deep(int n) : Square(n) { x = n; } int one() override { return x * 100; } const char* name() const override { return "deep"; } Deep* twin() const override { return new Deep(side + 1); } };
template <class T> struct Holder : Named { T t; Holder(T v) : t(v) { } int version() override { return (int)sizeof(T); } virtual T get() const { return t; } };
class Late : private Named, public Inline { public: virtual int late(); int two() const override; int three; Late(); };   // defined in uses.cpp
struct Data { int plain; }; struct Lead : Data { virtual int f() const; double d; Lead(); };
Shape* make_shape(int kind, int n);
Named* make_named(int kind);
Inline* make_inline(int n);
Late* make_late();
int visit(const Shape& s, Named* n, Inline* i);
const std::type_info& type_of(int which);
bool is_square(Shape* s);
Inline* cross(Shape* s);
extern int gone;
}
int run_virtual();

// Exceptions thrown by one half, caught by the other, and through a function of the other
namespace thrown {
struct Base { int n; Base(int n) : n(n) { } virtual ~Base(); virtual int id() const; };
struct Side { long s = 5; virtual int side() const; virtual ~Side(); };
struct Both : Side, Base { Noisy inside; Both(int n) : Base(n), inside(n) { } int id() const override; };
struct Plain { char c[40]; };
int thrower(int what);
int between(int what, int (*f)(int));          // with objects that have to be destroyed
int catcher(int what, int (*f)(int));          // -1 if it does not know it
int quiet(int what, int (*f)(int)) noexcept;   // catches all
int run();
}
