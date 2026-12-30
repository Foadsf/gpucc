// Small programs with exceptions, one in each namespace. What they print is what they print with g++ and clang++.
#include <exception>
#include <new>
#include <stdarg.h>
#include <stdexcept>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <typeinfo>
#include <unistd.h>

extern "C" pid_t waitpid(pid_t, int*, int);
static char out[1 << 16];
static int used, failed;
static void P(const char* format, ...) { va_list a; va_start(a, format); used += vsnprintf(out + used, sizeof out - used, format, a); va_end(a); }
static void check(const char* name, int (*program)(), const char* right) {
    used = 0; out[0] = 0;
    program();
    if (strcmp(out, right)) { printf("%s printed\n%s\nand not\n%s\n", name, out, right); failed++; }
}
// The program has to end with abort(), or with the status 3 of a handler, after it has printed this
static int ending[2];
static void check_end(const char* name, int (*program)(), int right, const char* text) {
    if (pipe(ending)) return;
    fflush(stdout);
    const pid_t child = fork();
    if (!child) { dup2(ending[1], 1); close(2); setvbuf(stdout, 0, _IONBF, 0); program(); _exit(77); }
    int status = 0; char got[256] = "";
    waitpid(child, &status, 0); close(ending[1]);
    const long n = read(ending[0], got, sizeof got - 1);
    close(ending[0]);
    if (n >= 0) got[n] = 0;
    if (status != right || strcmp(got, text)) { printf("%s ended with status %d and \"%s\"\n", name, status, got); failed++; }
}

namespace c_arrays {
struct A { static int k, lim; int n; A() : n(++k) { P("+%d ", n); if (n == lim) throw n; } ~A() { P("-%d ", n); } }; int A::k = 0, A::lim = 4;
struct H { A x; A y[3]; A z; };
template<class F> void t(const char* s, int lim, F f) { A::k = 0; A::lim = lim; P("%s %d: ", s, lim); try { f(); P("ok"); } catch (int e) { P("caught %d", e); } P("\n"); }
int program() { for (int i = 1; i < 9; i++) { t("local", i, [] { A a[5]; }); t("two", i, [] { A a[2][3]; }); t("new", i, [] { delete[] new A[5]; }); t("one", i, [] { delete new A; }); t("H", i, [] { H h; }); t("agg", i, [] { H h{A(), {A(), A()}, A()}; }); t("newH", i, [] { delete new H(); }); t("newHa", i, [] { delete[] new H[2]; }); t("new2", i, [] { delete[] new A[3][2]; }); } return 0; }
}

namespace c_bases {
int lim; int cnt; void step(const char* s) { P("%s ", s); if (++cnt == lim) throw cnt; }
struct B1 { B1() { step("B1"); } ~B1() { P("~B1 "); } }; struct B2 { int x; B2(int x) : x(x) { step("B2"); } ~B2() { P("~B2:%d ", x); } };
struct M { int m; M(int m) : m(m) { step("M"); } M(const M& o) : m(o.m + 1) { step("Mc"); } ~M() { P("~M%d ", m); } };
struct D : B1, B2 { M a; M b[2]; const M& r; D() : B2(5), a(1), b{M(2), 3}, r(a) { step("body"); } D(int) : D() { step("del"); } D(const D&) = default; ~D() { P("~D "); } };
int program() { for (lim = 1; lim < 22; lim++) { cnt = 0; try { D d(1); D e(d); P("done"); } catch (int c) { P("caught %d", c); } P("\n"); } return 0; }
}

namespace c_hier {
struct E { int a; virtual const char* what() const { return "E"; } virtual ~E() { } }; struct F : E { const char* what() const override { return "F"; } }; struct X { int q = 3; }; struct G : X, F { const char* what() const override { return "G"; } }; struct Pr : private E { };
int f(int k) { switch (k) { case 0: throw E(); case 1: throw F(); case 2: throw G(); case 3: throw X{9}; case 4: throw new G; case 5: throw 1.5f; case 6: throw 7L; case 7: throw nullptr; case 8: throw Pr(); case 9: throw (const E*)0; case 10: throw 'c'; case 11: throw "s"; case 12: throw (void*)8; } return k; }
void g(int k) { try { try { P("%d ", f(k)); } catch (X& x) { P("X%d ", x.q); throw; } catch (const F& x) { P("F:%s ", x.what()); } catch (E x) { P("E:%s ", x.what()); } catch (F* p) { P("F*:%s ", p ? p->what() : "0"); delete p; } catch (const E* p) { P("cE* %d ", !p); } catch (int* p) { P("int* %d ", !p); } catch (void* p) { P("void* %d ", (int)(long)p); } catch (float x) { P("%g ", x); } } catch (long x) { P("long %ld ", x); } catch (const G& x) { P("G:%s %d", x.what(), x.q); } catch (...) { P("other "); } P("\n"); }
int program() { for (int i = 0; i < 14; i++) g(i); return 0; }
}

