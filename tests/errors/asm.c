// ERROR: too many asm statements outside functions
#define A4(x) x x x x
#define A256(x) A4(A4(A4(A4(x))))
A256(A4(A4(asm(".text");)))
asm(".text");
int main(void) { return 0; }
