// ERROR: a number is out of range: add x0, x0, #5000000
int f(int a) { __asm__ volatile("add %0, %0, #5000000" : "+r"(a)); return a; }
