#!/usr/bin/env python3
"""Changes one token of a correct C++ program, compiles it with g++ and gpucc, and compares what the programs print.

usage: fuzz_cxx.py "GPUCC [FLAGS]" SEED SECONDS DIRECTORY [PROGRAM.cpp...]

Fails if gpucc crashes or hangs, refuses what g++ accepts (other than with "gpucc does not know"), or if the two
programs end differently. Wrong programs that only g++ refuses are counted, not reported as failures."""
import collections
import glob
import os
import random
import re
import subprocess
import sys
import time

# Else what a sanitizer finds looks like a failed check, which ends with 1 too
os.environ.update(ASAN_OPTIONS='exitcode=99', UBSAN_OPTIONS='exitcode=99')
TOKEN = re.compile(r'''\s+|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|0[xX][\w.+-]*p[\w+-]*|[\w.]*\d[eE][+-]\w+|\.?\d[\w.]*|\w+'''
                   r'''|\.\.\.|<<=|>>=|->|\+\+|--|&&|\|\||[-+*/%&|^<>=!]=|<<|>>|.''', re.S)
POOL = ('int x 1 0 ( ) { } [ ] ; , : = * & && . :: struct class const constexpr static if else return + - ... typename template auto '
        'this < > == ! unsigned char long double bool true nullptr decltype sizeof operator -> ? new delete using').split()


def run(command, seconds=20):
    try:
        r = subprocess.run(command, capture_output=True, text=True, errors='replace', timeout=seconds)
        return r.returncode, r.stdout, r.stderr
    except subprocess.TimeoutExpired:
        return None, '', ''


def kind(x):
    return 'name' if x[0].isalpha() or x[0] == '_' else 'number' if x[0].isdigit() or x[0] == '.' and len(x) > 1 and x[1].isdigit() else \
        'text' if x[0] in '"\'' else 'bracket' if x in '(){}[];,' else 'operator'


def change(tokens, places, rng):
    t, k = list(tokens), rng.randrange(len(places))
    i, how = places[k], rng.randrange(12)
    old = t[i]
    if how == 0: t[i], what = ' ', f'without {old}'
    elif how == 1: new = rng.choice(POOL); t[i], what = f' {new} {old}', f'{new} before {old}'
    elif how == 2: new = rng.choice(POOL); t[i], what = f' {new} ', f'{new} instead of {old}'
    elif how == 3: j = places[(k + 1) % len(places)]; t[i], t[j], what = f' {t[j]} ', f' {old} ', f'{old} and {t[j]} exchanged'
    else:   # by something like it from nearby, which is often still correct
        near = [x for x in (t[p] for p in places[max(0, k - 150):k + 150]) if kind(x) == kind(old) and x != old]
        if kind(old) == 'number': near += ['0', '1', '7', '2147483647', '3u', '5l', '1.5']
        if kind(old) == 'operator': near += ['+', '-', '*', '<', '==', '&', '|', '^', '&&', '>=']
        if kind(old) == 'bracket' or not near: return change(tokens, places, rng)
        new = rng.choice(near); t[i], what = f' {new} ', f'{new} instead of {old}'
    return ''.join(t), 1 + sum(x.count('\n') for x in t[:i]), what


def defined(base, result):
    """Do other compilers agree with g++ -O0, and do the sanitizers find nothing?"""
    for command in (['g++', '-O2'], ['g++', '-O1', '-fsanitize=address,undefined', '-fno-sanitize-recover=all'], ['clang++', '-O1']):
        a, _, _ = run(command + ['-std=c++17', '-w', '-ftemplate-depth=1100', base + '.cpp', '-o', base + '.d'], 90)
        if a != 0: continue
        r = run([base + '.d'], 10)
        if r[0] != result[0] or r[0] == 0 and r[1] != result[1]: return False
    return True


def main():
    gpucc, seed, seconds, out = sys.argv[1].split(), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
    files = sys.argv[5:] or sorted(glob.glob(os.path.join(here, 'tests/cxx/*.cpp')))
    os.makedirs(out, exist_ok=True)
    rng, end, count, failed = random.Random(seed), time.time() + seconds, collections.Counter(), 0
    programs = []
    for f in files:
        tokens = TOKEN.findall(open(f).read())
        programs.append((os.path.basename(f), tokens, [i for i, x in enumerate(tokens) if not x.isspace() and x[0] not in '#']))
    base = os.path.join(out, f'cxx{seed}')
    while time.time() < end:
        name, tokens, places = rng.choice(programs)
        text, line, what = change(tokens, places, rng)
        open(base + '.cpp', 'w').write(text)
        a, _, _ = run(['g++', '-std=c++17', '-Werror=write-strings', '-O0', '-fno-exceptions', '-ftemplate-depth=1100', base + '.cpp', '-o', base + '.g'], 60)
        b, _, said = run(gpucc + [base + '.cpp', '-o', base + '.x'])
        count['programs'] += 1
        problem = None
        if b not in (0, 1): problem = 'hangs' if b is None else f'ends with {b}'
        elif a == 0 and b == 1:
            if 'gpucc does not know' in said or 'gpucc knows only' in said: count['not supported'] += 1
            else: problem = 'refuses: ' + next((l.split('error: ')[-1] for l in said.split('\n') if 'error: ' in l), said[:200])
        elif a == 1 and b == 0: count['only g++ refuses'] += 1
        elif a == 0:
            p, q = run([base + '.g'], 5), run([base + '.x'], 5)
            count['both run'] += 1
            # The text of a failed check may differ: gpucc has no separators and raw strings in #x.
            if p[0] in (0, 1) and (p[0] != q[0] or p[0] == 0 and p[1] != q[1]):
                if defined(base, p): problem = f'other result: {q[0]} {q[1][-80:]!r}, not {p[0]} {p[1][-80:]!r}'
                else: count['no defined result'] += 1
        else: count['both refuse'] += 1
        if problem:
            failed += 1
            kept = f'{base}-{failed}.cpp'
            os.replace(base + '.cpp', kept)
            print(f'{kept} ({name}:{line}: {what}): {problem}', flush=True)
    print(', '.join(f'{n} {k}' for k, n in count.items()), f'- {failed} failures')
    return failed != 0


if __name__ == '__main__':
    sys.exit(main())
