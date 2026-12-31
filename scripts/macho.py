#!/usr/bin/env python3
"""macOS executables without a Mac.

    macho.py align FILE...                     round segments with zeroed memory up to whole pages, before signing
    macho.py check [--identifier ID] FILE...   structure, libraries and every page hash of the signature

Zig leaves the size of the last writable segment as it is. macOS rounds it up, Darling does not map the last page.
The checks share no code with the linker (zig), the signer (rcodesign) or the merger (llvm-lipo).
"""
import hashlib
import struct
import sys

CPU = {0x01000007: ("x86_64", 0x1000), 0x0100000C: ("arm64", 0x4000)}
LC_SEGMENT_64, LC_CODE_SIGNATURE, LC_BUILD_VERSION, LC_RPATH = 0x19, 0x1D, 0x32, 0x8000001C
DYLIBS = {0x0C, 0x20, 0x80000018, 0x8000001F, 0x80000023}
MAX_SYSTEM = 11 << 16  # macOS 11.0


def commands(b, base):
    magic, cpu, _, kind, n = struct.unpack_from("<5I", b, base)
    if magic != 0xFEEDFACF or cpu not in CPU or kind != 2:
        sys.exit("not a 64-bit macOS executable")
    at = base + 32
    for _ in range(n):
        cmd, size = struct.unpack_from("<2I", b, at)
        yield cmd, at, size
        at += size


def slices(b):
    if struct.unpack_from(">I", b, 0)[0] != 0xCAFEBABE:
        return [(0, len(b))]
    n = struct.unpack_from(">I", b, 4)[0]
    return [struct.unpack_from(">2I", b, 8 + 20 * i + 8) for i in range(n)]


def align(path):
    b = bytearray(open(path, "rb").read())
    page = CPU[struct.unpack_from("<I", b, 4)[0]][1]
    segments = [at for cmd, at, _ in commands(b, 0) if cmd == LC_SEGMENT_64]
    starts = [struct.unpack_from("<Q", b, at + 24)[0] for at in segments]
    for at, start in zip(segments, starts):
        size, _, in_file = struct.unpack_from("<3Q", b, at + 32)
        if size == in_file:
            continue  # dyld wants both sizes of a segment with code to be the same
        new = (size + page - 1) & -page
        if any(start < other < start + new for other in starts):
            sys.exit(f"{path}: no room to align a segment")
        struct.pack_into("<Q", b, at + 32, new)
    open(path, "wb").write(b)


def check_signature(b, at, identifier):
    """b is one slice; at is the offset of its signature."""
    magic, _, count = struct.unpack_from(">3I", b, at)
    assert magic == 0xFADE0CC0, "no signature"
    where = [struct.unpack_from(">2I", b, at + 12 + 8 * i) for i in range(count)]
    directories = [at + o for t, o in where if t == 0 or 0x1000 <= t < 0x1010]
    assert directories, "no code directory"
    for cd in directories:
        magic, _, _, _, hashes, ident, _, slots, limit = struct.unpack_from(">9I", b, cd)
        hash_size, hash_type, _, log_page = struct.unpack_from("4B", b, cd + 36)
        assert magic == 0xFADE0C02 and limit == at, "the signature does not cover the file"
        name = b[cd + ident:b.index(b"\0", cd + ident)].decode()
        assert identifier in (None, name), f"signed as {name}"
        digest = {1: hashlib.sha1, 2: hashlib.sha256}[hash_type]
        step = 1 << log_page
        assert slots == (limit + step - 1) // step, "wrong number of pages"
        for i in range(slots):
            want = b[cd + hashes + i * hash_size:cd + hashes + (i + 1) * hash_size]
            assert digest(b[i * step:min((i + 1) * step, limit)]).digest()[:hash_size] == want, f"page {i} differs"
    return name


def thread_sections(b, at):
    """address and alignment of the thread-local sections in a segment"""
    for i in range(struct.unpack_from("<I", b, at + 64)[0]):
        address, _, _, power, _, _, flags = struct.unpack_from("<2Q5I", b, at + 72 + 80 * i + 32)
        if flags & 0xFF in (0x11, 0x12):  # with initial values, zeroed
            yield address, 1 << power


def check(path, identifier):
    whole = open(path, "rb").read()
    for offset, size in slices(whole):
        b = whole[offset:offset + size]
        arch, page = CPU[struct.unpack_from("<I", b, 4)[0]]
        libs, name, system, local = [], None, None, []
        for cmd, at, _ in commands(b, 0):
            if cmd == LC_SEGMENT_64:
                address, length, _, in_file, protection = struct.unpack_from("<4QI", b, at + 24)
                assert address % page == 0 and (length % page == 0 or length == in_file), "a segment is not aligned"
                assert length == in_file or not protection & 4, "a segment with code has zeroed memory"
                local += thread_sections(b, at)
            elif cmd in DYLIBS:
                start = at + struct.unpack_from("<I", b, at + 8)[0]
                libs.append(b[start:b.index(b"\0", start)].decode())
            elif cmd == LC_BUILD_VERSION:
                system = struct.unpack_from("<I", b, at + 12)[0]
            elif cmd == LC_CODE_SIGNATURE:
                name = check_signature(b, struct.unpack_from("<I", b, at + 8)[0], identifier)
            assert cmd != LC_RPATH, "has a library path"
        # Each thread has a copy from malloc, which starts with the first of these sections.
        if local:
            need = max(a for _, a in local)
            assert need <= 16 and min(local)[0] % need == 0, f"{arch}: thread-local variables are not aligned: {local}"
        assert libs == ["/usr/lib/libSystem.B.dylib"], f"needs {libs}"
        assert name, "not signed"
        assert system is not None and system <= MAX_SYSTEM, "needs a newer macOS"
        print(f"{path}: {arch}, macOS {system >> 16}.{system >> 8 & 255}, signed as {name}, only libSystem")


args = sys.argv[1:]
if args[:1] == ["align"]:
    for f in args[1:]:
        align(f)
elif args[:1] == ["check"]:
    want = args[2] if args[1] == "--identifier" else None
    for f in args[3 if want else 1:]:
        try:
            check(f, want)
        except AssertionError as e:
            sys.exit(f"{f}: {e}")
else:
    sys.exit(__doc__)
