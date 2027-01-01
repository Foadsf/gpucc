// ERROR: asm outside of functions: gpucc's assembler does not know: frob x1
__asm__(".globl g\ng:\tfrob x1");
int f(void) { return 0; }
