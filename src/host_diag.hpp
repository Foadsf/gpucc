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
    for (char& c : line) if (c == '\v') c = ' ';   // the preprocessor's PP_GLUE
    std::string mark;
    for (size_t i = 0; i < at - b - skip; i++) mark += (line[i] == '\t') ? '\t' : ' ';
    fprintf(stderr, "    %s\n    %s^\n", line.c_str(), mark.c_str());
}

// Finds a line of preprocessed text in the original file, at or after `from`. If a macro changed the line, its longest
// beginning or end that is there exactly once decides. Returns 0 if there is none.
inline size_t find_line(const std::string& file, std::string_view line, size_t from) {
    while (!line.empty() && (line.front() == ' ' || line.front() == '\t')) line.remove_prefix(1);
    while (!line.empty() && (line.back() == ' ' || line.back() == '\t' || line.back() == '\r')) line.remove_suffix(1);
    if (line.size() < 2) return 0;
    size_t at = file.find(line, from);
    if (at == std::string::npos) at = file.find(line);
    if (at == std::string::npos) {
        constexpr size_t ENOUGH = 12;
        line = line.substr(0, 400);
        size_t head = line.size(), tail = line.size();
        while (head >= ENOUGH && file.find(line.substr(0, head)) == std::string::npos) head--;
        while (tail >= ENOUGH && file.find(line.substr(line.size() - tail)) == std::string::npos) tail--;
        const std::string_view piece = head >= tail ? line.substr(0, head) : line.substr(line.size() - tail);
        if (piece.size() < ENOUGH) return 0;
        at = file.find(piece);
        if (at == std::string::npos || file.find(piece, at + 1) != std::string::npos) return 0;
    }
    return 1 + (size_t)std::count(file.begin(), file.begin() + (ptrdiff_t)at, '\n');
}

inline const char* text(uint32_t code) {
    switch (code) {
        case FE_ASM_TEXT:    return "this code generator cannot compile this asm statement; use --arch=D";
        case FE_ASM_NAME:    return "this is not a register that an asm statement or a register variable can have here";
        case FE_ASM_IMM:     return "an asm operand is not a constant that its constraint allows";
        case FE_ASM_OPERAND: return "the text of an asm statement names an operand that it does not have, or asks for it in an unknown form";
        case FE_ASM_LONG:    return "the text of an asm statement is too long";
        case FE_ASM_REG:     return "an asm operand that gpucc cannot put into such a register: it has more than 8 bytes, or it is a long double, or the register is an x87, MMX or mask register";
        case FE_OPERANDS:   return "this operator does not take operands of these types";
        case FE_COMPLEX_PARTS: return "__builtin_complex takes two floating-point numbers of the same type";
        case FE_ATOMIC:      return "no atomic access to objects of this type";
        case FE_TASK_VLA:    return "a task cannot copy an array of variable length; name it in a shared clause";
        case FE_ARRAY_INIT:  return "an array needs a list or a string to start with";
        case FE_VLA:         return "an array of variable length cannot be used here";
        case FE_INIT_TYPE:   return "the initial value has another type than the variable";
        case FE_VLA_JUMP:    return "a jump to a place behind the declaration of an array of variable length";
        case FE_PARALLEL:    return "a jump out of a parallel region or task, or too many variables in it";
        case FE_SPV_LARGE:   return "too large for one SPIR-V module";
        case FE_SPV_TYPE:    return "SPIR-V modules cannot have a type like this here (no bit fields; for Vulkan and OpenGL also no unions)";
        case FE_SPV_VECTOR:  return "Vulkan and OpenGL have vectors of 2, 3 and 4 components only";
        case FE_SPV_POINTER: return "Vulkan and OpenGL have no real pointers: a pointer has to stay in one buffer or array that is known when compiling";
        case FE_SPV_SPACE:   return "wrong address space: a variable outside of functions is constant, and pointers do not change between global, local, constant and private";
        case FE_SPV_OPERANDS: return "operands that this operator does not take";
        case FE_SPV_ARGS:    return "wrong number or type of arguments for";
        case FE_SPV_BODY:    return "no body in this file for the function";
        case FE_SPV_BUILTIN: return "no function, or no built-in function that gpucc knows for this target:";
        case FE_SPV_CONSTANT: return "this argument has to be a constant";
        case FE_SPV_CASE:    return "a case label has to be directly in the block of its switch, and with one value";
        case FE_SPV_GOTO:    return "OpenCL C has no goto here: SPIR-V needs structured control flow";
        case FE_SPV_GROUP:   return "in one file for Vulkan or OpenGL, either all kernels have reqd_work_group_size or none, and a function called by kernels of different sizes cannot ask for it";
        case FE_SPV_RECURSION: return "OpenCL C has no recursion";
        case FE_SPV_KERNEL:  return "a kernel returns void and is not called by other functions";
        case FE_SPV_LOCAL_INIT: return "a local variable has no initial value, and a constant one needs it:";
        case FE_SPV_VARIABLE: return "a variable outside of functions has to be constant";
        case FE_SPV_MEMORIES: return "in this kernel, one pointer or reference is used for different kinds of memory (global, local, private or constant); SPIR-V needs two";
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
        case FE_INCOMPLETE:  return "this needs the size of a struct or union that has no definition";
        case FE_ALIGN:       return "this alignment is not possible for a local variable, or for one with a cleanup function";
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
        case SE_COMPLEX:     return "gpucc has no complex integers, only complex floating-point numbers";
        default:             return "syntax error" + here;
    }
}

}  // namespace host_diag
