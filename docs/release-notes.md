gpucc is a C and C++ compiler written as GPU kernels. Here the same kernels run on any CPU, and four of the lexer kernels also
on OpenCL devices.

**With this release, one file is enough to make programs:** `gpucc -mmusl hello.c -o hello` needs no other compiler, assembler,
linker or C library, on any system. It also **fixes wrong code that 0.2.0 generated: please update.**

**New since 0.2.0**

* **A linker of its own:** `gpucc -static` makes static programs for x86-64 Linux, also from objects of gcc and clang.
* **The C library is inside the executable:** musl 1.2.5, compiled by gpucc. Systems without a C library for x86-64 Linux, such as
  Windows and macOS, use it by themselves. Elsewhere `-mmusl` asks for it; without that, gpucc uses the system's library, and the system's C
  compiler links. `gpucc --licenses` shows the notice of musl, which programs with musl in them have to pass on.
* **C++:** the part of C++17 that gpucc's own source uses, with templates, lambdas, virtual functions, `dynamic_cast`,
  exceptions, threads and containers. Objects link with those of g++ and clang++, and exceptions can cross them in both
  directions. There is no `<iostream>` yet.
* **Kernels in OpenCL C become SPIR-V** for OpenCL, Vulkan and OpenGL: `gpucc kernel.cl -o kernel.spv`, with
  `--target=spirv-vulkan` or `--target=spirv-opengl` for the other two. No other tool is needed.
* **SYCL, first stage:** a C++ file with `<sycl/sycl.hpp>` becomes one program with its kernels as SPIR-V inside. It uses
  the OpenCL of the computer, or runs the kernels on the processor. No SYCL library is needed.
* **Runtimes of its own** for C++ and OpenMP: `gpucc -mmusl -fopenmp program.c` needs no `libgomp`, and C++ programs need no
  `libstdc++` or `libgcc`.
* **Code for 64-bit ARM:** `gpucc --target=aarch64-linux -c program.c` makes object files that link with those of gcc and clang.
  For C and assembly language only, and another compiler has to link them.
* **Assemblers of its own** for x86-64 and 64-bit ARM: `asm` statements, `asm("...")` outside functions, and `.s` files.
  For ARM, 4,000 forms of instructions are tested against LLVM.