namespace c_ptrref {
struct B { int b = 1; }; struct D : B { int d = 2; };
int program() { static D d; try { throw &d; } catch (B*& p) { P("%d ", p->b); p = 0; } try { throw &d; } catch (B* const& p) { P("%d ", p->b); } try { throw (const D*)&d; } catch (const B* p) { P("c%d ", p->b); } try { try { throw &d; } catch (D*& p) { p = (D*)0; throw; } } catch (D* p) { P("%d ", p == 0); } int x = 5; try { throw &x; } catch (const int* p) { P("%d ", *p); } P("\n"); return 0; }
}

namespace c_flow {
struct A { int n; A(int n) : n(n) { P("+%d ", n); } ~A() { P("-%d ", n); } };
int f(int k) { for (int i = 0; ; i++) { A a(i); try { A b(10 + i); if (i == k) break; if (i % 2) throw i; if (i == 6) return i; continue; } catch (int e) { A c(20 + e); if (e == 3) continue; if (e == 5) return -e; if (k == 1) break; } P("| "); } return 100; }
int program() { for (int k = 0; k < 9; k++) P("= %d\n", f(k)); return 0; }
}

namespace c_swtch {
struct A { int n; A(int n) : n(n) { } ~A() { P("-%d ", n); } };
int f(int k) { switch (k) { case 0: { A a(1); throw 1; } case 1: try { A b(2); if (k) throw 2.0; } catch (double) { P("dbl "); } case 2: P("two "); break; case 3: { try { throw A(3); } catch (A& a) { a.n = 4; P("A%d ", a.n); return 3; } } default: do { A c(5); try { if (k == 5) continue; throw k; } catch (int& x) { x++; P("x%d ", x); if (x > 7) return x; } } while (k-- > 4); } return k; }
int program() { for (int k = 0; k < 9; k++) { try { P("= %d\n", f(k)); } catch (int x) { P("int %d\n", x); } } return 0; }
}

namespace c_noexc {
struct Q { ~Q() noexcept(false) { } }; struct R { Q q; }; struct S0 { S0(); S0(const S0&) noexcept; S0(S0&&); S0& operator=(const S0&) noexcept(false); }; struct T0 { int x; S0 s; }; struct U0 { int a; ~U0(); };
void a(); void b() noexcept; void c() noexcept(sizeof(int) == 4); void d() noexcept(false); template<class T> void e(T) noexcept(noexcept(T())); template<class T> T dv();
struct V { int k = 1; void f() noexcept(K); void g() noexcept(K); static constexpr bool K = true; V() = default; V(V&&) = default; operator int() const noexcept; };
int program() { P("%d%d%d%d %d%d %d%d ", noexcept(a()), noexcept(b()), noexcept(c()), noexcept(d()), noexcept(e(1)), noexcept(e(S0())), noexcept(Q()), noexcept(R())); P("%d%d%d ", noexcept(T0(dv<const T0&>())), noexcept(T0(dv<T0>())), noexcept(dv<T0&>() = dv<const T0&>())); P("%d%d%d ", noexcept(new int), noexcept(throw 1), noexcept(1 + 2)); P("%d%d%d%d ", noexcept(dv<V>().f()), noexcept(dv<V>().g()), noexcept(V()), noexcept((int)dv<const V&>())); P("%d%d\n", noexcept(dv<U0&>().~U0()), noexcept(b(), a())); return 0; }
}

namespace c_funtry {
int lim, cnt; void st() { if (++cnt == lim) throw cnt; } struct M { int m; M(int m) : m(m) { st(); P("+%d ", m); } ~M() { P("-%d ", m); } };
struct A { M a; M b; A(int x) try : a(x), b(x + 1) { st(); P("body "); } catch (int e) { P("A%d/%d ", e, x); if (e == 2) throw 2.5; } ~A() try { P("~A "); } catch (...) { } };
int f(int x) try { M m(x); st(); return m.m; } catch (int e) { P("f%d ", e); return x + e; } catch (...) { return 0; }
template<class T> T g(T x) try { st(); throw x; } catch (T y) { return y + 1; }
int program() { for (lim = 1; lim < 9; lim++) { cnt = 0; try { A a(7); P("%d ", f(3)); P("%d", g(4)); } catch (int e) { P("int %d", e); } catch (double d) { P("dbl %g", d); } P("\n"); } return 0; }
}

namespace c_stat {
int n; struct A { int v; A(int v) : v(v) { P("A "); if (++n < 3) throw n; } ~A() { P("~A "); } }; int k() { if (n++ < 5) throw 9; return 4; }
A& f() { static A a(5); return a; } int g() { static int x = k(); return x; } struct Z { static int h() { static A b(k()); return b.v; } };
int program() { for (int i = 0; i < 5; i++) try { P("%d ", f().v); P("%d ", g()); P("%d ", Z::h()); } catch (int e) { P("e%d ", e); } P("\n"); return 0; }
}

