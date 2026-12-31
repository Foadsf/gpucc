#!/usr/bin/env python3
"""Random C programs with numbers of all types, among them __int128 and complex ones, by a reference compiler and by gpucc.

usage: fuzz_numbers.py "GPUCC [FLAGS]" SEED SECONDS DIRECTORY      CC names the reference (gcc)

Both programs have to print the same. The sign of a zero is not compared: gcc makes -0 of 0.0 - (float)0."""
import os
import random
import subprocess
import sys
import time

INTS = ['signed char', 'unsigned char', 'short', 'unsigned short', 'int', 'unsigned', 'long', 'unsigned long', '__int128', 'unsigned __int128', '_Bool']
REALS = ['float', 'double']
COMPLEX = ['_Complex float', '_Complex double']
KINDS = [INTS, REALS, COMPLEX]
HEAD = '''#include <stdio.h>
static void show0(unsigned __int128 v) { printf("%016lx%016lx\\n", (unsigned long)(v >> 64), (unsigned long)v); }
static void show1(double d) { if (d != d) printf("nan\\n"); else printf("%a\\n", d == 0 ? 0 : d); }
static void show2(_Complex double z) { show1(__real__ z); show1(__imag__ z); }
'''


def kind(t):
    return 2 if t in COMPLEX else 1 if t in REALS else 0


class Program:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.vars = []   # name, type

    def constant(self, t):
        r = self.r
        if t in REALS: return r.choice(['1.5', '-0.25', '3.0', '1e5', '-7.75', '0.1']) + ('f' if t == 'float' else '')
        if t in COMPLEX: return f"({r.choice(['1.5', '-2.0', '0.0'])}{r.choice('+-')}2.5{'f' if 'float' in t else ''}i)"
        if t == '__int128': return f'((__int128){r.randrange(-1 << 30, 1 << 30)} * {r.randrange(1 << 62)}l)'
        if '128' in t: return f'((unsigned __int128){r.randrange(1, 1 << 30)} << {r.randrange(97)} ^ {r.randrange(-9, 1000)})'
        return str(r.randrange(-300, 70000)) if r.random() < .5 else f'{r.randrange(-1 << 40, 1 << 40)}l'

    def expression(self, depth, k):
        """k: 0 an integer, 1 a real number, 2 a complex number. Everything has a defined result, with -fwrapv."""
        r, ex = self.r, lambda k: self.expression(depth - 1, k)
        any_kind, compare = r.randrange(3), ['<', '>', '<=', '>=', '==', '!=']
        if depth == 0 or r.random() < .12:
            names = [n for n, t in self.vars if kind(t) == k]
            return r.choice(names) if names and r.random() < .85 else self.constant(r.choice(KINDS[k]))
        x = r.random()
        if k == 0:
            if x < .10: return f"({r.choice('-~!+')} {ex(0)})"
            if x < .20: return f"({ex(0)} {r.choice(['<<', '>>'])} {r.randrange(31)})"
            if x < .30: return f"({ex(0)} {r.choice('/%')} ({r.choice(['(unsigned char)', '(unsigned __int128)(unsigned)', '(unsigned)'])}{ex(0)} | 1))"
            if x < .45: return f'({ex(0)} {r.choice(compare)} {ex(0)})'
            if x < .52: return f'({ex(1)} {r.choice(compare)} {ex(r.randrange(2))})'
            if x < .58: return f"({ex(2)} {r.choice(['==', '!='])} {ex(any_kind)})"
            if x < .66: return f"({ex(any_kind)} {r.choice(['&&', '||'])} {ex(r.randrange(3))})"
            if x < .74: return f'({ex(any_kind)} ? {ex(0)} : {ex(0)})'
            if x < .82: return f'(({r.choice(INTS)}){ex(0)})'
            return f"({ex(0)} {r.choice('+-*&|^')} {ex(0)})"
        if k == 1:
            if x < .12: return f'(- {ex(1)})'
            if x < .30: return f'(({r.choice(REALS)}){ex(any_kind)})'
            if x < .45: return f"({r.choice(['__real__', '__imag__'])} {ex(2)})"
            if x < .55: return f'({ex(any_kind)} ? {ex(1)} : {ex(r.randrange(2))})'
            pair = [ex(1), ex(r.randrange(2))]
        else:
            if x < .15: return f"({r.choice('-~+')} {ex(2)})"
            if x < .30: return f'(({r.choice(COMPLEX)}){ex(any_kind)})'
            if x < .40: return f'({ex(any_kind)} ? {ex(2)} : {ex(r.randrange(3))})'
            if x < .50: return f"({ex(2)} / {ex(1) if r.random() < .5 else f'({ex(0)} + 0.5)'})"
            if x < .55: return f'call{r.randrange(3)}({ex(2)}, {ex(0)}, {ex(1)})'
            pair = [ex(2), ex(any_kind)]
        r.shuffle(pair)
        return f"({pair[0]} {r.choice('+-*')} {pair[1]})"

    def text(self):
        r, lines, everything = self.r, [], INTS + REALS + COMPLEX
        for i in range(3):
            lines.append(f"static {r.choice(COMPLEX)} call{i}({r.choice(COMPLEX)} a, {r.choice(INTS)} b, {r.choice(REALS)} c) {{ return a * {r.choice(['2', 'c', '1.5f'])} + b - c; }}")
        for i, t in enumerate(everything + ['__int128', 'unsigned __int128'] + [r.choice(everything) for _ in range(6)]):
            lines.append(f'static {t} g{i} = {self.constant(t)};')
            self.vars.append((f'g{i}', t))
        lines.append('int main(void) {')
        for i in range(8):
            t = r.choice(everything + ['__int128'] * 3)
            lines.append(f'    {t} l{i} = {self.expression(2, kind(t))};')
            self.vars.append((f'l{i}', t))
        for i in range(45):
            if r.random() < .5:
                k = r.randrange(3)
                lines.append(f'    show{k}({self.expression(r.randrange(2, 5), k)});')
                continue
            name, t = r.choice(self.vars)
            k = kind(t)
            op = '=' if t == '_Bool' else r.choice(['=', '+=', '-=', '*='] + ([] if k else ['^=', '|=', '&=', '<<=', '>>=']))
            if r.random() < .2 and t != '_Bool': step = name + r.choice(['++', '--'])
            else: step = f"{name} {op} {r.randrange(8) if op in ('<<=', '>>=') else self.expression(3, r.randrange(k + 1))}"
            lines.append(f'    {step}; show{k}({name});')
        return HEAD + '\n'.join(lines) + '\n    return 0;\n}\n'


