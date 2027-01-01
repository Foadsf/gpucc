#pragma once
// What the driver needs from the operating system. Linux is the reference; macOS, the BSDs and Windows
// get the few calls they lack or spell differently. gpucc always generates code for x86-64 Linux.
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(_WIN32)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <direct.h>
#include <io.h>
#include <process.h>
// windows.h defines these as macros; gpucc uses the names.
#undef near
#undef far
#undef small
#undef min
#undef max
#undef ERROR
#undef IN
#undef OUT
#undef CONST
#undef VOID
#undef BOOL
#undef RC_NONE
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_DIRECTORY
#define O_DIRECTORY 0
#endif
struct iovec { void* iov_base; size_t iov_len; };
static inline ssize_t writev(int fd, const struct iovec* iov, int n) {
    ssize_t done = 0;
    for (int i = 0; i < n; i++) {
        const char* p = (const char*)iov[i].iov_base;
        size_t left = iov[i].iov_len;
        while (left > 0) {
            int w = ::write(fd, p, (unsigned)(left < (1u << 30) ? left : (1u << 30)));
            if (w <= 0) return done ? done : -1;
            p += w; left -= (size_t)w; done += w;
        }
    }
    return done;
}
// Windows cannot open directories, so directory descriptors are always -1 and callers use full paths.
static inline int openat(int, const char*, int, int = 0) { errno = ENOSYS; return -1; }
static inline int fstatat(int, const char*, struct stat*, int) { errno = ENOSYS; return -1; }
#else
#include <spawn.h>
#include <sys/mman.h>
#include <sys/uio.h>
#include <sys/wait.h>
extern char** environ;
#endif
#if defined(__APPLE__)
#include <mach-o/dyld.h>
#endif
#if defined(__FreeBSD__)
#include <sys/sysctl.h>
#endif

#if defined(__linux__) && defined(__x86_64__)
#define GPUCC_HOST_IS_TARGET 1  // the C library and tools of this machine fit the generated code
#else
#define GPUCC_HOST_IS_TARGET 0
#endif
#if defined(__linux__) && defined(__aarch64__)
#define GPUCC_HOST_IS_ARM 1     // the same for --target=aarch64-linux
#else
#define GPUCC_HOST_IS_ARM 0
#endif

namespace host_os {

inline long long mtime_sec(const struct stat& st) {
#if defined(__APPLE__)
    return st.st_mtimespec.tv_sec;
#else
    return (long long)st.st_mtime;
#endif
}
inline long long mtime_nsec(const struct stat& st) {
#if defined(__APPLE__)
    return st.st_mtimespec.tv_nsec;
#elif defined(_WIN32)
    (void)st;
    return 0;
#else
    return st.st_mtim.tv_nsec;
#endif
}

inline std::string exe_path() {
#if defined(_WIN32)
    char buf[4096];
    DWORD n = GetModuleFileNameA(nullptr, buf, sizeof(buf));
    return std::string(buf, n < sizeof(buf) ? n : 0);
#elif defined(__APPLE__)
    char buf[4096];
    uint32_t n = sizeof(buf);
    return _NSGetExecutablePath(buf, &n) == 0 ? std::string(buf) : std::string();
#elif defined(__FreeBSD__)
    char buf[4096];
    size_t n = sizeof(buf);
    int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1};
    return sysctl(mib, 4, buf, &n, nullptr, 0) == 0 ? std::string(buf) : std::string();
#else
    char buf[4096];
    ssize_t n = ::readlink("/proc/self/exe", buf, sizeof(buf));
    return std::string(buf, n > 0 ? (size_t)n : 0);
#endif
}

inline std::string temp_root() {
#if defined(_WIN32)
    char buf[1024];
    DWORD n = GetTempPathA(sizeof(buf), buf);
    std::string s(buf, n < sizeof(buf) ? n : 0);
    while (!s.empty() && (s.back() == '\\' || s.back() == '/')) s.pop_back();
    for (char& c : s) if (c == '\\') c = '/';
    return s.empty() ? "." : s;
#else
    const char* t = getenv("TMPDIR");
    std::string s = (t && t[0]) ? t : "/tmp";
    while (s.size() > 1 && s.back() == '/') s.pop_back();
    return s;
#endif
}

