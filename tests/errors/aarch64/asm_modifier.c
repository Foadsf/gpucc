// ERROR: asks for it in an unknown form
int f(int a) { __asm__("mov %k0, %0" : "+r"(a)); return a; }
