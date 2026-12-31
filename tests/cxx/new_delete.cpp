// operator new and operator delete of a program, of a class and with arguments, when a constructor throws; the result is that of g++
#include <new>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char out[4096];
static int used;
static void P(const char* format, ...) { va_list a; va_start(a, format); used += vsnprintf(out + used, sizeof out - used, format, a); va_end(a); }

int live; void* operator new(size_t n) { live++; P("new%d ", (int)n); return malloc(n); } void operator delete(void* p) noexcept { live--; P("del "); free(p); } void operator delete(void* p, size_t n) noexcept { live--; P("del%d ", (int)n); free(p); }
struct Pool { int id; }; void* operator new(size_t n, Pool& p, int k) { P("pool%d,%d ", p.id, k); return malloc(n); } void operator delete(void* q, Pool& p, int k) { P("unpool%d,%d ", p.id, k); free(q); }
struct A { int x; A(int x) : x(x) { if (x < 0) throw x; } ~A() { P("~%d ", x); } }; struct C { int c; C(int c) : c(c) { if (c < 0) throw c; } static void* operator new(size_t n) { P("Cnew "); return malloc(n); } static void operator delete(void* p) { P("Cdel "); free(p); } };
int main() { char buf[64]; Pool pool{3}; int k = 1; for (int s = -1; s < 2; s += 2) { 
        try { A* a = new A(s * 5); delete a; } catch (int e) { P("e%d ", e); } 
        try { A* a = new (buf) A(s * 6); a->~A(); } catch (int e) { P("e%d ", e); } 
        try { A* a = new (pool, ++k) A(s * 7); a->~A(); operator delete(a, pool, 0); } catch (int e) { P("e%d ", e); } 
        try { C* c = new C(s); delete c; } catch (int e) { P("e%d ", e); } }
    P("live %d\n", live);
    const char* right = "new4 del4 e-5 e-6 pool3,2 unpool3,2 e-7 Cnew Cdel e-1 new4 ~5 del4 ~6 pool3,3 ~7 unpool3,0 Cnew Cdel live 0\n";
    if (strcmp(out, right)) { printf("%s\nand not\n%s\n", out, right); return 1; }
    puts("new and delete right");
}
