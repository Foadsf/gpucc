// Small programs with virtual functions, dynamic_cast and typeid, one in each namespace; the results are those of g++ and clang++
#include <new>
#include <stdio.h>
#include <string.h>
#include <type_traits>
#include <typeinfo>

static int failed;
static void check(int program, int got, int right) { if (got != right) { printf("program %d: %d, not %d\n", program, got, right); failed++; } }

namespace p1 {
struct B { virtual int f() { return 1; } int g2() { return f(); } int x = 3; };
struct D : B { int f() override { return 2 + x; } };
int g() { D d; B b; B* p = &d; B& r = d; B c = d;
    return p->f() * 1000 + r.g2() * 100 + b.f() * 10 + c.f() + sizeof(D) + p->B::f(); }
}

namespace p2 {
int n;
struct A { virtual ~A() { n = n * 10 + 1; } virtual int area() const = 0; };
struct Sq : A { int s; Sq(int v) : s(v) { } ~Sq() { n = n * 10 + 2; } int area() const override { return s * s; } };
struct Ci final : A { int r = 2; int area() const override { return 3 * r * r; } };
int g() { A* l[3] = { new Sq(3), new Ci, new Sq(5) }; int t = 0; for (A* a : l) t += a->area(); for (A* a : l) delete a;
    return t * 100000 + n; }
}

namespace p3 {
struct A { int a = 1; virtual int fa() { return a; } virtual ~A() { } };
struct B { int b = 2; virtual int fb(int k) { return b * k; } virtual int both() { return 5; } virtual ~B() { } };
struct C : A, B { int c = 3; int fa() override { return a + b + c; } int fb(int k) override { return c * k + b; }
    int both() override { return c; } virtual int own() { return 9; } };
int g() { C c; A* a = &c; B* b = &c; B* null = (C*)nullptr;
    return a->fa() * 10000 + b->fb(4) * 100 + b->both() * 10 + c.own() + (null == nullptr) + (static_cast<C*>(b) == &c) * 1000000 + sizeof(C) * 10000000; }
}

namespace p4 {
struct R { int r = 1; virtual ~R() { } };
struct S { int s = 2; virtual ~S() { } };
struct T : S, R { int t = 7; };
struct F { virtual R* make(int k) { R* r = new R; r->r = k; return r; } virtual R& ref() { static R r; return r; } };
struct G : F { T* make(int k) override { T* t = new T; t->r = k * 2; return t; } T& ref() override { static T t; t.r = 44;
    return t; } };
struct H : G { T* make(int k) override { return k ? G::make(k + 1) : nullptr; } };
int g() { H h; F* f = &h; G* q = &h; R* r = f->make(3); T* t = q->make(1);
    int v = r->r * 1000 + t->r * 10 + t->t + (f->make(0) == nullptr) + f->ref().r * 10000; delete r; delete t; return v; }
}

namespace p5 {
struct A { virtual ~A() { } };
struct B : A { int k = 5; };
struct C : A { };
struct D : B { };
struct X { virtual ~X() { } };
struct M : C, X { int m = 8; };
int g() { D d; B b; M m; A* a = &d; A* c = &b; X* x = &m; int r = 0; if (B* p = dynamic_cast<B*>(a)) r += p->k;
    if (!dynamic_cast<D*>(c)) r += 10; if (dynamic_cast<C*>(x)) r += 100;
    if (M* q = dynamic_cast<M*>(x)) r += q->m * 1000; if (dynamic_cast<void*>(x) == (void*)&m) r += 100000;
    if (dynamic_cast<X*>(static_cast<A*>(static_cast<C*>(&m))) == x) r += 1000000;
    if (typeid(*a) == typeid(D) && typeid(*a) != typeid(*c) && typeid(a) == typeid(A*) && typeid(int) == typeid(const int)) r += 10000000; return r + (strcmp(typeid(const char*).name(), "PKc") == 0) * 20000000 + (dynamic_cast<D&>(*a).k == 5) * 40000000; }
}

namespace p6 {
struct N { virtual int id() { return 1; } int seen; N() { seen = id(); } virtual ~N() { last = id(); } static int last; };
int N::last;
struct O : N { int id() override { return 2; } int seen2; O() : seen2(id()) { } ~O() { last2 = id(); } static int last2; };
int O::last2;
struct P : O { int id() override { return 3; } };
int g() { int r; { P p; r = p.seen * 100 + p.seen2 * 10 + p.id(); } return r * 100 + N::last * 10 + O::last2; }
}

