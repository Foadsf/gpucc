#!/bin/sh
# gpucc's linker against the one of the system:  sh scripts/link.sh GPUCC [OUTPUT_DIR]
# Static programs from objects of gpucc and of $CC, from all kinds of archives, and the messages for what cannot be linked.
gpucc=$1
out=${2:-test-out}/link
cc=${CC:-cc}
cxx=${CXX:-c++}
mkdir -p "$out"
failed=0
bad() { echo "FAILED: $1"; failed=1; }
link() { "$gpucc" -fuse-ld=gpucc "$@"; }
src=tests/link

for f in a b c d; do "$cc" -w -O1 -c $src/$f.c -o "$out/$f.o" || exit 1; "$cc" -w -fPIC -fcommon -O1 -c $src/$f.c -o "$out/$f.pic.o" || exit 1; done
"$cc" -w -O1 -fcommon -c $src/a.c -o "$out/a.o" && "$cc" -w -O1 -fcommon -c $src/b.c -o "$out/b.o" || exit 1
"$cc" -w -fPIC -fcommon -fno-plt -O2 -c $src/b.c -o "$out/b.noplt.o" || exit 1
"$cc" -w -fcommon -g -O0 -ffunction-sections -fdata-sections -c $src/b.c -o "$out/b.debug.o" || exit 1
for f in c d; do "$gpucc" -c $src/$f.c -o "$out/$f.own.o" || exit 1; done
rm -f "$out"/*.a
ar rcs "$out/libplain.a" "$out/d.o" "$out/c.o"
ar rcST "$out/libthin.a" "$out/d.o" "$out/c.o"
ar rcS "$out/libnoindex.a" "$out/d.o" "$out/c.o"
"$gpucc" $src/d.c $src/c.c --emit-archive "$out/libown.a" > /dev/null 2>&1 || bad "archive of gpucc"
echo "/* a list, as glibc has them */ GROUP ( libplain.a AS_NEEDED ( libown.a ) )" > "$out/liblist.a"
"$cc" -static "$out/a.o" "$out/b.o" "$out/d.o" "$out/c.o" -o "$out/ref" && "$out/ref" > "$out/ref.txt" || exit 1

# run NAME ARGUMENTS...: the program has to say the same as that of the system's linker
n=0
run() {
  name=$1; shift
  if link "$@" -o "$out/$name" > "$out/$name.log" 2>&1 && "$out/$name" > "$out/$name.txt" 2>&1 && cmp -s "$out/$name.txt" "$out/ref.txt"; then n=$((n + 1))
  else bad "$name"; head -n 5 "$out/$name.log"; diff "$out/$name.txt" "$out/ref.txt" | head -n 5; fi
}
run objects "$out/a.o" "$out/b.o" "$out/d.o" "$out/c.o"
run pic "$out/a.pic.o" "$out/b.pic.o" "$out/d.pic.o" "$out/c.pic.o"
run noplt "$out/a.pic.o" "$out/b.noplt.o" "$out/d.own.o" "$out/c.own.o"
run debug "$out/a.o" "$out/b.debug.o" "$out/d.o" "$out/c.o"
run stripped "$out/a.o" "$out/b.o" "$out/d.o" "$out/c.o" -s
for l in plain thin noindex own list; do run "lib$l" "$out/a.o" "$out/b.o" "-L$out" "-l$l"; done
run whole "$out/a.o" "$out/b.o" "-L$out" -Wl,--whole-archive -lplain -Wl,--no-whole-archive
run source -DNO_COMMON $src/a.c "$out/b.o" "-L$out" -lplain -lm -pthread
readelf -SW "$out/debug" 2> /dev/null | grep -q debug_info || bad "tables for debuggers are missing"
[ -x "$out/stripped" ] && [ "$(wc -c < "$out/stripped")" -lt "$(wc -c < "$out/objects")" ] || bad "-s"

# refused MESSAGE ARGUMENTS...
refused() {
  want=$1; shift
  rm -f "$out/no"
  if link "$@" -o "$out/no" > "$out/no.txt" 2>&1; then bad "linked, but should say: $want"
  elif [ -e "$out/no" ] || ! grep -qF -- "$want" "$out/no.txt"; then bad "should say: $want"; cat "$out/no.txt"
  else n=$((n + 1)); fi
}
echo 'int gone(void); int main(void) { return gone(); }' > "$out/gone.c"
echo "this is a text" > "$out/text.a"
head -c 700 "$out/b.o" > "$out/cut.o"
refused "undefined reference to 'helper' in function 'from_c'" "$out/a.o" "$out/b.o" "$out/c.o"
refused "gone.c: undefined reference to 'gone' in function 'main'" "$out/gone.c"
refused "'helper' is defined twice" "$out/a.o" "$out/b.o" "$out/c.o" "$out/d.o" "$out/d.own.o"
refused "there is no static library for -lnowhere" "$out/a.o" -lnowhere
refused "this is no object file, archive or list of them" "$out/a.o" "$out/text.a"
refused "this object file is damaged" "$out/a.o" "$out/cut.o"
refused "does not know this option: -shared" -shared "$out/a.o"
run muldefs "$out/a.o" "$out/b.o" "$out/c.o" "$out/d.o" "$out/d.own.o" -Wl,-z,muldefs

[ $failed = 0 ] || exit 1
echo "$n links, as with $cc"
