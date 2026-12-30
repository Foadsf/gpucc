// The layout of classes is that of the Itanium C++ ABI: the numbers are those of g++ and clang++
#include <stdio.h>
#include <string.h>

static int failed;
#define SIZE(T, size, align) static_assert(sizeof(T) == size && alignof(T) == align)
#define MEMBER(T, m, off) { alignas(T) char raw[sizeof(T)]; T& t = reinterpret_cast<T&>(raw); \
    if ((char*)&t.m - raw != off || __builtin_offsetof(T, m) != off) { printf("line %d: " #T "::" #m "\n", __LINE__); failed++; } }
#define BASE(T, B, off) { alignas(T) char raw[sizeof(T)]; T& t = reinterpret_cast<T&>(raw); B& b = static_cast<B&>(t); \
    if ((char*)&b - raw != off || &static_cast<T&>(b) != &t) { printf("line %d: " #T ", " #B "\n", __LINE__); failed++; } }

namespace one {
struct E {}; struct E2 {}; struct F : E { int x; }; struct G : E { E e; }; struct H : E { E e; int x; }; struct I : E, E2 { char c; }; struct J : E, F { int y; };
struct Pod { int a; char b; }; struct D1 : Pod { char c; }; struct NP { int a; char b; NP() {} }; struct D2 : NP { char c; }; struct D3 : D2 { char d; short s; }; struct M1 { NP n; char c; };
class Pr { int a; char b; }; struct D4 : Pr { char c; }; struct K { long l; char c; protected: char d; }; struct D5 : K { int i; }; struct Bs { E e; }; struct D6 : Bs { char c; };
struct D7 : E { }; struct D8 : D7, E2 { }; struct D9 : D7 { E e; }; struct BF { int a : 3; private: int b : 7; }; struct D10 : BF { char c; }; struct D11 : E { D7 d; int k; }; struct DT { int a; char b; ~DT() {} }; struct D12 : DT { char c; };
struct CC { int a; char b; CC(const CC&); }; struct D13 : CC { char c; }; struct IN { int a = 1; char b; }; struct D14 : IN { char c; }; struct Arr { NP n[2]; char c; }; struct A16 { alignas(16) char c; A16(); }; struct D15 : A16 { char d; int e; };
struct D16 : D1 { char e; }; struct AS { int a; char b; AS& operator=(const AS&); }; struct D17 : AS { char c; }; struct RF { int& r; char c; }; struct D18 : RF { char d; }; struct Lm { int z; char q; Lm() = default; }; struct D19 : Lm { char c; };
}
struct E { int id() const { return 7; } }; struct E2 { }; struct E3 : E { };
struct Del { int a; char b; Del(const Del&) = delete; Del() = default; }; struct D1 : Del { char c; };
struct Mv { int a; char b; Mv(Mv&&); }; struct D2 : Mv { char c; };
struct DefD { int a; char b; ~DefD() = default; }; struct D3 : DefD { char c; };
struct PrF { int a; char b; private: void f(); static int s; }; struct D4 : PrF { char c; };
struct PrS { private: struct In { int q; }; public: In a; char b; }; struct D5 : PrS { char c; };
struct TC { int a; char b; template<class T> TC(T); }; struct D6 : TC { char c; };

struct AnU { union { int a; float f; }; char b; private: int z; char y; }; struct D8 : AnU { char c; };
struct N { int a; char b; N() : a(1), b(2) { } }; struct Two : N, E { char c; }; struct Tw2 : E, N { char c; }; struct Tw3 : Two, E3 { char d; short s; };
struct NuA { [[no_unique_address]] E e; int x; }; struct Nu2 { [[no_unique_address]] N n; char c; [[no_unique_address]] E a; [[no_unique_address]] E b; }; struct Nu3 { int x; [[no_unique_address]] E a; };
struct Nu4 : E { [[no_unique_address]] E a; [[no_unique_address]] E2 b; char c; };
struct Dd { double d; char c; Dd() { } }; struct Dbl : Dd { float f; }; struct Dbm : Dbl { char z; };
struct Arr : E { E a[3]; int k; }; struct Emp : E, E2 { }; struct Hem : Emp { E e; short s; }; struct Deep { Emp a, b; }; struct Dp2 : E3 { Deep d; };
struct Bf { int a : 5; int b : 9; Bf() { } }; struct Bd : Bf { int c : 7; char d; }; struct Be : Bf { int c : 20; };
struct alignas(8) Al { char c; Al() { } }; struct Am : Al { char d; }; struct An { Am a; char c; }; struct Ao : An { char q; };
struct U { union { N n; char q[9]; }; U() { } }; struct V : U { char c; }; struct Und { int a; char b; Und& operator=(const Und&) = default; }; struct W : Und { char c; };
struct Lng { long a; int b; Lng(int) { } }; struct Lnh : Lng { int c; Lnh() : Lng(1) { } }; struct NUA2 { [[no_unique_address]] Lng l; int k; };
struct __attribute__((packed)) Pk { char a; int b; Pk() { } }; struct Pl : Pk { char c; int d; }; struct __attribute__((packed)) Pm : N { int k; char z; }; struct Pn : Pm { char w; };
struct __attribute__((aligned(16))) Q16 { int a; Q16() { } }; struct Qa : Q16 { int b; double c; };
struct Same1 : E { }; struct Same2 : E { }; struct Same : Same1, Same2 { int x; }; struct Sam2 { E e; int x; }; struct Sam3 : E, Sam2 { char c; }; struct Sam4 : Sam2, E { char c; }; struct Sam5 : E3 { Sam2 s; };
template<class T> struct O { T t; char c; O() { } }; template<class T> struct Oo : O<T> { char d; E e; };
struct Zb { int : 0; }; struct Zc : Zb { char c; }; struct Zw : N { int : 0; char c; };
struct __attribute__((packed)) Pq { char a; N n; char b; }; struct Pr : Pq { char c; }; struct __attribute__((packed)) Ps { char a; Und n; int k; }; struct As { int a; char b; As& operator=(const As&) = delete; }; struct At : As { char c; };
// Copying into a base leaves what the derived class has in the padding of the base
namespace use {
struct E { int f() const { return 3; } };
struct N { int a; char b; N(int x) : a(x), b(1) { } int s() const { return a + b; } };
struct D : N, E { char c; D(int x, char y) : N(x), E(), c(y) { } };
void set(N& n, const N& o) { n = o; }
int copies() {
    D d(5, 7); N n(20);
    set(d, n);
    static_cast<N&>(d) = N(30);
    E& e = d; e = E();
    D k = d; k = d;
    const D& r = k;
    return r.c * 1000 + r.s() + r.f();
}
struct A { long l; int i; A() : l(1), i(2) { } };
struct B : E, A { int k = 5; };
struct C : B { [[no_unique_address]] E e; char z = 6; };
static C st; static const C cs;
A make() { A a; a.i = 40; return a; }
int members() {
    C c; c.k = 9;
    static_cast<A&>(c) = make();
    const int i = c.i;
    static_cast<B&>(c) = B();
    A copy = c;
    return i * 100000 + c.k * 10000 + c.z * 1000 + c.i * 100 + copy.i * 10 + st.z + cs.k;
}
struct V { ~V() { } int a; char c; };
static int order;
struct W { char t; W(char x) : t(x) { } ~W() { order = order * 10 + t; } };
struct X : V, W { char q; X() : V(), W(2), q(3) { } };
struct Y : X { W m{4}; char r = 5; };
int destroyed() {
    { Y y; V v; v.a = 1; v.c = 1; static_cast<V&>(y) = v; if (y.t != 2 || y.q != 3 || y.r != 5 || y.m.t != 4) return 0; }
    return order;
}
struct L { int a; char b; constexpr L(int x) : a(x), b(3) { } };
struct M : E, L { char c; constexpr M() : L(4), c(5) { } constexpr int s() const { return a * 100 + b * 10 + c; } };
constexpr M k; static_assert(k.s() == 435 && sizeof(M) == 8);
static const M two[2]; static const char* pc = &k.c; static const L* pl = &k;
struct G0 { int x; char y; }; struct G : G0 { char z; int w[2]; };
static G g{{1, 2}, 3, {4}};
G of(int i) { return {{i, 2}, 3, {4, 5}}; }
}

int main() {
    SIZE(one::E, 1, 1); SIZE(one::F, 4, 4); SIZE(one::G, 2, 1); SIZE(one::H, 8, 4); SIZE(one::I, 1, 1); SIZE(one::J, 12, 4); SIZE(one::D1, 12, 4);
    SIZE(one::D2, 8, 4); SIZE(one::D3, 12, 4); SIZE(one::M1, 12, 4); SIZE(one::D4, 8, 4); SIZE(one::D5, 16, 8); SIZE(one::D6, 2, 1);
    SIZE(one::D8, 1, 1); SIZE(one::D9, 2, 1); SIZE(one::D10, 4, 4); SIZE(one::D11, 8, 4); SIZE(one::D12, 8, 4); SIZE(one::D13, 8, 4);
    SIZE(one::D14, 8, 4); SIZE(one::Arr, 20, 4); SIZE(one::D15, 16, 16); SIZE(one::D16, 12, 4); SIZE(one::D17, 8, 4); SIZE(one::D18, 16, 8);
    SIZE(one::D19, 12, 4); MEMBER(one::F, x, 0); MEMBER(one::G, e, 1); MEMBER(one::H, e, 1); MEMBER(one::H, x, 4); MEMBER(one::I, c, 0);
    MEMBER(one::J, y, 8); MEMBER(one::D1, c, 8); MEMBER(one::D2, c, 5); MEMBER(one::D3, d, 6); MEMBER(one::D3, s, 8); MEMBER(one::M1, c, 8);
    MEMBER(one::D4, c, 5); MEMBER(one::D5, i, 12); MEMBER(one::D6, c, 1); MEMBER(one::D9, e, 1); MEMBER(one::D10, c, 2); MEMBER(one::D11, d, 1);
    MEMBER(one::D11, k, 4); MEMBER(one::D12, c, 5); MEMBER(one::D13, c, 5); MEMBER(one::D14, c, 5); MEMBER(one::Arr, c, 16);
    MEMBER(one::D15, d, 1); MEMBER(one::D15, e, 4); MEMBER(one::D16, e, 9); MEMBER(one::D17, c, 5); MEMBER(one::D18, d, 9); MEMBER(one::D19, c, 8);
    SIZE(D1, 12, 4); SIZE(D2, 8, 4); SIZE(D3, 12, 4); SIZE(D4, 12, 4); SIZE(D5, 12, 4); SIZE(D6, 8, 4);
    SIZE(D8, 16, 4); SIZE(Two, 8, 4); SIZE(Tw2, 8, 4); SIZE(Tw3, 12, 4); SIZE(NuA, 4, 4); SIZE(Nu2, 8, 4);
    SIZE(Nu3, 4, 4); SIZE(Nu4, 2, 1); SIZE(Dbl, 16, 8); SIZE(Dbm, 24, 8); SIZE(Arr, 8, 4); SIZE(Emp, 1, 1);
    SIZE(Hem, 4, 2); SIZE(Deep, 2, 1); SIZE(Dp2, 3, 1); SIZE(Bd, 4, 4); SIZE(Be, 8, 4); SIZE(Am, 8, 8);
    SIZE(An, 16, 8); SIZE(Ao, 16, 8); SIZE(V, 16, 4); SIZE(W, 12, 4); SIZE(Lnh, 16, 8); SIZE(NUA2, 16, 8);
    SIZE(Pl, 12, 4); SIZE(Pm, 12, 4); SIZE(Pn, 12, 4); SIZE(Qa, 16, 16); SIZE(Same, 4, 4); SIZE(Sam3, 16, 4);
    SIZE(Sam4, 12, 4); SIZE(Sam5, 12, 4); SIZE(Oo<int>, 8, 4); SIZE(Oo<E>, 4, 1); SIZE(Oo<N>, 12, 4);
    SIZE(Oo<double>, 16, 8); SIZE(Zb, 1, 1); SIZE(Zc, 1, 1); SIZE(Zw, 12, 4); SIZE(Pq, 16, 4); SIZE(Pr, 16, 4);
    SIZE(Ps, 13, 1); SIZE(At, 12, 4); MEMBER(Pq, n, 4); MEMBER(Pq, b, 12); MEMBER(Pr, c, 13); MEMBER(Ps, n, 1);
    MEMBER(Ps, k, 9); MEMBER(At, c, 8); MEMBER(D1, c, 8); MEMBER(D2, c, 5); MEMBER(D3, c, 8); MEMBER(D4, c, 8);
    MEMBER(D5, c, 8); MEMBER(D6, c, 5); MEMBER(D8, c, 13); MEMBER(Two, c, 5); MEMBER(Tw2, c, 5); MEMBER(Tw2, b, 4);
    MEMBER(Tw3, d, 6); MEMBER(Tw3, s, 8); MEMBER(NuA, x, 0); MEMBER(NuA, e, 0); MEMBER(Nu2, n, 0); MEMBER(Nu2, c, 5);
    MEMBER(Nu2, a, 0); MEMBER(Nu2, b, 6); MEMBER(Nu3, a, 0); MEMBER(Nu4, a, 1); MEMBER(Nu4, b, 0); MEMBER(Nu4, c, 0);
    MEMBER(Dbl, f, 12); MEMBER(Dbl, c, 8); MEMBER(Dbm, z, 16); MEMBER(Arr, a, 1); MEMBER(Arr, a[2], 3);
    MEMBER(Arr, k, 4); MEMBER(Hem, e, 1); MEMBER(Hem, s, 2); MEMBER(Dp2, d, 1); MEMBER(Dp2, d.b, 2);
    MEMBER(Bd, d, 3); MEMBER(Am, d, 1); MEMBER(An, c, 8); MEMBER(Ao, q, 9); MEMBER(V, c, 12); MEMBER(V, n.b, 4);
    MEMBER(W, c, 8); MEMBER(Lnh, c, 12); MEMBER(NUA2, k, 12); MEMBER(Pl, b, 1); MEMBER(Pl, c, 5); MEMBER(Pl, d, 8);
    MEMBER(Pm, k, 5); MEMBER(Pm, z, 9); MEMBER(Pn, w, 10); MEMBER(Qa, b, 4); MEMBER(Qa, c, 8); MEMBER(Same, x, 0);
    MEMBER(Sam3, e, 4); MEMBER(Sam3, x, 8); MEMBER(Sam3, c, 12); MEMBER(Sam4, c, 8); MEMBER(Sam5, s, 4);
    MEMBER(Oo<int>, d, 5); MEMBER(Oo<int>, e, 6); MEMBER(Oo<E>, d, 2); MEMBER(Oo<E>, e, 3); MEMBER(Oo<N>, t.b, 4);
    MEMBER(Oo<N>, c, 8); MEMBER(Oo<N>, d, 9); MEMBER(Oo<double>, d, 9); MEMBER(Zc, c, 0); MEMBER(Zw, c, 8);
    BASE(Two, N, 0); BASE(Two, E, 0); BASE(Tw2, E, 0); BASE(Tw2, N, 0); BASE(Tw3, Two, 0); BASE(Tw3, E3, 6);
    BASE(Tw3, N, 0); BASE(Emp, E2, 0); BASE(Hem, Emp, 0); BASE(Hem, E, 0); BASE(Same, Same1, 0);
    BASE(Same, Same2, 1); BASE(Sam3, Sam2, 4); BASE(Sam3, E, 0); BASE(Sam4, E, 8); BASE(Bd, Bf, 0); BASE(Dbm, Dd, 0);
    if (use::copies() != 7034) { printf("copies %d\n", use::copies()); failed++; }
    if (use::members() != 4056231) { printf("members %d\n", use::members()); failed++; }
    if (use::destroyed() != 42) { printf("destroyed %d\n", use::order); failed++; }
    if (*use::pc != 5 || use::pl->b != 3 || use::two[1].c != 5 || use::pc - (const char*)&use::k != 5) { printf("static\n"); failed++; }
    use::G h = use::of(9), i{}; i.z = 1;
    if (h.x * 1000 + h.y * 100 + h.z * 10 + h.w[1] + use::g.z + use::g.w[0] + i.z + i.x != 9243) { printf("lists\n"); failed++; }
    puts(failed ? "layout failed" : "layout ok");
    return failed != 0;
}
