/* The part of OpenCL 2.1 that gpucc uses, loaded at run time: the executable starts without OpenCL,
 * and building it needs neither Khronos' headers nor an import library. */
#ifndef GPUCC_CL_DYN_H
#define GPUCC_CL_DYN_H
#include <stddef.h>
#include <stdint.h>
#if defined(_WIN32)
#include <windows.h>
#define CL_CALL __stdcall
#else
#include <dlfcn.h>
#define CL_CALL
#endif

typedef int32_t cl_int;
typedef uint32_t cl_uint, cl_bool;
typedef uint64_t cl_ulong, cl_bitfield, cl_device_type;
typedef struct cl_platform_s *cl_platform_id;
typedef struct cl_device_s *cl_device_id;
typedef struct cl_context_s *cl_context;
typedef struct cl_queue_s *cl_command_queue;
typedef struct cl_mem_s *cl_mem;
typedef struct cl_program_s *cl_program;
typedef struct cl_kernel_s *cl_kernel;
typedef struct cl_event_s *cl_event;

#define CL_SUCCESS 0
#define CL_TRUE 1
#define CL_FALSE 0
#define CL_DEVICE_TYPE_GPU ((cl_device_type)4)
#define CL_DEVICE_TYPE_ALL ((cl_device_type)0xFFFFFFFF)
#define CL_DEVICE_MAX_WORK_GROUP_SIZE 0x1004
#define CL_DEVICE_NAME 0x102B
#define CL_DEVICE_IL_VERSION 0x105B
#define CL_MEM_READ_WRITE ((cl_bitfield)1)
#define CL_PROGRAM_BUILD_LOG 0x1183
#define CL_KERNEL_WORK_GROUP_SIZE 0x11B0

#define CL_FUNCTIONS(X) \
    X(cl_int, clGetPlatformIDs, (cl_uint, cl_platform_id *, cl_uint *)) \
    X(cl_int, clGetDeviceIDs, (cl_platform_id, cl_device_type, cl_uint, cl_device_id *, cl_uint *)) \
    X(cl_int, clGetDeviceInfo, (cl_device_id, cl_uint, size_t, void *, size_t *)) \
    X(cl_context, clCreateContext, (const intptr_t *, cl_uint, const cl_device_id *, void (CL_CALL *)(const char *, const void *, size_t, void *), void *, cl_int *)) \
    X(cl_command_queue, clCreateCommandQueueWithProperties, (cl_context, cl_device_id, const cl_ulong *, cl_int *)) \
    X(cl_mem, clCreateBuffer, (cl_context, cl_bitfield, size_t, void *, cl_int *)) \
    X(cl_int, clReleaseMemObject, (cl_mem)) \
    X(cl_program, clCreateProgramWithIL, (cl_context, const void *, size_t, cl_int *)) \
    X(cl_int, clBuildProgram, (cl_program, cl_uint, const cl_device_id *, const char *, void (CL_CALL *)(cl_program, void *), void *)) \
    X(cl_int, clGetProgramBuildInfo, (cl_program, cl_device_id, cl_uint, size_t, void *, size_t *)) \
    X(cl_int, clReleaseProgram, (cl_program)) \
    X(cl_kernel, clCreateKernel, (cl_program, const char *, cl_int *)) \
    X(cl_int, clGetKernelWorkGroupInfo, (cl_kernel, cl_device_id, cl_uint, size_t, void *, size_t *)) \
    X(cl_int, clSetKernelArg, (cl_kernel, cl_uint, size_t, const void *)) \
    X(cl_int, clEnqueueWriteBuffer, (cl_command_queue, cl_mem, cl_bool, size_t, size_t, const void *, cl_uint, const cl_event *, cl_event *)) \
    X(cl_int, clEnqueueReadBuffer, (cl_command_queue, cl_mem, cl_bool, size_t, size_t, void *, cl_uint, const cl_event *, cl_event *)) \
    X(cl_int, clEnqueueNDRangeKernel, (cl_command_queue, cl_kernel, cl_uint, const size_t *, const size_t *, const size_t *, cl_uint, const cl_event *, cl_event *)) \
    X(cl_int, clFinish, (cl_command_queue))

#define X(ret, name, args) static ret (CL_CALL *name) args;
CL_FUNCTIONS(X)
#undef X

/* Returns NULL, or what is missing. */
static const char *cl_load(void)
{
#if defined(GPUCC_STATIC)
    return "a static executable cannot load OpenCL; use the one with opencl in its name";
#else
    static const char *const libs[] = {
#if defined(_WIN32)
        "OpenCL.dll",
#elif defined(__APPLE__)
        "/System/Library/Frameworks/OpenCL.framework/OpenCL",
#else
        "libOpenCL.so.1", "libOpenCL.so",
#endif
    };
    size_t i;
    void *lib = NULL;
    for (i = 0; i < sizeof libs / sizeof *libs && !lib; i++) {
#if defined(_WIN32)
        lib = (void *)LoadLibraryA(libs[i]);
#else
        lib = dlopen(libs[i], RTLD_NOW | RTLD_LOCAL);
#endif
    }
    if (!lib) return "no OpenCL library on this machine";
#if defined(_WIN32)
#define CL_SYM(name) (void *)GetProcAddress((HMODULE)lib, name)
#else
#define CL_SYM(name) dlsym(lib, name)
#endif
#define X(ret, name, args) *(void **)&name = CL_SYM(#name); if (!name) return "the OpenCL library has no " #name;
    CL_FUNCTIONS(X)
#undef X
    return NULL;
#endif
}
#endif
