// Small programs with ordinary C++, one in each namespace; the results are those of g++ and clang++
#include <algorithm>
#include <cmath>
#include <new>
#include <stdio.h>
#include <type_traits>
#include <utility>

static int failed;
static void check(int program, int got, int right) { if (got != right) { printf("program %d: %d, not %d\n", program, got, right); failed++; } }

namespace p1 {
template<class T> struct Vec { T* b = nullptr; int n = 0; ~Vec() { delete[] b; } Vec() = default;
    Vec(Vec&& o) noexcept : b(o.b), n(o.n) { o.b = nullptr; } Vec& operator=(Vec&& o) noexcept { T* t = b; b = o.b;
    o.b = t; n = o.n; return *this; } void push(const T& v) { T* c = new T[n + 1]; for (int i = 0; i < n;
    i++) c[i] = b[i]; c[n++] = v; delete[] b; b = c; } T* begin() { return b; } T* end() { return b + n; } };
int g() { Vec<int> v; v.push(3); v.push(4); Vec<int> w; w = static_cast<Vec<int>&&>(v); int s = 0; for (int x : w) s += x;
    return s; }
}

namespace p2 {
struct M { int v; M(int x) : v(x) {} M(const M&) = delete; M(M&& o) : v(std::exchange(o.v, 0)) {} };
M make(int x) { M m(x); return m; }
int g() { M a = make(3); M b = std::move(a); return a.v + b.v; }
}

namespace p3 {
template<class... A> int sum(A... a) { return (a + ... + 0); }
template<class... A> int all(const A&... a) { return sizeof...(A) + sum(a...); }
int g() { return all(1, 2, 3) + sum(); }
}

namespace p4 {
template<class F, class... A> decltype(auto) call(F&& f, A&&... a) { return static_cast<F&&>(f)(static_cast<A&&>(a)...); }
int add(int a, int b) { return a + b; }
int g() { int x = 1; call([&](int k) { x += k; }, 4); return call(add, x, 2); }
}

namespace p5 {
enum class Color : unsigned char { red, green = 5, blue };
constexpr int code(Color c) { switch (c) { case Color::red: return 1; case Color::green: return 2; default: return 3; } }
static_assert(code(Color::blue) == 3);
int g() { return static_cast<int>(Color::blue); }
}

namespace p6 {
struct Node { int v; Node *l = nullptr, *r = nullptr; explicit Node(int x) : v(x) {} };
int depth(const Node* n) { return n ? 1 + (depth(n->l) > depth(n->r) ? depth(n->l) : depth(n->r)) : 0; }
int g() { Node a(1), b{2}; a.l = &b; return depth(&a); }
}

namespace p7 {
struct P { int x, y; };
P operator+(P a, P b) { return {a.x + b.x, a.y + b.y}; }
bool operator==(const P& a, const P& b) { return a.x == b.x && a.y == b.y; }
int g() { auto [x, y] = P{1, 2} + P{3, 4}; return x * y + (P{1, 1} == P{1, 1}); }
}

namespace p8 {
template<class T> constexpr T power(T b, unsigned e) { T r = 1; while (e) { if (e & 1) r *= b; b *= b; e >>= 1; }
    return r; }
constexpr auto k = power<long>(3, 20);
static_assert(k == 3486784401L);
int t[power(2, 5)];
int g() { return sizeof t; }
}

namespace p9 {
template<class T> struct Tr { using type = T; static constexpr bool ptr = false; };
template<class T> struct Tr<T*> { using type = typename Tr<T>::type; static constexpr bool ptr = true; };
template<class T> using Bare = typename Tr<T>::type;
int g() { Bare<int**> x = 4; return x + Tr<char*>::ptr; }
}

namespace p10 {
template<class T, class = std::enable_if_t<std::is_integral_v<T>>> int kind(T) { return 1; }
int kind(double) { return 2; }
template<class T> std::enable_if_t<std::is_pointer<T>::value, int> k2(T) { return 3; }
int g() { int x; return kind(3) + kind(2.5) + k2(&x); }
}

