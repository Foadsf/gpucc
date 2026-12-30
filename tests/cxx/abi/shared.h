// Functions that both files have: a pointer to one has to be the same in both.
#pragma once
#include <stdint.h>
namespace shared {
struct SA { int x; template<class T> int m(T t, SA* a, const SA& b) { return x + (int)t + a->x + b.x; } template<int N> static SA* sm(SA* a, SA** b) { return a + N * 0 + (b != 0) * 0; } };
struct Nine { int v[9]; };
enum E1 { e1 }; enum class E2 : uint8_t { a };
namespace ns { struct P { int a; }; template<class T, class U> T two(T a, U b, T* c, U* d, P e, P* f) { return a + (T)b + *c + (T)*d + e.a + f->a; } namespace in { template<bool B> P flag(P a, const P* b, P*** c) { return B ? a : *b; } } }
template<bool X, bool Y> void kern(Nine a, Nine b, SA* c, const SA* d, unsigned const* e, unsigned* f, unsigned g) { *f = a.v[0] + b.v[0] + c->x + d->x + *e + g + X + Y; }
template<class T> T same(T a, T* b, const T* c, T& d, const T& e, T&& f, const T* const* g) { return a + *b + *c + d + e + f + **g; }
template<class R, class T> R fp(R (*f)(T, T*), T a, void (*g)(const T&)) { return f(a, &a); }
template<unsigned long N, int M, char C, E2 E> unsigned long nums(unsigned long a) { return a + N + M + C + (int)E; }
template<class T> long long basic(bool a, char b, signed char c, unsigned char d, short e, unsigned short f, long g, unsigned long h, long long i, unsigned long long j, float k, double l, wchar_t m, T n, void* o, const void* p, const volatile int* q) { return 0; }
inline int ordinary(SA* a, SA* b, ns::P* c, ns::P d) { return a->x + b->x + c->a + d.a; }
}  // namespace shared
#define SHARED_FUNCTIONS { \
    (const void*)&kern<false, false>, (const void*)&kern<true, false>, (const void*)&same<int>, (const void*)&same<double>, (const void*)&ns::two<int, char>, (const void*)&ns::two<long, long>, \
    (const void*)&ns::in::flag<true>, (const void*)&SA::sm<3>, (const void*)&SA::sm<-3>, (const void*)&nums<5ul, -7, 'x', E2::a>, (const void*)&basic<ns::P*>, (const void*)&basic<const Nine*>, (const void*)&ordinary, \
    (const void*)&fp<int, long>}
extern const void* const shared_functions[];
extern const int shared_count;
