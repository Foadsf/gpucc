# gpucc without CUDA

This directory runs gpucc's kernels on hardware from any vendor. The CUDA dialect in `src/` stays the
single source: every backend compiles the same kernels, and the original `make` with `nvcc` uses the
same files.

## Ready-made executables

The [releases](https://github.com/Foadsf/gpucc/releases) have one file per system. It needs nothing else: its
headers, a C library for the target, its linker and assembler, and the OpenCL device code are inside.

| System | Processors | Tested in CI on |
|---|---|---|
| Linux, static, any distribution | x86-64, AArch64, RISC-V 64, POWER little-endian | Alpine; RISC-V and POWER in QEMU |
| Linux with OpenCL, glibc 2.28 or newer | x86-64, AArch64 | Debian 10 |
| Windows | x86-64, AArch64 | Windows Server 2025, Windows 11 |
| macOS 11 or newer | AArch64, x86-64, or both in one file | x86-64: [Darling](https://www.darlinghq.org) on Linux. AArch64: **never run**, only file format and signature are checked |
| FreeBSD 14 | x86-64 | FreeBSD 14.4 |

**gpucc generates code for x86-64 Linux**, and with [`--target=aarch64-linux`](#64-bit-arm) object files for ARM. Elsewhere it is a cross-compiler. All of them must write
byte for byte the same object files, and CI compares them.

* **`gpucc hello.c -o hello` works everywhere, with nothing else installed** (built from the source; the files of 0.2.0 need a
  C compiler to link). The program is static and runs on any x86-64 Linux.
* The C library, headers and code, comes from `--sysroot=DIR`, else from the machine if that is x86-64 Linux with a C
  library's headers, or another system with those of a cross compiler in `/usr/x86_64-linux-gnu`, else from the inside of gpucc: musl 1.2.5,
  [compiled by gpucc](#a-c-library-by-gpucc). **`-mmusl`** asks for the one inside. Give it for compiling and for linking.
* With the machine's library, programs use its shared libraries, and its `cc`, `gcc` or `clang` links them; `-static` makes
  gpucc link. `GPUCC_CC` names another compiler to link with, `GPUCC_AS` another assembler, which only unusual
  inline assembly needs.
* With the library inside, `-fopenmp` uses gpucc's own [runtime library](#openmp-at-run-time). Shared libraries, such as those of OpenCL and
  Vulkan, do not work with it.
* `gpucc --licenses` shows the licenses of gpucc and musl. Programs with musl in them have to pass on its notice.
* The macOS files have an ad-hoc signature, the Windows files none. Both systems may ask before they start a downloaded program.
* The daemon needs Unix sockets and is not available on Windows. CI does not test it.

## Build

```bash
make -j4 -f portable/Makefile            # the whole compiler on any CPU: a C++17 compiler, nothing else
make -f portable/Makefile full MUSL_SOURCE=DIR  # with a C library inside: build-portable/full/gpucc. DIR has the source of musl 1.2.5
make -f portable/Makefile libc MUSL_SOURCE=DIR  # tests that library
make -f portable/Makefile test           # all tests: C99, asm, atomics, threads, OpenMP, wrong programs (LINK=-static: with gpucc's linker)
make -f portable/Makefile hpc            # MPI, OpenCL, Vulkan and OpenGL programs on this computer's devices
make -f portable/Makefile mpi            # gpucc-mpi, one gpucc per rank
make -f portable/Makefile opencl-test    # same object files with the lexer on the device and on the CPU?
make -f portable/Makefile spirv          # lexer kernels as SPIR-V, and an OpenCL program that runs them
make -f portable/Makefile pcuda ACPP=... # lexer kernels through AdaptiveCpp
make -f portable/Makefile selfhost       # gpucc compiles its own C sources
make -f portable/Makefile bootstrap      # gpucc compiles all of gpucc, and the result does it again: same bytes?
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
| CUDA (`nvcc`) | the whole compiler | runs on a GeForce GT 735M (`sm_35`, 2 GB), see [Old NVIDIA cards](#old-nvidia-cards); compiles for `sm_80`, not run there |
| Vulkan, OpenGL | nothing of the compiler itself | see below; gpucc generates code for them, though |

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
| OpenMP 4.5, exceptions below | `-fopenmp`, with GCC's `libgomp` or gpucc's own runtime | `tests/openmp.c` and `tests/openmp_runtime.c` in all code generators, with both runtimes; random programs compared with gcc |
| Threads | C11 atomics, `__atomic` and `__sync` functions, `_Thread_local` | `tests/portable/atomics.c`; `tests/tls.c`, half compiled by gcc |
| MPI | headers and libraries of the MPI at hand | Open MPI, 1 and 3 processes with 2 threads each |
| OpenCL | `CL/cl.h`, `-lOpenCL` | Intel HD 4400 (Beignet), GeForce GT 735M, PoCL, Mesa llvmpipe |
| Vulkan with SPIR-V | `vulkan/vulkan.h`, `-lvulkan` | Intel HD 4400, GeForce GT 735M, Mesa llvmpipe |
| OpenGL 4.3 compute | EGL, no window needed | Intel HD 4400, GeForce GT 735M, Mesa llvmpipe |

```bash
gpucc -fopenmp program.c -o program
gpucc -fopenmp program.c -o program $(mpicc --showme:compile) $(mpicc --showme:link)
```

These are host programs. The code for the device can come from gpucc as well: from files in OpenCL C, see the next
section, or from the same C++ file with [SYCL](#sycl).

What OpenMP cannot do yet:

* `target` and `teams` regions run on the CPU.
* These are refused with a message: `declare reduction`, `task_reduction`, `ordered` with `depend`, `atomic compare`,
  `detach`, loops that `collapse` with bounds that depend on each other, iterators, and `lastprivate(conditional:)`.
* `default(none)` is accepted, but gpucc does not check it.
* `simd` is accepted, but gpucc generates no vector instructions for it.
* `cancel` is accepted and does nothing.

### OpenMP at run time

OpenMP programs call a library for threads, loops, tasks and locks. That is GCC's `libgomp` where it is installed. Elsewhere, and
always with `-mmusl`, gpucc's linker compiles `include/support/openmp.c`. It has everything that gpucc's code
and `<omp.h>` need:

* The variables of the environment: `OMP_NUM_THREADS`, `OMP_SCHEDULE`, `OMP_PROC_BIND`, `OMP_PLACES`, `OMP_WAIT_POLICY`, `OMP_STACKSIZE`,
  `OMP_THREAD_LIMIT`, `OMP_MAX_ACTIVE_LEVELS`, `OMP_NESTED`, `OMP_DYNAMIC`, `OMP_MAX_TASK_PRIORITY`, `OMP_DEFAULT_DEVICE`,
  `OMP_DISPLAY_ENV`, and `GOMP_SPINCOUNT`.
* Each thread has a queue of tasks, and idle threads take tasks from the others. A thread in `taskwait` helps with all
  tasks below its own, not only with direct children.
* A program may `fork` after a parallel region and use OpenMP in the child, where `libgomp` hangs.
* Threads have the stack size of the first thread (`ulimit -s`), not the 128 KB of musl.
* With two threads on the two cores of a laptop, a barrier takes 0.28 µs (`libgomp`: 0.61) and a task of a recursive function 0.16 µs
  (0.48). A thread that makes many empty tasks for others needs 0.28 µs for each (0.12). A nested region with bound threads
  (`OMP_PLACES=cores`) takes 82 µs (60); with four threads that are not bound, 1 µs (20). `scripts/openmp_speed.c` measures this.
* It is for objects of gpucc. Those of gcc and clang call more functions than it has; the linker then names what is missing.

## Kernels for GPUs: OpenCL C to SPIR-V

```bash
gpucc kernels.cl -o kernels.spv                          # for OpenCL: clCreateProgramWithIL
gpucc --target=spirv-vulkan kernels.cl -o kernels.spv    # for Vulkan 1.1: vkCreateShaderModule
gpucc --target=spirv-opengl kernels.cl -o kernels.spv    # for OpenGL 4.5: glShaderBinary, glSpecializeShader
```

The language is OpenCL C 1.2, and `include/opencl-c.h` is included by itself. gpucc writes SPIR-V 1.0 directly; neither
LLVM nor any other tool takes part. The entry points have the names of the kernels. `__VULKAN__` or `__OPENGL__` is
defined for these two targets.

Vulkan and OpenGL do not know kernel arguments. This is how a program passes them:

| Kernel argument | Vulkan | OpenGL |
|---|---|---|
| `global` and `constant` pointers | storage buffers in set 0, bindings 0, 1, 2... in their order | the same bindings |
| numbers, vectors, structs | push constants, all in one block, laid out like a C struct | a storage buffer with the same block, at the binding after the last pointer |
| `local` pointers | the number of elements is a specialization constant, 3, 4, 5... in their order through the whole file | the same |
| group size, without `reqd_work_group_size` | specialization constants 0, 1 and 2 | the same |

`tests/hpc/kernels.c` is a complete host program for all three. It runs each kernel as the driver compiles it from source
and as gpucc has compiled it, and compares the results. `scripts/fuzz_kernels.py` does so with every built-in function,
operator and conversion, about 1,600 kernels, and with random ones. Tested on Intel HD 4400 (Vulkan and OpenGL) and on
Mesa llvmpipe (OpenCL and Vulkan). `spirv-val` accepts all the modules.

What it cannot do:

* For all targets: no images and samplers, no `half` arithmetic (`vload_half` and `vstore_half` work), no `goto`, nothing
  from OpenCL C 2.0. A `case` label has to be directly in the block of its `switch`.
* Vulkan and OpenGL have no real pointers. A pointer has to stay in one buffer or array that gpucc can determine:
  `p = c ? a : b` with two buffers is an error, and so are unions, pointers in structs or arrays, `printf` and vectors
  with 8 or 16 components. `size_t` has 32 bits there.
* In a file for Vulkan or OpenGL, all kernels have `reqd_work_group_size`, or none.
* The precision of functions like `sin` and `pow` is that of the driver. In Vulkan and OpenGL, `pow` of a negative number
  is undefined, `x + 0.0f` can keep a negative zero, and `char`, `short`, `long` and `double` need a device that has them.

## SYCL

```cpp
#include <sycl/sycl.hpp>
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(1024, q);
    q.parallel_for(sycl::range<1>(1024), [=](sycl::id<1> i) { p[i] = (int)i[0] * 3; }).wait();
    sycl::free(p, q);
}
```

```bash
gpucc program.cpp -o program      # -fsycl is accepted, but not needed
GPUCC_SYCL=host ./program         # host, gpu, cpu, or part of a device's name; without it the first GPU, else the host
```

One file holds the program and its kernels. The kernels are in the executable as SPIR-V, and `<sycl/sycl.hpp>` is the
whole runtime: it loads OpenCL when the program starts. Without a driver that takes SPIR-V, the kernels run on the
processor, in one thread. [docs/sycl.md](../docs/sycl.md) explains how it works.

* **Works:** `queue`, `device`, `platform`, the selectors, also own ones; `single_task`, `parallel_for` with `range` and
  `nd_range` in 1 to 3 dimensions; `buffer`, `accessor`, `host_accessor`, `local_accessor`; `malloc_shared`,
  `malloc_device` and `malloc_host` with `memcpy`, `memset` and `fill`; `group_barrier`, `atomic_ref` for types of 32
  bits; the functions of numbers; events and `sycl::exception`.
* **Not yet:** reductions and group algorithms, `vec` and `marray`, `half`, sub-groups, images, `stream`, sub-buffers,
  specialization constants, `kernel_bundle`, profiling, asynchronous error handlers (they are accepted, never called).
  Using one of the others is an error when compiling. gpucc is no conformant SYCL implementation.
* A pointer that is a member of a class has to point into the same kind of memory in all objects of that class within one
  kernel. gpucc reports it if not.
* A program uses its queues from one thread at a time. Kernels that start while the program has shared or host memory are
  finished before `submit` returns.
* It needs `--arch=D`, which is the default.
* Tested on Intel HD 4400 and on the processor with all of `tests/sycl`, whose programs AdaptiveCpp compiles as well, and
  on Mesa llvmpipe with half of them: that driver (Mesa with LLVM 20.1.2) crashes in some kernels, also in those of its
  own compiler.

## C++

```bash
gpucc program.cpp -o program
gpucc -c part.cpp -o part.o      # links with objects from g++ and clang++
```

gpucc compiles the part of C++17 that its own source uses, for files named `.cpp`, `.cc`, `.cxx`, `.C` or `.cu`. A
kernel translates the C++ into C, which then takes the usual way through all four code generators.
`GPUCC_TRACE_CXX=1` prints that C.

* **Works:** classes with constructors, destructors, bases, operators and conversions; virtual functions, `dynamic_cast`
  and `typeid`; overloading; references and moves;
  templates with specializations, packs, deduction (of class arguments too: `Box b{1}`) and `if constexpr`; lambdas; `constexpr` functions; `auto`, structured
  bindings, range `for`; `new` and `delete`; namespaces; the usual `__builtin` and `__atomic` functions.
* **Binary interface:** names, calls and classes are those of g++ and clang++ (Itanium ABI), so objects can be mixed. That
  includes empty bases, members in the padding of a base, and `[[no_unique_address]]`. One
  gap: when the *address* of a template function is taken whose parameters depend on `T` through an array or another
  class template, like `f(Box<T>)`, its name differs from g++'s.
* **Library:** gpucc brings the headers that need no library: `<cstdint>`, `<cstring>` and the other C ones,
  `<type_traits>`, `<utility>`, `<new>`, `<typeinfo>`, `<exception>`, `<stdexcept>` (without `std::string`), `<initializer_list>`,
  `<iterator>` and `<algorithm>`, and small ones of its own, which objects of other compilers cannot take: `<string>`,
  `<string_view>`, `<vector>`, `<deque>`, `<queue>`, `<map>`, `<set>`, `<unordered_map>`, `<unordered_set>`, `<memory>`,
  `<functional>`, `<atomic>`, `<mutex>`, `<condition_variable>`, `<thread>`, `<chrono>`, `<fstream>`, `<sstream>` and
  `<filesystem>`. They have what gpucc itself uses and a little more, not all of the standard. There is no `<iostream>`.
* **Exceptions:** `throw`, `try`, `catch`, function `try` blocks and `noexcept`, with the tables that g++ and clang++ use, so
  an exception can cross their code and that of gpucc in both directions. `-fno-exceptions` leaves them out. For C code
  that exceptions have to pass, such as a callback, use `-fexceptions`, as with gcc.
* **Refused with a message:** virtual base classes, pointers to members, inherited
  constructors, explicit instantiations, members of class templates defined outside of the class, pointers as template
  arguments, `auto` parameters outside of lambdas, user-defined literals, template
  lambdas, `[*this]`, `goto` beside objects with destructors, `alloca` in a
  function with `try`, initial values for `new T[n]`, C++ with `-fopenmp`.
* **Accepted, though wrong:** the use of private members, and a function that may throw for a pointer to a `noexcept` one:
  `noexcept` is not part of a function's type here.
* `#x` in a macro shows numbers without their separators: `1000` for `1'000`.

`tests/cxx` has the programs that test this, `tests/errors/cxx` the wrong ones.

## Linking

`gpucc -static main.c -lm -o main` makes a program that needs no library and no other tool: gpucc's own linker reads the
objects and the archives (`crt1.o`, `libc.a`, for C++ `libstdc++.a`) and writes the executable. It takes objects of gcc and
clang too, with everything they need: thread-local variables, functions with several implementations (`ifunc`), exceptions,
constructors with priorities, tables for debuggers.

* It works on any host, for x86-64 Linux. `--sysroot=DIR` names the place of the target's libraries.
* It understands `-l`, `-L`, `-s`, `-pthread`, `-fopenmp`, `-nostdlib`, `-nostartfiles`, `-nodefaultlibs`, `-nostdlib++`, and of `-Wl,`: `-e`, `-z muldefs`,
  `-z norelro`, `-z stack-size=N`, `--whole-archive` and the groups. With any other option, `-static` goes to the system's C compiler as
  before; `-fuse-ld=gpucc` gives an error instead. `GPUCC_CC=cc` or `-fuse-ld=bfd` choose the other linker.
* Not there yet: shared libraries, programs at a random address (`-static-pie`), link-time optimization, `--gc-sections`, and merging of
  equal strings, so files are about 3 % bigger than those of GNU ld.
* Without `-static`, the system's C compiler links, against its shared libraries.
* Programs need functions that other systems keep in libgcc, libstdc++ and libgomp. Where these are missing, or with `-nostdlib++`,
  gpucc's linker compiles its own from `include/support`, which takes less than 0.1 seconds:
  * `arith.c`: division of 128-bit integers, their conversion from and to floating-point numbers, and the difficult cases of
    complex multiplication and division, with the same results as libgcc
  * `cxx.cpp`, `types.c`: `new` and `delete`, `type_info`, `dynamic_cast`, exceptions, the exception classes, and static
    variables in functions
  * `unwind.c`: the way out of functions for an exception. A throw takes about 4 times as long as with libgcc.
  * `openmp.c`: what OpenMP programs call, see [above](#openmp-at-run-time)

  They follow the Itanium C++ ABI, so objects of g++ and clang++ work with them too, as long as these use nothing else of
  libstdc++, such as `std::string` or `<iostream>`. `tests/runtime` compares both.

`scripts/link.sh` compares it with the system's linker, `scripts/fuzz_link.py` gives it damaged files.

`--emit-archive lib.a` puts all objects of a compilation into one archive, with the index that linkers want, so `ar` is not
needed either.

## 64-bit ARM

```sh
gpucc --target=aarch64-linux -c program.c                          # anywhere; on ARM with the headers of the system
aarch64-linux-gnu-gcc program.o -lm -pthread -o program            # or cc on ARM
```

`--target=aarch64-linux` makes object files for Linux on AArch64 (ARMv8.0 and newer), from all of C that gpucc knows, complex
numbers, `__int128`, atomics, thread-local variables and OpenMP (with the `libgomp` of the linking compiler) included. They follow the
ABI, AAPCS64, so they link with objects of gcc and clang. As on every ARM Linux, plain `char` and `wchar_t` are unsigned;
`-fsigned-char` changes the first. The code can go into position-independent programs.

The headers come from `--sysroot=DIR`, else on ARM from the system, and on other computers from a cross compiler in
`/usr/aarch64-linux-gnu`.

`asm` statements, `asm("...")` outside functions and `.s` files work too, see [below](#assembly-language).

Not there yet, and refused with a message: linking, C++, `-fexceptions` and unwind tables, and the C library inside gpucc.
`long double` is calculated as `double`, as everywhere in gpucc, and must not go to functions by another compiler.

`scripts/arm.sh` tests it, on an ARM computer or with QEMU: the C test suites, programs of which gpucc compiles one half and another
compiler the other, and random ones. `scripts/fuzz_calls.py` makes functions with random parameters for that; it also tests
x86-64. SQLite and Lua give the same output as on x86-64.

## Assembly language

gpucc assembles x86-64 itself: `asm` statements, `asm("...")` outside functions, and files with the ending `.s` in the syntax
of GNU `as`. It knows the general instructions, most of SSE, what C libraries use of the rest, and the
usual directives, symbol kinds and relocations. What it does not know goes to GNU `as` if there is one (`GPUCC_AS=none`
forbids it), else there is a message with the line. Not there yet: `.macro`, `.rept`, `.if`, and files that need the
preprocessor (`.S`).

`tests/asm` tests it against GNU `as`.

For [64-bit ARM](#64-bit-arm) the assembler knows all general, floating-point and vector instructions of ARMv8.0, those of later versions up to
8.5 that compilers and libraries use (atomic, cryptographic, half-precision, dot product, pointer authentication), the system
registers (`s3_0_c1_c2_3` for those without a name here), literal pools (`ldr x0, =name`), `.req`, and all relocations for static and dynamic linking. There is no other assembler
behind it: what it does not know is an error. `asm` operands can have the constraints `r w x m Q Ump i n s S g I J K L M N Z Y`, flags
(`=@cceq`) and registers by name; values of more than 8 bytes (`__int128`, `long double`, vectors) cannot be operands.
`tests/aarch64` has one instruction of each of 4000 forms, with the words that LLVM makes of them.

## A C library by gpucc

```sh
make -f portable/Makefile full MUSL_SOURCE=musl-1.2.5        # the unpacked source from https://musl.libc.org
build-portable/full/gpucc -mmusl hello.c -o hello
```

This makes gpucc, then musl with it, and puts the library into a second executable, which gets 3.5 MB bigger. As a directory
instead: `sh scripts/musl.sh build-portable/gpucc musl-1.2.5 DIR` takes about 5 seconds, and `-static --sysroot=DIR` uses it.

No other compiler, assembler, linker or archiver takes part. The library has everything of musl, the
functions of `<complex.h>` included. `long double` is a `double` in it, as in musl for ARM, so here `printf("%Lf")` works with gpucc's
programs. Do not mix it with objects of other compilers that use `long double`. C++ programs
work in the same way, with gpucc's own headers and runtime.

`make -f portable/Makefile libc MUSL_SOURCE=musl-1.2.5` tests it, and `scripts/nothing.sh` makes and runs programs in a
file system with nothing but gpucc and their source.

## Errors and limits

Upstream compiles many wrong programs without a word, and leaves out what does not fit in its tables. Here a
program that gpucc cannot compile correctly should give a message and no object file:

```
wrong.c:4: error: in function 'main': undeclared identifier 'missing'
    return missing;
           ^
```

This covers undeclared names, missing semicolons, members, labels and headers, `#error`, braces, nesting that is
too deep, and every table that is full. Most tables are much larger than in the CUDA build. Still open:

* Not every error is found. gpucc checks the syntax of the whole file, but hardly checks types, so use another compiler
  to check a program.
* These forms are refused: the address of a label (`&&label`), the old `{name: value}`, initial values for an array of
  variable length (`int a[n] = {};`), and copies of such an array for an OpenMP task.
* `--arch=A`, `B` and `C` select upstream's older code generators. They compile only the `asm` statements that gpucc can
  encode itself, and refuse the others. The default, `D`, takes all of them.
* An atomic parameter of a function is an ordinary variable inside it.
* `long double` is calculated as `double`. Do not pass one to functions by another compiler, `printf("%Lf")` included.
* Complex numbers are floating-point numbers, and for C only: `int _Complex` and complex numbers in C++ are refused.
  `long double _Complex` has the precision of `double`, and like `long double` it must not go to functions by another compiler.
* In C, of the `__builtin_` functions that stand for one of the C library, only those for memory and `strlen` are known, so
  not `__builtin_fabs` or `__builtin_sqrt`. A program with one of the others does not link.
* Parameters and compound literals with an alignment above 16 are not aligned. Variables and members are.
* Arrays are limited to 2 GB.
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
* `../src/arch_spirv.cu`, `../src/gpu_spirv.cuh`, `../src/gpu_spirv_builtins.cuh`, `../src/gpu_spirv_sycl.cuh`: from the tokens and declarations of the
  shared front end straight to SPIR-V, in one pass. A kernel of the compiler like the others: one block per file.
* `../src/host_os.hpp`: everything that depends on the operating system. `tools/embed.c` puts files into the executable.
* `include-pcuda/`: what AdaptiveCpp's portable CUDA lacks.

**Lanes run in lockstep order.** Kernels read shared state after a barrier, and lane 0 then changes it.
On a GPU, all lanes have read it by then. So the CPU runtime lets lane 0 run last. If lanes of a warp
meet at different operations, the program stops and names the kernel.

Settings: `GPURT_WORKERS=n` sets the number of threads, `GPURT_TRACE=1` prints the time of each kernel.

## Old NVIDIA cards

`make GPU_ARCH=sm_35` builds gpucc for a Kepler card. It is tested on a GeForce GT 735M with 2 GB. CUDA 11.8 is the last
version that knows these cards; it needs g++ 11 or older and, for the check below, the package `cuda-nvdisasm-11-8`. The
Makefile takes the same way for `sm_5x` and `sm_6x`, which nobody has tested yet.

* **ptxas 11.8 generates wrong code for `sm_35`** unless all optimization is off. In a function that calls itself, one
  thread does an `atomicAdd` for its whole warp and the others do not wait for the result (`tests/kepler.cu` shows it on
  the card). In some loops, threads that diverged meet again at the wrong place. gpucc's source avoids both, and
  `scripts/kepler.py` searches the machine code for them. The build stops if it finds one.
* C++ templates nest up to about 200 levels, because a thread has 511 KB of stack at most: `DEPTH=200 sh scripts/test.sh
  build/gpucc` runs the tests like that. Deeper code gets an error message.
* With less than 4 GB, only one gpucc uses the card at a time. With `make -j` the others wait.
* Kernels that gpucc makes for OpenCL and Vulkan compute the right results on this card. **NVIDIA's OpenGL driver 470 does
  not translate all SPIR-V correctly**: all kernels in `tests/hpc` are right there, but of 40 large random ones 9 were
  wrong, and it takes 16 different buffers in a file at most. Use Vulkan on such a card.

## What limits the GPU backends

* **Recursion.** SPIR-V forbids it, for OpenCL and for Vulkan. A kernel that reaches a recursive function
  has to be rewritten with its own stack first. Upstream reserves 48 KB of stack per thread for its parsers.
* **Warp operations.** Many kernels need shuffles and ballots over exactly 32 lanes. OpenCL drivers may
  offer sub-groups of another size, or none.
* **Pointers inside structures.** Most kernels receive structures full of device pointers. OpenCL needs
  shared virtual memory for that, Vulkan needs buffer device addresses. OpenGL has neither.
* **Doubles.** `k_lex_classify_tokens` parses floating-point literals with them. Some GPUs have none.

## Self-compilation

`make -f portable/Makefile self` builds gpucc with gpucc. All its kernels, that is the preprocessor, the lexer, the C
and C++ front ends, all code generators and the ELF writer, are C++ that gpucc compiles itself. `scripts/self.sh` then
checks that the new compiler makes the same object files and messages as the first one, for all tests and also for its
own kernels.

`make -f portable/Makefile bootstrap` goes further: gpucc compiles all of its source, also the half that reads files and
calls the linker, with its own C++ library. The gpucc that comes out compiles everything once more, and all object files
have to be the same, byte for byte. The program is linked by gpucc too, and has to be the same as well. The libraries under it are the
system's, or with `LIBC=-mmusl` in the environment those inside gpucc: then the finished gpucc has no code of any other
compiler in it, has the same library inside again, and makes that library again from its source with the same bytes. The CI does both.
[docs/self-hosting.md](../docs/self-hosting.md) has the steps to a gpucc that needs no other compiler at all. The
compiler that gpucc builds is about 3.4 times slower than the one by `g++ -O1`, because gpucc hardly optimizes.

`make selfhost` checks the C part: `chevron.c`, `gpucc_client.c` and `gpucc_mpi.c`.
