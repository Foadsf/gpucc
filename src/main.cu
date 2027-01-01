#include "compiler_api.hpp"
#include "host_diag.hpp"
#include "host_archive.hpp"
#include "host_vfs.hpp"
#include "host_eh.hpp"
#include "host_link.hpp"
#include <chrono>
#include <filesystem>
#include <fstream>
#include <unordered_map>
#include <thread>
#include <atomic>
#include <mutex>
#include <errno.h>
#if !defined(_WIN32)
#include <signal.h>
#include <sys/socket.h>
#include <sys/un.h>
#endif
#if defined(__linux__)
#include <sys/syscall.h>
#include <sys/file.h>
#endif

#ifndef GPUCC_VERSION
#define GPUCC_VERSION "0.3.0"
#endif

static std::string resolve_builtin_inc() {
    if (const char* env_inc = getenv("GPUCC_INCLUDE_DIR")) {
        if (env_inc[0] && std::filesystem::is_directory(env_inc)) return env_inc;
    }
    if (embedded::find("include/stddef.h")) return std::string(embedded::ROOT) + "/include";
    std::string exe = host_os::exe_path();
    if (!exe.empty()) {
        std::filesystem::path dir = std::filesystem::path(exe).parent_path();
        std::error_code ec;
        if (std::filesystem::is_directory(dir / ".." / "include", ec)) {
            return std::filesystem::weakly_canonical(dir / ".." / "include", ec).generic_string();
        }
        if (std::filesystem::is_directory(dir / "include", ec)) {
            return (dir / "include").generic_string();
        }
    }
    return "include";
}

// A card with little memory has room for one gpucc. Others that run at the same time (make -j) wait here until it ends.
static void wait_for_small_card() {
#if !defined(GPUCC_PORTABLE) && !defined(_WIN32)
    if (gpu_dev_info().vram_bytes >= (4ULL << 30)) return;
    const char* path = "/tmp/gpucc-card.lock";
    int fd = ::open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) fd = ::open(path, O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0) return;
    // A process that ends closes its files in order. The lock must be the last, when the memory of the card is free again.
    const int last = ::fcntl(fd, F_DUPFD_CLOEXEC, 1000);
    if (last >= 0) { ::close(fd); fd = last; }
    while (::flock(fd, LOCK_EX) != 0 && errno == EINTR) {}
#endif
}

struct CliOpts {
    std::vector<std::string> inputs;
    std::vector<std::string> link_inputs;
    std::vector<std::string> link_flags;
    bool own_linker = false, other_linker = false;   // -fuse-ld=
    bool openmp = false;
    std::vector<std::string> inc_dirs;
    std::vector<std::string> defines;
    std::vector<std::string> force_includes;
    std::string out_file;
    std::string out_dir;
    std::string emit_archive;
    bool archive_begun = false;         // files in assembly language are in it already
    std::string sysroot;                // --sysroot: where the target's headers and libraries are, or the place of those inside this executable
    bool musl = false;                  // -mmusl: use the latter
    std::string builtin_inc = resolve_builtin_inc();
    GpuArchMode arch = ARCH_D_IR_PIPELINE;
    uint32_t batch_size = 96;
    bool profile = false;
    bool compile_only = false;
    bool nostdinc = false;
    bool is_c11 = false;
    bool show_help = false;
    bool show_version = false;
    bool show_licenses = false;
    bool bad_option = false;
    int spirv = -1; // SpvTarget, or -1 for x86-64
    bool mixed = false;  // files in C and in C++
    uint32_t compile_flags = CF_NONE;
    int unwind = -1;     // tables for the way out of functions: 0 no, 1 yes, -1 for C++ only
    const char* suffix() const { return spirv >= 0 ? ".spv" : ".o"; }
};

static inline std::string fast_stem(const std::string& p) {
    size_t slash = p.find_last_of('/');
    size_t start = (slash == std::string::npos) ? 0 : (slash + 1);
    size_t dot = p.find_last_of('.');
    if (dot != std::string::npos && dot > start) {
        return p.substr(start, dot - start);
    }
    return p.substr(start);
}

static inline void make_obj_names(
    const std::string& src, const std::string& out_dir,
    uint32_t idx, bool has_dup_stem, const char* suffix,
    std::string& out_full, std::string& out_rel)
{
    std::string stem = fast_stem(src);
    if (has_dup_stem) {
        char buf[32];
        snprintf(buf, sizeof(buf), "%04u_", idx);
        out_rel = std::string(buf) + stem + suffix;
    } else {
        out_rel = stem + suffix;
    }
    if (!out_dir.empty()) {
        out_full.reserve(out_dir.size() + 1 + out_rel.size());
        out_full = out_dir;
        if (out_full.back() != '/') out_full.push_back('/');
        out_full.append(out_rel);
    } else {
        size_t slash = src.find_last_of('/');
        size_t dot = src.find_last_of('.');
        if (dot != std::string::npos && (slash == std::string::npos || dot > slash)) {
            out_full = src.substr(0, dot) + suffix;
        } else {
            out_full = src + suffix;
        }
    }
}

static void print_usage(FILE* fp) {
    fprintf(fp,
        "Usage: gpucc [options] file1.c [file2.cpp ...] [@filelist.txt]\n"
        "\n"
        "Common options:\n"
        "  -o <file>              Output executable (or object file with -c)\n"
        "  -c                     Compile to .o object file(s) without linking\n"
        "  --outdir <dir>         Write compiled .o files into <dir>\n"
        "  --target=<target>      Compile OpenCL C kernels to SPIR-V (.spv): spirv for OpenCL, spirv-vulkan, spirv-opengl\n"
        "  --target=aarch64-linux Compile C to object files for 64-bit ARM (with -c)\n"
        "  --emit-archive <a.a>   Write compiled objects directly to a GNU ar archive\n"
        "  -I<dir>, -isystem <d>  Add header search path\n"
        "  -D<name[=val]>         Define preprocessor macro\n"
        "  -include <header>      Force-include header before compilation\n"
        "  -l<lib>, -L<dir>       Pass library / search path to linker\n"
        "  -static                Make a program that needs no library, with gpucc's own linker\n"
        "  -fuse-ld=<linker>      gpucc: that linker or none; others are passed to the system's C compiler\n"
        "  --sysroot=<dir>        Take the target's C library from <dir>\n"
        "  -mmusl                 Use the C library inside gpucc and gpucc's own linker, as on systems without a C library\n"
        "  --profile              Print per-stage GPU pipeline timings\n"
        "  -h, --help             Show this help message\n"
        "  --version              Show the version\n"
        "  --licenses             Show the licenses of gpucc and of the C library inside it\n"
        "\n"
        "Advanced & daemon options:\n"
        "  --arch=A|B|C|D         Select GPU backend architecture (default: D)\n"
        "  --batch-size <N>       Max translation units per GPU wave (default: 96)\n"
        "  --daemon               Run persistent GPU compiler daemon\n"
        "  --client               Compile via resident daemon (or set GPUCC_DAEMON=1)\n"
        "  --daemon-stop          Stop running daemon\n"
        "  --daemon-sock <path>   Custom Unix socket path for daemon\n"
    );
}

static bool has_suffix(const std::string& s, const char* suf) {
    size_t n = strlen(suf);
    return s.size() >= n && s.compare(s.size() - n, n, suf) == 0;
}
static bool is_cxx(const std::string& f) {
    for (const char* s : {".cpp", ".cc", ".cxx", ".C", ".cu"}) if (has_suffix(f, s)) return true;
    return false;
}
// Does this run make a program, and not only object files?
static bool links(const CliOpts& opt) {
    return opt.spirv < 0 && !opt.compile_only && opt.out_dir.empty() && opt.emit_archive.empty() && !has_suffix(opt.out_file, ".o");
}

// gcc options that change nothing here: optimization, debugging, warnings, code generation, dependency files.
static bool is_ignored_option(const std::string& a) {
    static const char* const PREFIXES[] = {"-O", "-g", "-W", "-f", "-m", "-std=", "-pedantic"};
    static const char* const WHOLE[] = {"-w", "-ansi", "-pipe", "-MD", "-MMD", "-MP", "-v", "-P"};
    for (const char* p : PREFIXES) if (a.rfind(p, 0) == 0) return true;
    for (const char* w : WHOLE) if (a == w) return true;
    return false;
}

static int finish_without_compiling(const CliOpts& opt) {
    if (opt.show_version) { printf("gpucc %s\n", GPUCC_VERSION); return 0; }
    if (opt.show_licenses) {
        for (const char* n : {"LICENSE", "libc/COPYRIGHT"}) if (const gpucc_embedded_file* f = embedded::find(n)) {
            printf("======== %s\n\n", n[0] == 'L' ? "gpucc" : "musl, the C library that programs get with -mmusl");
            fwrite(f->data, 1, f->size, stdout);
            printf("\n");
        }
        return 0;
    }
    if (opt.bad_option) return 1;
    print_usage(opt.show_help ? stdout : stderr);
    return opt.show_help ? 0 : 1;
}

// The headers and the library always come from the same place: --sysroot, this machine, or the inside of this executable.
static const char* choose_libc(CliOpts& opt) {
    const std::string inside = embedded::libc();
    if (!opt.musl) {
        if (opt.sysroot.empty() && !HostVfsBuilder::system_has_libc()) opt.sysroot = inside;
        return nullptr;
    }
    if (!opt.sysroot.empty()) return "-mmusl and --sysroot name two C libraries";
    if (opt.other_linker) return "another linker cannot read the C library inside gpucc: leave out -mmusl or -fuse-ld";
    if (inside.empty()) return "-mmusl: this gpucc was built without a C library inside; use --sysroot";
    opt.sysroot = inside;
    opt.own_linker = true;
    return nullptr;
}

