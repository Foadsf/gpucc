# Builds gpucc without CUDA: any CPU, OpenMP, no GPU toolchain.
#   make -f portable/Makefile            -> build/portable/gpucc
#   make -f portable/Makefile test       -> upstream's torture suites
CXX      ?= g++
CC       ?= cc
OPT      ?= -O2
B        := build/portable
GEN      := $(B)/gen
WARN     := -Wall -Wno-unknown-pragmas -Wno-unused
CXXFLAGS := -std=c++17 $(OPT) -g1 -fopenmp -fno-strict-aliasing -ftls-model=local-exec $(WARN)
ifeq ($(shell uname -m),x86_64)
CXXFLAGS += -mavx2 -mbmi -mpopcnt -mlzcnt
endif
INC      := -Iportable/include -I$(GEN)

HDRS := $(patsubst src/%,$(GEN)/%,$(wildcard src/*.cuh src/*.hpp))
UNITS := frontend arch_abc arch_d main
OBJS := $(UNITS:%=$(B)/%.o) $(B)/gpurt.o
RT   := portable/include/gpurt.h portable/include/cuda_runtime.h portable/include/cub/cub.cuh

all: $(B)/gpucc $(B)/gpucc-client

$(GEN):
	mkdir -p $@

$(B)/chevron: portable/tools/chevron.c | $(GEN)
	$(CC) -std=c99 -O2 -Wall -Wextra $< -o $@

$(GEN)/%.cuh: src/%.cuh $(B)/chevron
	$(B)/chevron $< $@
$(GEN)/%.hpp: src/%.hpp $(B)/chevron
	$(B)/chevron $< $@
$(GEN)/%.cpp: src/%.cu $(B)/chevron
	$(B)/chevron $< $@

$(B)/gpurt.o: portable/src/gpurt.cpp $(RT) | $(GEN)
	$(CXX) $(CXXFLAGS) $(INC) -c $< -o $@
$(UNITS:%=$(B)/%.o): $(B)/%.o: $(GEN)/%.cpp $(HDRS) $(RT)
	$(CXX) $(CXXFLAGS) $(INC) -c $< -o $@

$(B)/gpucc: $(OBJS)
	$(CXX) $(CXXFLAGS) $(OBJS) -o $@ -pthread

$(B)/gpucc-client: src/gpucc_client.c | $(GEN)
	$(CC) -O2 -Wall -Wextra $< -o $@

test: all
	./$(B)/gpucc tests/c99_torture.c -lm -o $(B)/test_c99_torture && ./$(B)/test_c99_torture
	./$(B)/gpucc -D__GNUC__=13 -funsigned-char tests/kernel_features_test.c -o $(B)/test_kernel_features && ./$(B)/test_kernel_features
	./$(B)/gpucc tests/asm_torture.c -o $(B)/test_asm_torture && ./$(B)/test_asm_torture

clean:
	rm -rf $(B)

.PHONY: all test clean
.SECONDARY:
