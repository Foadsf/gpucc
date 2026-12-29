#!/bin/sh
# Checks an executable on the system it is made for:  sh scripts/smoke.sh PATH [OUTPUT_DIR]
# The object files in OUTPUT_DIR must be the same on every system: scripts/compare.sh checks that.
set -e
bin=$1
out=${2:-smoke-out}
case $bin in */*) ;; *) bin=./$bin ;; esac
mkdir -p "$out"
"$bin" --version

# With one worker the output is reproducible. The headers are the ones inside the executable.
for f in portable/tools/chevron.c tests/portable/run.c tests/portable/big.c; do
  o=$out/$(basename "$f" .c).o
  GPURT_WORKERS=1 "$bin" -c -nostdinc "-I<gpucc>/libc" "$f" -o "$o"
  "$bin" -c -nostdinc "-I<gpucc>/libc" "$f" -o "$out/parallel.tmp"   # all processors
done
rm -f "$out/parallel.tmp"

# Wrong programs are refused, with the place, and leave no object file.
n=0
for f in tests/errors/*.c; do
  want=$(sed -n 's,^// ERROR: ,,p' "$f" | tr -d '\r')
  rm -f "$out/bad.tmp"
  if "$bin" -c "$f" -o "$out/bad.tmp" 2> "$out/bad.log"; then echo "$f: accepted"; exit 1; fi
  if ! grep -qF "$want" "$out/bad.log"; then echo "$f: expected: $want"; cat "$out/bad.log"; exit 1; fi
  if [ -s "$out/bad.tmp" ]; then echo "$f: left an object file"; exit 1; fi
  n=$((n + 1))
done
rm -f "$out/bad.log" "$out/bad.tmp"
echo "$bin works: $n wrong programs refused"
