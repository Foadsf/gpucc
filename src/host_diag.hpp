#pragma once
// Error messages for the user. The kernels only record a code and a position; the host turns them into text here.
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <string>
#include <string_view>
#include <vector>

#include "common.cuh"

namespace host_diag {

// Errors reported since the driver last reset the counter. No object file is written when it is not zero.
inline std::atomic<uint32_t>& count() {
    static std::atomic<uint32_t> n{0};
    return n;
}

// Paths of the files being compiled, by TuDesc::tu_id.
inline std::vector<std::string>& files() {
    static std::vector<std::string> v;
    return v;
}

inline void error(const std::string& where, const std::string& msg) {
    count()++;
    fprintf(stderr, "%s%serror: %s\n", where.empty() ? "gpucc" : where.c_str(), ": ", msg.c_str());
}

// The source line around `at`, without indentation and shortened, with a caret line below it.
inline void show_line(const char* src, size_t len, size_t at) {
    if (at >= len) return;
    size_t b = at, e = at;
    while (b > 0 && src[b - 1] != '\n') b--;
    while (e < len && src[e] != '\n' && src[e] != '\0') e++;
    while (b < at && (src[b] == ' ' || src[b] == '\t')) b++;
    size_t skip = (at - b > 60) ? at - b - 60 : 0;
    std::string line(src + b + skip, std::min<size_t>(e - b - skip, 110));
    std::string mark;
    for (size_t i = 0; i < at - b - skip; i++) mark += (line[i] == '\t') ? '\t' : ' ';
    fprintf(stderr, "    %s\n    %s^\n", line.c_str(), mark.c_str());
}

// Finds a line of preprocessed text in the original file, at or after `from`. Returns 0 if a macro changed the line.
inline size_t find_line(const std::string& file, std::string_view line, size_t from) {
    while (!line.empty() && (line.front() == ' ' || line.front() == '\t')) line.remove_prefix(1);
    while (!line.empty() && (line.back() == ' ' || line.back() == '\t' || line.back() == '\r')) line.remove_suffix(1);
    if (line.size() < 2) return 0;
    size_t at = file.find(line, from);
    if (at == std::string::npos) at = file.find(line);
    if (at == std::string::npos) return 0;
    return 1 + (size_t)std::count(file.begin(), file.begin() + (ptrdiff_t)at, '\n');
}

inline const char* text(uint32_t code) {
    switch (code) {
        case FE_ASM_TEXT:    return "this code generator cannot compile this asm statement; use --arch=D";
        case FE_ATOMIC:      return "no atomic access to objects of this type";
        case FE_TASK_VLA:    return "a task cannot copy an array of variable length; name it in a shared clause";
        case FE_ARRAY_INIT:  return "an array needs a list or a string to start with";
        case FE_VLA:         return "an array of variable length cannot be used here";
        case FE_INIT_TYPE:   return "the initial value has another type than the variable";
        case FE_VLA_JUMP:    return "a jump to a place behind the declaration of an array of variable length";
        case FE_PARALLEL:    return "a jump out of a parallel region or task, or too many variables in it";
        case FE_UNDECLARED:  return "undeclared identifier";
        case FE_NO_MEMBER:   return "no such member";
        case FE_SEMI:        return "expected ';'";
        case FE_SYNTAX:      return "syntax error";
        case FE_NO_LABEL:    return "goto to a label that does not exist";
        case FE_STRAY_JUMP:  return "'break' outside a loop or switch";
        case FE_MANY_LOCALS: return "too many local variables or typedefs";
        case FE_MANY_JUMPS:  return "too many break, continue, goto or return statements";
        case FE_MANY_LABELS: return "too many labels";
        case FE_MANY_CASES:  return "too many case values";
        case FE_MANY_ARGS:   return "too many arguments or parameters";
        case FE_DEEP:        return "statements or expressions are nested too deeply";
        case FE_ASM:         return "too many asm operands";
        case FE_MANY_FIELDS: return "too many struct members";
        case FE_ASSIGN:      return "the left side of an assignment is not a variable";
        default:             return "cannot compile this function";
    }
}

// A SyntaxError of gpu_syntax.cuh. `token` is the text where it was noticed, empty at the end of the file.
inline std::string syntax_text(uint8_t code, uint8_t want, const std::string& token) {
    const std::string here = token.empty() ? " at the end of the file" : " before '" + token + "'";
    const std::string quoted = "'" + token + "'";
    switch (code) {
        case SE_EXPECTED: {
            const char* w = want == TK_SEMI ? "';'" : want == TK_COMMA ? "','" : want == TK_COLON ? "':'" : want == TK_ASSIGN ? "'='"
                          : want == TK_LPAREN ? "'('" : want == TK_RPAREN ? "')'" : want == TK_LBRACK ? "'['" : want == TK_RBRACK ? "']'"
                          : want == TK_LBRACE ? "'{'" : want == TK_RBRACE ? "'}'" : want == TK_WHILE ? "'while'" : want == TK_STR ? "a string"
                          : want == TK_IDENT ? "a name" : "something else";
            return std::string("syntax error: expected ") + w + here;
        }
        case SE_EXPRESSION:  return "syntax error: expected an expression" + here;
        case SE_NAME:        return "syntax error: expected a name" + here;
        case SE_DECLARATION: return "syntax error: expected a declaration" + here;
        case SE_TYPE:        return "syntax error: expected a type" + here;
        case SE_NO_TYPE:     return "unknown type " + quoted;
        case SE_TYPES:       return "two types in one declaration, or keywords that do not go together: " + quoted;
        case SE_STORAGE:     return "a storage class where none may be, or a second one," + here;
        case SE_UNDECLARED:  return "undeclared identifier " + quoted;
        case SE_PLACE:       return quoted + (token == "continue" ? " outside a loop" : " outside a switch");
        case SE_NUMBER:      return "not a number: " + quoted;
        case SE_STRAY:       return "a character that does not belong to C" + here;
        case SE_DEEP:        return "nested too deeply";
        case SE_OLD_NAME:    return "gpucc does not support the old form '" + token + ": value'; write '." + token + " = value'";
        case SE_NAMES:       return "too many local variables or typedefs";
        default:             return "syntax error" + here;
    }
}

}  // namespace host_diag
