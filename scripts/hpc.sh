#!/bin/sh
# Compiles the programs in tests/hpc with gpucc and runs them on the devices of this computer.
# usage: scripts/hpc.sh GPUCC [need]    With `need`, an interface without a device or without its headers is a failure.
bin=$1 need=$2 failed=0
out=$(mktemp -d) || exit 1
trap 'rm -rf "$out"' EXIT
export EGL_PLATFORM="${EGL_PLATFORM:-surfaceless}"
own_rusticl=$RUSTICL_ENABLE
export RUSTICL_ENABLE="${RUSTICL_ENABLE:-llvmpipe}"  # OpenCL of Mesa on the processor, which is off otherwise

missing() { echo "$1: $2"; if [ "$need" ]; then failed=1; fi; }
has() { echo "#include <$2>" | ${CC:-cc} -E $3 - > /dev/null 2>&1 || { missing "$1" "no $2 here, left out"; return 1; }; }
run() { # run NAME COMMAND...
  name=$1; shift
  "$@"; r=$?
  if [ $r = 77 ]; then missing "$name" "not tested"; elif [ $r != 0 ]; then echo "$name: failed ($r)"; failed=1; fi
}
build() { name=$1; shift; "$bin" "tests/hpc/$name.c" -o "$out/$name" "$@" || { echo "$name: does not compile"; failed=1; return 1; }; }

if [ -z "$(command -v mpicc)" ]; then missing mpi "no MPI here, left out"; else
  # Open MPI says --showme, MPICH says -compile_info and -link_info
  compile=$(mpicc --showme:compile 2> /dev/null) && link=$(mpicc --showme:link) || {
    compile=$(mpicc -compile_info | tr ' ' '\n' | grep '^-[ID]' | tr '\n' ' '); link=$(mpicc -link_info | tr ' ' '\n' | grep '^-[Ll]' | tr '\n' ' '); }
  only_l() { for w in "$@"; do case $w in -Wl,* | -pthread | -fPIC) ;; *) printf '%s ' "$w" ;; esac; done; }
  build mpi -fopenmp $(only_l $compile) $(only_l $link) && for n in 1 3; do
    run mpi env OMP_NUM_THREADS=2 mpirun $(mpirun --version 2>&1 | grep -q 'Open MPI' && echo --oversubscribe $([ "$(id -u)" = 0 ] && echo --allow-run-as-root)) -n $n "$out/mpi"
  done
fi
has opencl CL/cl.h && build opencl -lOpenCL && run opencl "$out/opencl"
has vulkan vulkan/vulkan.h && build vulkan -lvulkan && run vulkan "$out/vulkan"
has opengl EGL/egl.h && build opengl -lEGL && run opengl "$out/opengl"
# Kernels in OpenCL C: gpucc makes SPIR-V of them, which has to compute the same as what the driver makes of the source.
if has kernels CL/cl.h && has kernels vulkan/vulkan.h && has kernels EGL/egl.h && build kernels -lOpenCL -lvulkan -lEGL -lm; then
  for f in shared small_types opencl_only; do
    targets="opencl vulkan opengl"; [ $f = opencl_only ] && targets=opencl
    for t in $targets; do
      "$bin" --target=spirv-$t tests/hpc/$f.cl -o "$out/$f.$t.spv" || { echo "$f.cl: does not compile for $t"; failed=1; continue; }
      [ -z "$(command -v spirv-val)" ] && continue
      case $t in opencl) env=opencl1.2 ;; vulkan) env=vulkan1.1 ;; *) env=opengl4.5 ;; esac
      spirv-val --target-env $env "$out/$f.$t.spv" || { echo "$f.cl: not valid for $t"; failed=1; }
    done
    run "$f.cl" "$out/kernels" tests/hpc/$f.cl "$out/$f"
  done
fi
# SYCL: one program with the kernels inside. The driver for llvmpipe crashes in some loops that read global memory and in sin(),
# with kernels of its own compiler too, so it gets only the programs without them.
on_device() { # on_device DEVICE NAME
  rusticl=$RUSTICL_ENABLE; [ $1 = gpu ] && rusticl=$own_rusticl   # the GPU as this computer is set up
  if [ "$rusticl" ]; then GPUCC_SYCL=$1 RUSTICL_ENABLE=$rusticl "$out/sycl-$2"; else (unset RUSTICL_ENABLE; GPUCC_SYCL=$1 "$out/sycl-$2"); fi > "$out/sycl.txt" 2>&1; r=$?
  if grep -q 'no such device takes SPIR-V' "$out/sycl.txt"; then echo "sycl $2: no $1 with SPIR-V here, left out"; return; fi
  echo "sycl on $1: $(tail -n 1 "$out/sycl.txt")"
  [ $r = 0 ] || { echo "sycl $2: failed on $1 ($r)"; failed=1; }
}
for f in buffers groups pointers usm; do
  mkdir -p "$out/$f"
  GPUCC_SAVE_SPIRV="$out/$f" "$bin" -fsycl "tests/sycl/$f.cpp" -o "$out/sycl-$f" || { echo "sycl $f: does not compile"; failed=1; continue; }
  if [ -n "$(command -v spirv-val)" ]; then
    for m in "$out/$f"/*.spv; do spirv-val --target-env opencl2.1 "$m" || { echo "sycl $f: ${m##*/} is not valid"; failed=1; }; done
  fi
  on_device host $f
  on_device gpu $f
  case $f in buffers | pointers) on_device llvmpipe $f ;; esac
done
exit $failed
