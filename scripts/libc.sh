#!/bin/sh
# Programs with a C library that gpucc has made, so without anything of another compiler:
#   sh scripts/libc.sh GPUCC MUSL_SOURCE [OUTPUT_DIR]     makes it first, from the source of musl 1.2.5
#   sh scripts/libc.sh GPUCC -mmusl [OUTPUT_DIR]          with the one inside GPUCC
# The expected output is the one with musl made by gcc (for `long double` = `double`), but for two lines of maths.txt: there
# gcc had computed rint(-1.5) before it set the rounding mode.
gpucc=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
out=${3:-test-out}/libc
[ -x "$gpucc" ] && { [ -d "$2" ] || [ "$2" = -mmusl ]; } || { echo "usage: sh scripts/libc.sh GPUCC MUSL_SOURCE|-mmusl [OUTPUT_DIR]"; exit 2; }
mkdir -p "$out" || exit 1
if [ "$2" = -mmusl ]; then libc=-mmusl; else libc=--sysroot=$out/musl; sh scripts/musl.sh "$gpucc" "$2" "$out/musl" || exit 1; fi
failed=0
build() { p=$1; shift; PATH=/nonexistent "$gpucc" -static "$libc" "$@" -o "$out/$p"; }
bad() { echo "FAILED  $1"; failed=1; }
for f in tests/libc/*.c; do
  n=$(basename "$f" .c)
  build $n "$f" && { "$out/$n" > "$out/$n.txt" 2>&1; echo "exit $?" >> "$out/$n.txt"; cmp "$out/$n.txt" "tests/libc/$n.txt"; } && echo "ok      $n: $(wc -l < "$out/$n.txt") lines as expected" || {
    bad $n; diff "$out/$n.txt" "tests/libc/$n.txt" | head -n 20; }
done
for f in tests/c99_torture.c tests/asm_torture.c tests/asm_file_scope.c tests/asm_registers.c tests/portable/*.c "tests/asm/main.c tests/asm/sections.s tests/asm/instructions.s"; do
  n=$(basename "${f%% *}" .c)
  build "p-$n" $f && "$out/p-$n" > "$out/p-$n.txt" 2>&1 && echo "ok      $(tail -n 1 "$out/p-$n.txt")" || { bad "$f"; tail -n 5 "$out/p-$n.txt"; }
done
# The library by another name
[ "$2" = -mmusl ] || { (cd "$out" && "$gpucc" -static --sysroot=../libc/musl "$OLDPWD/tests/c99_torture.c" -o relative && ./relative > /dev/null) && echo "ok      --sysroot with .." || bad "--sysroot with .."; }
# OpenMP with gpucc's own runtime library
for n in openmp openmp_runtime; do
  build "o-$n" -fopenmp tests/$n.c && for t in 1 4 9; do OMP_NUM_THREADS=$t "$out/o-$n" > "$out/o-$n.txt" 2>&1 || break; done && echo "ok      $(tail -n 1 "$out/o-$n.txt")" || { bad "$n"; tail -n 5 "$out/o-$n.txt"; }
done
# C++: new, exceptions and type_info are gpucc's own too
for f in tests/cxx/*.cpp; do
  n=$(basename "$f" .cpp)
  build "x-$n" "$f" && "$out/x-$n" > "$out/x-$n.txt" 2>&1 && echo "ok      C++ $n" || { bad "$f"; tail -n 5 "$out/x-$n.txt"; }
done
[ $failed = 0 ] && echo "all programs run with gpucc's own C library"
exit $failed
