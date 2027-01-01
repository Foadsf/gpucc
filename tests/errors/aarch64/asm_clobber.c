// ERROR: this is not a register that an asm statement or a register variable can have here
int f(int a) { __asm__("add %0, %0, 1" : "+r"(a) : : "eax"); return a; }
