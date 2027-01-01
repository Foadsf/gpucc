gpucc is a C compiler written as GPU kernels. Here the same kernels run on any CPU, and four of the lexer kernels also on
OpenCL devices. This release compiles parallel C programs, and **fixes wrong code that 0.1.0 generated: please update.**

**New since 0.2.0**

* **SYCL, first stage:** a C++ file with `<sycl/sycl.hpp>` becomes one program with its kernels as SPIR-V inside. It uses
  the OpenCL of the computer, or runs the kernels on the processor. No SYCL library is needed.
* C++, first stage: the part of C++17 that gpucc's own kernels use. Objects link with those of g++ and clang++. No
  `<iostream>` yet; the containers, strings, streams and `<filesystem>` are small ones of gpucc's own.
* C++: virtual functions, `dynamic_cast` and `typeid`, with the tables and thunks of the Itanium ABI. Classes can be
  shared with g++ and clang++ in both directions. Virtual base classes are refused.
* C++: exceptions, which can cross code of g++, clang++ and gpucc in both directions, `std::nothrow`, `<stdexcept>` and
  `std::exception_ptr`. `-fexceptions` makes C functions that exceptions can pass.
* C++: the arguments of a class template can follow from the values, as in `Box b{1}`, with deduction guides.
* Fixed: C++ files that copy two classes with arrays were refused, and so were C library functions with another name in
  the library, such as `sscanf`, when linking.
* Fixed: a `switch` on a constant lost what follows a case that ends with `if (x) break;`, and refused labels and
  declarations in its body. `case -1` in a `switch` on an `unsigned` never matched.
* Fixed: an assignment in the branch of a constant condition that is not taken, as in `1 ? a : (b = 5)`, counted for the
  value of `b`.
