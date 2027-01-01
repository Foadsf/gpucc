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
| C++ library | the headers, in `include/`, and what is under them: `new`, exceptions and `type_info`, in `include/support/` | libstdc++ takes the place of the latter where it is installed |
| Assembler | yes, for x86-64 and AArch64, also for files (`.s`) | files that need the preprocessor (`.S`) or macros |
| Linker | yes, for static programs (`src/host_link.hpp`) | the system's `cc` for programs with shared libraries |
| C library | yes, musl 1.2.5 from its source (`scripts/musl.sh`) | glibc or that of the system, where there is one, unless `-mmusl` asks for the one inside gpucc |
| Processors | x86-64; for AArch64 the object files of C and assembly language | linking for AArch64, its C library, C++; the releases for ARM, RISC-V and PowerPC come from zig, and there gpucc still makes x86-64 code |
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
   for byte.
3. **The libraries. Done** on Linux, x86-64. The one for C: `sh scripts/musl.sh gpucc musl-1.2.5 DIR` compiles, assembles and archives
   musl with gpucc alone, in about 5 seconds, and `gpucc -static --sysroot=DIR` makes programs with it.
   `make -f portable/Makefile libc MUSL_SOURCE=...` compares five test programs (input and output, text, mathematics, complex numbers, system) with
   what musl by gcc prints, and runs the C test suites; SQLite and Lua behave as with gcc and glibc.
   One thing differs from musl by gcc: `long double` has the precision of `double`, as in musl for ARM. What libgcc does
   for 128-bit integers and complex numbers is in `include/support/arith.c`, which gpucc compiles when a program needs it.
   What is under C++ is there in the same way: `cxx.cpp` (`new`, `dynamic_cast`, exceptions), `types.c` (`type_info` of the
   built-in types) and `unwind.c`, which reads `.eh_frame`. Code of g++ and clang++ prints the same with them as with libstdc++.
   `make -f portable/Makefile full MUSL_SOURCE=...` puts that library **inside the executable**, so one file makes C and C++
   programs on a system without any development package, or without anything at all (`scripts/nothing.sh`).
   `LIBC=-mmusl sh scripts/bootstrap.sh ...` runs the three stages with what is inside, so **the gpucc that comes out has no code
   of any other compiler in it**. It passes all tests, has the same library inside, and makes that library again with the same
   bytes. The CI checks all this, and that gpucc writes the same programs on every system it runs on.
   OpenMP programs find their runtime there too, `openmp.c`, in place of GCC's `libgomp`.
   Still open: real x87 `long double` is missing.
4. **More processors:** AArch64 first, then RISC-V 64 and PowerPC 64.
   AArch64, first part, **done**: `gpucc --target=aarch64-linux -c` compiles C, from the intermediate code of generator D. `scripts/arm.sh`
   tests it on an ARM computer in the CI. The second part, **done** as well: an assembler, for `asm` statements and `.s` files. With it gpucc compiles
   musl (`memcpy` and `memset` from C, because their ARM versions need the preprocessor) and its own OpenMP runtime for ARM, and programs
   with these two pass the tests in an emulator. Next: the linker, and musl
   inside gpucc; then C++ with its exceptions. *Check: the test suites on ARM, and the three stages for each processor.*
5. **More systems:** PE with import tables for Windows, Mach-O with a signature for macOS, FreeBSD. *Check: the tests under
   Wine and Darling, as in the CI today.*
6. **Releases made by gpucc alone.** The CI builds every file from one gpucc and compares it with the stage before.

"Hardware agnostic" also means that the compiler itself runs its kernels on what is there: any processor today, NVIDIA cards
with a build by `nvcc`, and four of the lexer kernels through OpenCL. gpucc can make SPIR-V of its own kernels only when
that supports what they use, first of all recursion, which shaders and OpenCL kernels do not allow. That is a line of
work of its own.