namespace p7 {
template<class T> struct Node { T v; Node(T x) : v(x) { } virtual T eval() const { return v; } virtual ~Node() = default; };
template<class T> struct Add : Node<T> { const Node<T> &a, &b;
    Add(const Node<T>& x, const Node<T>& y) : Node<T>(0), a(x), b(y) { } T eval() const override {
    return a.eval() + b.eval(); } };
int g() { Node<int> x(3), y(4); Add<int> s(x, y); Add<int> t(s, y); const Node<int>& n = t; Node<double> d(0.5), e(1.5);
    Add<double> u(d, e); return n.eval() * 100 + (int)(static_cast<Node<double>&>(u).eval() * 10); }
}

namespace p8 {
struct Big { double d[6]; Big(double x) { for (double& v : d) v = x; } Big(const Big& o) { for (int i = 0; i < 6;
    i++) d[i] = o.d[i] + 1; } };
struct I { virtual Big big(Big b, int k) = 0;
    virtual float mix(float a, double b, int c, long d, int e, int f, int g, int h, int i) = 0; };
struct Z { virtual void z() { } long pad = 3; };
struct J : Z, I { Big big(Big b, int k) override { Big r(b.d[2] * k + pad); return r; }
    float mix(float a, double b, int c, long d, int e, int f, int g, int h, int i) override {
    return a + b * c + d - e + f - g + h * i + pad; } };
int g() { J j; I* i = &j; Big b(2); return (int)i->big(b, 10).d[5] * 1000 + (int)i->mix(1.5f, 2.5, 2, 3, 4, 5, 6, 7, 8); }
}

namespace p9 {
struct A { int x = 1; virtual int f() { return x; } };
struct B : A { int y = 2; int f() override { return x * 10 + y; } };
int g() { B a, b; a.x = 5; b.y = 7; A& ra = a; A& rb = b; ra = rb; A c(ra); B d = b; d = a; B e(static_cast<B&&>(d));
    return ra.f() * 10000 + c.f() * 1000 + e.f() * 1 + (a.f() == 12) * 100; }
}

namespace p10 {
struct Plain { int p = 4; int h() { return p; } };
struct V { virtual int f() { return 1; } char c = 9; };
struct W : Plain, V { int f() override { return p + h() + c; } char d = 6; };
int g() { W w; V* v = &w; Plain* q = &w; Plain* nul = static_cast<W*>(nullptr);
    return v->f() * 100 + q->h() * 10 + w.d + sizeof(W) * 10000 + (nul == nullptr) + ((char*)q - (char*)&w) * 1000000 + ((char*)v - (char*)&w); }
}

namespace p11 {
int log_;
struct M { static void* operator new(unsigned long n) { log_ += n; return ::operator new(n); }
    static void operator delete(void* p, unsigned long n) { log_ += n * 100; ::operator delete(p); } int a[3];
    virtual ~M() { } };
struct N : M { int b[4]; };
struct K { void* operator new(unsigned long n) { log_ += 100000; return ::operator new(n); }
    void operator delete(void* p) { log_ += 1000000; ::operator delete(p); } int q; };
int g() { M* m = new N; delete m; K* k = new K; delete k; K* j = ::new K; ::delete j; return log_; }
}

namespace p12 {
struct L { virtual int v(int n, ...) { __builtin_va_list l; __builtin_va_start(l, n); int s = 0;
    while (n--) s += __builtin_va_arg(l, int); __builtin_va_end(l); return s; } virtual int operator()(int x) { return x;
    } virtual L& operator+=(int x) { t += x; return *this; } virtual operator int() const { return t; }
    virtual bool operator==(const L& o) const { return t == o.t; } int t = 1; };
struct Q : L { int operator()(int x) override { return x * 2; } L& operator+=(int x) override { t += 2 * x; return *this;
    } operator int() const override { return t * 100; } bool operator==(const L&) const override { return true; } };
int g() { Q q, q2; L& l = q; l += 3; int k = l; return l.v(3, 1, 2, 3) * 10000 + l(4) * 1000 + k + (l == q2); }
}

namespace p13 {
struct A { virtual int f() const { return 1; } virtual int f(int) { return 2; } };
struct B : A { int f() const override { return 3; } using A::f; };
struct C : B { using B::f; int f(int) final { return 4; } auto h() -> int { return static_cast<A&>(*this).f(); } };
int g() { C c; A& a = c; const B& ca = c; auto l = [&](A& q) { return q.f(1) * 10 + q.f(); }; struct Loc : A {
    int f() const override { return 6; } } loc; A& r = loc;
    return a.f() * 1000 + l(a) * 10 + ca.f() + c.h() * 10000 + r.f() * 100000; }
}