namespace p11 {
class Shape { protected: int id; public: Shape(int i) : id(i) {} int get() const { return id; } };
class Sq : public Shape { int a; public: Sq(int x) : Shape(x * 2), a(x) {} int area() const { return a * a + id; } };
int g() { Sq s(3); Shape& r = s; return r.get() + s.area(); }
}

namespace p12 {
namespace a::b { inline namespace v1 { int f() { return 1; } } namespace { int hid = 4; } int h() { return hid; } }
namespace c = a::b;
using c::f;
int g() { using namespace a; return f() + b::h(); }
}

namespace p13 {
struct Guard { int& n; Guard(int& x) : n(x) { n++; } ~Guard() { n--; } };
int g() { int n = 0; for (int i = 0; i < 3; i++) { Guard a(n); if (i == 1) continue; Guard b(n); if (n != 2) return 9; } {
    Guard c{n}; } return n; }
}

namespace p14 {
int g() { int a[] = {3, 1, 2}; auto cmp = [](int x, int y) { return x < y; }; for (int i = 0; i < 3;
    i++) for (int j = i + 1; j < 3; j++) if (cmp(a[j], a[i])) { int t = a[i]; a[i] = a[j]; a[j] = t; }
    auto fact = [](auto self, int n) -> int { return n < 2 ? 1 : n * self(self, n - 1); };
    return a[0] * 100 + a[2] + fact(fact, 5); }
}

namespace p15 {
struct B { static int count; int v = 7; B() { ++count; } ~B() { --count; } };
int B::count = 0;
int g() { B* p = new B[3]; int c = B::count; delete[] p; { B x; const B& r = x; c += r.v; } return c * 10 + B::count; }
}

namespace p16 {
union U { int i; float f; unsigned char c[4]; };
int g() { U u; u.f = 1.0f; return u.c[3] + (u.i >> 24); }
}

namespace p17 {
struct It { int* p; int& operator*() const { return *p; } It& operator++() { ++p; return *this; } It operator++(int) {
    It t = *this; ++p; return t; } bool operator!=(It o) const { return p != o.p; } int* operator->() const { return p; } };
int g() { int a[3] = {1, 2, 3}; int s = 0; for (It i{a}, e{a + 3}; i != e; i++) s += *i; return s; }
}

namespace p18 {
int g() { if (int x = 5; x > 3) return x; else return -x; }
int h(int k) { switch (int y = k * 2; y) { case 4: [[fallthrough]]; case 6: return 1; default: return y; } }
}

namespace p19 {
struct Str { char b[16]; int n; Str(const char* s) : n(0) { while (*s) b[n++] = *s++; b[n] = 0; }
    explicit operator bool() const { return n; } friend Str operator+(const Str& a, const Str& c) { Str r = a;
    for (int i = 0; i < c.n; i++) r.b[r.n++] = c.b[i]; r.b[r.n] = 0; return r; } };
int g() { Str s = Str("ab") + "cd"; return s ? s.n * 100 + s.b[3] : 0; }
}

namespace p20 {
template<class T> T maxi(T a, T b) { return a > b ? a : b; }
template<> const char* maxi(const char* a, const char* b) { return a[0] > b[0] ? a : b; }
int g() { return maxi(1, 2) + maxi("a", "b")[0] + (int)maxi<double>(1, 2.5); }
}

namespace p21 {
struct A { int x; auto add(int k) const { return [this, k](int m) { return x + k + m; }; } };
int g() { A a{1}; return a.add(2)(3); }
}

namespace p22 {
const int tab[2][3] = {{1, 2, 3}, {4, 5, 6}};
int g() { int s = 0; for (auto& r : tab) for (auto v : r) s += v; return s; }
}

namespace p23 {
struct Big { long a[4]; };
Big mk(long v) { return Big{{v, v + 1, v + 2, v + 3}}; }
long sum(Big b) { return b.a[0] + b.a[3]; }
int g() { return sum(mk(5)) + mk(1).a[2]; }
}

