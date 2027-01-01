// ERROR: this is not a register that an asm statement or a register variable can have here
int f(int a) { __asm__("nop" : "+r"(a) : : "x7"); return a; }
