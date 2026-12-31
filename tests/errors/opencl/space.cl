// ERROR: wrong address space
// TARGET: opencl
kernel void f(global int *o) { int *p = o; *p = 1; }
