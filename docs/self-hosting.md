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
| Assembler | yes, for x86-64 | |
| Linker | no | the system's `cc` |
| C library | no | glibc, musl, or that of the system |
| Processors | x86-64 | the releases for ARM, RISC-V and PowerPC come from zig, and there gpucc still makes x86-64 code |
| File formats | ELF | PE (Windows) and Mach-O (macOS) come from zig |

## Steps

Each step ends with something that can be checked, and is useful alone.

1. **The host half on Linux, x86-64. Done.** gpucc compiles all of its own source, with its own headers, and
   `make -f portable/Makefile bootstrap` checks the three stages; `cc` still links.
   Two runs of gpucc with several threads give files with another order inside, so the stages are compared with
   `GPURT_WORKERS=1` until the order no longer depends on the threads. The vector instructions with which the host half
   reads files faster are left out when gpucc compiles it, because gpucc has no vector types.
2. **A linker.** ELF objects and archives become a static executable. The functions under `new`, exceptions and `type_info`
   have to come from gpucc as well, or from an archive that it can link. *Check: the three stages with a static C library
   (musl) and no `cc`; all test programs behave as before.*
3. **The C library.** gpucc compiles musl, so one file holds compiler, linker, headers and library. *Check: the stages on
   a system without any development package.*
4. **More processors:** AArch64 first, then RISC-V 64 and PowerPC 64. The intermediate code of generator D is the place
   to start from. *Check: the test suites under QEMU, and the three stages for each.*
5. **More systems:** PE with import tables for Windows, Mach-O with a signature for macOS, FreeBSD. *Check: the tests under
   Wine and Darling, as in the CI today.*
6. **Releases made by gpucc alone.** The CI builds every file from one gpucc and compares it with the stage before.

"Hardware agnostic" also means that the compiler itself runs its kernels on what is there: any processor today, NVIDIA cards
with a build by `nvcc`, and four of the lexer kernels through OpenCL. gpucc can make SPIR-V of its own kernels only when
that supports what they use, first of all recursion, which shaders and OpenCL kernels do not allow. That is a line of
work of its own.
