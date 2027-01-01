#!/usr/bin/env python3
"""Random OpenMP programs with one right result: gpucc against gcc without OpenMP.

gcc 13 with OpenMP is no reference: loops that count an unsigned variable down never run with some schedules.

Variables with lastprivate are only printed if the loop ran, as they have no specified value otherwise.

usage: fuzz_openmp.py GPUCC [SEED [SECONDS [DIR]]]
"""
import os, random, subprocess, sys, time

TYPES = ["int", "long", "unsigned", "unsigned long", "short", "signed char"]


def loop(r, var, declare):
    """A loop header, with a number of iterations that is between 0 and about 60"""
    kind = r.choice(TYPES[:4])
    n, step = r.choice([0, 1, 2, r.randint(3, 60)]), r.randint(1, 7)
    first = r.randint(0, 50) if kind.startswith("unsigned") else r.randint(-50, 50)
    if r.random() < 0.5:
        op, last = r.choice([("<", first + n * step - r.randint(0, step - 1)), ("<=", first + n * step - 1 - r.randint(0, step - 1))]) if n else ("<", first)
        change = r.choice([f"{var} += {step}", f"{var} = {var} + {step}", f"{var} = {step} + {var}"]) if step > 1 else r.choice([f"{var}++", f"++{var}"])
    else:
        first += n * step + 1
        op, last = r.choice([(">", first - n * step + r.randint(0, step - 1)), (">=", first - n * step + 1 + r.randint(0, step - 1))]) if n else (">", first)
        change = r.choice([f"{var} -= {step}", f"{var} = {var} - {step}"]) if step > 1 else r.choice([f"{var}--", f"--{var}"])
    test = f"{var} {op} {last}" if r.random() < 0.7 else f"{last} { {'<': '>', '<=': '>=', '>': '<', '>=': '<='}[op] } {var}"
    return f"for ({kind + ' ' if declare else ''}{var} = {first}; {test}; {change})"


def schedule(r):
    s = r.choice(["", "static", "static", "dynamic", "guided", "auto", "runtime"])
    chunk = f", {r.choice(['1', '2', 'chunk', '7', '100'])}" if s in ("static", "dynamic", "guided") and r.random() < 0.6 else ""
    return f" schedule({s}{chunk})" if s else ""


def expression(r, names):
    a, b = r.choice(names), r.choice(names)
    return r.choice([f"{a}", f"{a} * {r.randint(1, 9)}", f"({a} ^ {b})", f"{a} + {b}", f"({a} & {r.randint(1, 255)})", f"({a} % {r.randint(2, 9)} ? {b} : {a})"])


def task_graph(r, k):
    """Tasks that must behave as if they ran one after the other, because of what they say about the variables they use"""
    size = r.randint(2, 6)
    code = ""
    for i in range(r.randint(2, 9)):
        to, a, b = r.sample(range(size), 2) + [r.randrange(size)]
        reads = sorted({a, b} - {to})
        depends = f" depend({r.choice(['inout', 'out'])}: g{k}[{to}]) depend(in: {', '.join(f'g{k}[{x}]' for x in reads)})"
        more = r.choice(["", "", "", " if(0)", " if(q % 3)", " final(q & 1)", " untied", " mergeable", " priority(q)"])
        use = "+".join(f"g{k}[{x}]" for x in reads)
        code += f"#pragma omp task{depends} firstprivate(q){more}\n{{ "
        if r.random() < 0.3:  # children, for which it waits
            wait = r.choice(["taskwait", "taskgroup"])
            inner = f"\n#pragma omp task shared(s)\n{{\n#pragma omp atomic\ns += {use};\n}}\n"
            loop = f"for (int c = 0; c < {r.randint(1, 5)}; c++) {{ {inner} }}"
            code += f"unsigned s = 1; " + (f"{loop}\n#pragma omp taskwait\n" if wait == "taskwait" else f"\n#pragma omp taskgroup\n{{ {loop} }}\n") + f"g{k}[{to}] = g{k}[{to}] * 5 + s; }}\n"
        else:
            code += f"g{k}[{to}] = g{k}[{to}] * {r.randint(2, 9)} + ({use}) + q; }}\n"
        if r.random() < 0.15:
            code += "#pragma omp taskwait" + r.choice(["", f" depend(in: g{k}[{to}])"]) + f"\nseen += g{k}[{to}];\n"
    return (f"unsigned g{k}[{size}] = {{1, 2}}, seen{k} = 0;\n#pragma omp parallel num_threads({r.randint(1, 7)})\n#pragma omp {r.choice(['single', 'master', 'single nowait'])}\n"
            f"{{ unsigned seen = 0;\nfor (int q = 0; q < {r.randint(1, 30)}; q++) {{\n{code}}}\nseen{k} = seen; }}\nfor (int q = 0; q < {size}; q++) printf(\"%u \", g{k}[q]); printf(\"%u\\n\", seen{k});\n")


