// ERROR: b .Lnone
int f(void) { __asm__("b .Lnone"); return 0; }
