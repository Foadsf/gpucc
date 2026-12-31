// ERROR: x87
long double f(long double x) { __asm__("fsqrt" : "+t"(x)); return x; }
