#!/usr/bin/env python3
"""Random programs with initial values, sizeof and arrays of variable length.

usage: fuzz_arrays.py "GPUCC [flags]" [seed [seconds [directory]]]
Initial values are for random types: with and without inner braces, with designators, and with values that replace earlier
ones; for global, static and local variables. Each program prints all of it, and gcc is the reference. If clang is
installed, it decides when gpucc and gcc differ: gcc 13 puts some strings behind a designator at the wrong place.
Programs that differ are kept as DIRECTORY/arrays-bad-*.c.
"""
import os
import random
import shutil
import subprocess
import sys
import time

HEAD = """#include <stdio.h>
#include <string.h>
#define P(x) printf("%ld ", (long)(x))
#define N(x) (sizeof(x) / sizeof(x)[0])
static int one = 1, two = 2, three = 3;
static char text[] = "text";
"""
SCALARS = ["int", "int", "int", "unsigned char", "short", "long", "double", "float", "char *", "int *", "_Bool"]


class Struct:
    """name, and the members as (name, type, bits); an anonymous member has the name None"""
    def __init__(self, name, members):
        self.name, self.members = name, members


class Array:
    def __init__(self, of, n):
        self.of, self.n = of, n


def declare(t, name):
    if isinstance(t, Array): return declare(t.of, f"{name}[{'' if t.n is None else t.n}]")
    if isinstance(t, Struct): return f"struct {t.name} {name}"
    return f"{t} {name}"


