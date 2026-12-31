# Self-hosting

The goal: gpucc builds gpucc, as one executable that needs nothing else, for every major system and processor. No other
compiler, assembler, linker or library takes part.

**Proof:** three stages. Some compiler builds gpucc 1, gpucc 1 builds gpucc 2, and gpucc 2 builds gpucc 3. The files of 2
and 3 must be identical byte for byte, for each target, and the test suites must pass with 2.

## State

| Part of a build | Done by gpucc | Still done by others |
|---|---|---|
| Kernels (preprocessor, C, C++, code generators, SPIR-V, ELF writer) | yes, checked by `make -f portable/Makefile self` | |
| Runtime that starts the kernels on threads (`gpurt.cpp`) | yes, checked in the same way | |
| Host half (`main.cu`, `host_*.hpp`) | yes, checked by `make -f portable/Makefile bootstrap` | |
| C++ library | the headers, in `include/` | what is under them: `new`, exceptions and `type_info` from libstdc++ |
| Assembler | yes, for x86-64, also for files (`.s`) | files that need the preprocessor (`.S`) or macros |
| Linker | yes, for static programs (`src/host_link.hpp`) | the system's `cc` for programs with shared libraries |
| C library | yes, musl 1.2.5 from its source (`scripts/musl.sh`), but for `<complex.h>` | glibc or that of the system, unless `--sysroot` names the one by gpucc |
| Processors | x86-64 | the releases for ARM, RISC-V and PowerPC come from zig, and there gpucc still makes x86-64 code |
| File formats | ELF | PE (Windows) and Mach-O (macOS) come from zig |

## Steps

Each step ends with something that can be checked, and is useful alone.

1. **The host half on Linux, x86-64. Done.** gpucc compiles all of its own source, with its own headers, and
   `make -f portable/Makefile bootstrap` checks the three stages.
   Two runs of gpucc with several threads give files with another order inside, so the stages are compared with
   `GPURT_WORKERS=1` until the order no longer depends on the threads. The vector instructions with which the host half
   reads files faster are left out when gpucc compiles it, because gpucc has no vector types.
2. **A linker. Done** for static programs on Linux, x86-64: `gpucc -static`. `make -f portable/Makefile bootstrap` now runs
   without `cc`: gpucc compiles, assembles and links itself, and the finished program is the same in stages 2 and 3, byte
   for byte. The C library, and what is under `new`, exceptions and `type_info`, still come from the archives of the
   system: `libc.a`, `libstdc++.a`, `libgcc_eh.a`. The CI does this with glibc.
3. **The libraries.** The one for C is **done**: `sh scripts/musl.sh gpucc musl-1.2.5 DIR` compiles, assembles and archives
   musl with gpucc alone, in about 5 seconds, and `gpucc -nostdinc -I DIR/include -static --sysroot=DIR` makes programs with it.
   `make -f portable/Makefile libc MUSL_SOURCE=...` compares four test programs (input and output, text, mathematics, system) with
   what musl by gcc prints, and runs the C test suites; SQLite and Lua behave as with gcc and glibc.
   Two things differ from musl by gcc: `long double` has the precision of `double`, as in musl for ARM, and the functions of
   `<complex.h>` are missing, because gpucc has no complex numbers yet.
   Still open: complex numbers, gpucc's own code under `new`, exceptions and `type_info`, and then compiler, linker, headers
   and libraries in one file. An experiment shows that this is near: gpucc linked with this musl makes the same object files,
   but `libstdc++.a` of the system asks for six functions that only glibc has. *Check: the stages on a system without any
   development package.*
4. **More processors:** AArch64 first, then RISC-V 64 and PowerPC 64. The intermediate code of generator D is the place
   to start from. *Check: the test suites under QEMU, and the three stages for each.*
5. **More systems:** PE with import tables for Windows, Mach-O with a signature for macOS, FreeBSD. *Check: the tests under
   Wine and Darling, as in the CI today.*
6. **Releases made by gpucc alone.** The CI builds every file from one gpucc and compares it with the stage before.

"Hardware agnostic" also means that the compiler itself runs its kernels on what is there: any processor today, NVIDIA cards
with a build by `nvcc`, and four of the lexer kernels through OpenCL. gpucc can make SPIR-V of its own kernels only when
that supports what they use, first of all recursion, which shaders and OpenCL kernels do not allow. That is a line of
work of its own.