// A new directory with a name nobody can predict, which only this user can enter. Empty on failure.
inline std::string make_temp_dir() {
    std::string s = temp_root() + "/gpucc_link_XXXXXX";
#if defined(_WIN32)
    for (int tries = 0; tries < 100; tries++) {
        LARGE_INTEGER t;
        QueryPerformanceCounter(&t);
        char name[64];
        snprintf(name, sizeof(name), "/gpucc_link_%lx_%llx_%d", (unsigned long)GetCurrentProcessId(), (unsigned long long)t.QuadPart, tries);
        s = temp_root() + name;
        if (_mkdir(s.c_str()) == 0) return s;  // fails if it exists
    }
    return "";
#else
    return ::mkdtemp(&s[0]) ? s : "";
#endif
}

// A new file for `suffix`, created exclusively. Sets the path and returns the descriptor, or -1.
inline int make_temp_file(const char* dir, const char* suffix, std::string& path) {
#if defined(_WIN32)
    (void)dir;
    static unsigned long seq = 0;
    for (int tries = 0; tries < 100; tries++) {
        char name[96];
        snprintf(name, sizeof(name), "/gpucc_as_%lx_%lx_%lx%s", (unsigned long)GetCurrentProcessId(), (unsigned long)GetTickCount(), ++seq, suffix);
        path = temp_root() + name;
        int fd = ::open(path.c_str(), O_RDWR | O_CREAT | O_EXCL | O_BINARY, 0600);
        if (fd >= 0) return fd;
    }
    return -1;
#else
    path = std::string(dir) + "/gpucc_as_XXXXXX" + suffix;
    return ::mkostemps(&path[0], (int)strlen(suffix), O_CLOEXEC);
#endif
}

// Runs a program from PATH and waits for it. `input` goes to its standard input. Returns the exit code, or -1 if
// the program could not be started.
inline int run(const std::vector<std::string>& args, const std::string* input = nullptr) {
#if defined(_WIN32)
    std::string cmd;
    for (const std::string& a : args) {
        if (!cmd.empty()) cmd += ' ';
        if (!a.empty() && a.find_first_of(" \t\"") == std::string::npos) { cmd += a; continue; }
        cmd += '"';
        size_t slashes = 0;
        for (char c : a) {
            if (c == '\\') { slashes++; cmd += c; continue; }
            if (c == '"') cmd.append(slashes + 1, '\\');
            slashes = 0;
            cmd += c;
        }
        cmd.append(slashes, '\\');
        cmd += '"';
    }
    STARTUPINFOA si{};
    PROCESS_INFORMATION pi{};
    si.cb = sizeof(si);
    HANDLE rd = nullptr, wr = nullptr;
    if (input) {
        SECURITY_ATTRIBUTES sa{sizeof(sa), nullptr, TRUE};
        if (!CreatePipe(&rd, &wr, &sa, 0)) return -1;
        SetHandleInformation(wr, HANDLE_FLAG_INHERIT, 0);
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdInput = rd;
        si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
        si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
    }
    BOOL ok = CreateProcessA(nullptr, &cmd[0], nullptr, nullptr, input != nullptr, 0, nullptr, nullptr, &si, &pi);
    if (rd) CloseHandle(rd);
    if (!ok) { if (wr) CloseHandle(wr); return -1; }
    if (input) {
        size_t at = 0;
        DWORD n = 0;
        while (at < input->size() && WriteFile(wr, input->data() + at, (DWORD)std::min<size_t>(input->size() - at, 1u << 20), &n, nullptr) && n) at += n;
        CloseHandle(wr);
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 1;
    GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hProcess);
    CloseHandle(pi.hThread);
    return (int)code;
#else
    std::vector<char*> argv;
    for (const std::string& a : args) argv.push_back(const_cast<char*>(a.c_str()));
    argv.push_back(nullptr);
    int pfd[2] = {-1, -1};
    posix_spawn_file_actions_t fa;
    posix_spawn_file_actions_init(&fa);
    if (input) {
        if (::pipe(pfd) != 0) { posix_spawn_file_actions_destroy(&fa); return -1; }
        ::fcntl(pfd[0], F_SETFD, FD_CLOEXEC);
        ::fcntl(pfd[1], F_SETFD, FD_CLOEXEC);
        posix_spawn_file_actions_adddup2(&fa, pfd[0], STDIN_FILENO);
    }
    pid_t pid = -1;
    int rc = posix_spawnp(&pid, argv[0], &fa, nullptr, argv.data(), environ);
    posix_spawn_file_actions_destroy(&fa);
    if (input) ::close(pfd[0]);
    if (rc != 0) { if (input) ::close(pfd[1]); errno = rc; return -1; }
    if (input) {
        const char* p = input->data();
        size_t left = input->size();
        while (left > 0) {
            ssize_t w = ::write(pfd[1], p, left);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) break;
            p += w; left -= (size_t)w;
        }
        ::close(pfd[1]);
    }
    int status = 0;
    while (::waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    if (WIFEXITED(status)) return WEXITSTATUS(status) == 127 ? -1 : WEXITSTATUS(status);
    return 1;
#endif
}

