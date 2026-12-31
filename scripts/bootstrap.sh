#!/bin/sh
# gpucc builds itself in three stages:  sh scripts/bootstrap.sh GPUCC GENERATED_SOURCES EMBEDDED_C OUTPUT_DIR
# Stage 1 is GPUCC, which another compiler has built. It compiles all of gpucc's source to stage 2, and that compiles
# the same source again. Both have to write the same objects, byte by byte. Assembler and linker are gpucc's and cc's.
# `make bootstrap` calls it.
first=$1; gen=$2; embedded=$3; out=$4
units="frontend arch_abc arch_d arch_spirv arch_cxx main gpurt lex_opencl embedded"
export GPURT_WORKERS=1   # makes the output reproducible
# one COMPILER DIR UNIT
one() {
  case $3 in
    gpurt) src=portable/src/gpurt.cpp ;; lex_opencl) src=portable/src/lex_opencl.c ;; embedded) src=$embedded ;; *) src=$gen/$3.cpp ;;
  esac
  "$1" -Iportable/include -I"$gen" -DGPUCC_EMBEDDED -c "$src" -o "$2/$3.o" > "$2/$3.log" 2>&1 || { echo "bootstrap: $1 cannot compile $src"; head -5 "$2/$3.log"; echo > "$2/failed"; }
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
objects=; for u in $units; do objects="$objects $out/2/$u.o"; done
${CC:-cc} $objects -o "$out/gpucc" -pthread -ldl -lm -lstdc++ || exit 1
stage "$out/gpucc" "$out/3"
bad=0
for u in $units; do cmp "$out/2/$u.o" "$out/3/$u.o" || bad=1; done
[ $bad = 0 ] || { echo "bootstrap: the stages differ"; exit 1; }
echo "bootstrap: gpucc compiled all of its own source, and the result does it again with the same bytes: $out/gpucc"
