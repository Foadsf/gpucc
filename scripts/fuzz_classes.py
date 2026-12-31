#!/usr/bin/env python3
"""Random classes with virtual functions: scripts/fuzz_classes.py GPUCC [SEED] [SECONDS] [FOLDER]

Each program is split in two files, which g++ and gpucc compile. All ways to link them have to print the same: the
results of virtual calls through each base, sizes, offsets, dynamic_cast, typeid and the order of the destructors.
CXX is the other compiler (g++)."""
import os, random, subprocess, sys, time

gpucc = os.path.abspath(sys.argv[1])
seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
seconds = float(sys.argv[3]) if len(sys.argv) > 3 else 60
folder = sys.argv[4] if len(sys.argv) > 4 else "fuzz"
cxx = os.environ.get("CXX", "g++")
os.makedirs(folder, exist_ok=True)

SIGNATURES = {   # name: result, parameters, qualifier, arguments, result as a number
    "f0": ("int", "int a", "", "3", "%s"),
    "f1": ("double", "double a, int b, float c", " const", "1.5, 2, 0.25f", "(int)(%s * 8)"),
    "f2": ("Big", "Big a, char b", "", "Big{{1, 2, 3}}, 'x'", "%s.sum()"),
    "f3": ("Pair", "const Pair& a", " const", "Pair{4, 5}", "%s.sum()"),
    "f4": ("Loud", "Loud a, long b, long c, long d, long e, long f, long g", "", "Loud(6), 1, 2, 3, 4, 5, 6", "%s.k"),
}
MEMBERS = ["char", "short", "int", "long", "double", "Empty", "Big", "Pair", "float", "Closed"]


class Class:
    def __init__(self, r, n, before):
        self.n, self.name = n, "C%d" % n
        many = r.choice([0, 1, 1, 1, 2, 2, 3]) if before else 0
        self.bases = r.sample(before, min(many, len(before)))
        self.access = [r.choice(["public ", "public ", "public ", ""]) for b in self.bases]
        self.struct = r.random() < 0.7
        self.fields = [(r.choice(MEMBERS), "m%d_%d" % (n, i)) for i in range(r.choice([0, 1, 1, 2, 3]))]
        self.functions = {f: (r.random() < 0.7, r.random() < 0.4, r.random() < 0.08) for f in SIGNATURES if r.random() < 0.35}   # virtual, outside, pure
        self.dtor = r.choice([None, None, "virtual ", "", "virtual "])
        self.dtor_outside = r.random() < 0.4
        self.clone = r.random() < 0.4 and self.covariant()
        self.clone_outside = r.random() < 0.4
        self.local = n % 4 == 3 and r.random() < 0.4
        for f, (v, o, pure) in self.functions.items():
            if pure and not (v or self.is_virtual(f)): self.functions[f] = (True, o, True)

    def subobjects(self):   # each class and how often it is in this one
        yield self
        for b in self.bases: yield from b.subobjects()
    def count(self, c): return sum(1 for s in self.subobjects() if s is c)
    def is_virtual(self, f): return any((f in b.functions and b.functions[f][0]) or b.is_virtual(f) for b in self.bases)
    def virtual(self, f): return self.functions[f][0] or self.is_virtual(f)
    def virtual_dtor(self): return self.dtor == "virtual " or any(b.virtual_dtor() for b in self.bases)
    def dynamic(self): return self.virtual_dtor() or any(self.virtual(f) for f in self.functions) or self.clone or any(b.dynamic() for b in self.bases)
    def covariant(self): return all(self.count(s) == 1 for s in self.subobjects() if s is not self and s.clone)
    def clone_open(self):   # a base with clone needs an accessible path
        return all(self.reaches(s) for s in self.subobjects() if s is not self and s.clone)
    def reaches(self, c):   # by public bases only
        if c is self: return True
        return any((a or self.struct) and b.reaches(c) for a, b in zip(self.access, self.bases))
    def lookup(self, f):   # the class whose f is found, or None if it is ambiguous or missing
        if f == "clone" and self.clone or f in self.functions: return self
        found = [b.lookup(f) for b in self.bases if b.has(f)]
        return found[0] if len(found) == 1 and found[0] else None
    def has(self, f): return (f == "clone" and self.clone) or f in self.functions or any(b.has(f) for b in self.bases)
    def final(self, f):   # is it pure in one of the tables?
        return self.functions[f][2] if f in self.functions else any(b.has(f) and b.final(f) for b in self.bases)
    def abstract(self): return any(self.has(f) and self.final(f) for f in SIGNATURES)

    def text(self):
        s = "%s %s%s {\n" % ("struct" if self.struct else "class", self.name, (" : " if self.bases else "") + ", ".join(a + b.name for a, b in zip(self.access, self.bases)))
        if not self.struct: s += "public:\n"
        for t, m in self.fields: s += "    %s %s;\n" % (t, m)
        s += "    %s();\n" % self.name if self.n % 3 == 0 else "    %s() { %s }\n" % (self.name, self.fill())
        outside = "" if self.n % 3 else "%s::%s() { %s }\n" % (self.name, self.name, self.fill())
        for f, (v, o, pure) in self.functions.items():
            result, params, q, _, _ = SIGNATURES[f]
            head = "%s %s(%s)%s" % (result, "%s", params, q)
            over = " override" if self.is_virtual(f) else ""
            s += "    %s%s%s" % ("virtual " if v else "", head % f, over)
            if pure: s += " = 0;\n"
            elif o: s += ";\n"; outside += head.replace("%s", self.name + "::" + f) + self.body(f) + "\n"
            else: s += self.body(f) + "\n"
        if self.dtor is not None:
            body = " { note(%d); }\n" % (self.n + 100)
            s += "    %s~%s()%s" % (self.dtor, self.name, ";\n" if self.dtor_outside else body)
            if self.dtor_outside: outside += "%s::~%s()%s" % (self.name, self.name, body)
        if self.clone:
            body = " { note(%d); return this; }\n" % (self.n + 200)
            s += "    virtual %s* clone()%s" % (self.name, ";\n" if self.clone_outside else body)
            if self.clone_outside: outside += "%s* %s::clone()%s" % (self.name, self.name, body)
        return s + "};\n", outside
    def fill(self):
        s = "note(%d); " % self.n
        for i, (t, m) in enumerate(self.fields):
            v = (self.n * 7 + i * 3) % 50 + 1
            if t in ("Big", "Pair"): s += "%s = %s; " % (m, "Big{{%d, 1, 2}}" % v if t == "Big" else "Pair{%d, 2}" % v)
            elif t == "Closed": s += "%s.set(%d); " % (m, v)
            elif t != "Empty": s += "%s = %d; " % (m, v)
        return s
    def value(self):
        return " + ".join(["%d" % (self.n * 11)] + ["(int)" + m if t not in ("Big", "Pair", "Closed") else m + ".sum()" for t, m in self.fields if t != "Empty"])
    def body(self, f):
        v = self.value()
        return {"f0": " { return a * 1000 + %s; }", "f1": " { return a * b + c + %s; }", "f2": " { a.v[1] += b + %s; return a; }",
                "f3": " { return Pair{(int)(a.a + %s), a.b}; }", "f4": " { a.k += b + c + d + e + f + g + %s; return a; }"}[f] % v


