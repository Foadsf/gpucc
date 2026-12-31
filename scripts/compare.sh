#!/bin/sh
# The same source must give the same object file on every system:  sh scripts/compare.sh DIR...
# Then links and runs the objects, if this is an x86-64 Linux machine. CC links them against musl.
set -e
first=$1
for d in "$@"; do
  for f in "$first"/*.o "$first"/*.obj; do cmp "$f" "$d/$(basename "$f")"; done
  echo "$d: same as $first"
done
if [ "$(uname -sm)" = "Linux x86_64" ]; then
  for o in "$first"/*.o; do ${CC:-musl-gcc} -static -pthread "$o" -o "${o%.o}"; done
  for p in run big init params values many atomics known int128 complex tgmath; do "$first/$p"; done
  "$first/chevron" src/main.cu "$first/main.cpp"
  test -s "$first/main.cpp"
  echo "the programs in $first work"
fi
