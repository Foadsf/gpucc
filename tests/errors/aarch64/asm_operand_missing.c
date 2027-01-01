// ERROR: names an operand that it does not have
int f(int a) { __asm__("mov %5, %0" : "+r"(a)); return a; }
