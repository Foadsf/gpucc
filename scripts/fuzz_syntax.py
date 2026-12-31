#!/usr/bin/env python3
"""Changes one token of a correct program and compares what gcc and gpucc say about its syntax.

usage: fuzz_syntax.py "GPUCC [FLAGS]" SEED SECONDS DIRECTORY [PROGRAM.c]

Fails if gpucc crashes, or refuses what gcc accepts without a new warning. Prints the syntax errors that only gcc
finds: `expected ... before ...` belongs to the grammar, everything else to types, which gpucc does not check."""
import collections
import os
import random
import re
import subprocess
import sys
import time

TOKEN = re.compile(r'''\s+|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|0[xX][\w.+-]*p[\w+-]*|[\w.]*\d[eE][+-]\w+|\.?\d[\w.]*|\w+'''
                   r'''|\.\.\.|<<=|>>=|->|\+\+|--|&&|\|\||[-+*/%&|^<>=!]=|<<|>>|.''', re.S)
POOL = ('int number pair x 1 ( ) { } [ ] ; , : = * & . struct static const "s" if else return + ... typedef case enum ? -> '
        'sizeof void 2.5 while for ! unsigned extern').split()
# Forms that gcc accepts and gpucc does not: f(int n; int a[n], int n) and {name: value}
UNSUPPORTED = ("expected ')' before ';'", " = value'")
GCC = ['gcc', '-std=gnu11', '-fsyntax-only']


def messages(command):
    r = subprocess.run(command, capture_output=True, text=True, errors='replace')
    return r.returncode, r.stderr.count('warning: '), [l.split('error: ')[-1] for l in r.stderr.split('\n') if 'error: ' in l]


def change(tokens, places, rng):
    t, i, how = list(tokens), rng.choice(places), rng.randrange(5)
    old, new = t[i], rng.choice(POOL)
    if how == 0: t[i], what = ' ', f'without {old}'
    elif how == 1: t[i], what = f'{old} {old}', f'{old} twice'
    elif how == 2: t[i], what = f' {new} {old}', f'{new} before {old}'
    elif how == 3: t[i], what = f' {new} ', f'{new} instead of {old}'
    else:
        j = places[min(places.index(i) + 1, len(places) - 1)]
        t[i], t[j], what = f' {t[j]} ', f' {old} ', f'{old} and {t[j]} exchanged'
    return ''.join(t), 1 + sum(x.count('\n') for x in t[:i]), what


def main():
    gpucc, seed, seconds, folder = sys.argv[1].split(), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
    with open(sys.argv[5] if len(sys.argv) > 5 else 'tests/portable/syntax.c') as f:
        source = re.sub(r'//.*', '', f.read())
    os.makedirs(folder, exist_ok=True)
    file, rng = f'{folder}/syntax{seed}.c', random.Random(seed)
    tokens = TOKEN.findall(source)
    places = [i for i, t in enumerate(tokens) if not t.isspace()]
    with open(file, 'w') as f: f.write(source)
    usual = messages(GCC + [file])[1]
    count, bad, end = collections.Counter(), 0, time.time() + seconds
    while time.time() < end:
        text, line, what = change(tokens, places, rng)
        with open(file, 'w') as f: f.write(text)
        _, warnings, theirs = messages(GCC + [file])
        code, _, ours = messages(gpucc + ['-c', file, '-o', f'{file}.o'])
        count[('refused' if theirs else 'accepted') + ' by gcc, ' + ('refused' if ours else 'accepted') + ' by gpucc'] += 1
        shown = f'{what}: {text.splitlines()[line - 1].strip()[:120]}'
        if code not in (0, 1) or (ours and not theirs and warnings <= usual and not ours[0].endswith(UNSUPPORTED)):
            bad += 1
            kept = f'{folder}/syntax{seed}_{bad}.c'
            with open(kept, 'w') as f: f.write(text)
            print(f'WRONG  {kept}: status {code}, {ours[:1]}, {shown}')
        elif theirs and not ours and theirs[0].startswith('expected '):
            print(f'only gcc: {theirs[0]}, {shown}')
    for k, n in sorted(count.items()): print(f'{n:6} {k}')
    return bad != 0


sys.exit(main())
