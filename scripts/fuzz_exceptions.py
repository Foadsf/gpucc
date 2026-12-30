#!/usr/bin/env python3
"""Random programs with exceptions: scripts/fuzz_exceptions.py GPUCC [SEED] [SECONDS] [FOLDER]

Each program is split in two files, which g++ and gpucc compile. All ways to link them have to print the same: which
handler caught what, and which objects were constructed and destroyed in which order. CXX is the other compiler (g++)."""
import concurrent.futures, os, random, subprocess, sys, time

gpucc = os.path.abspath(sys.argv[1])
seed = int(sys.argv[2]) if len(sys.argv) > 2 else 1
seconds = float(sys.argv[3]) if len(sys.argv) > 3 else 60
folder = sys.argv[4] if len(sys.argv) > 4 else "fuzz"
cxx = os.environ.get("CXX", "g++")
os.makedirs(folder, exist_ok=True)

HEAD = r'''#pragma once
#include <cstdio>
#include <cstdlib>
#define P printf
extern int steps, alive;
void tick();
int may(int x);
struct A { int a; char pad[PAD]; A(int a) : a(a) { tick(); if (a % 17 == 9) throw a; alive++; P("+"); } A(const A& o) : a(o.a) { tick(); alive++; P("c"); }
    A& operator=(const A&) = default; ~A() { alive--; P("-%d ", a); } int v() const { return a; } };
struct B { A x; A y; int z; B(int a) : x(a), y(a + 3), z(may(a)) { } ~B() { P("~B "); } int v() const { return x.a - y.a + z; } };
struct Agg { A a; int k; A b = A(k + a.a); int v() const { return a.a + k + b.a; } };
struct T : A { B b; T(int n) try : A(n), b(n * 2) { may(n + 1); } catch (int e) { P("T%d ", e); throw e + 0.5; } int v() const { return a + b.v(); } };
struct N { A a[3]; N(int n) : a{n, n + 1, n + 2} { } int v() const { return a[0].a + a[2].a; } };
struct E0 { int e; E0(int e) : e(e) { } virtual int v() const { return e; } virtual ~E0() { } };
struct E1 : E0 { E1(int e) : E0(e) { } int v() const override { return -e; } };
struct E2 : E1 { A in; E2(int e) : E1(e), in(e * 17) { } int v() const override { return in.a; } };
struct E3 : A, E0 { E3(int e) : A(e * 17), E0(e) { } int v() const override { return e * 3; } };
struct V { virtual int run(int x) { return may(x); } virtual ~V() { P("~V "); } };
struct W : V { A a; W(int x) : a(x) { } int run(int x) override { A t(x); return t.v() + a.v(); } };
struct Late { int& n; Late(int& n) : n(n) { } ~Late() noexcept(false) { if (n % 5 == 2) { n++; throw 'l'; } } };
template<class X> int tt(X x) { A g((int)x); if ((int)x % 5 == 1) throw x; return g.v(); }
A mk(int x);
extern int made;
struct M { A a; M() : a(++made) { if (made % 13 == 0) throw (char)(65 + made % 26); } };
extern E3 kept;
'''
TAIL = r'''int steps, alive, made;
E3 kept(3);
void tick() { if (++steps > 20000) { P("long\n"); fflush(stdout); _Exit(0); } }
int may(int x) { tick(); if (x % 11 == 5) throw x; if (x % 13 == 7) throw (long)x; return x; }
A mk(int x) { A r(x); if (x % 19 == 3) throw E1(x); return r; }
'''
CAUGHT = ["int", "long", "double", "char", "const char*", "E0", "E1", "E2", "E3", "A", "E0*", "const E3*", "const void*"]
VALUE = {"int": "%d", "long": "%ld", "double": "%g", "char": "%c", "const char*": "%s"}