namespace p14 {
struct A { virtual void f() = 0; };
struct B final : A { void f() override { } virtual ~B(); };
struct C { int k; ~C(); };
int g() {
    return std::is_polymorphic_v<A> + 2 * std::is_abstract_v<A> + 4 * std::is_abstract_v<B> + 8 * std::is_final_v<B> + 16 * std::has_virtual_destructor_v<B> + 32 * std::has_virtual_destructor_v<C> + 64 * std::is_polymorphic_v<C> + 128 * std::is_trivially_copyable_v<B>; }
}

namespace p15 {
namespace { struct H { virtual int k() { return 5; } }; struct H2 : H { int k() override { return 6; } }; }
static H2 h2;
static H* gp = &h2;
struct Reg { Reg* next; static Reg* head; Reg() : next(head) { head = this; } virtual int id() const = 0; };
Reg* Reg::head;
struct R1 : Reg { int id() const override { return 1; } };
struct R2 : Reg { int id() const override { return 2; } };
static R1 r1;
static R2 r2;
static R1 r3;
int g() { int s = 0; for (Reg* r = Reg::head; r; r = r->next) s = s * 10 + r->id(); return s * 10 + gp->k(); }
}

namespace p16 {
struct A { int x; A& operator=(const A& o) { x = o.x; return *this; } A& operator=(int v) { x = v; return *this; } };
struct B : A { int y; B() = default; B(int v) { x = v; y = v + 1; } };
struct C : A { int y; using A::operator=; };
int g() { B a, b; a.x = 1; a.y = 2; b.x = 3; b.y = 4; a = b; int r = a.x * 10 + a.y; a = 7; C c; c.y = 5; c = 6;
    return r * 1000 + a.x * 100 + a.y * 10 + c.x + c.y; }
}

namespace p17 {
struct A { virtual int f(int x = 1) { return x; } virtual ~A() = 0; };
A::~A() { }
struct B : A { int f(int x = 2) override { return x * 10; } };
int g() { B b; A* a = &b; return a->f() * 100 + b.f(); }
}

namespace p18 {
struct A { virtual int f() = 0; int run() { return f(); } };
int A::f() { return 7; }
struct B : A { int f() override { return A::f() * 3 + 1; } };
int g() { B b; return b.run(); }
}

namespace p19 {
template<class D> struct Crtp { int go() { return static_cast<D*>(this)->impl() + 1; } virtual int id() { return 1; } };
struct X : Crtp<X> { int impl() { return id() * 5; } int id() override { return 4; } };
int g() { X x; Crtp<X>& c = x; return c.go() * 10 + c.id(); }
}

namespace p20 {
class P { virtual int hook() { return 1; } public: int call() { return hook(); } virtual ~P() { } };
class Q : public P { int hook() override { return 2; } };
int g() { Q q[3]; int s = 0; for (P& p : q) s = s * 10 + p.call(); P* a = new Q[2]; s = s * 10 + a[0].call();
    delete[] static_cast<Q*>(a); return s; }
}

namespace p21 {
struct V { int v = 3; virtual int f() const { return v; } };
struct W : V { int f() const override { return v * 2; } };
struct Holder { W w; V v; int n; };
V make(int k) { V r; r.v = k; return r; }
int g() { Holder h{}; h.w.v = 5; Holder c = h; h = c; const V& r = h.w; V s = h.w;
    return r.f() * 1000 + s.f() * 100 + make(4).f() * 10 + c.v.f(); }
}

namespace p22 {
int order = 0;
struct A { virtual ~A() { order = order * 10 + 1; } };
struct B : A { ~B() { order = order * 10 + 2; } int k = 6; };
int g() { alignas(B) char mem[sizeof(B)]; A* a = new (mem) B; int k = static_cast<B*>(a)->k; a->~A(); a = new (mem) B;
    static_cast<B*>(a)->A::~A(); const A* c = new B; delete c; return order * 10 + k; }
}

namespace p23 {
struct S { virtual int f() { return 1; } };
struct T1 : S { int f() override { return 2; } };
struct T2 : S { int f() override { return 3; } };
int g() { T1 a; T2 b; int s = 0; for (int i = 0; i < 4; i++) { S* p = i % 2 ? static_cast<S*>(&a) : &b;
    S& r = i > 1 ? static_cast<S&>(a) : static_cast<S&>(b); s = s * 100 + p->f() * 10 + r.f(); } return s; }
}