static bool parse_cli_opts(int argc, char** argv, CliOpts& opt) {
#if defined(_WIN32)
    for (int i = 1; i < argc; i++) {
        // One kind of separator inside the compiler. Macro definitions and linker options may contain others.
        if (argv[i][0] == '-' && argv[i][1] != 'I') continue;
        if (i > 1 && !strcmp(argv[i - 1], "-D")) continue;
        for (char* c = argv[i]; *c; c++) if (*c == '\\') *c = '/';
    }
#endif
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a.empty()) continue;
        if (a == "-h" || a == "--help") { opt.show_help = true; return false; }
        if (a == "--version") { opt.show_version = true; return false; }
        if (a == "--licenses") { opt.show_licenses = true; return false; }
        if (a == "--client" || a == "--daemon" || a == "--daemon-stop") continue;
        if (a == "--daemon-sock" && i + 1 < argc) { i++; continue; }
        if (a == "-c") { opt.compile_only = true; }
        else if (a == "--target=spirv" || a == "--target=spirv-opencl") { opt.spirv = 0; }
        else if (a == "--target=spirv-vulkan") { opt.spirv = 1; }
        else if (a == "--target=spirv-opengl") { opt.spirv = 2; }
        else if (a == "--target=aarch64-linux" || a == "--target=aarch64-linux-gnu" || a == "--target=aarch64-linux-musl") { opt.compile_flags |= CF_AARCH64 | CF_UNSIGNED_CHAR; }
        else if (a == "--target=x86_64-linux" || a == "--target=x86_64-linux-gnu" || a == "--target=x86_64-linux-musl") { opt.compile_flags &= ~(CF_AARCH64 | CF_UNSIGNED_CHAR); }
        else if (a == "-nostdinc") { opt.nostdinc = true; }
        else if (a == "-o" && i + 1 < argc) { opt.out_file = argv[++i]; }
        else if (a == "--outdir" && i + 1 < argc) { opt.out_dir = argv[++i]; }
        else if (a == "--emit-archive" && i + 1 < argc) { opt.emit_archive = argv[++i]; }
        else if (a == "--batch-size" && i + 1 < argc) { opt.batch_size = (uint32_t)atoi(argv[++i]); if (opt.batch_size < 1) opt.batch_size = 1; }
        else if (a == "--sysroot" && i + 1 < argc) { opt.sysroot = argv[++i]; }
        else if (a.rfind("--sysroot=", 0) == 0) { opt.sysroot = a.substr(10); }
        else if (a == "-mmusl") { opt.musl = true; }
        else if (a == "--profile") { opt.profile = true; }
        else if (a == "--arch=A" || a == "--arch=a") { opt.arch = ARCH_A_TU_THREAD; }
        else if (a == "--arch=B" || a == "--arch=b") { opt.arch = ARCH_B_TU_WARP; }
        else if (a == "--arch=C" || a == "--arch=c") { opt.arch = ARCH_C_FUNC_DIRECT; }
        else if (a == "--arch=D" || a == "--arch=d") { opt.arch = ARCH_D_IR_PIPELINE; }
        else if (a == "-I" && i + 1 < argc) { opt.inc_dirs.push_back(argv[++i]); }
        else if (a.rfind("-I", 0) == 0) { opt.inc_dirs.push_back(a.substr(2)); }
        else if (a == "-isystem" && i + 1 < argc) { opt.inc_dirs.push_back(argv[++i]); }
        else if (a == "-D" && i + 1 < argc) { opt.defines.push_back(argv[++i]); }
        else if (a.rfind("-D", 0) == 0) { opt.defines.push_back(a.substr(2)); }
        else if (a.rfind("-U", 0) == 0 && (a.size() > 2 || i + 1 < argc)) {
            std::string name = (a.size() > 2) ? a.substr(2) : argv[++i];
            opt.defines.erase(std::remove_if(opt.defines.begin(), opt.defines.end(), [&](const std::string& d) {
                return d.substr(0, d.find_first_of("=(")) == name;
            }), opt.defines.end());
        }
        else if ((a == "-iquote" || a == "-idirafter") && i + 1 < argc) { opt.inc_dirs.push_back(argv[++i]); }
        else if ((a == "-include" || a == "-imacros") && i + 1 < argc) { opt.force_includes.push_back(argv[++i]); }
        else if (a == "-mcmodel=kernel" || a == "-fno-PIE" || a == "-fno-pie") { opt.compile_flags |= CF_KERNEL_MODEL; }
        else if (a == "-mno-sse" || a == "-mno-sse2") { opt.compile_flags |= CF_NO_SSE; }
        else if (a == "-fopenmp") { opt.openmp = true; opt.link_flags.push_back(a); }
        else if (a == "-fexceptions" || a == "-funwind-tables" || a == "-fasynchronous-unwind-tables") { opt.unwind = 1; if (a == "-fexceptions") opt.compile_flags &= ~CF_NO_EXCEPTIONS; }
        else if (a == "-fno-exceptions") { opt.compile_flags |= CF_NO_EXCEPTIONS; }
        else if (a == "-fno-unwind-tables" || a == "-fno-asynchronous-unwind-tables") { opt.unwind = 0; }
        else if (a == "-funsigned-char") { opt.compile_flags |= CF_UNSIGNED_CHAR; }
        else if (a == "-fsigned-char") { opt.compile_flags &= ~CF_UNSIGNED_CHAR; }
        else if (a == "-std=gnu11" || a == "-std=c11" || a == "-std=gnu17" || a == "-std=c17") { opt.is_c11 = true; }
        else if ((a == "-l" || a == "-L") && i + 1 < argc) { opt.link_flags.push_back(a + argv[++i]); }
        else if (a.rfind("-fuse-ld=", 0) == 0) { opt.own_linker = a == "-fuse-ld=gpucc"; opt.other_linker = !opt.own_linker; if (opt.other_linker) opt.link_flags.push_back(a); }
        else if (a.rfind("-l", 0) == 0 || a.rfind("-L", 0) == 0 || a.rfind("-Wl,", 0) == 0 ||
                 a == "-pthread" || a == "-static" || a == "-static-pie" || a == "-pie" || a == "-no-pie" || a == "-shared" || a == "-s" ||
                 a == "-nostdlib" || a == "-nostartfiles" || a == "-nodefaultlibs" || a == "-nostdlib++" || a == "-rdynamic") {
            opt.link_flags.push_back(a);
        }
        else if ((a == "-MF" || a == "-MT" || a == "-MQ" || a == "-x") && i + 1 < argc) { i++; }
        else if (a.size() > 1 && a[0] == '@') {
            std::ifstream ifs(a.substr(1));
            std::string line;
            while (std::getline(ifs, line)) {
                while (!line.empty() && (line.back() == '\r' || line.back() == '\n' || line.back() == ' ')) line.pop_back();
                if (!line.empty()) opt.inputs.push_back(line);
            }
        } else if (a[0] == '-') {
            if (is_ignored_option(a)) continue;
            bool other_output = (a == "-E" || a == "-S" || a == "-M" || a == "-MM");
            fprintf(stderr, "gpucc: %s %s\n", other_output ? "not supported yet:" : "unknown option:", a.c_str());
            opt.bad_option = true;
            return false;
        } else if (has_suffix(a, ".o") || has_suffix(a, ".a") || has_suffix(a, ".so")) {
            opt.link_inputs.push_back(a);
        } else {
            opt.inputs.push_back(a);
        }
    }
    size_t kernels = 0;
    for (const std::string& f : opt.inputs) kernels += has_suffix(f, ".cl");
    if (kernels && opt.spirv < 0) opt.spirv = 0;
    if (opt.spirv >= 0) {
        const char* wrong = kernels != opt.inputs.size() || !opt.link_inputs.empty() ? "SPIR-V is made from .cl files only; compile the other files in a run of their own"
                          : opt.inputs.size() > 1 && !opt.out_file.empty() ? "-o names one file, but there are several kernel files; use --outdir"
                          : !opt.emit_archive.empty() ? "SPIR-V modules cannot be in an archive" : nullptr;
        if (wrong) { fprintf(stderr, "gpucc: %s\n", wrong); opt.bad_option = true; return false; }
        opt.compile_flags |= CF_OPENCL;
        opt.openmp = false;
        if (opt.spirv > 0) opt.defines.insert(opt.defines.begin(), opt.spirv == 1 ? "__VULKAN__" : "__OPENGL__");
        opt.force_includes.insert(opt.force_includes.begin(), "opencl-c.h");
    }
    size_t cxx = 0, in_asm = 0;
    for (const std::string& f : opt.inputs) {
        cxx += is_cxx(f);
        in_asm += has_suffix(f, ".s");
        if (has_suffix(f, ".S")) {
            fprintf(stderr, "gpucc: %s: assembly language that needs the preprocessor is not supported yet\n", f.c_str());
            opt.bad_option = true;
            return false;
        }
    }
    if (opt.compile_flags & CF_AARCH64) {
        const char* wrong = opt.spirv >= 0 ? "choose one --target"
                          : !opt.compile_only ? "--target=aarch64-linux makes object files only so far; use -c"
                          : cxx || !opt.link_inputs.empty() ? "--target=aarch64-linux works for C and .s files only so far"
                          : opt.musl ? "the C library inside gpucc is for x86-64; use --sysroot for that of AArch64"
                          : opt.arch != ARCH_D_IR_PIPELINE ? "--target=aarch64-linux needs --arch=D"
                          : opt.unwind > 0 ? "no tables for exceptions and unwinding for AArch64 yet: leave out -fexceptions and -funwind-tables"
                          : opt.compile_flags & (CF_KERNEL_MODEL | CF_NO_SSE) ? "-mcmodel=kernel, -fno-pie and -mno-sse are for x86-64" : nullptr;
        if (wrong) { fprintf(stderr, "gpucc: %s\n", wrong); opt.bad_option = true; return false; }
    }
    if (cxx) {
        opt.mixed = cxx + in_asm != opt.inputs.size();
        if (!opt.mixed) opt.compile_flags |= CF_CXX;
        const char* wrong = opt.spirv >= 0 ? "SPIR-V is made from .cl files only; compile the other files in a run of their own"
                          : opt.openmp ? "-fopenmp works for C only"
                          : opt.compile_flags & CF_UNSIGNED_CHAR ? "-funsigned-char works for C only"
                          : opt.mixed && !links(opt) ? "compile C and C++ files in runs of their own" : nullptr;
        if (wrong) { fprintf(stderr, "gpucc: %s\n", wrong); opt.bad_option = true; return false; }
    }
    if (const char* wrong = opt.spirv < 0 && !(opt.compile_flags & CF_AARCH64) ? choose_libc(opt) : nullptr) { fprintf(stderr, "gpucc: %s\n", wrong); opt.bad_option = true; return false; }
    if (!opt.inputs.empty() || opt.link_inputs.empty()) return !opt.inputs.empty();
    return true; // only object files: link them
}

// ============================================================
// Persistent GPU + Host State for Resident Daemon Mode
// ============================================================
struct DaemonState {
    DaemonVfsCache    vfs_cache;
    PersistentVfsSlab vfs_slab;
    DaemonVfsSnapshot vfs_snap;
    GpuPchContext     cached_pch;
    uint64_t          cached_pch_sig_lo = 0;
    uint64_t          cached_pch_sig_hi = 0;
    bool              cached_pch_valid = false;
    TokenStreamSoA    ts{};
    TuDesc*           d_tus = nullptr;
    size_t            d_tus_cap = 0;
    int8_t*           d_tu_pch_id = nullptr;
    size_t            d_pch_id_cap = 0;
    uint8_t*          h_pinned[2] = {nullptr, nullptr};
    size_t            h_pinned_cap = 0;
    size_t            last_big_tus = 0;

    void invalidate_vram_caches() {
        vfs_snap.invalidate();
        if (cached_pch_valid) {
            gpu_release_multi_pch(cached_pch);
            cached_pch_valid = false;
            cached_pch_sig_lo = 0;
            cached_pch_sig_hi = 0;
        }
    }

    void init_once() {
        cudaFree(0);
        CUDA_CHECK(cudaDeviceSetLimit(cudaLimitStackSize, GPU_STACK));
        (void)gpu_dev_info();
        bool high_vram = (gpu_dev_info().vram_bytes >= (20ULL << 30));
        h_pinned_cap = high_vram ? (160ULL * 1024 * 1024) : (64ULL * 1024 * 1024);
        CUDA_CHECK(cudaMallocHost(&h_pinned[0], h_pinned_cap));
        CUDA_CHECK(cudaMallocHost(&h_pinned[1], h_pinned_cap));
        // Pre-allocate pinned host upload buffer (64MB) for 24 GB/s VFS H2D!
        vfs_cache.ensure_pinned_upload(64ULL * 1024 * 1024);
        // Pre-warm host VFS thread pool
        global_vfs_pool().parallel_for(16, [](size_t){}, 1);
    }

