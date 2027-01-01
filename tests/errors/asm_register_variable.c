// ERROR: this is not a register that an asm statement or a register variable can have here
int f(int a) { register int b __asm__("zzz") = a; __asm__("nop" : "+r"(b)); return b; }
