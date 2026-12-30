// ERROR: OpenCL C has no recursion
// TARGET: opencl
int g(int n);
int f(int n) { return n ? g(n - 1) : 0; }
int g(int n) { return f(n); }
kernel void k(global int *o) { o[0] = f(3); }
