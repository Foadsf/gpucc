#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <string>
#include <string_view>
#include <vector>
#include "host_elf_merge.hpp"

// Archives (.a) as all linkers and `ar` take them. The compiler appends the objects while it makes them, in several parts,
// each with its own list of long names. `finish_archive` gives the file one such list, and the index: which member
// defines which name.
namespace host_archive {
using namespace host_elf;

struct Member { std::string name; size_t at, size; };

inline size_t number(std::string_view s) {
    size_t v = 0;
    for (char c : s) if (c >= '0' && c <= '9') v = v * 10 + (size_t)(c - '0'); else break;
    return v;
}

inline bool read_file(const std::string& path, std::string& text) {
    FILE* f = fopen(path.c_str(), "rb");
    if (!f) return false;
    char part[65536];
    for (size_t n; (n = fread(part, 1, sizeof part, f)) > 0;) text.append(part, n);
    const bool ok = !ferror(f);
    fclose(f);
    return ok;
}

// The names that an object offers to others
inline void symbols(std::string_view o, std::vector<std::string_view>& out) {
    Elf64_Ehdr eh;
    if (o.size() < sizeof eh || memcmp(o.data(), "\177ELF", 4) != 0) return;
    memcpy(&eh, o.data(), sizeof eh);
    auto section = [&](uint64_t i, Elf64_Shdr& s) {
        const uint64_t at = eh.e_shoff + i * sizeof(Elf64_Shdr);
        if (i >= eh.e_shnum || at > o.size() || o.size() - at < sizeof s) return false;
        memcpy(&s, o.data() + at, sizeof s);
        return s.sh_type == M_SHT_NOBITS || (s.sh_offset <= o.size() && s.sh_size <= o.size() - s.sh_offset);
    };
    for (uint64_t i = 0; i < eh.e_shnum; i++) {
        Elf64_Shdr tab, str;
        if (!section(i, tab) || tab.sh_type != M_SHT_SYMTAB || !section(tab.sh_link, str)) continue;
        const std::string_view names = o.substr(str.sh_offset, str.sh_size);
        for (uint64_t k = tab.sh_info; k < tab.sh_size / sizeof(Elf64_Sym); k++) {
            Elf64_Sym s;
            memcpy(&s, o.data() + tab.sh_offset + k * sizeof s, sizeof s);
            if (s.st_shndx == M_SHN_UNDEF || s.st_name >= names.size() || (s.st_info >> 4) == M_STB_LOCAL) continue;
            const size_t end = names.find('\0', s.st_name);
            if (end != std::string_view::npos && end > s.st_name) out.push_back(names.substr(s.st_name, end - s.st_name));
        }
    }
}

inline bool finish_archive(const std::string& path) {
    static const char magic[] = "!<arch>\n";
    std::string old;
    if (!read_file(path, old) || old.compare(0, 8, magic) != 0) { fprintf(stderr, "gpucc: cannot read %s\n", path.c_str()); return false; }
    std::vector<Member> members;
    std::string_view d = old, list;
    for (size_t at = 8; at + 60 <= d.size();) {
        const std::string_view h = d.substr(at, 60);
        const size_t size = number(h.substr(48, 10));
        at += 60;
        if (size > d.size() - at) { fprintf(stderr, "gpucc: %s is damaged\n", path.c_str()); return false; }
        if (h[0] == '/' && h[1] == '/') list = d.substr(at, size);
        else if (h[0] == '/' && h[1] >= '0' && h[1] <= '9') {
            const size_t from = number(h.substr(1, 15));
            const size_t end = from < list.size() ? list.find("/\n", from) : std::string_view::npos;
            members.push_back({std::string(end == std::string_view::npos ? std::string_view() : list.substr(from, end - from)), at, size});
        } else if (h[0] != '/') members.push_back({std::string(h.substr(0, h.substr(0, 16).find('/'))), at, size});
        at += size + (size & 1);
    }

    std::string names, index;
    std::vector<std::string> shown;
    std::vector<std::vector<std::string_view>> defined(members.size());
    size_t n = 0, bytes = 0;
    for (size_t i = 0; i < members.size(); i++) {
        const std::string& m = members[i].name;
        if (m.size() > 15) { shown.push_back("/" + std::to_string(names.size())); names += m + "/\n"; }
        else shown.push_back(m + "/");
        symbols(d.substr(members[i].at, members[i].size), defined[i]);
        n += defined[i].size();
        for (std::string_view s : defined[i]) bytes += s.size() + 1;
    }
    if (names.size() & 1) names += '\n';
    // Offsets in the index have 4 bytes, or 8 if the archive is too long for them.
    auto place = [&](size_t width, std::vector<uint64_t>& at) {
        const size_t index_size = width * (n + 1) + bytes;
        uint64_t p = 8 + 60 + index_size + (index_size & 1) + (names.empty() ? 0 : 60 + names.size());
        at.clear();
        for (const Member& m : members) { at.push_back(p); p += 60 + m.size + (m.size & 1); }
        return p;
    };
    std::vector<uint64_t> at;
    size_t width = 4;
    if (place(4, at) > 0xFFFFFFFFull) place(width = 8, at);
    auto big = [&](uint64_t v) { for (size_t k = width; k-- > 0;) index += (char)(v >> (8 * k) & 255); };
    index.reserve(width * (n + 1) + bytes + 1);
    big(n);
    for (size_t i = 0; i < members.size(); i++) for (size_t k = 0; k < defined[i].size(); k++) big(at[i]);
    for (const auto& names_of : defined) for (std::string_view s : names_of) { index.append(s.data(), s.size()); index += '\0'; }

    const std::string temporary = path + ".tmp";
    FILE* f = fopen(temporary.c_str(), "wb");
    if (!f) { fprintf(stderr, "gpucc: cannot write %s\n", temporary.c_str()); return false; }
    auto put = [&](const std::string& name, std::string_view data) {
        char h[96];
        snprintf(h, sizeof h, "%-16.16s%-12d%-6d%-6d%-8o%-10llu`\n", name.c_str(), 0, 0, 0, 0100644, (unsigned long long)data.size());
        fwrite(h, 1, 60, f);
        fwrite(data.data(), 1, data.size(), f);
        if (data.size() & 1) fputc('\n', f);
    };
    fwrite(magic, 1, 8, f);
    put(width == 8 ? "/SYM64/" : "/", index);
    if (!names.empty()) put("//", names);
    for (size_t i = 0; i < members.size(); i++) put(shown[i], d.substr(members[i].at, members[i].size));
    const bool ok = !ferror(f);
    std::error_code problem;
    if (fclose(f) == 0 && ok) std::filesystem::rename(temporary, path, problem);
    if (!ok || problem) {
        remove(temporary.c_str());
        fprintf(stderr, "gpucc: cannot write %s\n", path.c_str());
        return false;
    }
    return true;
}

}  // namespace host_archive
