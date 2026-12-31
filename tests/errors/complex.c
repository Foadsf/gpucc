// ERROR: complex.c:5: error: in function 'f': gpucc has no complex numbers yet
double _Complex csqrt(double _Complex);  // headers may do this
double cabs(double _Complex), (*pointer)(void);
int f(void) {
    double _Complex z = 3;
    return (int)cabs(z);
}
