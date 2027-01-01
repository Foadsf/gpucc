// The linker: ELF objects and archives become a static program for x86-64 Linux, without any other tool.
// It needs no header of the system, so it links on every host. Order of work: read the files and settle which definition
// of each name counts, give the sections their place in the output, find out what needs a table entry, compute the
// addresses, copy, and fill in the relocations. There is no dynamic linking, and all code stays at a fixed address.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <functional>
#include <filesystem>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#include <sys/stat.h>

namespace linker {

// ---------------------------------------------------------------- the file format
struct Ehdr { unsigned char ident[16]; uint16_t type, machine; uint32_t version; uint64_t entry, phoff, shoff; uint32_t flags; uint16_t ehsize, phentsize, phnum, shentsize, shnum, shstrndx; };
struct Shdr { uint32_t name, type; uint64_t flags, addr, offset, size; uint32_t link, info; uint64_t align, entsize; };
struct Phdr { uint32_t type, flags; uint64_t offset, vaddr, paddr, filesz, memsz, align; };
struct ElfSym { uint32_t name; uint8_t info, other; uint16_t shndx; uint64_t value, size; };
struct Rela { uint64_t offset, info; int64_t addend; };

enum : uint32_t { SHT_PROGBITS = 1, SHT_SYMTAB = 2, SHT_STRTAB = 3, SHT_RELA = 4, SHT_NOTE = 7, SHT_NOBITS = 8, SHT_REL = 9, SHT_INIT_ARRAY = 14, SHT_FINI_ARRAY = 15, SHT_PREINIT_ARRAY = 16, SHT_GROUP = 17, SHT_SYMTAB_SHNDX = 18, SHT_UNWIND = 0x70000001 };
enum : uint64_t { SHF_WRITE = 1, SHF_ALLOC = 2, SHF_EXEC = 4, SHF_TLS = 0x400, SHF_COMPRESSED = 0x800 };
enum : uint32_t { SHN_UNDEF = 0, SHN_ABS = 0xfff1, SHN_COMMON = 0xfff2, SHN_XINDEX = 0xffff };
enum : uint8_t { STB_LOCAL = 0, STB_WEAK = 2, STT_FUNC = 2, STT_SECTION = 3, STT_FILE = 4, STT_TLS = 6, STT_IFUNC = 10 };
enum : uint32_t { PT_LOAD = 1, PT_NOTE = 4, PT_TLS = 7, PT_EH_FRAME = 0x6474e550, PT_STACK = 0x6474e551, PT_RELRO = 0x6474e552 };
enum : uint32_t {
    R_NONE = 0, R_64 = 1, R_PC32 = 2, R_GOT32 = 3, R_PLT32 = 4, R_GOTPCREL = 9, R_32 = 10, R_32S = 11, R_16 = 12, R_PC16 = 13, R_8 = 14, R_PC8 = 15,
    R_DTPOFF64 = 17, R_TPOFF64 = 18, R_TLSGD = 19, R_TLSLD = 20, R_DTPOFF32 = 21, R_GOTTPOFF = 22, R_TPOFF32 = 23, R_PC64 = 24, R_GOTOFF64 = 25,
    R_GOTPC32 = 26, R_GOT64 = 27, R_GOTPCREL64 = 28, R_GOTPC64 = 29, R_PLTOFF64 = 31, R_SIZE32 = 32, R_SIZE64 = 33, R_TLSDESC = 34, R_TLSDESC_CALL = 35,
    R_IRELATIVE = 37, R_GOTPCRELX = 41, R_REX_GOTPCRELX = 42
};

static constexpr uint64_t BASE = 0x400000, PAGE = 4096;

template <class T> inline T get(const char* p) { T v; memcpy(&v, p, sizeof(T)); return v; }
template <class T> inline void put(char* p, T v) { memcpy(p, &v, sizeof(T)); }
inline uint64_t round_up(uint64_t v, uint64_t a) { return a > 1 ? (v + a - 1) / a * a : v; }
inline bool begins(std::string_view s, std::string_view with) { return s.size() >= with.size() && s.substr(0, with.size()) == with; }

// ---------------------------------------------------------------- what is linked
struct File;
struct Archive;
struct Out;

// S_MADE: the linker itself gives the address, as for _end. S_LAZY: an archive has it, and nobody has asked yet.
enum Kind : uint8_t { S_UNDEF, S_LAZY, S_WEAK, S_COMMON, S_STRONG, S_MADE };

struct Symbol {
    std::string_view name;
    File*       file = nullptr;      // that defines it
    uint32_t    sec = 0;             // there
    uint64_t    value = 0, size = 0; // S_COMMON: value is the alignment
    Kind        kind = S_UNDEF;
    uint8_t     type = 0;
    bool        wanted = false, warned = false;
    int32_t     got = -1, got_tls = -1, plt = -1;
    Archive*    archive = nullptr;   // S_LAZY
    uint64_t    member = 0;
    std::string_view warning;        // to show when a program uses it
};

struct Piece { uint32_t in, size; int64_t out; uint32_t cie; bool is_cie; };   // of .eh_frame; out < 0: left out

struct Section {
    std::string_view name;
    uint32_t    type = 0, nrels = 0;
    uint64_t    flags = 0, align = 1, size = 0, off = 0;
    const char* data = nullptr;
    const char* rels = nullptr;
    bool        live = false, eh = false;
    Out*        out = nullptr;
    std::vector<Piece> pieces;
};

struct File {
    std::string          name;
    std::string_view     data;
    std::vector<Section> secs;
    std::vector<Symbol>  locals;
    std::vector<Symbol*> syms;
    std::vector<bool>    weak;   // how this file refers to the symbol
};

struct Archive {
    std::string      path;
    std::string_view data, long_names;
    bool             thin = false;
    std::unordered_set<uint64_t> taken;
};

struct Out {
    std::string name;
    uint32_t    type = SHT_PROGBITS, link = 0, info = 0, index = 0;
    uint64_t    flags = 0, align = 1, entsize = 0, addr = 0, off = 0, size = 0;
    int         rank = 0;
    std::vector<Section*> in;
    std::string made;   // content that the linker writes
};

struct Job {
    std::vector<std::string> args;   // objects, archives, -l, -L and -Wl, options, in the order of the command line
    std::unordered_map<std::string, std::string> sources;   // object: the file that it was made from, for messages
    std::string out, sysroot;
    bool cxx = false, openmp = false;
    std::function<std::vector<std::string>(const std::vector<std::string>&)> support;   // compiles files of include/support; no object if that failed
};

// The file in include/support that has a function or an object, or null
static inline const char* support_for(std::string_view n) {
    for (const char* a : {"__udivti3", "__umodti3", "__divti3", "__modti3", "__floattidf", "__floattisf", "__floatuntidf", "__floatuntisf",
                          "__fixdfti", "__fixsfti", "__fixunsdfti", "__fixunssfti", "__muldc3", "__mulsc3", "__divdc3", "__divsc3"}) if (n == a) return "arith.c";
    for (const char* a : {"_Unwind_", "__gpucc_eh_", "__gcc_personality_v0"}) if (begins(n, a)) return "unwind.c";
    for (const char* a : {"_ZTVN10__cxxabiv1", "_ZTISt", "_ZTVSt", "_ZTSSt", "_ZNSt", "_ZNKSt", "_ZSt", "_Zn", "_Zd", "__cxa_", "__gxx_personality_v0", "__dynamic_cast"}) if (begins(n, a)) return "cxx.cpp";
    if (begins(n, "GOMP_") || begins(n, "omp_")) return "openmp.c";
    return begins(n, "_ZTI") || begins(n, "_ZTS") ? "types.c" : nullptr;
}

// The link options that a static link by gpucc understands; anything else is work for another linker.
inline bool knows(const std::string& a) {
    static const char* const WHOLE[] = {"-static", "-pthread", "-no-pie", "-s", "-nostdlib", "-nostartfiles", "-nodefaultlibs", "-nostdlib++", "-fopenmp", "-rdynamic"};
    static const char* const SUB[] = {"--whole-archive", "--no-whole-archive", "--start-group", "--end-group", "-(", "-)", "--as-needed", "--no-as-needed",
                                      "--eh-frame-hdr", "-s", "--strip-all", "-static", "-O1", "-O2"};
    static const char* const Z[] = {"muldefs", "noexecstack", "relro", "now", "norelro"};
    for (const char* w : WHOLE) if (a == w) return true;
    if (begins(a, "-l") || begins(a, "-L")) return a.size() > 2;
    if (!begins(a, "-Wl,")) return false;
    size_t at = 4;
    std::string before;
    while (at <= a.size()) {
        size_t end = a.find(',', at);
        if (end == std::string::npos) end = a.size();
        const std::string o = a.substr(at, end - at);
        at = end + 1;
        bool ok = false;
        if (before == "-z") { for (const char* z : Z) ok |= o == z; ok |= begins(o, "stack-size="); }
        else if (before == "-e") ok = !o.empty();
        else { for (const char* s : SUB) ok |= o == s; ok |= o == "-z" || o == "-e" || begins(o, "--entry="); }
        if (!ok) return false;
        before = before.empty() && (o == "-z" || o == "-e") ? o : "";
    }
    return before.empty();
}

struct Linker {
    const Job& job;
    std::vector<std::unique_ptr<std::string>> contents;
    std::vector<std::unique_ptr<File>>    files;
    std::vector<std::unique_ptr<Archive>> archives;
    std::unordered_map<std::string, bool> opened;
    std::deque<Symbol> pool;
    std::unordered_map<std::string_view, Symbol*> names;
    std::unordered_map<std::string_view, bool> groups;
    struct Wanted { Archive* archive; uint64_t member; Symbol* why; };
    std::deque<Wanted> queue;
    std::vector<std::unique_ptr<Out>> outs;
    std::vector<Out*> shown;                           // in the order of the output, without the empty ones
    std::unordered_map<std::string, Out*> by_name;
    std::vector<std::string> dirs;
    std::string entry = "_start";
    std::vector<Symbol*> got, plts;                    // got: also with the offset from the thread pointer, see got_tls
    std::vector<bool>    got_is_tls;
    Out *o_got = nullptr, *o_plt = nullptr, *o_rela = nullptr, *o_eh = nullptr, *o_hdr = nullptr, *o_tdata = nullptr, *o_tbss = nullptr;
    uint64_t tls_start = 0, tls_size = 0, tls_align = 1, stack_size = 0, relro_start = 0, relro_end = 0, file_size = 0;
    size_t   nfdes = 0;
    bool     whole = false, many_defs = false, strip = false, uses_got = false, exec_stack = false, relro = true;
    int      nerrors = 0;

