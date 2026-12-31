CC := gcc
NVCC := nvcc
GPU_ARCH ?= $(shell nvidia-smi --query-gpu=compute_cap --format=csv,noheader 2>/dev/null | head -n1 | tr -d '.' | sed 's/^/sm_/' | grep -E '^sm_[0-9]+$$' || echo sm_75)

# Cards before Volta (sm_70). The kernels are built from functions that are compiled one by one (-rdc), because ptxas needs
# more than 5 GB of memory for whole kernels. CUDA 11.8 is the last that knows sm_35, and it needs g++ 11 or older.
OLD_CARD := $(filter sm_3% sm_5% sm_6%,$(GPU_ARCH))
ifneq ($(OLD_CARD),)
NVCC := $(firstword $(wildcard /usr/local/cuda-11.8/bin/nvcc) nvcc)
HOST_CXX ?= $(shell command -v g++-11)
NVCC += $(addprefix -ccbin ,$(HOST_CXX)) -rdc=true -Wno-deprecated-declarations
FRONTEND_OPT := -O1 --ptxas-options=-O1
ARCH_D_OPT   := -O1 -Xcompiler -mavx2 --ptxas-options=-O1
MAIN_OPT     := -O1 -Xcompiler -mavx2
NVCC_FLAGS   := -O1 --ptxas-options=-O1 -arch=$(GPU_ARCH) -std=c++17
else
FRONTEND_OPT := -O3 --ptxas-options=-O3
ARCH_D_OPT   := -O3 -Xcompiler -O3,-mavx2 --ptxas-options=-O2
MAIN_OPT     := -O3 -Xcompiler -O3,-mavx2 --ptxas-options=-O1
NVCC_FLAGS   := -O2 --ptxas-options=-O1 -arch=$(GPU_ARCH) -std=c++17
endif

OBJS := build/frontend.o build/arch_abc.o build/arch_d.o build/arch_spirv.o build/arch_cxx.o build/main.o

all: build/gpucc build/gpucc-client

build:
	mkdir -p build

build/gpucc-client: src/gpucc_client.c | build
	$(CC) -O2 -Wall -Wextra $< -o $@

build/frontend.o: src/frontend.cu src/common.cuh src/compiler_api.hpp src/gpu_preprocess.cuh src/gpu_lexer.cuh src/gpu_struct_index.cuh | build
	$(NVCC) $(FRONTEND_OPT) -arch=$(GPU_ARCH) -std=c++17 -c $< -o $@

build/arch_abc.o: src/arch_abc.cu src/common.cuh src/compiler_api.hpp src/gpu_x86_enc.cuh src/gpu_types.cuh src/gpu_decl_pass.cuh src/gpu_func_codegen.cuh src/gpu_elf.cuh | build
	$(NVCC) $(NVCC_FLAGS) -c $< -o $@

build/arch_d.o: src/arch_d.cu src/common.cuh src/compiler_api.hpp src/gpu_x86_enc.cuh src/gpu_types.cuh src/gpu_decl_pass.cuh src/gpu_func_codegen.cuh src/gpu_ir.cuh src/gpu_parse_lean.cuh src/gpu_elf.cuh src/host_asm_emit.hpp src/host_mini_x86_asm.hpp src/host_elf_merge.hpp | build
	$(NVCC) $(ARCH_D_OPT) -arch=$(GPU_ARCH) -std=c++17 -c $< -o $@

build/arch_spirv.o: src/arch_spirv.cu src/common.cuh src/compiler_api.hpp src/gpu_x86_enc.cuh src/gpu_types.cuh src/gpu_decl_pass.cuh src/gpu_stack.cuh $(wildcard src/gpu_spirv*.cuh) | build
	$(NVCC) $(NVCC_FLAGS) -c $< -o $@

build/arch_cxx.o: src/arch_cxx.cu src/common.cuh src/compiler_api.hpp src/host_diag.hpp src/gpu_stack.cuh $(wildcard src/gpu_cxx*.cuh) | build
	$(NVCC) $(NVCC_FLAGS) -c $< -o $@

build/main.o: src/main.cu src/common.cuh src/compiler_api.hpp $(wildcard src/host_*.hpp) | build
	$(NVCC) $(MAIN_OPT) -arch=$(GPU_ARCH) -std=c++17 -c $< -o $@

build/gpucc: $(OBJS)
ifneq ($(filter sm_3%,$(GPU_ARCH)),)
	python3 scripts/kepler.py -v $(filter-out build/main.o,$(OBJS))
endif
	$(NVCC) $(NVCC_FLAGS) $(OBJS) -o $@

test: all
	@echo "==> Running C99 torture suite (Arch D)..."
	./build/gpucc tests/c99_torture.c -lm -o build/test_c99_torture && ./build/test_c99_torture
	@echo "==> Running kernel features test suite..."
	./build/gpucc -D__GNUC__=13 -funsigned-char tests/kernel_features_test.c -o build/test_kernel_features && ./build/test_kernel_features
	@echo "==> Running inline asm torture suite..."
	./build/gpucc tests/asm_torture.c -o build/test_asm_torture && ./build/test_asm_torture
	@echo "==> All test suites passed!"

clean:
	rm -f build/*.o build/gpucc build/gpucc-client build/test_*

.PHONY: all test clean
