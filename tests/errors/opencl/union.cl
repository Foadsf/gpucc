// ERROR: for Vulkan and OpenGL also no unions
// TARGET: vulkan
typedef union { int i; float f; } U;
kernel void f(global int *a) { U u; u.f = 1; a[0] = u.i; }
