#!/usr/bin/env python3
"""Checks machine code for Kepler cards (sm_35):  python3 scripts/kepler.py [-v] FILE...   (objects or programs from nvcc)

These cards keep the places where diverging threads meet again on a stack: SSY pushes one, and an instruction with .S
takes the top one and continues there. The optimizer of ptxas (CUDA 11.8) forgets to take a place off the stack where a
branch goes back to the start of a loop. A later .S then continues at the place that was left, in the wrong part of the
function. This follows the stack on all paths and names the functions where that happens.

The optimizer also lets one thread of 32 do an atomic addition for all: VOTE finds who takes part, one adds, and SHFL gives
the others its result. They must wait for it at a place from SSY. Where that is missing they read what the register held
before, and several threads get the same number. It happens in functions that call themselves."""
import os, re, shutil, subprocess, sys

LINE = re.compile(r"^\s*/\*([0-9a-f]{4,})\*/\s+(?:@(!?)(P\d|PT)\s+)?([A-Z][\w.]*)\s*([^;]*);")
PUSH = {"SSY": "sync", "PBK": "break", "PCNT": "continue"}
POP = {"BRK": "break", "CONT": "continue"}


def functions(path):
    tool = shutil.which("cuobjdump") or os.path.join(os.environ.get("CUDA_HOME", "/usr/local/cuda-11.8"), "bin", "cuobjdump")
    text = subprocess.run([tool, "-sass", path], capture_output=True, text=True).stdout
    name, code = None, []
    for line in text.splitlines():
        if "Function :" in line:
            if name: yield name, code
            name, code = line.split(":", 1)[1].strip(), []
        elif m := LINE.match(line):
            code.append((int(m[1], 16), m[3] not in (None, "PT"), m[4], m[5]))
    if name: yield name, code


def check(code):
    """Returns the addresses of the .S that can continue at a wrong place, and of the loops that leave more on the stack with
    every turn. Something left on it at a RET does no harm: that takes everything of the function away."""
    index = {at: i for i, (at, *_) in enumerate(code)}
    first, seen, taken = {}, set(), {}
    wrong, grows = set(), set()
    todo = [(0, ())]
    while todo:
        i, stack = todo.pop()
        if i >= len(code) or (i, stack) in seen: continue
        seen.add((i, stack))
        at, maybe, op, args = code[i]
        if len(stack) > len(first.setdefault(i, stack)) + 3:
            grows.add(at)
            continue
        parts = op.split(".")
        target = index.get(int(args.split()[0], 16)) if re.match(r"0x[0-9a-f]+\s*$", args) and parts[0] in ("BRA", *PUSH) else None
        onward = [(i + 1, stack)] if maybe else []
        if parts[0] in PUSH: todo.append((i + 1, stack + ((PUSH[parts[0]], target),)))
        elif parts[0] == "BRA": todo += onward + ([(target, stack)] if target is not None else [])
        elif parts[0] in ("RET", "EXIT"): todo += onward
        elif parts[0] in POP or parts[-1] == "S":
            kind, rest = POP.get(parts[0], "sync"), stack
            if kind != "sync":
                while rest and rest[-1][0] != kind: rest = rest[:-1]
            where = rest[-1] if rest else None
            if taken.setdefault(i, where) != where or where is None or where[0] != kind: wrong.add(at)
            todo += onward + ([(where[1], rest[:-1])] if where and where[1] is not None else [])
        else: todo.append((i + 1, stack))
    return wrong, grows


def unshared(code):
    """Returns the addresses of the SHFL that can run before the thread with the result is there, with the atomic operation."""
    index = {at: i for i, (at, *_) in enumerate(code)}
    place = lambda args: index.get(int(args.strip(), 16), -1) if re.match(r"0x[0-9a-f]+\s*$", args) else -1
    found = []
    for i, (at, maybe, op, args) in enumerate(code):
        if op != "VOTE.ANY": continue
        until = next((k for k in range(i, min(i + 60, len(code))) if code[k][2] == "SHFL.IDX"), None)
        atom = next((code[k][2] for k in range(i, until or i) if code[k][2].startswith("ATOM")), None)
        if not atom: continue
        for k in range(i, until):
            if code[k][1] and code[k][2] == "BRA" and k < place(code[k][3]) <= until:
                if not any(code[q][2] == "SSY" and k < place(code[q][3]) <= until for q in range(max(0, i - 40), k)):
                    found.append((code[until][0], atom))
                break
    return found


def main():
    verbose = "-v" in sys.argv
    bad = 0
    for path in [a for a in sys.argv[1:] if a != "-v"]:
        n = names = 0
        for name, code in functions(path):
            n += 1
            wrong, grows = check(code)
            alone = unshared(code)
            if not wrong and not grows and not alone: continue
            names += 1
            if verbose:
                name = subprocess.run(["c++filt", name], capture_output=True, text=True).stdout.strip().split("(")[0]
                for at, atom in alone[:2]: print(f"  {name}: SHFL at 0x{at:x} does not wait for {atom} ({len(alone)} places)")
                if wrong or grows: print(f"  {name}: " + (f"{len(wrong)} wrong places to continue, from 0x{min(wrong):x}" if wrong else f"the stack grows in the loop at 0x{min(grows):x}"))
        if not n: sys.exit(f"{path}: no machine code to read. Is nvdisasm installed (package cuda-nvdisasm-11-8)?")
        print(f"{path}: {names} of {n} functions are wrong")
        bad += names
    return bad != 0


if __name__ == "__main__": sys.exit(main())
