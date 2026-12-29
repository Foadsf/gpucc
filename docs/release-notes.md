The first release of gpucc that needs no CUDA and no particular hardware. gpucc is a C compiler written as GPU kernels;
here the same kernels run on any CPU, and four of the lexer kernels also on OpenCL devices.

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
* **C11 atomics are not atomic between threads yet**: `stdatomic.h` compiles to ordinary reads and writes, without a
  warning. Do not use it for data that threads share. OpenMP pragmas are ignored.
* Vulkan, OpenGL and SYCL are not used by these executables. The CUDA build needs `nvcc` and is not included.

Compared with upstream, this version also reports errors instead of leaving code out silently, has much larger tables,
and fixes a number of wrong results in constants, bit-fields, `&&`/`||`, floating-point literals and structs.

More in [portable/README.md](https://github.com/Foadsf/gpucc/blob/portable/portable/README.md).
