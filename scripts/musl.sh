#!/bin/sh
# A C library made by gpucc alone:  sh scripts/musl.sh GPUCC MUSL_SOURCE OUTPUT_DIR
# MUSL_SOURCE is the unpacked source of musl 1.2.5, https://musl.libc.org. The result is a directory for --sysroot:
#   gpucc -nostdinc -I OUTPUT_DIR/include -static --sysroot=OUTPUT_DIR program.c -o program
# gpucc's `long double` has the precision of `double`, so the library is built for such a type, as musl has it on ARM: its C
# versions of the functions for long double take the place of those for the x87 unit. The functions of <complex.h> are left
# out, because gpucc has no complex numbers yet.
[ $# = 3 ] || { echo "usage: sh scripts/musl.sh GPUCC MUSL_SOURCE OUTPUT_DIR"; exit 2; }
gpucc=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$3" && out=$(cd "$3" && pwd) || exit 1
cd "$2" || exit 1
[ -f src/internal/libc.h ] || { echo "musl.sh: $2 is not the source of musl"; exit 2; }
arch=x86_64
rm -rf "$out/include" "$out/lib" "$out/private"
mkdir -p "$out/include" "$out/lib" "$out/private/bits"

# Headers: those of all processors, then those of this one, then the ones that musl's Makefile makes
cp -r include/. "$out/include/" && rm -f "$out/include"/*.in && mkdir -p "$out/include/bits"
cp arch/generic/bits/*.h "$out/include/bits/"
cp arch/$arch/bits/*.h "$out/include/bits/" && cp arch/arm/bits/float.h "$out/include/bits/"
cp arch/arm/bits/float.h "$out/private/bits/"                       # found before the one in arch/$arch
sed -f tools/mkalltypes.sed arch/$arch/bits/alltypes.h.in include/alltypes.h.in > "$out/include/bits/alltypes.h"
{ cat arch/$arch/bits/syscall.h.in; sed -n -e s/__NR_/SYS_/p arch/$arch/bits/syscall.h.in; } > "$out/include/bits/syscall.h"
echo "#define VERSION \"$(cat VERSION)\"" > "$out/private/version.h"

# Sources: a file for this processor replaces the one of the same name for all of them.
files=$(ls src/*/*.c src/malloc/mallocng/*.c | grep -v '^src/complex/')
for f in src/*/$arch/*.[csS]; do
  case $f in src/math/*.s) continue ;; esac                        # x87
  grep -q '"[=+]*t"\|long double' "$f" && continue                  # x87
  name=${f##*/}
  files="$(echo "$files" | grep -v "^$(dirname "$(dirname "$f")")/${name%.*}\.c\$")
$f"
done
flags="-nostdinc -D_XOPEN_SOURCE=700 -I$out/private -Iarch/$arch -Iarch/generic -Isrc/include -Isrc/internal -I$out/include"
own() { PATH=/nonexistent "$gpucc" "$@"; }                          # so no other compiler, assembler or linker
own $flags -c --emit-archive "$out/lib/libc.a" $files || exit 1
own $flags -c --outdir "$out/lib" crt/crt1.c crt/$arch/crti.s crt/$arch/crtn.s || exit 1
for l in m pthread rt dl util resolv crypt xnet; do printf '!<arch>\n' > "$out/lib/lib$l.a"; done
rm -rf "$out/private"
echo "musl.sh: $(echo "$files" | wc -l) files of musl $(cat VERSION) compiled, assembled and archived by gpucc: $out"