class Program:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.structs, self.out, self.fields, self.literals = [], [HEAD], 0, False

    def type(self, depth=0, scalar=0.45):
        r = self.r
        if depth > 3 or r.random() < scalar: return r.choice(SCALARS)
        if r.random() < 0.55 or not self.structs:
            of = "char" if r.random() < 0.15 else self.type(depth + 1)
            return Array(of, r.randint(2, 9) if of == "char" else r.randint(1, 4))
        return r.choice(self.structs)

    def struct(self):
        r, members = self.r, []
        for _ in range(r.randint(1, 5)):
            self.fields += 1
            name, what = f"m{self.fields}", r.random()
            if what < 0.15:
                bits = r.randint(1, 9)
                members.append((name, r.choice(["unsigned", "int"]), bits))
                if r.random() < 0.3: members.append(("", "int", r.randint(1, 5)))  # int : 3;
            elif what < 0.25:
                inner = [(f"m{self.fields}{c}", self.type(2, 0.7), 0) for c in "ab"[:r.randint(1, 2)]]
                members.append((None, Struct("", inner), 0))
            else: members.append((name, self.type(1, 0.6), 0))
        s = Struct(f"s{len(self.structs)}", members)
        def line(m):
            if m[0] is None: return "struct { " + " ".join(map(line, m[1].members)) + " };"
            return declare(m[1], m[0]) + (f" : {m[2]}" if m[2] else "") + ";"
        self.out.append(f"struct {s.name} {{ {' '.join(map(line, members))} }};\n")
        self.structs.append(s)

    def value(self, t, local):
        r = self.r
        if t == "char *": return r.choice(["text", "text + 1", "0", '"abc"', '"de" "f"'])
        if t == "int *": return r.choice(["&one", "&two", "0", "&three"])
        if t in ("double", "float"): return r.choice(["1.5", "-2", "7", "0.25f", "3 / 2.0"] + ["two * 1.5"] * local)
        return r.choice(["1", "2", "3", "-1", "0", "'a'", "4 + 3", "(int)2.5", "sizeof(int)"] + ["two", "one + three"] * 2 * local)

    # Values in the order of the elements, without braces around them
    def flat(self, t, local):
        if isinstance(t, Array):
            if t.of == "char" and self.r.random() < 0.7: return [self.string(t.n)]
            return [v for _ in range(t.n) for v in self.flat(t.of, local)]
        if isinstance(t, Struct): return [v for m in t.members if m[0] != "" for v in self.flat(m[1], local)]
        return [self.value(t, local)]

    def string(self, n): return '"' + "".join(self.r.choice("abcxyz01") for _ in range(self.r.randint(0, n or 5))) + '"'

    def designator(self, t):
        """the text and the type of a part of t, and the types of the parts behind it"""
        r, text, behind = self.r, "", []
        while True:
            if isinstance(t, Array):
                n = t.n or 5
                i = last = r.randrange(n)
                if r.random() < 0.15: last = r.randrange(i, n)
                text += f"[{i} ... {last}]" if last > i or r.random() < 0.05 else f"[{i}]"
                behind = [t.of] * (n - 1 - last) + behind
                t = t.of
            else:
                members = [m for m in t.members if m[0] != ""]
                k = r.randrange(len(members))
                behind = [m[1] for m in members[k + 1:]] + behind
                if members[k][0] is None:
                    inner = members[k][1].members
                    i = r.randrange(len(inner))
                    behind = [m[1] for m in inner[i + 1:]] + behind
                    text, t = text + "." + inner[i][0], inner[i][1]
                else: text, t = text + "." + members[k][0], members[k][1]
            # What follows a designator into an array of char is not tested: see above, gcc.
            if not isinstance(t, (Array, Struct)) or getattr(t, "of", "") == "char" or r.random() < 0.6: return text, t, behind

    def braces(self, t, local, depth=0):
        r = self.r
        if not isinstance(t, (Array, Struct)):
            return f"{{ {self.value(t, local)} }}" if r.random() < 0.05 else self.value(t, local)
        if isinstance(t, Array) and t.of == "char" and r.random() < 0.7:
            return self.string(t.n) if r.random() < 0.8 else "{ " + self.string(t.n) + " }"
        # C does not say what is left of a compound literal if a designator names a part of it later.
        if isinstance(t, Struct) and depth and local and depth < 9 and self.literals and r.random() < 0.1:
            return f"(struct {t.name}){self.braces(t, local, 9)}" if t.name else "{ }"
        parts = [t.of] * (t.n or r.randint(1, 5)) if isinstance(t, Array) else [m[1] for m in t.members if m[0] != ""]
        items, style = [], r.random()
        if style < 0.25:
            items = self.flat(t if not isinstance(t, Array) or t.n else Array(t.of, len(parts)), local)
            items = items[:r.randint(1, len(items))] if r.random() < 0.4 else items
        else:
            for p in parts[:len(parts) if r.random() < 0.7 else r.randint(1, len(parts))]:
                if r.random() < 0.25 and isinstance(p, (Array, Struct)): items += self.flat(p, local)
                else: items.append(self.braces(p, local, depth + 1))
        if not self.literals and r.random() < 0.45:
            for _ in range(r.randint(1, 3)):
                text, p, behind = self.designator(t)
                items.append(f"{text} = {self.braces(p, local, depth + 1)}")
                if r.random() < 0.4:
                    for p in behind[:r.randint(1, 6)]: items += [self.braces(p, local, depth + 1)] if r.random() < 0.6 else self.flat(p, local)
        return "{ " + ", ".join(items) + (", }" if r.random() < 0.1 else " }")

    def table(self, t):
        """many elements, for the fast paths"""
        r, n = self.r, self.r.choice([20, 70, 300])
        items = [self.braces(t, False, 1) if r.random() < 0.85 else ", ".join(self.flat(t, False)) for _ in range(n)] if r.random() < 0.4 \
            else [self.braces(t, False, 1) for _ in range(n)]
        if r.random() < 0.4:
            for _ in range(r.randint(1, 5)): items.append(f"[{r.randrange(n)}] = {self.braces(t, False, 1)}")
        if r.random() < 0.15: items.insert(0, f"[0 ... {n - 1}] = {self.braces(t, False, 1)}, [0] = {self.braces(t, False, 1)}")
        return "{ " + ", ".join(items) + " }"

    def show(self, t, name, depth=0):
        if isinstance(t, Array):
            if t.of == "char": return f"for (int i = 0; i < (int)sizeof {name}; i++) P({name}[i]);"
            i = f"i{depth}"
            return f"for (int {i} = 0; {i} < (int)N({name}); {i}++) {{ {self.show(t.of, f'{name}[{i}]', depth + 1)} }}"
        if isinstance(t, Struct):
            return " ".join(self.show(m[1], f"{name}.{m[0]}" if m[0] else name, depth) for m in t.members if m[0] != "")
        if t == "char *": return f'printf("%s ", {name} ? {name} : "-");'
        if t == "int *": return f"P({name} ? *{name} : 0);"
        return f"P({name} * 8);" if t in ("double", "float") else f"P({name});"

    def sizes(self, names):
        """sizeof with and without parentheses"""
        r, all = self.r, []
        for name, t in names:
            e = name
            while True:
                all += [f"sizeof {e}", f"sizeof({e})"]
                if isinstance(t, Array):
                    all += [f"sizeof {e} / sizeof {e}[0]", f"sizeof *{e}", f"sizeof({e})[0]", f"sizeof &{e}", f"sizeof({e} + 1)"]
                    e, t = f"{e}[{r.randint(0, 1)}]", t.of
                elif isinstance(t, Struct):
                    m = r.choice([m for m in t.members if m[0]] or [None])
                    if m is None or m[2]: break
                    all += [f"sizeof (&{e})->{m[0]}", f"sizeof(struct {t.name})"] if t.name else []
                    e, t = f"{e}.{m[0]}", m[1]
                else:
                    if t.endswith("*"): all += [f"sizeof *{e}", f"sizeof {e}[0]"]
                    else: all += [f"sizeof +{e}", f"sizeof -{e} * 2", f"sizeof {e}++"] if t != "_Bool" else []
                    break
        return [r.choice(all) for _ in range(6)]

    def variable(self, k):
        """a function with arrays of variable length"""
        r = self.r
        elem = r.choice(["int", "char", "double", "short", "struct s0 *", "long"])
        dims = [r.choice(["n", "k", "n + 1", "k * 2", "3", "2", "(n + k) / 2", "n - 1"]) for _ in range(r.randint(1, 3))]
        value = {"struct s0 *": "0"}.get(elem)
        brackets = "".join(f"[{d}]" for d in dims)
        loops = "".join(f"for (int i{j} = 0; i{j} < {d}; i{j}++) " for j, d in enumerate(dims))
        at = "".join(f"[i{j}]" for j in range(len(dims)))
        number = " + ".join(f"i{j} * {r.randint(1, 9)}" for j in range(len(dims)))
        store = value or f"({elem})({number})"
        rest = "".join(f"[{d}]" for d in dims[1:])
        body = [f"long s = 0; {elem} v{brackets};" if r.random() < 0.7 else f"long s = 0; typedef {elem} type{brackets}; type v;",
                f"{loops} v{at} = {store};", f"{loops} s = s * 3 + (long)v{at};" if not value else f"{loops} s += v{at} == 0;"]
        args = ["v" + "[1]" * j for j in range(len(dims))]
        body.append("P(sizeof v); " + " ".join(f"P(sizeof {a}[0]);" for a in args))
        if len(dims) > 1 or r.random() < 0.5:
            body.append(f"{elem} (*p){rest} = v; for (; p < v + {dims[0]}; p++) s += p - v; p--; s += (p - 1 - &v[0]) * 100;")
            body.append(f"P((char *)(p + 1) - (char *)v); P((char *)&p[-1] - (char *)p); P(sizeof *p);")
            if not value: body.append(f"s += (long)(*p){'[1]' * (len(dims) - 1)}; ++(*p){'[1]' * (len(dims) - 1)}; s += (long)v[{dims[0]} - 1]{'[1]' * (len(dims) - 1)};"
                                      if len(dims) > 1 else "s += (long)*p; s += (long)v[n > 1];")
        param = r.choice([f"{elem} v{brackets}", f"{elem} v[]{rest}", f"{elem} (*v){rest}"])
        inner = f"static long g{k}(int n, int k, {param}) {{ long s = sizeof v[0]; {loops} s = s * 5 + (long)v{at}; return s; }}\n"
        body.append(f"s += g{k}(n, k, v);")
        if r.random() < 0.5:
            body.append(f"for (int t = 0; t < {r.choice([5, 3000])}; t++) {{ {elem} w[n * 1000 + t % 2]; memset(w, t, sizeof w); "
                        f"if (t % 3 == {r.randint(0, 2)}) {r.choice(['continue', 'goto next'])}; s += sizeof w; next:; }}")
        if r.random() < 0.3 and not value: body.append(f"s += ({{ {elem} w[n][2]; w[n - 1][1] = 5; w[n - 1][1]; }}) * 2;")
        return inner + f"static long f{k}(int n, int k) {{ {' '.join(body)} return s; }}\n"

    def text(self):
        r, main, names = self.r, [], []
        for _ in range(r.randint(1, 4)): self.struct()
        for k in range(r.randint(4, 9)):
            t = self.type(0, 0.1)
            if isinstance(t, Array) and r.random() < 0.4: t = Array(t.of, None)
            where = r.choice(["global", "static", "local", "local"])
            self.literals = where == "local" and r.random() < 0.3
            line = f"{declare(t, f'v{k}')} = {self.braces(t, where == 'local')};"
            if where == "global": self.out.append(line + "\n")
            else: main.append(("static " if where == "static" else "") + line)
            if where == "global": names.append((f"v{k}", t))
            main.append(self.show(t, f"v{k}") + ' puts("");')
        self.literals = False
        for k in range(r.randint(0, 3)):
            t = self.type(1, 0.3)
            if t == "char": t = "int"
            self.out.append(f"{r.choice(['', 'static '])}{declare(Array(t, None), f't{k}')} = {self.table(t)};\n")
            main.append(self.show(Array(t, None), f"t{k}") + ' puts("");')
        if names:
            for k, s in enumerate(self.sizes(names)):
                self.out.append(f"unsigned long z{k} = {s};\nchar y{k}[{s}];\n")
                main.append(f"P(z{k}); P(sizeof y{k}); P({s});")
        for k in range(r.randint(1, 4)):
            self.out.append(self.variable(k))
            main.append(f"P(f{k}({r.randint(3, 5)}, {r.randint(2, 4)})); P(f{k}(two + 1, three)); puts(\"\");")
        return "".join(self.out) + "int main(void) {\n" + "\n".join(main) + "\nreturn 0;\n}\n"


