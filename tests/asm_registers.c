// Operands of asm statements in vector registers and in registers that a declaration names
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

static double fa(double x) { double t; __asm__("pcmpeqd %0, %0" : "=x"(t)); __asm__("psrlq $1, %0" : "+x"(t)); __asm__("andps %1, %0" : "+x"(x) : "x"(t)); return x; }
static float faf(float x) { float t; __asm__("pcmpeqd %0, %0" : "=x"(t)); __asm__("psrld $1, %0" : "+x"(t)); __asm__("andps %1, %0" : "+x"(x) : "x"(t)); return x; }
static long long ll(double x) { long long r; __asm__("cvtsd2si %1, %0" : "=r"(r) : "x"(x)); return r; }
static long lf(float x) { long r; __asm__("cvtss2si %1, %0" : "=r"(r) : "x"(x)); return r; }
static double sq(double x) { __asm__("sqrtsd %1, %0" : "=x"(x) : "x"(x)); return x; }
static float sf(float x) { __asm__("sqrtss %1, %0" : "=x"(x) : "x"(x)); return x; }
static double tied(double a, double b) { double r; __asm__("addsd %2, %0" : "=x"(r) : "0"(a), "x"(b) : "xmm0", "xmm1"); return r; }
static unsigned long bits(double d) { unsigned long r; __asm__("mov %1, %0" : "=r"(r) : "r"(d)); return r; }
static double rw(double d) { __asm__("btc $63, %0" : "+r"(d)); return d; }
static double mem(double d) { double r; __asm__("movsd %1, %0" : "=x"(r) : "m"(d)); __asm__("addsd %1, %0" : "+x"(r) : "xm"(d)); return r; }
static double many(double a, double b, double c, double d, float e, int i) {
    double r = 1;
    __asm__("addsd %1, %0; mulsd %2, %0; subsd %3, %0; divsd %4, %0; cvtss2sd %5, %%xmm15; addsd %%xmm15, %0; cvtsi2sd %6, %%xmm15; addsd %%xmm15, %0"
            : "+&x"(r) : "x"(a), "x"(b), "x"(c), "x"(d), "x"(e), "r"(i) : "xmm15");
    return r;
}
static int mv(int v) { int r; float q; __asm__("movd %1, %0" : "=x"(q) : "r"(v)); __asm__("movd %x1, %0" : "=r"(r) : "x"(q)); return r; }

// As in a system call
static inline long six(long a, long b, long c, long d, long e, long f) {
    unsigned long r;
    register long r10 __asm__("r10") = d;
    register long r8 __asm__("r8") = e;
    register long r9 __asm__("r9") = f;
    __asm__("movq %%r10,%0; shlq $8,%0; orq %%r8,%0; shlq $8,%0; orq %%r9,%0; shlq $8,%0; orq %%rdi,%0; shlq $8,%0; orq %%rsi,%0; shlq $8,%0; orq %%rdx,%0"
            : "=&a"(r) : "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
    return r;
}
static long later(long d) { register long r10 __asm__("r10"); r10 = d; long r; __asm__("movq %%r10,%0" : "=a"(r) : "r"(r10)); return r; }
static long two(long d, long e) { register long q asm("r8") = d, z asm("%r9") = e; long r; __asm__("leaq (%%r8,%%r9,2),%0" : "=a"(r) : "r"(q), "r"(z)); return r; }
static long out(void) { register long x __asm__("r12"); __asm__("movq $77,%%r12" : "=r"(x)); return x; }
static double named(double d) { register double a __asm__("xmm9") = d; register double b __asm__("xmm3"); __asm__("movapd %%xmm9, %%xmm3; addsd %%xmm3, %%xmm3" : "=x"(b) : "x"(a)); return b + a; }
// A name for a part of a register means all of it.
static int parts(int a, int b) {
    __asm__ volatile("movb $0, %%sil; movb $0, %%dil; movb $0, %%r8b; movw $0, %%r9w; movb $0, %%ah" : : "r"(a), "r"(b) : "sil", "dil", "r8", "r9", "ah", "cc", "st", "st(1)", "mm0", "ymm1", "flags");
    return a + b;
}

// Who jumps out of an asm statement finds its outputs stored, and the registers that a function has to keep as they were.
__attribute__((noinline, used)) int jumps(int a, int b) {
    __asm__ goto("mov $5, %%rbx; mov $5, %%r12; mov $6, %%r15; add $10, %0; test %1, %1; jz %l[out]; add $1, %0" : "+r"(a) : "r"(b) : "rbx", "r12", "r15", "cc" : out);
    return a * 2;
out:
    return a + 100;
}
static long kept(int b) {
    long r;
    __asm__ volatile("sub $128, %%rsp; mov $77, %%rbx; mov $2, %%r12; mov $3, %%r15; mov $3, %%edi; mov %1, %%esi; call jumps; cltq; imul $1000, %%rax; add %%rbx, %%rax; add %%r12, %%rax; add %%r15, %%rax; add $128, %%rsp"
                     : "=&a"(r) : "r"(b) : "rcx", "rdx", "rsi", "rdi", "r8", "r9", "r10", "r11", "rbx", "r12", "r15", "memory", "cc");
    return r;
}

int main(void) {
    double arr[3] = {1, 2, 3};
    int i = 1;
    __asm__("mulsd %1, %0" : "+x"(arr[i++]) : "x"(arr[2] + 1));
    CHECK(fa(-2.5) == 2.5 && faf(-3.5f) == 3.5f && ll(2.6) == 3 && lf(-7.4f) == -7 && sq(6.25) == 2.5 && sf(9) == 3 && tied(1, 2) == 3);
    CHECK(bits(1.5) == 0x3ff8000000000000 && rw(4) == -4 && mem(1.25) == 2.5 && many(1, 2, 3, 4, 5, 6) == 11.25 && mv(77) == 77 && arr[1] == 8 && i == 2);
    CHECK(six(1, 2, 3, 4, 5, 6) == 0x40506010203 && later(9) == 9 && two(3, 4) == 11 && out() == 77);
    CHECK(named(2.5) == 7.5 && parts(3, 4) == 7);
    CHECK(kept(1) == 28082 && kept(0) == 113082);
    if (failures) { printf("%d failures\n", failures); return 1; }
    puts("ok: registers of asm operands");
    return 0;
}