* Fixed: functions with more than 128 addresses of variables could stop the compiler with an internal error.
* Fixed: static initial values such as `&a[3] - a` or `(size_t)&((struct s *)0)->m / 4` were wrong.
* Fixed: assigning a class whose base has tail padding could run a destructor once too often.
* Fixed in OpenCL kernels: `if (p)` and `p == 0` were wrong for the first variable in private or local memory, on drivers
  whose null pointer there is not 0 (Intel's).
* Fixed: the SPIR-V of a kernel had other numbers when another C++ compiler had built gpucc.
* Fixed on macOS: memory that kernels share could be misaligned by 8 bytes, depending on the build.
* Fixed in kernels for Vulkan and OpenGL: `%` with negative numbers, and functions that get two pointers to the same
  array, such as `swap(t, t + 1)`, depended on the driver and were wrong on NVIDIA's.
* C++: `std::initializer_list`, and static arrays of objects with destructors.
* **A linker of its own:** `gpucc -static` makes static programs for x86-64 Linux without any other tool, also from objects
  of gcc and clang.
* gpucc compiles, assembles and links itself, and the gpucc that comes out does it again with the same bytes:
  `make -f portable/Makefile bootstrap`.
* **A C library made by gpucc alone:** `scripts/musl.sh` compiles, assembles and archives musl 1.2.5.
  `--sysroot=DIR` then finds its headers and libraries.
* **A C++ runtime of its own:** `new`, `dynamic_cast`, `type_info` and exceptions work without libstdc++ and libgcc. With it
  and musl, `scripts/bootstrap.sh` makes a gpucc that has no code of any other compiler in it.
* **The C library is inside the executable:** `gpucc hello.c -o hello` makes a program on every system, Windows and macOS
  included, with nothing else installed. The program is a static one for x86-64 Linux. Where the system has a C library of its own for
  that, `-mmusl` asks for the one inside.
* **An OpenMP runtime of its own:** `gpucc -mmusl -fopenmp program.c` needs no `libgomp`, on any system.
* **Code for 64-bit ARM:** `gpucc --target=aarch64-linux -c program.c` makes object files that link with those of gcc and clang.
  For C only, and another compiler has to link them.
* **An assembler for 64-bit ARM:** `asm` statements, `asm("...")` outside functions, and `.s` files. The result for 4000 forms of instructions
  is that of LLVM.
* Fixed: with `-funsigned-char`, constants such as `'\377'` and `CHAR_MIN` were those of a signed `char`.
* Fixed: `__alignof__` of a variable ignored the alignment that it was declared with, and `private`, `firstprivate` and `reduction`
  copies of such a variable were not aligned. `_Alignas(type)` was wrong, and so was `aligned(...)` with local variables in it.
* **Complex numbers** in C: all operators, `__real__` and `__imag__`, constants such as `2.0i`, `__builtin_complex`, static
  initial values, arguments and results as gcc passes them, `<complex.h>`, and `<tgmath.h>`. Before, `double _Complex` was
  silently a `double`.
* **All of `__int128`:** arithmetic, comparisons, conversions, constants, `switch`, and `__builtin_add_overflow` and the like.
  Before, only the low 64 bits counted in most operators, and `-x` or `~x` crashed.
* **An assembler for files:** gpucc takes `.s` files, and assembles `asm("...")` outside functions itself. `asm` operands can be in SSE registers.
* Fixed: for x86-64, gpucc made wrong code without a message if an `asm` operand in a register had more than 8 bytes, or if a register variable
  had an unknown name, or a global one a register that gpucc uses itself. These are errors now.
* Fixed: after a jump out of `asm goto`, its outputs were lost, and registers that the function has to keep for its caller were not restored.
* Fixed: clobbered registers such as `sil` and `dil` were ignored. All names of registers are known now, and others are refused. Register
  variables can be in vector registers.
* `--emit-archive` writes archives that `ar` and all linkers can read. Before, GNU `ar` called some of them malformed.
* `L"..."`, `u"..."`, `U"..."`, `u8"..."` and the characters of these kinds, with `\u` and `\U`, also in C++ and `#if`. Before,
  many of them were wrong.
* `#include MACRO` finds every file, however its name is made.
* C++: `==` for `std::map`, `std::set` and the unordered ones.
* C++: `<atomic>`, `<mutex>`, `<condition_variable>`, `<thread>` and `<chrono>`.
* The CUDA build runs on cards from 2013 on (`make GPU_ARCH=sm_35`, tested on a GeForce GT 735M), and compiles structures
  with up to 1,024 members. It still has to be built with `nvcc`.

**Wrong code of 0.2.0 fixed**

* `unsigned x = 0; x--;` and then `x` as a 64-bit number was 0xffffffffffffffff instead of 0xffffffff.
* `__builtin_add_overflow`, `sub` and `mul` were wrong if the three types were not the same, and `mul` called every
  `unsigned long` product above 2^63 an overflow.
* `va_arg` of a structure of up to 16 bytes read the wrong place.
* A structure whose second half is only padding was passed in two registers instead of one, and arguments with an alignment
  of 16 were not aligned on the stack.
* `__uint128_t` was signed, and `unsigned long` became negative as an `__int128`.
* Many files at once with the same headers: variables with registers (`register long r asm("r10")`), section names and aliases
  from a shared header could be those of other text, and the compiler could crash.
* `'\377'` was 255 instead of -1, and `0.0 / 0.0` was a negative NaN.
* A label in code that is not reached could be lost.
* Thread-local variables of other files, in a file with `asm("...")` outside functions, could not be linked.
* Static initial values with `c ? a : b`: a chosen address or string became a null pointer, without a message.
* Static initial values such as `&((struct s *)&x)->y` became a wrong address, and `int a = b;` outside functions, with a
  variable `b`, was accepted. The first now works, the second is an error.
* A chain of 32 or more `static inline` functions that call each other stopped the compiler forever.
* Attributes (`packed`, `aligned`, `cleanup`, `constructor` and all others) had no effect after a header of glibc.
* `constructor` and `destructor` functions never ran. `cleanup` functions did not run after `goto` or after an assignment
  of a constant to their variable.
* Variables with an alignment above 16 were not aligned.
* Deeply nested parentheses took exponential time. Sizes of incomplete structures were 0 instead of an error.

**New in 0.2.0**

* OpenMP 4.5, with the exceptions below: `-fopenmp` (linking needed GCC's `libgomp`). `target` regions run on the CPU.
* C11 atomics and the `__atomic` and `__sync` functions are really atomic. In 0.1.0 they were ordinary reads and writes.
* `_Thread_local` and `__thread` variables exist once per thread. In 0.1.0 all threads shared one.
* Programs that use MPI, OpenCL, Vulkan or OpenGL compile and are tested with the released executable.
* Kernels in OpenCL C become SPIR-V, for OpenCL, Vulkan and OpenGL: `gpucc --target=spirv-vulkan kernels.cl`. No other
  tool is needed.

**Wrong code fixed**

* A variable that changed through its address was still taken for its old constant: `unsigned n = 0; if (f(&n) || !n)` was always
  true.
* In a file with more than 32 functions, `asm` statements could disappear.
* `--arch=A`, `B` and `C` left out `asm` statements and accepted wrong programs without a word. Now they report them.
* A damaged source file could crash the compiler.
* Syntax errors are reported everywhere. `int x = 1 2;` was accepted, and so was most other nonsense outside functions.
* `__extension__ n++;` declared a new variable `n`.
* Arrays of variable length: `int m[n][n];`, such parameters, pointers to such arrays and `sizeof` got wrong code, and an
  array declared in a loop took new memory in every pass until the stack was full.
* Initial values: without the inner braces (`int m[2][2] = {1, 2, 3, 4};`) they were all zero outside functions, and what
  a list sets twice was mixed up. All forms of C99 work now.
* `sizeof a[0]` outside functions was the size of `a`.
* A very large function with an array of variable length near its end lost its largest part.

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
./gpucc-linux-x86_64 -c hello.c        # writes hello.o
```

* **The output is always for x86-64 Linux.** On every other system gpucc is a cross-compiler: `-c` works by itself,
  linking needs a C compiler for x86-64 Linux.
* The macOS files have only an ad-hoc signature and the Windows files none, so both systems may ask before they start
  them. `SHA256SUMS` has the checksums.
* Every file was tested by running it, **except for the Apple Silicon code**: it was built and checked on Linux, but has
  never run on a Mac. Reports are welcome.
* gpucc does not optimize much, hardly checks types, and calculates `long double` as `double`. `-E`, `-S` and `-M` are
  not supported.
* OpenMP: no user-defined reductions, no `task_reduction`, no `ordered` with `depend`. gpucc says so when it meets them.
* SYCL: no reductions, group algorithms, `vec` or sub-groups yet. The CUDA build needs `nvcc` and is not included.

More in [portable/README.md](https://github.com/Foadsf/gpucc/blob/portable/portable/README.md).
