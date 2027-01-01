// ERROR: this is not a register that an asm statement or a register variable can have here
int f(int a) { register int b __asm__("rax") = a; __asm__("add %0, %0, 1" : "+r"(b)); return b; }
