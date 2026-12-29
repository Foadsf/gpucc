/* gpucc-opencl.so: the lexer kernels of gpucc on any OpenCL 2.1+ device that takes SPIR-V.
 * The module (portable/kernels/lexer.cu) is part of this file; LEXER_SPV names it at build time. */
#define CL_TARGET_OPENCL_VERSION 210
#include <CL/cl.h>
#include <stdio.h>
#include <string.h>
#include "lex_device.h"

__asm__(".section .rodata\n.balign 8\nlexer_spv:\n.incbin \"" LEXER_SPV "\"\nlexer_spv_end:\n.byte 0\n.previous\n");
extern const char lexer_spv[] __attribute__((visibility("hidden")));
extern const char lexer_spv_end[] __attribute__((visibility("hidden")));

#define SRC_PAD 64u
enum { REDUCE, STARTS, COUNT, EMIT, KERNELS };
static const char *const kernel_name[KERNELS] = {
    "_Z18k_dfa_chunk_reducePKcjPmj", "_Z17k_lex_find_startsPKcjPKmPjj",
    "_Z18k_lex_count_chunksPKcjPKjPjj", "_Z17k_lex_emit_chunksPKcjPKjS2_jPhPjS4_Pt" };
static const size_t block_size[KERNELS] = { 128, 256, 256, 128 };  /* as in run_gpu_data_parallel_lexer */

static cl_device_id dev;
static cl_context ctx;
static cl_command_queue q;
static cl_kernel kernel[KERNELS];
static char message[4096];

struct buffer { cl_mem mem; size_t cap; };
static struct buffer b_src, b_trans, b_prefix, b_starts, b_counts, b_offsets, b_kind, b_off, b_len, b_flags;
static cl_uint cur_n, cur_chunks;

static int failed(const char *what, cl_int err)
{
    if (err) snprintf(message, sizeof message, "%s: OpenCL error %d", what, (int)err);
    return err != CL_SUCCESS;
}

static void drop(struct buffer *b)
{
    if (b->mem) clReleaseMemObject(b->mem);
    b->mem = NULL;
    b->cap = 0;
}

/* Grows only, with some room, because the compiler calls the lexer once per wave of files. */
static int reserve(struct buffer *b, size_t bytes)
{
    cl_int err;
    if (bytes <= b->cap) return 0;
    drop(b);
    bytes = (bytes + bytes / 8 + 4095) & ~(size_t)4095;
    b->mem = clCreateBuffer(ctx, CL_MEM_READ_WRITE, bytes, NULL, &err);
    if (failed("clCreateBuffer", err)) { b->mem = NULL; return 1; }
    b->cap = bytes;
    return 0;
}

static int put(struct buffer *b, const void *p, size_t bytes)
{
    return reserve(b, bytes) || failed("clEnqueueWriteBuffer", clEnqueueWriteBuffer(q, b->mem, CL_TRUE, 0, bytes, p, 0, NULL, NULL));
}
/* Not blocking: finish() must follow. */
static int get(struct buffer *b, void *p, size_t bytes)
{
    return failed("clEnqueueReadBuffer", clEnqueueReadBuffer(q, b->mem, CL_FALSE, 0, bytes, p, 0, NULL, NULL));
}
static int finish(void) { return failed("clFinish", clFinish(q)); }

/* Every kernel takes src, n, some buffers, the number of chunks, and more buffers. */
static int launch(int k, struct buffer *const *args, int before, int after)
{
    const size_t local = block_size[k], global = (cur_chunks + local - 1) / local * local;
    cl_int err = clSetKernelArg(kernel[k], 0, sizeof(cl_mem), &b_src.mem);
    int i, a = 2;
    err |= clSetKernelArg(kernel[k], 1, sizeof cur_n, &cur_n);
    for (i = 0; i < before; i++) err |= clSetKernelArg(kernel[k], a++, sizeof(cl_mem), &args[i]->mem);
    err |= clSetKernelArg(kernel[k], a++, sizeof cur_chunks, &cur_chunks);
    for (; i < before + after; i++) err |= clSetKernelArg(kernel[k], a++, sizeof(cl_mem), &args[i]->mem);
    if (failed("clSetKernelArg", err)) return 1;
    return failed(kernel_name[k], clEnqueueNDRangeKernel(q, kernel[k], 1, NULL, &global, &local, 0, NULL, NULL));
}

static int do_reduce(const char *src, uint32_t n, uint64_t *trans, uint32_t chunks)
{
    static const char zero[SRC_PAD];
    struct buffer *const args[] = { &b_trans };
    cur_n = n;
    cur_chunks = chunks;
    return reserve(&b_src, (size_t)n + SRC_PAD) || put(&b_src, src, n) ||
           failed("clEnqueueWriteBuffer", clEnqueueWriteBuffer(q, b_src.mem, CL_TRUE, n, SRC_PAD, zero, 0, NULL, NULL)) ||
           reserve(&b_trans, 8ul * chunks) || launch(REDUCE, args, 1, 0) || get(&b_trans, trans, 8ul * chunks) || finish();
}

