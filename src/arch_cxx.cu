// C++: one thread per file translates its preprocessed text to GNU C, which then goes through the normal pipeline.
#include "compiler_api.hpp"
#include "gpu_cxx.cuh"
#include "gpu_stack.cuh"
#if GPUCC_PART != 1
#include "host_diag.hpp"
#include <algorithm>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>
#endif

struct CxxFile {
    const char* text;
    char*       memory;
    uint64_t    cap;
    uint32_t    len;
    uint32_t    done;      // translated, or refused with a message
    uint32_t    no_exceptions;
    uint32_t    stack;     // bytes of stack that a thread has, 0: enough
};

__global__ void k_cxx_files(const CxxFile* __restrict__ d_files, cxx::Compiler* __restrict__ d_compilers, cxx::Result* __restrict__ d_results, uint32_t n)
{
    const uint32_t i = blockIdx.x;
    if (i >= n || d_files[i].done) return;
    const char here = 0;
    d_compilers[i].stack_floor = gpu_stack_floor(&here, d_files[i].stack);
    d_compilers[i].run(d_files[i].text, d_files[i].len, d_files[i].memory, d_files[i].cap, d_files[i].no_exceptions != 0, &d_results[i]);
}

#if GPUCC_PART != 1
// The line of the source file with a position in the preprocessed text. A line that is there several times is counted.
static std::string cxx_where(const std::string& file, const std::string& text, size_t at) {
    std::ifstream in(file, std::ios::binary);
    const std::string original((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    size_t b = at ? text.rfind('\n', at - 1) : std::string::npos;
    b = b == std::string::npos ? 0 : b + 1;
    const std::string_view line = std::string_view(text).substr(b, text.find('\n', at) - b);
    const size_t number = host_diag::find_line(original, line, 0);
    return number ? file + ":" + std::to_string(number) : file;
}

// Puts the kernels of SYCL files in front of the host text: each a SPIR-V module, see gpu_cxx_kernel.cuh
// `where`: the place of each kernel, for the messages
static void add_kernels(const std::vector<std::string>& kernels, std::vector<std::string>& where, const std::vector<uint32_t>& tu, uint32_t compile_flags, std::vector<std::string>& result)
{
    const char* trace = getenv("GPUCC_TRACE_CXX");
    if (trace) for (const std::string& k : kernels) fprintf(stderr, "%s\n", k.c_str());
    std::vector<std::vector<uint8_t>> modules;
    where.swap(host_diag::files());
    gpu_run_kernels(kernels, compile_flags, modules);
    where.swap(host_diag::files());
    if (modules.size() != kernels.size()) return;
    const char* folder = getenv("GPUCC_SAVE_SPIRV");
    std::vector<std::string> before(result.size());
    std::vector<uint32_t> number(result.size());
    for (size_t k = 0; k < kernels.size(); k++) {
        std::string& s = before[tu[k]];
        const std::string n = std::to_string(++number[tu[k]]);
        if (number[tu[k]] == 1) s = "struct _kernel{const char*name;const unsigned*module;unsigned long module_size,object_size,args;const unsigned long*arg;};\n";
        s += "static const unsigned _module" + n + "[]={";
        for (size_t i = 0; i + 4 <= modules[k].size(); i += 4) {
            uint32_t v;
            char word[16];
            memcpy(&v, modules[k].data() + i, 4);
            snprintf(word, sizeof word, "%s0x%x", i ? "," : "", v);
            s += word;
        }
        s += "};\n";
        if (folder) {
            std::ofstream f(std::string(folder) + "/" + std::to_string(tu[k]) + "_" + n + ".spv", std::ios::binary);
            f.write((const char*)modules[k].data(), (std::streamsize)modules[k].size());
        }
    }
    for (size_t t = 0; t < result.size(); t++) result[t] = before[t] + result[t];
}

void gpu_run_cxx(TokenStreamSoA& ts, TuDesc* d_tus, uint32_t num_tus, uint32_t compile_flags)
{
    std::vector<TuDesc> tus(num_tus);
    std::string all(ts.src_size, '\0');
    CUDA_CHECK(cudaMemcpy(tus.data(), d_tus, sizeof(TuDesc) * num_tus, cudaMemcpyDeviceToHost));
    if (ts.src_size) CUDA_CHECK(cudaMemcpy(&all[0], ts.d_src, ts.src_size, cudaMemcpyDeviceToHost));

    std::vector<std::string> text(num_tus), result(num_tus), kernels, kernel_at;
    std::vector<uint32_t> kernel_tu;
    std::string joined;
    std::vector<size_t> off(num_tus);
    for (uint32_t t = 0; t < num_tus; t++) {
        text[t] = all.substr(tus[t].pp_off, tus[t].pp_len);
        text[t].resize(std::min(text[t].size(), text[t].find('\0')));
        off[t] = joined.size();
        joined += text[t];
        joined.append(64, '\0');   // the scanner may look past the end
    }
    char* d_text = nullptr;
    cxx::Compiler* d_compilers = nullptr;
    cxx::Result* d_results = nullptr;
    CxxFile* d_files = nullptr;
    CUDA_CHECK(cudaMalloc(&d_text, joined.size() + 64));
    CUDA_CHECK(cudaMalloc(&d_compilers, sizeof(cxx::Compiler) * num_tus));
    CUDA_CHECK(cudaMalloc(&d_results, sizeof(cxx::Result) * num_tus));
    CUDA_CHECK(cudaMalloc(&d_files, sizeof(CxxFile) * num_tus));
    CUDA_CHECK(cudaMemcpy(d_text, joined.data(), joined.size(), cudaMemcpyHostToDevice));

    std::vector<CxxFile> files(num_tus);
    std::vector<cxx::Result> results(num_tus);
    for (uint32_t t = 0; t < num_tus; t++)
        files[t] = {d_text + off[t], nullptr, std::max<uint64_t>(96ull << 20, (uint64_t)text[t].size() * 128), (uint32_t)text[t].size(), 0, (compile_flags & CF_NO_EXCEPTIONS) != 0, 0};
    // The memory that a file needs is not known before: files that ran out of it are done again with more.
    for (uint32_t left = num_tus; left;) {
        std::vector<uint32_t> now;
        uint64_t bytes = 0;
        for (uint32_t t = 0; t < num_tus; t++) if (!files[t].done && (now.empty() || (now.size() < 16 && bytes + files[t].cap <= (2ull << 30)))) { now.push_back(t); bytes += files[t].cap; }
        char* d_memory = nullptr;
        CUDA_CHECK(cudaMalloc(&d_memory, bytes));
        std::vector<CxxFile> some;
        uint64_t at = 0;
        const GpuDeepStack stack;
        for (uint32_t t : now) { some.push_back(files[t]); some.back().memory = d_memory + at; some.back().stack = stack.bytes; at += files[t].cap; }
        const uint32_t n = (uint32_t)now.size();
        CUDA_CHECK(cudaMemcpy(d_files, some.data(), sizeof(CxxFile) * n, cudaMemcpyHostToDevice));
        CUDA_CHECK(cudaMemset(d_compilers, 0, sizeof(cxx::Compiler) * n));
        CUDA_CHECK(cudaMemset(d_results, 0, sizeof(cxx::Result) * n));
        k_cxx_files<<<n, 1>>>(d_files, d_compilers, d_results, n);
        CUDA_CHECK(cudaDeviceSynchronize());
        CUDA_CHECK(cudaMemcpy(results.data(), d_results, sizeof(cxx::Result) * n, cudaMemcpyDeviceToHost));
        for (uint32_t i = 0; i < n; i++) {
            const uint32_t t = now[i];
            const cxx::Result& r = results[i];
            if (r.error == 2 && files[t].cap < (4ull << 30)) { files[t].cap *= 4; continue; }
            files[t].done = 1;
            left--;
            const std::string& file = host_diag::files()[t];
            if (r.error) {
                const size_t where = std::min<size_t>(r.at, text[t].empty() ? 0 : text[t].size() - 1);
                host_diag::error(cxx_where(file, text[t], where), r.msg);
                host_diag::show_line(text[t].data(), text[t].size(), where);
                continue;
            }
            result[t].resize(r.out_len);
            if (r.out_len) CUDA_CHECK(cudaMemcpy(&result[t][0], some[i].memory + r.out, r.out_len, cudaMemcpyDeviceToHost));
            std::vector<cxx::KernelText> parts(r.num_kernels);
            if (r.num_kernels) CUDA_CHECK(cudaMemcpy(parts.data(), some[i].memory + r.kernels, sizeof(cxx::KernelText) * r.num_kernels, cudaMemcpyDeviceToHost));
            for (const cxx::KernelText& k : parts) {
                kernels.emplace_back(k.out_len, '\0');
                kernel_tu.push_back(t);
                kernel_at.push_back(cxx_where(file, text[t], std::min<size_t>(k.at, text[t].size() - 1)));
                CUDA_CHECK(cudaMemcpy(&kernels.back()[0], some[i].memory + k.out, k.out_len, cudaMemcpyDeviceToHost));
            }
        }
        cudaFree(d_memory);
    }
    cudaFree(d_text); cudaFree(d_compilers); cudaFree(d_results); cudaFree(d_files);

    if (!kernels.empty() && host_diag::count() == 0) add_kernels(kernels, kernel_at, kernel_tu, compile_flags, result);

    std::string out;
    for (uint32_t t = 0; t < num_tus; t++) {
        tus[t].pp_off = (uint32_t)out.size();
        out += result[t];
        out += '\n';
        out += '\0';
        tus[t].pp_len = (uint32_t)(out.size() - tus[t].pp_off);
    }
    if (out.size() + 64 > ts.src_cap) {
        cudaFree(ts.d_src);
        ts.src_cap = (uint32_t)(out.size() + out.size() / 8 + 65536);
        CUDA_CHECK(cudaMalloc(&ts.d_src, ts.src_cap));
    }
    ts.src_size = (uint32_t)out.size();
    CUDA_CHECK(cudaMemcpy(ts.d_src, out.data(), out.size(), cudaMemcpyHostToDevice));
    CUDA_CHECK(cudaMemcpy(d_tus, tus.data(), sizeof(TuDesc) * num_tus, cudaMemcpyHostToDevice));
    if (getenv("GPUCC_TRACE_CXX")) for (const std::string& r : result) fprintf(stderr, "%s\n", r.c_str());
}
#endif  // GPUCC_PART
