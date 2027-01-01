// ERROR: asm statements with instructions are not supported for AArch64 yet
__asm__(".globl g\ng:");
int f(void) { return 0; }
