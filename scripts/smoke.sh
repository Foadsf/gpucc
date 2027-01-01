#!/bin/sh
# Checks an executable on the system it is made for:  sh scripts/smoke.sh PATH [OUTPUT_DIR]
# The object files and programs in OUTPUT_DIR must be the same on every system: scripts/compare.sh checks that. The programs
# are for x86-64 Linux, with the C library inside gpucc, so PATH has to be one that has it (`make full`).
set -e
bin=$1
out=${2:-smoke-out}
case $bin in */*) ;; *) bin=./$bin ;; esac
mkdir -p "$out"
failed() { echo "$1: exit code $2"; exit 1; }
"$bin" --version

# With one worker the output is reproducible.
for f in portable/tools/chevron.c tests/portable/*.c tests/cxx/*.cpp tests/cxx/abi/*.cpp; do
  case $f in *.cpp) o=$out/$(basename "$f" .cpp).cxx.obj ;; *) o=$out/$(basename "$f" .c).obj ;; esac
  GPURT_WORKERS=1 "$bin" -c -mmusl "$f" -o "$o" || failed "$f with one worker" $?
  "$bin" -c -mmusl "$f" -o "$out/parallel.tmp" || failed "$f with all processors" $?
  case $f in tests/cxx/abi/*) ;; *) GPURT_WORKERS=1 "$bin" -mmusl "$f" -o "${o%.obj}.run" || failed "$f as a program" $? ;; esac
done
for n in openmp openmp_runtime; do
  GPURT_WORKERS=1 "$bin" -c -fopenmp -mmusl tests/$n.c -o "$out/$n.obj" || failed tests/$n.c $?
  GPURT_WORKERS=1 "$bin" -fopenmp -mmusl tests/$n.c -o "$out/$n.run" || failed "tests/$n.c as a program" $?
done
rm -f "$out/parallel.tmp"
# Code for AArch64. These files need no C library.
for n in arith types; do GPURT_WORKERS=1 "$bin" --target=aarch64-linux -c include/support/$n.c -o "$out/$n.arm.obj" || failed "include/support/$n.c for ARM" $?; done
for f in asm_statements.c functions.s instructions.s; do GPURT_WORKERS=1 "$bin" --target=aarch64-linux -c tests/aarch64/$f -o "$out/${f%.*}.arm.obj" || failed tests/aarch64/$f $?; done
# Files in assembly language, by gpucc's own assembler, and an archive
for f in sections instructions names; do GPUCC_AS=none "$bin" -c tests/asm/$f.s -o "$out/$f.obj" || failed tests/asm/$f.s $?; done
GPURT_WORKERS=1 "$bin" -c -mmusl --emit-archive "$out/archive.obj" tests/portable/text.c tests/asm/sections.s tests/portable/static_address.c || failed "an archive" $?

# Wrong programs are refused, with the place, and leave no object file.
n=0
for f in tests/errors/*.c tests/errors/openmp/*.c tests/errors/aarch64/* tests/errors/cxx/*.cpp; do
  case $f in */openmp/*) flag=-fopenmp ;; */aarch64/*) flag=--target=aarch64-linux ;; *) flag= ;; esac
  want=$(sed -n 's,^// ERROR: ,,p' "$f" | tr -d '\r')
  rm -f "$out/bad.tmp"
  if "$bin" $flag -c "$f" -o "$out/bad.tmp" 2> "$out/bad.log"; then echo "$f: accepted"; exit 1; fi
  if ! grep -qF "$want" "$out/bad.log"; then echo "$f: expected: $want"; cat "$out/bad.log"; exit 1; fi
  if [ -s "$out/bad.tmp" ]; then echo "$f: left an object file"; exit 1; fi
  n=$((n + 1))
done
rm -f "$out/bad.log" "$out/bad.tmp"
echo "$bin works: $n wrong programs refused"
