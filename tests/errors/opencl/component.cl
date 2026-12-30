// ERROR: no such member
// TARGET: opencl
kernel void f(global float2 *o) { o[0].z = 1; }