static int do_starts(const uint64_t *prefix, uint32_t *starts)
{
    struct buffer *const args[] = { &b_prefix, &b_starts };
    return put(&b_prefix, prefix, 8ul * cur_chunks) || reserve(&b_starts, 4ul * cur_chunks) ||
           launch(STARTS, args, 2, 0) || get(&b_starts, starts, 4ul * cur_chunks) || finish();
}

static int do_count(uint32_t *counts)
{
    struct buffer *const args[] = { &b_starts, &b_counts };
    return reserve(&b_counts, 4ul * cur_chunks) || launch(COUNT, args, 2, 0) || get(&b_counts, counts, 4ul * cur_chunks) || finish();
}

static int do_emit(const uint32_t *offsets, uint32_t tokens, uint8_t *kind, uint32_t *off, uint32_t *len, uint16_t *flags)
{
    struct buffer *const args[] = { &b_starts, &b_offsets, &b_kind, &b_off, &b_len, &b_flags };
    return put(&b_offsets, offsets, 4ul * (cur_chunks + 1ul)) || reserve(&b_kind, tokens) || reserve(&b_off, 4ul * tokens) ||
           reserve(&b_len, 4ul * tokens) || reserve(&b_flags, 2ul * tokens) || launch(EMIT, args, 2, 4) ||
           get(&b_kind, kind, tokens) || get(&b_off, off, 4ul * tokens) || get(&b_len, len, 4ul * tokens) ||
           get(&b_flags, flags, 2ul * tokens) || finish();
}

static void do_release(void)
{
    clFinish(q);  /* after a failure a read into the caller's memory may still be queued */
    drop(&b_src); drop(&b_trans); drop(&b_prefix); drop(&b_starts); drop(&b_counts);
    drop(&b_offsets); drop(&b_kind); drop(&b_off); drop(&b_len); drop(&b_flags);
}
static const char *do_error(void) { return message; }

static char dev_name[256];
static const struct gpucc_lex_device api = { dev_name, do_reduce, do_starts, do_count, do_emit, do_release, do_error };

static int find_device(cl_device_type type, const char *want)
{
    cl_platform_id pl[16];
    cl_uint np = 0, i, nd, j;
    if (clGetPlatformIDs(16, pl, &np)) return 0;
    for (i = 0; i < np && i < 16; i++) {
        cl_device_id d[16];
        nd = 0;
        if (clGetDeviceIDs(pl[i], type, 16, d, &nd)) continue;
        for (j = 0; j < nd && j < 16; j++) {
            char il[256] = "";
            size_t wg = 0;
            dev_name[0] = 0;
            clGetDeviceInfo(d[j], CL_DEVICE_NAME, sizeof dev_name, dev_name, NULL);
            clGetDeviceInfo(d[j], CL_DEVICE_IL_VERSION, sizeof il, il, NULL);
            clGetDeviceInfo(d[j], CL_DEVICE_MAX_WORK_GROUP_SIZE, sizeof wg, &wg, NULL);
            if (strstr(dev_name, want) && strstr(il, "SPIR-V") && wg >= 256) { dev = d[j]; return 1; }
        }
    }
    return 0;
}

__attribute__((visibility("default")))
const struct gpucc_lex_device *gpucc_lex_device_open(const char *want, const char **why)
{
    cl_program prog;
    cl_int err;
    int k;
    *why = message;
    if (!find_device(CL_DEVICE_TYPE_GPU, want) && !find_device(CL_DEVICE_TYPE_ALL, want)) {
        snprintf(message, sizeof message, "no OpenCL device%s%s that takes SPIR-V", *want ? " named " : "", want);
        return NULL;
    }
    ctx = clCreateContext(NULL, 1, &dev, NULL, NULL, &err);
    if (failed("clCreateContext", err)) return NULL;
    q = clCreateCommandQueueWithProperties(ctx, dev, NULL, &err);
    if (failed("clCreateCommandQueueWithProperties", err)) return NULL;
    prog = clCreateProgramWithIL(ctx, lexer_spv, (size_t)(lexer_spv_end - lexer_spv), &err);
    if (failed("clCreateProgramWithIL", err)) return NULL;
    err = clBuildProgram(prog, 1, &dev, "", NULL, NULL);
    if (err) {
        int n = snprintf(message, sizeof message, "%s: clBuildProgram: OpenCL error %d: ", dev_name, (int)err);
        clGetProgramBuildInfo(prog, dev, CL_PROGRAM_BUILD_LOG, sizeof message - (size_t)n, message + n, NULL);
        return NULL;
    }
    for (k = 0; k < KERNELS; k++) {
        size_t wg = 0;
        kernel[k] = clCreateKernel(prog, kernel_name[k], &err);
        if (failed(kernel_name[k], err)) return NULL;
        clGetKernelWorkGroupInfo(kernel[k], dev, CL_KERNEL_WORK_GROUP_SIZE, sizeof wg, &wg, NULL);
        if (wg < block_size[k]) {
            snprintf(message, sizeof message, "%s: work groups of %zu are too small for %s", dev_name, wg, kernel_name[k]);
            return NULL;
        }
    }
    clReleaseProgram(prog);
    return &api;
}
