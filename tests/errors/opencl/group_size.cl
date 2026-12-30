// ERROR: either all kernels have reqd_work_group_size or none
// TARGET: vulkan
kernel __attribute__((reqd_work_group_size(8, 1, 1))) void f(global int *a) { a[0] = 1; }
kernel void g(global int *a) { a[0] = get_local_size(0); }