def run(command):
    try:
        p = subprocess.run(command, capture_output=True, timeout=20)
        return p.returncode, p.stdout
    except subprocess.TimeoutExpired:
        return "timeout", b""


def main():
    gpucc, seed = sys.argv[1].split(), int(sys.argv[2]) if len(sys.argv) > 2 else 1
    seconds, where = float(sys.argv[3]) if len(sys.argv) > 3 else 50, sys.argv[4] if len(sys.argv) > 4 else "."
    os.makedirs(where, exist_ok=True)
    c, mine, plain, optimized = (os.path.join(where, f"arrays{seed}{x}") for x in (".c", ".gpucc", ".gcc0", ".gcc1"))
    end, done, bad, undefined, refused, gcc = time.time() + seconds, 0, 0, 0, 0, 0
    while time.time() < end:
        n, result = done + bad + undefined + refused + gcc, None
        with open(c, "w") as f:
            f.write(Program(seed * 1000003 + n).text())
        if run(["gcc", "-w", "-O0", c, "-o", plain])[0] != 0:
            refused += 1  # the generator's fault, like the next one
            os.replace(c, os.path.join(where, "arrays-refused.c"))
            continue
        run(["gcc", "-w", "-O1", c, "-o", optimized])
        right = run([plain])
        if right[0] != 0 or right != run([optimized]): undefined += 1
        elif run(gpucc + [c, "-o", mine])[0] == 0 and (result := run([mine])) == right: done += 1
        elif result and shutil.which("clang") and run(["clang", "-w", c, "-o", plain])[0] == 0 and run([plain]) == result: gcc += 1
        else:
            bad += 1
            os.replace(c, os.path.join(where, f"arrays-bad-{seed}-{n}.c"))
    print(f"{done} programs right, {bad} wrong, {undefined} without a defined result, {refused} refused by gcc, "
          f"{gcc} where clang agrees with gpucc")
    return bad != 0 or done == 0


if __name__ == "__main__":
    sys.exit(main())
