#!/bin/sh
# gpucc makes programs in C and C++ in a file system that has nothing but gpucc and their source:  sh scripts/nothing.sh GPUCC
# GPUCC has to be a static program with the C library inside. This needs bwrap (bubblewrap), or root for chroot.
[ -x "$1" ] || { echo "usage: sh scripts/nothing.sh GPUCC"; exit 2; }
root=$(mktemp -d) || exit 1
trap 'rm -rf "$root"' EXIT
mkdir "$root/tmp" && cp "$1" "$root/gpucc" && cp tests/c99_torture.c tests/portable/tgmath.c tests/cxx/exceptions.cpp tests/cxx/library.cpp tests/cxx/threads.cpp tests/openmp.c tests/openmp_runtime.c "$root/" || exit 1
if command -v bwrap > /dev/null; then inside() { bwrap --unshare-all --bind "$root" / "$@"; }
elif [ "$(id -u)" = 0 ]; then inside() { chroot "$root" "$@"; }
else inside() { sudo chroot "$root" "$@"; }
fi
for f in "$root"/*.c "$root"/*.cpp; do
  f=${f##*/}
  case $f in openmp*) flag=-fopenmp ;; *) flag= ;; esac
  inside /gpucc $flag "/$f" -o /program && inside /program > "$root/log" 2>&1 || { echo "FAILED  $f"; tail -n 5 "$root/log"; exit 1; }
  echo "ok      $f"
done
echo "$1 makes programs where there is nothing else"