class Function:
    def __init__(self, r, number):
        self.r, self.number, self.vars, self.count, self.objects, self.loops = r, number, ["p", "q"], 0, [], 0

    def value(self, d=0):
        r, k = self.r, self.r.randint(0, 16)
        again = lambda: self.value(d + 1)
        plain = lambda: self.value(3)   # without effects: the order of the operands is up to the compiler
        if d > 2 or k < 3: return r.choice(self.vars) if r.random() < .7 else str(r.randint(0, 50))
        if k < 5: return "(%s %s %s)" % (again(), r.choice("+-^&|"), plain())
        if k == 5: return "may(%s)" % again()
        if k == 6: return "A(%s).v()" % again()
        if k == 7: return "mk(%s).v()" % again()
        if k == 8 and self.objects: return "%s.v()" % r.choice(self.objects)
        if k == 9: return "(%s > %d ? %s : %s)" % (again(), r.randint(0, 60), again(), again())
        if k == 10 and self.number: return "f%d(%s, %d)" % (r.randrange(self.number), again(), r.randint(0, 9))
        if k == 11: return "(%s & 31 ? %s : throw %d)" % (r.choice(self.vars), again(), r.randint(1, 9))
        if k == 12: return "tt<%s>(%s)" % (r.choice(["int", "long", "double", "short"]), again())
        if k == 13: return "[&](int z) { A t(z); return t.v() %s may(z + 1); }(%s)" % (r.choice("+-^"), again())
        if k == 14: return "(%s %s %s ? 1 : 2)" % (again(), r.choice(["&&", "||"]), again())
        if k == 15: return "(noexcept(%s) ? 1 : 2)" % r.choice(["%s + 1", "may(%s)", "A(%s)", "A(kept)", "kept.v() + %s", "E0(%s)"]).replace("%s", r.choice(self.vars))
        return "A(A(%s)).v()" % r.choice(self.vars)

    def thrown(self):
        r, n = self.r, self.r.randint(1, 99)
        return r.choice(["throw %d;", "throw %dL;", "throw %d.5;", "throw \"s%d\";", "throw E0(%d);", "throw E1(%d);", "throw E2(%d);", "throw E3(%d);",
                         "throw A(%d);", "throw (E3*)&kept + 0 * %d;", "throw (const E0*)&kept + 0 * %d;", "throw (char)(65 + %d %% 26);"]).replace("%d", str(n)).replace("%%", "%")

    def block(self, d, indent=1):
        v, o = len(self.vars), len(self.objects)
        lines = ["  " * indent + x for x in sum([self.statement(d) for i in range(self.r.randint(1, 4))], [])]
        del self.vars[v:]; del self.objects[o:]
        return lines

    def statement(self, d):
        r, k = self.r, self.r.randint(0, 24)
        self.count += 1
        n = self.count
        if k < 5:
            form = r.choice(["A %s(%s);", "A %s = mk(%s);", "B %s(%s);", "Agg %s{%s, 3};", "A %s[2] = {%s, 4};", "T %s(%s);", "N %s(%s);", "static A %s(%s);",
                             "const A& %s = A(%s);", "Late %s(%s);"])
            if form[0] == "L": return ["Late o%d(%s);" % (n, r.choice(["p", "q"]))]
            text = form % ("o%d" % n, self.value())
            if "[2]" not in form: self.objects.append("o%d" % n)
            return [text]
        if k < 7: text = "int x%d = %s;" % (n, self.value()); self.vars.append("x%d" % n); return [text]
        if k < 10: return ["%s %s %s;" % (r.choice(self.vars), r.choice(["=", "+=", "^=", "-="]), self.value())]
        if k == 10: return ["if (%s %% %d == 0) %s" % ("may(%s)" % r.choice(self.vars) if r.random() < .3 else r.choice(self.vars), r.randint(2, 5), self.thrown())]
        if d >= 4: return ['P("%%d ", %s);' % r.choice(self.vars)]
        if k < 15:
            lines = ["try {"] + self.block(d + 1)
            for t in r.sample(CAUGHT, r.randint(1, 3)):
                self.count += 1
                name, scalar = "c%d" % self.count, t in VALUE or t[-1] == "*"
                form = r.choice(["%s %s", "%s"] if scalar else ["%s %s", "%s& %s", "const %s& %s", "%s"])
                named = form.count("%") == 2
                lines += ["} catch (%s) {" % (form % ((t, name) if named else t))]
                if named: lines += ['  P("%s:%s ", %s);' % (t[:2], VALUE.get(t, "%d"), name if t in VALUE else "%s != 0" % name if t == "const void*" else name + ("->v()" if scalar else ".v()"))]
                lines += self.block(d + 1) + (["  throw;"] if r.random() < .25 else [])
            if r.random() < .4: lines += ["} catch (...) {"] + self.block(d + 1) + (["  throw;"] if r.random() < .3 else [])
            return lines + ["}"]
        if k == 15: return ["if (%s > %s) {" % (self.value(), self.value(3))] + self.block(d + 1) + (["} else {"] + self.block(d + 1) if r.random() < .5 else []) + ["}"]
        if k == 16:
            i = "i%d" % n
            self.vars.append(i); self.loops += 1; body = self.block(d + 1); self.loops -= 1; self.vars.remove(i)
            limit = "may(%s) < %d" if r.random() < .3 else "%s < %d"
            leave = ["  if (%s == %d) %s;" % (r.choice(self.vars), r.randint(0, 30), r.choice(["break", "continue"]))] if r.random() < .6 else []
            return ["for (int %s = 0, n%d = 0; n%d < 5 && %s; %s++, n%d++) {" % (i, n, n, limit % (i, r.randint(1, 4)), i, n)] + leave + body + leave + ["}"]
        if k == 17 and self.loops: return ["if (%s %% 3 == 1) %s;" % (r.choice(self.vars), r.choice(["break", "continue"]))]
        if k == 18: return ["if (%s %% 7 == %d) return %s;" % (r.choice(self.vars), r.randint(0, 6), self.value())]
        if k == 19:
            v = r.choice(self.vars)
            return ["switch (%s & 3) {" % v, "case 0: {"] + self.block(d + 1) + ["  break; }", "case 1: {"] + self.block(d + 1) + ["}", "default: %s += 1;" % v, "}"]
        if k == 20: return ["{ M* z = new M[(%s) & 7]; %s += made; delete[] z; }" % (self.value(), r.choice(self.vars))]
        if k == 21: return ["{ V* z = %s; try { %s += z->run(%s); } catch (...) { delete z; throw; } delete z; }" % (r.choice(["new V", "new W(%s)" % self.value()]), r.choice(self.vars), self.value())]
        if k == 22: return ["if (A w%d(%s); w%d.v() > %d) {" % (n, self.value(), n, r.randint(0, 40))] + self.block(d + 1) + ["}"]
        if k == 23: return ["while (A(%s).v() %% %d == 0) { %s++; tick(); }" % (self.vars[0], r.randint(2, 4), self.vars[0])]
        return ["{ A* z = new A(%s); %s += z->v(); delete z; }" % (self.value(), r.choice(self.vars))]


