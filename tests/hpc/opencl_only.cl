// Kernels for OpenCL only: unions, vectors with more than 4 components, pointers in memory and to parts of an array.
typedef union { float f; uint u; uchar c[4]; struct { ushort lo, hi; } half_; } Bits;
typedef struct { global int *to; int step; } Walk;
constant Bits known[2] = { { 1.0f }, { .u = 7 } };
void swap(int *a, int *b) { int t = *a; *a = *b; *b = t; }
kernel void unions(global const float *a, global uint *o) {
    size_t i = get_global_id(0); Bits b, c = { .u = 0x01020304 }; b.f = a[i]; c.half_.hi ^= b.half_.lo; Bits d = b; d.c[2]++;
    o[i] = b.u ^ b.c[1] ^ c.u ^ d.u ^ known[i & 1].u;
}
kernel void wide(global const float8 *a, global float8 *o, global int8 *m, local float16 *l) {
    size_t i = get_global_id(0), k = get_local_id(0); float8 v = a[i]; v.odd = v.even.wzyx; v.s7 += 1.0f; l[k] = (float16)(v, a[i] * 2.0f);
    o[i] = l[k].s02468ace + vload8(i, (global const float *)a); m[i] = convert_int8_sat_rtz(v * 3.7f) << (int8)(1);
}
kernel void pointers(global int *o, global int *p) {
    int i = get_global_id(0), t[4] = { i, 1, 2, 3 }, *q[2] = { t, &t[2] }; Walk w = { o + i, 3 }; swap(&t[0], &t[3]); swap(q[1], q[0] + 1);
    *w.to = t[0] * 1000 + t[1] * 100 + t[2] * 10 + t[3] + w.step; global int *end = p + i + 1; for (global int *x = p + i; x < end; x++) *x = -*x;
}
kernel void longs(global const long *a, global ulong *o, global char *c) {
    size_t i = get_global_id(0); long x = a[i]; o[i] = mul_hi(x, x + 1) ^ rotate((ulong)x, (ulong)13) ^ popcount(x); c[i] = add_sat((char)x, (char)100);
}
