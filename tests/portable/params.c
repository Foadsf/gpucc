/* Parameter lists inside parameter lists: inner ones must keep their types. */
#include <stdio.h>
typedef double (*op)(double (*)(float, double), float, long);
static double mul(float a, double b) { return a * b; }
static double apply(double (*f)(float, double), float a, long b) { return f(a, b); }
static double twice(double (*g)(double (*)(float, double), float, long), double (*f)(float, double), float a, long b)
{
    return g(f, a, b) + g(f, a, b);
}
int main(void)
{
    op o = apply;
    double r = twice(o, mul, 1.5f, 4) + o(mul, 2.0f, 3);
    if (r != 18.0) { printf("params: %f\n", r); return 1; }
    puts("params: passed");
    return 0;
}
