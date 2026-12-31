# SYCL in gpucc: how it works

One C++ file holds the host program and the kernels. gpucc makes one ordinary x86-64 object from it, with the kernels
inside as SPIR-V. The runtime is a header, `<sycl/sycl.hpp>`: a program needs no SYCL library, and it starts on a machine
without OpenCL, where the kernels run on the CPU.

```bash
gpucc program.cpp -o program      # no option is needed; -fsycl is accepted
GPUCC_SYCL=host ./program         # host, gpu, cpu, or part of a device's name; without it the first GPU, else the host
```

## From C++ to SPIR-V

```
 program.cpp -> C++ front end -+-> C text of the host part -----------------> x86-64 (--arch=D) ----> object
                               |                              ^
                               +-> C text of each kernel -> SPIR-V writer (as an array in the host text)
```

1. **One reading of the file.** The front end parses the file once. It writes the host part, then forgets what it has
   written and writes each kernel with only what that kernel uses. Closures and class layouts are therefore the same on
   both sides, and `_Static_assert` checks their sizes.
2. **What a kernel is.** A function with `__attribute__((gpucc_kernel))`; only the header has them. In host code the
   address of such a function is that of its description: the name, the SPIR-V, and where its accessors are.
3. **One module per kernel.** A kernel that needs `double` must not stop the others on a device without it. The driver
   also translates only the kernels that a program starts.
4. **Arguments.** The kernel's function object is one argument, by value. A pointer from `malloc_shared` or
   `malloc_device` is a plain value in it. OpenCL knows buffers and local memory only as arguments of their own, so a
   member marked `__attribute__((gpucc_argument(1)))` (global) or `(2)` (local) becomes a further argument, which the
   kernel puts into its copy of the object first.
5. **Which memory a pointer means.** C++ does not say it, and SPIR-V must know. The generic address space would be the
   simple answer, but it is optional in OpenCL 3.0, and the Intel HD 4400 driver used for the tests does not have it. So
   the SPIR-V writer finds out:
   * a variable takes the address space of its first value, a parameter that of the argument. A function is compiled once
     for each combination, as for the buffers of Vulkan;
   * members and results of functions are taken as global, and corrected when something else is stored or returned. The
     module is then written again, until nothing changes;
   * if one place would need two address spaces, that is an error with the line of the kernel, not a guess.
6. **What differs on the device.** `__builtin_gpucc_device()` is 1 in a kernel and 0 on the host. An `if` with it is
   decided when the text is written, so that neither side contains the other's calls.

Refused in kernels, with a message: exceptions, `new` and `delete`, virtual calls, `dynamic_cast` and `typeid`, recursion,
variables of the program that are not constant, bit-fields, calls of functions without a body.

## Memory

| SYCL | OpenCL |
|---|---|
| `buffer`, `accessor` | `cl_mem`, copied when the other side needs it |
| `malloc_device`, `malloc_shared`, `malloc_host` | coarse-grained shared memory (`clSVMAlloc`) |

Coarse-grained shared memory belongs either to the host or to the device. The runtime gives it to the device before a
kernel and takes it back after; while a program has such memory, `submit` therefore waits for the kernel. Programs with
buffers only run on while their kernels work. On the host device all of this is ordinary memory.

## The interface

The names and meanings are those of SYCL 2020. The first stage is there; what is under "later" does not exist in the
header, so its use is an error when compiling.

| | First stage (done) | Later |
|---|---|---|
| Devices | `queue`, `device`, `platform`, `context`, selectors, also own ones, `aspect::fp64`, basic `info::device` | sub-devices |
| Kernels | `single_task`, `parallel_for` with `range` and `nd_range`, 1 to 3 dimensions, `event::wait` | `kernel_bundle`, specialization constants, reductions |
| In a kernel | `id`, `item`, `nd_item`, `group`, `group_barrier` for a group, `atomic_ref` for types of 32 bits | group algorithms, sub-groups, `stream` |
| Memory | `buffer`, `accessor`, `host_accessor`, `local_accessor`; USM with `memcpy`, `memset`, `fill` | images, sub-buffers |
| Numbers | the usual functions of `sycl::` for `float`, `double` and integers | `vec`, `marray`, `half` |
| Errors | `sycl::exception`, `errc` | asynchronous handlers |

`SYCL_LANGUAGE_VERSION` is defined, because programs ask for it; gpucc is no conformant implementation.

## The host device

A `range` kernel is a loop. The items of an `nd_range` group that meet at barriers each need a stack of their own: they
are switched by hand, as in gpucc's own CPU runtime. For now one thread does all the work. The switch is a piece of
assembler in the header, which only the code generator D knows (the default).

## Checks

The programs in `tests/sycl` test themselves. `scripts/test.sh` runs them on the host device, `scripts/hpc.sh` on OpenCL
where a driver takes SPIR-V, with `spirv-val` for every module. AdaptiveCpp compiles the same programs, so that they are
SYCL and not a dialect of gpucc. `tests/errors/sycl` has what kernels must refuse.

`GPUCC_TRACE_CXX=1` prints the C of the host part and of each kernel, `GPUCC_SAVE_SPIRV=folder` writes the modules into a
folder. `GPUCC_OPENCL=library` makes a program load another OpenCL library.