namespace p24 {
int f(int a, int b = 3, int c = 4) { return a * 100 + b * 10 + c; }
int g() { static int calls = 0; int (*p)(int, int, int) = &f; return f(1) + f(1, 2) + p(1, 1, 1) + ++calls; }
}

namespace p25 {
int g() { int a = std::min(3, 4) + std::max(5, 6); std::swap(a, a); return std::clamp(a, 0, 7); }
}

namespace p26 {
struct T3 { int a : 3; unsigned b : 5; mutable int c; };
int g() { const T3 t{-1, 17, 2}; t.c = 9; return t.a + t.b + t.c; }
}

namespace p27 {
template<template<class> class H, class T> int hold(H<T> h) { return sizeof(h.v); }
template<class T> struct Box { T v; };
int g() { return hold(Box<short>{3}) + hold<Box>(Box<char>{1}); }
}

namespace p28 {
int g() { int n = 0; auto inc = [&n]() mutable -> int& { return ++n; }; inc() = 10; inc(); int* p = &inc(); return *p; }
int h() { auto f = +[](int x) { return x + 1; }; return f(2); }
}

namespace p29 {
struct Z { int v; Z(int x) : v(x) {} ~Z() { v = -1; } };
int g() { alignas(Z) unsigned char m[sizeof(Z)]; Z* z = new (m) Z(5); int r = z->v; z->~Z();
    return r + reinterpret_cast<Z*>(m)->v; }
}

namespace p30 {
constexpr int fib(int n) { int a = 0, b = 1; for (int i = 0; i < n; ++i) { int t = a + b; a = b; b = t; } return a; }
template<int... I> struct Seq { };
template<int N, int... I> struct Make : Make<N - 1, N - 1, I...> { };
template<int... I> struct Make<0, I...> { using type = Seq<I...>; };
template<int... I> int go(Seq<I...>) { static const int t[] = {fib(I)...}; int s = 0; for (int x : t) s = s * 3 + x;
    return s; }
int g() { return go(Make<8>::type{}); }
}

namespace p31 {
template<int... I> struct S { };
template<int F, int... R> int head(S<F, R...>) { return F * 10 + sizeof...(R); }
template<int... I> int all(S<I...>) { return sizeof...(I); }
int g() { return head(S<4, 5, 6>{}) * 100 + all(S<>{}) + head(S<7>{}); }
}

namespace p32 {
template<class T, T... V> struct IS { static constexpr int n = sizeof...(V); };
template<class T> struct Sum;
template<class T, T A, T... V> struct Sum<IS<T, A, V...>> { static constexpr T v = A + Sum<IS<T, V...>>::v; };
template<class T> struct Sum<IS<T>> { static constexpr T v = 0; };
int g() { return Sum<IS<int, 1, 2, 3>>::v * 10 + IS<long, 4L>::n; }
}

namespace p33 {
template<class... T, unsigned long... I> int pick(std::index_sequence<I...>, T... t) { int a[] = {t...}; int s = 0;
    ((s = s * 10 + a[sizeof...(I) - 1 - I]), ...); return s; }
int g() { return pick(std::make_index_sequence<3>{}, 1, 2, 3); }
}

namespace p34 {
int gl = 5;
int& ref() { return gl; }
int val() { return gl; }
struct M { int m = 3; int& r = m; decltype(auto) a() { return (m); } decltype(auto) b() { return m; } decltype(auto) c() {
    return r; } auto d() -> decltype(auto) { return m; } };
decltype(auto) fw() { return ref(); }
template<class F> decltype(auto) cl(F f) { return f(); }
int g() { fw() = 7; decltype(auto) x = ref(); x++; decltype(auto) y = val(); y = 1; M m; m.a() = 9; m.c()++; cl(ref) += 2;
    decltype(auto) z = gl; z = 0; return gl * 100 + m.b() + m.d() + sizeof(m.a()); }
}

