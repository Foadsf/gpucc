// ERROR: a kernel returns void
// TARGET: opencl
kernel int f(global int *o) { return o[0]; }
