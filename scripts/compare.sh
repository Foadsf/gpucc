#!/bin/sh
# The same source must give the same object file on every system:  sh scripts/compare.sh DIR...
# Then links and runs the objects, if this is an x86-64 Linux machine. CC links them against musl.
set -e
first=$1
for d in "$@"; do
  for f in "$first"/*.o; do cmp "$f" "$d/$(basename "$f")"; done
  echo "$d: same as $first"
done
if [ "$(uname -sm)" = "Linux x86_64" ]; then
  ${CC:-musl-gcc} -static "$first/run.o" -o "$first/run"
  "$first/run"
  ${CC:-musl-gcc} -static "$first/chevron.o" -o "$first/chevron"
  "$first/chevron" src/main.cu "$first/main.cpp"
  test -s "$first/main.cpp"
  ${CC:-musl-gcc} -static "$first/big.o" -o "$first/big"
  "$first/big"
fi
