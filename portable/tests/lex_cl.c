/* Loads lexer.spv through plain OpenCL and runs gpucc's lexer kernels on one device. Prints the same
 * checksums as portable/tests/lex.cu, so that each driver can be compared with the host backend.
 *   lex_cl lexer.spv source.c [device name substring]
 */
#define CL_TARGET_OPENCL_VERSION 210
#include <CL/cl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define CHUNK 32u
#define BLOCK 128u
static cl_int err;
#define OK(what) do { if (err) { fprintf(stderr, "%s: OpenCL error %d\n", what, err); exit(1); } } while (0)

static cl_context ctx;
static cl_command_queue q;
static cl_program prog;
static double kernel_ms;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }

static char *slurp(const char *path, size_t *n, size_t pad)
{
    FILE *f = fopen(path, "rb");
    char *p;
    if (!f) { perror(path); exit(1); }
    fseek(f, 0, SEEK_END); *n = (size_t)ftell(f); rewind(f);
    p = calloc(*n + pad, 1);
    if (!p || fread(p, 1, *n, f) != *n) { perror(path); exit(1); }
    fclose(f);
    return p;
}

static cl_mem buf(size_t n) { cl_mem m = clCreateBuffer(ctx, CL_MEM_READ_WRITE, n, NULL, &err); OK("clCreateBuffer"); return m; }

/* args: 'b' buffer, 'u' uint32, in the order of the kernel's parameters */
struct arg { char kind; cl_mem m; cl_uint u; };
static void run(const char *name, uint32_t blocks, uint32_t block, const struct arg *a, cl_uint n)
{
    size_t local = block, global = (size_t)blocks * block;
    double t = now();
    cl_uint i;
    cl_kernel k = clCreateKernel(prog, name, &err); OK(name);
    for (i = 0; i < n; i++) {
        err = a[i].kind == 'b' ? clSetKernelArg(k, i, sizeof(cl_mem), &a[i].m) : clSetKernelArg(k, i, sizeof(cl_uint), &a[i].u);
        OK("clSetKernelArg");
    }
    err = clEnqueueNDRangeKernel(q, k, 1, NULL, &global, &local, 0, NULL, NULL); OK("clEnqueueNDRangeKernel");
    err = clFinish(q); OK("clFinish");
    kernel_ms += now() - t;
    clReleaseKernel(k);
}

static uint64_t sum(cl_mem m, size_t n, uint64_t h)
{
    unsigned char *p = malloc(n + 1);
    size_t i;
    err = clEnqueueReadBuffer(q, m, CL_TRUE, 0, n, p, 0, NULL, NULL); OK("read");
    for (i = 0; i < n; i++) { h ^= p[i]; h *= 1099511628211ull; }
    free(p);
    return h;
}

