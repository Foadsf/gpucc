#!/bin/sh
# Programs for 64-bit ARM:  sh scripts/arm.sh GPUCC [OUTPUT_DIR]
# On such a computer with Linux, cc links them. On another one, CC names a compiler for ARM (aarch64-linux-gnu-gcc) and RUN
# an emulator (qemu-aarch64-static). CC also compiles one half of some programs, to see that both agree on calls.
# FLAGS are more options for gpucc, SECONDS_EACH is the time for each generator of random programs.
gpucc=$1
out=${2:-test-out}/arm
[ -x "$gpucc" ] || { echo "usage: sh scripts/arm.sh GPUCC [OUTPUT_DIR]"; exit 2; }
case $(uname -m) in
  aarch64|arm64) CC=${CC:-cc} signed= ;;
  # The references of the random programs are made by the gcc of this computer, where char has a sign.
  *) CC=${CC:-aarch64-linux-gnu-gcc -static} RUN=${RUN:-qemu-aarch64-static} signed=-fsigned-char ;;
esac
export CC RUN
time=${SECONDS_EACH:-30}
mkdir -p "$out" && out=$(cd "$out" && pwd) || exit 1
rm -f "$out"/*.failed

check() {
  name=$1; shift
  if "$@" > "$out/$name.log" 2>&1; then echo "ok      $name: $(tail -n 1 "$out/$name.log" | cut -c 1-100)"
  else echo "FAILED  $name"; tail -n 20 "$out/$name.log"; : > "$out/$name.failed"; fi
}
object() { "$gpucc" --target=aarch64-linux $FLAGS -c "$@"; }
program() { p=$out/$1; f=$2; shift 2; object "$@" "$f" -o "$p.o" && $CC "$p.o" -lm -pthread -o "$p" && $RUN "$p"; }
# The linker takes the OpenMP library of CC.
openmp() { object -fopenmp "tests/$1.c" -o "$out/$1.o" && $CC "$out/$1.o" -fopenmp -lm -o "$out/$1" && for n in 1 2 4 13; do OMP_NUM_THREADS=$n $RUN "$out/$1" || return 1; done; }
# The same programs with gpucc's own library, which it makes here as well.
own_openmp() {
  object include/support/openmp.c -o "$out/library.o" || return 1
  for p in openmp openmp_runtime; do
    object -fopenmp tests/$p.c -o "$out/own-$p.o" && $CC "$out/own-$p.o" "$out/library.o" -lm -pthread -o "$out/own-$p" || return 1
    for n in 1 2 4 13; do OMP_NUM_THREADS=$n $RUN "$out/own-$p" || return 1; done
  done
}
# asm statements: the test itself has to be right, so CC goes first.
asm() {
  $CC -w -O1 -fno-pie -no-pie tests/aarch64/asm_statements.c -o "$out/asm-cc" && $RUN "$out/asm-cc" || { echo "with CC"; return 1; }
  object tests/aarch64/asm_statements.c -o "$out/asm.o" && $CC -no-pie "$out/asm.o" -o "$out/asm" && $RUN "$out/asm"
}
assembler() {
  object --outdir "$out/assembler.d" tests/aarch64/main.c tests/aarch64/functions.s tests/aarch64/instructions.s &&
  $CC -no-pie "$out/assembler.d/main.o" "$out/assembler.d/functions.o" "$out/assembler.d/instructions.o" -o "$out/assembler" && $RUN "$out/assembler"
}
tls() {
  object -DOTHER tests/tls.c -o "$out/tls-a.o" && object tests/tls.c -o "$out/tls-b.o" &&
  $CC -w -c -DOTHER tests/tls.c -o "$out/tls-c.o" && $CC -w -c tests/tls.c -o "$out/tls-d.o" || return 1
  for pair in "a b" "a d" "c b"; do for how in -pie -no-pie; do
    case "$CC" in *-static*) [ $how = -pie ] && continue ;; esac
    $CC $how "$out/tls-${pair% *}.o" "$out/tls-${pair#* }.o" -pthread -o "$out/tls" && $RUN "$out/tls" || return 1
  done; done
}
refused() {
  n=0
  for f in tests/errors/*.c tests/errors/aarch64/*; do
    case $f in tests/errors/asm*) continue ;; esac                        # of x86
    if object "$f" -o "$out/bad.o" 2> "$out/bad.txt"; then echo "$f: accepted"; return 1; fi
    grep -qF "$(sed -n 's,^// ERROR: ,,p' "$f")" "$out/bad.txt" || { echo "$f:"; cat "$out/bad.txt"; return 1; }
    n=$((n + 1))
  done
  echo "$n wrong programs refused"
}
# What the generators of random programs start as the compiler: it makes files that this computer can run.
cat > "$out/compiler" <<END
#!/bin/sh
# gpucc for ARM: FILE... [OPTION...] -o PROGRAM
object= libraries=
for a; do case \$last in -o) program=\$a ;; esac; case \$a in -fopenmp) libraries=-fopenmp ;; -c) object=1 ;; esac; last=\$a; done
set -- --target=aarch64-linux $FLAGS $signed "\$@"
[ -z "\$object" ] || exec "$(cd "$(dirname "$gpucc")" && pwd)/$(basename "$gpucc")" "\$@"
"$(cd "$(dirname "$gpucc")" && pwd)/$(basename "$gpucc")" -c "\$@" -o "\$program.o" && $CC "\$program.o" \$libraries -lm -pthread -o "\$program.arm" || exit 1
{ echo '#!/bin/sh'; echo "exec $RUN '\$(cd "\$(dirname "\$program")" && pwd)/\$(basename "\$program").arm' \"\\\$@\""; } > "\$program.sh"
chmod +x "\$program.sh" && mv "\$program.sh" "\$program"
END
chmod +x "$out/compiler"
random() { mkdir -p "$out/random/$1" && CC=gcc python3 "scripts/fuzz_$1.py" "$out/compiler" "$2" "$time" "$out/random/$1"; }

check c99 program c99 tests/c99_torture.c &
for f in tests/portable/*.c; do
  n=$(basename "$f" .c)
  check "$n" program "$n" "$f" -DNO_ASM
done &
check tls tls &
check asm asm &
check assembler assembler &
check refused refused &
wait
check openmp openmp openmp
check openmp-runtime openmp openmp_runtime
check own-openmp own_openmp
if command -v python3 gcc > /dev/null; then
  check random-calls python3 scripts/fuzz_calls.py "$gpucc --target=aarch64-linux $FLAGS" 1 "$time" "$out/random/calls" &
  check random-numbers random numbers 1 &
  check random-arrays random arrays 1 &
  check random-locals random locals 1 &
  wait
  check random-openmp random openmp 1
fi
if ls "$out"/*.failed > /dev/null 2>&1; then echo "some tests failed"; exit 1; fi
echo "all programs for ARM passed"
