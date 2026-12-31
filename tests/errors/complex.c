// ERROR: complex.c:4: error: in function 'f': gpucc has no complex integers, only complex floating-point numbers
double _Complex csqrt(double _Complex);
int f(void) {
    int _Complex z = 3;
    return __real__ z;
}
