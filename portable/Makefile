# Builds gpucc without CUDA: any CPU, no GPU toolchain. One executable without companions.
#   make -f portable/Makefile            -> build-portable/gpucc
#   make -f portable/Makefile test       -> upstream's torture suites
CXX      ?= g++
CC       ?= cc
OPT      ?= -O2
# CPU: flags for the instruction set, e.g. CPU=-march=native. The default runs on every processor of its kind.
CPU      ?=
B        := build-portable
GEN      := $(B)/gen
EXE      ?=
WARN     := -Wall -Wno-unknown-pragmas -Wno-unused -Wno-sign-compare
CXXFLAGS := -std=c++17 $(OPT) $(CPU) -g1 -fno-strict-aliasing -fsigned-char -ffp-contract=off $(TLS) $(WARN) $(EXTRA)
LDFLAGS  ?= -pthread
INC      := -Iportable/include -I$(GEN)
# HOSTCC builds the two tools that run during the build.
HOSTCC   ?= $(CC)
# MUSL: installed musl headers for x86_64, to embed for machines that have no C library headers for the target.
MUSL     ?=

HDRS := $(patsubst src/%,$(GEN)/%,$(wildcard src/*.cuh src/*.hpp))
UNITS := frontend arch_abc arch_d main
OBJS := $(UNITS:%=$(B)/%.o) $(B)/gpurt.o $(B)/lex_opencl.o $(B)/embedded.o
RT   := portable/include/gpurt.h portable/include/cuda_runtime.h portable/include/cub/cub.cuh portable/include/lex_offload.h portable/include/lex_device.h src/host_os.hpp
EMBED := $(foreach f,$(wildcard include/*.h),$(f)=$(f)) lexer.spv=portable/spirv/lexer.spv \
         $(if $(MUSL),$(foreach f,$(shell find $(MUSL) -name '*.h'),$(f:$(MUSL)/%=libc/%)=$(f)))

.DELETE_ON_ERROR:
all: $(B)/gpucc$(EXE)

$(GEN):
	mkdir -p $@

$(B)/chevron: portable/tools/chevron.c | $(GEN)
	$(HOSTCC) -std=c99 -O2 -Wall -Wextra $< -o $@
$(B)/embed: portable/tools/embed.c | $(GEN)
	$(HOSTCC) -std=c99 -O2 -Wall -Wextra $< -o $@
$(B)/embedded.c: $(B)/embed $(wildcard include/*.h) portable/spirv/lexer.spv
	$(B)/embed $@ $(EMBED)
$(B)/embedded.o: $(B)/embedded.c
	$(CC) $(EXTRA) -c $< -o $@
$(B)/lex_opencl.o: portable/src/lex_opencl.c portable/include/lex_device.h portable/include/cl_dyn.h | $(GEN)
	$(CC) -std=gnu99 -O2 -Wall $(EXTRA) -Iportable/include -c $< -o $@

$(GEN)/%.cuh: src/%.cuh $(B)/chevron
	$(B)/chevron $< $@
$(GEN)/%.hpp: src/%.hpp $(B)/chevron
	$(B)/chevron $< $@
$(GEN)/%.cpp: src/%.cu $(B)/chevron
	$(B)/chevron $< $@

$(B)/gpurt.o: portable/src/gpurt.cpp $(RT) | $(GEN)
	$(CXX) $(CXXFLAGS) $(INC) -c $< -o $@
$(UNITS:%=$(B)/%.o): $(B)/%.o: $(GEN)/%.cpp $(HDRS) $(RT)
	$(CXX) $(CXXFLAGS) -DGPUCC_EMBEDDED $(INC) -c $< -o $@

$(B)/gpucc$(EXE): $(OBJS)
	$(CXX) $(CXXFLAGS) $(OBJS) -o $@ $(LDFLAGS)

$(B)/gpucc-client: src/gpucc_client.c | $(GEN)
	$(CC) -O2 -Wall -Wextra $< -o $@

test: all
	./$(B)/gpucc tests/c99_torture.c -lm -o $(B)/test_c99_torture && ./$(B)/test_c99_torture
	./$(B)/gpucc -D__GNUC__=13 -funsigned-char tests/kernel_features_test.c -o $(B)/test_kernel_features && ./$(B)/test_kernel_features
	./$(B)/gpucc tests/asm_torture.c -o $(B)/test_asm_torture && ./$(B)/test_asm_torture
	./$(B)/gpucc tests/asm_file_scope.c -o $(B)/test_asm_file_scope && ./$(B)/test_asm_file_scope

clean:
	rm -rf $(B)

.PHONY: all test clean
.SECONDARY:

# ---- PCUDA: the same kernels through AdaptiveCpp's generic compiler (SPIR-V, PTX, GCN, host).
# Unrolling is off, and "#pragma unroll", which overrides the flag, is dropped: loops that the
# run-time compiler unrolls end in SPIR-V with two loop headers on one merge block, which is invalid.
ACPP     ?= acpp
PGEN     := $(B)/gen-pcuda
PFLAGS   := -O2 -std=c++17 --acpp-targets=generic --acpp-pcuda --acpp-pcuda-chevron-launch -fno-unroll-loops -w

$(PGEN)/%: src/%
	@mkdir -p $(PGEN)
	sed 's/^[[:space:]]*#pragma unroll.*//' $< > $@
$(B)/lex-pcuda: portable/tests/lex.cu $(PGEN)/common.cuh $(PGEN)/gpu_lexer.cuh $(wildcard portable/include-pcuda/*.h portable/include-pcuda/cub/*)
	$(ACPP) $(PFLAGS) -Iportable/include-pcuda -I$(PGEN) -x c++ $< -o $@
$(B)/lex: portable/tests/lex.cu $(HDRS) $(B)/gpurt.o $(RT)
	$(B)/chevron $< $(GEN)/lex.cpp
	$(CXX) $(CXXFLAGS) $(INC) $(GEN)/lex.cpp $(B)/gpurt.o -o $@ $(LDFLAGS)
pcuda: $(B)/lex $(B)/lex-pcuda

# ---- MPI: one gpucc per rank
MPICC ?= mpicc
$(B)/gpucc-mpi: portable/src/gpucc_mpi.c | $(GEN)
	$(MPICC) -std=gnu99 -O2 -Wall -Wextra $< -o $@
mpi: $(B)/gpucc $(B)/gpucc-mpi

# ---- SPIR-V: kernels for any OpenCL device that takes it
spirv: $(B)/lexer.spv $(B)/lexer_fp64.spv $(B)/lex $(B)/lex_cl
$(B)/%.spv: portable/kernels/%.cu portable/tools/spirv.sh $(wildcard src/*.cuh portable/include-spirv/*.h) | $(GEN)
	portable/tools/spirv.sh $< $@
$(B)/lex_cl: portable/tests/lex_cl.c | $(GEN)
	$(CC) -std=gnu99 -O2 -Wall -Wextra $< -lOpenCL -o $@

# ---- OpenCL
# With one worker gpucc's output is reproducible, so the object files must be identical.
opencl-test: all
	@for f in portable/tools/chevron.c src/gpucc_client.c tests/c99_torture.c; do \
	  GPURT_WORKERS=1 GPUCC_OPENCL=0 $(B)/gpucc -c $$f -o $(B)/lex_cpu.o 2>/dev/null || exit 1; \
	  GPURT_WORKERS=1 GPUCC_OPENCL="$${GPUCC_OPENCL:-1}" $(B)/gpucc -c $$f -o $(B)/lex_dev.o 2>$(B)/lex_dev.log || exit 1; \
	  if grep 'on the CPU' $(B)/lex_dev.log; then exit 1; fi; \
	  cmp $(B)/lex_cpu.o $(B)/lex_dev.o || exit 1; echo "same object file: $$f"; done

# ---- Self-compilation, as far as gpucc's language goes: its own C sources.
# The lowering tool built by gpucc must treat all of gpucc's sources exactly like the one built by $(CC).
SELF := $(B)/self
selfhost: $(B)/gpucc $(B)/chevron
	@mkdir -p $(SELF)
	$(B)/gpucc portable/tools/chevron.c -o $(SELF)/chevron 2>$(SELF)/chevron.log
	$(B)/gpucc src/gpucc_client.c -o $(SELF)/gpucc-client 2>$(SELF)/client.log
	@n=0; for f in src/*.cu src/*.cuh src/*.hpp; do \
	  $(B)/chevron $$f $(SELF)/a.txt && $(SELF)/chevron $$f $(SELF)/b.txt && cmp $(SELF)/a.txt $(SELF)/b.txt || exit 1; \
	  n=$$((n+1)); done; echo "selfhost: chevron built by gpucc lowers all $$n sources identically"

.PHONY: pcuda mpi spirv opencl-test selfhost