int main(int argc, char **argv)
{
    const char *want = argc > 3 ? argv[3] : "";
    const uint64_t H0 = 14695981039346656037ull, IDENTITY = 0x0876543210ull;
    cl_platform_id pl[16]; cl_uint np = 0, i, total = 0, chunks, n;
    cl_device_id dev = NULL;
    char name[256] = "";
    size_t spv_len, src_len;
    char *spv, *src;
    uint64_t *fn; cl_uint *cnt;
    cl_mem m_src, m_trans, m_prefix, m_starts, m_counts, m_offs, m_kind = 0, m_off = 0, m_len = 0, m_flags = 0;
    int rep;

    if (argc < 3) { fprintf(stderr, "usage: lex_cl lexer.spv source.c [device]\n"); return 2; }
    clGetPlatformIDs(16, pl, &np);
    for (i = 0; i < np && i < 16 && !dev; i++) {
        cl_device_id d[8]; cl_uint nd = 0, j;
        if (clGetDeviceIDs(pl[i], CL_DEVICE_TYPE_ALL, 8, d, &nd)) continue;
        for (j = 0; j < nd && j < 8; j++) {
            char il[256] = "";
            clGetDeviceInfo(d[j], CL_DEVICE_NAME, sizeof name, name, NULL);
            clGetDeviceInfo(d[j], CL_DEVICE_IL_VERSION, sizeof il, il, NULL);
            if (strstr(name, want) && strstr(il, "SPIR-V")) { dev = d[j]; break; }
        }
    }
    if (!dev) { fprintf(stderr, "no OpenCL device '%s' that takes SPIR-V\n", want); return 3; }
    printf("device: %s\n", name);
    ctx = clCreateContext(NULL, 1, &dev, NULL, NULL, &err); OK("clCreateContext");
    q = clCreateCommandQueueWithProperties(ctx, dev, NULL, &err); OK("clCreateCommandQueue");
    spv = slurp(argv[1], &spv_len, 0);
    prog = clCreateProgramWithIL(ctx, spv, spv_len, &err); OK("clCreateProgramWithIL");
    err = clBuildProgram(prog, 1, &dev, "", NULL, NULL);
    if (err) {
        static char log[8192];
        clGetProgramBuildInfo(prog, dev, CL_PROGRAM_BUILD_LOG, sizeof log - 1, log, NULL);
        fprintf(stderr, "build failed (%d): %s\n", err, log);
        return 1;
    }

    src = slurp(argv[2], &src_len, 65);
    n = (cl_uint)src_len + 1;                     /* with the trailing NUL */
    chunks = (n + CHUNK - 1) / CHUNK;
    m_src = buf(n + 64); m_trans = buf(8ul * (chunks + 1)); m_prefix = buf(8ul * (chunks + 1));
    m_starts = buf(4ul * (chunks + 1)); m_counts = buf(4ul * (chunks + 1)); m_offs = buf(4ul * (chunks + 1));
    err = clEnqueueWriteBuffer(q, m_src, CL_TRUE, 0, n + 64, src, 0, NULL, NULL); OK("write");
    fn = malloc(8ul * (chunks + 1)); cnt = malloc(4ul * (chunks + 1));

    for (rep = 0; rep < 4; rep++) {
        const uint32_t bgrid = (chunks + BLOCK - 1) / BLOCK, grid = (chunks + 255) / 256;
        double t = now();
        uint64_t acc = IDENTITY;
        kernel_ms = 0;
        { struct arg a[] = {{'b', m_src, 0}, {'u', 0, n}, {'b', m_trans, 0}, {'u', 0, chunks}};
          run("_Z18k_dfa_chunk_reducePKcjPmj", bgrid, BLOCK, a, 4); }
        err = clEnqueueReadBuffer(q, m_trans, CL_TRUE, 0, 8ul * chunks, fn, 0, NULL, NULL); OK("read");
        for (i = 0; i < chunks; i++) {            /* exclusive scan with the DFA's composition */
            uint64_t g = fn[i], r = 0;
            int s;
            for (s = 0; s < 9; s++) r |= ((g >> (((acc >> (s * 4)) & 15) * 4)) & 15) << (s * 4);
            fn[i] = acc; acc = r;
        }
        err = clEnqueueWriteBuffer(q, m_prefix, CL_TRUE, 0, 8ul * chunks, fn, 0, NULL, NULL); OK("write");
        { struct arg a[] = {{'b', m_src, 0}, {'u', 0, n}, {'b', m_prefix, 0}, {'b', m_starts, 0}, {'u', 0, chunks}};
          run("_Z17k_lex_find_startsPKcjPKmPjj", grid, 256, a, 5); }
        { struct arg a[] = {{'b', m_src, 0}, {'u', 0, n}, {'b', m_starts, 0}, {'b', m_counts, 0}, {'u', 0, chunks}};
          run("_Z18k_lex_count_chunksPKcjPKjPjj", grid, 256, a, 5); }
        err = clEnqueueReadBuffer(q, m_counts, CL_TRUE, 0, 4ul * chunks, cnt, 0, NULL, NULL); OK("read");
        for (i = 0, total = 0; i <= chunks; i++) { cl_uint c = i < chunks ? cnt[i] : 0; cnt[i] = total; total += c; }
        err = clEnqueueWriteBuffer(q, m_offs, CL_TRUE, 0, 4ul * (chunks + 1), cnt, 0, NULL, NULL); OK("write");
        if (!m_kind) { m_kind = buf(total + 16ul); m_off = buf(4ul * total + 16); m_len = buf(4ul * total + 16); m_flags = buf(2ul * total + 16); }
        { struct arg a[] = {{'b', m_src, 0}, {'u', 0, n}, {'b', m_starts, 0}, {'b', m_offs, 0}, {'u', 0, chunks},
                            {'b', m_kind, 0}, {'b', m_off, 0}, {'b', m_len, 0}, {'b', m_flags, 0}};
          run("_Z17k_lex_emit_chunksPKcjPKjS2_jPhPjS4_Pt", bgrid, BLOCK, a, 9); }
        printf("round %d: %.2f ms, of which kernels %.2f\n", rep, now() - t, kernel_ms);
    }
    printf("bytes %u tokens %u dfa %016llx starts %016llx tokens %016llx\n", n, total,
           (unsigned long long)sum(m_trans, 8ul * chunks, H0), (unsigned long long)sum(m_starts, 4ul * chunks, H0),
           (unsigned long long)sum(m_flags, 2ul * total, sum(m_len, 4ul * total, sum(m_off, 4ul * total, sum(m_kind, total, H0)))));
    return 0;
}
