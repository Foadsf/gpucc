#!/bin/sh
# Compiles CUDA-dialect kernels to one validated SPIR-V module.
#   spirv.sh kernels.cu out.spv
# Kernels that need warp shuffles, recursion or function pointers are not possible in SPIR-V.
set -eu
V=${LLVM_VERSION:-20}
HERE=$(cd "$(dirname "$0")/../.." && pwd)
# -fno-exceptions/-rtti: device code has neither. No GPU vendor headers or libraries are used.
clang++-"$V" -x hip --cuda-device-only --offload=spirv64 -nogpuinc -nogpulib -std=c++17 -O2 \
  -fno-exceptions -fno-rtti -fdeclspec -Xclang -fcuda-allow-variadic-functions -w -emit-llvm -S \
  -I"$HERE/portable/include-spirv" -I"$HERE/src" "$1" -o "$2.ll"
# Loop hints only affect speed, and llvm-spirv can place two of them on one merge block, which is invalid.
# llvm.compiler.used holds addresses of __shared__ variables; Mesa aborts on such a constant.
sed -i -e 's/, !llvm\.loop ![0-9]*//' -e '/^@llvm\.\(compiler\.\)*used = /d' "$2.ll"
# llvm-spirv translates OpenCL built-ins only in modules marked as OpenCL.
printf '!spirv.Source = !{!900000}\n!900000 = !{i32 3, i32 200000}\n' >> "$2.ll"  # 3 = OpenCL C
# Keep the kernels and what they call; an unused function with doubles would demand Float64.
# lower-switch: llvm-spirv writes invalid phis for switches with several cases on one target.
KEEP=$(sed -n 's/^define .*spir_kernel void @\([A-Za-z0-9_]*\)(.*/\1/p' "$2.ll" | paste -sd, -)
opt-"$V" -passes="internalize,globaldce,function(lower-switch)" -internalize-public-api-list="$KEEP" "$2.ll" -o "$2.bc"
llvm-spirv-"$V" --spirv-max-version=1.2 "$2.bc" -o "$2"
spirv-val --target-env spv1.2 "$2"
