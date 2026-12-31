#!/bin/sh
# The same source must give the same object files and programs on every system:  sh scripts/compare.sh DIR...
# Then runs the programs, if this is an x86-64 Linux machine.
set -e
first=$1
for d in "$@"; do
  for f in "$first"/*.obj "$first"/*.run; do cmp "$f" "$d/$(basename "$f")"; done
  echo "$d: same as $first"
done
if [ "$(uname -sm)" = "Linux x86_64" ]; then
  chmod +x "$first"/*.run
  for p in "$first"/*.run; do
    case $p in */chevron.run) continue ;; esac
    "$p" > "$first/log.tmp" 2>&1 || { echo "$p: exit code $?"; tail -n 5 "$first/log.tmp"; exit 1; }
  done
  "$first/chevron.run" src/main.cu "$first/main.cpp"
  test -s "$first/main.cpp"
  echo "the programs in $first work: $(ls "$first"/*.run | wc -l)"
fi
