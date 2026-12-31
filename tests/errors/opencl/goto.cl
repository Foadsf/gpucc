// ERROR: OpenCL C has no goto here
// TARGET: opencl
kernel void f(global int *o) { again: if (o[0]++ < 3) goto again; }