namespace p24 {
struct E { };
struct A : E { virtual void f() { } };
struct B : A, E { };
struct C : E { A a; char c; };
struct D { char d; };
struct F : D, A { char e; };
struct G : F { char k; };
int g() { return sizeof(A) * 1000000 + sizeof(C) * 10000 + sizeof(F) * 100 + sizeof(G); }
}

namespace p25 {
struct Base { virtual int v() { return 1; } int b = 1; };
struct L : Base { int l = 2; int v() override { return 10 + b; } };
struct R : Base { int r = 3; };
struct J : L, R { int v() override { return 100 + L::b * 10 + R::b; } };
int g() { J j; j.L::b = 4; Base* x = static_cast<L*>(&j); Base* y = static_cast<R*>(&j);
    return x->v() * 1000 + y->v() + (x != y) * 1000000; }
}

namespace p26 {
struct A { virtual ~A() { } };
struct B : A { };
int g() { int r = 0; B b; A a; A* p = &b; A* q = nullptr; r += typeid(*p) == typeid(b);
    r += 2 * (typeid(p) == typeid(A*)); r += 4 * (typeid(*p).name()[0] == typeid(B).name()[0]);
    r += 8 * typeid(int).before(typeid(int)); r += 16 * (typeid(a).hash_code() == typeid(A).hash_code()); int n = 0;
    (void)typeid(n++); r += 32 * n; const std::type_info& t = typeid(const B&); r += 64 * (t == typeid(b));
    r += 128 * (dynamic_cast<B*>(q) == nullptr); return r; }
}

namespace p27 {
struct A { int k; A(int x) : k(x) { init(); } virtual void init() { k += 1; } virtual int get() { return k; } };
struct B : A { int m; B(int x) : A(x * 10), m(k) { init(); } void init() override { k += 5; } };
struct C : B { using B::init; C() : B(2) { } int get() override { auto l = [this] { return k + B::get(); };
    return l() + m; } };
int g() { C c; A& a = c; return a.get(); }
}

namespace p28 {
struct I1 { virtual int a() = 0; virtual ~I1() { } };
struct I2 { virtual int b() = 0; virtual ~I2() { } };
struct I3 : I1, I2 { virtual int c() = 0; };
struct Impl : I3 { int x = 1; int a() override { return x++; } int b() override { return x++ * 10; } int c() override {
    return x++ * 100; } };
int use(I1* p) { return p->a(); }
int use(I2* p) { return p->b(); }
int g() { Impl* i = new Impl; I3* t = i; int r = use(static_cast<I1*>(t)); r += use(static_cast<I2*>(t)); r += t->c();
    I2* q = t; delete q; return r; }
}

namespace p29 {
struct A { virtual A& set(int k) { v = k; return *this; } virtual const A* self() const { return this; } int v = 0;
    virtual ~A() { } };
struct Pad { virtual void z() { } long p[2]; };
struct B : Pad, A { B& set(int k) override { v = k * 2; w = k; return *this; } const B* self() const override {
    return this; } int w = 0; };
int g() { B b; A& a = b; A& r = a.set(4); const A* s = r.self();
    return r.v * 10 + b.set(5).w + (s == &a) * 100 + (&r == &a) * 1000 + b.self()->w * 10000; }
}

namespace p30 {
template<class T, class R> struct Fn { struct Any { virtual R call(T) = 0; virtual Any* copy() = 0; virtual ~Any() { } };
    template<class F> struct Of : Any { F f; Of(F x) : f(x) { } R call(T t) override { return f(t); }
    Any* copy() override { return new Of(f); } }; Any* p; template<class F> Fn(F f) : p(new Of<F>(f)) { }
    Fn(const Fn& o) : p(o.p->copy()) { } ~Fn() { delete p; } R operator()(T t) const { return p->call(t); } };
int twice(int x) { return 2 * x; }
int g() { int k = 7; Fn<int, int> f([k](int x) { return x * k; }); Fn<int, int> h(f), t(twice);
    return f(3) * 1000 + h(2) * 10 + t(4); }
}

