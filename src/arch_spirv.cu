// SPIR-V for OpenCL, Vulkan and OpenGL: one thread per file reads the declarations and writes the module.
#include "compiler_api.hpp"
#include "gpu_x86_enc.cuh"
#include "gpu_types.cuh"
#include "gpu_decl_pass.cuh"
#include "gpu_spirv.cuh"
#include "gpu_stack.cuh"
#if GPUCC_PART != 1
#include <algorithm>
#include <chrono>
#include <vector>

// In arch_d.cu: reports what could not be compiled and returns false after an error.
bool report_errors(const TokenStreamSoA& ts, const TokenStreamSoA& pch_ts, const TuDesc* d_tus,
                   const TuEnv* d_envs, uint32_t num_tus, const std::vector<FuncJob>& jobs);
#endif

// Parts of the working memory of a file, in words
struct SpvMemory { uint32_t names, decos, types, funcs, body, vars, entries, modes, out, total; };

__global__ void k_spirv_files(
    TokenStreamSoA ts, TuDesc* __restrict__ d_tus, uint32_t num_tus, TuEnv* __restrict__ d_envs,
    FuncJob* __restrict__ d_jobs, uint32_t max_jobs, SpvScratch* __restrict__ d_scratch,
    uint32_t* __restrict__ d_words, const uint64_t* __restrict__ d_word_off, const SpvMemory* __restrict__ d_memory,
    uint32_t* __restrict__ d_size, uint8_t target, uint32_t stack)
{
    const uint32_t tu = blockIdx.x;
    if (tu >= num_tus) return;
    FuncJob* jobs = d_jobs + (size_t)tu * max_jobs;
    SpvScratch* sc = d_scratch + tu;
    TuEnv& env = d_envs[tu];
    uint32_t n = 0;
    run_tu_decl_pass_dev(ts, d_tus[tu], env, jobs, max_jobs, n, &sc->dscr);
    if (n > max_jobs) n = max_jobs;
    env.single_threaded = 1u;
    d_tus[tu].func_start = tu * max_jobs;
    d_tus[tu].func_count = n;
    d_size[tu] = 0;

    const char here = 0;
    SpvCompiler c{};
    c.ts = &ts; c.env = &env; c.sc = sc; c.jobs = jobs; c.num_jobs = n; c.target = target;
    c.tu_start = d_tus[tu].tok_start;
    c.stack_floor = gpu_stack_floor(&here, stack);
    c.sycl = (env.compile_flags & CF_SYCL) != 0;
    if (c.sycl) c.wants_double = 1;
    c.cur = {&ts, d_tus[tu].tok_start, d_tus[tu].tok_start + d_tus[tu].tok_count, &sc->dscr};
    // 1.0 is a float in a file that has no double, for devices without them. The types of the built-in header do not count.
    bool own = false;
    for (uint32_t p = c.tu_start; p < c.cur.end; p++) {
        const uint8_t k = ts.d_kind[p];
        if (k == TK_IDENT && ts.d_val[p] == spv_h("__gpucc_opencl")) own = true;
        else if (own && k == TK_DOUBLE) c.wants_double = 1;
        else if (own && k == TK_IDENT && ts.d_len[p] >= 7 && ts.d_len[p] <= 8 && SpvCompiler::name_is(ts.d_src + ts.d_off[p], 6, "double")) c.wants_double = 1;
    }
    uint32_t* w = d_words + d_word_off[tu];
    const SpvMemory& m = d_memory[tu];
    SpvBuf* const bufs[] = {&c.names, &c.decos, &c.types, &c.funcs, &c.body, &c.vars, &c.entries, &c.modes};
    const uint32_t caps[] = {m.names, m.decos, m.types, m.funcs, m.body, m.vars, m.entries, m.modes};
    for (int i = 0; i < 8; i++) { *bufs[i] = {w, 0, caps[i]}; w += caps[i]; }
    const uint32_t words = c.sycl ? c.run_sycl(w, m.out) : c.run(w, m.out);
    if (!c.error) { d_size[tu] = words; return; }
    if (n == 0) return;
    FuncJob& j = jobs[c.job_now < n ? c.job_now : 0];
    const uint32_t at = c.error_tok >= j.body_start && c.error_tok <= j.body_end ? c.error_tok - j.body_start + 1u : 1u;
    j.error_code = (int32_t)((uint32_t)c.error | (at < 0x7FFFFFu ? at : 0u) << 8);
}

