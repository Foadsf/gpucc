#define CL_TARGET_OPENCL_VERSION 120
#include <CL/cl.h>
#include "check.h"

static const char *SOURCE =
    "kernel void axpy(global const float *restrict x, global float *restrict y, float a) {\n"
    "    size_t i = get_global_id(0);\n"
    "    y[i] = a * x[i] + y[i];\n"
    "}\n";

static float x[N], y[N];
static int answered;
static void CL_CALLBACK on_complete(cl_event e, cl_int status, void *data) { answered += status == CL_COMPLETE && *(int *)data == 42; }

static int run(cl_device_id device) {
    char name[256] = "", version[256] = "";
    cl_int e;
    clGetDeviceInfo(device, CL_DEVICE_NAME, sizeof name, name, NULL);
    clGetDeviceInfo(device, CL_DEVICE_VERSION, sizeof version, version, NULL);
    for (int i = 0; i < N; i++) { x[i] = x_at(i); y[i] = y_at(i); }
    cl_context context = clCreateContext(NULL, 1, &device, NULL, NULL, &e); DO(e);
    cl_command_queue queue = clCreateCommandQueue(context, device, CL_QUEUE_PROFILING_ENABLE, &e); DO(e);
    cl_mem mx = clCreateBuffer(context, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR, sizeof x, x, &e); DO(e);
    cl_mem my = clCreateBuffer(context, CL_MEM_READ_WRITE | CL_MEM_COPY_HOST_PTR, sizeof y, y, &e); DO(e);
    cl_program program = clCreateProgramWithSource(context, 1, &SOURCE, NULL, &e); DO(e);
    if (clBuildProgram(program, 1, &device, "-cl-std=CL1.2", NULL, NULL)) {
        char log[4000] = "";
        clGetProgramBuildInfo(program, device, CL_PROGRAM_BUILD_LOG, sizeof log, log, NULL);
        fprintf(stderr, "%s: %s\n", name, log);
        return 1;
    }
    cl_kernel kernel = clCreateKernel(program, "axpy", &e); DO(e);
    DO(clSetKernelArg(kernel, 0, sizeof mx, &mx)); DO(clSetKernelArg(kernel, 1, sizeof my, &my)); DO(clSetKernelArg(kernel, 2, sizeof A, &A));
    const size_t size = N;
    int data = 42;
    cl_event done;
    DO(clEnqueueNDRangeKernel(queue, kernel, 1, NULL, &size, NULL, 0, NULL, &done));
    DO(clSetEventCallback(done, CL_COMPLETE, on_complete, &data));
    DO(clEnqueueReadBuffer(queue, my, CL_TRUE, 0, sizeof y, y, 1, &done, NULL));
    DO(clFinish(queue));
    DO(clReleaseEvent(done)); DO(clReleaseKernel(kernel)); DO(clReleaseProgram(program));
    DO(clReleaseMemObject(mx)); DO(clReleaseMemObject(my)); DO(clReleaseCommandQueue(queue)); DO(clReleaseContext(context));
    char what[600];
    snprintf(what, sizeof what, "%s (%s)", name, version);
    return check("OpenCL", what, y);
}

int main(void) {
    cl_platform_id platforms[8];
    cl_uint platform_count = 0, devices_seen = 0;
    int bad = 0;
    if (clGetPlatformIDs(8, platforms, &platform_count) || !platform_count) { puts("OpenCL: no platform"); return NO_DEVICE; }
    for (cl_uint p = 0; p < platform_count && p < 8; p++) {
        cl_device_id devices[8];
        cl_uint n = 0;
        if (clGetDeviceIDs(platforms[p], CL_DEVICE_TYPE_ALL, 8, devices, &n)) continue;
        for (cl_uint d = 0; d < n && d < 8; d++, devices_seen++) bad |= run(devices[d]);
    }
    if (!devices_seen) { puts("OpenCL: no device"); return NO_DEVICE; }
    return bad;
}