HEAD = """#include <stdio.h>
#include <typeinfo>
struct Empty { };
struct Big { long v[3]; long sum() const { return v[0] + v[1] * 10 + v[2] * 100; } };
struct Pair { int a, b; int sum() const { return a * 100 + b; } };
class Closed { int a; char b; public: void set(int x) { a = x; b = (char)(x + 1); } int sum() const { return a * 10 + b; } };
void note(int);
struct Loud { int k; Loud(int x) : k(x) { note(300); } Loud(const Loud& o) : k(o.k + 1) { note(301); } ~Loud() { note(302); } };
#define OFFSET(p, c) ((long)((const char*)(const volatile void*)(p) - (const char*)(const volatile void*)(c)))
"""


def program(r):
    classes = []
    for n in range(r.randint(2, 9)):
        while True:
            c = Class(r, n, classes)
            if not c.clone or c.clone_open(): break
        classes.append(c)
    head, outside = HEAD, "\nstatic unsigned long seen;\nvoid note(int n) { seen = seen * 31 + n; }\nunsigned long noted() { unsigned long s = seen; seen = 0; return s; }\n"
    for c in classes:
        t, o = c.text()
        head += t; outside += o
    head += "unsigned long noted();\n"
    for c in classes:
        if c.abstract(): continue
        head += "%s* make%d();\nint look%d(%s*);\n" % (c.name, c.n, c.n, c.name)
        outside += "%s* make%d() { return new %s; }\n" % (c.name, c.n, c.name)
        outside += look(r, c, classes, "look%d" % c.n)
    main = ""
    body = ""
    for c in classes:
        body += '    printf("%s %%d %%d\\n", (int)sizeof(%s), (int)alignof(%s));\n' % (c.name, c.name, c.name)
        if c.abstract(): continue
        main += look(r, c, classes, "here%d" % c.n, "static ")
        body += "    {\n        %s* a = make%d(); %s b; %s c(*a);\n        c = b;\n        here%d(a); look%d(&b); here%d(&c); look%d(new %s);\n" % ((c.name, c.n, c.name, c.name) + (c.n,) * 4 + (c.name,))
        keep = [s for s in set(c.subobjects()) if c.count(s) == 1 and c.reaches(s) and s.virtual_dtor()]
        if keep:
            s = sorted(keep, key=lambda x: x.n)[r.randrange(len(keep))]
            body += "        delete static_cast<%s*>(a);\n" % s.name
        elif not c.virtual_dtor() and not c.dynamic(): body += "        delete a;\n"
        body += '        printf("%lx\\n", noted());\n    }\n    printf("%lx\\n", noted());\n'
    return head, outside, main + "int main() {\n" + body + "    return 0;\n}\n"


