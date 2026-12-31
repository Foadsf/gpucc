// ERROR: vectors of 2, 3 and 4 components only
// TARGET: opengl
kernel void f(global float *a) { float8 v = 1; a[0] = v.s7; }