    explicit Linker(const Job& j) : job(j) {}

    void error(const std::string& s) {
        nerrors++;
        if (nerrors <= 20) fprintf(stderr, "gpucc: %s\n", s.c_str());
        else if (nerrors == 21) fprintf(stderr, "gpucc: more errors of the linker are not shown\n");
    }

    // ------------------------------------------------------------ files
    bool read(const std::string& path, std::string_view& to) {
        if (const gpucc_embedded_file* e = embedded::find_path(path)) { to = std::string_view((const char*)e->data, e->size); return true; }
        FILE* f = fopen(path.c_str(), "rb");
        if (!f) return false;
        std::unique_ptr<std::string> s(new std::string);
        fseek(f, 0, SEEK_END);
        const long n = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (n < 0) { fclose(f); return false; }
        s->resize((size_t)n);
        const bool ok = !n || fread(&(*s)[0], 1, (size_t)n, f) == (size_t)n;
        fclose(f);
        if (!ok) return false;
        contents.push_back(std::move(s));
        to = *contents.back();
        return true;
    }

    static bool exists(const std::string& p) {
        struct stat st;
        return embedded::is_path(p) ? embedded::find_path(p) != nullptr : stat(p.c_str(), &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG;
    }

    std::string find_library(const std::string& name) {   // what follows -l
        const std::string file = name[0] == ':' ? name.substr(1) : "lib" + name + ".a";
        for (const std::string& d : dirs) if (exists(d + "/" + file)) return d + "/" + file;
        return "";
    }

    void library(const std::string& name, bool needed) {
        const std::string p = find_library(name);
        if (!p.empty()) add(p);
        else if (needed) error("there is no static library for -l" + name);
    }

    // An object, an archive, or a text in the language of linker scripts, as glibc's libm.a is one.
    void add(const std::string& path) {
        if (opened.count(path) && !whole) return;
        std::string_view d;
        if (!read(path, d)) { error("cannot read " + path); return; }
        if (begins(d, "\177ELF")) { object(path, d); drain(); return; }
        opened[path] = true;
        if (begins(d, "!<arch>\n") || begins(d, "!<thin>\n")) { archive(path, d); drain(); return; }
        if (begins(d, "BC\xC0\xDE")) { error(path + " has code for link-time optimization by LLVM, not for a processor"); return; }
        script(path, d);
    }

    void script(const std::string& path, std::string_view d) {
        size_t i = 0;
        std::string word;
        bool files_here = false;
        auto next = [&]() {
            word.clear();
            while (i < d.size()) {
                const char c = d[i];
                if (c == '/' && i + 1 < d.size() && d[i + 1] == '*') { i = d.find("*/", i); if (i == std::string_view::npos) i = d.size(); else i += 2; continue; }
                if (c == ' ' || c == '\n' || c == '\t' || c == '\r' || c == ',' || c == ';') { i++; continue; }
                if (c == '(' || c == ')') { word = std::string(1, c); i++; return true; }
                if ((unsigned char)c < 32 || (unsigned char)c > 126) return false;
                while (i < d.size() && !strchr(" \n\t\r,;()", d[i])) word += d[i++];
                return true;
            }
            return false;
        };
        bool known = false;
        while (next()) {
            if (word == "GROUP" || word == "INPUT") { files_here = known = true; }
            else if (word == "OUTPUT_FORMAT") { while (next() && word != ")") {} }
            else if (word == "(" || word == "AS_NEEDED" || word == ")") {}
            else if (files_here) {
                if (begins(word, "-l")) library(word.substr(2), true);
                else if (word[0] == '/') add(exists(job.sysroot + word) ? job.sysroot + word : word);
                else {
                    std::string p = path.substr(0, path.find_last_of('/') + 1) + word;
                    if (!exists(p)) p = find_library(":" + word);
                    if (p.empty()) error(path + " needs a file that is not there: " + word); else add(p);
                }
            } else break;
        }
        if (!known || i < d.size()) error("this is no object file, archive or list of them: " + path);
    }

    static uint64_t decimal(std::string_view s) { uint64_t v = 0; for (char c : s) { if (c < '0' || c > '9') break; v = v * 10 + (uint64_t)(c - '0'); } return v; }

    struct Member { std::string name; std::string_view data; uint64_t next; bool special, ok; };
    Member member_at(Archive& a, uint64_t at) {
        Member m{"", {}, 0, false, false};
        if (at + 60 > a.data.size()) return m;
        std::string_view h = a.data.substr(at, 60);
        uint64_t size = decimal(h.substr(48, 10));
        std::string_view n = h.substr(0, 16);
        while (!n.empty() && n.back() == ' ') n.remove_suffix(1);
        m.special = n == "/" || n == "//" || n == "/SYM64/";
        if (!m.special && n.size() > 1 && n[0] == '/') {
            const uint64_t o = decimal(n.substr(1));
            n = o < a.long_names.size() ? a.long_names.substr(o) : std::string_view();
            n = n.substr(0, n.find('\n'));
        }
        if (!m.special && !n.empty() && n.back() == '/') n.remove_suffix(1);
        m.name = std::string(n);
        uint64_t from = at + 60;
        if (a.thin && !m.special) {
            const std::string p = n[0] == '/' ? m.name : a.path.substr(0, a.path.find_last_of('/') + 1) + m.name;
            if (!read(p, m.data)) { error("cannot read " + p + ", which " + a.path + " names"); return m; }
            m.next = from;
            m.ok = true;
            return m;
        }
        if (size > a.data.size() - from) return m;
        if (begins(h, "#1/")) {   // the way of BSD: the name comes first
            const uint64_t k = decimal(h.substr(3, 13));
            if (k > size) return m;
            m.name = std::string(a.data.substr(from, k));
            m.name = m.name.c_str();
            from += k; size -= k;
            m.special = begins(m.name, "__.SYMDEF");
        }
        m.data = a.data.substr(from, size);
        m.next = from + size + ((from + size) & 1);
        m.ok = true;
        return m;
    }

    void archive(const std::string& path, std::string_view d) {
        archives.emplace_back(new Archive);
        Archive& a = *archives.back();
        a.path = path; a.data = d; a.thin = d[2] == 't';
        std::string_view index;
        bool wide = false, indexed = false;
        uint64_t at = 8;
        while (at + 60 <= d.size()) {   // the index and the long names come first
            const std::string_view n = d.substr(at, 16);
            if (n[0] != '/' || (n[1] >= '0' && n[1] <= '9')) break;
            Member m = member_at(a, at);
            if (!m.ok) { error(path + " is damaged"); return; }
            if (m.name == "//") a.long_names = m.data; else { index = m.data; wide = m.name == "/SYM64/"; indexed = true; }
            at = m.next;
        }
        if (whole || !indexed) {
            for (; at < d.size();) {
                Member m = member_at(a, at);
                if (!m.ok) { error(path + " is damaged"); return; }
                if (!m.special) {
                    if (whole) queue.push_back({&a, at, nullptr});
                    else offer_symbols(a, at, m.data);
                }
                at = m.next;
            }
            return;
        }
        const size_t w = wide ? 8 : 4;
        auto big = [&](size_t o) { uint64_t v = 0; for (size_t k = 0; k < w; k++) v = v << 8 | (unsigned char)index[o + k]; return v; };
        if (index.size() < w) return;
        const uint64_t n = big(0);
        if (n > index.size() / w) { error(path + " is damaged"); return; }
        size_t s = w + n * w;
        for (uint64_t k = 0; k < n && s < index.size(); k++) {
            const size_t e = std::min(index.find('\0', s), index.size());
            offer(a, big(w + k * w), index.substr(s, e - s));
            s = e + 1;
        }
    }

    // For an archive without an index: the names that a member defines.
    void offer_symbols(Archive& a, uint64_t at, std::string_view d) {
        if (d.size() < sizeof(Ehdr) || !begins(d, "\177ELF")) return;
        const Ehdr h = get<Ehdr>(d.data());
        for (uint32_t i = 0; i < h.shnum && h.shoff + (i + 1) * sizeof(Shdr) <= d.size(); i++) {
            const Shdr s = get<Shdr>(d.data() + h.shoff + i * sizeof(Shdr));
            if (s.type != SHT_SYMTAB || s.offset + s.size > d.size() || h.shoff + (s.link + 1ull) * sizeof(Shdr) > d.size()) continue;
            const Shdr t = get<Shdr>(d.data() + h.shoff + s.link * sizeof(Shdr));
            if (t.offset + t.size > d.size()) continue;
            const std::string_view str = d.substr(t.offset, t.size);
            for (uint64_t k = s.info; k < s.size / sizeof(ElfSym); k++) {
                const ElfSym y = get<ElfSym>(d.data() + s.offset + k * sizeof(ElfSym));
                if (y.shndx == SHN_UNDEF || y.name >= str.size()) continue;
                const std::string_view n = str.substr(y.name);
                offer(a, at, n.substr(0, n.find('\0')));
            }
        }
    }

    void offer(Archive& a, uint64_t member, std::string_view name) {
        Symbol* s = symbol(name);
        if (s->kind != S_UNDEF) return;
        if (s->wanted) queue.push_back({&a, member, s});
        s->kind = S_LAZY; s->archive = &a; s->member = member;
    }

    void drain() {
        while (!queue.empty()) {
            const Wanted w = queue.front();
            queue.pop_front();
            // a file that came in the meantime may have defined it
            if ((w.why && w.why->kind >= S_WEAK) || !w.archive->taken.insert(w.member).second) continue;
            Member m = member_at(*w.archive, w.member);
            if (!m.ok) { error(w.archive->path + " is damaged"); return; }
            object(w.archive->path + "(" + m.name + ")", m.data);
        }
    }

    // ------------------------------------------------------------ names
    Symbol* symbol(std::string_view n) {
        Symbol*& s = names[n];
        if (!s) { pool.emplace_back(); s = &pool.back(); s->name = n; }
        return s;
    }

    void want(Symbol* s) {
        s->wanted = true;
        if (s->kind == S_LAZY) {
            queue.push_back({s->archive, s->member, s});
        }
    }

    void define(Symbol* s, Kind k, File* f, uint32_t sec, const ElfSym& e) {
        if (s->kind >= S_WEAK) {
            if (s->kind == S_COMMON && k == S_COMMON) {
                s->value = std::max(s->value, e.value);
                if (e.size > s->size) { s->size = e.size; s->file = f; }
                return;
            }
            if (s->kind == S_STRONG && k == S_STRONG) {
                if (!many_defs) error("'" + std::string(s->name) + "' is defined twice: in " + s->file->name + " and in " + f->name);
                return;
            }
            if (k <= s->kind) return;
        }
        s->kind = k; s->file = f; s->sec = sec; s->value = e.value; s->size = e.size; s->type = e.info & 15;
    }

    void object(const std::string& name, std::string_view d) {
        files.emplace_back(new File);
        File& f = *files.back();
        const auto src = job.sources.find(name);
        f.name = src == job.sources.end() ? name : src->second; f.data = d;
        const char* why = read_object(f);
        if (why) { error(name + ": " + why); f.secs.clear(); f.syms.clear(); f.locals.clear(); }
    }

    const char* read_object(File& f) {
        const char* const DAMAGED = "this object file is damaged";
        const std::string_view d = f.data;
        if (begins(d, "BC\xC0\xDE")) return "code for link-time optimization by LLVM, not for a processor";
        if (d.size() < sizeof(Ehdr) || !begins(d, "\177ELF")) return "this is no object file";
        const Ehdr h = get<Ehdr>(d.data());
        if (h.ident[4] != 2 || h.ident[5] != 1 || h.machine != 62) return "this object file is for another processor, not for x86-64";
        if (h.type == 3) return "a shared library cannot be part of a static program";
        if (h.type != 1) return "this is no object file";
        if (h.shoff > d.size() || d.size() - h.shoff < sizeof(Shdr) || h.shentsize != sizeof(Shdr)) return DAMAGED;
        const Shdr zero = get<Shdr>(d.data() + h.shoff);
        const uint64_t n = h.shnum ? h.shnum : zero.size;
        const uint32_t strs = h.shstrndx == SHN_XINDEX ? zero.link : h.shstrndx;
        if (n > (d.size() - h.shoff) / sizeof(Shdr) || strs >= n) return DAMAGED;
        std::vector<Shdr> sh(n);
        memcpy(sh.data(), d.data() + h.shoff, n * sizeof(Shdr));
        for (const Shdr& s : sh) if (s.type != SHT_NOBITS && (s.offset > d.size() || s.size > d.size() - s.offset)) return DAMAGED;
        auto text = [&](const Shdr& table, uint32_t o) {
            if (o >= table.size) return std::string_view();
            const std::string_view t = d.substr(table.offset + o, table.size - o);
            return t.substr(0, t.find('\0'));
        };
        f.secs.resize(n);
        const Shdr *st = nullptr, *xs = nullptr;
        for (uint64_t i = 1; i < n; i++) {
            Section& s = f.secs[i];
            s.name = text(sh[strs], sh[i].name);
            s.type = sh[i].type; s.flags = sh[i].flags; s.size = sh[i].size; s.align = sh[i].align ? sh[i].align : 1;
            if (s.align & (s.align - 1)) return DAMAGED;
            s.data = s.type == SHT_NOBITS ? nullptr : d.data() + sh[i].offset;
            if (s.type == SHT_SYMTAB) st = &sh[i];
            else if (s.type == SHT_SYMTAB_SHNDX) xs = &sh[i];
            else if (s.type == SHT_REL) return "relocations without addends are not in use for x86-64";
            else if (s.name == ".note.GNU-stack") exec_stack |= (s.flags & SHF_EXEC) != 0;
            else s.live = keeps(s);
        }
        for (uint64_t i = 1; i < n; i++) if (sh[i].type == SHT_RELA) {
            if (sh[i].info >= n || sh[i].size % sizeof(Rela)) return DAMAGED;
            Section& to = f.secs[sh[i].info];
            to.rels = d.data() + sh[i].offset; to.nrels = (uint32_t)(sh[i].size / sizeof(Rela));
            if (to.live && to.type == SHT_NOBITS && to.nrels) return DAMAGED;
        }
        if (!st) return nullptr;   // crtn.o is only code
        if (st->link >= n || st->size % sizeof(ElfSym) || st->info > st->size / sizeof(ElfSym)) return DAMAGED;
        const Shdr& str = sh[st->link];
        const uint32_t count = (uint32_t)(st->size / sizeof(ElfSym));
        auto sym = [&](uint32_t i) { return get<ElfSym>(d.data() + st->offset + i * sizeof(ElfSym)); };
        // of equal inline functions, the first counts
        for (uint64_t i = 1; i < n; i++) if (sh[i].type == SHT_GROUP) {
            const Shdr& g = sh[i];
            if (g.info >= count || g.size < 4 || g.size % 4) return DAMAGED;
            const ElfSym y = sym(g.info);
            std::string_view sig = text(str, y.name);
            if ((y.info & 15) == STT_SECTION && y.shndx < n) sig = f.secs[y.shndx].name;
            const char* p = d.data() + g.offset;
            if ((get<uint32_t>(p) & 1) && !groups.emplace(sig, true).second)
                for (uint64_t k = 4; k < g.size; k += 4) { const uint32_t m = get<uint32_t>(p + k); if (m >= n) return DAMAGED; f.secs[m].live = false; }
        }
        for (uint64_t i = 1; i < n; i++) if (f.secs[i].live && begins(f.secs[i].name, ".gnu.linkonce.") && !groups.emplace(f.secs[i].name, true).second) f.secs[i].live = false;

        f.syms.resize(count); f.weak.resize(count);
        f.locals.resize(st->info ? st->info : 1);
        for (uint32_t i = 0; i < count; i++) {
            const ElfSym y = sym(i);
            uint32_t sec = y.shndx;
            if (sec == SHN_XINDEX) { if (!xs || (i + 1ull) * 4 > xs->size) return DAMAGED; sec = get<uint32_t>(d.data() + xs->offset + i * 4); }
            else if (sec >= 0xff00 && sec != SHN_ABS && sec != SHN_COMMON) return "a symbol in a kind of section that gpucc does not know";
            const bool in_section = sec != SHN_UNDEF && y.shndx != SHN_ABS && y.shndx != SHN_COMMON;
            if (in_section && sec >= n) return DAMAGED;
            const std::string_view name = text(str, y.name);
            if (i < st->info) {
                Symbol& s = f.locals[i];
                s.name = name; s.file = &f; s.sec = sec; s.value = y.value; s.size = y.size; s.type = y.info & 15;
                s.kind = sec == SHN_UNDEF ? S_UNDEF : S_STRONG;
                f.syms[i] = &s;
                continue;
            }
            if (name == "__gnu_lto_slim") return "code for link-time optimization by gcc, not for a processor; compile it without -flto";
            Symbol* s = symbol(name);
            f.syms[i] = s;
            f.weak[i] = y.info >> 4 == STB_WEAK;
            if (sec == SHN_UNDEF) { if (!f.weak[i]) want(s); }
            else if (y.shndx == SHN_COMMON) define(s, S_COMMON, &f, 0, y);
            else if (in_section && !f.secs[sec].live) { if (!f.secs[sec].name.empty() && s->kind < S_WEAK) s->wanted = true; }
            else define(s, f.weak[i] ? S_WEAK : S_STRONG, &f, sec, y);
        }
        for (Section& s : f.secs) if (begins(s.name, ".gnu.warning.") && s.data) symbol(s.name.substr(13))->warning = std::string_view(s.data, s.size);
        return nullptr;
    }

    // Is this section part of the program? Tables of debuggers stay, notes for other linkers go.
    static bool keeps(const Section& s) {
        if (s.type == SHT_STRTAB || s.type == SHT_RELA || s.type == SHT_GROUP || s.name.empty()) return false;
        if (s.flags & SHF_ALLOC) return s.name != ".note.gnu.property" && (s.size || s.type != SHT_NOTE);
        return begins(s.name, ".debug_") && !(s.flags & SHF_COMPRESSED);
    }

    // ------------------------------------------------------------ sections of the output
    static std::string out_name(const Section& s) {
        static const char* const KINDS[] = {".text", ".rodata", ".data.rel.ro", ".data", ".bss", ".tdata", ".tbss", ".init_array", ".fini_array", ".preinit_array", ".gcc_except_table"};
        for (const char* k : KINDS) { const size_t n = strlen(k); if (begins(s.name, k) && (s.name.size() == n || s.name[n] == '.')) return k; }
        static const char* const ONCE[][2] = {{".gnu.linkonce.t.", ".text"}, {".gnu.linkonce.r.", ".rodata"}, {".gnu.linkonce.d.", ".data"}, {".gnu.linkonce.b.", ".bss"}};
        for (const auto& o : ONCE) if (begins(s.name, o[0])) return o[1];
        return std::string(s.name);
    }

    Out* out(const std::string& name, uint32_t type, uint64_t flags, uint64_t align) {
        Out*& o = by_name[name];
        if (!o) { outs.emplace_back(new Out); o = outs.back().get(); o->name = name; o->type = type; }
        if (o->type == SHT_NOBITS) o->type = type;
        o->flags |= flags & (SHF_WRITE | SHF_ALLOC | SHF_EXEC | SHF_TLS);
        o->align = std::max(o->align, align);
        return o;
    }

    static uint32_t priority(std::string_view name) {   // .init_array.101 runs before .init_array
        const size_t dot = name.find_last_of('.');
        return dot == 0 || dot == std::string_view::npos ? 65536 : (uint32_t)decimal(name.substr(dot + 1));
    }

    void place_sections() {
        // tentative definitions of C become one more section of zeros
        std::vector<Symbol*> common;
        for (Symbol& s : pool) if (s.kind == S_COMMON) common.push_back(&s);
        if (!common.empty()) {
            files.emplace_back(new File);
            File& f = *files.back();
            f.name = "common"; f.secs.resize(2);
            Section& c = f.secs[1];
            c.name = ".bss"; c.type = SHT_NOBITS; c.flags = SHF_ALLOC | SHF_WRITE; c.live = true;
            for (Symbol* s : common) {
                const uint64_t a = s->value ? s->value : 1;
                c.align = std::max(c.align, a);
                c.size = round_up(c.size, a);
                s->kind = S_STRONG; s->file = &f; s->sec = 1; s->value = c.size;
                c.size += s->size;
            }
        }
        for (auto& f : files) for (Section& s : f->secs) if (s.live) {
            if (begins(s.name, ".ctors") || begins(s.name, ".dtors")) { if (s.size) error(f->name + ": constructors in " + std::string(s.name) + ", as only very old compilers write them"); continue; }
            s.eh = s.name == ".eh_frame";
            s.out = out(out_name(s), s.type == SHT_UNWIND ? (uint32_t)SHT_PROGBITS : s.type, s.flags, s.align);
            s.out->in.push_back(&s);
        }
        for (const char* n : {".init_array", ".fini_array", ".preinit_array"}) {
            auto it = by_name.find(n);
            if (it == by_name.end()) continue;
            it->second->type = n[1] == 'i' ? SHT_INIT_ARRAY : n[1] == 'f' ? SHT_FINI_ARRAY : SHT_PREINIT_ARRAY;
            std::stable_sort(it->second->in.begin(), it->second->in.end(), [](const Section* a, const Section* b) { return priority(a->name) < priority(b->name); });
        }
        auto find = [&](const char* n) { auto it = by_name.find(n); return it == by_name.end() ? nullptr : it->second; };
        o_eh = find(".eh_frame"); o_tdata = find(".tdata"); o_tbss = find(".tbss");
    }

    // ------------------------------------------------------------ the tables for exceptions
    // They describe each function. What belongs to functions that are not in the program has to go.
    void read_eh_frames() {
        if (!o_eh) return;
        for (auto& f : files) for (Section& s : f->secs) if (s.eh) {
            uint32_t r = 0;
            std::vector<uint32_t> order(s.nrels);
            for (uint32_t i = 0; i < s.nrels; i++) order[i] = i;
            std::stable_sort(order.begin(), order.end(), [&](uint32_t a, uint32_t b) { return rel(s, a).offset < rel(s, b).offset; });
            for (uint64_t at = 0; at + 4 <= s.size;) {
                const uint32_t n = get<uint32_t>(s.data + at);
                if (n == 0) { at += 4; continue; }   // an end mark; the output gets its own
                if (n > s.size - at - 4 || n < 4) { error(f->name + ": the table for exceptions is damaged"); break; }
                const uint32_t id = get<uint32_t>(s.data + at + 4);
                Piece p{(uint32_t)at, n + 4, 0, 0, id == 0};
                if (id) {
                    if (id > at + 4) { error(f->name + ": the table for exceptions is damaged"); break; }
                    p.cie = (uint32_t)(at + 4 - id);
                    while (r < s.nrels && rel(s, order[r]).offset < at + 8) r++;
                    if (r < s.nrels && rel(s, order[r]).offset == at + 8) {
                        const Symbol* y = target(*f, rel(s, order[r]));
                        if (!y || y->kind < S_WEAK || dead(*y)) p.out = -1;
                    } else p.out = -1;
                }
                if (p.out == 0 && id) nfdes++;
                s.pieces.push_back(p);
                at += n + 4;
            }
        }
    }

    static const Rela rel(const Section& s, uint32_t i) { return get<Rela>(s.rels + (size_t)i * sizeof(Rela)); }
    static Symbol* target(File& f, const Rela& r) { const uint64_t i = r.info >> 32; return i < f.syms.size() ? f.syms[i] : nullptr; }
    static bool dead(const Symbol& y) { return y.kind != S_MADE && y.file && y.sec != SHN_ABS && y.sec < y.file->secs.size() && !y.file->secs[y.sec].out; }
    static const Piece* piece(const Section& s, uint64_t off) {
        size_t lo = 0, hi = s.pieces.size();
        while (lo < hi) { const size_t m = (lo + hi) / 2; if (s.pieces[m].in <= off) lo = m + 1; else hi = m; }
        return lo ? &s.pieces[lo - 1] : nullptr;
    }

    // ------------------------------------------------------------ what needs an entry in a table
    static bool is_mov(const char* loc) { return (unsigned char)loc[-2] == 0x8b; }
    // mov, call and jmp through the table can use the address itself: nothing moves in a static program
    static bool direct(const Symbol& y, uint32_t type, const char* loc, uint64_t at) {
        if (type == R_GOTPCREL || at < 2 || (y.kind >= S_WEAK && y.sec == SHN_ABS && y.kind != S_MADE)) return false;
        const unsigned char op = (unsigned char)loc[-2], rm = (unsigned char)loc[-1];
        return op == 0x8b || (op == 0xff && (rm == 0x15 || rm == 0x25) && type == R_GOTPCRELX);
    }
    // mov or add of the distance from the thread pointer
    static bool direct_tls(const char* loc, uint64_t at) {
        return at >= 3 && ((unsigned char)loc[-3] & 0xfb) == 0x48 && ((unsigned char)loc[-2] == 0x8b || (unsigned char)loc[-2] == 0x03) && (loc[-1] & 0xc7) == 5;
    }

    void needs_got(Symbol* y, bool tls) {
        int32_t& slot = tls ? y->got_tls : y->got;
        if (slot >= 0) return;
        slot = (int32_t)got.size();
        got.push_back(y); got_is_tls.push_back(tls);
    }

    void scan(File& f, Section& s) {
        const bool lenient = !(s.flags & SHF_ALLOC) || s.eh || begins(s.name, ".gcc_except_table");
        for (uint32_t i = 0; i < s.nrels; i++) {
            const Rela r = rel(s, i);
            const uint32_t type = (uint32_t)r.info;
            Symbol* y = target(f, r);
            const uint32_t width = type == R_NONE || type == R_TLSDESC_CALL ? 0 : type == R_8 || type == R_PC8 ? 1 : type == R_16 || type == R_PC16 ? 2
                : type == R_64 || type == R_PC64 || type == R_TPOFF64 || type == R_DTPOFF64 || type == R_GOTOFF64 || type == R_GOT64 || type == R_GOTPCREL64 || type == R_GOTPC64 || type == R_PLTOFF64 || type == R_SIZE64 ? 8 : 4;
            if (!y || r.offset > s.size || s.size - r.offset < width) { error(f.name + ": a relocation of " + std::string(s.name) + " is damaged"); return; }
            if (type == R_NONE) continue;
            if (s.eh) { const Piece* p = piece(s, r.offset); if (!p || p->out < 0) continue; }
            const uint32_t idx = (uint32_t)(r.info >> 32);
            if (y->kind <= S_LAZY && idx && !f.weak[idx]) {
                if (!lenient) undefined(f, s, *y, r.offset);
                continue;
            }
            if (y->kind >= S_WEAK && dead(*y)) {
                if (!lenient) error(f.name + ": " + std::string(s.name) + " refers to '" + std::string(y->name.empty() ? y->file->secs[y->sec].name : y->name) + "', which another file has replaced");
                continue;
            }
            if (!(s.flags & SHF_ALLOC)) continue;
            if (!y->warning.empty() && !y->warned && y->file != &f) { y->warned = true; fprintf(stderr, "gpucc: warning: %s: %s\n", f.name.c_str(), std::string(y->warning.substr(0, y->warning.find('\0'))).c_str()); }
            if (y->type == STT_IFUNC && y->plt < 0 && y->kind >= S_WEAK) { y->plt = (int32_t)plts.size(); plts.push_back(y); }
            const char* loc = s.data + r.offset;
            switch (type) {
                case R_64: case R_PC32: case R_PLT32: case R_32: case R_32S: case R_16: case R_PC16: case R_8: case R_PC8: case R_PC64:
                case R_TPOFF32: case R_TPOFF64: case R_DTPOFF32: case R_DTPOFF64: case R_SIZE32: case R_SIZE64: case R_TLSDESC: case R_TLSDESC_CALL: break;
                case R_GOTOFF64: case R_GOTPC32: case R_GOTPC64: case R_PLTOFF64: uses_got = true; break;
                case R_GOTPCREL: case R_GOTPCRELX: case R_REX_GOTPCRELX: if (!direct(*y, type, loc, r.offset)) needs_got(y, false); break;
                case R_GOT32: case R_GOT64: case R_GOTPCREL64: uses_got = true; needs_got(y, false); break;
                case R_GOTTPOFF: if (!direct_tls(loc, r.offset)) needs_got(y, true); break;
                case R_TLSGD: case R_TLSLD: {
                    // the call of __tls_get_addr that follows goes away
                    const uint64_t before = type == R_TLSGD ? 4 : 3;
                    if (r.offset < before || s.size - r.offset < 12 || i + 1 >= s.nrels || !general_tls(type, loc)) { error(f.name + ": an unknown way to find a thread-local variable"); return; }
                    i++;
                    break;
                }
                default: error(f.name + ": relocation " + std::to_string(type) + " is unknown"); return;
            }
        }
    }

    // 0: unknown; otherwise the length of lea and call together, without prefixes in front of lea
    static int general_tls(uint32_t type, const char* loc) {
        const unsigned char* p = (const unsigned char*)loc;
        if (type == R_TLSGD) {
            if (!(p[-4] == 0x66 && p[-3] == 0x48 && p[-2] == 0x8d && p[-1] == 0x3d)) return 0;
            const bool call = p[4] == 0x66 && ((p[5] == 0x66 && p[6] == 0x48 && p[7] == 0xe8) || (p[5] == 0x48 && p[6] == 0xff && p[7] == 0x15) || (p[5] == 0x48 && p[6] == 0x67 && p[7] == 0xe8));
            return call ? 16 : 0;
        }
        if (!(p[-3] == 0x48 && p[-2] == 0x8d && p[-1] == 0x3d)) return 0;
        return p[4] == 0xe8 ? 12 : (p[4] == 0xff && p[5] == 0x15) || (p[4] == 0x67 && p[5] == 0xe8) ? 13 : 0;
    }

    std::unordered_set<std::string_view> missing;
    void undefined(File& f, Section& s, Symbol& y, uint64_t at) {
        if (!missing.insert(y.name).second) return;
        std::string where = std::string(s.name);
        const Symbol* in = nullptr;   // the last function that starts before; not all compilers write sizes
        for (const Symbol* x : f.syms) if (x->kind >= S_WEAK && x->file == &f && x->sec < f.secs.size() && &f.secs[x->sec] == &s && x->type == STT_FUNC && x->value <= at && (!in || x->value > in->value)) in = x;
        if (in) where = "function '" + std::string(in->name) + "'";
        error(f.name + ": undefined reference to '" + std::string(y.name) + "' in " + where);
    }

    // ------------------------------------------------------------ names that the linker defines
    struct Made { const char* name; int what; };
    enum { M_BASE, M_TEXT_END, M_DATA_END, M_END, M_BSS, M_GOT, M_HDR, M_IPLT, M_IPLT_END, M_ZERO };
    struct Bound { Symbol* s; Out* out; int what; bool end; };
    std::vector<Bound> made;

    void make_symbols() {
        static const Made ALL[] = {
            {"__ehdr_start", M_BASE}, {"__executable_start", M_BASE}, {"_etext", M_TEXT_END}, {"etext", M_TEXT_END}, {"__etext", M_TEXT_END}, {"_edata", M_DATA_END}, {"edata", M_DATA_END},
            {"_end", M_END}, {"end", M_END}, {"__bss_start", M_BSS}, {"_GLOBAL_OFFSET_TABLE_", M_GOT}, {"__GNU_EH_FRAME_HDR", M_HDR},
            {"__rela_iplt_start", M_IPLT}, {"__rela_iplt_end", M_IPLT_END}, {"__dso_handle", M_ZERO}, {"__TMC_END__", M_ZERO}};
        auto take = [&](const std::string& name, Out* o, int what, bool end) {
            auto it = names.find(name);
            if (it == names.end() || it->second->kind >= S_WEAK) return;
            Symbol* s = it->second;
            if (what == M_ZERO && !s->wanted) return;
            s->kind = S_MADE; s->type = 0;
            made.push_back({s, o, what, end});
            if (what == M_GOT) uses_got = true;
        };
        for (const Made& m : ALL) take(m.name, nullptr, m.what, false);
        for (const char* a : {"preinit_array", "init_array", "fini_array"}) {
            auto it = by_name.find(std::string(".") + a);
            Out* o = it == by_name.end() ? nullptr : it->second;
            take(std::string("__") + a + "_start", o, -1, false);
            take(std::string("__") + a + "_end", o, -1, true);
        }
        for (auto& o : outs) {
            bool word = !o->name.empty();
            for (char c : o->name) word &= c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z');
            if (!word) continue;
            take("__start_" + o->name, o.get(), -1, false);
            take("__stop_" + o->name, o.get(), -1, true);
        }
    }

    // ------------------------------------------------------------ addresses
    static bool is_relro(int rank) { return rank >= 20 && rank < 30; }
    int rank_of(const Out& o) const {
        if (!(o.flags & SHF_ALLOC)) return 50;
        if (o.flags & SHF_TLS) return o.type == SHT_NOBITS ? 21 : 20;
        if (o.flags & SHF_WRITE) {
            if (o.name == ".preinit_array") return 22;
            if (o.name == ".init_array") return 23;
            if (o.name == ".fini_array") return 24;
            if (o.name == ".data.rel.ro") return 25;
            if (o.name == ".got") return 26;
            return o.type == SHT_NOBITS ? (o.name == ".bss" ? 33 : 32) : o.name == ".data" ? 30 : 31;
        }
        if (o.flags & SHF_EXEC) return o.name == ".init" ? 10 : o.name == ".plt" ? 11 : o.name == ".text" ? 12 : o.name == ".fini" ? 14 : 13;
        return o.type == SHT_NOTE ? 0 : o.name == ".rela.plt" ? 1 : o.name == ".eh_frame_hdr" ? 3 : o.name == ".eh_frame" ? 4 : o.name == ".gcc_except_table" ? 5 : 2;
    }

    std::vector<Phdr> phdrs;
    uint64_t text_end = 0, data_end = 0, bss_start = 0, end = 0;

    void lay_out() {
        if (!plts.empty()) {
            o_plt = out(".plt", SHT_PROGBITS, SHF_ALLOC | SHF_EXEC, 16); o_plt->size = plts.size() * 16;
            o_rela = out(".rela.plt", SHT_RELA, SHF_ALLOC, 8); o_rela->size = plts.size() * sizeof(Rela); o_rela->entsize = sizeof(Rela);
        }
        if (!got.empty() || !plts.empty() || uses_got) { o_got = out(".got", SHT_PROGBITS, SHF_ALLOC | SHF_WRITE, 8); o_got->size = (got.size() + plts.size()) * 8; o_got->entsize = 8; }
        for (auto& o : outs) {
            uint64_t at = o->size;
            for (Section* s : o->in) {
                at = round_up(at, s->align);
                s->off = at;
                if (!s->eh) { at += s->size; continue; }
                for (Piece& p : s->pieces) if (p.out >= 0) { p.out = (int64_t)(at - s->off); at += p.size; }
            }
            o->size = at;
        }
        if (o_eh) {
            o_eh->size += 4;   // the end mark
            o_hdr = out(".eh_frame_hdr", SHT_PROGBITS, SHF_ALLOC, 4); o_hdr->size = 12 + nfdes * 8;
        }
        std::vector<Out*> order;
        for (auto& o : outs) { o->rank = rank_of(*o); order.push_back(o.get()); }
        std::stable_sort(order.begin(), order.end(), [](const Out* a, const Out* b) { return a->rank < b->rank; });
        for (Out* o : order) if (o->flags & SHF_TLS) tls_align = std::max(tls_align, o->align);
        size_t nph = 7;   // room for the most there can be, notes excepted
        for (Out* o : order) nph += o->rank == 0 && o->size;

        uint64_t addr = BASE + sizeof(Ehdr) + nph * sizeof(Phdr), off = addr - BASE;
        phdrs.push_back({PT_LOAD, 4, 0, BASE, BASE, off, off, PAGE});
        size_t load = 0;
        int part = 0;
        for (Out* o : order) {
            if (o->rank >= 50) {
                o->off = off = round_up(off, o->align);
                off += o->size;
                continue;
            }
            if (!o->size) { o->addr = addr; continue; }   // symbols can be in it all the same
            const int now = o->rank / 10 >= 2 ? 2 : o->rank / 10;
            if (now != part) {
                part = now;
                addr = round_up(addr, PAGE); off = round_up(off, PAGE);
                load = phdrs.size();
                phdrs.push_back({PT_LOAD, now == 1 ? 5u : 6u, off, addr, addr, 0, 0, PAGE});
                if (now == 2 && relro && is_relro(o->rank)) relro_start = addr;
            }
            if (relro_start && !relro_end && o->rank >= 30) relro_end = addr = round_up(addr, PAGE);
            if (o->flags & SHF_EXEC) phdrs[load].flags |= 1;
            const uint64_t a = o->flags & SHF_TLS ? tls_align : o->align;
            addr = round_up(addr, a);
            if (o->type != SHT_NOBITS) off = phdrs[load].offset + (addr - phdrs[load].vaddr);
            o->addr = addr; o->off = off;
            if (o->rank == 21) {   // thread-local zeros need no room here
                if (!tls_start) tls_start = addr;
                tls_size = addr + o->size - tls_start;
                continue;
            }
            if (o->rank == 20) { if (!tls_start) tls_start = addr; tls_size = addr + o->size - tls_start; }
            if (o->rank >= 32 && !bss_start) bss_start = addr;
            addr += o->size;
            if (o->type != SHT_NOBITS) { off += o->size; data_end = addr; phdrs[load].filesz = addr - phdrs[load].vaddr; }
            phdrs[load].memsz = addr - phdrs[load].vaddr;
            if (o->rank >= 10 && o->rank < 20) text_end = addr;
        }
        end = addr;
        if (relro_start && !relro_end) { relro_end = round_up(addr, PAGE); phdrs[load].memsz = relro_end - phdrs[load].vaddr; end = relro_end; }
        if (!bss_start) bss_start = data_end;
        if (!text_end) text_end = data_end;
        file_size = off;
        for (Out* o : order) if (o->rank == 0 && o->size) phdrs.push_back({PT_NOTE, 4, o->off, o->addr, o->addr, o->size, o->size, o->align});
        if (tls_start) { const Out* t = o_tdata && o_tdata->size ? o_tdata : o_tbss; const uint64_t n = o_tdata ? o_tdata->size : 0; phdrs.push_back({PT_TLS, 4, t->off, tls_start, tls_start, n, tls_size, tls_align}); }
        if (o_hdr) phdrs.push_back({PT_EH_FRAME, 4, o_hdr->off, o_hdr->addr, o_hdr->addr, o_hdr->size, o_hdr->size, 4});
        phdrs.push_back({PT_STACK, exec_stack ? 7u : 6u, 0, 0, 0, 0, stack_size, 16});
        if (relro_start) {
            uint64_t at = 0;
            for (const Phdr& p : phdrs) if (p.type == PT_LOAD && p.vaddr == relro_start) at = p.offset;
            phdrs.push_back({PT_RELRO, 4, at, relro_start, relro_start, std::min(relro_end, std::max(data_end, relro_start)) - relro_start, relro_end - relro_start, 1});
        }
        for (Out* o : order) if (o->size) { shown.push_back(o); o->index = (uint32_t)shown.size(); }
        for (const Bound& b : made) {
            uint64_t v = 0;
            if (b.out) v = b.out->addr + (b.end ? b.out->size : 0);
            else switch (b.what) {
                case M_BASE: v = BASE; break;
                case M_TEXT_END: v = text_end; break;
                case M_DATA_END: v = data_end; break;
                case M_END: v = end; break;
                case M_BSS: v = bss_start; break;
                case M_GOT: v = o_got ? o_got->addr : 0; break;
                case M_HDR: v = o_hdr ? o_hdr->addr : 0; break;
                case M_IPLT: v = o_rela ? o_rela->addr : 0; break;
                case M_IPLT_END: v = o_rela ? o_rela->addr + o_rela->size : 0; break;
                default: break;
            }
            b.s->value = v;
        }
    }

    uint64_t place(const Symbol& y) const {   // where the symbol itself is
        if (y.kind <= S_LAZY) return 0;
        if (y.kind == S_MADE || y.sec == SHN_ABS || y.sec == SHN_UNDEF) return y.value;
        const Section& s = y.file->secs[y.sec];
        if (!s.out) return 0;
        uint64_t at = y.value;
        if (s.eh) { const Piece* p = piece(s, at); at = p && p->out >= 0 ? (uint64_t)p->out + (at - p->in) : 0; }
        return s.out->addr + s.off + at;
    }
    uint64_t address(const Symbol& y) const { return y.plt >= 0 ? o_plt->addr + (uint64_t)y.plt * 16 : place(y); }
    uint64_t slot(int32_t i) const { return o_got->addr + (uint64_t)i * 8; }
    uint64_t plt_slot(int32_t i) const { return slot((int32_t)got.size() + i); }

    // ------------------------------------------------------------ the output
    void fit(File& f, const Symbol& y, int64_t v, bool ok) {
        if (!ok) error(f.name + ": '" + std::string(y.name) + "' is too far away or too big for its place: " + std::to_string((long long)v));
    }

    void relocate(File& f, Section& s, char* image) {
        const bool alloc = (s.flags & SHF_ALLOC) != 0;
        const uint64_t tp = tls_start + round_up(tls_size, tls_align);
        char* const base = image + s.out->off + s.off;
        const uint64_t base_addr = s.out->addr + s.off;
        for (uint32_t i = 0; i < s.nrels; i++) {
            const Rela r = rel(s, i);
            uint32_t type = (uint32_t)r.info;
            if (type == R_NONE) continue;
            uint64_t at = r.offset;
            if (s.eh) { const Piece* p = piece(s, at); if (!p || p->out < 0) continue; at = (uint64_t)p->out + (at - p->in); }
            const Symbol& y = *target(f, r);
            char* loc = base + at;
            const uint64_t P = base_addr + at;
            const int64_t A = r.addend;
            if (y.kind >= S_WEAK && dead(y)) {   // only tables get here; 1 is no end mark in lists of ranges
                const uint64_t none = s.out->name == ".debug_ranges" || s.out->name == ".debug_loc" ? 1 : 0;
                if (type == R_64) put<uint64_t>(loc, none); else if (type == R_32 || type == R_PC32) put<uint32_t>(loc, 0);
                continue;
            }
            const uint64_t S = address(y);
            auto put32 = [&](int64_t v) { fit(f, y, v, v >= INT32_MIN && v <= INT32_MAX); put<int32_t>(loc, (int32_t)v); };
            switch (type) {
                case R_64: put<uint64_t>(loc, S + (uint64_t)A); break;
                case R_PC64: put<uint64_t>(loc, S + (uint64_t)A - P); break;
                case R_PC32: case R_PLT32: put32((int64_t)(S + (uint64_t)A - P)); break;
                case R_32: { const uint64_t v = S + (uint64_t)A; fit(f, y, (int64_t)v, v <= UINT32_MAX || !alloc); put<uint32_t>(loc, (uint32_t)v); break; }
                case R_32S: put32((int64_t)(S + (uint64_t)A)); break;
                case R_16: { const int64_t v = (int64_t)(S + (uint64_t)A); fit(f, y, v, v >= -32768 && v <= 65535); put<uint16_t>(loc, (uint16_t)v); break; }
                case R_PC16: { const int64_t v = (int64_t)(S + (uint64_t)A - P); fit(f, y, v, v >= -32768 && v <= 32767); put<uint16_t>(loc, (uint16_t)v); break; }
                case R_8: { const int64_t v = (int64_t)(S + (uint64_t)A); fit(f, y, v, v >= -128 && v <= 255); *loc = (char)v; break; }
                case R_PC8: { const int64_t v = (int64_t)(S + (uint64_t)A - P); fit(f, y, v, v >= -128 && v <= 127); *loc = (char)v; break; }
                case R_SIZE32: put<uint32_t>(loc, (uint32_t)(y.size + (uint64_t)A)); break;
                case R_SIZE64: put<uint64_t>(loc, y.size + (uint64_t)A); break;
                case R_GOTPCREL: case R_GOTPCRELX: case R_REX_GOTPCRELX:
                    if (!direct(y, type, loc, r.offset)) { put32((int64_t)(slot(y.got) + (uint64_t)A - P)); break; }
                    if (is_mov(loc)) loc[-2] = (char)0x8d;                                          // lea
                    else if ((unsigned char)loc[-1] == 0x15) { loc[-2] = 0x67; loc[-1] = (char)0xe8; } // call
                    else {                                                                          // jmp, a byte shorter
                        const int64_t v = (int64_t)(S + (uint64_t)A - P) + 1;
                        fit(f, y, v, v >= INT32_MIN && v <= INT32_MAX);
                        loc[-2] = (char)0xe9; put<int32_t>(loc - 1, (int32_t)v); loc[3] = (char)0x90;
                        break;
                    }
                    put32((int64_t)(S + (uint64_t)A - P));
                    break;
                case R_GOT32: put32((int64_t)(slot(y.got) - o_got->addr + (uint64_t)A)); break;
                case R_GOT64: put<uint64_t>(loc, slot(y.got) - o_got->addr + (uint64_t)A); break;
                case R_GOTPCREL64: put<uint64_t>(loc, slot(y.got) + (uint64_t)A - P); break;
                case R_GOTOFF64: case R_PLTOFF64: put<uint64_t>(loc, S + (uint64_t)A - o_got->addr); break;
                case R_GOTPC32: put32((int64_t)(o_got->addr + (uint64_t)A - P)); break;
                case R_GOTPC64: put<uint64_t>(loc, o_got->addr + (uint64_t)A - P); break;
                case R_TPOFF32: put32((int64_t)(S + (uint64_t)A - tp)); break;
                case R_TPOFF64: put<uint64_t>(loc, S + (uint64_t)A - tp); break;
                case R_DTPOFF32: put32((int64_t)(S + (uint64_t)A - (alloc ? tp : tls_start))); break;   // code: see R_TLSLD
                case R_DTPOFF64: put<uint64_t>(loc, S + (uint64_t)A - (alloc ? tp : tls_start)); break;
                case R_GOTTPOFF:
                    if (!direct_tls(loc, r.offset)) { put32((int64_t)(slot(y.got_tls) + (uint64_t)A - P)); break; }
                    loc[-2] = is_mov(loc) ? (char)0xc7 : (char)0x81;
                    constant(loc);
                    put32((int64_t)(S + (uint64_t)A + 4 - tp));
                    break;
                case R_TLSDESC: loc[-2] = (char)0xc7; constant(loc); put32((int64_t)(S + (uint64_t)A + 4 - tp)); break;
                case R_TLSDESC_CALL: loc[0] = 0x66; loc[1] = (char)0x90; break;
                case R_TLSGD: {
                    static const unsigned char CODE[] = {0x64, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0, 0x48, 0x8d, 0x80};   // mov %fs:0, %rax; lea x@tpoff(%rax), %rax
                    memcpy(loc - 4, CODE, 12);
                    loc += 8;
                    put32((int64_t)(S + (uint64_t)A + 4 - tp));
                    i++;
                    break;
                }
                case R_TLSLD: {
                    static const unsigned char CODE[] = {0x66, 0x66, 0x66, 0x66, 0x64, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0};   // mov %fs:0, %rax
                    const int n = general_tls(type, loc);
                    memcpy(loc - 3, CODE + (13 - n), (size_t)n);
                    i++;
                    break;
                }
                default: break;
            }
        }
    }
    // mov or add from memory becomes one with a constant: the register moves to another place in the code
    static void constant(char* loc) {
        const unsigned char rex = (unsigned char)loc[-3], rm = (unsigned char)loc[-1];
        loc[-3] = (char)(0x48 | (rex >> 2 & 1));
        loc[-1] = (char)(0xc0 | (rm >> 3 & 7));
    }

    void write_tables(char* image) {
        for (size_t i = 0; i < got.size(); i++) {
            const uint64_t v = got_is_tls[i] ? address(*got[i]) - (tls_start + round_up(tls_size, tls_align)) : address(*got[i]);
            put<uint64_t>(image + o_got->off + i * 8, v);
        }
        for (size_t i = 0; i < plts.size(); i++) {   // jmp *slot; at the start, the C library calls each function that chooses an implementation
            char* p = image + o_plt->off + i * 16;
            const uint64_t at = o_plt->addr + i * 16, to = plt_slot((int32_t)i);
            memset(p, 0xcc, 16);
            p[0] = (char)0xff; p[1] = 0x25;
            put<int32_t>(p + 2, (int32_t)(to - at - 6));
            put<Rela>(image + o_rela->off + i * sizeof(Rela), Rela{to, R_IRELATIVE, (int64_t)place(*plts[i])});
        }
    }

    // The sorted index of .eh_frame, with which a throw finds a function at once.
    void write_eh_index(char* image) {
        if (!o_hdr) return;
        struct Entry { uint64_t pc, fde; };
        std::vector<Entry> all;
        all.reserve(nfdes);
        for (Section* s : o_eh->in) for (const Piece& p : s->pieces) {
            if (p.is_cie || p.out < 0) continue;
            char* fde = image + o_eh->off + s->off + p.out;
            const uint64_t at = o_eh->addr + s->off + (uint64_t)p.out;
            const Piece* c = piece(*s, p.cie);
            if (!c || c->in != p.cie || !c->is_cie) { error("a table for exceptions is damaged"); return; }
            put<uint32_t>(fde + 4, (uint32_t)(p.out + 4 - c->out));
            const int enc = pointer_encoding(s->data + c->in, c->size);
            const char* q = fde + 8;
            uint64_t v;
            switch (enc & 15) {
                case 0: case 4: case 12: v = get<uint64_t>(q); break;
                case 3: v = get<uint32_t>(q); break;
                case 11: v = (uint64_t)(int64_t)get<int32_t>(q); break;
                default: error("a table for exceptions has addresses in a form that gpucc does not know"); return;
            }
            if ((enc & 0x70) == 0x10) v += at + 8;
            all.push_back({v, at});
        }
        std::sort(all.begin(), all.end(), [](const Entry& a, const Entry& b) { return a.pc != b.pc ? a.pc < b.pc : a.fde < b.fde; });
        char* h = image + o_hdr->off;
        h[0] = 1; h[1] = 0x1b; h[2] = 3; h[3] = 0x3b;
        put<int32_t>(h + 4, (int32_t)(o_eh->addr - o_hdr->addr - 4));
        put<uint32_t>(h + 8, (uint32_t)all.size());
        for (size_t i = 0; i < all.size(); i++) { put<int32_t>(h + 12 + i * 8, (int32_t)(all[i].pc - o_hdr->addr)); put<int32_t>(h + 16 + i * 8, (int32_t)(all[i].fde - o_hdr->addr)); }
    }

    static uint64_t leb(const char*& p, const char* e) { uint64_t v = 0; int shift = 0; while (p < e) { const unsigned char c = (unsigned char)*p++; if (shift < 64) v |= (uint64_t)(c & 127) << shift; shift += 7; if (c < 128) break; } return v; }
    static int pointer_encoding(const char* cie, uint32_t size) {   // of the addresses in the descriptions that belong to it
        const char *p = cie + 9, *e = cie + size, *aug = p;
        while (p < e && *p) p++;
        if (p >= e) return 0xff;
        p++;
        if (*aug != 'z') return *aug ? 0xff : 0;
        leb(p, e); leb(p, e);
        if (cie[8] == 1) p++; else leb(p, e);
        leb(p, e);
        for (aug++; *aug && p < e; aug++) {
            if (*aug == 'R') return (unsigned char)*p;
            if (*aug == 'L') p++;
            else if (*aug == 'P') { const int form = *p++ & 15; p += form == 3 || form == 11 ? 4 : form == 2 || form == 10 ? 2 : 8; }
            else if (*aug != 'S' && *aug != 'B') return 0xff;
        }
        return 0;
    }

    void make_symbol_table(std::string& syms, std::string& strs, uint32_t& nlocal) {
        strs.push_back('\0');
        syms.assign(sizeof(ElfSym), '\0');
        nlocal = 1;
        std::string globals;
        auto one = [&](std::string& to, const Symbol& y, uint8_t bind) {
            uint32_t idx = SHN_ABS;
            if (y.kind != S_MADE && y.sec != SHN_ABS) { const Out* o = y.file->secs[y.sec].out; if (o->index) idx = o->index; }
            ElfSym e{(uint32_t)strs.size(), (uint8_t)(bind << 4 | y.type), 0, (uint16_t)idx, y.type == STT_TLS ? place(y) - tls_start : place(y), y.size};
            strs.append(y.name.data(), y.name.size());
            strs.push_back('\0');
            to.append((const char*)&e, sizeof(e));
        };
        for (auto& f : files) for (const Symbol& y : f->locals) {
            if (y.name.empty() || y.type == STT_SECTION || y.kind != S_STRONG || dead(y) || begins(y.name, ".L")) continue;
            one(syms, y, STB_LOCAL);
            nlocal++;
        }
        for (const Symbol& y : pool) if (y.kind >= S_WEAK && !dead(y)) one(globals, y, y.kind == S_WEAK ? 2 : 1);
        syms += globals;
    }

    bool write() {
        std::string syms, strs, headers;
        uint32_t nlocal = 0;
        if (!strip) make_symbol_table(syms, strs, nlocal);
        std::string names_table(1, '\0');
        std::vector<Shdr> sh(1);
        auto header = [&](const std::string& n, uint32_t type, uint64_t flags, uint64_t addr, uint64_t off, uint64_t size, uint32_t link, uint32_t info, uint64_t align, uint64_t entsize) {
            sh.push_back({(uint32_t)names_table.size(), type, flags, addr, off, size, link, info, align, entsize});
            names_table += n;
            names_table.push_back('\0');
        };
        for (Out* o : shown) header(o->name, o->type, o->flags, o->addr, o->off, o->size, 0, 0, o->align, o->entsize);
        uint64_t at = round_up(file_size, 8);
        const uint64_t syms_at = at, strs_at = syms_at + syms.size();
        at = strs_at + strs.size();
        if (!strip) {
            header(".symtab", SHT_SYMTAB, 0, 0, syms_at, syms.size(), (uint32_t)sh.size() + 1, nlocal, 8, sizeof(ElfSym));
            header(".strtab", SHT_STRTAB, 0, 0, strs_at, strs.size(), 0, 0, 1, 0);
        }
        const std::string own = ".shstrtab";
        header(own, SHT_STRTAB, 0, 0, at, names_table.size() + own.size() + 1, 0, 0, 1, 0);
        const uint64_t names_at = at;
        at = round_up(at + names_table.size(), 8);
        std::string image(at + sh.size() * sizeof(Shdr), '\0');
        char* p = &image[0];

        for (Out* o : shown) if ((o->flags & SHF_EXEC) && o->type != SHT_NOBITS) memset(p + o->off, 0x90, o->size);
        for (auto& f : files) for (Section& s : f->secs) if (s.out && s.data) {
            char* to = p + s.out->off + s.off;
            if (!s.eh) memcpy(to, s.data, s.size);
            else for (const Piece& c : s.pieces) if (c.out >= 0) memcpy(to + c.out, s.data + c.in, c.size);
            relocate(*f, s, p);
        }
        write_tables(p);
        write_eh_index(p);
        memcpy(p + syms_at, syms.data(), syms.size());
        memcpy(p + strs_at, strs.data(), strs.size());
        memcpy(p + names_at, names_table.data(), names_table.size());
        memcpy(p + at, sh.data(), sh.size() * sizeof(Shdr));

        Ehdr h{};
        memcpy(h.ident, "\177ELF\2\1\1", 7);
        if (!plts.empty()) h.ident[7] = 3;   // needs a system that knows functions with several implementations
        h.type = 2; h.machine = 62; h.version = 1;
        auto it = names.find(entry);
        if (it == names.end() || it->second->kind < S_WEAK) error("the program has no start: '" + entry + "' is not defined");
        else h.entry = address(*it->second);
        h.phoff = sizeof(Ehdr); h.shoff = at;
        h.ehsize = sizeof(Ehdr); h.phentsize = sizeof(Phdr); h.phnum = (uint16_t)phdrs.size(); h.shentsize = sizeof(Shdr); h.shnum = (uint16_t)sh.size(); h.shstrndx = (uint16_t)(sh.size() - 1);
        memcpy(p, &h, sizeof(h));
        memcpy(p + sizeof(h), phdrs.data(), phdrs.size() * sizeof(Phdr));
        if (nerrors) return false;

        remove(job.out.c_str());   // the old program may be running
        FILE* f = fopen(job.out.c_str(), "wb");
        if (!f) { error("cannot write " + job.out); return false; }
        const bool ok = fwrite(image.data(), 1, image.size(), f) == image.size();
        if (fclose(f) != 0 || !ok) { remove(job.out.c_str()); error("cannot write " + job.out); return false; }
#if !defined(_WIN32)
        const mode_t mask = umask(0);
        umask(mask);
        chmod(job.out.c_str(), 0777 & ~mask);
#endif
        return true;
    }

    // ------------------------------------------------------------ where the system keeps its libraries
    std::string gcc_dir;   // of the newest gcc that has static libraries: start files, libgcc, libstdc++
    void find_system() {
        const std::string r = job.sysroot;
        if (embedded::is_path(r)) { dirs.push_back(r + "/lib"); return; }
        for (const char* d : {"/usr/local/lib/x86_64-linux-gnu", "/usr/lib/x86_64-linux-gnu", "/lib/x86_64-linux-gnu", "/usr/x86_64-linux-gnu/lib", "/usr/local/lib64", "/usr/lib64", "/lib64", "/usr/local/lib", "/usr/lib", "/lib"}) {
            std::error_code ec;
            if (std::filesystem::is_directory(r + d, ec)) dirs.push_back(r + d);
        }
        uint64_t best = 0;
        for (const char* root : {"/usr/lib/gcc/", "/usr/lib64/gcc/", "/usr/lib/gcc-cross/"})
            for (const char* t : {"x86_64-linux-gnu", "x86_64-pc-linux-gnu", "x86_64-redhat-linux", "x86_64-suse-linux", "x86_64-unknown-linux-gnu", "x86_64-alpine-linux-musl", "x86_64-linux-musl"}) {
                std::error_code ec;
                const std::string base = r + root + t;
                if (!std::filesystem::is_directory(base, ec)) continue;
                for (std::filesystem::directory_iterator i(base, ec), e; !ec && i != e; i.increment(ec)) {
                    const std::string p = i->path().string(), v = p.substr(p.find_last_of("/\\") + 1);
                    uint64_t n = 0;
                    size_t at = 0;
                    for (int k = 0; k < 3; k++) { n = n * 1000 + (at < v.size() ? decimal(std::string_view(v).substr(at)) : 0); at = std::min(v.find('.', at), v.size() - 1) + 1; }
                    if (n > best && exists(p + "/libgcc.a") && (!job.cxx || exists(p + "/libstdc++.a"))) { best = n; gcc_dir = p; }
                }
            }
        if (!gcc_dir.empty()) dirs.push_back(gcc_dir);
    }

    bool start_file(const char* name, bool needed) {
        for (const std::string& d : dirs) if (exists(d + "/" + name)) { add(d + "/" + name); return true; }
        if (needed) error(std::string("the C library for static programs is not there: no ") + name + (!job.sysroot.empty() ? " under " + job.sysroot : embedded::libc().empty() ? "" : "; -mmusl takes the one inside gpucc"));
        return false;
    }

    // What libgcc, libstdc++ and libgomp have, where they are not
    bool add_support() {
        std::unordered_set<std::string> done;
        while (job.support && !nerrors) {
            std::vector<std::string> files;
            const auto need = [&](const char* f) { if (done.insert(f).second) files.push_back(f); };
            for (const auto& [name, s] : names) if (s->wanted && s->kind == S_UNDEF) if (const char* f = support_for(name)) if (job.openmp || strcmp(f, "openmp.c") != 0) need(f);
            if (done.count("cxx.cpp")) { need("types.c"); need("unwind.c"); }   // which it needs
            if (files.empty()) break;
            std::sort(files.begin(), files.end());
            const std::vector<std::string> objects = job.support(files);
            if (objects.empty()) return false;
            for (const std::string& o : objects) add(o);
        }
        return true;
    }
    bool has_support(const std::string& l) const { return job.support && (l == "stdc++" || l == "supc++" || l == "gcc" || l == "gcc_eh" || l == "gomp"); }

    int run() {
        bool start = true, libs = true, stdcxx = job.cxx, pthread = job.openmp;
        std::vector<std::string> own;
        for (const std::string& a : job.args) {
            if (begins(a, "-L")) own.push_back(a.substr(2));
            else if (a == "-nostdlib") start = libs = false;
            else if (a == "-nostartfiles") start = false;
            else if (a == "-nodefaultlibs") libs = false;
            else if (a == "-nostdlib++") stdcxx = false;
            else if (a == "-pthread") pthread = true;
            else if (a == "-s") strip = true;
            else if (begins(a, "-Wl,")) options(a);   // most of them count wherever they are
        }
        whole = false;
        dirs = own;
        find_system();
        if (start) { start_file("crt1.o", true); start_file("crti.o", false); start_file("crtbeginT.o", false); }
        for (const std::string& a : job.args) {
            if (begins(a, "-l")) library(a.substr(2), !has_support(a.substr(2)));
            else if (begins(a, "-Wl,")) options(a);
            else if (a[0] != '-') add(a);
        }
        whole = false;
        if (libs) {
            if (stdcxx) library("stdc++", !has_support("stdc++"));
            if (job.cxx) library("m", true);
            if (job.openmp) library("gomp", !has_support("gomp"));
            if (pthread) library("pthread", false);
            for (const char* l : {"gcc", "gcc_eh", "c", "dl"}) library(l, l[0] == 'c');
            if (!add_support()) return 1;
        }
        if (start) { start_file("crtend.o", false); start_file("crtn.o", false); }
        if (nerrors) return 1;
        place_sections();
        make_symbols();
        read_eh_frames();
        for (size_t i = 0; i < files.size(); i++) for (Section& s : files[i]->secs) if (s.out) scan(*files[i], s);
        if (nerrors) return 1;
        lay_out();
        return write() ? 0 : 1;
    }

    void options(const std::string& a) {
        std::string before;
        for (size_t at = 4; at <= a.size();) {
            const size_t e = std::min(a.find(',', at), a.size());
            const std::string o = a.substr(at, e - at);
            at = e + 1;
            if (before == "-z") { if (o == "muldefs") many_defs = true; else if (o == "norelro") relro = false; else if (begins(o, "stack-size=")) stack_size = strtoull(o.c_str() + 11, nullptr, 0); before.clear(); continue; }
            if (before == "-e") { entry = o; before.clear(); continue; }
            if (o == "-z" || o == "-e") before = o;
            else if (begins(o, "--entry=")) entry = o.substr(8);
            else if (o == "--whole-archive") whole = true;
            else if (o == "--no-whole-archive") whole = false;
            else if (o == "-s" || o == "--strip-all") strip = true;
        }
    }
};

inline int link(const Job& job) { Linker l(job); return l.run(); }

}  // namespace linker
