#!/usr/bin/env python3
"""Random programs whose local variables change directly, through pointers, in calls and inside conditions.

usage: fuzz_locals.py "GPUCC [flags]" [seed [seconds [directory]]]
gpucc keeps track of local variables with known values. Each program prints what it reads, and gcc is the reference.
Programs that differ are kept as DIRECTORY/locals-bad-*.c.
"""
import os
import random
import subprocess
import sys
import time

HEAD = """#include <stdio.h>
#define P(n, x) printf("%d:%ld ", n, (long)(x))
static int calls;
static int put(int *p, int v) { calls++; *p = v; return v; }
static int zero(int *p) { calls++; *p = 0; return 0; }
static int bump(int *p) { return (*p)++; }
static void point(int **q, int *to) { *q = to; }
struct s { int *p; int v; int a[2]; };
"""


class Function:
    def __init__(self, r, n):
        self.r, self.n, self.at, self.loops, self.fresh = r, n, 0, 0, []

    def var(self):
        if self.fresh and self.r.random() < 0.6: return self.r.choice(self.fresh)
        return self.r.choice(["a", "b", "c", "a", "b", "s.v", "s.a[1]", "u"])

    def signed(self):  # something whose address is an int *
        if self.fresh and self.r.random() < 0.6: return self.r.choice(self.fresh)
        return self.r.choice(["a", "b", "c", "s.v", "s.a[0]", "s.a[1]"])

    def pointer(self):
        return self.r.choice(["p", "q", "s.p", "*pp"])

    def lvalue(self):
        return self.r.choice([self.var(), self.var(), f"*{self.pointer()}"])

    def value(self, depth=0):
        r = self.r
        k = r.randrange(9 if depth < 2 else 3)
        if k == 0: return str(r.randint(0, 3))
        if k <= 2: return self.lvalue()
        if k == 3: return f"({self.value(depth + 1)} {r.choice(['+', '-', '^', '&', '|'])} {r.randint(0, 5)})"
        return self.condition(depth + 1)

    def condition(self, depth=0):
        r = self.r
        k = r.randrange(12 if depth < 3 else 5)
        if k == 0: return f"!{self.lvalue()}"
        if k == 1: return f"({self.lvalue()} {r.choice(['==', '!=', '<', '>'])} {r.randint(0, 3)})"
        if k == 2: return f"put(&{self.signed()}, {r.randint(0, 3)})"
        if k == 3: return f"({self.lvalue()} = {r.randint(0, 3)})"
        if k == 4: return f"{r.choice(['zero', 'bump'])}({r.choice(['&' + self.signed(), self.pointer()])})"
        if k == 5: return f"(({self.lvalue()})++)"
        if k <= 8: return f"({self.condition(depth + 1)} {r.choice(['&&', '||'])} {self.condition(depth + 1)})"
        if k == 9: return f"({self.condition(depth + 1)} ? {self.value(depth + 1)} : {self.value(depth + 1)})"
        if k == 10: return f"({self.condition(depth + 1)}, {self.condition(depth + 1)})"
        return f"!{self.condition(depth + 1)}"

    def show(self):
        self.at += 1
        return f"P({self.at}, {self.r.choice([self.lvalue(), self.lvalue(), self.condition(1)])});"

    def statement(self, depth):
        r = self.r
        k = r.randrange(26)
        if k >= 20: return self.scope(depth)
        if k < 4: return f"{self.lvalue()} = {r.randint(0, 3)};"
        if k == 4: return f"{self.pointer()} = &{self.signed()};"
        if k == 5: return f"point(&{r.choice(['p', 'q', 's.p'])}, &{self.signed()});"
        if k == 6: return f"pp = &{r.choice(['p', 'q', 's.p'])};"
        if k == 7: return f"{{ int t = {self.value(1)}; {self.lvalue()} {r.choice(['+=', '-=', '^='])} t; }}"
        if k == 8: return f"{self.condition()};"
        if k == 9: return f"{{ int t = {self.value()}; {self.lvalue()} = t; }}"  # without t, C leaves the order open
        if depth > 3 or k < 13: return self.show()
        if k < 16:
            other = f" else {{ {self.block(depth + 1)} }}" if r.random() < 0.5 else ""
            if other and r.random() < 0.3: other = f" else if ({self.condition()}) {{ {self.block(depth + 1)} }}{other}"
            return f"if ({self.condition()}) {{ {self.block(depth + 1)} }}{other}"
        self.loops += 1
        i, times = f"i{self.loops}", r.randint(1, 3)
        leave = f"if ({self.condition()}) {r.choice(['break', 'continue'])}; " if r.random() < 0.4 else ""
        body = leave + self.block(depth + 1)
        if k == 16: return f"for (int {i} = 0; {i} < {times}; {i}++) {{ {body} }}"
        if k == 17: return f"{{ int {i} = 0; while ({i}++ < {times} && ({self.condition()} || 1)) {{ {body} }} }}"
        if k == 18: return f"{{ int {i} = 0; do {{ {body} }} while (++{i} < {times}); }}"
        cases = "".join(f"case {c}: {self.block(depth + 1)} {r.choice(['break;', ''])}\n" for c in range(r.randint(1, 3)))
        return f"switch ({self.value()}) {{ {cases}default: {self.show()} }}"

    def scope(self, depth):  # a variable whose value is known and whose address nobody has taken yet
        self.loops += 1
        r, n = self.r, f"n{self.loops}"
        if depth > 3: return self.show()
        self.fresh.append(n)
        first = r.choice([f"if ({self.condition()}) {{ {self.block(depth + 1)} }}", f"{self.condition()};", self.show(), self.statement(depth + 1)])
        text = f"{{ int {n} = {r.randint(0, 3)}; {first}\n{self.block(depth + 1)}\nP(0, {n}); "
        self.fresh.pop()
        # The pointers must not outlive it.
        return text + "p = &a; q = &b; s.p = &c; }"

    def block(self, depth):
        return "\n".join(self.statement(depth) for _ in range(self.r.randint(1, 4)))

    def text(self):
        r = self.r
        start = [f"int {v}{r.choice([f' = {r.randint(0, 3)}', f'; {v} = {r.randint(0, 3)}'])};" for v in "abc"]
        return (f"static int f{self.n}(void) {{\n" + "\n".join(start) +
                f"\nunsigned u = {r.randint(0, 3)}; struct s s = {{&{r.choice('abc')}, {r.randint(0, 3)}, {{{r.randint(0, 3)}, 1}}}};\n"
                f"int *p = &{r.choice('abc')}, *q = &{r.choice('abc')}, **pp = &{r.choice('pq')};\n" +
                "\n".join(self.statement(0) for _ in range(r.randint(6, 16))) +
                "\nP(0, a); P(0, b); P(0, c); P(0, u); P(0, s.v); P(0, *p); P(0, *q); P(0, **pp); return calls;\n}\n")


