// ERROR: this conversion inside braces loses information
int f(double d) { int a[1] = {d}; return a[0]; }