* **Complex numbers** in C, with `<complex.h>` and `<tgmath.h>`, and **all of `__int128`**.
* `L"..."`, `u"..."`, `U"..."`, `u8"..."` and the characters of these kinds, with `\u` and `\U`.
* **gpucc compiles, assembles and links itself** on x86-64 Linux, and the gpucc that comes out does it again with the same bytes
  ([how](https://github.com/Foadsf/gpucc/blob/master/docs/self-hosting.md)). The files below are still built with zig.
* `--emit-archive` writes archives that `ar` and all linkers can read. Before, GNU `ar` called some of them malformed.
* When built from source, the CUDA version runs on cards from 2013 on (`make GPU_ARCH=sm_35`, tested on a GeForce GT 735M).

**Wrong code of 0.2.0 fixed**

Numbers and constants:

* `unsigned x = 0; x--;` and then `x` as a 64-bit number was 0xffffffffffffffff instead of 0xffffffff.
* `double _Complex` was silently a `double`. Most operators of `__int128` used only the low 64 bits, `__uint128_t` was signed, and
  `unsigned long` became negative as an `__int128`.
* `__builtin_add_overflow`, `sub` and `mul` were wrong if the three types were not the same, and `mul` called every
  `unsigned long` product above 2^63 an overflow.
* `'\377'` was 255 instead of -1, and `0.0 / 0.0` was a negative NaN. Many wide strings and characters were wrong.
* Static initial values: `c ? a : b` with addresses or strings became a null pointer, `&((struct s *)&x)->y` a wrong address, and
  `&a[3] - a` a wrong number. `int a = b;` outside functions, with a variable `b`, was accepted.

* `sizeof a[0]` outside functions was the size of `a`.

Arrays and initial values:

* Arrays of variable length: programs with `int m[n][n];` or such parameters crashed, and an array declared in a loop took new
  memory in every pass until the stack was full.
* Without the inner braces, as in `int m[2][2] = {1, 2, 3, 4};`, initial values outside functions were zero.

Statements:

* A `switch` on a constant lost what follows a case that ends with `if (x) break;`. `case -1` in a `switch` on an `unsigned`
  never matched.
* In such a `switch`, declarations before the first `case`, and a `goto` into a `case` that is not taken, were refused.

Functions and variables:

* `va_arg` of a structure of up to 16 bytes read the wrong place. A structure whose second half is only padding was passed
  in two registers instead of one, and arguments with an alignment of 16 were not aligned on the stack.
* Attributes (`packed`, `aligned`, `cleanup`, `constructor` and all others) had no effect after a header of glibc.
* `constructor` and `destructor` functions never ran. `cleanup` functions did not run after `goto` or after an assignment
  of a constant to their variable.
* Variables with an alignment above 16 were not aligned, `__alignof__` of a variable ignored its own alignment, and
  `_Alignas(type)` was refused inside functions.
* Thread-local variables of other files, in a file with `asm("...")` outside functions, could not be linked.

Inline assembly:

* After a jump out of `asm goto`, its outputs were lost, and registers that the function has to keep for its caller were not
  restored.
* Unknown names of registers, and operands of more than 8 bytes in a general register, were accepted without a message. They are
  errors now.

The compiler itself:

* Syntax errors are reported everywhere. `int x = 1 2;` was accepted, and so was most other nonsense outside functions.
* `__extension__ n++;` declared a new variable `n`.
* With many files at once that share headers, registers of variables (`register long r asm("r10")`), section names and aliases
  could be those of other text, and the compiler could crash.
* A chain of 32 or more `static inline` functions that call each other stopped it forever, deeply nested parentheses took
  exponential time, and functions with more than 128 addresses of variables could end in an internal error.

**Download one file, make it executable, run it.** Everything it needs is inside.

| System | File |
|---|---|
| Linux, any distribution | `gpucc-linux-x86_64`, `-aarch64`, `-riscv64`, `-ppc64le` |
| Linux with OpenCL support (glibc 2.28 or newer) | `gpucc-linux-x86_64-opencl`, `-aarch64-opencl` |
| Windows | `gpucc-windows-x86_64.exe`, `gpucc-windows-aarch64.exe` |
| macOS 11 or newer | `gpucc-macos-universal`, or for one processor `gpucc-macos-aarch64`, `gpucc-macos-x86_64` |
| FreeBSD 14 | `gpucc-freebsd-x86_64` |

```sh
chmod +x gpucc-linux-x86_64
./gpucc-linux-x86_64 -mmusl hello.c -o hello        # a program for x86-64 Linux
```

* **The output is for Linux, whatever system gpucc runs on:** programs and objects for x86-64, objects for 64-bit ARM, and SPIR-V
  for OpenCL, Vulkan and OpenGL. It does not make programs for Windows, macOS or FreeBSD yet.
* The macOS files have only an ad-hoc signature and the Windows files none, so both systems may ask before they start
  them. `SHA256SUMS` has the checksums.
* Every file was tested by running it, **except for the Apple Silicon code**: it was built and checked on Linux, but has
  never run on a Mac. The files for RISC-V and POWER ran in an emulator, the one for Intel Macs in Darling. Reports are welcome.
* gpucc does not optimize much, hardly checks types, and calculates `long double` as `double`. `-E`, `-S` and `-M` are
  not supported.
* C++: no virtual base classes, pointers to members or `<iostream>`. SYCL: no reductions, group algorithms, `vec` or sub-groups.
  OpenMP: no user-defined reductions. Using one of these is an error. `target` regions run on the CPU.
* The CUDA build needs `nvcc` and is not included.

More in [portable/README.md](https://github.com/Foadsf/gpucc/blob/master/portable/README.md). What came before is in the
[notes of 0.2.0](https://github.com/Foadsf/gpucc/releases/tag/v0.2.0).