def program(r):
    count = r.randint(8, 24)
    functions = "".join(Function(r, n).text() for n in range(count))
    return HEAD + functions + "int main(void) {\n" + "".join(f'printf("= %d\\n", f{n}());\n' for n in range(count)) + "return 0;\n}\n"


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
    c, mine, plain, optimized = (os.path.join(where, f"locals{seed}{x}") for x in (".c", ".gpucc", ".gcc0", ".gcc1"))
    end, done, bad, undefined = time.time() + seconds, 0, 0, 0
    while time.time() < end:
        with open(c, "w") as f:
            f.write(program(random.Random(seed * 1000003 + done + bad + undefined)))
        if run(["gcc", "-w", "-O0", c, "-o", plain])[0] != 0 or run(["gcc", "-w", "-O1", c, "-o", optimized])[0] != 0:
            sys.exit(f"gcc refuses {c}")
        right = run([plain])
        if right[0] == "timeout" or right != run([optimized]):
            undefined += 1  # the generator's fault
        elif run(gpucc + [c, "-o", mine])[0] == 0 and run([mine]) == right:
            done += 1
        else:
            bad += 1
            os.replace(c, os.path.join(where, f"locals-bad-{seed}-{done + bad + undefined}.c"))
    print(f"{done} programs right, {bad} wrong, {undefined} without a defined result")
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
