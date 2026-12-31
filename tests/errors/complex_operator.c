// ERROR: complex_operator.c:2: error: in function 'f': this operator does not take operands of these types
double f(int a, double _Complex z) { return z % a; }
