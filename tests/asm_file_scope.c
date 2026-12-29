// asm outside functions: more than 64 statements, and one without any symbol
#include <stdio.h>
#define A4(x) x x x x
asm(".text");
A4(A4(A4(A4(asm(".data\n .long 1\n .text");))))
asm(".data\n.globl last\nlast: .long 42\n.text");
extern int last;
int main(void) {
    if (last != 42) { printf("asm: last is %d\n", last); return 1; }
    printf("asm: passed\n");
}
