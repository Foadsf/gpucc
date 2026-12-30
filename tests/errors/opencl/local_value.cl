// ERROR: a local variable has no initial value
// TARGET: opencl
kernel void f(global int *o) { local int x = 1; o[0] = x; }