namespace p35 {
struct E { int f() const { return 3; } };
struct N { int a; char b; N(int x) : a(x), b(1) { } int s() const { return a + b; } };
struct D : N, E { char c; D(int x, char y) : N(x), E(), c(y) { } };
void set(N& n, const N& o) { n = o; }
int g() { D d(5, 7); N n(20); set(d, n); static_cast<N&>(d) = N(30); E& e = d; e = E(); D k = d; k = d; const D& r = k;
    return r.c * 1000 + r.s() + r.f(); }
}

namespace p36 {
struct E { };
struct A { long l; int i; A() : l(1), i(2) { } };
struct B : E, A { int k = 5; };
struct C : B { [[no_unique_address]] E e; char z = 6; };
static C st;
static const C cs;
A mk() { A a; a.i = 40; return a; }
int g() { C c; c.k = 9; static_cast<A&>(c) = mk(); static_cast<B&>(c) = B(); A copy = c;
    return c.k * 1000 + c.z * 100 + c.i * 10 + copy.i + st.z + cs.k; }
}

namespace p37 {
struct E { };
template<class T> struct Cmp : E { constexpr bool operator()(T a, T b) const { return a < b; } };
template<class T, class C> struct Set : private C { T d[4]; int n = 0; void add(T v) { int i = n++;
    while (i && C::operator()(v, d[i - 1])) { d[i] = d[i - 1]; i--; } d[i] = v; } };
static_assert(sizeof(Set<int, Cmp<int>>) == 20);
int g() { Set<int, Cmp<int>> s; s.add(3); s.add(1); s.add(2); return s.d[0] * 100 + s.d[1] * 10 + s.d[2]; }
}

namespace p38 {
struct E { };
struct B { int a; char b; constexpr B(int x) : a(x), b(3) { } };
struct D : E, B { char c; constexpr D() : B(4), c(5) { } constexpr int s() const { return a * 100 + b * 10 + c; } };
constexpr D k;
static_assert(k.s() == 435 && sizeof(D) == 8);
const D arr[2];
static const char* pc = &k.c;
const B* pb = &k;
int g() { const D* volatile p = &k; return p->s() + *pc + pb->b + arr[1].c + (int)(pc - (const char*)&k); }
}

namespace p39 {
struct Agg0 { int x; char y; private: };
struct Agg : Agg0 { char z; int w[2]; };
Agg mk(int i) { return {{i, 2}, 3, {4, 5}}; }
static Agg sg{{1, 2}, 3, {4}};
int g() { Agg a = mk(9); Agg b{}; b.z = 1; return a.x * 1000 + a.y * 100 + a.z * 10 + a.w[1] + sg.z + sg.w[0] + b.z + b.x; }
}

namespace p40 {
struct V { ~V() { } int a; char c; };
int dt;
struct W { char t; W(char x) : t(x) { } ~W() { dt = dt * 10 + t; } };
struct X : V, W { char q; X() : V(), W(2), q(3) { } };
struct Y : X { W m{4}; char r = 5; };
int g() { { Y y; V v; static_cast<V&>(y) = v; if (y.t != 2 || y.q != 3 || y.r != 5 || y.m.t != 4) return 1; }
    return dt * 100 + sizeof(Y); }
}

namespace p41 {
template<class T> struct Is : std::false_type { };
template<> struct Is<int> : std::true_type { };
template<class T, bool = std::is_empty<T>::value> struct Hold : private T { char c; T& get() { return *this; } };
template<class T> struct Hold<T, false> { T t; char c; T& get() { return t; } };
struct Al { int operator()() { return 8; } };
struct Fn { int k = 2; int operator()() { return k; } };
int g() { Hold<Al> a; Hold<Fn> b;
    return a.get()() * 1000 + b.get()() * 100 + sizeof a * 10 + sizeof b + Is<int>() + Is<char>(); }
}

namespace p42 {
auto mk = [](int x) { return x * 2; };
struct L : decltype(mk) { char c; };
int g() { return sizeof(L); }
}