def block(r, k):
    n = r.choice(["", f" num_threads({r.randint(1, 9)})"])
    t = r.choice(TYPES)
    what = r.randrange(10)
    if what >= 8:
        return task_graph(r, k)
    if what <= 2:  # loop with reductions
        depth = r.choice([1, 1, 2, 3])
        names = ["i", "j", "k"][:depth]
        op, start = r.choice([("+", "3"), ("^", "9"), ("|", "4"), ("&", "-1"), ("max", "-1000"), ("min", "1000"), ("-", "5")])
        value = f"({t})({expression(r, names)})"  # for min and max, all in one type
        update = f"m{k} = {value} {'>' if op == 'max' else '<'} m{k} ? {value} : m{k};" if op in ("max", "min") else f"m{k} {op}= {value};"
        extra, code = "", ""
        if r.random() < 0.4:
            extra += f" lastprivate(l{k})"
            code += f" l{k} = {expression(r, names)};"
        if r.random() < 0.4:
            extra += f" firstprivate(f{k})"
            code += f" cnt += f{k};"
        if depth == 1 and r.random() < 0.3:
            code += " if (i % 3 == 0) continue; cnt += 7;"
        order = f" #pragma omp ordered\n {{ h = h * 31 + (unsigned)({expression(r, names)}); }}\n" if r.random() < 0.3 else ""
        heads = "\n".join(loop(r, v, True) for v in names)
        c = f" collapse({depth})" if depth > 1 else ""
        clauses = f"{c}{schedule(r)}{' ordered' if order else ''} reduction({op}:m{k}) reduction(+:cnt, ran){extra}"
        head = f"#pragma omp parallel for{n}{clauses}\n" if r.random() < 0.6 else f"#pragma omp parallel{n}\n#pragma omp for{clauses}\n"
        return (f"{t} m{k} = ({t}){start}, l{k} = 77, f{k} = {r.randint(0, 9)}; ran = 0;\n{head}{heads} {{ ran++; cnt++; {update}\n{order}{code} }}\n"
                f"printf(\"%ld %ld %ld %u\\n\", (long)m{k}, cnt, ran ? (long)l{k} : 0L, h);\n")
    if what == 3:  # array section
        size, first = r.randint(3, 12), r.randint(0, 2)
        return (f"{t} a{k}[{size + 2}] = {{1, 2}};\n#pragma omp parallel for{n}{schedule(r)} reduction(+:a{k}[{first}:{size}])\n{loop(r, 'i', True)} "
                f"a{k}[{first} + (unsigned)i % {size}] += {expression(r, ['i'])};\nfor (int q = 0; q < {size + 2}; q++) printf(\"%ld \", (long)a{k}[q]); printf(\"\\n\");\n")
    if what == 4:  # loop variable from outside, with its last value
        return f"int o{k} = 5; ran = 0;\n#pragma omp parallel for{n}{schedule(r)} lastprivate(o{k}) reduction(+:cnt, ran)\n{loop(r, f'o{k}', False)} {{ cnt += o{k}; ran++; }}\nprintf(\"%d %ld\\n\", ran ? o{k} : 0, cnt);\n"
    if what == 5:  # tasks in the order of their dependences
        steps = "".join(f"#pragma omp task depend(inout: v{k}) firstprivate(q){r.choice(['', ' untied', ' priority(2)', ' if(q & 1)'])}\nv{k} = v{k} * {r.randint(2, 9)} + q + {i};\n" for i in range(r.randint(1, 4)))
        return (f"unsigned v{k} = 1;\n#pragma omp parallel{n}\n#pragma omp single{r.choice(['', ' nowait'])}\nfor (int q = 0; q < {r.randint(1, 12)}; q++) {{\n{steps}}}\nprintf(\"%u\\n\", v{k});\n")
    if what == 6:  # sections, atomics, critical
        guard = r.choice(["atomic", "critical", "critical(name)", "atomic update seq_cst"])
        parts = "".join(f"#pragma omp section\n{{\n#pragma omp {guard}\ns{k} += {i * 3 + 1};\n}}\n" for i in range(r.randint(1, 6)))
        return f"{t} s{k} = 0;\n#pragma omp parallel sections{n}\n{{\n{parts}}}\nprintf(\"%ld\\n\", (long)s{k});\n"
    grain = r.choice(["", " grainsize(3)", " num_tasks(5)"])  # taskloop
    return (f"long y{k} = 0;\n#pragma omp parallel{n}\n#pragma omp master\n#pragma omp taskloop{grain} shared(y{k})\n{loop(r, 'i', True)} {{\n#pragma omp atomic\ny{k} += {expression(r, ['i'])};\n}}\nprintf(\"%ld\\n\", y{k});\n")


