#!/bin/sh
# Two compilers have to make the same objects and messages:  sh scripts/self.sh GPUCC OTHER OUTPUT_DIR INCLUDE_OPTIONS... -- UNITS...
# `make self` calls it for a gpucc whose kernels gpucc has compiled. The units are gpucc's own source, of which it compiles the kernels.
first=$1; other=$2; out=$3; shift 3
include=
while [ "$1" != -- ]; do include="$include $1"; shift; done
shift
mkdir -p "$out"
export GPURT_WORKERS=1   # makes the output reproducible
# compare NAME OPTIONS...: prints a line if there is a difference
compare() {
  name=$out/$1; shift
  "$first" "$@" -c -o "$name.1.o" > "$name.1.log" 2>&1; a=$?
  "$other" "$@" -c -o "$name.2.o" > "$name.2.log" 2>&1; b=$?
  for i in 1 2; do grep -v ' ms' "$name.$i.log" | sed "s,$name.$i.o,OUTPUT," > "$name.$i.txt"; done
  if [ $a != $b ]; then echo "$name: exit codes $a and $b"
  elif ! cmp -s "$name.1.txt" "$name.2.txt"; then echo "$name: other messages"
  elif [ $a = 0 ] && ! cmp -s "$name.1.o" "$name.2.o"; then echo "$name: other object"; fi
}
programs() {
  for f in tests/*.c tests/portable/*.c tests/cxx/*.cpp tests/sycl/*.cpp tests/errors/*.c tests/errors/cxx/*.cpp tests/errors/sycl/*.cpp portable/tools/*.c; do
    compare "$(echo "$1-$f" | tr / _)" "--arch=$1" -w "$f"
  done
}
kernels() { for f in tests/hpc/shared.cl tests/hpc/small_types.cl; do for t in opencl vulkan opengl; do compare "$(basename $f)-$t" --target=spirv-$t "$f"; done; done; compare opencl_only.cl tests/hpc/opencl_only.cl; }
own() { for u in "$@"; do compare "$(basename "$u")" -w -DGPUCC_PART=1 $include "$u"; done; }

programs A > "$out/A.result" &
programs B > "$out/B.result" &
wait
programs C > "$out/C.result" &
programs D > "$out/D.result" &
wait
own "$@" > "$out/own.result"
kernels > "$out/kernels.result"
differences=$(cat "$out/A.result" "$out/B.result" "$out/C.result" "$out/D.result" "$out/own.result" "$out/kernels.result")
if [ -n "$differences" ]; then echo "$differences"; echo "self: the compilers differ"; exit 1; fi
echo "self: both compilers make the same objects and messages, also from gpucc's own kernels"