namespace p43 {
template<class A, int N> struct Arr { A d[N]; };
template<int K, class B> using Rev = Arr<B, K>;
template<class T, int M> int len(Rev<M, T>& a) { return M * 10 + sizeof(T); }
int g() { Arr<short, 3> a; return len(a); }
}

namespace p44 {
template<class... T> struct Tup { static constexpr int n = sizeof...(T); };
template<class... T> using Al = Tup<int, T...>;
template<class... U> int cnt(Al<U...>) { return sizeof...(U); }
int g() { return cnt(Tup<int, char, long>{}); }
}

namespace p45 {
template<int... I> struct S { };
template<int... I> int f(S<I...>, S<(I * 2)...>) { return sizeof...(I); }
int g() { return f(S<1, 2>{}, S<2, 4>{}); }
}

namespace p46 {
int add(int a, int b) { return a + b; }
template<class... T> int sum(T... t) { return (0 + ... + t); }
template<class... T> int h(T... t) { return sum((sum(t...) + t)...); }
int g() { return h(1, 2, 3); }
}

namespace p47 {
template<class T> struct Fn;
template<class R, class... A> struct Fn<R(A...)> { R (*p)(A...); R operator()(A... a) const { return p(a...); } };
int add(int a, int b) { return a + b; }
int g() { Fn<int(int, int)> f{add}; return f(3, 4); }
}

namespace p48 {
template<class... T> struct Tuple;
template<> struct Tuple<> { int size() const { return 0; } };
template<class H, class... T> struct Tuple<H, T...> : Tuple<T...> { H h; Tuple(H a, T... t) : Tuple<T...>(t...), h(a) { }
    int size() const { return 1 + Tuple<T...>::size(); } };
template<> struct Tuple<void> { };
template<int N, class H, class... T> auto& get(Tuple<H, T...>& t) { if constexpr (N == 0) return t.h;
    else return get<N - 1>(static_cast<Tuple<T...>&>(t)); }
int g() { Tuple<int, char, double> t(1, 'a', 2.5); get<1>(t) = 9; get<2>(t) *= 2;
    return get<0>(t) * 1000 + get<1>(t) * 100 + (int)get<2>(t) * 10 + t.size() + sizeof(t); }
}

namespace p49 {
struct E { };
struct F : E { double x; };
F mk(double v) { F f; f.x = v; return f; }
double tw(F f, E, F g) { return f.x + g.x; }
int g() { E e; return (int)(tw(mk(1.5), e, mk(2.5)) * 10); }
}

namespace p50 {
struct Less { bool operator()(int a, int b) const { return a < b; } };
struct Gt { bool operator()(int a, int b) const { return a > b; } };
template<class C> void srt(int* b, int* e, C c) { for (int* i = b; i != e; ++i) for (int* j = i; j != b && c(*j, j[-1]);
    --j) { int t = *j; *j = j[-1]; j[-1] = t; } }
int g() { int a[] = {3, 1, 2}; srt(a, a + 3, Gt()); int r = a[0] * 100 + a[2]; srt(a, a + 3, Less{});
    return r * 1000 + a[0] * 10 + a[2]; }
}

namespace p51 {
struct tag1 { };
struct tag2 : tag1 { };
int f(int a, tag1, int b) { return a * 10 + b; }
int f(int a, tag2, int b) { return a * 100 + b; }
int n;
struct T { T() { n++; } };
int h(T, int a, T) { return a + n; }
int g() { return f(1, tag1{}, 2) * 10000 + f(3, tag2(), 4) + h(T(), 5, T{}) + h({}, 1, {}); }
}