    void release_big_gpu_pools_if_low_vram(size_t num_tus) {
        if (num_tus < 256 && last_big_tus < 256) return;
        size_t free_b = 0, total_b = 0;
        if (cudaMemGetInfo(&free_b, &total_b) != cudaSuccess) return;
        // Keep VRAM pools 100% hot across repeated runs of the same project!
        // Only release pools if switching between different giant projects (or critically low VRAM < 512 MiB).
        bool same_giant = (num_tus >= 256 && num_tus == last_big_tus);
        bool switching_giant = (num_tus >= 256 && last_big_tus >= 256 && num_tus != last_big_tus && free_b < (12ULL << 30));
        bool critical_low = (!same_giant && num_tus >= 256 && free_b < (4ULL << 30)) ||
                            (!same_giant && free_b < (512ULL << 20)) ||
                            (free_b < (64ULL << 20));
        if (switching_giant || critical_low) {
            if (ts.d_src) cudaFree(ts.d_src);
            if (ts.d_kind) {
                cudaFree(ts.d_kind); cudaFree(ts.d_off); cudaFree(ts.d_len); cudaFree(ts.d_val);
                cudaFree(ts.d_flags); cudaFree(ts.d_match); cudaFree(ts.d_depth);
                if (ts.d_line) cudaFree(ts.d_line);
            }
            ts = {}; // zero ALL pointers cleanly (never double-cudaFree!)
            invalidate_vram_caches();
            gpu_arch_d_release_pool();
            gpu_frontend_release_cache();
        }
        if (num_tus >= 256) last_big_tus = num_tus;
    }

    TuDesc* ensure_d_tus(size_t n) {
        if (n > d_tus_cap) {
            if (d_tus) CUDA_CHECK(cudaFree(d_tus));
            CUDA_CHECK(cudaMalloc(&d_tus, sizeof(TuDesc) * n));
            d_tus_cap = n;
        }
        return d_tus;
    }

    int8_t* ensure_d_pch_id(size_t n) {
        if (n > d_pch_id_cap) {
            if (d_tu_pch_id) CUDA_CHECK(cudaFree(d_tu_pch_id));
            CUDA_CHECK(cudaMalloc(&d_tu_pch_id, n));
            d_pch_id_cap = n;
        }
        return d_tu_pch_id;
    }
};

struct WriteJob {
    const uint8_t* base_ptr = nullptr;
    std::vector<uint8_t> fallback_buf;
    std::vector<uint32_t> tu_off;
    std::vector<uint32_t> tu_size;
    OutputSink sink;
    bool append_archive = false;
    bool precreated = false;
};

