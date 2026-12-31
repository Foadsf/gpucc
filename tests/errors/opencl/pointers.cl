// ERROR: Vulkan and OpenGL have no real pointers
// TARGET: vulkan
kernel void f(global int *a, global int *b, int n) { global int *p = n ? a : b; p[0] = 1; }