namespace p52 {
template<class T> struct Al { T* get(int n) { return new T[n]; } void put(T* p) { delete[] p; } };
template<class T, class A = Al<T>> class V : A { T* b = nullptr; int n = 0; public: V() { } ~V() { this->put(b); }
    void add(T v) { T* c = A::get(n + 1); for (int i = 0; i < n; i++) c[i] = b[i]; c[n++] = v; A::put(b); b = c; }
    T sum() const { T s{}; for (int i = 0; i < n; i++) s += b[i]; return s; } };
int g() { V<int> v; v.add(3); v.add(4); return v.sum() * 100 + sizeof v; }
}

namespace p53 {
struct A { int x; A(int v) : x(v) { } A(const A& o) : x(o.x + 1) { } };
struct B : A { short s; B(int v) : A(v), s(7) { } };
struct C : B { char c = 3; C() : B(5) { } };
int f(C c, A a) { return c.x * 1000 + c.s * 100 + c.c * 10 + a.x; }
int g() { C c; C d = c; d.c = 4; static_cast<B&>(d) = B(9); return f(d, c) + d.c; }
}

namespace p54 {
union U { struct { int a; char b; } s; long l; };
struct H { U u; char c; };
int g() { H h{}; h.u.s.b = 5; h.c = 1; H k = h; return sizeof(H) * 100 + k.u.s.b * 10 + k.c; }
}

namespace p55 {
struct R { int a = 1; int b; int c = a + b; };
int g() { R r{.b = 4}; R q[2] = {{1, 2}, {3}}; return r.c * 1000 + q[0].c * 100 + q[1].c * 10 + q[1].b; }
}

namespace p56 {
int g() { struct L { int v; int twice() const { return v * 2; } } l{4}; auto f = [l, k = 3](auto x) {
    return l.twice() + k + x; }; struct D : decltype(f) { int z; }; return f(1) * 100 + sizeof(D); }
}

namespace p57 {
struct A { int x; A(int v) : x(v) { } A(const A& o) : x(o.x + 1) { } A(A&& o) : x(o.x + 10) { o.x = 0; } };
struct M { A a; int k; };
struct N : M { };
M mk(int v) { return M{A(v), 2}; }
int g() { M m{A(1), 2}; M n = m; M o = static_cast<M&&>(n); N p{{A(5), 6}}; N q(p); M r = mk(3); M s{r};
    M arr[2] = {m, o};
    return m.a.x * 1 + n.a.x * 10 + o.a.x * 100 + q.a.x * 10000 + r.a.x * 100000 + s.a.x * 1000000 + arr[1].a.x; }
}

namespace p58 {
struct Own { int* p; Own(int v) : p(new int(v)) { } Own(Own&& o) : p(o.p) { o.p = nullptr; } Own& operator=(Own&& o) {
    int* t = p; p = o.p; o.p = t; return *this; } ~Own() { delete p; } };
struct Two { Own a, b; int k = 7; };
Two mk() { return Two{Own(1), Own(2)}; }
int g() { Two t = mk(); Two u = static_cast<Two&&>(t); t = mk(); u = static_cast<Two&&>(t);
    return *u.a.p * 100 + *u.b.p * 10 + u.k + (t.a.p != nullptr); }
}

namespace p59 {
struct S { char* p; S(const char* s) { int n = 0; while (s[n]) n++; p = new char[n + 1]; for (int i = 0; i <= n;
    i++) p[i] = s[i]; } S(const S& o) : S(o.p) { } ~S() { delete[] p; } S& operator=(const S& o) { if (this != &o) {
    S t(o); char* q = p; p = t.p; t.p = q; } return *this; } };
struct Rec { S name; int id; S list[2]; };
int g() { Rec a{"abc", 1, {"x", "y"}}; Rec b = a; b.name.p[0] = 'z'; b.list[1].p[0] = 'q'; Rec c(b); c.id = 4;
    auto f = [c]() { return c.name.p[0] - 'a'; }; auto h = f;
    return h() * 1000 + (a.name.p[0] == 'a') * 100 + (c.list[1].p[0] == 'q') * 10 + c.id; }
}

