// ERROR: it has more than 8 bytes
int f(__int128 a) { __asm__("nop" : : "r"(a)); return 0; }
