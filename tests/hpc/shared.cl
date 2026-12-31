// Kernels for OpenCL, Vulkan and OpenGL: what scripts/fuzz_kernels.py does not write.
typedef struct Pair { float key; int id; } Pair;
enum { A = 3, B = A * 2, C };
#define N 16
constant float weights[3][2] = { {1, 2}, {3, 4}, {5, 6} };
constant Pair pairs[2] = { { .id = 4, .key = 2.5f }, { 1, 2 } };
constant int4 lanes = (int4)(1, 2, 3, 4);
constant int word[] = { 103, 112, 117, 99, 99, 0 };
inline float at(global const float *restrict m, int r, int c) { return m[r * 8 + c]; }
void put(global float *m, int i, float x) { m[i] = x; }
int third(const int *p) { return p[2]; }
void swap(int *a, int *b) { int t = *a; *a = *b; *b = t; }
uint next(uint *s) { *s ^= *s << 13; *s ^= *s >> 17; *s ^= *s << 5; return *s; }
kernel void matmul(global const float *a, global const float *b, global float *c, int n) {
    int i = get_global_id(0) / 8, j = get_global_id(0) % 8; float s = 0;
    for (int k = 0; k < 8; ++k) s += at(a, i, k) * at(b, k, j);
    put(c, i * 8 + j, s);
}
kernel void tables(global float *o, global int *p) {
    int i = get_global_id(0); int4 l = lanes; o[i] = weights[i % 3][i & 1] + pairs[i & 1].key; p[i] = pairs[i & 1].id + l.z + word[i % 5] + (int)(sizeof word / sizeof word[0]) + C;
}
kernel void pointers(global int *o, global const int *a) {
    int i = get_global_id(0), t[5] = { i, 7, i * 2 }, *p = t + 1; swap(t, t + 1); swap(&t[2], &t[3]); p++; *p = *p + 4; p[1] += third(t);
    global const int *q = a + i; o[i] = t[0] * 1000 + t[1] + t[2] * 10 + t[3] + (int)(p - t) + *q++ + (q > a) + (q == a + i + 1);
}
kernel void random(global uint *o) { uint s = get_global_id(0) + 1, h = 0; for (int i = 0; i < 9; i++) h += next(&s) >> 3; o[get_global_id(0)] = h; }
kernel void sums(global const int *a, global int *o, local int *l, volatile global int *t) {
    local int seen[N]; int i = get_local_id(0), g = get_group_id(0) * N;
    l[i] = a[get_global_id(0)] & 255; seen[i] = 0; barrier(CLK_LOCAL_MEM_FENCE);
    for (int d = 1; d < N; d *= 2) { int x = l[i ^ d]; barrier(CLK_LOCAL_MEM_FENCE); l[i] += x; barrier(CLK_LOCAL_MEM_FENCE); }
    atomic_add(&seen[0], i); atomic_inc(t); atomic_max(&t[1], l[i]); atomic_or((volatile global uint *)&t[2], 1u << i); barrier(CLK_LOCAL_MEM_FENCE | CLK_GLOBAL_MEM_FENCE);
    o[g + i] = l[i] + seen[0];
}
kernel void flow(global const int *a, global int *o) {
    int i = get_global_id(0), n = 0;
    for (;;) { if (++n > 20) break; if (n & 1) continue; if (a[i] == n) return; switch (n % 5) { case 0: n += 2; case 1: n++; break; default: continue; case 3: n += i & 1; } if (n == 13) break; }
    do { n += 3; if (n % 7 == 0) break; } while (n < 60);
    while (n) { n >>= 1; if (n < 4) { n = -n; break; } }
    o[i] = n, o[i] += (n, 5);
}
kernel void vectors(global const float4 *a, global float4 *o, global int4 *m, float4 k, int2 q) {
    size_t i = get_global_id(0); float4 v = a[i]; v.lo = v.hi.yx; v.s3 += 1; v.odd *= 2.0f; float4 w = v + k; int4 c = v > k;
    o[i] = w.wzyx + (float4)(k.xy, 1, q.x); m[i] = c ? (int4)(1) : m[i] + q.xyxy; float2 d[2] = { v.xy, v.zw }; o[i].zw += d[i & 1];
}
kernel __attribute__((vec_type_hint(float))) void hints(global float *restrict o, const float s) {
    int i = get_global_id(0); float x = 0; __attribute__((opencl_unroll_hint(4))) for (int k = 0; k < 8; k++) x += k * s; o[i] = x + 1.5 + 0x1p3f + .5f;
}