namespace p60 {
struct C { constexpr C(int v) : x(v) { } constexpr C(const C& o) : x(o.x * 2) { } int x; };
struct D { C c; int k; };
constexpr D a{C(3), 1};
constexpr D b = a;
static_assert(b.c.x == 6 && b.k == 1);
int g() { return b.c.x; }
}

namespace p61 {
int log_;
struct A { int x; A(int v = 0) : x(v) { } A& operator=(const A& o) { x = o.x + 1; log_ += 1; return *this; }
    A& operator=(A&& o) { x = o.x + 2; log_ += 100; return *this; } };
struct B { A a; A l[2][2]; int k; };
struct C : B { char c; };
int g() { C p, q; p.a.x = 5; p.l[1][1].x = 7; p.k = 8; p.c = 9; q = p; C r; r = static_cast<C&&>(q); C s; s = C();
    B& b = r; B t; t = b; return t.a.x * 1000000 + t.l[1][1].x * 100000 + t.k * 10000 + r.c * 1000 + log_ % 1000; }
}

namespace p62 {
struct A { int v; A(int x) : v(x) { } A(const A& o) : v(o.v) { } A& operator=(const A&) = default; };
template<class T> struct Opt { alignas(T) unsigned char b[sizeof(T)]; bool has = false; Opt() { }
    Opt(const T& t) : has(true) { new (b) T(t); } Opt(const Opt& o) : has(o.has) { if (has) new (b) T(*o); }
    T& operator*() { return *reinterpret_cast<T*>(b); } const T& operator*() const {
    return *reinterpret_cast<const T*>(b); } ~Opt() { if (has) (**this).~T(); } };
struct Pair { Opt<A> a; Opt<A> b; };
Pair mk(int n) { Pair p{A(n), {}}; return p; }
int g() { Pair p = mk(4), q = p; return (*q.a).v * 10 + q.b.has; }
}

namespace p63 {
struct E { E() { } E(const E&) { } };
struct F : E { int x = 3; };
F mk() { F f; f.x = 5; return f; }
int tk(F f, int y) { return f.x * 10 + y; }
int g() { F a = mk(); return tk(a, 1) * 100 + tk(F(), 2) + sizeof(F); }
}

namespace p64 {
template<class... T> int count(T...) { return 100 + sizeof...(T); }
namespace a { int count(int, int) { return 1; } namespace b { int count(int) { return 2; } int only(long) { return 7; } } }
int x = 5;
namespace c { int x = 6; int y = 8; }
int g() { using namespace a; using namespace a::b;
    int r = count(1, 2) * 1000 + count(1) * 100 + count('a', 2.5, 3) + only(1); { int y = 3; { using namespace c; r += y;
    } } return r; }
}

namespace p65 {
namespace v { inline namespace v1 { int f() { return 1; } struct S { int k = 4; }; } namespace { int hid = 9; int f(int) {
    return 2; } } int h() { return v1::f() * 10 + f(1) + hid + S().k; } }
namespace w { using namespace v; int z() { return v::v1::f() + S().k; } }
using namespace w;
int g() { return h() * 100 + z() + v::v1::f() + w::f(); }
}

namespace p66 {
using namespace std;
int max(int a, char b) { return 77; }
int g() { return max(1, 2) + max(3, 'a') + (int)sqrt(16.0f) + sizeof(sqrt(4.0f)) + abs(-3) + min(4, 2) + (int)floor(2.5); }
}

namespace p67 {
namespace o { int k = 1; namespace i { int k = 2; int g2() { return k; } } using i::g2; }
namespace p2 { int q() { using namespace o; return k * 10 + g2(); } }
int g() { return p2::q(); }
}

namespace p68 {
struct S { int k; };
struct T : S { };
int f(const int&, const int&) { return 1; }
int f(int, char) { return 2; }
int h(const S&, long) { return 3; }
int h(S, int) { return 4; }
int a(const int (&)[3]) { return 5; }
int a(const int*) { return 6; }
int c(const int&) { return 7; }
int c(int&) { return 8; }
int g() { int x[3] = {}; T t{}; int i = 1; const int j = 2;
    return f(1, 2) * 100000 + f(1, 'a') * 10000 + h(t, 1) * 1000 + a(x) * 100 + c(i) * 10 + c(j); }
}