namespace p31 {
struct N { int k; virtual int f() { return k; } N(int x) : k(x) { } N(N&& o) : k(o.k * 2) { o.k = 0; }
    N(const N& o) : k(o.k + 1) { } N& operator=(const N&) = default; };
struct M : N { M(int x) : N(x) { } int f() override { return -k; } };
int g() { M a(5); M b(a); M c(static_cast<M&&>(a)); b = c; N& n = b; return n.f() * -100 + a.k * 10 + c.k; }
}

namespace p32 {
struct A { typedef int (*Fp)(int); virtual Fp pick(bool b) { return b ? one : two; } static int one(int x) { return x + 1;
    } static int two(int x) { return x + 2; } virtual int arr(int (&a)[3], const char* s) { return a[1] + s[0]; }
    virtual double fd(double x, float y) { return x + y; } virtual unsigned char uc(signed char c) { return c; }
    virtual bool bb() { return true; } };
struct B : A { Fp pick(bool b) override { return A::pick(!b); } unsigned char uc(signed char c) override { return c + 1; }
    };
int g() { B b; A* a = &b; int v[3] = { 1, 2, 3 };
    return a->pick(true)(10) * 1000 + a->arr(v, "a") + (int)a->fd(1.5, 2.5f) + a->uc(-2) + a->bb(); }
}

namespace p33 {
enum class K { a, b = 5 };
struct A { virtual K k() const { return K::a; } virtual K* kp(K& x) { return &x; } virtual void v(K x) { last = (int)x; }
    int last = 0; virtual const int& r() { return last; } };
struct B : A { K k() const override { return K::b; } };
int g() { B b; A& a = b; K x = a.k(); *a.kp(x) = K::a; a.v(b.k());
    return (int)x * 10 + a.r() + (int)static_cast<const A&>(b).k() * 100; }
}

namespace p34 {
struct A { static int live; A() { live++; } A(const A&) { live++; } virtual ~A() { live--; } virtual int n() {
    return live; } };
int A::live;
struct B : A { A a, b; int n() override { return live * 10; } };
A pass(A a) { return a; }
int g() { int r; { B b; B c(b); A* p = &c; r = p->n(); A a = pass(b); r += a.n(); } return r * 10 + A::live; }
}

namespace p35 {
struct Q { virtual int operator[](int i) const = 0; virtual int size() const = 0; int sum() const { int s = 0;
    for (int i = 0; i < size(); i++) s += (*this)[i]; return s; } };
struct Rng : Q { int a, b; constexpr Rng(int x, int y) : a(x), b(y) { } int operator[](int i) const override {
    return a + i; } int size() const override { return b - a; } };
static const Rng glob(1, 5);
const Q& q = glob;
int g() { return q.sum() * 100 + Rng(3, 6).sum(); }
}

namespace p36 {
struct A { virtual int f(long) { return 1; } };
struct B : A { virtual int f(int) { return 2; } };
struct C : B { int f(int) override { return 3; } int f(long) override { return 4; } };
int g() { C c; A* a = &c; B* b = &c; return a->f(1) * 100 + b->f(1L) * 10 + b->f(1) + b->A::f(3) * 1000; }
}

int main() {
    check(1, p1::g(), 5528);
    check(2, p2::g(), 4621121);
    check(3, p3::g(), 321061440);
    check(4, p4::g(), 448048);
    check(5, p5::g(), 71108115);
    check(6, p6::g(), 12312);
    check(7, p7::g(), 1120);
    check(8, p8::g(), 33063);
    check(9, p9::g(), 121112);
    check(10, p10::g(), 12241747);
    check(11, p11::g(), 1104040);
    check(12, p12::g(), 68701);
    check(13, p13::g(), 633433);
    check(14, p14::g(), 27);
    check(15, p15::g(), 1216);
    check(16, p16::g(), 34791);
    check(17, p17::g(), 1020);
    check(18, p18::g(), 22);
    check(19, p19::g(), 214);
    check(20, p20::g(), 2222);
    check(21, p21::g(), 10543);
    check(22, p22::g(), 211216);
    check(23, p23::g(), 33233222);
    check(24, p24::g(), 8241616);
    check(25, p25::g(), 1141141);
    check(26, p26::g(), 215);
    check(27, p27::g(), 73);
    check(28, p28::g(), 321);
    check(29, p29::g(), 51185);
    check(30, p30::g(), 21148);
    check(31, p31::g(), 1010);
    check(32, p32::g(), 12359);
    check(33, p33::g(), 505);
    check(34, p34::g(), 670);
    check(35, p35::g(), 1012);
    check(36, p36::g(), 1433);
    puts(failed ? "programs failed" : "programs ok");
    return failed != 0;
}
