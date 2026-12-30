// Kernels with char, short, half and long, which not every Vulkan and OpenGL device has.
typedef struct Pair { float key; int id; } Pair;
typedef struct { Pair p[2]; float4 v; char tag; short s; long big; } Rec;
kernel void records(global Rec *r, global float *o) {
    size_t i = get_global_id(0); global Rec *q = &r[i]; Rec m = *q;
    m.p[1].key += 1; m.p[0].id = (int)i; m.v.xz = m.v.zx; m.tag = (char)i; m.s = -m.s; m.big = m.big * 3 + 1; r[i] = m;
    q->v.w = 7; o[i] = q->p[1].key + sizeof(Rec) + (float)q->tag;
}
constant char word[] = "gpucc";
kernel void small(global const uchar *a, global short *b, uchar k, short m) {
    size_t i = get_global_id(0); uchar x = a[i] * 3; short y = x << 4; bool z = x & 2; x += k; b[i] = y + x + z + m + word[i % 5]; 
}
kernel void halves(global const float *a, global half *h, global float *o) { size_t i = get_global_id(0); vstore_half(a[i], i, h); o[i] = vload_half(i, h); }