// Programs for the target. GPUCC_CC and GPUCC_AS name others.
inline std::vector<std::string> tool(const char* env, std::vector<std::string> names) {
    const char* e = getenv(env);
    if (e && e[0]) names.insert(names.begin(), e);
    return names;
}
inline std::vector<std::string> linkers() {
#if GPUCC_HOST_IS_TARGET
    return tool("GPUCC_CC", {"cc", "gcc", "clang"});
#else
    return tool("GPUCC_CC", {"x86_64-linux-gnu-gcc", "x86_64-unknown-linux-gnu-gcc", "x86_64-linux-musl-gcc"});
#endif
}
inline std::vector<std::string> assemblers() {
#if GPUCC_HOST_IS_TARGET
    return tool("GPUCC_AS", {"as"});
#else
    return tool("GPUCC_AS", {"x86_64-linux-gnu-as", "x86_64-unknown-linux-gnu-as", "x86_64-linux-musl-as"});
#endif
}
// Runs the first of `names` that exists.
inline int run_first(const std::vector<std::string>& names, std::vector<std::string> args, const std::string* input = nullptr) {
    args.insert(args.begin(), "");
    for (const std::string& n : names) {
        args[0] = n;
        int rc = run(args, input);
        if (rc != -1) return rc;
    }
    return -1;
}

}  // namespace host_os

// ---------------------------------------------------------------- files inside the executable
// The compiler's own headers, C library headers for hosts that have none for the target, and device code.
// Written by portable/tools/embed.c; without it the table is empty and the headers come from the disk.
struct gpucc_embedded_file { const char* name; const unsigned char* data; size_t size; };
#if defined(GPUCC_EMBEDDED)
extern "C" const struct gpucc_embedded_file gpucc_embedded[];
extern "C" const size_t gpucc_embedded_count;
#endif

namespace embedded {
static constexpr const char* ROOT = "<gpucc>";  // paths of embedded files start with this

// Sorted by name. Returns nullptr if there is no such file.
inline const gpucc_embedded_file* find(const char* name) {
#if defined(GPUCC_EMBEDDED)
    size_t lo = 0, hi = gpucc_embedded_count;
    while (lo < hi) {
        size_t mid = (lo + hi) / 2;
        int c = strcmp(gpucc_embedded[mid].name, name);
        if (c == 0) return &gpucc_embedded[mid];
        if (c < 0) lo = mid + 1; else hi = mid;
    }
#else
    (void)name;
#endif
    return nullptr;
}
inline bool is_path(const std::string& p) { return p.compare(0, strlen(ROOT), ROOT) == 0 && p.size() > strlen(ROOT); }
inline const gpucc_embedded_file* find_path(const std::string& p) { return is_path(p) ? find(p.c_str() + strlen(ROOT) + 1) : nullptr; }
// The C library inside this executable, in the form of a --sysroot, or "" if there is none
inline std::string libc() { return find("libc/include/stdio.h") && find("libc/lib/libc.a") ? std::string(ROOT) + "/libc" : ""; }
}  // namespace embedded
