#pragma once
// The two parts of the text of C++ that a preprocessor for C cannot split into tokens are replaced when a file is loaded:
// raw strings become ordinary ones, and 1'000 becomes 1000. All lines keep their numbers.
#include <cctype>
#include <cstring>
#include <string>

namespace host_cxx {

// Set by the driver for C++ files
inline bool& enabled() {
    static bool on = false;
    return on;
}

// Returns false if there is nothing to replace.
inline bool rewrite(const char* s, size_t n, std::string& out) {
    auto word = [](char c) { return isalnum((unsigned char)c) || c == '_'; };
    if (!memchr(s, '\'', n) && std::string_view(s, n).find("R\"") == std::string_view::npos) return false;
    bool changed = false;
    size_t from = 0;                              // what is not copied yet
    for (size_t i = 0; i < n;) {
        const char c = s[i];
        if (c == '/' && i + 1 < n && s[i + 1] == '/') {
            while (i < n && s[i] != '\n') i += s[i] == '\\' && i + 1 < n ? 2 : 1;
        } else if (c == '/' && i + 1 < n && s[i + 1] == '*') {
            const size_t e = i + 2 < n ? std::string_view(s, n).find("*/", i + 2) : std::string_view::npos;   // Windows has no memmem
            i = e != std::string_view::npos ? e + 2 : n;
        } else if (c == '"' || c == '\'') {
            for (i++; i < n && s[i] != c && s[i] != '\n'; i++) if (s[i] == '\\') i++;
            i++;
        } else if (isdigit((unsigned char)c)) {   // a number, up to its end
            while (i < n && (word(s[i]) || s[i] == '.' || (s[i] == '\'' && i + 1 < n && word(s[i + 1])) ||
                             ((s[i] == '+' || s[i] == '-') && strchr("eEpP", s[i - 1])))) {
                if (s[i] == '\'') { out.append(s + from, i - from); from = i + 1; changed = true; }
                i++;
            }
        } else if (word(c)) {
            const size_t b = i;
            while (i < n && word(s[i])) i++;
            const std::string_view w(s + b, i - b);
            if (i >= n || s[i] != '"' || (w != "R" && w != "u8R" && w != "LR" && w != "uR" && w != "UR")) continue;
            const char* open = (const char*)memchr(s + i, '(', n - i);
            if (!open) continue;
            const std::string end = ")" + std::string(s + i + 1, open) + "\"";
            const size_t at = std::string_view(s, n).find(end, (size_t)(open - s) + 1);
            if (at == std::string_view::npos) continue;
            out.append(s + from, i - 1 - from);
            out += '"';
            for (const char* q = open + 1; q < s + at; q++) {
                if (*q == '\r' && q[1] == '\n') continue;
                if (*q == '\n') out += "\\n\\\n";
                else if (*q == '\t') out += "\\t";
                else { if (*q == '"' || *q == '\\' || *q == '?') out += '\\'; out += *q; }
            }
            out += '"';
            i = from = at + end.size();
            changed = true;
        } else i++;
    }
    if (changed) out.append(s + from, n - from);
    return changed;
}

}  // namespace host_cxx
