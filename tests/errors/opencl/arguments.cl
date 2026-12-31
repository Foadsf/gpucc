// ERROR: wrong number or type of arguments for
// TARGET: opencl
kernel void f(global float *o) { o[0] = sqrt(o[0], 2.0f); }
