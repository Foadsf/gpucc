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
mkdir -p "$out" || exit 1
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
# The runtime library: the one that -fopenmp links here, which is GNU's if that is installed, and gpucc's own
openmp_runtime() {
  "$gpucc" "--arch=$1" -fopenmp tests/openmp_runtime.c $LINK -o "$out/omprt$1" && threads "$out/omprt$1" || return 1
  "$gpucc" -c include/support/openmp.c -o "$out/omprt$1.o" || return 1   # always by generator D, as when the linker needs it
  for t in openmp openmp_runtime; do "$gpucc" "--arch=$1" -fopenmp tests/$t.c "$out/omprt$1.o" $LINK -o "$out/omprt$1" && threads "$out/omprt$1" || return 1; done
}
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
# gpucc's own C++ runtime against that of CXX: with code by CXX, and what a program says when nobody catches an exception
runtime() {
  r=$out/runtime$1
  "$cxx" -std=c++17 -w -c tests/runtime/abi.cpp -o "$r.o" && "$cxx" "$r.o" -pthread -o "$r.1" && "$gpucc" "--arch=$1" -static -nostdlib++ "$r.o" -o "$r.2" || return 1
  "$r.1" > "$r.1.txt"; a=$?
  "$r.2" > "$r.2.txt"; [ $? = $a ] && cmp "$r.1.txt" "$r.2.txt" || return 1
  "$cxx" -std=c++17 -w tests/runtime/uncaught.cpp -o "$r.3" && "$gpucc" "--arch=$1" -static -nostdlib++ tests/runtime/uncaught.cpp -o "$r.4" || return 1
  for n in 0 1 2 3 4 5 6 7 8; do
    (ulimit -c 0; "$r.3" $n; echo "exit $?") > "$r.3.txt" 2>&1; (ulimit -c 0; "$r.4" $n; echo "exit $?") > "$r.4.txt" 2>&1
    grep -v "Abort" "$r.3.txt" > "$r.5.txt"; grep -v "Abort" "$r.4.txt" | cmp - "$r.5.txt" || { echo "uncaught $n"; return 1; }
  done
}
# 100 files with the same headers at once, which gpucc then reads once for all: as objects and as an archive that ar and CC take
shared() {
  d=$out/shared$1 asm=-DNO_ASM; [ $1 = D ] && asm=
  rm -rf "$d"; mkdir -p "$d/src" "$d/one" "$d/each" "$d/ar" || return 1
  i=0; while [ $i -lt 100 ]; do printf '#include "parts.h"\n#define PART %d\n#include "part.c"\n' $i > "$d/src/a_long_name_$i.c"; echo "P($i)" >> "$d/src/list.h"; i=$((i + 1)); done
  GPUCC_TRACE=1 "$gpucc" "--arch=$1" $asm -Itests/shared "-I$d/src" -c --outdir "$d/one" "$d"/src/*.c tests/shared/main.c 2> "$d/trace.txt" || { cat "$d/trace.txt"; return 1; }
  [ $1 != D ] || grep -q "TRACE-PCH. Built" "$d/trace.txt" || { echo "the headers were not shared"; return 1; }
  GPUCC_NO_PCH=1 "$gpucc" "--arch=$1" $asm -Itests/shared "-I$d/src" -c --outdir "$d/each" "$d"/src/*.c tests/shared/main.c &&
  "$gpucc" "--arch=$1" $asm -Itests/shared "-I$d/src" -c --emit-archive "$d/ar/libparts.a" "$d"/src/*.c || return 1
  [ "$(ar t "$d/ar/libparts.a" | grep -c '^a_long_name_[0-9]*\.o$')" = 100 ] || { echo "ar does not list the 100 members"; return 1; }
  for objects in "$d/one/*.o" "$d/each/*.o" "$d/one/main.o $d/ar/libparts.a"; do
    "$cc" $objects -o "$d/run" && "$d/run" || return 1
    [ -z "$LINK" ] || { "$gpucc" $LINK $objects -o "$d/run" && "$d/run" || return 1; }
  done
}
# Files in assembly language, without any other assembler, in halves with those of CC, and what is refused
assembler() {
  d=$out/assembler; rm -rf "$d"; mkdir -p "$d/own" "$d/cc" || return 1
  GPUCC_AS=none PATH=/nonexistent "$gpucc" -c --outdir "$d/own" tests/asm/main.c tests/asm/sections.s tests/asm/instructions.s tests/asm/names.s || return 1
  for f in sections instructions names; do
    "$cc" -c tests/asm/$f.s -o "$d/cc/$f.o" || return 1
    for half in own cc; do readelf -sW "$d/$half/$f.o" | awk '$5 != "LOCAL" && $8 && $8 != "_GLOBAL_OFFSET_TABLE_" { print $8, $3, $4, $5, $6 }' | sort > "$d/$half/$f.names"; done
    diff "$d/own/$f.names" "$d/cc/$f.names" || return 1   # the names that other files see
  done
  for half in own cc; do
    "$cc" -no-pie "$d/own/main.o" "$d/$half"/[is]*.o -pthread -o "$d/run-$half" && "$d/run-$half" > "$d/$half.txt" || { cat "$d/$half.txt"; return 1; }
  done
  cmp "$d/own.txt" "$d/cc.txt" || return 1
  [ -z "$LINK" ] || { "$gpucc" $LINK tests/asm/main.c tests/asm/sections.s tests/asm/instructions.s -pthread -o "$d/run" && "$d/run" || return 1; }
  while IFS='|' read -r text want; do
    echo " $text" > "$d/bad.s"
    if PATH=/nonexistent "$gpucc" -c "$d/bad.s" -o "$d/bad.o" 2> "$d/bad.txt"; then echo "accepted: $text"; return 1; fi
    grep -F "bad.s:1:" "$d/bad.txt" | grep -qF -- "$want" || { echo "$text: expected: $want"; cat "$d/bad.txt"; return 1; }
  done < tests/asm/refused.txt
  tail -n 1 "$d/own.txt"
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
check asm_registers program asm_registers tests/asm_registers.c &
check assembler assembler &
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
  for t in align cleanup constructor labels macros not_reached static_address static_choice text int128 complex tgmath; do check "$t-$a" program "$t-$a" --arch=$a tests/portable/$t.c; done &
  check "tls-$a" tls $a &
  check "refused-$a" refused $a &
  check "shared-$a" shared $a &
  check "cxx-$a" cxx $a &
  [ -z "$LINK" ] || check "runtime-$a" runtime $a &
  [ $a = D ] && check "sycl-$a" sycl $a &
  wait
  check "openmp-$a" openmp $a
  check "openmp-runtime-$a" openmp_runtime $a
  check "vla-openmp-$a" program "vla-openmp-$a" --arch=$a -fopenmp tests/portable/vla.c
  check "align-openmp-$a" program "align-openmp-$a" --arch=$a -fopenmp tests/portable/align.c
done
if ls "$out"/*.failed > /dev/null 2>&1; then echo "some tests failed"; exit 1; fi
echo "all tests passed"
