// Compiled by another compiler and linked with gpucc's own C++ runtime (include/support/cxx.cpp, unwind.c, types.c), this
// prints the same as with that compiler's. It uses what gpucc's front end does not know yet, such as virtual base classes
// and pointers to members. It ends with 3, from its terminate handler.
#include <cstdio>
#include <cstdlib>
#include <exception>
#include <typeinfo>
#include <new>
#include <cxxabi.h>
#include <pthread.h>
#include <unistd.h>
struct V { virtual ~V() {} int v = 1; };
struct A : virtual V { int a = 2; }; struct B : virtual V { int b = 3; };
struct D : A, B { int d = 4; };
struct P { virtual ~P() {} int p = 5; }; struct Q { virtual ~Q() {} int q = 6; };
struct R : P, private Q { }; struct T : P, Q { }; struct U1 : P { }; struct U2 : P { }; struct W : U1, U2, Q { };
struct Lone { int x = 9; };
static int live;
struct Count { int n; Count(int n) : n(n) { live++; } Count(const Count& o) : n(o.n) { live++; } ~Count() { live--; } };
template<class C, class X> const char* got(X x) { try { throw x; } catch (C) { return "yes"; } catch (...) { return "no"; } }
template<class C, class X> const char* got_ref(X x) { try { throw x; } catch (C&) { return "yes"; } catch (...) { return "no"; } }
#define G(C, x) printf("%s <- %s: %s\n", #C, #x, got<C>(x))
void f() { } void fn() noexcept { }
int deep(int n) { Count c(n); if (!n) throw Count(77); try { return deep(n - 1) + c.n; } catch (int) { return 0; } }
extern "C" int by(const void* a, const void* b) { if (*(int*)a == 3 || *(int*)b == 3) throw "in qsort"; return *(int*)a - *(int*)b; }
void* thread(void*) { try { try { deep(20); } catch (Count& c) { printf("thread %d live %d\n", c.n, live); throw; } } catch (const Count& c) { printf("again %d\n", c.n); } return nullptr; }
struct Tls { int n; Tls(int n) : n(n) { } ~Tls() { printf("~Tls %d\n", n); } };
thread_local Tls tls(5);
void* use_tls(void*) { tls.n = 6; return nullptr; }
int slow() { static int calls; if (calls++ < 2) throw calls; return 42; }
int guarded() { static int v = slow(); return v; }
static int made, waited;
int once() { usleep(20000); if (__atomic_fetch_add(&made, 1, __ATOMIC_RELAXED) == 0) throw 1; return 8; }
void* race(void*) {   // the first thread that gets in throws, a second one makes the value, all others wait for it
    for (int k = 0; k < 2; k++) try { static int v = once(); __atomic_fetch_add(&waited, v, __ATOMIC_RELAXED); } catch (int) { k--; }
    return nullptr;
}
struct Big { char c[3000]; };
int main() {
    D d; V* v = &d; A* a = &d; B* b = &d;
    printf("%d %d %d %d\n", dynamic_cast<D*>(v) == &d, dynamic_cast<B*>(a) == b, dynamic_cast<void*>(b) == &d, dynamic_cast<P*>(v) == nullptr);
    try { throw d; } catch (V& x) { printf("virtual base %d\n", x.v); }
    try { throw &d; } catch (V* x) { printf("%d\n", x == v); }
    try { throw (D*)nullptr; } catch (V* x) { printf("null %d\n", x == nullptr); }
    R r; T t; W w;
    P* p = &r; printf("private %d\n", dynamic_cast<Q*>(p) == nullptr); p = &t; printf("cross %d\n", dynamic_cast<Q*>(p) == &t);
    Q* q = &w; printf("ambiguous %d\n", dynamic_cast<P*>(q) == nullptr); printf("side %d\n", dynamic_cast<U1*>(q) == &w); p = (U2*)&w; printf("down %d %d\n", dynamic_cast<U2*>(p) == &w, dynamic_cast<U1*>(p) == &w);
    try { (void)dynamic_cast<Q&>(*(P*)&r); } catch (std::bad_cast& e) { puts(e.what()); }
    try { V* n = nullptr; puts(typeid(*n).name()); } catch (std::exception& e) { puts(e.what()); }
    int i = 0, *ip = &i, **ipp = &ip; const int* cip = &i; D *dp = &d, **dpp = &dp;
    G(const int*, ip); G(int*, cip); G(void*, ip); G(const void*, cip); G(void*, cip); G(const int* const*, ipp); G(const int**, ipp); G(int*, nullptr); G(void**, ipp); G(V**, dpp); G(void*, f);
    G(int D::*, &D::d); G(int V::*, &V::v); G(int A::*, &A::a); G(const int A::*, &A::a); G(int D::*, nullptr); G(void (D::*)(), nullptr);
    G(void (*)(), fn); G(void (*)() noexcept, fn); G(void (*)() noexcept, f); G(long, 1); G(Q, W()); G(P, W()); G(P, T()); G(Q, R()); G(Lone, Lone()); G(std::nullptr_t, nullptr);
    pthread_t h; for (int k = 0; k < 2; k++) { pthread_create(&h, 0, thread, 0); pthread_join(h, 0); } printf("live %d\n", live);
    tls.n = 7; pthread_create(&h, 0, use_tls, 0); pthread_join(h, 0);
    for (int k = 0; k < 4; k++) try { printf("guard %d\n", guarded()); } catch (int n) { printf("guard threw %d\n", n); }
    pthread_t hs[8]; for (pthread_t& t : hs) pthread_create(&t, 0, race, 0); for (pthread_t& t : hs) pthread_join(t, 0); printf("race %d %d\n", made, waited);
    std::exception_ptr e; try { throw Count(5); } catch (...) { e = std::current_exception(); }
    for (int k = 0; k < 2; k++) try { std::rethrow_exception(e); } catch (Count& c) { printf("ptr %d live %d uncaught %d\n", c.n, live, std::uncaught_exceptions()); }
    std::exception_ptr e2 = e; e = nullptr; printf("live %d\n", live); e2 = nullptr; printf("live %d\n", live);
    e = std::make_exception_ptr(12); try { std::rethrow_exception(e); } catch (int n) { printf("made %d\n", n); }
    try { throw Big(); } catch (Big&) { puts("big"); }
    try { volatile size_t n = (size_t)-1 / 4; new char[n]; } catch (std::bad_alloc& x) { puts(x.what()); }
    try { volatile int n = -1; new int[n]; } catch (std::bad_alloc& x) { puts(x.what()); }
    void* al = ::operator new(100, std::align_val_t(256)); printf("aligned %d\n", (int)((size_t)al % 256)); ::operator delete(al, std::align_val_t(256));
    printf("%d %d\n", typeid(d) == typeid(*v), abi::__cxa_current_exception_type() == nullptr);
    try { try { throw 1; } catch (int) { try { throw 2.5; } catch (double x) { printf("nested %g\n", x); } throw; } } catch (int n) { printf("outer %d\n", n); }
    std::set_terminate([] { try { throw; } catch (std::exception& x) { printf("terminate: %s\n", x.what()); fflush(stdout); _Exit(3); } });
    [&]() noexcept { Count c(1); throw std::bad_cast(); }();
}
