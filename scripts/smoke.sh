#!/bin/sh
# Checks an executable on the system it is made for:  sh scripts/smoke.sh PATH [OUTPUT_DIR]
# The object files in OUTPUT_DIR must be the same on every system: scripts/compare.sh checks that.
set -e
bin=$1
out=${2:-smoke-out}
case $bin in */*) ;; *) bin=./$bin ;; esac
mkdir -p "$out"
failed() { echo "$1: exit code $2"; exit 1; }
"$bin" --version

# With one worker the output is reproducible. The headers are the ones inside the executable.
for f in portable/tools/chevron.c tests/portable/*.c tests/cxx/*.cpp tests/cxx/abi/*.cpp; do
  case $f in *.cpp) o=$out/$(basename "$f" .cpp).cxx.obj ;; *) o=$out/$(basename "$f" .c).o ;; esac   # .obj: not linked by compare.sh
  GPURT_WORKERS=1 "$bin" -c -nostdinc "-I<gpucc>/include" "-I<gpucc>/libc" "$f" -o "$o" || failed "$f with one worker" $?
  "$bin" -c -nostdinc "-I<gpucc>/include" "-I<gpucc>/libc" "$f" -o "$out/parallel.tmp" || failed "$f with all processors" $?
done
GPURT_WORKERS=1 "$bin" -c -fopenmp -nostdinc "-I<gpucc>/include" "-I<gpucc>/libc" tests/openmp.c -o "$out/openmp.obj" || failed tests/openmp.c $?  # needs libgomp, so not run here
rm -f "$out/parallel.tmp"
# Files in assembly language, by gpucc's own assembler, and an archive
for f in sections instructions; do GPUCC_AS=none "$bin" -c tests/asm/$f.s -o "$out/$f.obj" || failed tests/asm/$f.s $?; done
GPURT_WORKERS=1 "$bin" -c -nostdinc "-I<gpucc>/include" "-I<gpucc>/libc" --emit-archive "$out/archive.obj" tests/portable/text.c tests/asm/sections.s tests/portable/static_address.c || failed "an archive" $?

# Wrong programs are refused, with the place, and leave no object file.
n=0
for f in tests/errors/*.c tests/errors/openmp/*.c tests/errors/cxx/*.cpp; do
  case $f in */openmp/*) flag=-fopenmp ;; *) flag= ;; esac
  want=$(sed -n 's,^// ERROR: ,,p' "$f" | tr -d '\r')
  rm -f "$out/bad.tmp"
  if "$bin" $flag -c "$f" -o "$out/bad.tmp" 2> "$out/bad.log"; then echo "$f: accepted"; exit 1; fi
  if ! grep -qF "$want" "$out/bad.log"; then echo "$f: expected: $want"; cat "$out/bad.log"; exit 1; fi
  if [ -s "$out/bad.tmp" ]; then echo "$f: left an object file"; exit 1; fi
  n=$((n + 1))
done
rm -f "$out/bad.log" "$out/bad.tmp"
echo "$bin works: $n wrong programs refused"
