// __attribute__((constructor)) and ((destructor)), with and without a priority
#include <stdio.h>
#include <unistd.h>

static int n, ends;
__attribute__((constructor)) static void a(void) { n |= 1; }
static void __attribute__((constructor(200))) b(void) { n = n * 16 + 2; }
static void c(void) __attribute__((__constructor__(150)));
static void c(void) { n = n * 16 + 4; }
void __attribute__((constructor)) d(void) { n |= 8; }
extern void e(void) __attribute__((constructor));
void e(void) { n |= 0x1000; }
static __attribute__((destructor)) void y(void) { ends = ends * 16 + 1; }
__attribute__((destructor(130))) static void z(void) { if (ends != 1) { puts("constructor: destructors failed"); fflush(stdout); _exit(1); } }

int main(void) {
    if (n != 0x104b) { printf("constructor: %x\n", n); return 1; }
    puts("constructor: passed");
    return 0;
}
