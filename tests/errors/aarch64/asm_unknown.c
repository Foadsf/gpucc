// ERROR: asm in the function f: gpucc's assembler does not know: frob x0
int f(int a) { __asm__ volatile("frob %0" : "+r"(a)); return a; }