def run(command, seconds=60):
    try:
        p = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=seconds)
        return p.returncode, p.stdout.decode(errors='replace'), p.stderr.decode(errors='replace')
    except subprocess.TimeoutExpired:
        return None, '', ''


def main():
    gpucc, seed, end, where = sys.argv[1].split(), int(sys.argv[2]), time.time() + float(sys.argv[3]), sys.argv[4]
    os.makedirs(where, exist_ok=True)
    base = os.path.join(where, 'numbers')
    done = left_out = failed = 0
    while time.time() < end:
        open(base + '.c', 'w').write(Program(seed).text())
        # A real number that is too large for an integer type has no defined value there.
        a, _, said = run([os.environ.get('CC', 'gcc'), '-O0', '-w', '-fwrapv', '-ffp-contract=off', '-fsanitize=float-cast-overflow', base + '.c', '-o', base + '.g'])
        if a != 0: print(f'seed {seed}: the reference compiler refuses the program: {said[:200]}'); return 1
        a, want, said = run([base + '.g'], 10)
        problem = None
        if said or a != 0: left_out += 1
        else:
            done += 1
            b, _, said = run(gpucc + [base + '.c', '-o', base + '.x'])
            if b != 0: problem = f'gpucc ends with {b}: {said[:200]}'
            else:
                b, got, _ = run([base + '.x'], 10)
                if b != a: problem = f'the program ends with {b}, not {a}'
                elif got != want: problem = 'other output in line ' + str(next((i for i, (x, y) in enumerate(zip(want.split('\n'), got.split('\n')), 1) if x != y), 0))
        if problem:
            failed += 1
            os.replace(base + '.c', f'{base}-{seed}.c')
            print(f'{base}-{seed}.c: {problem}', flush=True)
        seed += 1
    print(f'{done} programs, {left_out} without a defined result, {failed} failures')
    return failed != 0


if __name__ == '__main__':
    sys.exit(main())