namespace p69 {
namespace a { struct A { int k; }; int q(A) { return 1; } }
namespace b { int q(a::A, int) { return 2; } int r(...) { return 3; } }
namespace c { using namespace b; struct C { int k; }; }
int r(int) { return 4; }
namespace d { using namespace c; int s() { return r("x") + r(1) * 10; } }
int g() { a::A x{1}; using namespace d; return q(x) * 1000 + s() + c::r(1) * 100; }
}

namespace p70 {
template<int N, bool B = N >= 2> struct A { static const int v = 1; };
template<int N> struct A<N, true> { static const int v = 2; };
template<int N> int down() { if constexpr (N > 0) return 1 + down<(N > 1) ? N - 1 : 0>(); else return 0; }
template<class T> using X = T;
int g() { X<X<int>>y = 4; return A<1>::v * 1000 + A<2>::v * 100 + A<5, 3 >= 4>::v * 10 + (down<3>()>=3) + y; }
}

int main() {
    check(1, p1::g(), 7);
    check(2, p2::g(), 3);
    check(3, p3::g(), 9);
    check(4, p4::g(), 7);
    check(5, p5::g(), 6);
    check(6, p6::g(), 2);
    check(7, p7::g(), 25);
    check(8, p8::g(), 128);
    check(9, p9::g(), 5);
    check(10, p10::g(), 6);
    check(11, p11::g(), 21);
    check(12, p12::g(), 5);
    check(13, p13::g(), 0);
    check(14, p14::g(), 223);
    check(15, p15::g(), 100);
    check(16, p16::g(), 126);
    check(17, p17::g(), 6);
    check(18, p18::g(), 5);
    check(19, p19::g(), 500);
    check(20, p20::g(), 102);
    check(21, p21::g(), 6);
    check(22, p22::g(), 21);
    check(23, p23::g(), 16);
    check(24, p24::g(), 370);
    check(25, p25::g(), 7);
    check(26, p26::g(), 25);
    check(27, p27::g(), 3);
    check(28, p28::g(), 12);
    check(29, p29::g(), 4);
    check(30, p30::g(), 1297);
    check(31, p31::g(), 4270);
    check(32, p32::g(), 61);
    check(33, p33::g(), 321);
    check(34, p34::g(), 1024);
    check(35, p35::g(), 7034);
    check(36, p36::g(), 5633);
    check(37, p37::g(), 123);
    check(38, p38::g(), 453);
    check(39, p39::g(), 9243);
    check(40, p40::g(), 4212);
    check(41, p41::g(), 8219);
    check(42, p42::g(), 1);
    check(43, p43::g(), 32);
    check(44, p44::g(), 2);
    check(45, p45::g(), 2);
    check(46, p46::g(), 24);
    check(47, p47::g(), 7);
    check(48, p48::g(), 1969);
    check(49, p49::g(), 40);
    check(50, p50::g(), 301013);
    check(51, p51::g(), 120316);
    check(52, p52::g(), 716);
    check(53, p53::g(), 10750);
    check(54, p54::g(), 1651);
    check(55, p55::g(), 5330);
    check(56, p56::g(), 1212);
    check(57, p57::g(), 4361214);
    check(58, p58::g(), 128);
    check(59, p59::g(), 25114);
    check(60, p60::g(), 6);
    check(61, p61::g(), 10189010);
    check(62, p62::g(), 40);
    check(63, p63::g(), 5136);
    check(64, p64::g(), 1313);
    check(65, p65::g(), 2507);
    check(66, p66::g(), 169);
    check(67, p67::g(), 12);
    check(68, p68::g(), 124587);
    check(69, p69::g(), 1343);
    check(70, p70::g(), 1215);
    puts(failed ? "programs failed" : "programs ok");
    return failed != 0;
}
