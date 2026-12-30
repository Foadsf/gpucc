# gpucc without CUDA

This directory runs gpucc's kernels on hardware from any vendor. The CUDA dialect in `src/` stays the
single source: every backend compiles the same kernels, and the original `make` with `nvcc` uses the
same files.

## Ready-made executables

The [releases](https://github.com/Foadsf/gpucc/releases) have one file per system. It needs nothing else: the
headers, C library headers for the target, and the OpenCL device code are inside.

| System | Processors | Tested in CI on |
|---|---|---|
| Linux, static, any distribution | x86-64, AArch64, RISC-V 64, POWER little-endian | Alpine; RISC-V and POWER in QEMU |
| Linux with OpenCL, glibc 2.28 or newer | x86-64, AArch64 | Debian 10 |
| Windows | x86-64, AArch64 | Windows Server 2025, Windows 11 |
| macOS 11 or newer | AArch64, x86-64, or both in one file | x86-64: [Darling](https://www.darlinghq.org) on Linux. AArch64: **never run**, only file format and signature are checked |
| FreeBSD 14 | x86-64 | FreeBSD 14.4 |

**gpucc always generates code for x86-64 Linux.** Elsewhere it is a cross-compiler. All of them must write
byte for byte the same object files, and CI compares them.

* `-c` works everywhere. Linking needs a C compiler for the target: `cc`, `gcc` or `clang` on x86-64 Linux, and
  `x86_64-linux-gnu-gcc` or similar elsewhere. `GPUCC_CC` names another one, `GPUCC_AS` another assembler, which
  only unusual inline assembly needs.
* C library headers come from `--sysroot=DIR`, else from the machine if it is x86-64 Linux, else from musl 1.2.5
  inside the executable. `-nostdinc "-I<gpucc>/libc"` asks for the latter.
* The macOS files have an ad-hoc signature, the Windows files none. Both systems may ask before they start a downloaded program.
* The daemon needs Unix sockets and is not available on Windows. CI does not test it.

## Build

```bash
make -j4 -f portable/Makefile            # the whole compiler on any CPU: a C++17 compiler, nothing else
make -f portable/Makefile test           # all tests: C99, asm, atomics, threads, OpenMP, wrong programs
make -f portable/Makefile hpc            # MPI, OpenCL, Vulkan and OpenGL programs on this computer's devices
make -f portable/Makefile mpi            # gpucc-mpi, one gpucc per rank
make -f portable/Makefile opencl-test    # same object files with the lexer on the device and on the CPU?
make -f portable/Makefile spirv          # lexer kernels as SPIR-V, and an OpenCL program that runs them
make -f portable/Makefile pcuda ACPP=... # lexer kernels through AdaptiveCpp
make -f portable/Makefile selfhost       # gpucc compiles its own C sources
```

`portable/spirv/lexer.spv` is checked in, so that only a change of the lexer kernels needs clang and `llvm-spirv`:
run `make spirv` and copy `build-portable/lexer.spv` there. `CPU=-march=native` tunes for the machine at hand.
`.github/workflows/release.yml` shows how the executables are cross-built.

## What works

| Backend | Scope | State |
|---|---|---|
| CPU, any number of threads | **the whole compiler** | all test suites pass; Lua and SQLite behave like builds by gcc |
| MPI | the whole compiler, files spread over ranks | works; needs a common file system |
| OpenCL with SPIR-V | 4 of 5 lexer kernels, **used by the compiler** | same object files as with the CPU backend on Intel HD 4400 and Mesa llvmpipe |
| SYCL compiler (AdaptiveCpp PCUDA) | the same 4 kernels | same results on its CPU device and, through PTX, on a GeForce GT 735M; not on Intel |
| CUDA (`nvcc`) | the whole compiler | compiles with nvcc 11.8 for `sm_80`; not linked or run, for lack of such a GPU |
| Vulkan, OpenGL | nothing | see below |

SQLite 3.50.4, one file of 262,916 lines, on an i7-4500U laptop from 2013 (2 cores, 4 threads): gpucc
0.9 to 1.3 s from run to run, `gcc -O0` 8.4 s. The lexer kernels in the test programs, on the same
file without preprocessing (9 MB), about: CPU 0.41 s, HD 4400 0.44 s, GT 735M
0.26 s. The two GPU times include scans on the CPU and copies.

### The lexer on an OpenCL device

```bash
GPUCC_OPENCL=1 build-portable/gpucc -c file.c                   # first GPU that takes SPIR-V, else any such device
GPUCC_OPENCL="HD Graphics 4400" build-portable/gpucc -c file.c  # part of a device name
```

Without `GPUCC_OPENCL`, or with 0, everything runs on the CPU. A daemon takes the setting from its own start.
Four kernels run on the device: `k_dfa_chunk_reduce`, `k_lex_find_starts`, `k_lex_count_chunks` and
`k_lex_emit_chunks`. The scans between them, `k_lex_classify_tokens` and all later stages stay on the CPU.
If the device is missing or fails, gpucc prints a warning and the CPU does the rest.

It is off by default because it does not pay off here yet. For `sqlite3.c` on the HD 4400 the first two
kernels and their scan take about 21 ms instead of 46, the other two about as long as on the CPU. But
opening the device takes 0.3 s in every run, so the whole compilation takes 1.1 s instead of 0.8 s. A
daemon opens it only once.

The other device backend, AdaptiveCpp, runs kernels only in a test program.

## Compiling programs for parallel machines

gpucc compiles C programs that use these interfaces. CI runs such programs with the released executable.

| Interface | How | Tested with |
|---|---|---|
| OpenMP 4.5, exceptions below | `-fopenmp`; linking needs GCC's `libgomp` | `tests/openmp.c` in all code generators; random programs compared with gcc |
| Threads | C11 atomics, `__atomic` and `__sync` functions, `_Thread_local` | `tests/portable/atomics.c`; `tests/tls.c`, half compiled by gcc |
| MPI | headers and libraries of the MPI at hand | Open MPI, 1 and 3 processes with 2 threads each |
| OpenCL | `CL/cl.h`, `-lOpenCL` | Intel HD 4400 (Beignet), PoCL, Mesa llvmpipe |
| Vulkan with SPIR-V | `vulkan/vulkan.h`, `-lvulkan` | Intel HD 4400, Mesa llvmpipe |
| OpenGL 4.3 compute | EGL, no window needed | Intel HD 4400, Mesa llvmpipe |

```bash
gpucc -fopenmp program.c -o program
gpucc -fopenmp program.c -o program $(mpicc --showme:compile) $(mpicc --showme:link)
```

**These are host programs.** The code for the device is written in OpenCL C, GLSL or SPIR-V, and the driver or another
compiler translates it. gpucc does not generate SPIR-V. SYCL is C++, which gpucc does not compile.

What OpenMP cannot do yet:

* `target` and `teams` regions run on the CPU.
* These are refused with a message: `declare reduction`, `task_reduction`, `ordered` with `depend`, `atomic compare`,
  `detach`, loops that `collapse` with bounds that depend on each other, iterators, and `lastprivate(conditional:)`.
* `default(none)` is accepted, but gpucc does not check it.
* `simd` is accepted, but gpucc generates no vector instructions for it.

## Errors and limits

Upstream compiles many wrong programs without a word, and leaves out what does not fit in its tables. Here a
program that gpucc cannot compile correctly should give a message and no object file:

```
wrong.c:4: error: in function 'main': undeclared identifier 'missing'
    return missing;
           ^
```

This covers undeclared names, missing semicolons, members, labels and headers, `#error`, braces, nesting that is
too deep, and every table that is full. The tables are much larger than in the CUDA build. Still open:

* Not every error is found. gpucc checks the syntax of the whole file, but hardly checks types, so use another compiler
  to check a program.
* **These forms are correct C, but gpucc generates wrong code for them without a message:** arrays of arrays with a
  variable length (`int m[n][n];`, also as a parameter), `sizeof` of a variable-length array, `sizeof a[0]` without
  parentheses outside functions (`sizeof(a[0])` works), and a member that is initialized twice in one list.
* These forms are refused: the address of a label (`&&label`), `sizeof(type){...}`, and the old `{name: value}`.
* `--arch=A`, `B` and `C` select upstream's older code generators. They compile only the `asm` statements that gpucc can
  encode itself, and refuse the others. The default, `D`, takes all of them.
* An atomic parameter of a function is an ordinary variable inside it.
* `long double` is calculated as `double`. Arrays are limited to 2 GB.
* `-E`, `-S` and `-M` are not supported. The optimization options are accepted and ignored.
* A string literal of several megabytes takes very long.

`tests/errors` has a program for each message, `tests/portable` programs with large tables.

## How it works

* `include/gpurt.h`, `src/gpurt.cpp`: the CPU runtime. Blocks go to a pool of threads. Each CUDA thread of
  a block is a small fiber, and 32 of them form a real warp, because gpucc's kernels depend on warp
  shuffles and ballots.
* `include/cuda_runtime.h`, `include/cub/cub.cuh`: the part of CUDA and CUB that gpucc uses.
* `tools/chevron.c`: turns `kernel<<<grid, block>>>(args)` into plain C++.
* `include-spirv/`, `tools/spirv.sh`: clang and `llvm-spirv` make one SPIR-V module, checked by `spirv-val`.
* `include/lex_offload.h`, `include/lex_device.h`, `src/lex_opencl.c`: the lexer on an OpenCL device. The
  SPIR-V module is in the executable. `include/cl_dyn.h` loads the OpenCL library when it is needed.
* `../src/host_os.hpp`: everything that depends on the operating system. `tools/embed.c` puts files into the executable.
* `include-pcuda/`: what AdaptiveCpp's portable CUDA lacks.

**Lanes run in lockstep order.** Kernels read shared state after a barrier, and lane 0 then changes it.
On a GPU, all lanes have read it by then. So the CPU runtime lets lane 0 run last. If lanes of a warp
meet at different operations, the program stops and names the kernel.

Settings: `GPURT_WORKERS=n` sets the number of threads, `GPURT_TRACE=1` prints the time of each kernel.

## What limits the GPU backends

* **Recursion.** SPIR-V forbids it, for OpenCL and for Vulkan. A kernel that reaches a recursive function
  has to be rewritten with its own stack first. Upstream reserves 48 KB of stack per thread for its parsers.
* **Warp operations.** Many kernels need shuffles and ballots over exactly 32 lanes. OpenCL drivers may
  offer sub-groups of another size, or none.
* **Pointers inside structures.** Most kernels receive structures full of device pointers. OpenCL needs
  shared virtual memory for that, Vulkan needs buffer device addresses. OpenGL has neither.
* **Doubles.** `k_lex_classify_tokens` parses floating-point literals with them. Some GPUs have none.

## Self-compilation

gpucc compiles C. Its own source is C++17 with templates, so it cannot compile itself today. What it can
compile is its C part: `chevron.c`, `gpucc_client.c` and `gpucc_mpi.c`. `make selfhost` checks that the `chevron` built
by gpucc handles all of gpucc's sources exactly like the one built by the system compiler.

Two ways lead to the full goal:

1. **Through generated C.** Translate the C++ to C with an LLVM-to-C translator and compile that with
   gpucc. This tests gpucc hard and needs no rewrite, but the generated C is not readable source, and
   the C++ library stays a dependency.
2. **Move the source to C,** one part at a time, starting with the runtime and the host code. Every part
   that has moved is compiled by gpucc from then on.

A C++ front end inside gpucc would be a third way, and by far the longest.
