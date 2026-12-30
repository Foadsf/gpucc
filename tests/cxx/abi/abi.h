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