def program(r):
    n = r.randint(3, 7)
    files, declared = [[], []], []
    for i in range(n):
        f = Function(r, i)
        tail = " noexcept" if r.random() < .05 else ""
        declared.append("int f%d(int p, int q)%s;" % (i, tail))
        files[r.randrange(2)].append("int f%d(int p, int q)%s {\n%s\n  return p ^ q;\n}" % (i, tail, "\n".join(f.block(0) + f.block(0))))
    main = ["int main() {", "  setvbuf(stdout, 0, _IONBF, 0);", "  for (int i = 0; i < 10; i++) {"]
    for i in range(n):
        main.append('    try { P("= %%d", f%d(i * 3, i)); } catch (int x) { P("int %%d", x); } catch (const E0& e) { P("E %%d", e.v()); } catch (const A& e) { P("A %%d", e.a); }'
                    ' catch (...) { P("other"); } P(" [%%d]\\n", alive);' % i)
    return HEAD.replace("PAD", str(r.randint(1, 40))) + "\n".join(declared) + "\n", TAIL + "\n".join(files[0]) + "\n", "\n".join(files[1] + main + ["  }", "}"]) + "\n"


def run(command, seconds=60):
    try: return subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=seconds)
    except subprocess.TimeoutExpired: return subprocess.CompletedProcess(command, 124, b"", b"too slow")


# one program; the answer is (what is wrong, or "", or None if CXX refuses the program)
def one(number):
    r = random.Random(number)
    head, a, b = program(r)
    arch, base = "--arch=" + r.choice("ABCDDDD"), os.path.join(folder, "exceptions%d" % number)
    open(base + ".h", "w").write(head)
    for f, text in (("a", a), ("b", b)): open(base + f + ".cpp", "w").write('#include "exceptions%d.h"\n' % number + text)
    problem = ""
    for f in "ab":
        if run([cxx, "-std=c++17", "-w", "-c", base + f + ".cpp", "-o", base + f + ".g.o"]).returncode: return None
    for f in "ab":
        q = run([gpucc, arch, "-w", "-c", base + f + ".cpp", "-o", base + f + ".n.o"])
        if q.returncode: problem = "refused: " + q.stderr.decode(errors="replace").split("\n")[0]; break
    right = None
    for pair in () if problem else ("gg", "nn", "gn", "ng"):
        q = run([cxx, base + "a.%s.o" % pair[0], base + "b.%s.o" % pair[1], "-o", base + ".x"])
        if q.returncode: problem = "%s does not link: %s" % (pair, q.stderr.decode(errors="replace")[-300:]); break
        q = run([base + ".x"], 10)
        if right is None: right = (q.returncode, q.stdout)
        elif right != (q.returncode, q.stdout): problem = "%s %s: other output, status %d, not %d" % (arch, pair, q.returncode, right[0]); break
    for f in ("a.g.o", "b.g.o", "a.n.o", "b.n.o", ".x") + (() if problem else (".h", "a.cpp", "b.cpp")):
        if os.path.exists(base + f): os.remove(base + f)
    return problem


start, right, refused, wrong, number = time.time(), 0, 0, 0, seed * 100000
workers = max(1, (os.cpu_count() or 2) // 2)
with concurrent.futures.ThreadPoolExecutor(workers) as pool:
    while time.time() - start < seconds and wrong < 10:
        for i, problem in enumerate(pool.map(one, range(number, number + 2 * workers)), number):
            if problem is None: refused += 1
            elif problem: wrong += 1; print("%s: %s" % (os.path.join(folder, "exceptions%d" % i), problem), flush=True)
            else: right += 1
        number += 2 * workers
print("%d programs right, %d wrong, %d refused by %s" % (right, wrong, refused, cxx))
sys.exit(wrong != 0)
