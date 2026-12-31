#!/bin/sh
# gpucc builds itself in three stages:  sh scripts/bootstrap.sh GPUCC GENERATED_SOURCES EMBEDDED_C OUTPUT_DIR
# Stage 1 is GPUCC, which another compiler has built. It compiles all of gpucc's source to stage 2, and that compiles
# the same source again. Both have to write the same objects, byte by byte, and the same program: gpucc is also the
# assembler and the linker. The C library and what is under C++ (new, exceptions) come from the system's archives, or, with
# LIBC=--sysroot=DIR, from the C library that scripts/musl.sh has put there and from gpucc itself: then nothing else has a
# part. LIBC=-mmusl takes the C library inside GPUCC, for which EMBEDDED_C must have one too.
# `make bootstrap` calls it.
first=$1; gen=$2; embedded=$3; out=$4
units="frontend arch_abc arch_d arch_spirv arch_cxx main gpurt lex_opencl embedded"
export GPURT_WORKERS=1   # makes the output reproducible
# one COMPILER DIR UNIT
one() {
  case $3 in
    gpurt) src=portable/src/gpurt.cpp ;; lex_opencl) src=portable/src/lex_opencl.c ;; embedded) src=$embedded ;; *) src=$gen/$3.cpp ;;
  esac
  "$1" $LIBC -Iportable/include -I"$gen" -DGPUCC_EMBEDDED -DGPUCC_STATIC -c "$src" -o "$2/$3.o" > "$2/$3.log" 2>&1 || { echo "bootstrap: $1 cannot compile $src"; head -5 "$2/$3.log"; echo > "$2/failed"; }
}
# stage COMPILER DIR: the biggest unit runs beside the others
stage() {
  rm -rf "$2"; mkdir -p "$2"
  one "$1" "$2" arch_d &
  for u in frontend arch_abc; do one "$1" "$2" $u; done &
  for u in $units; do case $u in arch_d|frontend|arch_abc) ;; *) one "$1" "$2" $u ;; esac; done &
  wait
  [ ! -e "$2/failed" ] || exit 1
}
stage "$first" "$out/2"
# program COMPILER STAGE
program() {
  objects=; for u in $units; do objects="$objects $out/$2/$u.o"; done
  "$1" $LIBC -fuse-ld=gpucc $objects -o "$out/$2/gpucc" -lstdc++ -lm -pthread || exit 1
}
program "$first" 2
stage "$out/2/gpucc" "$out/3"
program "$out/2/gpucc" 3
bad=0
for f in $units; do cmp "$out/2/$f.o" "$out/3/$f.o" || bad=1; done
cmp "$out/2/gpucc" "$out/3/gpucc" || bad=1
cp "$out/3/gpucc" "$out/gpucc" || bad=1
[ $bad = 0 ] || { echo "bootstrap: the stages differ"; exit 1; }
echo "bootstrap: gpucc compiled and linked all of its own source, and the result does it again with the same bytes: $out/gpucc"