namespace c_cond {
struct A { int n; A(int n) : n(n) { } A(const A& a) : n(a.n + 1) { } ~A() { P("-%d ", n); } };
int f(int x) { return x > 2 ? x : throw x; } A g(int x) { return x ? A(x) : throw A(50); } int& h(int& x) { return x ? x : throw "z"; } void v(int x) { x ? throw 1 : (void)0; x > 5 ? throw 1 : throw 2.0; } struct Pod { int a, b; }; Pod q(int x) { Pod p{x, 2}; return x ? p : throw p; } const char* s(bool b) { return b ? "b" : throw 'c'; }
int program() { for (int i = 0; i < 4; i++) { try { P("%d ", f(i)); } catch (int e) { P("e%d ", e); } try { P("%d ", g(i).n); } catch (const A& a) { P("A%d ", a.n); } int z = i; try { h(z)++; P("%d ", z); } catch (const char* s) { P("%s ", s); } try { v(i); } catch (int) { P("i "); } catch (double) { P("d "); } try { P("%d ", q(i).a); } catch (Pod p) { P("p%d ", p.b); } try { P("%s ", s(i)); } catch (char c) { P("%c ", c); } } P("\n"); return 0; }
}

namespace c_dtorthrow {
struct T { int n; T(int n) : n(n) { } ~T() noexcept(false) { P("~%d ", n); if (n == 3) throw n; } }; struct Q { int q; ~Q() { P("Q%d ", q); } }; struct W { Q a{1}; T t; Q b{2}; W(int n) : t(n) { } ~W() noexcept(false) { P("~W "); } };
int f() { Q q{7}; T a(1), b(3), c(4); return 5; } void g() { Q z{8}; P("%d ", T(3).n); P("no "); } void h() { T a[4] = {5, 3, 6, 7}; } void w() { Q q{9}; W x(3); }
int program() { void (*l[])() = { [] { P("%d ", f()); }, g, w }; for (auto p : l) try { p(); P("done "); } catch (int e) { P("e%d ", e); } P("\n"); return 0; }
}

namespace c_nested {
struct A { int n; A(int n) : n(n) { P("+%d ", n); } A(const A& o) : n(o.n + 1) { P("c%d ", n); } ~A() { P("-%d ", n); } };
void f(int d) { A a(d); if (d == 0) throw A(100); try { f(d - 1); } catch (A& e) { P("d%d:%d ", d, e.n); e.n += 10; if (d == 2) { try { throw 5; } catch (int i) { P("in%d ", i); } throw; } if (d == 3) throw A(e); if (d == 4) throw; } }
int program() { for (int i = 0; i < 6; i++) { try { f(i); } catch (const A& a) { P("program%d ", a.n); } P("\n"); } return 0; }
}

namespace c_lambda {
struct A { int n; A(int n) : n(n) { } A(const A& a) : n(a.n + 1) { if (n > 5) throw n; } ~A() { P("-%d ", n); } };
template<class F> int run(F f) { try { return f(); } catch (int e) { return -e; } }
int program() { A a(1), b(5); P("%d ", run([a] { return a.n; })); try { auto f = [a, b] { return a.n + b.n; }; P("%d ", f()); } catch (int e) { P("e%d ", e); } P("%d ", run([&]() -> int { A c(a); try { throw 1.0; } catch (double d) { return c.n + (int)d; } })); P("%d\n", run([] { try { throw 3; } catch (...) { throw; } return 1; })); return 0; }
}

namespace c_big {
struct Big { double d[40]; Big(double v) { for (double& x : d) x = v++; } }; struct __attribute__((aligned(32))) Al { long a[4]; }; struct Sm { char c; };
int program() { try { throw Big(3); } catch (const Big& b) { P("%g ", b.d[39]); } try { throw Big(4); } catch (Big b) { P("%g ", b.d[1]); } try { throw Sm{'k'}; } catch (Sm s) { P("%c ", s.c); } struct Loc { int z; }; try { throw Loc{4}; } catch (Loc& l) { P("%d ", l.z); } enum E { e1, e2 }; enum class F { x, y }; try { throw e2; } catch (int) { P("int "); } catch (E e) { P("E%d ", e); } try { throw F::y; } catch (F f) { P("F%d ", (int)f); } try { throw true; } catch (int) { } catch (bool b) { P("b%d ", b); } int arr[3] = {1, 2, 3}; try { throw arr; } catch (int* p) { P("%d ", p[2]); } try { throw program; } catch (int (*p)()) { P("%d\n", p == program); } return 0; }
}

