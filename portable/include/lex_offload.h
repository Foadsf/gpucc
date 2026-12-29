// Chooses where the lexer kernels run. GPUCC_OPENCL=1 takes the first OpenCL GPU that accepts SPIR-V,
// GPUCC_OPENCL=<part of a device name> a specific device; unset or 0 means CPU. The device code is
// embedded in the executable and the OpenCL library is loaded on demand (portable/src/lex_opencl.c).
// Each function returns false if the CPU has to do the stage. After a failure the device is not used again.
#pragma once
#include <chrono>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <string>
#include "lex_device.h"
#include "host_os.hpp"

namespace lex_offload {
static const gpucc_lex_device* g_dev = nullptr;

static inline const gpucc_lex_device* find_device() {
    const char* want = getenv("GPUCC_OPENCL");
    if (!want || !*want || !strcmp(want, "0")) return nullptr;
    if (!strcmp(want, "1")) want = "";
    const char* why = nullptr;
    const gpucc_lex_device* dev = nullptr;
#if defined(GPUCC_EMBEDDED)
    if (const gpucc_embedded_file* spv = embedded::find("lexer.spv")) dev = gpucc_lex_device_open(want, spv->data, spv->size, &why);
    else
#endif
        why = "this gpucc was built without device code";
    if (!dev) fprintf(stderr, "gpucc: warning: GPUCC_OPENCL: %s; the lexer runs on the CPU\n", why ? why : "unknown error");
    return dev;
}
// Opens the device on the first call. Kept out of the lexer's own timing: most of it is the driver
// compiling the kernels.
static inline bool open() {
    static bool opened = false;
    if (opened) return g_dev != nullptr;
    opened = true;
    const auto t = std::chrono::steady_clock::now();
    g_dev = find_device();
    if (g_dev && getenv("GPUCC_TRACE"))
        fprintf(stderr, "[TRACE-LEX] device: %s, opened in %.2fms\n", g_dev->name,
                std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t).count());
    return g_dev != nullptr;
}
static inline bool done(int rc) {
    if (rc == 0) return true;
    fprintf(stderr, "gpucc: warning: %s: %s; the lexer continues on the CPU\n", g_dev->name, g_dev->error());
    g_dev->release();
    g_dev = nullptr;
    return false;
}
static inline bool reduce(const char* src, uint32_t n, uint64_t* trans, uint32_t chunks) {
    return g_dev && done(g_dev->reduce(src, n, trans, chunks));
}
static inline bool starts(const uint64_t* prefix, uint32_t* starts) { return g_dev && done(g_dev->starts(prefix, starts)); }
static inline bool count(uint32_t* counts) { return g_dev && done(g_dev->count(counts)); }
static inline bool emit(const uint32_t* offsets, uint32_t tokens, uint8_t* kind, uint32_t* off, uint32_t* len, uint16_t* flags) {
    return g_dev && done(g_dev->emit(offsets, tokens, kind, off, len, flags));
}
static inline void release() { if (g_dev) g_dev->release(); }
}  // namespace lex_offload