def look(r, c, classes, name, kind=""):
    s = "%sint %s(%s* c) {\n" % (kind, name, c.name)
    for b in sorted(set(c.subobjects()), key=lambda x: x.n):
        if c.count(b) != 1 or not c.reaches(b): continue
        s += '    { %s* p = c; printf("%s %%ld", OFFSET(p, c));\n' % (b.name, b.name)
        for f, (_, _, q, args, number) in SIGNATURES.items():
            t = b.lookup(f)
            if t is None or not b.reaches(t) or b.count(t) != 1: continue
            if t.functions[f][2] and not t.virtual(f): continue
            s += '      printf(" %%ld", (long)%s);\n' % (number % ("p->%s(%s)" % (f, args)))
            if r.random() < 0.3 and not t.functions[f][2]: s += '      printf(" %%ld", (long)%s);\n' % (number % ("p->%s::%s(%s)" % (t.name, f, args)))
        t = b.lookup("clone")
        if t is not None and b.reaches(t) and b.count(t) == 1: s += '      { auto q = p->clone(); printf(" q%ld", OFFSET(q, c)); }\n'
        if b.dynamic():
            s += '      printf(" %s %d %ld", typeid(*p).name(), typeid(*p) == typeid(*c), OFFSET(dynamic_cast<const volatile void*>(p), c));\n'
            for d in r.sample(classes, min(3, len(classes))):
                if d in set(b.subobjects()): continue
                s += '      { %s* q = dynamic_cast<%s*>(p); if (q) printf(" %s=%%ld", OFFSET(q, c)); else printf(" -"); }\n' % (d.name, d.name, d.name)
        s += '      puts(""); }\n'
    return s + '    printf("%lx\\n", noted());\n    return 0;\n}\n'


def run(cmd): return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)


r = random.Random(seed)
start, right, refused, wrong = time.time(), 0, 0, 0
base = os.path.join(folder, "classes%d" % seed)
while time.time() - start < seconds:
    head, outside, main = program(r)
    open(base + ".h", "w").write("#pragma once\n" + head)
    open(base + "a.cpp", "w").write('#include "classes%d.h"\n' % seed + outside)
    open(base + "b.cpp", "w").write('#include "classes%d.h"\n' % seed + main)
    ok = all(run([cxx, "-std=c++17", "-w", "-c", base + f + ".cpp", "-o", base + f + ".g.o"]).returncode == 0 for f in "ab")
    if not ok: refused += 1; continue
    problem = ""
    for f in "ab":
        q = run([gpucc, "-w", "-c", base + f + ".cpp", "-o", base + f + ".n.o"])
        if q.returncode: problem = "refused: " + q.stderr.decode(errors="replace").split("\n")[0]; break
    out = {}
    if not problem:
        for pair in ("gg", "nn", "gn", "ng"):
            q = run([cxx, base + "a.%s.o" % pair[0], base + "b.%s.o" % pair[1], "-o", base + ".x"])
            if q.returncode: problem = "%s does not link: %s" % (pair, q.stderr.decode(errors="replace")[-300:]); break
            q = run([base + ".x"])
            out[pair] = (q.returncode, q.stdout)
            if out[pair] != out["gg"]: problem = "%s: other output, status %d" % (pair, q.returncode); break
    if problem:
        wrong += 1
        for f in (".h", "a.cpp", "b.cpp"): open(base + "-%d" % wrong + f, "w").write(open(base + f).read().replace("classes%d.h" % seed, "classes%d-%d.h" % (seed, wrong)))
        print("%s-%d: %s" % (base, wrong, problem), flush=True)
        if wrong >= 10: break
    else: right += 1
print("%d programs right, %d wrong, %d refused by %s" % (right, wrong, refused, cxx))
sys.exit(wrong != 0)
