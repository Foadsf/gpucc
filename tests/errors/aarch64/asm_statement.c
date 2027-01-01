// ERROR: asm statements with instructions are not supported for AArch64 yet
int f(int a) { __asm__("" : "+r"(a)); __asm__ volatile("nop"); return a; }
