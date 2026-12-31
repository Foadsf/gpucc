// ERROR: error.c:3: error: #error not for this machine
#if 1
#error not for this machine
#endif
int main(void) { return 0; }
