# Architecture

> Sections 1 to 3 are about the original CUDA version. How the same kernels run on a CPU is in
> [portable/README.md](../portable/README.md#how-it-works).

`gpucc` splits compilation into a **shared GPU-resident frontend** (`src/frontend.cu`) and a **GPU backend** (default: Architecture D in `src/arch_d.cu`).

---

## 1. Host VFS (`src/host_vfs.hpp`)

Before launching kernels, the host discovers all reachable headers via multi-threaded POSIX `open/fstat/read` and SIMD `memchr('#')` BFS, detects `#ifndef` include guards, deduplicates files, and uploads the entire source closure into a single GPU-resident Virtual File System (VFS) slab in one bulk `cudaMemcpy`.

For large multi-file builds (`--batch-size N`), the VFS stays resident in VRAM across waves.

---

## 2. Shared GPU Frontend (`src/frontend.cu`)

### GPU Preprocessor (`src/gpu_preprocess.cuh`)
- **Pass 0 / 0.5 (once per VFS)**: Indexes `#` directives across all VFS files using the 9-state lexical DFA, builds a shared immutable macro pool (`VfsMacroDef`), snapshots CLI `-D` / `-include` state, and folds template-constant `#if`/`#ifdef` guards (such as Linux `IS_ENABLED(CONFIG_*)`).
- **Automatic Multi-PCH (`K` up to 20)**: Identifies shared header closures across translation units (including Linux TUs with `#define pr_fmt`), preprocesses and declaration-parses them once, and clones their state into matching TUs.
- **Pass 1 & Pass 2**: Work-stealing directive skeleton with per-TU Bloom filters and 1-bit include-guard skips, followed by a 2-phase expander backed by a lock-free 2-way header expansion cache in VRAM.

### 9-State DFA Monoid Lexer (`src/gpu_lexer.cuh`)
- Encodes C99 lexical states (normal, `//` comment, `/*` comment, string/char literals, escapes) as a 9-element finite transformation function packed into a `uint64_t` monoid element.
- A parallel prefix scan resolves every chunk's entry lexical state without sequential scanning.
- Shared-memory-staged tokenization emits coalesced Structure-of-Arrays (`TokenStreamSoA`) tokens and classifies keywords via a `constexpr` FNV-1a hash switch.

### Structural Brace Indexer (`src/gpu_struct_index.cuh`)
- Computes brace nesting depth with a vectorized 2-pass `uint4` scan and stably sorts `(tu_id, depth)` pairs via `cub::DeviceRadixSort` to build an $O(1)$ `{` ↔ `}` match table (`d_match[]`).
- Allows the declaration pass to skip function bodies in $O(1)$ time and dispatch function bodies independently across GPU workers.

---

## 3. Backend Architectures (`--arch=A|B|C|D`)

During development we implemented four GPU backend architectures to study parallelism trade-offs:

| Arch | Parallelism Model | Notes |
|---|---|---|
| **A** (`--arch=A`) | 1 TU per CUDA thread | Severe intra-warp SIMT divergence on heterogeneous files. |
| **B** (`--arch=B`) | 1 TU per SM block | Eliminates inter-TU warp divergence, but underutilizes SMs on few-file builds (e.g., SQLite). |
| **C** (`--arch=C`) | Function-parallel work-stealing | Direct codegen sorted by function size; fast on mid-scale C99 builds. |
| **D** (default) | **5-stage decoupled GPU IR pipeline** | **Default.** Supports full Linux kernel ABI, inline asm, peepholes, regalloc, cross-TU ICF, and parallel GPU ELF64 emission. |

### Architecture D Pipeline (`src/arch_d.cu`)
1. **D0 — Declaration Pass & Dead-Function BFS (`src/gpu_decl_pass.cuh`)**: Builds types, struct/bitfield layouts, global initializers, custom ELF sections, and weak/alias bindings, then runs GPU-parallel BFS to prune unreachable `static inline` functions before codegen.
2. **D1 — Parse to IR (`src/gpu_func_codegen.cuh`)**: Zero-divergence work-stealing parser emitting a compact 16-byte `IrOp` arena (`128-bit` stores). Giant functions split `switch` arms across parallel GPU workers.
3. **D2 — IR Peepholes & Register Allocation (`src/gpu_ir.cuh`)**: Push/pop elimination, immediate-RHS folding, compare-branch fusion, and loop-weighted callee-saved register allocation (`RBX`, `R12–R15`).
4. **D3 — Lowering (`src/gpu_x86_enc.cuh`, `src/gpu_a64_enc.cuh`)**: Encodes x86-64 + SSE2 (or `-mno-sse` / `-mcmodel=kernel`) or AArch64 machine code directly on GPU.

   The intermediate code names x86 registers for both processors. For AArch64, `A64Asm` maps them to ARM's so that arguments are where its
   ABI wants them, and writes one to a few instructions for each operation. D1 makes other intermediate code for it only where the calling
   conventions differ: calls, parameters, results and `va_list`. Conditions after a comparison of floating-point numbers
   carry a mark (`CC_FLOAT`), because ARM has other flags then.
5. **D4 — Parallel GPU ELF64 Emission (`src/gpu_elf.cuh`)**: Builds relocatable ELF64 `.o` buffers in parallel on GPU, transfers them via double-buffered pinned D2H, and writes to disk asynchronously (or directly to a GNU `ar` archive via `--emit-archive`).

---

## 4. C++ (`src/arch_cxx.cu`)

C++ files take one more step between the preprocessor and the lexer: a kernel, one block per file, reads the preprocessed
C++ and writes GNU C with the same meaning. All code generators then work unchanged, and line markers keep messages at the
right place.

* **One structure, `cxx::Compiler`,** holds everything: tokens, scopes, types, classes, templates, a typed syntax tree and
  the output. It lives in one piece of memory per file; when that is too small, the file runs again with four times as much.
* **Templates** are kept as positions in the tokens and read again for each set of arguments, with the names bound to them.
  A body is read when something uses the function.
* **Constants** (`constexpr`, array lengths, template arguments) are computed by an interpreter for the syntax tree, with a
  limit on its steps.
* **Output:** classes become structures with explicit padding, member functions get `this` as a parameter, references
  become pointers, destructors are called on every way out of a block. Functions that other files may use get their Itanium
  ABI names. Inline and template functions are `static inline`, plus a weak function with the ABI name where the address is
  taken.

**Building gpucc with itself.** `GPUCC_PART` divides each `.cu` file: with 1, only the kernels remain, for gpucc; with 2, only
the host code, for the system's compiler. `chevron --host` turns kernel definitions into declarations for the second part.
`scripts/bootstrap.sh` needs no division: gpucc compiles every file whole, three stages are compared.

**Linking.** `host_link.hpp` reads objects and archives, settles which definition of each name counts (archive members come in when
a name is still missing), lays out three segments, and applies the relocations. Accesses through tables become direct ones, since
nothing moves in a static program. When names are missing that libgcc, libstdc++ or libgomp would have, `support_for` says which files of
`include/support` have them, and `main.cu` compiles those.

## 5. Source Layout

```text
src/
├── main.cu                 # CLI, auto-linker, resident --daemon driver, wave scheduler
├── host_link.hpp           # Linker for static x86-64 ELF programs
├── gpucc_client.c          # Zero-CUDA pure-C thin client for daemon mode
├── common.cuh              # Shared SoA token structs, GpuVfs, TuDesc, DFA monoid
├── compiler_api.hpp        # Frontend/backend interface & ABI flags
├── frontend.cu             # Shared GPU frontend orchestration
├── host_vfs.hpp            # Multi-threaded deduplicated host VFS & Multi-PCH planner
├── gpu_preprocess.cuh      # GPU C99 preprocessor + Multi-PCH
├── gpu_lexer.cuh           # 9-state DFA monoid prefix-scan lexer
├── gpu_struct_index.cuh    # Vectorized brace-depth scan & O(1) match table
├── gpu_types.cuh           # C99 type pool, struct layout, SysV ABI classifier
├── gpu_decl_pass.cuh       # Declaration pass, initializers & dead-function BFS
├── gpu_func_codegen.cuh    # C99/GNU-C parser, inline asm & IR builder
├── gpu_parse_lean.cuh      # Opt-in lean bulk parser variant
├── gpu_syntax.cuh          # Syntax check of whole files, with messages
├── gpu_ir.cuh              # 16-byte IrOp IR, peephole optimizer & regalloc
├── gpu_x86_enc.cuh         # x86-64 / SSE2 / kernel-model machine-code encoder
├── gpu_a64_enc.cuh         # The same interface for AArch64
├── gpu_elf.cuh             # Parallel GPU ELF64 .o emitter
├── arch_cxx.cu             # C++ to C, with gpu_cxx.cuh and gpu_cxx_{decl,expr,stmt,eval,emit,virtual,throw,kernel}.cuh; host_cxx.hpp starts it
├── arch_spirv.cu           # OpenCL C to SPIR-V, with gpu_spirv.cuh, gpu_spirv_builtins.cuh and gpu_spirv_sycl.cuh
├── gpu_stack.cuh           # Stack for kernels that recurse, on small NVIDIA cards
├── arch_d.cu               # Default Architecture D backend
├── arch_abc.cu             # Experimental Architectures A, B, and C backends
├── host_mini_x86_asm.hpp   # In-process AT&T x86-64 assembler for inline-asm slices
├── host_a64_asm.hpp        # Assembler for AArch64, with the names of its system registers in host_a64_names.hpp
├── host_asm_file.hpp       # Whole files for both: directives, sections, symbols
├── host_archive.hpp        # Index and long names of archives (.a)
├── host_wanted.hpp         # Files that #include MACRO asks for, found only while the kernels run
├── host_asm_emit.hpp       # Mini-GAS formatter & fallback driver; for AArch64 functions with asm statements as one text
├── host_eh.hpp             # Tables for exceptions (.eh_frame, .gcc_except_table)
├── host_diag.hpp           # Error messages with the line of the source
├── host_omp.hpp            # OpenMP: rewrites C with #pragma omp into calls of libgomp's functions
├── host_os.hpp             # Files, processes and pipes on Linux, Windows, macOS and FreeBSD
└── host_elf_merge.hpp      # In-memory ELF64 relocatable object merger
```
