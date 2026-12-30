#include "compiler_api.hpp"
#include "gpu_preprocess.cuh"
#include "gpu_lexer.cuh"
#include "gpu_struct_index.cuh"
#if GPUCC_PART == 1
// The other half starts these
extern const void* const gpucc_frontend_templates[] = {(const void*)k_idx_fused_emit<uint32_t>, (const void*)k_idx_fused_emit<uint64_t>, (const void*)k_link_matched_braces<uint32_t>, (const void*)k_link_matched_braces<uint64_t>};
#else
#include "host_omp.hpp"

// Replaces the preprocessed text of files with OpenMP directives by plain C.
static void lower_openmp(TokenStreamSoA& ts, TuDesc* d_tus, uint32_t num_tus) {
    std::vector<TuDesc> tus(num_tus);
    std::string all(ts.src_size, '\0'), out;
    CUDA_CHECK(cudaMemcpy(tus.data(), d_tus, sizeof(TuDesc) * num_tus, cudaMemcpyDeviceToHost));
    if (ts.src_size) CUDA_CHECK(cudaMemcpy(&all[0], ts.d_src, ts.src_size, cudaMemcpyDeviceToHost));
    if (!host_omp::Lowering::needed(all)) return;
    out.reserve(all.size() + all.size() / 4);
    for (uint32_t t = 0; t < num_tus; t++) {
        std::string_view text = std::string_view(all).substr(tus[t].pp_off, tus[t].pp_len);
        const uint32_t at = (uint32_t)out.size();
        const size_t end = text.find('\0') == std::string_view::npos ? text.size() : text.find('\0');  // the lexer stops there
        if (host_omp::Lowering::needed(text)) out += host_omp::Lowering(text.substr(0, end), host_diag::files()[t]).run();
        else out += text.substr(0, end);
        out += text.substr(end);
        tus[t].pp_off = at;
        tus[t].pp_len = (uint32_t)(out.size() - at);
    }
    if (out.size() + 64 > ts.src_cap) {
        cudaFree(ts.d_src);
        ts.src_cap = (uint32_t)(out.size() + out.size() / 8 + 65536);
        CUDA_CHECK(cudaMalloc(&ts.d_src, ts.src_cap));
    }
    ts.src_size = (uint32_t)out.size();
    CUDA_CHECK(cudaMemcpy(ts.d_src, out.data(), out.size(), cudaMemcpyHostToDevice));
    CUDA_CHECK(cudaMemcpy(d_tus, tus.data(), sizeof(TuDesc) * num_tus, cudaMemcpyHostToDevice));
    if (getenv("GPUCC_TRACE_OPENMP")) fprintf(stderr, "%s\n", out.c_str());
}

void gpu_run_frontend(
    const GpuVfs& vfs,
    TuDesc* d_tus, uint32_t num_tus,
    TokenStreamSoA& ts,
    CompileProfile& prof,
    const int8_t* d_tu_pch_id,
    uint32_t compile_flags)
{
    bool tr = (getenv("GPUCC_TRACE") != nullptr);
    if (tr) { fprintf(stderr, "[TRACE] PP start (tus=%u)\n", num_tus); fflush(stderr); }
    run_gpu_preprocessor(vfs, d_tus, num_tus, ts, prof.gpu_preprocess_ms, false, d_tu_pch_id);
    if (host_omp::enabled()) lower_openmp(ts, d_tus, num_tus);
    if (compile_flags & CF_CXX) gpu_run_cxx(ts, d_tus, num_tus, compile_flags);
    prof.total_pp_bytes = ts.src_size;
    if (tr) { fprintf(stderr, "[TRACE] PP done (%.2fms, pp_bytes=%u)\n", prof.gpu_preprocess_ms, ts.src_size); fflush(stderr); }
    run_gpu_data_parallel_lexer(ts, d_tus, num_tus, prof.gpu_lex_dfa_ms, prof.gpu_lex_tok_ms);
    if (tr) { fprintf(stderr, "[TRACE] Lex done (dfa=%.2fms tok=%.2fms tokens=%u)\n", prof.gpu_lex_dfa_ms, prof.gpu_lex_tok_ms, ts.total_tokens); fflush(stderr); }
    run_gpu_structural_indexer(ts, d_tus, num_tus, prof.gpu_struct_idx_ms);
    prof.total_tokens = ts.total_tokens;
    if (tr) { fprintf(stderr, "[TRACE] Idx done (%.2fms)\n", prof.gpu_struct_idx_ms); fflush(stderr); }
}

void gpu_run_frontend_pchs(
    const GpuVfs& vfs,
    TuDesc* d_pch_tus, uint32_t num_pchs,
    TokenStreamSoA& pch_ts,
    double& out_ms)
{
    double m_pp = 0, m_dfa = 0, m_tok = 0, m_idx = 0;
    run_gpu_preprocessor(vfs, d_pch_tus, num_pchs, pch_ts, m_pp, true, nullptr);
    run_gpu_data_parallel_lexer(pch_ts, d_pch_tus, num_pchs, m_dfa, m_tok);
    run_gpu_structural_indexer(pch_ts, d_pch_tus, num_pchs, m_idx);
    out_ms = m_pp + m_dfa + m_tok + m_idx;
}

void gpu_pp_refresh_pch_states(
    const GpuVfs& vfs,
    const std::vector<int32_t>& synth_pch_fids,
    double& out_ms)
{
    out_ms = 0.0;
    uint32_t K = (uint32_t)synth_pch_fids.size();
    if (K == 0) return;
    std::vector<TuDesc> h_ptus(K);
    for (uint32_t k = 0; k < K; k++) {
        memset(&h_ptus[k], 0, sizeof(TuDesc));
        h_ptus[k].tu_id = k;
        h_ptus[k].vfs_file_id = synth_pch_fids[k];
    }
    TuDesc* d_ptus = nullptr;
    CUDA_CHECK(cudaMalloc(&d_ptus, sizeof(TuDesc) * K));
    CUDA_CHECK(cudaMemcpy(d_ptus, h_ptus.data(), sizeof(TuDesc) * K, cudaMemcpyHostToDevice));
    run_gpu_pp_refresh_pch_states(vfs, d_ptus, K, out_ms);
    cudaFree(d_ptus);
}

void gpu_frontend_invalidate_pp_cache() {
    pp_invalidate_cache();
}

void gpu_frontend_release_cache() {
    pp_release_cache();
    lex_release_cache();
    idx_release_cache();
}
#endif  // GPUCC_PART
