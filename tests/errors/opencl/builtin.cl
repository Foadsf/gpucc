// ERROR: no function, or no built-in function that gpucc knows for this target: 'printt'
// TARGET: opencl
kernel void f(global int *o) { o[0] = printt(1); }
