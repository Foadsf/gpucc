#!/usr/bin/env python3
"""Damaged object files and archives must give a message or a program, but never crash or hang gpucc's linker.

usage: fuzz_link.py GPUCC SEED COUNT [DIRECTORY]      (sh scripts/link.sh GPUCC TEST_OUTPUT makes the files: DIRECTORY/*.o, *.a)
"""
import os, random, struct, subprocess, sys

gpucc, seed, count = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
where = sys.argv[4] if len(sys.argv) > 4 else "test-out/link"
FILES = ["a.o", "b.o", "b.noplt.o", "b.debug.o", "c.own.o", "libplain.a", "libnoindex.a", "libown.a"]
VALUES = [0, 1, 2, 3, 7, 8, 0xff, 0x7fff, 0xffff, 0x7fffffff, 0xffffffff, 0x7fffffffffffffff, 0xffffffffffffffff, 0xfffffffffffffff0]
env = dict(os.environ, ASAN_OPTIONS="detect_leaks=0:allocator_may_return_null=0")


def damage(r, data):
    b = bytearray(data)
    for _ in range(r.choice([1, 1, 2, 5])):
        kind = r.randrange(5)
        if kind == 0:
            b[r.randrange(len(b))] ^= 1 << r.randrange(8)
        elif kind == 1:
            del b[r.randrange(1, len(b)):]
        elif b[:4] == b"\x7fELF" and len(b) >= 64:   # a field of a section header, or of a table
            at, n = struct.unpack_from("<Q", b, 40)[0], struct.unpack_from("<H", b, 60)[0]
            if not n or at + 64 * n > len(b):
                continue
            h = at + 64 * r.randrange(n)
            if kind == 4:
                off, size = struct.unpack_from("<QQ", b, h + 24)
                if size >= 8 and off + size <= len(b):
                    h = off + r.randrange(size // 4) * 4
                    struct.pack_into("<I", b, min(h, len(b) - 4), r.choice(VALUES) & 0xffffffff)
                continue
            f, w = r.choice([(0, 4), (4, 4), (8, 8), (24, 8), (32, 8), (40, 4), (44, 4), (48, 8), (56, 8)])
            v = r.choice(VALUES + [r.randrange(len(b))])
            struct.pack_into("<I" if w == 4 else "<Q", b, h + f, v & (2 ** (8 * w) - 1))
        else:
            b[r.randrange(min(len(b), 400))] = r.randrange(256)
    return bytes(b)


bad = messages = programs = 0
for i in range(seed, seed + count):
    r = random.Random(i)
    name = r.choice(FILES)
    p = os.path.join(where, "damaged-" + name)
    open(p, "wb").write(damage(r, open(os.path.join(where, name), "rb").read()))
    use = [os.path.join(where, f) for f in ["a.o", "b.o", "c.o", "d.o"]]
    if name[0] in "ab":
        use["ab".index(name[0])] = p
    elif name[0] == "c":
        use[2] = p
    else:
        use[2:] = [p]
    out = os.path.join(where, "damaged")
    try:
        q = subprocess.run([gpucc, "-fuse-ld=gpucc", *use, "-o", out], stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, timeout=60, env=env)
        ok = q.returncode in (0, 1) and (q.returncode == 0 or q.stderr) and b"Sanitizer" not in q.stderr and b"runtime error" not in q.stderr
        messages += q.returncode == 1
        programs += q.returncode == 0
        text = q.stderr.decode(errors="replace")[-1500:]
    except subprocess.TimeoutExpired:
        ok, text = False, "no end after 60 s"
    if not ok:
        bad += 1
        os.replace(p, os.path.join(where, "crash-%d-%s" % (i, name)))
        print("seed %d, %s:\n%s" % (i, name, text))
        if bad >= 5:
            break
print("%d damaged files: %d messages, %d programs, %d crashes" % (messages + programs + bad, messages, programs, bad))
sys.exit(bad != 0)