namespace c_many {
struct A { int& r; A(int& r) : r(r) { r++; } ~A() { r--; } }; int depth; int f(int n, int& c) { A a(c); if (n == 0) throw c; int x = f(n - 1, c); return x + 1; }
int program() { long s = 0; int c = 0; for (int i = 0; i < 20000; i++) { int k = i % 7, z = i * 3, y = z ^ 5; try { s += f(k, c); } catch (int e) { s += e * z - y + k; } } P("%ld %d\n", s, c); return 0; }
}

namespace c_ctorval {
int lim, cnt; struct S { int v; S(int v) : v(v) { if (++cnt == lim) throw v; P("+%d ", v); } S(const S& s) : v(s.v) { if (++cnt == lim) throw -v; P("c%d ", v); } ~S() { P("-%d ", v); } };
struct Pt { S a; S b; int k; }; Pt mk(int i) { return {i, S(i + 1), 3}; } S nrvo(int i) { S s(i); if (cnt > 100) return s; S t(i + 1); s.v += t.v; return s; } struct Dm { S a = 8; S b{9}; int z = 1; S c = mk(4).b; };
int program() { for (lim = 1; lim < 18; lim++) { cnt = 0; try { Pt p = mk(1); Pt q = p; S n = nrvo(20); Dm d; Dm* e = new Dm{1, 2}; delete e; P("%d", n.v); } catch (int x) { P("e%d", x); } P("\n"); } return 0; }
}

namespace c_long {
struct A { int n; A(int n) : n(n) { P("+%d ", n); } ~A() { P("-%d ", n); } }; int c(int k, int w) { if (k == w) throw k; return k; }
int f(int w) { A a0(0); int s = 0; try { A a1(1); s += c(1, w); A a2(2); s += c(2, w); A a3(3); s += c(3, w); { A a4(4); s += c(4, w); } s += c(5, w); for (int i = 0; i < 3; i++) { A a5(50 + i); s += c(6 + i, w); if (s % 5 == 4) continue; s += c(9, w); } A a6(6); s += c(10, w); try { A a7(7); s += c(11, w); A a8(8); s += c(12, w); } catch (long) { s = 0; } s += c(13, w); try { A a9(9); s += c(14, w); try { A b1(10); s += c(15, w); } catch (int e) { A b2(11); s += c(16, w) + e; throw; } s += c(17, w); } catch (int e) { A b3(12); s += c(18, w + 3) + e; } s += c(19, w); A b4(13); s += c(20, w); } catch (int e) { A b5(14); s = s * 100 + e; } A b6(15); s += c(21, w); return s; }
int program() { for (int w = 0; w < 23; w++) { try { P("= %d\n", f(w)); } catch (int e) { P("out %d\n", e); } } return 0; }
}

namespace c_regs {
int g(int x) { if (x % 3 == 0) throw x; return x * 2; } int f(int a, int b, int c, int d, int e) { int x = a, y = b, z = c, u = d, v = e; for (int i = 0; i < 50; i++) { try { x += g(i + y); y ^= x; z += u * i; } catch (int q) { u += q; v -= x; if (i & 1) z = -z; } x += v & 15; y = (y + 1) & 1023; } return x ^ y ^ z ^ u ^ v; }
int program() { int s = 7, t = 9, k = 5; for (int i = 0; i < 40; i++) { s = s * 31 + f(i, s & 1023, t & 255, k, i * i); t += s & 77; k ^= t; } P("%d %d %d\n", s, t, k); return 0; }
}

namespace c_tmpl {
template<class T> struct V { T* p = 0; int n = 0, c = 0; V() { } V(const V& o) { try { for (int i = 0; i < o.n; i++) push(o.p[i]); } catch (...) { clear(); throw; } } ~V() { clear(); } void clear() { for (int i = n; i--;) p[i].~T(); operator delete(p); p = 0; n = c = 0; } void push(const T& t) { if (n == c) { int m = c ? 2 * c : 1; T* q = (T*)operator new(m * sizeof(T)); int i = 0; try { for (; i < n; i++) new (q + i) T(p[i]); } catch (...) { while (i) q[--i].~T(); operator delete(q); throw; } for (int j = n; j--;) p[j].~T(); operator delete(p); p = q; c = m; } new (p + n) T(t); n++; } T& at(int i) { if (i < 0 || i >= n) throw "range"; return p[i]; } };
int lim, cnt, alive; struct S { int v; S(int v) : v(v) { tick(); } S(const S& o) : v(o.v) { tick(); } void tick() { if (++cnt == lim) throw cnt; alive++; } ~S() { alive--; } };
int program() { for (lim = 1; lim < 40; lim += 3) { cnt = 0; try { V<S> v; for (int i = 0; i < 6; i++) v.push(S(i)); V<S> w(v); V<V<S>> x; x.push(v); x.push(w); P("%d ", x.at(1).at(3).v); P("%d ", x.at(2).n); } catch (int e) { P("int%d ", e); } catch (const char* s) { P("%s ", s); } P("alive %d\n", alive); } return 0; }
}

