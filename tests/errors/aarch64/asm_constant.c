// ERROR: an asm operand is not a constant that its constraint allows
int f(int a) { __asm__("add %0, %0, %1" : "+r"(a) : "I"(5000)); return a; }