def program(r):
    blocks = "".join(block(r, k) for k in range(r.randint(2, 6)))
    blocks = blocks.replace("\n #pragma", "\n#pragma")
    return f"#include <stdio.h>\nint main(void) {{\nlong cnt = 0, ran; int chunk = {r.randint(1, 6)}; unsigned h = 1;\n{blocks}return 0;\n}}\n"


def run(command, **more):
    try:
        p = subprocess.run(command, capture_output=True, timeout=30, **more)
        return p.returncode, p.stdout.decode("latin-1")
    except subprocess.TimeoutExpired:
        return "timeout", ""


def main():
    gpucc, seed = sys.argv[1].split(), int(sys.argv[2]) if len(sys.argv) > 2 else 1
    seconds, where = float(sys.argv[3]) if len(sys.argv) > 3 else 50, sys.argv[4] if len(sys.argv) > 4 else "."
    os.makedirs(where, exist_ok=True)
    end, done, bad, refused = time.time() + seconds, 0, 0, 0
    c, mine, reference = (os.path.join(where, f"omp{seed}{x}") for x in (".c", ".gpucc", ".gcc"))
    while time.time() < end:
        r = random.Random(seed * 1000003 + done + bad + refused)
        with open(c, "w") as f:
            f.write(program(r))
        if run(["gcc", "-w", "-fwrapv", c, "-o", reference])[0] != 0:
            refused += 1  # the generator's fault
            continue
        built = run(gpucc + ["-fopenmp", c, "-o", mine])
        want, right = run([reference]), built[0] == 0
        for _ in range(8):  # threads do not always meet in the same way
            env = dict(os.environ, OMP_NUM_THREADS=str(r.choice([1, 2, 4, 7])), OMP_SCHEDULE=r.choice(["static", "dynamic,2", "guided"]), OMP_WAIT_POLICY=r.choice(["active", "passive"]))
            right = right and run([mine], env=env) == want
        if right:
            done += 1
        else:
            bad += 1
            os.replace(c, os.path.join(where, f"omp-bad-{seed}-{done + bad + refused}.c"))
    print(f"{done} programs right, {bad} wrong, {refused} refused by gcc")
    return bad != 0


if __name__ == "__main__":
    sys.exit(main())
