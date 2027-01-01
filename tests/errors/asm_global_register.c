// ERROR: this is not a register that an asm statement or a register variable can have here
register long r __asm__("r12");
long f(void) { return r; }
