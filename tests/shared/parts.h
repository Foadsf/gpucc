// What many files share: gpucc compiles such a header once for all of them. Names in it are kept as places in its text.
#ifndef PARTS_H
#define PARTS_H
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
struct inner { int pid, tgid; };
struct outer { struct { struct inner common; } fields; wchar_t name[8]; };
#define pid fields.common.pid
typedef int (*part_fn)(int);
static inline long registers(long a, long b, long c) {
#if defined(__x86_64__) && !defined(NO_ASM)
    unsigned long r;
    register long r10 __asm__("r10") = a;
    register long r8 __asm__("r8") = b;
    register long r9 __asm__("r9") = c;
    __asm__("leaq (%%r8,%%r10,4),%0; leaq (%0,%%r9,8),%0" : "=&a"(r) : "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11");
    return r;
#else
    return a * 4 + b + c * 8;
#endif
}
static inline int member(struct outer* o, int v) { o->pid = v; return o->pid + o->fields.common.tgid; }
static inline const wchar_t* wide(int i) { static const wchar_t* const t[] = {L"é", L"two"}; return t[i & 1]; }
static inline int choose(int v) { switch (v & 3) { case 0: return 1; if (0) { case 1: return '\377'; } case 2: { static int calls; return ++calls; } } return 7; }
static int in_section __attribute__((section("shared_data"))) = 5;
extern int renamed(int) __asm__("the_real_name");
#endif
