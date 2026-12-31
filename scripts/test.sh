#!/bin/sh
# All tests that need a Linux machine with a C compiler and its libraries:  sh scripts/test.sh GPUCC [OUTPUT_DIR]
# ARCHS="A D" runs only some code generators, DEPTH=200 nests C++ templates less deeply, for cards with a small stack.
# LINK=-static links all programs with gpucc's own linker; without it, CC links.
# CC links with gpucc's objects, so both must agree on calls, thread-local variables and OpenMP.
gpucc=$1
out=${2:-test-out}
cc=${CC:-cc}
cxx=${CXX:-c++}
[ -x "$gpucc" ] || { echo "usage: sh scripts/test.sh GPUCC [OUTPUT_DIR]"; exit 2; }
mkdir -p "$out"
rm -f "$out"/*.failed

# check NAME COMMAND...: runs the command and shows the last line of its output, or all of it after an error
check() {
  name=$1; shift
  if "$@" > "$out/$name.log" 2>&1; then echo "ok      $name: $(tail -n 1 "$out/$name.log" | cut -c 1-100)"
  else echo "FAILED  $name"; tail -n 20 "$out/$name.log"; : > "$out/$name.failed"; fi
}
# program NAME ARGUMENTS...: compiles, links and runs
program() { p=$1; shift; "$gpucc" "$@" $LINK -lm -pthread -o "$out/$p" && "$out/$p"; }
threads() { for n in 1 2 4 13; do OMP_NUM_THREADS=$n "$1" || return 1; done; }
openmp() { "$gpucc" "--arch=$1" -fopenmp tests/openmp.c $LINK -o "$out/openmp$1" && threads "$out/openmp$1"; }
# Half of the program by gpucc and half by CC, both ways, with addresses that are fixed and that are not.
tls() {
  "$gpucc" "--arch=$1" -c -DOTHER tests/tls.c -o "$out/tls$1a.o" && "$gpucc" "--arch=$1" -c tests/tls.c -o "$out/tls$1b.o" &&
  "$cc" -w -c -DOTHER tests/tls.c -o "$out/tls$1c.o" && "$cc" -w -c tests/tls.c -o "$out/tls$1d.o" || return 1
  for pair in "a b" "a d" "c b"; do for how in -pie -no-pie; do
    [ -z "$LINK" ] || { "$gpucc" $LINK "$out/tls$1${pair% *}.o" "$out/tls$1${pair#* }.o" -pthread -o "$out/tls$1" && "$out/tls$1" || return 1; }
    "$cc" $how "$out/tls$1${pair% *}.o" "$out/tls$1${pair#* }.o" -pthread -o "$out/tls$1" && "$out/tls$1" || return 1
  done; done
}
# C++: programs that test themselves, and one in halves by gpucc and by CXX, both ways
cxx() {
  for f in tests/cxx/*.cpp; do n=$(basename "$f" .cpp); program "cxx-$n$1" "--arch=$1" "-DDEPTH=${DEPTH:-1024}" "$f" || return 1; done
  for f in defs uses; do
    "$gpucc" "--arch=$1" -c tests/cxx/abi/$f.cpp -o "$out/abi$1$f.1.o" && "$cxx" -std=c++17 -w -c tests/cxx/abi/$f.cpp -o "$out/abi$1$f.2.o" || return 1
  done
  for pair in "1 1" "1 2" "2 1"; do
    "$cxx" "$out/abi$1defs.${pair% *}.o" "$out/abi$1uses.${pair#* }.o" -o "$out/abi$1" && "$out/abi$1" || return 1
    [ -z "$LINK" ] || { "$gpucc" $LINK "$out/abi$1defs.${pair% *}.o" "$out/abi$1uses.${pair#* }.o" -lstdc++ -lm -o "$out/abi$1" && "$out/abi$1" || return 1; }
  done
}
# SYCL on this processor, so without any driver; scripts/hpc.sh runs the same programs on devices
sycl() {
  for f in tests/sycl/*.cpp; do n=$(basename "$f" .cpp); "$gpucc" "--arch=$1" "$f" $LINK -o "$out/sycl-$n$1" && GPUCC_SYCL=host "$out/sycl-$n$1" || return 1; done
}
refused() {
  n=0
  for f in tests/errors/*.c tests/errors/openmp/*.c tests/errors/cxx/*.cpp tests/errors/sycl/*.cpp; do
    case $f in */openmp/*) flag=-fopenmp ;; *) flag= ;; esac
    case $1$f in [ABC]*/errors/asm.c) want="asm statements outside functions" ;;
      *) want=$(sed -n 's,^// ERROR: ,,p' "$f") ;; esac
    if "$gpucc" "--arch=$1" $flag -c "$f" -o "$out/bad$1.o" 2> "$out/bad$1.txt"; then echo "$f: accepted"; return 1; fi
    echo "$want" > "$out/want$1.txt"
    while read -r line; do
      grep -qF "$line" "$out/bad$1.txt" || { echo "$f: expected: $line"; cat "$out/bad$1.txt"; return 1; }
    done < "$out/want$1.txt"
    n=$((n + 1))
  done
  echo "$n wrong programs refused"
}

refused_kernels() {
  n=0
  for f in tests/errors/opencl/*.cl; do
    want=$(sed -n 's,^// ERROR: ,,p' "$f")
    if "$gpucc" "--target=spirv-$(sed -n 's,^// TARGET: ,,p' "$f")" "$f" -o "$out/bad.spv" 2> "$out/badcl.txt"; then echo "$f: accepted"; return 1; fi
    grep -qF "$want" "$out/badcl.txt" || { echo "$f: expected: $want"; cat "$out/badcl.txt"; return 1; }
    grep -q '\.cl:[0-9]' "$out/badcl.txt" || { echo "$f: no line"; cat "$out/badcl.txt"; return 1; }
    n=$((n + 1))
  done
  echo "$n wrong OpenCL programs refused"
}

check c99 program c99 tests/c99_torture.c &
check kernel_features program kernel_features -D__GNUC__=13 -funsigned-char tests/kernel_features_test.c &
check asm program asm tests/asm_torture.c &
check asm_file_scope program asm_file_scope tests/asm_file_scope.c &
check refused_kernels refused_kernels &
check link sh scripts/link.sh "$gpucc" "$out" &
wait
for a in ${ARCHS:-A B C D}; do
  asm=-DNO_ASM; [ $a = D ] && asm=
  check "known-$a" program "known-$a" --arch=$a $asm tests/portable/known.c &
  check "syntax-$a" program "syntax-$a" --arch=$a tests/portable/syntax.c &
  check "lists-$a" program "lists-$a" --arch=$a tests/portable/lists.c &
  check "vla-$a" program "vla-$a" --arch=$a tests/portable/vla.c &
  check "atomics-$a" program "atomics-$a" --arch=$a tests/portable/atomics.c &
  for t in align cleanup constructor not_reached static_address static_choice; do check "$t-$a" program "$t-$a" --arch=$a tests/portable/$t.c; done &
  check "tls-$a" tls $a &
  check "refused-$a" refused $a &
  check "cxx-$a" cxx $a &
  [ $a = D ] && check "sycl-$a" sycl $a &
  wait
  check "openmp-$a" openmp $a
  check "vla-openmp-$a" program "vla-openmp-$a" --arch=$a -fopenmp tests/portable/vla.c
  check "align-openmp-$a" program "align-openmp-$a" --arch=$a -fopenmp tests/portable/align.c
done
if ls "$out"/*.failed > /dev/null 2>&1; then echo "some tests failed"; exit 1; fi
echo "all tests passed"