namespace c_term1 {
struct A { ~A() { printf("dtor "); fflush(stdout); } }; void f() noexcept { throw 1; } int program() { printf("a "); fflush(stdout); try { f(); } catch (...) { printf("no"); } return 0; }
}

namespace c_term2 {
struct A { ~A() { throw 1; } }; int program() { printf("a "); fflush(stdout); try { A a; } catch (...) { printf("no"); } return 0; }
}

namespace c_term3 {
struct A { ~A() noexcept(false) { throw 1; } }; int program() { printf("a "); fflush(stdout); try { A a; throw 2; } catch (...) { printf("no"); } return 0; }
}

namespace c_term4 {
int program() { printf("a "); fflush(stdout); throw; return 0; }
}

namespace c_term5 {
void g() { throw 5; } void f() noexcept { try { g(); } catch (int) { printf("in "); fflush(stdout); } try { g(); } catch (char) { printf("no"); } } int program() { try { f(); } catch (...) { printf("no"); } return 0; }
}

namespace c_term7 {
struct A { A() { } A(const A&) { throw 1; } }; int program() { printf("a "); fflush(stdout); try { throw A(); } catch (A a) { printf("no"); } catch (...) { printf("no2"); } return 0; }
}

namespace c_handler {
void h() { printf("handler "); try { throw; } catch (int e) { printf("%d\n", e); } fflush(stdout); _exit(3); } struct A { ~A() { printf("~A "); } }; void f() noexcept { A a; try { throw 42; } catch (char) { } }
int program() { std::set_terminate(h); f(); return 0; }
}

namespace c_virt {
struct B { virtual int f() = 0; virtual ~B() { P("~B "); } }; struct D : B { int f() override { throw *this; } D() { } D(const D& d) : B(d) { P("cD "); } ~D() { P("~D "); } }; int call(B& b) { return b.f(); }
int program() { D d; try { call(d); } catch (B& b) { P("%s ", typeid(b).name()); } try { B& b = d; struct E : B { int f() { return 1; } }; dynamic_cast<E&>(b); } catch (std::bad_cast& e) { P("bad_cast "); } try { B* p = 0; P("%s", typeid(*p).name()); } catch (std::bad_typeid&) { P("bad_typeid "); } P("\n"); return 0; }
}

namespace c_loops {
struct A { int n; A(int n) : n(n) { if (n == 5) throw n; } ~A() { P("-%d ", n); } explicit operator bool() const { return n < 4; } A operator++(int) { return A(n++); } };
int program() { int k = 0; try { for (A a(0); A(a.n) ? true : false; a++) P("%d ", a.n); P("| "); while (A(k++)) ; P("| "); k = 3; do { A z(k); } while (A(++k).n < 10); } catch (int e) { P("e%d ", e); } try { switch (A(k).n) { case 5: P("no"); default: P("no"); } } catch (int) { P("sw "); } try { k = 4; if (A(k).n == 4 && A(k + 1)) P("no"); } catch (int) { P("if\n"); } return 0; }
}

namespace c_refparam {
struct A { int n; A(int n) : n(n) { P("+%d ", n); } A(const A& o) : n(o.n + 1) { P("c%d ", n); } ~A() { P("-%d ", n); } }; void f(A a, int x) { A b(a); if (x) throw x; } struct W { A a; W(A x) : a(x) { if (x.n > 5) throw x; } };
int program() { A z(1); for (int i = 0; i < 2; i++) try { f(z, i); f(3, i); } catch (int) { P("i "); } for (int i = 4; i < 7; i++) try { W w(i); P("w%d ", w.a.n); } catch (A& a) { P("A%d ", a.n); } const A& r = A(8); try { const A& q = A(9); throw q; } catch (const A& a) { P("%d %d ", a.n, r.n); } P("\n"); return 0; }
}

namespace c_lib {
struct My : std::runtime_error { int k; My(int k) : std::runtime_error("my text"), k(k) { } }; struct Q { int a[100]; Q() { throw 1; } };
template<class F> void t(F f) { try { try { f(); } catch (const std::logic_error& e) { P("logic:%s ", e.what()); throw; } } catch (My& m) { P("My%d:%s ", m.k, m.what()); } catch (std::runtime_error e) { P("rt:%s ", e.what()); } catch (const std::bad_alloc& e) { P("%s ", e.what()); } catch (std::exception& e) { P("ex:%s %s ", e.what(), typeid(e).name()); } P("\n"); }
int program() { t([] { throw std::out_of_range("far"); }); t([] { throw My(4); }); t([] { throw std::overflow_error("over"); }); t([] { throw std::bad_alloc(); }); t([] { throw std::exception(); }); volatile long n = -1; t([&] { delete[] new int[n]; }); t([&] { n = 1l << 62; delete[] new int[n]; }); t([&] { n = 1l << 46; delete[] new int[n]; }); t([&] { int* p = new (std::nothrow) int[n]; P("%d ", !p); }); t([] { std::invalid_argument a("a"), b("b"); a = b; std::invalid_argument c(a); throw c; }); try { new (std::nothrow) Q; } catch (int i) { P("Q%d\n", i); } return 0; }
}

