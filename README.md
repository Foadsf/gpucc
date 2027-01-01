<p align="center">
  <img src="assets/banner.png" alt="gpucc — compiling C at shader speed" width="100%">
</p>

<p align="center">
  <strong>A compiler of the HPC, by the HPC, for the HPC: a parallel C and C++ compiler for any CPU and for GPUs, that compiles programs for both.</strong>
</p>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  <a href="https://github.com/Foadsf/gpucc/actions/workflows/release.yml"><img src="https://github.com/Foadsf/gpucc/actions/workflows/release.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/Foadsf/gpucc/releases"><img src="https://img.shields.io/github/v/release/Foadsf/gpucc" alt="Release"></a>
</p>

<p align="center">
  <a href="https://github.com/Foadsf/gpucc/releases">Downloads</a> &middot;
  <a href="portable/README.md">What works in detail</a> &middot;
  <a href="docs/self-hosting.md">Self-hosting</a> &middot;
  <a href="docs/sycl.md">SYCL</a> &middot;
  <a href="docs/architecture.md">Architecture</a>
</p>

---

**`gpucc`** is a C and C++ compiler whose stages (preprocessor, lexer, parser, code generators, ELF writer) are parallel
kernels. [Kristian Klemon](https://github.com/kklemon/gpucc) wrote the original, a C compiler that runs on NVIDIA GPUs.
This fork makes it independent of the vendor and extends it for high-performance computing:

- **It runs anywhere.** The same kernels run on any CPU, or with CUDA on an NVIDIA GPU, from cards of 2013 on.
  Part of the lexer also runs on OpenCL devices of any vendor.
- **It compiles parallel programs.** C with OpenMP, MPI, threads and atomics, and programs that use OpenCL, Vulkan or OpenGL.
- **It compiles kernels.** OpenCL C becomes SPIR-V for OpenCL, Vulkan and OpenGL, and SYCL programs become one
  executable, all without LLVM.
- **It is on its way to compiling itself** without any other compiler.

> [!WARNING]
> gpucc is experimental. It passes its test suites, but expect gaps, and do not use it for production builds.

## State

| | State |
|---|---|
| **C99 / GNU C** | works, with complex numbers and `__int128`; SQLite and Lua behave as with gcc |
| **C++17** | a subset: templates, lambdas, virtual functions, exceptions. Objects link with those of g++ and clang++ |
| **OpenMP 4.5** | works on the CPU, with a [few constructs missing](portable/README.md#compiling-programs-for-parallel-machines) |
| **MPI, OpenCL, Vulkan, OpenGL** | programs in C work; tested on Intel, NVIDIA and Mesa's software devices |
| **OpenCL C to SPIR-V** | works; on NVIDIA's old OpenGL driver (470) some large kernels compute wrong values, OpenCL and Vulkan are right |
| **SYCL** | first stage: buffers, USM, `nd_range`, on OpenCL devices or the CPU |
| **CUDA build** | all tests pass on a GeForce GT 735M (Kepler, 2 GB) |
| **Self-hosting** | gpucc compiles, assembles and links itself, and the result does it again with the same bytes. [A C library that it makes too](portable/README.md#a-c-library-by-gpucc) (musl) and its own C++ and OpenMP runtimes are inside: **one file makes C, C++ and OpenMP programs on a system that has nothing else**, and has no code of another compiler in it, on x86-64 Linux. Next: [other systems and processors](docs/self-hosting.md) |
| **Generated code** | for x86-64 Linux; C also as [object files for 64-bit ARM](portable/README.md#64-bit-arm); about as fast as `gcc -O0` |

[portable/README.md](portable/README.md) has the details, what is tested where, and everything that is missing.

## Download

The [releases](https://github.com/Foadsf/gpucc/releases) have one self-contained executable per system: Linux (x86-64,
AArch64, RISC-V, POWER), Windows, macOS and FreeBSD. Outside of x86-64 Linux gpucc is a cross-compiler: it writes
x86-64 Linux code unless `--target` says otherwise. C++, SYCL and what is listed under "New since 0.2.0" in the
[release notes](docs/release-notes.md) came after the last release, so they need a build from source for now.

## Build

```bash
# On any CPU; needs only a C++17 compiler
make -j4 -f portable/Makefile
make -f portable/Makefile test

# With CUDA for an NVIDIA GPU, whose architecture is detected
make -j4
make test
```

Cards before Volta need CUDA 11.8, see [Old NVIDIA cards](portable/README.md#old-nvidia-cards).

## Use

The CPU build is `build-portable/gpucc`, the CUDA build `build/gpucc`.

```bash
gpucc hello.c -o hello                                  # C
gpucc program.cpp -o program                            # C++
gpucc -fopenmp program.c -o program                     # OpenMP
gpucc kernel.cl -o kernel.spv                           # OpenCL C to SPIR-V
gpucc --outdir objs -Iinclude src/*.c                   # many files at once
```

Compiling (`-c`) needs no other tool. Linking still uses the system's `cc`.

## Speed

SQLite 3.50.4 in one file (262,916 lines) on a laptop of 2013 (i7-4500U, 2 cores), without a GPU: **gpucc 0.9 to 1.3 s,
`gcc -O0` 8.4 s**.

The original author's measurements of the CUDA version, not repeated here:

On an **NVIDIA RTX 3090** (warm daemon via `gpucc-client`) vs. **31-vCPU AMD EPYC 7H12** (`-j32`):

| Codebase | Files | LOC | `gpucc` (RTX 3090) | `gcc -j32` (EPYC) | Speedup | Verification |
|---|---:|---:|---:|---:|---:|---|
| **SQLite 3.47** (amalgamation) | 2 | 294K | **~0.06 s** | ~3.8 s (`-O0`) | **~61×** | Bit-identical SQL output |
| **FFmpeg 7.1** (pure C99) | 1,891 | 905K | **~0.21 s** | ~7.5 s (`-O0`) | **~35×** | Bit-exact `libavutil` / `swscale` |
| **Linux 6.12.6 UP** (`x86_64`) | 695 | 614K | **~0.24 s** | ~11.6 s (`-O2`) | **~47×** | Boots live in QEMU |
| **Linux 6.12.6 SMP** (`x86_64`) | 1,648 | 1.46M | **~0.56 s** | ~27.6 s (`-O2`) | **~49×** | Boots live in QEMU (`-smp 2`) |

Also verified bit-identical against `gcc -O2` on **zlib**, **Lua 5.4**, **zstd**, and **mbedTLS**. See [docs/benchmarks.md](docs/benchmarks.md) for cold-start numbers, per-stage timings, and generated binary performance.

For repeated builds with CUDA, [daemon mode](docs/daemon.md) avoids the start of about 150 ms.

---

## How It Works

```mermaid
flowchart LR
    VFS["Host VFS<br/>(1x H2D copy)"] --> PP["GPU Preprocessor<br/>+ Multi-PCH"]
    PP --> LEX["9-State DFA<br/>Monoid Lexer"]
    LEX --> IDX["Radix-Sort<br/>Brace Indexer"]
    IDX --> DECL["GPU Decl Pass<br/>+ Dead-Code BFS"]
    DECL --> CG["GPU Parse → IR<br/>→ RegAlloc → x86-64, AArch64"]
    CG --> ELF["Parallel GPU<br/>ELF64 Emitter"]
```

- **9-State DFA Monoid Lexing**: C lexical states are packed into a 64-bit finite transformation monoid and resolved across raw source bytes via parallel prefix scan, followed by shared-memory coalesced tokenization.
- **Parallel Structural Indexing**: Brace nesting depth is computed via prefix sum and matched with a radix sort, giving every thread $O(1)$ `{` ↔ `}` jumps to skip function bodies during declaration analysis.
- **Automatic Multi-PCH in VRAM**: Common header closures (like Linux kernel headers) are preprocessed and declaration-parsed once and cloned across translation units on GPU.
- **Function- & Intra-Function Parallelism**: Live functions are work-stolen across SMs, and giant functions (such as SQLite's `sqlite3VdbeExec`) split `switch` arms across parallel GPU workers.

For the full pipeline breakdown and the four explored GPU architectures (`--arch=A|B|C|D`), see [docs/architecture.md](docs/architecture.md).

---

## Booting Linux 6.12.6 in QEMU

Also from the original, with the CUDA version:

All **1,648 C files** of an expanded `x86_64` SMP Linux 6.12.6 kernel (SMP, PCI, ACPI, VirtIO, TCP/IP, ext4, overlayfs, cgroups, io_uring, 40 crypto drivers) compile on GPU and boot cleanly in QEMU (`-smp 2`):

```text
Linux (none) 6.12.6 #2 SMP x86_64 GNU/Linux
nproc: 2 | online: 0-1
PCI devices: 8 | VirtIO devices: 2
PING 127.0.0.1: 2 packets transmitted, 2 received, 0% packet loss
crypto drivers: 40
cgroups: cpu cpuacct blkio devices freezer pids
GPUCC_VM_BOOT_OK
```

Full kernel ABI details, inline-assembly handling, and object accounting are in [docs/linux-kernel.md](docs/linux-kernel.md).

---

## Limitations

- **Little optimization.** gpucc compiles fast, but the programs run about as fast as with `gcc -O0`, 2 to 7 times slower than with `gcc -O2`.
- **Complete programs only for x86-64 Linux**, on every system it runs on. For 64-bit ARM it makes object files, from C and assembly language.
- **C++ is a subset**, with a small library of its own. There is no `<iostream>`.
- `long double` is calculated as `double`, so `printf("%Lf")` of glibc does not work with it. Complex numbers are for C only.
- **Few checks of types.** Wrong syntax, undeclared names and full tables give a message with the line, but use another compiler to check a program.
- **No debug information**, no `-E`, `-S` or `-M`.

## Roadmap

- [x] The whole compiler on any CPU, and as one executable for the major systems
- [x] OpenMP, MPI, OpenCL, Vulkan and OpenGL programs
- [x] OpenCL C to SPIR-V
- [x] C++: classes, templates, exceptions; SYCL, first stage
- [x] gpucc compiles, assembles and links itself, checked in three stages
- [x] A C library, musl, compiled, assembled and archived by gpucc alone
- [x] That library inside the executable: one file that makes programs without anything else installed, `-mmusl`
- [x] Complex numbers and all of `__int128`
- [x] What is under C++: `new`, exceptions, `type_info`, so gpucc makes itself without any code of another compiler
- [x] An OpenMP runtime of its own, so parallel programs need no `libgomp`
- [ ] **Self-hosting**: everything in one file, more processors and file formats ([plan](docs/self-hosting.md))
- [ ] More C++: virtual base classes, pointers to members, more of the library
- [ ] More SYCL: reductions, group algorithms, `vec`, sub-groups
- [ ] OpenMP `target` on GPUs
- [ ] More of the compiler itself on GPUs of other vendors
- [ ] Optimization, debug information, full C11 to C23

## Documentation

- [portable/README.md](portable/README.md): what works on which system, C++, SYCL, kernels, errors and limits
- [docs/self-hosting.md](docs/self-hosting.md): the steps to a gpucc that needs no other compiler
- [docs/sycl.md](docs/sycl.md): how SYCL works in gpucc
- [docs/architecture.md](docs/architecture.md): the stages, the code generators, and the source files
- [docs/release-notes.md](docs/release-notes.md): what is new since the last release
- By the original author, for CUDA: [benchmarks](docs/benchmarks.md), [booting Linux 6.12.6](docs/linux-kernel.md), [daemon mode](docs/daemon.md)

## License

[MIT](LICENSE)
