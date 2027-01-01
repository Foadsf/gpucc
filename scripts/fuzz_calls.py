#!/usr/bin/env python3
"""Random C functions whose callers are in another file, each file by gpucc and by another compiler: do they agree on
where parameters and results are?

usage: fuzz_calls.py "GPUCC [FLAGS]" SEED SECONDS DIRECTORY
CC names the other compiler with its options (gcc), RUN a command that runs the programs, such as an emulator."""
import os
import random
import shlex
import subprocess
import sys
import time

PROMOTED = {'char': 'int', 'signed char': 'int', 'unsigned char': 'int', 'short': 'int', 'unsigned short': 'int', '_Bool': 'int', 'float': 'double'}
PLAIN = list(PROMOTED) + ['int', 'unsigned', 'long', 'unsigned long', 'double', '__int128', 'void *', 'enum E']
SCALARS = PLAIN + ['_Complex float', '_Complex double']
HEAD = '''int printf(const char *, ...);
#define C(t, a, b) __builtin_complex((t)(a), (t)(b))
enum E { E0, E1, E2 };
extern int bad;
'''


class Program:
    def __init__(self, seed):
        self.r = random.Random(seed)
        self.members = {}
        self.count = 1

    def pick(self, types):
        return self.r.choice(types)

    def new_struct(self, name):
        r, known = self.r, list(self.members)
        kind, real = r.random(), r.choice(['float', 'double'])
        if kind < .3:
            m = [(real, 0)] * r.randint(1, 5)
        elif kind < .4:
            m = [(real, r.randint(1, 5))]
        elif kind < .5 and known:
            m = [(r.choice(known), 0), (r.choice(PLAIN), 0)]
        elif kind < .6 and known:
            m = [(r.choice(known), r.randint(1, 2))]
        elif kind < .65:
            m = [('_Complex ' + real, 0)] * r.randint(1, 2)
        else:
            m = [(r.choice(PLAIN), r.choice([0, 0, 0, 0, 2, 3])) for _ in range(r.randint(1, 4))]
        self.members[name] = m
        fields = ' '.join('%s m%d%s;' % (t, i, '[%d]' % n if n else '') for i, (t, n) in enumerate(m))
        return '%s { %s };\n' % (name, fields)

    def parts(self, t, e):
        if t not in self.members:
            return [(t, e)]
        found = []
        for i, (m, n) in enumerate(self.members[t]):
            for suffix in ['[%d]' % k for k in range(n)] or ['']:
                found += self.parts(m, '%s.m%d%s' % (e, i, suffix))
            if t.startswith('union'):
                break
        return found

    def value(self, t):
        self.count = (self.count * 7 + 3) % 199
        v = self.count
        if 'Complex' in t:
            return 'C(%s, %d.5, -%d.25)' % (t[9:], v, v // 2)
        return {'_Bool': str(v & 1), 'void *': '(void *)%dL' % (v * 1000003), '__int128': '((__int128)%d << 70) - %d' % (v, v * 7), 'enum E': 'E%d' % (v % 3),
                'float': '%d.75f' % v, 'double': '-%d.125' % v, 'char': str(v % 100), 'signed char': str(v % 100 - 50), 'unsigned char': str(v), 'short': str(50 - v * 99),
                'unsigned short': str(v * 300), 'int': str(3000 - v * 99999), 'unsigned': '%du' % (v * 20000000), 'long': '-%dL' % (v << 40), 'unsigned long': '%dUL' % (v << 55)}[t]

    def fill(self, t, e):
        return ''.join('    %s = %s;\n' % (p, self.value(k)) for k, p in self.parts(t, e))

    def check(self, t, e, name):
        return ''.join('    if (%s != (%s)(%s)) { bad++; printf("%s: %s\\n"); }\n' % (p, k, self.value(k), name, p) for k, p in self.parts(t, e))

    def files(self):
        r = self.r
        head = HEAD + ''.join(self.new_struct('%s S%d' % ('union' if r.random() < .12 else 'struct', i)) for i in range(25))
        any_type = lambda: r.choice(list(self.members)) if r.random() < .5 else r.choice(SCALARS)
        callees, callers, main = '', '', ''
        for i in range(40):
            f, types = 'f%d' % i, [any_type() for _ in range(r.randint(0, 14))]
            result = any_type() if r.random() < .85 else 'void'
            open_end = bool(types) and r.random() < .35
            named = r.randint(1, len(types)) if open_end else len(types)
            listed = ', '.join('%s a%d' % (t, k) for k, t in enumerate(types[:named])) or 'void'
            head += '%s %s(%s%s);\n' % (result, f, listed, ', ...' if open_end else '')

            before = self.count
            caller = ''.join('    %s a%d;\n' % (t, k) for k, t in enumerate(types)) + ''.join(self.fill(t, 'a%d' % k) for k, t in enumerate(types))
            self.count = before
            callee = '%s %s(%s%s) {\n' % (result, f, listed, ', ...' if open_end else '')
            if open_end:
                callee += '    __builtin_va_list ap;\n    __builtin_va_start(ap, a%d);\n' % (named - 1)
                if r.random() < .4:
                    callee += '    __builtin_va_list other;\n    __builtin_va_copy(other, ap);\n    __builtin_va_end(ap);\n    __builtin_va_copy(ap, other);\n'
                callee += ''.join('    %s a%d = __builtin_va_arg(ap, %s);\n' % (t, k, PROMOTED.get(t, t)) for k, t in enumerate(types) if k >= named)
            callee += ''.join(self.check(t, 'a%d' % k, f) for k, t in enumerate(types))

            by_pointer = r.random() < .3
            if by_pointer:
                caller += '    %s (*volatile p)(%s%s) = %s;\n' % (result, listed, ', ...' if open_end else '', f)
            call = '%s(%s)' % ('p' if by_pointer else f, ', '.join('a%d' % k for k in range(len(types))))
            if result == 'void':
                caller += '    %s;\n' % call
            else:
                before = self.count
                callee += '    %s r;\n%s    return r;\n' % (result, self.fill(result, 'r'))
                self.count = before
                caller += '    %s r = %s;\n%s' % (result, call, self.check(result, 'r', f))
            callees += callee + '}\n'
            callers += 'static void t%d(void) {\n%s}\n' % (i, caller)
            main += '    t%d();\n' % i
        return head + 'int bad;\n' + callees, head + callers + 'int main(void) {\n' + main + '    return bad != 0;\n}\n'


def run(command):
    p = subprocess.run(command, capture_output=True, text=True, errors='replace', timeout=60)
    return p.returncode, (p.stdout + p.stderr).strip()


def main():
    gpucc, seed, seconds, where = sys.argv[1].split(), int(sys.argv[2]), float(sys.argv[3]), sys.argv[4]
    cc, emulator = shlex.split(os.environ.get('CC') or 'gcc'), shlex.split(os.environ.get('RUN') or '')
    os.makedirs(where, exist_ok=True)
    path = lambda name: os.path.join(where, 'calls-%d%s' % (seed, name))
    compilers, done, wrong = {'gpucc': gpucc, 'cc': cc + ['-w', '-O1']}, 0, 0
    end = time.time() + seconds
    while time.time() < end:
        names = ['-callees.c', '-callers.c']
        for name, text in zip(names, Program(seed).files()):
            with open(path(name), 'w') as f:
                f.write(text)
        failed = False
        for who, command in compilers.items():
            for name in names:
                code, text = run(command + ['-c', path(name), '-o', path('%s.%s.o' % (name[:-2], who))])
                if code:
                    print('%s: %s: %s' % (path(name), who, text[:400]))
                    failed = True
        for callees, callers in [] if failed else [('cc', 'cc'), ('gpucc', 'gpucc'), ('gpucc', 'cc'), ('cc', 'gpucc')]:
            code, text = run(cc + [path('-callees.%s.o' % callees), path('-callers.%s.o' % callers), '-o', path('')])
            if not code:
                code, text = run(emulator + [path('')])
            if code:
                print('%s: functions by %s, calls by %s: exit %d, %s' % (path('.c'), callees, callers, code, ', '.join(text.split('\n')[:4])))
                failed = True
        done += 1
        wrong += failed
        if not failed:
            for name in os.listdir(where):
                if name.startswith('calls-%d-' % seed) or name == 'calls-%d' % seed:
                    os.remove(os.path.join(where, name))
        seed += 1000
    print('%d programs, %d failures' % (done, wrong))
    return wrong != 0


sys.exit(main())
