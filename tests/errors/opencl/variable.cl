// ERROR: a variable outside of functions has to be constant
// TARGET: opencl
int counter;
kernel void f(global int *o) { o[0] = counter++; }