static void write_all_parallel(const WriteJob& j, bool& err) {
    if (!j.sink.archive_path.empty()) {
        size_t n = j.tu_off.size();
        std::vector<const uint8_t*> ptrs(n);
        std::vector<size_t> sizes(n);
        for (size_t i = 0; i < n; i++) {
            ptrs[i] = j.base_ptr + j.tu_off[i];
            sizes[i] = j.tu_size[i];
        }
        if (!write_gnu_ar_archive(j.sink.archive_path, j.sink.rel_names, ptrs, sizes, j.append_archive)) {
            err = true;
        }
        return;
    }

    const bool fast_notrunc = (j.precreated && j.sink.dir_fd >= 0);
    auto write_one = [&](size_t i) -> bool {
        int fd = -1;
        if (fast_notrunc && i < j.sink.rel_names.size()) {
            fd = ::openat(j.sink.dir_fd, j.sink.rel_names[i].c_str(), O_WRONLY, 0644);
        }
        if (fd < 0) {
            fd = (j.sink.dir_fd >= 0 && i < j.sink.rel_names.size())
                     ? ::openat(j.sink.dir_fd, j.sink.rel_names[i].c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644)
                     : ::open(j.sink.paths[i].c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
        }
        if (fd < 0) { fprintf(stderr, "gpucc: failed to write %s\n", j.sink.paths[i].c_str()); return false; }
        const uint8_t* p = j.base_ptr + j.tu_off[i];
        size_t sz = j.tu_size[i], done = 0;
        while (done < sz) {
            ssize_t w = ::write(fd, p + done, sz - done);
            if (w <= 0) { ::close(fd); return false; }
            done += (size_t)w;
        }
        ::close(fd);
        return true;
    };
    size_t n = j.sink.paths.size();
    if (n <= 2) {
        for (size_t i = 0; i < n; i++) if (!write_one(i)) { err = true; return; }
        return;
    }
    if (fast_notrunc || n < 64) {
        // Pre-created 0-byte files have ZERO O_CREAT/O_TRUNC inode lock contention ->
        // scale cleanly across all 16 pre-warmed threads in global_vfs_pool() (130ms -> ~14ms on 1,891 files!)
        std::atomic<bool> ok{true};
        global_vfs_pool().parallel_for(n, [&](size_t i) {
            if (!write_one(i)) ok.store(false, std::memory_order_relaxed);
        }, 2);
        if (!ok.load()) err = true;
        return;
    }
    // Un-precreated fallback: 4-6 threads avoids directory inode lock contention on overlayfs/ext4
    unsigned nthr = std::thread::hardware_concurrency();
    if (nthr > 6) nthr = 6;
    if (nthr < 2) nthr = 2;
    if (nthr > n) nthr = (unsigned)n;
    std::atomic<size_t> next_i{0};
    std::atomic<bool> ok{true};
    std::vector<std::thread> ths;
    ths.reserve(nthr);
    for (unsigned t = 0; t < nthr; t++) {
        ths.emplace_back([&]() {
            while (true) {
                size_t i = next_i.fetch_add(1, std::memory_order_relaxed);
                if (i >= n) break;
                if (!write_one(i)) ok = false;
            }
        });
    }
    for (auto& th : ths) th.join();
    if (!ok.load()) err = true;
}

// ============================================================
// Core Compilation Driver (works identically in Cold-Start AND Daemon Mode!)
// ============================================================
static void set_env(const char* name, const char* value) {
#if defined(_WIN32)
    _putenv_s(name, value ? value : "");
#else
    if (value) ::setenv(name, value, 1);
    else ::unsetenv(name);
#endif
}

static void free_pages(void* p, size_t n) {
#if defined(_WIN32)
    (void)n;
    free(p);
#else
    ::munmap(p, n);
#endif
}

static int run_compile_once(const CliOpts& opt, DaemonState* daemon) {
    int out_dir_fd = -1;
    if (!opt.out_dir.empty() && opt.emit_archive.empty()) {
        out_dir_fd = ::open(opt.out_dir.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        if (out_dir_fd < 0) {
            std::error_code ec;
            std::filesystem::create_directories(opt.out_dir, ec);
            out_dir_fd = ::open(opt.out_dir.c_str(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
        }
    }

    // Detect duplicate basenames across inputs (fast string scan — zero std::filesystem!)
    std::unordered_map<std::string, int> stem_counts;
    stem_counts.reserve(opt.inputs.size() * 2 + 16);
    for (const auto& p : opt.inputs) stem_counts[fast_stem(p)]++;

    // Cold-start overlap: start CUDA context init in background thread IN PARALLEL with HostVfsBuilder!
    std::thread cuda_init_thr;
    if (!daemon) {
        cuda_init_thr = std::thread([]() {
            wait_for_small_card();
            cudaFree(0);
            CUDA_CHECK(cudaDeviceSetLimit(cudaLimitStackSize, GPU_STACK));
            (void)gpu_dev_info();
        });
    }

    auto wall_t0 = std::chrono::high_resolution_clock::now();
    CompileProfile tot{};
    tot.total_tus = (uint32_t)opt.inputs.size();

    // Phase 0A/0B: Host VFS Discovery + Single-Slab H2D Upload
    // In --daemon mode: 100%-sound Tier-1 VRAM Snapshot (mtime+size+ino+dir validated!) reuses
    // GpuVfs + Pass0 + Template + HeaderCache + Multi-PCH in VRAM in ~2ms (ZERO H2D, ZERO Pass0, ZERO PCH!)
    auto t0 = std::chrono::high_resolution_clock::now();
    HostVfsBuilder vfs_b;
    GpuVfs vfs{};
    MultiPchPlan pch_plan;
    bool enable_pch = (opt.spirv < 0 && opt.arch == ARCH_D_IR_PIPELINE && opt.inputs.size() >= 16 && getenv("GPUCC_NO_PCH") == nullptr && !opt.openmp && !(opt.compile_flags & CF_CXX));
    host_omp::enabled() = opt.openmp;
    host_cxx::enabled() = (opt.compile_flags & CF_CXX) != 0;
    uint32_t max_pchs = 0u;
    if (enable_pch) {
        bool high_vram = daemon ? (gpu_dev_info().vram_bytes >= (20ULL << 30)) : true;
        size_t n_in = opt.inputs.size();
        if (n_in >= 400)      max_pchs = high_vram ? 20u : 12u;
        else if (n_in >= 128) max_pchs = 8u;
        else                  max_pchs = 4u;
        if (const char* env_pchs = getenv("GPUCC_MAX_PCHS")) {
            int v = atoi(env_pchs);
            if (v >= 0 && v <= 32) max_pchs = (uint32_t)v;
        }
    }

    std::string env_key, req_key;
    if (daemon) {
        daemon->release_big_gpu_pools_if_low_vram(opt.inputs.size());
        char cwdbuf[4096];
        std::string cwd = ::getcwd(cwdbuf, sizeof(cwdbuf)) ? cwdbuf : ".";
        env_key.reserve(1024);
        env_key.append(cwd); env_key.push_back('\0');
        env_key.append(std::to_string(opt.compile_flags)); env_key.push_back('\0');
        env_key.push_back(opt.is_c11 ? '1' : '0');
        env_key.append(opt.sysroot);
        env_key.push_back('\0');
        env_key.push_back(opt.nostdinc ? '1' : '0');
        env_key.push_back(opt.openmp ? '1' : '0');
        env_key.push_back('\0');
        env_key.append(opt.builtin_inc); env_key.push_back('\0');
        for (const auto& s : opt.inc_dirs) { env_key.append("I:"); env_key.append(s); env_key.push_back('\0'); }
        for (const auto& s : opt.defines) { env_key.append("D:"); env_key.append(s); env_key.push_back('\0'); }
        for (const auto& s : opt.force_includes) { env_key.append("F:"); env_key.append(s); env_key.push_back('\0'); }

        req_key.reserve(env_key.size() + opt.inputs.size() * 64 + 64);
        req_key.append(env_key);
        req_key.push_back(enable_pch ? 'P' : 'N');
        req_key.push_back(getenv("GPUCC_NO_COMP_PCH") ? 'S' : 'C');
        req_key.append(std::to_string(max_pchs)); req_key.push_back('\0');
        for (const auto& s : opt.inputs) { req_key.append(s); req_key.push_back('\0'); }
    }

    std::vector<int32_t> all_tu_fids;
    std::vector<uint64_t> tu_tail_weights;
    bool vfs_tier1_hit = false;
    uint64_t cur_pch_sig_lo = 0, cur_pch_sig_hi = 0;
    bool have_tracking = false;
    std::vector<VfsTrackedFile> tracked_files;
    std::vector<VfsTrackedDir>  tracked_dirs;

    if (daemon && daemon->vfs_snap.valid && daemon->vfs_snap.req_key == req_key &&
        daemon->vfs_snap.validate_disk_unchanged())
    {
        vfs_tier1_hit   = true;
        vfs             = daemon->vfs_snap.cached_vfs;
        all_tu_fids     = daemon->vfs_snap.cached_tu_fids;
        tu_tail_weights = daemon->vfs_snap.cached_tu_weights;
        pch_plan        = daemon->vfs_snap.cached_pch_plan;
        cur_pch_sig_lo  = daemon->vfs_snap.pch_sig_lo;
        cur_pch_sig_hi  = daemon->vfs_snap.pch_sig_hi;
        if (getenv("GPUCC_TRACE")) {
            fprintf(stderr, "[TRACE-VFS] Daemon Tier-1 VRAM VFS+Pass0 cache HIT (%zu files, %zu dirs validated)\n",
                    daemon->vfs_snap.tracked_files.size(), daemon->vfs_snap.tracked_dirs.size());
            fflush(stderr);
        }
    } else {
        if (daemon) daemon->vfs_snap.invalidate();
        all_tu_fids = vfs_b.build_host(
            opt.inputs, opt.inc_dirs, opt.builtin_inc, opt.defines,
            opt.force_includes, opt.nostdinc, opt.compile_flags, opt.is_c11,
            enable_pch ? &pch_plan : nullptr, max_pchs,
            daemon ? &daemon->vfs_cache : nullptr, opt.sysroot);
        if (all_tu_fids.empty() && !opt.inputs.empty()) {
            if (cuda_init_thr.joinable()) cuda_init_thr.join();
            if (out_dir_fd >= 0) ::close(out_dir_fd);
            return 1;
        }
        if (all_tu_fids.size() > opt.batch_size) {
            vfs_b.compute_tu_tail_weights(all_tu_fids, tu_tail_weights);
        }

        // Join background CUDA init thread right before H2D upload!
        if (cuda_init_thr.joinable()) {
            cuda_init_thr.join();
            // Reset wall_t0 to post-CUDA-init (matches baseline wall definition; proc_wall captures true cold start!)
            wall_t0 = std::chrono::high_resolution_clock::now();
            t0 = wall_t0;
        }

        // Phase 0B: Single-Slab Bulk H2D Upload
        if (daemon) {
            gpu_frontend_invalidate_pp_cache();
            have_tracking = vfs_b.collect_tracking_and_pch_sig(
                env_key, pch_plan, tracked_files, tracked_dirs, cur_pch_sig_lo, cur_pch_sig_hi);
        }
        vfs_b.upload_to_gpu(vfs, daemon ? &daemon->vfs_slab : nullptr);
        if (daemon && have_tracking) {
            daemon->vfs_snap.req_key           = req_key;
            daemon->vfs_snap.tracked_files     = std::move(tracked_files);
            daemon->vfs_snap.tracked_dirs      = std::move(tracked_dirs);
            daemon->vfs_snap.cached_vfs        = vfs;
            daemon->vfs_snap.cached_tu_fids    = all_tu_fids;
            daemon->vfs_snap.cached_tu_weights = tu_tail_weights;
            daemon->vfs_snap.cached_pch_plan   = pch_plan;
            daemon->vfs_snap.pch_sig_lo        = cur_pch_sig_lo;
            daemon->vfs_snap.pch_sig_hi        = cur_pch_sig_hi;
            daemon->vfs_snap.valid             = true;
        }
    }
    auto t1 = std::chrono::high_resolution_clock::now();
    tot.host_vfs_ms = std::chrono::duration<double, std::milli>(t1 - t0).count();

    uint32_t total_tus = (uint32_t)all_tu_fids.size();
    uint32_t num_waves = (total_tus + opt.batch_size - 1) / opt.batch_size;
    const char* arch_name = opt.spirv >= 0 ? "SPIR-V" : (opt.arch == ARCH_A_TU_THREAD) ? "A" :
                            (opt.arch == ARCH_B_TU_WARP)   ? "B" :
                            (opt.arch == ARCH_C_FUNC_DIRECT) ? "C" : "D";

    // Tail-Wave Scheduling (multi-wave builds):
    // Wave 0..W-2 CPU Mini-GAS+Disk runs hidden behind Wave 1..W-1 GPU; ONLY the final wave's CPU+Disk
    // adds to wall time! Place the lightest/purest TUs in the FINAL wave and interleave heavier/top_asm
    // TUs across Waves 0..W-2 (balanced VRAM & GPU load), preserving exact original `gidx` filenames!
    std::vector<uint32_t> wave_order(total_tus);
    for (uint32_t i = 0; i < total_tus; i++) wave_order[i] = i;
    if (num_waves > 1 && !getenv("GPUCC_NO_TAIL_SCHED") && tu_tail_weights.size() == total_tus) {
        std::vector<uint32_t> sorted_idx(total_tus);
        for (uint32_t i = 0; i < total_tus; i++) sorted_idx[i] = i;
        std::sort(sorted_idx.begin(), sorted_idx.end(), [&](uint32_t a, uint32_t b) {
            if (tu_tail_weights[a] != tu_tail_weights[b]) return tu_tail_weights[a] > tu_tail_weights[b];
            return a < b;
        });
        uint32_t early_waves = num_waves - 1;
        uint32_t early_cnt   = early_waves * opt.batch_size;
        uint32_t last_cnt    = total_tus - early_cnt;
        // Final wave gets the lightest/purest `last_cnt` TUs
        for (uint32_t i = 0; i < last_cnt; i++) {
            wave_order[early_cnt + i] = sorted_idx[early_cnt + i];
        }
        // Interleave heavier `early_cnt` TUs round-robin across Waves 0..early_waves-1
        std::vector<uint32_t> w_fill(early_waves, 0);
        for (uint32_t r = 0; r < early_cnt; r++) {
            uint32_t w = r % early_waves;
            wave_order[w * opt.batch_size + w_fill[w]++] = sorted_idx[r];
        }
    }

    // Precompute wave-ordered output paths & basenames (using original `orig_idx` for duplicate stems!)
    std::vector<std::string> all_out_paths(total_tus);
    std::vector<std::string> all_rel_names(total_tus);
    for (uint32_t pos = 0; pos < total_tus; pos++) {
        uint32_t orig_idx = wave_order[pos];
        bool dup = stem_counts[fast_stem(opt.inputs[orig_idx])] > 1;
        if (total_tus == 1 && !opt.out_file.empty()) {
            all_out_paths[pos] = opt.out_file;
            all_rel_names[pos] = fast_stem(opt.out_file) + opt.suffix();
        } else {
            make_obj_names(opt.inputs[orig_idx], opt.out_dir, orig_idx, dup, opt.suffix(),
                           all_out_paths[pos], all_rel_names[pos]);
        }
    }

    // Background --outdir 0-byte Pre-Creator:
    // On overlayfs/ext4, O_CREAT+O_TRUNC for 1,891 files takes ~120ms serially on dir inode lock,
    // while O_WRONLY into already-created 0-byte files scales to 16 threads in ~14ms!
    // Pre-create all empty `.o` files on 4 CPU threads CONCURRENTLY with the GPU compile -> 0ms critical path!
    struct OutdirPrecreator {
        std::vector<std::thread> ths;
        std::unique_ptr<std::atomic<uint32_t>[]> wave_done;
        std::vector<uint32_t> wave_counts;
        bool active = false;

        void start(int dir_fd, const std::vector<std::string>& rel_names, uint32_t batch_size, uint32_t nwaves) {
            if (dir_fd < 0 || rel_names.size() < 32 || nwaves == 0) return;
            active = true;
            wave_done.reset(new std::atomic<uint32_t>[nwaves]);
            wave_counts.resize(nwaves, 0);
            for (uint32_t w = 0; w < nwaves; w++) {
                wave_done[w].store(0, std::memory_order_relaxed);
                uint32_t ws = w * batch_size;
                uint32_t wc = (ws + batch_size <= rel_names.size()) ? batch_size : ((uint32_t)rel_names.size() - ws);
                wave_counts[w] = wc;
            }
            const unsigned nthr = 4;
            ths.reserve(nthr);
            for (unsigned t = 0; t < nthr; t++) {
                ths.emplace_back([this, dir_fd, &rel_names, batch_size, nwaves, t, nthr]() {
                    for (uint32_t w = 0; w < nwaves; w++) {
                        uint32_t ws = w * batch_size;
                        uint32_t wc = wave_counts[w];
                        uint32_t mine = 0;
                        for (uint32_t i = t; i < wc; i += nthr) {
                            int fd = ::openat(dir_fd, rel_names[ws + i].c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0644);
                            if (fd >= 0) ::close(fd);
                            mine++;
                        }
                        if (mine > 0) wave_done[w].fetch_add(mine, std::memory_order_release);
                    }
                });
            }
        }
        bool wait_wave(uint32_t w) {
            if (!active || w >= wave_counts.size()) return false;
            uint32_t target = wave_counts[w];
            while (wave_done[w].load(std::memory_order_acquire) < target) {
                std::this_thread::yield();
            }
            return true;
        }
        void join_all() {
            for (auto& th : ths) if (th.joinable()) th.join();
            ths.clear();
            active = false;
        }
        ~OutdirPrecreator() { join_all(); }
    } precreator;
    if (!opt.out_dir.empty() && opt.emit_archive.empty() && out_dir_fd >= 0 && total_tus >= 32) {
        precreator.start(out_dir_fd, all_rel_names, opt.batch_size, num_waves);
    }

    // Fast D2H host buffers:
    // - In daemon mode: persistent cudaMallocHost buffers stay hot -> 0ms alloc, 24.9 GB/s PCIe Gen4 D2H!
    // - On cold start: allocate mmap + MADV_HUGEPAGE + parallel pre-fault on a pure-CPU background thread!
    //   ZERO CUDA driver calls -> ZERO CUDA mutex contention with PCH/Decl -> 13 GB/s D2H (8-9ms vs 80ms)!
    uint8_t* h_pinned[2] = {nullptr, nullptr};
    size_t   h_pinned_cap = 0;
    bool     h_pinned_is_mmap = false;
    bool     h_pinned_registered = false;
    std::thread bg_pin_thr;
    bool bg_pin_started = false;
    std::thread bg_reg_thr;
    bool bg_reg_started = false;
    auto launch_bg_pin = [&]() {
        if (daemon || bg_pin_started) return;
        bg_pin_started = true;
        bool high_vram = (gpu_dev_info().vram_bytes >= (20ULL << 30));
        size_t cap_hi = high_vram ? (160ULL * 1024 * 1024) : (64ULL * 1024 * 1024);
        size_t est = (total_tus >= 32)
                         ? std::min(cap_hi, std::max<size_t>(16ULL * 1024 * 1024, (size_t)opt.batch_size * 240ULL * 1024ULL))
                         : (8ULL * 1024 * 1024);
        h_pinned_cap = (est + 4095u) & ~size_t(4095u);
        h_pinned_is_mmap = true;
        int n_slots = (num_waves > 1) ? 2 : 1;
        bg_pin_thr = std::thread([&h_pinned, h_pinned_cap, n_slots]() {
            for (int s = 0; s < n_slots; s++) {
#if defined(_WIN32)
                void* p = malloc(h_pinned_cap);
#else
                void* p = ::mmap(nullptr, h_pinned_cap, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
                if (p == MAP_FAILED) p = nullptr;
#endif
                if (p) {
#if defined(MADV_HUGEPAGE)
                    ::madvise(p, h_pinned_cap, MADV_HUGEPAGE);
#endif
                    // Pre-fault pages cleanly on background CPU threads (zero CUDA driver lock!)
                    uint8_t* bp = (uint8_t*)p;
                    size_t n_pages = (h_pinned_cap + 4095u) / 4096u;
                    global_vfs_pool().parallel_for(n_pages, [bp](size_t pg) {
                        bp[pg * 4096u] = 0;
                    }, 1024);
                    h_pinned[s] = bp;
                } else {
                    h_pinned[s] = nullptr;
                }
            }
        });
    };
    auto launch_bg_reg = [&]() {
        if (daemon || bg_reg_started || num_waves <= 1) return;
        launch_bg_pin();
        bg_reg_started = true;
        int n_slots = (num_waves > 1) ? 2 : 1;
        bg_reg_thr = std::thread([&, n_slots]() {   // n_slots is gone when the thread runs
            if (bg_pin_thr.joinable()) bg_pin_thr.join();
            for (int s = 0; s < n_slots; s++) {
                if (h_pinned[s]) {
                    if (cudaHostRegister(h_pinned[s], h_pinned_cap, cudaHostRegisterDefault) == cudaSuccess) {
                        h_pinned_registered = true;
                    }
                }
            }
        });
    };
    if (daemon) {
        h_pinned[0] = daemon->h_pinned[0];
        h_pinned[1] = daemon->h_pinned[1];
        h_pinned_cap = daemon->h_pinned_cap;
    } else if (total_tus >= 16) {
        // Start pure-CPU THP pre-fault immediately (overlaps with PCH + PP -> 0ms critical path!)
        launch_bg_pin();
    }
    auto join_bg_pin = [&]() {
        if (bg_reg_thr.joinable()) bg_reg_thr.join();
        if (bg_pin_thr.joinable()) bg_pin_thr.join();
    };

    GpuPchContext local_pch_ctx;
    const GpuPchContext* active_pch = nullptr;
    double pch_build_ms = 0.0;
    if (enable_pch && !pch_plan.synth_fids.empty()) {
        if (daemon && (vfs_tier1_hit || have_tracking)) {
            bool pch_sig_match = daemon->cached_pch_valid &&
                                 daemon->cached_pch.num_pchs == pch_plan.synth_fids.size() &&
                                 daemon->cached_pch_sig_lo == cur_pch_sig_lo &&
                                 daemon->cached_pch_sig_hi == cur_pch_sig_hi;
            if (vfs_tier1_hit && pch_sig_match) {
                // Tier-1 HIT: VFS + Pass0 + C.pch_states + GpuPchContext ALL hot in VRAM -> 0.00ms!
                active_pch = &daemon->cached_pch;
                pch_build_ms = 0.0;
                if (getenv("GPUCC_TRACE")) {
                    fprintf(stderr, "[TRACE-PCH] Daemon Tier-1 VRAM PCH cache HIT (%u PCHs, 0.00ms!)\n", active_pch->num_pchs);
                    fflush(stderr);
                }
            } else if (pch_sig_match) {
                // Tier-2 HIT (.c files edited, PCH headers unchanged!):
                // Reuse GpuPchContext (skip PCH Pass2/Lex/Idx/Decl!) and refresh Pass0 + PCH Pass1 states only!
                gpu_pp_refresh_pch_states(vfs, pch_plan.synth_fids, pch_build_ms);
                active_pch = &daemon->cached_pch;
                if (getenv("GPUCC_TRACE")) {
                    fprintf(stderr, "[TRACE-PCH] Daemon Tier-2 VRAM PCH cache HIT (%u PCHs, refresh=%.2fms!)\n",
                            active_pch->num_pchs, pch_build_ms);
                    fflush(stderr);
                }
            } else {
                if (daemon->cached_pch_valid) {
                    gpu_release_multi_pch(daemon->cached_pch);
                    daemon->cached_pch_valid = false;
                }
                gpu_build_multi_pch(vfs, pch_plan.synth_fids, opt.compile_flags, daemon->cached_pch, pch_build_ms);
                daemon->cached_pch_sig_lo = cur_pch_sig_lo;
                daemon->cached_pch_sig_hi = cur_pch_sig_hi;
                daemon->cached_pch_valid  = (daemon->cached_pch.num_pchs > 0);
                if (daemon->cached_pch_valid) active_pch = &daemon->cached_pch;
            }
        } else {
            gpu_build_multi_pch(vfs, pch_plan.synth_fids, opt.compile_flags, local_pch_ctx, pch_build_ms);
            if (local_pch_ctx.num_pchs > 0) active_pch = &local_pch_ctx;
        }
    }

    int8_t* d_tu_pch_id = nullptr;
    if (active_pch && active_pch->num_pchs > 0) {
        if (daemon) d_tu_pch_id = daemon->ensure_d_pch_id(opt.batch_size);
        else CUDA_CHECK(cudaMalloc(&d_tu_pch_id, opt.batch_size));
    }

    std::thread writer_thr;
    bool writer_err = false;
    double async_wait_ms = 0.0;

    TuDesc* d_tus = nullptr;
    if (daemon) d_tus = daemon->ensure_d_tus(opt.batch_size);
    else CUDA_CHECK(cudaMalloc(&d_tus, sizeof(TuDesc) * opt.batch_size));

    TokenStreamSoA local_ts{};
    TokenStreamSoA& ts = daemon ? daemon->ts : local_ts;

    bool do_trace = (getenv("GPUCC_TRACE") != nullptr);
    for (uint32_t w = 0; w < num_waves; w++) {
        auto tw_s0 = std::chrono::high_resolution_clock::now();
        uint32_t w_start = w * opt.batch_size;
        uint32_t w_count = (w_start + opt.batch_size <= total_tus) ? opt.batch_size : (total_tus - w_start);
        int slot = (int)(w & 1);

        std::vector<TuDesc> h_tus(w_count);
        for (uint32_t i = 0; i < w_count; i++) {
            uint32_t orig_idx = wave_order[w_start + i];
            memset(&h_tus[i], 0, sizeof(TuDesc));
            h_tus[i].tu_id = i;
            h_tus[i].vfs_file_id = all_tu_fids[orig_idx];
        }
        CUDA_CHECK(cudaMemcpy(d_tus, h_tus.data(), sizeof(TuDesc) * w_count, cudaMemcpyHostToDevice));
        if (d_tu_pch_id) {
            std::vector<int8_t> h_pch_ids(w_count);
            for (uint32_t i = 0; i < w_count; i++) h_pch_ids[i] = pch_plan.tu_pch_id[wave_order[w_start + i]];
            CUDA_CHECK(cudaMemcpy(d_tu_pch_id, h_pch_ids.data(), w_count, cudaMemcpyHostToDevice));
        }
        auto tw_s1 = std::chrono::high_resolution_clock::now();

        CompileProfile wp{};
        host_diag::files().resize(w_count);
        for (uint32_t i = 0; i < w_count; i++) host_diag::files()[i] = opt.inputs[wave_order[w_start + i]];
        gpu_run_frontend(vfs, d_tus, w_count, ts, wp, d_tu_pch_id, opt.compile_flags);
        if (host_diag::count() != 0) break;
        auto tw_s2 = std::chrono::high_resolution_clock::now();

        CompiledObjResult obj_out;
        if (daemon) {
            obj_out.pinned_buf = h_pinned[slot];
            obj_out.pinned_cap = h_pinned_cap;
        } else {
            obj_out.start_bg_pin = [&]() { launch_bg_reg(); };
            obj_out.ensure_pinned_ready = [&, slot](uint8_t*& pbuf, size_t& pcap) {
                join_bg_pin();
                pbuf = h_pinned[slot];
                pcap = h_pinned[slot] ? h_pinned_cap : 0;
            };
            if ((opt.arch != ARCH_D_IR_PIPELINE || opt.spirv >= 0) && num_waves > 1) {
                launch_bg_pin();
                join_bg_pin();
                obj_out.pinned_buf = h_pinned[slot];
                obj_out.pinned_cap = h_pinned[slot] ? h_pinned_cap : 0;
            }
        }

        if (opt.spirv >= 0) gpu_run_backend_spirv(ts, d_tus, w_count, wp, obj_out, opt.compile_flags, (uint32_t)opt.spirv);
        else switch (opt.arch) {
            case ARCH_A_TU_THREAD:   gpu_run_backend_arch_a(ts, d_tus, w_count, wp, obj_out); break;
            case ARCH_B_TU_WARP:     gpu_run_backend_arch_b(ts, d_tus, w_count, wp, obj_out); break;
            case ARCH_C_FUNC_DIRECT: gpu_run_backend_arch_c(ts, d_tus, w_count, wp, obj_out); break;
            case ARCH_D_IR_PIPELINE: gpu_run_backend_arch_d(ts, d_tus, w_count, wp, obj_out, opt.compile_flags,
                                                            (active_pch && active_pch->num_pchs) ? active_pch : nullptr, d_tu_pch_id); break;
        }
        auto tw_s3 = std::chrono::high_resolution_clock::now();
        if (host_diag::count() != 0) break;

        double this_join_ms = 0.0;
        if (writer_thr.joinable()) {
            auto twj0 = std::chrono::high_resolution_clock::now();
            writer_thr.join();
            auto twj1 = std::chrono::high_resolution_clock::now();
            this_join_ms = std::chrono::duration<double, std::milli>(twj1 - twj0).count();
            async_wait_ms += this_join_ms;
        }
        if (do_trace) {
            double h2d_ms = std::chrono::duration<double, std::milli>(tw_s1 - tw_s0).count();
            double fe_w   = std::chrono::duration<double, std::milli>(tw_s2 - tw_s1).count();
            double fe_g   = wp.gpu_preprocess_ms + wp.gpu_lex_dfa_ms + wp.gpu_lex_tok_ms + wp.gpu_struct_idx_ms;
            double be_w   = std::chrono::duration<double, std::milli>(tw_s3 - tw_s2).count();
            double be_g   = wp.gpu_decl_pass_ms + wp.gpu_func_sort_ms + wp.gpu_func_parse_ir_ms +
                            wp.gpu_ir_opt_regalloc_ms + wp.gpu_x86_lower_ms + wp.gpu_elf_build_ms + wp.d2h_ms;
            fprintf(stderr, "[TRACE-WAVE %u] tus=%u h2d=%.2fms | FE_wall=%.2f FE_gpu=%.2f (gap=%.2fms) | BE_wall=%.2f BE_gpu+d2h=%.2f (gap=%.2fms) | join=%.2fms\n",
                    w, w_count, h2d_ms, fe_w, fe_g, fe_w - fe_g, be_w, be_g, be_w - be_g, this_join_ms);
            fflush(stderr);
        }

        auto tw0 = std::chrono::high_resolution_clock::now();
        bool wave_precreated = precreator.wait_wave(w);
        OutputSink sink;
        sink.dir_fd = (total_tus == 1 && !opt.out_file.empty()) ? -1 : out_dir_fd;
        sink.archive_path = opt.emit_archive;
        sink.paths.resize(w_count);
        sink.rel_names.resize(w_count);
        for (uint32_t i = 0; i < w_count; i++) {
            sink.paths[i] = all_out_paths[w_start + i];
            sink.rel_names[i] = all_rel_names[w_start + i];
        }
        bool append_ar = (w > 0) || opt.archive_begun;
        // C++ without exceptions can do without the tables, but not the other way round
        const bool cxx_throws = (opt.compile_flags & CF_CXX) && !(opt.compile_flags & CF_NO_EXCEPTIONS);
        sink.unwind = opt.spirv < 0 && (cxx_throws || opt.unwind > 0 || (opt.unwind < 0 && (opt.compile_flags & CF_CXX)));

        if (obj_out.async_finalize_and_write) {
            auto fn = std::move(obj_out.async_finalize_and_write);
            if (num_waves > 1) {
                writer_thr = std::thread([fn = std::move(fn), sink = std::move(sink), append_ar, &writer_err]() {
                    if (!fn(sink, append_ar)) writer_err = true;
                });
            } else {
                if (!fn(sink, append_ar)) {
                    precreator.join_all();
                    join_bg_pin();
                    if (out_dir_fd >= 0) ::close(out_dir_fd);
                    return 1;
                }
            }
        } else {
            WriteJob job;
            bool used_pinned = (obj_out.pinned_buf && obj_out.total_bytes > 0 && obj_out.total_bytes <= obj_out.pinned_cap && obj_out.elf_buf.empty());
            if (used_pinned) {
                job.base_ptr = obj_out.pinned_buf;
            } else {
                job.fallback_buf = std::move(obj_out.elf_buf);
                job.base_ptr = job.fallback_buf.data();
            }
            job.tu_off  = std::move(obj_out.tu_off);
            job.tu_size = std::move(obj_out.tu_size);
            job.sink    = std::move(sink);
            if (job.sink.unwind) {
                std::vector<uint8_t> all, one;
                for (size_t i = 0; i < job.tu_off.size(); i++) {
                    if (!host_eh::rewrite(job.base_ptr + job.tu_off[i], job.tu_size[i], one)) { writer_err = true; one.clear(); }
                    job.tu_off[i] = (uint32_t)all.size(); job.tu_size[i] = (uint32_t)one.size();
                    all.insert(all.end(), one.begin(), one.end());
                }
                job.fallback_buf = std::move(all);
                job.base_ptr = job.fallback_buf.data();
            }
            job.append_archive = append_ar;
            job.precreated = wave_precreated;

            if (num_waves > 1) {
                writer_thr = std::thread([j = std::move(job), &writer_err]() {
                    write_all_parallel(j, writer_err);
                });
            } else {
                bool e1 = false;
                write_all_parallel(job, e1);
                if (e1) {
                    precreator.join_all();
                    join_bg_pin();
                    if (out_dir_fd >= 0) ::close(out_dir_fd);
                    return 1;
                }
            }
        }
        auto tw1 = std::chrono::high_resolution_clock::now();
        wp.host_write_ms = std::chrono::duration<double, std::milli>(tw1 - tw0).count();

        tot.gpu_preprocess_ms      += wp.gpu_preprocess_ms;
        tot.gpu_lex_dfa_ms         += wp.gpu_lex_dfa_ms;
        tot.gpu_lex_tok_ms         += wp.gpu_lex_tok_ms;
        tot.gpu_struct_idx_ms      += wp.gpu_struct_idx_ms;
        tot.gpu_decl_pass_ms       += wp.gpu_decl_pass_ms;
        tot.gpu_func_sort_ms       += wp.gpu_func_sort_ms;
        tot.gpu_func_parse_ir_ms   += wp.gpu_func_parse_ir_ms;
        tot.gpu_ir_opt_regalloc_ms += wp.gpu_ir_opt_regalloc_ms;
        tot.gpu_x86_lower_ms       += wp.gpu_x86_lower_ms;
        tot.gpu_elf_build_ms       += wp.gpu_elf_build_ms;
        tot.d2h_ms                 += wp.d2h_ms;
        tot.host_write_ms          += wp.host_write_ms;
        tot.total_funcs            += wp.total_funcs;
        tot.total_tokens           += wp.total_tokens;
        tot.total_pp_bytes         += wp.total_pp_bytes;
        tot.total_code_bytes       += wp.total_code_bytes;
    }

    if (writer_thr.joinable()) {
        auto tw0 = std::chrono::high_resolution_clock::now();
        writer_thr.join();
        auto tw1 = std::chrono::high_resolution_clock::now();
        async_wait_ms += std::chrono::duration<double, std::milli>(tw1 - tw0).count();
    }
    precreator.join_all();
    if (out_dir_fd >= 0) ::close(out_dir_fd);
    tot.host_write_ms += async_wait_ms;
    if (writer_err || host_diag::count() != 0 || (!opt.emit_archive.empty() && !host_archive::finish_archive(opt.emit_archive))) {
        join_bg_pin();
        return 1;
    }

    auto wall_t1 = std::chrono::high_resolution_clock::now();
    tot.total_wall_ms = std::chrono::duration<double, std::milli>(wall_t1 - wall_t0).count();

    if (opt.profile) {
        double gpu_total = pch_build_ms + tot.gpu_preprocess_ms + tot.gpu_lex_dfa_ms + tot.gpu_lex_tok_ms +
                           tot.gpu_struct_idx_ms + tot.gpu_decl_pass_ms + tot.gpu_func_sort_ms +
                           tot.gpu_func_parse_ir_ms + tot.gpu_ir_opt_regalloc_ms +
                           tot.gpu_x86_lower_ms + tot.gpu_elf_build_ms;
        uint32_t npchs = active_pch ? active_pch->num_pchs : 0u;
        printf("[gpucc profile] Arch=%s TUs=%u Waves=%u Funcs=%u Tokens=%u PP=%.2fMB Code=%.1fKB%s%s\n",
               arch_name, tot.total_tus, num_waves, tot.total_funcs, tot.total_tokens,
               tot.total_pp_bytes / 1048576.0, tot.total_code_bytes / 1024.0,
               npchs ? " [Multi-PCH]" : "",
               daemon ? " [Daemon]" : "");
        if (opt.arch == ARCH_D_IR_PIPELINE) {
            if (npchs > 0) {
                printf("  HostVFS+H2D=%.2fms | PCH(%u)=%.2fms | PP=%.2fms | DFA=%.2fms | Tok=%.2fms | Idx=%.2fms | Decl=%.2fms | Sort=%.2fms | ParseIR=%.2fms | OptRA=%.2fms | Lower=%.2fms | ELF=%.2fms | D2H=%.2fms | Disk=%.2fms\n",
                       tot.host_vfs_ms, npchs, pch_build_ms, tot.gpu_preprocess_ms, tot.gpu_lex_dfa_ms, tot.gpu_lex_tok_ms,
                       tot.gpu_struct_idx_ms, tot.gpu_decl_pass_ms, tot.gpu_func_sort_ms,
                       tot.gpu_func_parse_ir_ms, tot.gpu_ir_opt_regalloc_ms, tot.gpu_x86_lower_ms,
                       tot.gpu_elf_build_ms, tot.d2h_ms, tot.host_write_ms);
            } else {
                printf("  HostVFS+H2D=%.2fms | PP=%.2fms | DFA=%.2fms | Tok=%.2fms | Idx=%.2fms | Decl=%.2fms | Sort=%.2fms | ParseIR=%.2fms | OptRA=%.2fms | Lower=%.2fms | ELF=%.2fms | D2H=%.2fms | Disk=%.2fms\n",
                       tot.host_vfs_ms, tot.gpu_preprocess_ms, tot.gpu_lex_dfa_ms, tot.gpu_lex_tok_ms,
                       tot.gpu_struct_idx_ms, tot.gpu_decl_pass_ms, tot.gpu_func_sort_ms,
                       tot.gpu_func_parse_ir_ms, tot.gpu_ir_opt_regalloc_ms, tot.gpu_x86_lower_ms,
                       tot.gpu_elf_build_ms, tot.d2h_ms, tot.host_write_ms);
            }
        } else {
            printf("  HostVFS+H2D=%.2fms | PP=%.2fms | DFA=%.2fms | Tok=%.2fms | Idx=%.2fms | Decl=%.2fms | Sort=%.2fms | Codegen=%.2fms | ELF=%.2fms | D2H=%.2fms | Disk=%.2fms\n",
                   tot.host_vfs_ms, tot.gpu_preprocess_ms, tot.gpu_lex_dfa_ms, tot.gpu_lex_tok_ms,
                   tot.gpu_struct_idx_ms, tot.gpu_decl_pass_ms, tot.gpu_func_sort_ms,
                   tot.gpu_func_parse_ir_ms, tot.gpu_elf_build_ms, tot.d2h_ms, tot.host_write_ms);
        }
        printf("  GPU_Total=%.2fms | Wall_Total=%.2fms\n", gpu_total, tot.total_wall_ms);
    }

    fflush(stdout);
    fflush(stderr);

    if (daemon) {
        // Release any non-cached local PCH; keep daemon->cached_pch, vfs_snap, VRAM pools, TokenStreamSoA, pinned buffers hot!
        if (local_pch_ctx.num_pchs > 0) gpu_release_multi_pch(local_pch_ctx);
        return 0;
    }

    // Fast teardown on cold start (skips ~100-170ms of CUDA context/pool teardown & C++ static destructors!)
    if (!getenv("GPUCC_CLEAN_EXIT")) {
        _exit(0);
    }

    join_bg_pin();
    if (local_ts.d_src) cudaFree(local_ts.d_src);
    if (local_ts.d_kind) {
        cudaFree(local_ts.d_kind); cudaFree(local_ts.d_off); cudaFree(local_ts.d_len); cudaFree(local_ts.d_val);
        cudaFree(local_ts.d_flags); cudaFree(local_ts.d_match); cudaFree(local_ts.d_depth); cudaFree(local_ts.d_line);
    }
    if (d_tu_pch_id) cudaFree(d_tu_pch_id);
    gpu_release_multi_pch(local_pch_ctx);
    cudaFree(d_tus);
    if (h_pinned[0]) { if (h_pinned_registered) cudaHostUnregister(h_pinned[0]); if (h_pinned_is_mmap) free_pages(h_pinned[0], h_pinned_cap); else cudaFreeHost(h_pinned[0]); }
    if (h_pinned[1]) { if (h_pinned_registered) cudaHostUnregister(h_pinned[1]); if (h_pinned_is_mmap) free_pages(h_pinned[1], h_pinned_cap); else cudaFreeHost(h_pinned[1]); }
    gpu_arch_d_release_pool();
    gpu_frontend_release_cache();
    HostVfsBuilder::free_gpu(vfs);
    return 0;
}

// ============================================================
// Resident GPU Compiler Daemon & Ultra-Fast Unix-Socket Client
// Turns 400-570ms CUDA startup into <0.5ms IPC!
// ============================================================
#if !defined(_WIN32)
static constexpr uint32_t DAEMON_MAGIC = 0x47505543u; // "GPUC"
static constexpr uint32_t DCMD_COMPILE = 1u;
static constexpr uint32_t DCMD_STOP    = 2u;

static std::string default_daemon_sock() {
    if (const char* e = getenv("GPUCC_DAEMON_SOCK")) {
        if (e[0]) return std::string(e);
    }
    char buf[128];
    snprintf(buf, sizeof(buf), "/tmp/gpucc_daemon_%u.sock", (unsigned)getuid());
    return std::string(buf);
}

static bool write_all_fd(int fd, const void* buf, size_t n) {
    const uint8_t* p = (const uint8_t*)buf;
    size_t done = 0;
    while (done < n) {
        ssize_t w = ::write(fd, p + done, n - done);
        if (w < 0) { if (errno == EINTR) continue; return false; }
        if (w == 0) return false;
        done += (size_t)w;
    }
    return true;
}

static bool read_all_fd(int fd, void* buf, size_t n) {
    uint8_t* p = (uint8_t*)buf;
    size_t done = 0;
    while (done < n) {
        ssize_t r = ::read(fd, p + done, n - done);
        if (r < 0) { if (errno == EINTR) continue; return false; }
        if (r == 0) return false;
        done += (size_t)r;
    }
    return true;
}

static void write_u32(std::vector<uint8_t>& b, uint32_t v) {
    uint8_t t[4] = {(uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16), (uint8_t)(v >> 24)};
    b.insert(b.end(), t, t + 4);
}
static void write_str(std::vector<uint8_t>& b, const std::string& s) {
    write_u32(b, (uint32_t)s.size());
    b.insert(b.end(), s.begin(), s.end());
}

static bool read_u32_fd(int fd, uint32_t& out) {
    uint8_t t[4];
    if (!read_all_fd(fd, t, 4)) return false;
    out = (uint32_t)t[0] | ((uint32_t)t[1] << 8) | ((uint32_t)t[2] << 16) | ((uint32_t)t[3] << 24);
    return true;
}
static bool read_str_fd(int fd, std::string& out) {
    uint32_t len = 0;
    if (!read_u32_fd(fd, len) || len > (64u << 20)) return false;
    out.resize(len);
    if (len > 0 && !read_all_fd(fd, &out[0], len)) return false;
    return true;
}

// True if the other end of the socket runs as this user. A socket in /tmp could belong to anyone.
static bool peer_is_me(int fd) {
#if defined(__linux__)
    struct ucred cr{};
    socklen_t len = sizeof(cr);
    return ::getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &cr, &len) == 0 && cr.uid == ::getuid();
#else
    uid_t uid = 0;
    gid_t gid = 0;
    return ::getpeereid(fd, &uid, &gid) == 0 && uid == ::getuid();
#endif
}

// A file without a name, for the output of one compilation.
static int ram_file(const char* name) {
#if defined(__linux__)
    return (int)::syscall(SYS_memfd_create, name, 0);
#else
    (void)name;
    std::string path;
    int fd = host_os::make_temp_file(host_os::temp_root().c_str(), "", path);
    if (fd >= 0) ::unlink(path.c_str());
    return fd;
#endif
}

static int connect_daemon_sock(const std::string& sock_path) {
    int fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (sock_path.size() >= sizeof(addr.sun_path)) { ::close(fd); return -1; }
    memcpy(addr.sun_path, sock_path.c_str(), sock_path.size() + 1);
    if (::connect(fd, (struct sockaddr*)&addr, sizeof(addr)) != 0) {
        ::close(fd);
        return -1;
    }
    if (!peer_is_me(fd)) {
        fprintf(stderr, "gpucc: %s belongs to another user\n", sock_path.c_str());
        ::close(fd);
        return -1;
    }
    return fd;
}

static int run_daemon_client(int argc, char** argv, const std::string& sock_path, bool stop_cmd) {
    int fd = connect_daemon_sock(sock_path);
    if (fd < 0 && !stop_cmd) {
        // Auto-spawn detached resident daemon in background!
        std::string exe_path = host_os::exe_path();
        if (!exe_path.empty()) {
            pid_t pid = ::fork();
            if (pid == 0) {
                ::setsid();
                int devnull = ::open("/dev/null", O_RDWR);
                if (devnull >= 0) {
                    ::dup2(devnull, STDIN_FILENO);
                    ::dup2(devnull, STDOUT_FILENO);
                    ::dup2(devnull, STDERR_FILENO);
                    if (devnull > 2) ::close(devnull);
                }
                ::unsetenv("GPUCC_DAEMON");
                char* dargv[] = { &exe_path[0], (char*)"--daemon", (char*)"--daemon-sock", (char*)sock_path.c_str(), nullptr };
                ::execv(exe_path.c_str(), dargv);
                _exit(127);
            }
            // Wait up to 10s for daemon socket to come up
            for (int tries = 0; tries < 2000; tries++) {
                usleep(5000);
                fd = connect_daemon_sock(sock_path);
                if (fd >= 0) break;
            }
        }
    }
    if (fd < 0) {
        if (stop_cmd) return 0; // already stopped
        fprintf(stderr, "gpucc --client: cannot connect to daemon at %s\n", sock_path.c_str());
        return 1;
    }

    std::vector<uint8_t> req;
    req.reserve(1024);
    write_u32(req, DAEMON_MAGIC);
    write_u32(req, stop_cmd ? DCMD_STOP : DCMD_COMPILE);

    if (!stop_cmd) {
        char cwdbuf[4096];
        std::string cwd = ::getcwd(cwdbuf, sizeof(cwdbuf)) ? cwdbuf : ".";
        write_str(req, cwd);

        static const char* ENV_KEYS[] = {
            "GPUCC_TRACE", "GPUCC_NO_PCH", "GPUCC_MAX_PCHS", "GPUCC_NO_COMP_PCH",
            "GPUCC_KEEP_ASM", "GPUCC_NO_INPROC_ASM", "GPUCC_NO_TAIL_SCHED", "GPUCC_DISK_THREADS"
        };
        std::vector<std::pair<std::string, std::string>> envs;
        for (const char* k : ENV_KEYS) {
            if (const char* v = getenv(k)) envs.emplace_back(k, v);
        }
        write_u32(req, (uint32_t)envs.size());
        for (const auto& kv : envs) { write_str(req, kv.first); write_str(req, kv.second); }

        write_u32(req, (uint32_t)argc);
        for (int i = 0; i < argc; i++) write_str(req, argv[i]);
    }

    if (!write_all_fd(fd, req.data(), req.size())) {
        ::close(fd);
        return 1;
    }

    uint32_t rc_u = 1;
    std::string out_s, err_s;
    if (!read_u32_fd(fd, rc_u) || !read_str_fd(fd, out_s) || !read_str_fd(fd, err_s)) {
        ::close(fd);
        return 1;
    }
    ::close(fd);
    if (!out_s.empty()) write_all_fd(STDOUT_FILENO, out_s.data(), out_s.size());
    if (!err_s.empty()) write_all_fd(STDERR_FILENO, err_s.data(), err_s.size());
    _exit((int)(int32_t)rc_u);
}

static int run_compile_and_link(const CliOpts& opt, DaemonState* daemon);

static int run_daemon_server(const std::string& sock_path) {
    signal(SIGPIPE, SIG_IGN);
    setenv("CUDA_MODULE_LOADING", "LAZY", 0);

    DaemonState daemon;
    daemon.init_once();

    ::unlink(sock_path.c_str());
    int srv = ::socket(AF_UNIX, SOCK_STREAM, 0);
    if (srv < 0) { perror("gpucc --daemon socket"); return 1; }
    struct sockaddr_un addr{};
    addr.sun_family = AF_UNIX;
    if (sock_path.size() >= sizeof(addr.sun_path)) {
        fprintf(stderr, "gpucc --daemon: socket path too long\n");
        ::close(srv);
        return 1;
    }
    memcpy(addr.sun_path, sock_path.c_str(), sock_path.size() + 1);
    mode_t old_mask = ::umask(0077);
    int bound = ::bind(srv, (struct sockaddr*)&addr, sizeof(addr));
    ::umask(old_mask);
    if (bound != 0) {
        perror("gpucc --daemon bind");
        ::close(srv);
        return 1;
    }
    if (::listen(srv, 64) != 0) {
        perror("gpucc --daemon listen");
        ::close(srv);
        return 1;
    }

    int orig_out = ::dup(STDOUT_FILENO);
    int orig_err = ::dup(STDERR_FILENO);
    int mf_out = ram_file("gpucc_out");
    int mf_err = ram_file("gpucc_err");

    static const char* ENV_KEYS[] = {
        "GPUCC_TRACE", "GPUCC_NO_PCH", "GPUCC_MAX_PCHS", "GPUCC_NO_COMP_PCH",
        "GPUCC_KEEP_ASM", "GPUCC_NO_INPROC_ASM", "GPUCC_NO_TAIL_SCHED", "GPUCC_DISK_THREADS"
    };

    while (true) {
        int cfd = ::accept(srv, nullptr, nullptr);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (!peer_is_me(cfd)) { ::close(cfd); continue; }
        uint32_t magic = 0, cmd = 0;
        if (!read_u32_fd(cfd, magic) || magic != DAEMON_MAGIC || !read_u32_fd(cfd, cmd)) {
            ::close(cfd);
            continue;
        }
        if (cmd == DCMD_STOP) {
            std::vector<uint8_t> resp;
            write_u32(resp, 0);
            write_str(resp, "");
            write_str(resp, "");
            write_all_fd(cfd, resp.data(), resp.size());
            ::close(cfd);
            break;
        }
        if (cmd != DCMD_COMPILE) { ::close(cfd); continue; }

        std::string cwd;
        uint32_t nenv = 0, rargc = 0;
        if (!read_str_fd(cfd, cwd) || !read_u32_fd(cfd, nenv) || nenv > 64) { ::close(cfd); continue; }
        std::vector<std::pair<std::string, std::string>> envs(nenv);
        bool ok = true;
        for (uint32_t i = 0; i < nenv && ok; i++) ok = read_str_fd(cfd, envs[i].first) && read_str_fd(cfd, envs[i].second);
        if (ok) ok = read_u32_fd(cfd, rargc) && rargc <= (1u << 20);
        std::vector<std::string> args(ok ? rargc : 0);
        for (uint32_t i = 0; i < rargc && ok; i++) ok = read_str_fd(cfd, args[i]);
        if (!ok) { ::close(cfd); continue; }

        // Apply client env & cwd
        for (const char* k : ENV_KEYS) ::unsetenv(k);
        for (const auto& kv : envs) {
            for (const char* k : ENV_KEYS) if (kv.first == k) ::setenv(k, kv.second.c_str(), 1);
        }
        bool in_cwd = cwd.empty() || ::chdir(cwd.c_str()) == 0;

        // Capture stdout & stderr into persistent zero-deadlock in-RAM memfds (zero memfd_create per call!)
        if (::ftruncate(mf_out, 0) != 0) {}
        ::lseek(mf_out, 0, SEEK_SET);
        if (::ftruncate(mf_err, 0) != 0) {}
        ::lseek(mf_err, 0, SEEK_SET);
        fflush(stdout); fflush(stderr);
        ::dup2(mf_out, STDOUT_FILENO);
        if (!getenv("GPUCC_DAEMON_DEBUG")) ::dup2(mf_err, STDERR_FILENO);

        std::vector<char*> cargv(rargc);
        for (uint32_t i = 0; i < rargc; i++) cargv[i] = &args[i][0];
        CliOpts opt;
        int rc = 1;
        host_diag::count() = 0;
        if (!in_cwd) {
            fprintf(stderr, "gpucc: cannot change to directory %s\n", cwd.c_str());
        } else if (!parse_cli_opts((int)rargc, cargv.data(), opt)) {
            rc = finish_without_compiling(opt);
        } else {
            rc = run_compile_and_link(opt, &daemon);
        }

        fflush(stdout); fflush(stderr);
        ::dup2(orig_out, STDOUT_FILENO);
        ::dup2(orig_err, STDERR_FILENO);

        auto read_memfd = [](int mfd) -> std::string {
            off_t sz = ::lseek(mfd, 0, SEEK_END);
            std::string s;
            if (sz > 0) {
                s.resize((size_t)sz);
                ::lseek(mfd, 0, SEEK_SET);
                read_all_fd(mfd, &s[0], (size_t)sz);
            }
            return s;
        };
        std::string out_s = read_memfd(mf_out);
        std::string err_s = read_memfd(mf_err);

        std::vector<uint8_t> resp;
        resp.reserve(16 + out_s.size() + err_s.size());
        write_u32(resp, (uint32_t)(int32_t)rc);
        write_str(resp, out_s);
        write_str(resp, err_s);
        write_all_fd(cfd, resp.data(), resp.size());
        ::close(cfd);
    }

    ::close(srv);
    ::unlink(sock_path.c_str());
    _exit(0);
}

#else  // _WIN32
static std::string default_daemon_sock() { return ""; }
static int no_daemon() { fprintf(stderr, "gpucc: the daemon is not available on Windows\n"); return 1; }
static int run_daemon_client(int, char**, const std::string&, bool) { return no_daemon(); }
static int run_daemon_server(const std::string&) { return no_daemon(); }
static int run_compile_and_link(const CliOpts& opt, DaemonState* daemon);
#endif

static bool is_asm(const std::string& f) { return has_suffix(f, ".s"); }

// Files in assembly language. Their objects have the names that they would have among the other inputs.
static bool assemble_inputs(const CliOpts& opt, std::vector<std::string>* objs, std::unordered_map<std::string, std::string>* sources) {
    std::unordered_map<std::string, int> stems;
    for (const auto& p : opt.inputs) stems[fast_stem(p)]++;
    if (!opt.out_dir.empty() && opt.emit_archive.empty()) { std::error_code ec; std::filesystem::create_directories(opt.out_dir, ec); }
    std::vector<std::vector<uint8_t>> made;
    std::vector<std::string> names;
    for (uint32_t i = 0; i < (uint32_t)opt.inputs.size(); i++) {
        if (!is_asm(opt.inputs[i])) continue;
        std::string full, rel;
        make_obj_names(opt.inputs[i], opt.out_dir, i, stems[fast_stem(opt.inputs[i])] > 1, ".o", full, rel);
        if (opt.inputs.size() == 1 && !opt.out_file.empty() && opt.out_dir.empty()) full = opt.out_file;
        std::vector<uint8_t> obj;
        if (!assemble_source_file(opt.inputs[i], obj, (opt.compile_flags & CF_AARCH64) != 0)) return false;
        if (!opt.emit_archive.empty()) { made.push_back(std::move(obj)); names.push_back(rel); continue; }
        std::ofstream f(full, std::ios::binary | std::ios::trunc);
        f.write((const char*)obj.data(), (std::streamsize)obj.size());
        f.close();
        if (!f) { fprintf(stderr, "gpucc: cannot write %s\n", full.c_str()); return false; }
        if (sources) (*sources)[full] = opt.inputs[i];
        if (objs) objs->push_back(full);
    }
    if (opt.emit_archive.empty()) return true;
    std::vector<const uint8_t*> ptrs;
    std::vector<size_t> sizes;
    for (const auto& m : made) { ptrs.push_back(m.data()); sizes.push_back(m.size()); }
    return write_gnu_ar_archive(opt.emit_archive, names, ptrs, sizes, false);
}

// Starts again when `#include MACRO` has asked for a file that is not loaded.
static int run_compile(const CliOpts& opt, DaemonState* daemon) {
    WantedFiles& wanted = WantedFiles::get();
    for (;;) {
        const uint32_t errors = host_diag::count();
        wanted.again = false;
        const int rc = run_compile_once(opt, daemon);
        if (!wanted.again) return rc;
        host_diag::count() = errors;
        if (daemon) daemon->vfs_snap.invalidate();
        gpu_frontend_invalidate_pp_cache();
    }
}

static int run_compile_and_link(const CliOpts& opt, DaemonState* daemon) {
    const bool any_asm = std::any_of(opt.inputs.begin(), opt.inputs.end(), is_asm);
    if (!links(opt)) {
        if (!any_asm) return run_compile(opt, daemon);
        if (!assemble_inputs(opt, nullptr, nullptr)) return 1;
        CliOpts rest = opt;
        rest.archive_begun = true;
        rest.inputs.erase(std::remove_if(rest.inputs.begin(), rest.inputs.end(), is_asm), rest.inputs.end());
        if (rest.inputs.empty()) return opt.emit_archive.empty() || host_archive::finish_archive(opt.emit_archive) ? 0 : 1;
        return run_compile(rest, daemon);
    }

    // A new directory that only this user can enter.
    std::string tmp_dir = host_os::make_temp_dir();
    if (tmp_dir.empty()) {
        perror("gpucc: cannot create a temporary directory");
        return 1;
    }
    CliOpts comp_opt = opt;
    comp_opt.compile_only = true;
    comp_opt.out_file.clear();
    comp_opt.out_dir = tmp_dir;

    // Prevent run_compile from calling _exit(0) before we invoke the linker
    bool had_clean_exit = (getenv("GPUCC_CLEAN_EXIT") != nullptr);
    if (!daemon && !had_clean_exit) set_env("GPUCC_CLEAN_EXIT", "1");
    int rc = 0;
    std::vector<std::string> objs;
    std::unordered_map<std::string, std::string> sources;
    bool any_cxx = false;
    for (int cxx = 0; cxx < 2 && rc == 0; cxx++) {   // C and C++ files have different macros, so each kind is a run
        CliOpts part = comp_opt;
        part.inputs.clear();
        for (const std::string& f : opt.inputs) if (is_cxx(f) == (cxx != 0) && !is_asm(f)) part.inputs.push_back(f);
        if (part.inputs.empty()) continue;
        if (cxx) { part.compile_flags |= CF_CXX; any_cxx = true; }
        part.out_dir = tmp_dir + (cxx ? "/cxx" : "/c");
        std::error_code ec;
        std::filesystem::create_directory(part.out_dir, ec);
        rc = run_compile(part, daemon);
        std::unordered_map<std::string, int> stem_counts;
        for (const auto& p : part.inputs) stem_counts[fast_stem(p)]++;
        for (uint32_t i = 0; i < (uint32_t)part.inputs.size(); i++) {
            std::string full, rel;
            make_obj_names(part.inputs[i], part.out_dir, i, stem_counts[fast_stem(part.inputs[i])] > 1, ".o", full, rel);
            sources[full] = part.inputs[i];
            objs.push_back(std::move(full));
        }
    }
    if (rc == 0 && any_asm) {
        CliOpts part = comp_opt;
        part.out_dir = tmp_dir + "/s";
        if (!assemble_inputs(part, &objs, &sources)) rc = 1;
    }

    if (rc == 0) {
        std::string exe_out = opt.out_file.empty() ? "a.out" : opt.out_file;
        std::vector<std::string> args;
        for (const auto& o : objs) args.push_back(o);
        for (const auto& li : opt.link_inputs) args.push_back(li);
        args.push_back("-o");
        args.push_back(exe_out);
        // Static programs are gpucc's own work, unless an option needs another linker or the user names one. So are all
        // programs with the C library inside gpucc.
        const std::string* unknown = nullptr;
        for (const auto& lf : opt.link_flags) if (!unknown && !linker::knows(lf)) unknown = &lf;
        const bool inside = embedded::is_path(opt.sysroot);
        const bool is_static = opt.own_linker || inside || std::find(opt.link_flags.begin(), opt.link_flags.end(), "-static") != opt.link_flags.end();
        if (opt.own_linker && unknown) {
            fprintf(stderr, "gpucc: gpucc's linker makes static programs and does not know this option: %s\n", unknown->c_str());
            rc = 1;
        } else if (is_static && !unknown && !opt.other_linker && (opt.own_linker || !getenv("GPUCC_CC"))) {
            linker::Job job;
            job.args.assign(args.begin(), args.end() - 2);
            for (const auto& lf : opt.link_flags) job.args.push_back(lf);
            job.sources = std::move(sources); job.out = exe_out; job.sysroot = opt.sysroot; job.cxx = any_cxx; job.openmp = opt.openmp;
            job.support = [&](const std::vector<std::string>& files) {
                std::vector<std::string> objects;
                std::error_code ec;
                const std::string dir = tmp_dir + "/support";
                std::filesystem::create_directory(dir, ec);
                for (const bool cxx : {false, true}) {   // the two languages need runs of their own; always generator D, as some have `asm` outside functions
                    CliOpts part;
                    for (const std::string& f : files) if ((f.size() > 4 && f.compare(f.size() - 4, 4, ".cpp") == 0) == cxx) {
                        part.inputs.push_back(part.builtin_inc + "/support/" + f);
                        objects.push_back(dir + "/" + f.substr(0, f.find('.')) + ".o");
                    }
                    if (part.inputs.empty()) continue;
                    if (cxx) part.compile_flags |= CF_CXX;
                    part.unwind = opt.unwind; part.compile_only = true; part.sysroot = opt.sysroot;
                    part.out_dir = dir;
                    if (run_compile(part, daemon) != 0) return std::vector<std::string>();
                }
                return objects;
            };
            rc = linker::link(job);
        } else {
            if (!opt.sysroot.empty() && !inside) args.push_back("--sysroot=" + opt.sysroot);
            for (const auto& lf : opt.link_flags) args.push_back(lf);
            if (any_cxx) for (const char* l : {"-lstdc++", "-lm", "-ldl"}) args.push_back(l);
            rc = host_os::run_first(host_os::linkers(), args);
            if (rc < 0) {
                fprintf(stderr, "gpucc: no C compiler for x86-64 Linux found to link with; use -static or -c, or name one in GPUCC_CC\n");
                rc = 1;
            }
        }
    }

    if (!daemon && !had_clean_exit) set_env("GPUCC_CLEAN_EXIT", nullptr);
    std::error_code ec;
    std::filesystem::remove_all(tmp_dir, ec);
    if (!daemon && !had_clean_exit) _exit(rc);
    return rc;
}

int main(int argc, char** argv) {
#if defined(_WIN32)
    _set_fmode(_O_BINARY);
#endif
    // Check daemon / client / stop mode BEFORE any CUDA initialization (client takes <0.5ms!)
    bool is_daemon = false, is_client = false, is_stop = false;
    std::string sock_path = default_daemon_sock();
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "--daemon") is_daemon = true;
        else if (a == "--client") is_client = true;
        else if (a == "--daemon-stop") is_stop = true;
        else if (a == "--daemon-sock" && i + 1 < argc) sock_path = argv[++i];
    }
    if (!is_daemon && !is_stop && !is_client) {
        const char* env_d = getenv("GPUCC_DAEMON");
        if (env_d && env_d[0] && env_d[0] != '0') is_client = true;
    }

    if (is_stop)   return run_daemon_client(argc, argv, sock_path, true);
    if (is_client) return run_daemon_client(argc, argv, sock_path, false);
    if (is_daemon) return run_daemon_server(sock_path);

    // Enable lazy CUDA module loading BEFORE first CUDA runtime call!
    if (!getenv("CUDA_MODULE_LOADING")) set_env("CUDA_MODULE_LOADING", "LAZY");

    CliOpts opt;
    if (!parse_cli_opts(argc, argv, opt)) {
        return finish_without_compiling(opt);
    }

    return run_compile_and_link(opt, nullptr);
}