namespace c_eptr {
int program() { std::exception_ptr p, q; P("%d ", !p); try { throw std::runtime_error("kept"); } catch (...) { p = std::current_exception(); P("%d ", std::uncaught_exceptions()); } q = p; P("%d %d ", p == q, bool(p)); p = nullptr; try { std::rethrow_exception(q); } catch (std::exception& e) { P("%s ", e.what()); } q = std::make_exception_ptr(5); try { std::rethrow_exception(q); } catch (int i) { P("%d ", i); } struct A { ~A() { P("u%d ", std::uncaught_exceptions()); } }; try { A a; throw 1; } catch (...) { P("u%d\n", std::uncaught_exceptions()); } return 0; }
}

int main() {
    check("arrays", c_arrays::program, "local 1: +1 caught 1\n"
        "two 1: +1 caught 1\n"
        "new 1: +1 caught 1\n"
        "one 1: +1 caught 1\n"
        "H 1: +1 caught 1\n"
        "agg 1: +1 caught 1\n"
        "newH 1: +1 caught 1\n"
        "newHa 1: +1 caught 1\n"
        "new2 1: +1 caught 1\n"
        "local 2: +1 +2 -1 caught 2\n"
        "two 2: +1 +2 -1 caught 2\n"
        "new 2: +1 +2 -1 caught 2\n"
        "one 2: +1 -1 ok\n"
        "H 2: +1 +2 -1 caught 2\n"
        "agg 2: +1 +2 -1 caught 2\n"
        "newH 2: +1 +2 -1 caught 2\n"
        "newHa 2: +1 +2 -1 caught 2\n"
        "new2 2: +1 +2 -1 caught 2\n"
        "local 3: +1 +2 +3 -2 -1 caught 3\n"
        "two 3: +1 +2 +3 -2 -1 caught 3\n"
        "new 3: +1 +2 +3 -2 -1 caught 3\n"
        "one 3: +1 -1 ok\n"
        "H 3: +1 +2 +3 -2 -1 caught 3\n"
        "agg 3: +1 +2 +3 -2 -1 caught 3\n"
        "newH 3: +1 +2 +3 -2 -1 caught 3\n"
        "newHa 3: +1 +2 +3 -2 -1 caught 3\n"
        "new2 3: +1 +2 +3 -2 -1 caught 3\n"
        "local 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "two 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "new 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "one 4: +1 -1 ok\n"
        "H 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "agg 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "newH 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "newHa 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "new2 4: +1 +2 +3 +4 -3 -2 -1 caught 4\n"
        "local 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "two 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "new 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "one 5: +1 -1 ok\n"
        "H 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "agg 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "newH 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "newHa 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "new2 5: +1 +2 +3 +4 +5 -4 -3 -2 -1 caught 5\n"
        "local 6: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "two 6: +1 +2 +3 +4 +5 +6 -5 -4 -3 -2 -1 caught 6\n"
        "new 6: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "one 6: +1 -1 ok\n"
        "H 6: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "agg 6: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newH 6: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newHa 6: +1 +2 +3 +4 +5 +6 -5 -4 -3 -2 -1 caught 6\n"
        "new2 6: +1 +2 +3 +4 +5 +6 -5 -4 -3 -2 -1 caught 6\n"
        "local 7: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "two 7: +1 +2 +3 +4 +5 +6 -6 -5 -4 -3 -2 -1 ok\n"
        "new 7: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "one 7: +1 -1 ok\n"
        "H 7: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "agg 7: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newH 7: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newHa 7: +1 +2 +3 +4 +5 +6 +7 -6 -5 -4 -3 -2 -1 caught 7\n"
        "new2 7: +1 +2 +3 +4 +5 +6 -6 -5 -4 -3 -2 -1 ok\n"
        "local 8: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "two 8: +1 +2 +3 +4 +5 +6 -6 -5 -4 -3 -2 -1 ok\n"
        "new 8: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "one 8: +1 -1 ok\n"
        "H 8: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "agg 8: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newH 8: +1 +2 +3 +4 +5 -5 -4 -3 -2 -1 ok\n"
        "newHa 8: +1 +2 +3 +4 +5 +6 +7 +8 -7 -6 -5 -4 -3 -2 -1 caught 8\n"
        "new2 8: +1 +2 +3 +4 +5 +6 -6 -5 -4 -3 -2 -1 ok\n");
    check("bases", c_bases::program, "B1 caught 1\n"
        "B1 B2 ~B1 caught 2\n"
        "B1 B2 M ~B2:5 ~B1 caught 3\n"
        "B1 B2 M M ~M1 ~B2:5 ~B1 caught 4\n"
        "B1 B2 M M M ~M2 ~M1 ~B2:5 ~B1 caught 5\n"
        "B1 B2 M M M body ~M3 ~M2 ~M1 ~B2:5 ~B1 caught 6\n"
        "B1 B2 M M M body del ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 caught 7\n"
        "B1 B2 M M M body del Mc ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 caught 8\n"
        "B1 B2 M M M body del Mc Mc ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 caught 9\n"
        "B1 B2 M M M body del Mc Mc Mc ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 caught 10\n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n"
        "B1 B2 M M M body del Mc Mc Mc done~D ~M4 ~M3 ~M2 ~B2:5 ~B1 ~D ~M3 ~M2 ~M1 ~B2:5 ~B1 \n");
    check("hier", c_hier::program, "E:E \n"
        "F:F \n"
        "X3 G:G 3\n"
        "X9 other \n"
        "F*:G \n"
        "1.5 \n"
        "long 7 \n"
        "F*:0 \n"
        "other \n"
        "cE* 1 \n"
        "other \n"
        "other \n"
        "void* 8 \n"
        "13 \n");
    check("ptrref", c_ptrref::program, "1 1 c1 0 5 \n");
    check("flow", c_flow::program, "+0 +10 -10 -0 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 -1 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 -3 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 +23 -23 -3 +4 +14 -14 -4 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 +23 -23 -3 +4 +14 -14 -4 +5 +15 -15 -5 = 100\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 +23 -23 -3 +4 +14 -14 -4 +5 +15 -15 +25 -25 -5 = -5\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 +23 -23 -3 +4 +14 -14 -4 +5 +15 -15 +25 -25 -5 = -5\n"
        "+0 +10 -10 -0 +1 +11 -11 +21 -21 | -1 +2 +12 -12 -2 +3 +13 -13 +23 -23 -3 +4 +14 -14 -4 +5 +15 -15 +25 -25 -5 = -5\n");
    check("swtch", c_swtch::program, "-1 int 1\n"
        "-2 dbl two = 1\n"
        "two = 2\n"
        "A4 -4 = 3\n"
        "x5 -5 = 3\n"
        "-5 x5 -5 = 3\n"
        "x7 -5 -5 x5 -5 = 3\n"
        "x8 -5 = 8\n"
        "x9 -5 = 9\n");
    check("noexc", c_noexc::program, "0110 10 00 000 001 0010 00\n");
    check("funtry", c_funtry::program, "A1/7 int 1\n"
        "+7 -7 A2/7 dbl 2.5\n"
        "+7 +8 -8 -7 A3/7 int 3\n"
        "+7 +8 body f4 7 5~A -8 -7 \n"
        "+7 +8 body +3 -3 f5 8 5~A -8 -7 \n"
        "+7 +8 body +3 -3 3 7~A -8 -7 \n"
        "+7 +8 body +3 -3 3 5~A -8 -7 \n"
        "+7 +8 body +3 -3 3 5~A -8 -7 \n");
    check("stat", c_stat::program, "A e1 A e2 A 5 e9 5 e9 5 4 A 4 \n");
    check("cond", c_cond::program, "e0 A50 -50 z d p2 c e1 1 -1 2 i 1 b e2 2 -2 3 i 2 b 3 3 -3 4 i 3 b \n");
    check("dtorthrow", c_dtorthrow::program, "~4 ~3 ~1 Q7 e3 3 ~3 Q8 e3 ~W Q2 ~3 Q1 Q9 e3 \n");
    check("nested", c_nested::program, "+0 +100 -0 program100 -100 \n"
        "+1 +0 +100 -0 d1:100 -110 -1 \n"
        "+2 +1 +0 +100 -0 d1:100 -110 -1 -2 \n"
        "+3 +2 +1 +0 +100 -0 d1:100 -110 -1 -2 -3 \n"
        "+4 +3 +2 +1 +0 +100 -0 d1:100 -110 -1 -2 -3 -4 \n"
        "+5 +4 +3 +2 +1 +0 +100 -0 d1:100 -110 -1 -2 -3 -4 -5 \n");
    check("lambda", c_lambda::program, "2 -2 -2 e6 -2 3 -3\n"
        "-5 -1 ");
    check("big", c_big::program, "42 5 k 4 E1 F1 b1 3 1\n");
    check("many", c_many::program, "1800029994 0\n");
    check("ctorval", c_ctorval::program, "e1\n"
        "+1 -1 e2\n"
        "+1 +2 -2 -1 e-1\n"
        "+1 +2 c1 -1 -2 -1 e-2\n"
        "+1 +2 c1 c2 -2 -1 -2 -1 e20\n"
        "+1 +2 c1 c2 +20 -20 -2 -1 -2 -1 e21\n"
        "+1 +2 c1 c2 +20 +21 -21 -41 -2 -1 -2 -1 e8\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 -8 -41 -2 -1 -2 -1 e9\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 -9 -8 -41 -2 -1 -2 -1 e4\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 -4 -9 -8 -41 -2 -1 -2 -1 e5\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 -5 -4 -9 -8 -41 -2 -1 -2 -1 e-5\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 -5 -9 -8 -41 -2 -1 -2 -1 e1\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 +1 -1 -5 -9 -8 -41 -2 -1 -2 -1 e2\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 +1 +2 -2 -1 -5 -9 -8 -41 -2 -1 -2 -1 e4\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 +1 +2 +4 -4 -2 -1 -5 -9 -8 -41 -2 -1 -2 -1 e5\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 +1 +2 +4 +5 -5 -4 -2 -1 -5 -9 -8 -41 -2 -1 -2 -1 e-5\n"
        "+1 +2 c1 c2 +20 +21 -21 +8 +9 +4 +5 c5 -5 -4 +1 +2 +4 +5 c5 -5 -4 -5 -2 -1 41-5 -9 -8 -41 -2 -1 -2 -1 \n");
    check("long", c_long::program, "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 206\n"
        "+0 +1 -1 +14 -14 +15 -15 -0 = 22\n"
        "+0 +1 +2 -2 -1 +14 -14 +15 -15 -0 = 123\n"
        "+0 +1 +2 +3 -3 -2 -1 +14 -14 +15 -15 -0 = 324\n"
        "+0 +1 +2 +3 +4 -4 -3 -2 -1 +14 -14 +15 -15 -0 = 625\n"
        "+0 +1 +2 +3 +4 -4 -3 -2 -1 +14 -14 +15 -15 -0 = 1026\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 -3 -2 -1 +14 -14 +15 -15 -0 = 1527\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 -3 -2 -1 +14 -14 +15 -15 -0 = 3028\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 -3 -2 -1 +14 -14 +15 -15 -0 = 4629\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 -3 -2 -1 +14 -14 +15 -15 -0 = 2130\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 5431\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 -7 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 6432\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 7533\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 8734\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 -9 +12 -12 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 192\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 +11 -11 -9 +12 -12 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 14539\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 206\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +12 -12 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 224\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 206\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 14640\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +14 -14 +15 -15 -0 = 16541\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +15 -15 -0 out 21\n"
        "+0 +1 +2 +3 +4 -4 +50 -50 +51 -51 +52 -52 +6 +7 +8 -8 -7 +9 +10 -10 -9 +13 -13 -6 -3 -2 -1 +15 -15 -0 = 206\n");
    check("regs", c_regs::program, "-1814370669 1557 225\n");
    check("tmpl", c_tmpl::program, "int1 alive 0\n"
        "int4 alive 0\n"
        "int7 alive 0\n"
        "int10 alive 0\n"
        "int13 alive 0\n"
        "int16 alive 0\n"
        "int19 alive 0\n"
        "int22 alive 0\n"
        "int25 alive 0\n"
        "int28 alive 0\n"
        "int31 alive 0\n"
        "int34 alive 0\n"
        "int37 alive 0\n");
    check("virt", c_virt::program, "cD N6c_virt1DE ~D ~B bad_cast bad_typeid \n"
        "~D ~B ");
    check("loops", c_loops::program, "-0 0 -0 -1 1 -1 -2 2 -2 -3 3 -3 -4 -4 | -0 -1 -2 -3 -4 | -3 -4 -4 e5 sw -4 if\n");
    check("refparam", c_refparam::program, "+1 c2 c3 -3 -2 +3 c4 -4 -3 c2 c3 -3 -2 i +4 c5 -4 w5 -5 +5 c6 -5 w6 -6 +6 c7 c7 -7 -6 A7 -7 +8 +9 c10 -9 10 8 -10 \n"
        "-8 -1 ");
    check("lib", c_lib::program, "logic:far ex:far St12out_of_range \n"
        "My4:my text \n"
        "rt:over \n"
        "std::bad_alloc \n"
        "ex:std::exception St9exception \n"
        "std::bad_array_new_length \n"
        "std::bad_array_new_length \n"
        "std::bad_alloc \n"
        "1 \n"
        "logic:b ex:b St16invalid_argument \n"
        "Q1\n");
    check("eptr", c_eptr::program, "1 0 1 1 kept 5 u1 u0\n");
    check_end("term1", c_term1::program, 134, "a ");
    check_end("term2", c_term2::program, 134, "a ");
    check_end("term3", c_term3::program, 134, "a ");
    check_end("term4", c_term4::program, 134, "a ");
    check_end("term5", c_term5::program, 134, "in ");
    check_end("term7", c_term7::program, 134, "a ");
    check_end("handler", c_handler::program, 768, "handler 42\n");
    if (!failed) printf("all 31 programs with exceptions right\n");
    return failed != 0;
}