#if GPUCC_PART != 1
void gpu_run_backend_spirv(const TokenStreamSoA& ts, TuDesc* d_tus, uint32_t num_tus, CompileProfile& prof, CompiledObjResult& out,
                           uint32_t compile_flags, uint32_t target)
{
    constexpr uint32_t TYPES = 32768, FIELDS = 32768, PARAMS = 32768, SYMS = 16384, RODATA = 1u << 16, RELOCS = 4096, SYNTH = 1u << 16, JOBS = 4096;
    std::vector<TuDesc> tus(num_tus);
    CUDA_CHECK(cudaMemcpy(tus.data(), d_tus, sizeof(TuDesc) * num_tus, cudaMemcpyDeviceToHost));

    std::vector<SpvMemory> memory(num_tus);
    std::vector<uint64_t> word_off(num_tus);
    uint64_t words = 0;
    uint32_t data_cap = 1u << 20;
    for (uint32_t t = 0; t < num_tus; t++) {
        const uint32_t n = std::min(tus[t].tok_count, 1u << 22);
        SpvMemory& m = memory[t];
        m.names = m.decos = n * 4 + (1u << 14);
        m.types = m.body = n * 40 + (1u << 17);
        m.funcs = n * 60 + (1u << 16);
        m.vars = n * 4 + (1u << 12);
        m.entries = m.modes = n * 2 + 1024;
        m.out = m.names + m.decos + m.types + m.funcs + (1u << 16);
        m.total = m.names + m.decos + m.types + m.body + m.funcs + m.vars + m.entries + m.modes + m.out;
        word_off[t] = words;
        words += m.total;
        data_cap = std::max(data_cap, n * 16u);
    }

    std::vector<void*> owned;
    auto alloc = [&](size_t bytes) { void* p = nullptr; CUDA_CHECK(cudaMalloc(&p, bytes)); owned.push_back(p); return p; };
    auto release = [&] { for (void* p : owned) cudaFree(p); };
    const size_t k = num_tus;
    TypeRec*      types  = (TypeRec*)alloc(k * TYPES * sizeof(TypeRec));
    FieldRec*     fields = (FieldRec*)alloc(k * FIELDS * sizeof(FieldRec));
    FuncParamRec* params = (FuncParamRec*)alloc(k * PARAMS * sizeof(FuncParamRec));
    SymRec*       syms   = (SymRec*)alloc(k * SYMS * sizeof(SymRec));
    int32_t*      hashes = (int32_t*)alloc(k * 2 * TU_SYM_HASH_CAP * sizeof(int32_t));
    uint8_t*      rodata = (uint8_t*)alloc(k * RODATA);
    uint8_t*      data   = (uint8_t*)alloc(k * data_cap);
    RelocRec*     relocs = (RelocRec*)alloc(k * RELOCS * sizeof(RelocRec));
    char*         synth  = (char*)alloc(k * SYNTH);
    CustomSecRec*   secs  = (CustomSecRec*)alloc(k * MAX_CUSTOM_SECS_TU * sizeof(CustomSecRec));
    CustomDataItem* items = (CustomDataItem*)alloc(k * MAX_CDATA_ITEMS_TU * sizeof(CustomDataItem));
    TuEnv*      d_envs    = (TuEnv*)alloc(k * sizeof(TuEnv));
    FuncJob*    d_jobs    = (FuncJob*)alloc(k * JOBS * sizeof(FuncJob));
    SpvScratch* d_scratch = (SpvScratch*)alloc(k * sizeof(SpvScratch));
    uint32_t*   d_words   = (uint32_t*)alloc(words * 4);
    uint64_t*   d_off     = (uint64_t*)alloc(k * 8);
    SpvMemory*  d_memory  = (SpvMemory*)alloc(k * sizeof(SpvMemory));
    uint32_t*   d_size    = (uint32_t*)alloc(k * 4);
    CUDA_CHECK(cudaMemset(hashes, 0xFF, k * 2 * TU_SYM_HASH_CAP * sizeof(int32_t)));
    CUDA_CHECK(cudaMemset(data, 0, k * data_cap));
    CUDA_CHECK(cudaMemset(d_jobs, 0, k * JOBS * sizeof(FuncJob)));
    CUDA_CHECK(cudaMemset(d_scratch, 0, k * sizeof(SpvScratch)));
    CUDA_CHECK(cudaMemcpy(d_off, word_off.data(), k * 8, cudaMemcpyHostToDevice));
    CUDA_CHECK(cudaMemcpy(d_memory, memory.data(), k * sizeof(SpvMemory), cudaMemcpyHostToDevice));

    std::vector<TuEnv> envs(num_tus);
    for (size_t t = 0; t < num_tus; t++) {
        TuEnv& e = envs[t];
        memset(&e, 0, sizeof(e));
        e.types       = types  + t * TYPES;   e.max_types       = TYPES;
        e.fields      = fields + t * FIELDS;  e.max_fields      = FIELDS;
        e.params      = params + t * PARAMS;  e.max_params      = PARAMS;
        e.syms        = syms   + t * SYMS;    e.max_syms        = SYMS;
        e.sym_hash    = hashes + t * 2 * TU_SYM_HASH_CAP;
        e.tag_hash    = e.sym_hash + TU_SYM_HASH_CAP;
        e.rodata      = rodata + t * RODATA;  e.rodata_cap      = RODATA;
        e.data        = data   + t * data_cap; e.data_cap       = data_cap;
        e.data_relocs = relocs + t * RELOCS;  e.max_data_relocs = RELOCS;
        e.synth_names = synth  + t * SYNTH;   e.synth_cap       = SYNTH;
        e.custom_secs = secs   + t * MAX_CUSTOM_SECS_TU; e.max_custom_secs = MAX_CUSTOM_SECS_TU;
        e.cdata_items = items  + t * MAX_CDATA_ITEMS_TU; e.max_cdata_items = MAX_CDATA_ITEMS_TU;
        e.compile_flags = compile_flags | CF_OPENCL;
        e.single_threaded = 1u;
    }
    CUDA_CHECK(cudaMemcpy(d_envs, envs.data(), sizeof(TuEnv) * num_tus, cudaMemcpyHostToDevice));

    const auto t0 = std::chrono::high_resolution_clock::now();
    {
        const GpuDeepStack stack;
        k_spirv_files<<<num_tus, 1>>>(ts, d_tus, num_tus, d_envs, d_jobs, JOBS, d_scratch, d_words, d_off, d_memory, d_size, (uint8_t)target, stack.bytes);
        CUDA_CHECK(cudaDeviceSynchronize());
    }
    const auto t1 = std::chrono::high_resolution_clock::now();
    prof.gpu_func_parse_ir_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

    CUDA_CHECK(cudaMemcpy(tus.data(), d_tus, sizeof(TuDesc) * num_tus, cudaMemcpyDeviceToHost));
    std::vector<FuncJob> jobs;
    for (uint32_t t = 0; t < num_tus; t++) {
        const size_t at = jobs.size(), n = tus[t].func_count;
        jobs.resize(at + n);
        if (n) CUDA_CHECK(cudaMemcpy(jobs.data() + at, d_jobs + (size_t)t * JOBS, n * sizeof(FuncJob), cudaMemcpyDeviceToHost));
    }
    prof.total_funcs = (uint32_t)jobs.size();
    if (!report_errors(ts, TokenStreamSoA{}, d_tus, d_envs, num_tus, jobs)) { release(); return; }

    std::vector<uint32_t> size(num_tus);
    CUDA_CHECK(cudaMemcpy(size.data(), d_size, k * 4, cudaMemcpyDeviceToHost));
    out.tu_off.resize(num_tus);
    out.tu_size.resize(num_tus);
    out.tu_text_size.resize(num_tus);
    size_t total = 0;
    for (uint32_t t = 0; t < num_tus; t++) { out.tu_off[t] = (uint32_t)total; out.tu_size[t] = out.tu_text_size[t] = size[t] * 4; total += (size_t)size[t] * 4; }
    out.elf_buf.resize(total);
    for (uint32_t t = 0; t < num_tus; t++) {
        const SpvMemory& m = memory[t];
        if (size[t]) CUDA_CHECK(cudaMemcpy(out.elf_buf.data() + out.tu_off[t], d_words + word_off[t] + (m.total - m.out), (size_t)size[t] * 4, cudaMemcpyDeviceToHost));
    }
    prof.total_code_bytes = total;
    release();
}
#endif  // GPUCC_PART
