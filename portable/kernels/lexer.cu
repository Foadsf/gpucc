// The lexer kernels of gpucc as one SPIR-V module, without the one that needs doubles:
// a module that declares Float64 does not load on GPUs without it, such as Intel Gen7.5 with Mesa.
#define GPUCC_NO_FP64 1
#include "common.cuh"
#include "gpu_lexer.cuh"
