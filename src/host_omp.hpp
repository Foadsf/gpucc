#pragma once
// OpenMP for C, up to version 4.5. At run time, GNU libgomp or include/support/openmp.c does the work.
//
// 1. rewrite_pragmas() turns `#pragma omp parallel for` of a source file into `_Omp_(parallel for)`, of the same length,
//    so that the preprocessor passes it on and expands the macros in it.
// 2. lower() turns the preprocessed text into C. The code generator only knows how to run a block on the threads of a
//    team and how to run it as a task, see gen_outlined. Private variables are declared again in the block, loops
//    are divided by the number of the iteration, and the rest is calls of libgomp.
//
// `target` and `teams` run on this computer, with one team. What is missing is refused with an error message:
// user-defined reductions, reductions of tasks, doacross loops, and the additions of version 5.
#include <cctype>
#include <cstring>
#include <fstream>
#include <iterator>
#include <map>
#include <set>
#include <string>
#include <string_view>
#include <vector>

#include "host_diag.hpp"

namespace host_omp {

// Set by the driver for -fopenmp
inline bool& enabled() {
    static bool on = false;
    return on;
}

// ---- 1. Before the preprocessor ----

inline void rewrite_pragmas(char* s, size_t n) {
    auto blank = [](char c) { return c == ' ' || c == '\t'; };
    for (size_t at = 0; at + 10 < n;) {
        const char* hit = (const char*)memchr(s + at, '#', n - at);
        if (!hit) return;
        const size_t hash = (size_t)(hit - s);
        at = hash + 1;
        size_t b = hash;
        while (b > 0 && blank(s[b - 1])) b--;
        if (b > 0 && s[b - 1] != '\n') continue;
        size_t p = hash + 1;
        while (p < n && blank(s[p])) p++;
        if (n - p < 11 || memcmp(s + p, "pragma", 6) != 0 || !blank(s[p + 6])) continue;
        p += 6;
        while (p < n && blank(s[p])) p++;
        if (n - p < 4 || memcmp(s + p, "omp", 3) != 0 || isalnum((unsigned char)s[p + 3]) || s[p + 3] == '_') continue;
        p += 3;
        // The end of the directive, without a comment and with continued lines
        size_t end = p, q = p;
        while (q < n && s[q] != '\n') {
            if (s[q] == '\\' && q + 1 < n && (s[q + 1] == '\n' || (s[q + 1] == '\r' && q + 2 < n && s[q + 2] == '\n'))) {
                q += s[q + 1] == '\n' ? 2 : 3;
            } else if (s[q] == '/' && q + 1 < n && s[q + 1] == '/') {
                break;
            } else if (s[q] == '/' && q + 1 < n && s[q + 1] == '*') {
                q += 2;
                while (q + 1 < n && !(s[q] == '*' && s[q + 1] == '/')) q++;
                q = q + 2 < n ? q + 2 : n;
            } else {
                if (!blank(s[q]) && s[q] != '\r') end = q + 1;
                q++;
            }
        }
        // `#pragma omp` is longer than `_Omp_()`, so the text moves by one character at most.
        memmove(s + p - 1, s + p, end - p);
        s[end - 1] = ')';
        memset(s + hash, ' ', p - 1 - hash);
        memcpy(s + hash, "_Omp_(", 6);
        at = q;
    }
}

// ---- 2. After the preprocessor ----

class Lowering {
  public:
    Lowering(std::string_view text, const std::string& file) : file_(file) {
        text_ = replace_pragma_operators(text);
        tokenize();
        find_threadprivate();
    }

    // The text without directives. Reports errors with host_diag.
    std::string run() {
        std::string body = range(0, size());
        std::string head = DECLARATIONS;
        std::string tail;
        for (const std::string& name : criticals_) tail += "__attribute__((weak)) void *gpucc_omp_critical_" + name + ";\n";
        return head + body + "\n" + tail;
    }

    static bool needed(std::string_view text) {
        return text.find("_Omp_") != std::string_view::npos || text.find("_Pragma") != std::string_view::npos;
    }

  private:
    using Range = std::pair<size_t, size_t>;  // of tokens
    struct Token { size_t at, end; char kind; };  // kind: i = identifier, n = number, s = string, p = punctuation
    struct Clause { std::string name; Range args; bool has_args; };
    struct Directive {
        std::vector<std::string> names;
        std::vector<Clause> clauses;
        size_t at = 0;
        bool is(const char* n) const { for (const auto& x : names) if (x == n) return true; return false; }
        const Clause* get(const char* n) const { for (const auto& c : clauses) if (c.name == n) return &c; return nullptr; }
    };
    struct Loop {
        std::string type, var, lower, upper, step;
        std::string relation;
        bool down = false;
        Range body;
        std::string var_type() const { return type.empty() ? "__typeof__(" + var + ")" : type; }
    };
    struct Data { std::string before, wait, after, last, each; };  // see data()

    static constexpr const char* DECLARATIONS =
        "extern int omp_get_thread_num(void), omp_get_num_threads(void); extern void GOMP_barrier(void), GOMP_taskwait(void), "
        "GOMP_taskwait_depend(void **), GOMP_taskyield(void), GOMP_taskgroup_start(void), GOMP_taskgroup_end(void), "
        "GOMP_critical_start(void), GOMP_critical_end(void), GOMP_critical_name_start(void **), GOMP_critical_name_end(void **), "
        "GOMP_atomic_start(void), GOMP_atomic_end(void), GOMP_ordered_start(void), GOMP_ordered_end(void), "
        "GOMP_loop_end_nowait(void), GOMP_single_copy_end(void *); "
        "extern _Bool GOMP_single_start(void); extern void *GOMP_single_copy_start(void); "
        "extern _Bool GOMP_loop_dynamic_start(long, long, long, long, long *, long *), GOMP_loop_dynamic_next(long *, long *), "
        "GOMP_loop_guided_start(long, long, long, long, long *, long *), GOMP_loop_guided_next(long *, long *), "
        "GOMP_loop_runtime_start(long, long, long, long *, long *), GOMP_loop_runtime_next(long *, long *), "
        "GOMP_loop_ordered_static_start(long, long, long, long, long *, long *), GOMP_loop_ordered_static_next(long *, long *), "
        "GOMP_loop_ordered_dynamic_start(long, long, long, long, long *, long *), GOMP_loop_ordered_dynamic_next(long *, long *), "
        "GOMP_loop_ordered_guided_start(long, long, long, long, long *, long *), GOMP_loop_ordered_guided_next(long *, long *), "
        "GOMP_loop_ordered_runtime_start(long, long, long, long *, long *), GOMP_loop_ordered_runtime_next(long *, long *);\n";

    std::string file_, text_;
    std::vector<Token> t_;
    std::vector<size_t> match_;
    std::map<size_t, std::string> insert_;  // text to put in front of a token
    std::set<std::string> criticals_;
    int last_id_ = 0;

    // ---- Tokens ----
    size_t size() const { return t_.size(); }
    std::string_view tok(size_t i) const { return i < size() ? std::string_view(text_).substr(t_[i].at, t_[i].end - t_[i].at) : std::string_view(); }
    bool is(size_t i, const char* s) const { return tok(i) == s; }
    bool ident(size_t i) const { return i < size() && t_[i].kind == 'i'; }
    std::string source(Range r) const { return r.first < r.second ? text_.substr(t_[r.first].at, t_[r.second - 1].end - t_[r.first].at) : std::string(); }
    static std::string str(int n) { return std::to_string(n); }

    // `_Pragma("omp ...")` is `_Omp_(...)`, and other pragmas say nothing to this compiler.
    static std::string replace_pragma_operators(std::string_view s) {
        std::string out;
        size_t from = 0;
        for (size_t at; (at = s.find("_Pragma", from)) != std::string_view::npos;) {
            size_t p = at + 7;
            const bool word = (at > 0 && (isalnum((unsigned char)s[at - 1]) || s[at - 1] == '_')) || (p < s.size() && (isalnum((unsigned char)s[p]) || s[p] == '_'));
            auto skip = [&] { while (p < s.size() && isspace((unsigned char)s[p])) p++; };
            skip();
            if (word || p >= s.size() || s[p] != '(') { out.append(s.substr(from, at + 7 - from)); from = at + 7; continue; }
            p++; skip();
            std::string content;
            if (p < s.size() && s[p] == 'L') p++;
            if (p < s.size() && s[p] == '"') {
                for (p++; p < s.size() && s[p] != '"'; p++) {
                    if (s[p] == '\\' && p + 1 < s.size()) p++;
                    content += s[p];
                }
                p++;
            }
            skip();
            if (p < s.size() && s[p] == ')') p++;
            out.append(s.substr(from, at - from));
            size_t c = content.find_first_not_of(" \t");
            if (c != std::string::npos && content.compare(c, 3, "omp") == 0 && (c + 3 == content.size() || isspace((unsigned char)content[c + 3])))
                out += " _Omp_(" + content.substr(c + 3) + ") ";
            from = p;
        }
        out.append(s.substr(from));
        return out;
    }

    void tokenize() {
        static const char* const LONG[] = {"<<=", ">>=", "...", "->", "++", "--", "<<", ">>", "<=", ">=", "==", "!=", "&&", "||",
                                           "+=", "-=", "*=", "/=", "%=", "&=", "|=", "^="};
        const std::string& s = text_;
        std::vector<size_t> open;
        for (size_t i = 0; i < s.size();) {
            const unsigned char c = (unsigned char)s[i];
            if (isspace(c) || c == 0) { i++; continue; }
            size_t e = i + 1;
            char kind = 'p';
            if (isalpha(c) || c == '_' || c == '$' || c >= 0x80) {
                kind = 'i';
                while (e < s.size() && (isalnum((unsigned char)s[e]) || s[e] == '_' || s[e] == '$' || (unsigned char)s[e] >= 0x80)) e++;
            } else if (isdigit(c) || (c == '.' && e < s.size() && isdigit((unsigned char)s[e]))) {
                kind = 'n';
                while (e < s.size() && (isalnum((unsigned char)s[e]) || s[e] == '.' || s[e] == '_' ||
                       ((s[e] == '+' || s[e] == '-') && strchr("eEpP", s[e - 1]) && !(s[i] == '0' && (s[i + 1] == 'x' || s[i + 1] == 'X') && strchr("eE", s[e - 1]))))) e++;
            } else if (c == '"' || c == '\'') {
                kind = 's';
                while (e < s.size() && s[e] != (char)c && s[e] != '\n') e += s[e] == '\\' ? 2 : 1;
                e = e < s.size() ? e + 1 : s.size();
            } else {
                for (const char* l : LONG) if (s.compare(i, strlen(l), l) == 0) { e = i + strlen(l); break; }
            }
            match_.push_back(SIZE_MAX);
            if (kind == 'p' && (c == '(' || c == '[' || c == '{')) open.push_back(t_.size());
            if (kind == 'p' && (c == ')' || c == ']' || c == '}') && !open.empty()) {
                match_[t_.size()] = open.back();
                match_[open.back()] = t_.size();
                open.pop_back();
            }
            t_.push_back({i, e, kind});
            i = e;
        }
    }

    size_t behind(size_t i) const { return match_[i] == SIZE_MAX || match_[i] < i ? i + 1 : match_[i] + 1; }  // the bracket at i
    bool opens(size_t i) const { return i < size() && t_[i].kind == 'p' && (is(i, "(") || is(i, "[") || is(i, "{")); }

    // First token `what` in the range that is not in brackets, or the end of the range
    size_t find(Range r, const char* what) const {
        for (size_t i = r.first; i < r.second; i = opens(i) ? behind(i) : i + 1) if (is(i, what)) return i;
        return r.second;
    }
    std::vector<Range> split(Range r, const char* by) const {
        std::vector<Range> v;
        while (r.first < r.second) {
            const size_t e = find(r, by);
            if (e > r.first) v.push_back({r.first, e});
            r.first = e + 1;
        }
        return v;
    }
    bool same(Range a, Range b) const {
        if (a.second - a.first != b.second - b.first) return false;
        for (size_t i = 0; i < a.second - a.first; i++) if (tok(a.first + i) != tok(b.first + i)) return false;
        return true;
    }

    // ---- Errors ----
    static std::string without_blanks(std::string_view s) {
        std::string r;
        for (char c : s) if (!isspace((unsigned char)c) && c != '\\') r += c;
        return r;
    }
    void error(const Directive& d, const std::string& message) {
        std::string where = file_;
        std::ifstream in(file_, std::ios::binary);
        std::string original((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>()), line;
        const size_t open = d.at + 1;
        const std::string wanted = open < size() && match_[open] != SIZE_MAX ? without_blanks(source({open + 1, match_[open]})) : std::string();
        size_t number = 1;
        for (size_t b = 0; b < original.size() && !wanted.empty(); number++) {
            size_t e = original.find('\n', b);
            if (e == std::string::npos) e = original.size();
            line = without_blanks(std::string_view(original).substr(b, e - b));
            if (line.compare(0, 10, "#pragmaomp") == 0 && line.compare(10, wanted.size(), wanted) == 0) { where += ":" + std::to_string(number); break; }
            b = e + 1;
        }
        host_diag::error(where, "OpenMP: " + message);
    }

    // ---- Directives ----
    Directive parse(size_t at) {
        static const std::map<std::string, std::set<std::string>> NEXT = {
            {"parallel", {"for", "sections", "master", "masked", "loop"}}, {"for", {"simd"}}, {"master", {"taskloop"}}, {"masked", {"taskloop"}},
            {"taskloop", {"simd"}}, {"target", {"parallel", "teams", "simd", "data", "update", "enter", "exit"}}, {"enter", {"data"}}, {"exit", {"data"}},
            {"teams", {"distribute", "loop"}}, {"distribute", {"parallel", "simd"}}, {"declare", {"target", "simd", "reduction", "variant", "mapper"}},
            {"end", {"declare"}}, {"cancellation", {"point"}}};
        Directive d;
        d.at = at;
        const size_t end = match_[at + 1];
        size_t i = at + 2;
        while (i < end && ident(i)) {
            const std::string w(tok(i));
            if (!d.names.empty()) {
                auto it = NEXT.find(d.names.back());
                if (it == NEXT.end() || !it->second.count(w)) break;
            }
            d.names.push_back(w);
            i++;
        }
        if (!d.names.empty() && (d.names[0] == "critical" || d.names[0] == "threadprivate" || d.names[0] == "flush") && i < end && is(i, "(")) {
            d.clauses.push_back({"()", {i + 1, match_[i]}, true});
            i = behind(i);
        }
        while (i < end) {
            if (is(i, ",")) { i++; continue; }
            Clause c{std::string(tok(i)), {0, 0}, false};
            i++;
            if (i < end && is(i, "(")) { c.args = {i + 1, match_[i]}; c.has_args = true; i = behind(i); }
            d.clauses.push_back(c);
        }
        return d;
    }

    bool directive(size_t i) const { return is(i, "_Omp_") && is(i + 1, "(") && match_[i + 1] != SIZE_MAX; }

    static bool stands_alone(const Directive& d) {
        if (d.names.empty()) return true;
        const std::string& n = d.names[0];
        static const std::set<std::string> ALONE = {"barrier", "taskwait", "taskyield", "flush", "threadprivate", "declare", "end", "cancel",
                                                    "cancellation", "requires", "assumes", "nothing", "error"};
        if (ALONE.count(n)) return true;
        if (n == "ordered") return d.get("depend") || d.get("doacross");
        return n == "target" && (d.is("update") || d.is("enter") || d.is("exit"));
    }

    // The token behind the statement at i
    size_t statement_end(size_t i) {
        if (i >= size()) return size();
        if (directive(i)) {
            const size_t next = behind(i + 1);
            return stands_alone(parse(i)) ? next : statement_end(next);
        }
        if (is(i, "{")) return behind(i);
        if (is(i, "if")) {
            size_t e = statement_end(behind(i + 1));
            return is(e, "else") ? statement_end(e + 1) : e;
        }
        if (is(i, "for") || is(i, "while") || is(i, "switch")) return statement_end(behind(i + 1));
        if (is(i, "do")) {
            const size_t e = statement_end(i + 1);
            return std::min(find({e, size()}, ";") + 1, size());
        }
        if (is(i, "case")) return statement_end(find({i, size()}, ":") + 1);
        if (ident(i) && is(i + 1, ":")) return statement_end(i + 2);
        return std::min(find({i, size()}, ";") + 1, size());
    }

    // Clauses that would be ignored, and jumps into or out of the statement a directive belongs to, which would skip
    // the code around it
    void check(const Directive& d, Range s) {
        static const std::set<std::string> CLAUSES = {
            "()", "acq_rel", "acquire", "affinity", "aligned", "align", "allocate", "allocator", "at", "bind", "capture", "collapse", "compare", "copyin",
            "copyprivate", "default", "defaultmap", "depend", "destroy", "detach", "device", "device_type", "dist_schedule", "doacross", "enter", "exclusive",
            "fail", "filter", "final", "firstprivate", "from", "full", "grainsize", "has_device_addr", "hint", "holds", "if", "in_reduction", "inbranch",
            "inclusive", "is_device_ptr", "lastprivate", "linear", "link", "map", "match", "mergeable", "message", "nogroup", "nontemporal", "notinbranch",
            "nowait", "num_tasks", "num_teams", "num_threads", "order", "ordered", "partial", "priority", "private", "proc_bind", "read", "reduction",
            "relaxed", "safelen", "schedule", "seq_cst", "severity", "shared", "simd", "simdlen", "sizes", "task_reduction", "thread_limit", "threads",
            "to", "untied", "update", "use_device_addr", "use_device_ptr", "uses_allocators", "weak", "write"};
        const std::string first = d.names.empty() ? "" : d.names[0];
        if (first != "declare" && first != "requires" && first != "assumes" && first != "end" && first != "cancel" && first != "cancellation")
            for (const Clause& c : d.clauses) if (!CLAUSES.count(c.name)) error(d, "unknown clause '" + c.name + "'");
        if (stands_alone(d) || s.first >= s.second) return;
        size_t from = s.first;
        const bool loop = d.is("for") || d.is("simd") || d.is("distribute") || d.is("loop") || d.is("taskloop");
        if (loop && is(from, "for")) from = behind(from + 1);
        std::set<std::string> targets, labels;
        exits(d, from, s.second, false, loop, targets);
        for (size_t i = from; i < s.second; i++) if (label(i)) labels.insert(std::string(tok(i)));
        for (const std::string& t : targets) if (!labels.count(t)) error(d, "'goto " + t + "' leaves the statement");
        if (labels.empty()) return;
        size_t begin = 0;
        while (begin < s.first && behind(begin) <= s.first) begin = behind(begin);  // the function around the directive
        for (size_t i = begin; i < size() && i < behind(begin); i++) {
            if ((i < s.first || i >= s.second) && is(i, "goto") && labels.count(std::string(tok(i + 1)))) error(d, "'goto " + std::string(tok(i + 1)) + "' jumps into the statement");
        }
    }
    bool label(size_t i) const { return ident(i) && is(i + 1, ":") && i > 0 && (is(i - 1, ";") || is(i - 1, "{") || is(i - 1, "}") || is(i - 1, ":") || is(i - 1, ")")) && !is(i, "default"); }
    void exits(const Directive& d, size_t i, size_t end, bool may_break, bool may_continue, std::set<std::string>& targets) {
        while (i < end) {
            if (directive(i)) { i = behind(i + 1); continue; }
            const bool repeats = is(i, "for") || is(i, "while") || is(i, "do"), chooses = is(i, "switch");
            if (repeats || chooses) {
                const size_t b = is(i, "do") ? i + 1 : behind(i + 1), e = std::min(statement_end(b), end);
                exits(d, b, e, true, may_continue || repeats, targets);
                i = std::max(e, i + 1);
                if (is(i, "while") && is(b - 1, "do")) i = behind(i + 1);
                continue;
            }
            if (is(i, "return") || (is(i, "break") && !may_break) || (is(i, "continue") && !may_continue)) error(d, "'" + std::string(tok(i)) + "' leaves the statement");
            if (is(i, "goto") && ident(i + 1)) targets.insert(std::string(tok(i + 1)));
            i++;
        }
    }

    // Text of the tokens, with the directives in it lowered
    std::string range(size_t from, size_t to) {
        std::string out;
        size_t done = from < size() ? (from == 0 ? 0 : t_[from].at) : text_.size();
        for (size_t i = from; i < to;) {
            auto in = insert_.find(i);
            if (in != insert_.end()) {
                out.append(text_, done, t_[i].at - done);
                out += in->second;
                done = t_[i].at;
            }
            if (!directive(i)) { i++; continue; }
            out.append(text_, done, t_[i].at - done);
            const Directive d = parse(i);
            const size_t next = behind(i + 1), end = stands_alone(d) ? next : std::min(statement_end(next), to);
            check(d, {next, end});
            out += construct(d, {next, end});
            i = end;
            done = i > from ? t_[i - 1].end : done;
        }
        if (to > from) out.append(text_, done, (to == size() ? text_.size() : t_[to - 1].end) - std::min(done, to == size() ? text_.size() : t_[to - 1].end));
        return out;
    }
    std::string body(Range r) { return r.first < r.second ? "\n" + range(r.first, r.second) + "\n" : ";"; }

    // ---- Clauses ----
    std::vector<std::string> names(const Directive& d, const char* clause) const {
        std::vector<std::string> v;
        for (const Clause& c : d.clauses) if (c.name == clause) for (Range r : split(c.args, ",")) v.push_back(source(r));
        return v;
    }
    // Argument of `if(parallel: x)` or `if(x)` for one construct
    std::string condition(const Directive& d, const char* construct) const {
        static const std::set<std::string> WORDS = {"parallel", "task", "taskloop", "target", "simd", "cancel", "data", "enter", "exit", "update", "teams"};
        for (const Clause& c : d.clauses) {
            if (c.name != "if") continue;
            Range r = c.args;
            size_t p = r.first;
            while (p < r.second && ident(p) && WORDS.count(std::string(tok(p)))) p++;
            if (p > r.first && is(p, ":")) {
                if (!is(r.first, construct)) continue;
                r.first = p + 1;
            }
            return source(r);
        }
        return "";
    }
    std::string argument(const Directive& d, const char* clause, const char* otherwise) const {
        const Clause* c = d.get(clause);
        if (!c || !c->has_args) return otherwise;
        Range r = c->args;
        if (is(r.first, "strict") && is(r.first + 1, ":")) r.first += 2;
        return source(r);
    }

    // Declarations for private, firstprivate, lastprivate, linear and reduction. `before` goes in front of the
    // code of a thread and `after` behind it; `last` is for the thread with the last iteration, `each` for every one.
    Data data(const Directive& d, const std::set<std::string>& loop_vars = {}) {
        const std::string id = str(++last_id_) + "_";
        Data r;
        std::set<std::string> first, last;
        std::string copies, shadows;
        for (const std::string& x : names(d, "lastprivate")) {
            const size_t colon = x.rfind(':');  // lastprivate(conditional: x)
            if (colon != std::string::npos) { error(d, "lastprivate(conditional:) is not supported"); continue; }
            last.insert(x);
        }
        for (const std::string& x : names(d, "firstprivate")) first.insert(x);
        for (const Clause& c : d.clauses) {
            if (c.name != "linear" || !c.has_args) continue;
            const size_t colon = find(c.args, ":");
            const std::string step = colon < c.args.second ? source({colon + 1, c.args.second}) : "1";
            for (Range v : split({c.args.first, colon}, ",")) {
                const std::string x = source(v);
                if (loop_vars.count(x)) continue;
                first.insert(x);
                last.insert(x);
                r.each += x + " = __omp_f" + id + x + " + (long)__omp_k * (" + step + "); ";
                r.last += x + " = __omp_f" + id + x + " + (long)__omp_n * (" + step + "); ";
            }
        }
        for (const std::string& x : last) {
            copies += "__typeof__(" + x + ") *__omp_l" + id + x + " = &" + x + "; ";
            if (!loop_vars.count(x)) r.last += "__builtin_memcpy(__omp_l" + id + x + ", &" + x + ", sizeof(" + x + ")); ";
            else r.last += "*__omp_l" + id + x + " = __omp_end_" + x + "; ";
        }
        for (const std::string& x : first) {
            copies += "__typeof__(" + x + ") __omp_f" + id + x + " = " + x + "; ";
            shadows += like(x) + x + " = __omp_f" + id + x + "; ";
        }
        for (const std::string& x : last) if (!first.count(x) && !loop_vars.count(x)) shadows += like(x) + x + "; ";
        for (const std::string& x : names(d, "private")) if (!loop_vars.count(x)) shadows += like(x) + x + "; ";
        for (const Clause& c : d.clauses) if (c.name == "reduction") reduction(d, c, id, copies, shadows, r.after);
        if (!r.after.empty()) r.after = "GOMP_atomic_start(); " + r.after + "GOMP_atomic_end(); ";
        r.before = copies + shadows;
        // Every thread has to read a variable before the one with the last iteration writes it.
        for (const std::string& x : first) if (last.count(x)) { r.wait = "GOMP_barrier(); "; break; }
        return r;
    }

    // Is there something like `int x[` in front of the directive? The code for arrays is right for other variables too,
    // but slower.
    bool looks_like_array(const std::string& x, size_t before) const {
        for (size_t i = before; i-- > 1;) if (is(i + 1, "[") && tok(i) == x && (ident(i - 1) || is(i - 1, "*") || is(i - 1, ","))) return true;
        return false;
    }

    void reduction(const Directive& d, const Clause& c, const std::string& id, std::string& copies, std::string& shadows, std::string& after) {
        static const std::map<std::string, const char*> IDENTITY = {{"+", "0"}, {"-", "0"}, {"|", "0"}, {"^", "0"}, {"||", "0"},
                                                                    {"*", "1"}, {"&&", "1"}, {"&", "-1"}, {"min", ""}, {"max", ""}};
        const size_t colon = find(c.args, ":");
        Range op_range{c.args.first, colon};
        for (Range part : split(op_range, ",")) {
            if (is(part.first, "inscan") || is(part.first, "task")) { error(d, "this kind of reduction is not supported"); return; }
            op_range = part;
        }
        const std::string op = source(op_range);
        auto identity = IDENTITY.find(op);
        if (colon >= c.args.second || identity == IDENTITY.end()) { error(d, "reduction with '" + op + "' is not supported"); return; }
        for (Range v : split({colon + 1, c.args.second}, ",")) {
            const std::string x(tok(v.first)), p = "__omp_r" + id + x;
            auto combine = [&](const std::string& all, const std::string& mine) {
                if (op == "min") return "if (" + mine + " < " + all + ") " + all + " = " + mine + "; ";
                if (op == "max") return "if (" + mine + " > " + all + ") " + all + " = " + mine + "; ";
                return all + " = " + all + " " + (op == "-" ? "+" : op) + " " + mine + "; ";
            };
            if (v.second - v.first == 1 && looks_like_array(x, d.at)) {
                const std::string i = "__omp_i" + id + x, loop = "for (unsigned long " + i + " = 0; " + i + " < sizeof(" + x + ") / sizeof(*" + p + "); " + i + "++) ", mine = "__gpucc_atomic(7, &" + x + ")[" + i + "]";
                copies += "__typeof__(__gpucc_atomic(7, &" + x + ")) " + p + " = __gpucc_atomic(7, &" + x + "); ";
                shadows += like(x) + x + "; " + loop + mine + " = " + (*identity->second ? identity->second : p + "[" + i + "]") + "; ";
                after += loop + "{ " + combine(p + "[" + i + "]", mine) + "} ";
                continue;
            }
            if (v.second - v.first == 1) {
                copies += "__typeof__(" + x + ") *" + p + " = &" + x + "; ";
                // Every value that a minimum had before is a good start for it.
                shadows += like(x) + x + " = " + (*identity->second ? identity->second : "*" + p) + "; ";
                after += combine("*" + p, x);
                continue;
            }
            // A section `a[from:count]`. The thread's elements are on its stack, and `a` points so that indices are right.
            const size_t close = match_[v.first + 1];
            if (!is(v.first + 1, "[") || close + 1 != v.second) { error(d, "a reduction can only have variables and sections with one dimension"); return; }
            const size_t mid = find({v.first + 2, close}, ":");
            const std::string from = mid > v.first + 2 && mid < close ? source({v.first + 2, mid}) : mid == close ? source({v.first + 2, close}) : "0";
            const std::string count = mid == close ? "1" : source({mid + 1, close});
            if (count.empty()) { error(d, "the length of the section is missing"); return; }
            const std::string n = "__omp_n" + id + x, mine = "__omp_b" + id + x, i = "__omp_i" + id + x;
            copies += "__typeof__(&(" + x + ")[0]) " + p + " = &(" + x + ")[" + from + "]; long " + p + "_o = " + from + "; long " + n + " = " + count + "; __typeof__((" + x + ")[0]) " + mine + "[" + n + "]; "
                      "for (long " + i + " = 0; " + i + " < " + n + "; " + i + "++) " + mine + "[" + i + "] = " + (*identity->second ? identity->second : p + "[" + i + "]") + "; ";
            shadows += "__typeof__(&" + mine + "[0]) " + x + " = " + mine + " - " + p + "_o; ";
            after += "for (long " + i + " = 0; " + i + " < " + n + "; " + i + "++) { " + combine(p + "[" + i + "]", mine + "[" + i + "]") + "} ";
        }
    }

    // The start of a declaration of a variable like x, with the alignment that x has been declared with
    static std::string like(const std::string& x) { return "_Alignas(__alignof__(" + x + ")) __typeof__(" + x + ") "; }

    // ---- Constructs ----
    static Directive without(const Directive& d, const std::set<std::string>& names, const std::set<std::string>& clauses) {
        Directive r = d;
        r.names.clear();
        r.clauses.clear();
        for (const auto& n : d.names) if (!names.count(n)) r.names.push_back(n);
        for (const auto& c : d.clauses) if (!clauses.count(c.name)) r.clauses.push_back(c);
        return r;
    }

    std::string construct(const Directive& d0, Range s) {
        // On this computer there is one device and one team.
        Directive d = without(d0, {"target", "teams", "distribute", "data"}, {"map", "device", "defaultmap", "is_device_ptr", "use_device_ptr", "use_device_addr",
                                  "has_device_addr", "num_teams", "thread_limit", "dist_schedule", "proc_bind", "allocate", "uses_allocators", "aligned", "safelen",
                                  "simdlen", "nontemporal", "bind", "order"});
        if (stands_alone(d0)) return standalone(d0);
        if (d0.is("target") && d0.get("depend")) {
            std::string dep;
            depend(d0, dep);
            dep += "GOMP_taskwait_depend(__omp_d" + str(last_id_) + "); ";
            return "{ { " + dep + "} " + construct(without(d0, {}, {"depend"}), s) + " }";
        }
        if (d.names.empty()) {
            if (d0.is("distribute")) return sequential(d, s);
            if (d0.is("data")) return "{" + range(s.first, s.second) + "}";
            const Data v = data(d);
            return "{ " + v.before + body(s) + v.after + "}";
        }
        const std::string first = d.names[0];
        if (first == "parallel") return parallel(d, s);
        if (first == "for") return loop(d, s);
        if (first == "loop" || first == "simd") return sequential(d, s);
        if (first == "sections") return sections(d, s);
        if (first == "section") { error(d, "'section' outside of 'sections'"); return range(s.first, s.second); }
        if (first == "single") return single(d, s);
        if (first == "master" || first == "masked") {
            const std::string who = argument(d, "filter", "0");
            Directive inner = without(d, {"master", "masked"}, {"filter"});
            return "{ if (omp_get_thread_num() == (" + who + ")) " + (inner.names.empty() ? "{" + body(s) + "}" : construct(inner, s)) + " }";
        }
        if (first == "critical") return critical(d, s);
        if (first == "atomic") return atomic(d, s);
        if (first == "ordered") return "{ GOMP_ordered_start(); {" + body(s) + "} GOMP_ordered_end(); }";
        if (first == "task") return task(d, s);
        if (first == "taskloop") return taskloop(d, s);
        if (first == "taskgroup") {
            if (d.get("task_reduction")) error(d, "reductions of tasks are not supported");
            return "{ GOMP_taskgroup_start(); {" + body(s) + "} GOMP_taskgroup_end(); }";
        }
        error(d, "'" + first + "' is not supported");
        return range(s.first, s.second);
    }

    std::string standalone(const Directive& d) {
        if (d.names.empty()) { error(d, "a directive was expected"); return ""; }
        const std::string& n = d.names[0];
        if (n == "barrier") return "{ GOMP_barrier(); }";
        if (n == "taskyield") return "{ GOMP_taskyield(); }";
        if (n == "flush") return "{ __gpucc_atomic(2); }";
        if (n == "taskwait" || (n == "target" && d.get("depend"))) {
            std::string dep;
            if (!depend(d, dep)) return "{ GOMP_taskwait(); }";
            return "{ " + dep + "GOMP_taskwait_depend(__omp_d" + str(last_id_) + "); }";
        }
        if (n == "ordered") error(d, "doacross loops are not supported");
        if (d.is("reduction") || d.is("mapper")) error(d, "'" + n + " " + d.names.back() + "' is not supported");
        if (n == "error") error(d, "this directive asks for an error");
        return "";  // the others change nothing here; `cancel` does nothing unless OMP_CANCELLATION is set
    }

    std::string parallel(const Directive& d, Range s) {
        const std::string cond = condition(d, "parallel"), threads = argument(d, "num_threads", "0");
        std::string out = "{ ", copyin;
        const std::string id = str(++last_id_) + "_";
        for (const std::string& x : names(d, "copyin")) {
            out += "__typeof__(" + x + ") *__omp_c" + id + x + " = &" + x + "; ";
            copyin += "if (__omp_c" + id + x + " != &" + x + ") __builtin_memcpy(&" + x + ", __omp_c" + id + x + ", sizeof(" + x + ")); ";
        }
        if (!copyin.empty()) copyin += "GOMP_barrier(); ";
        out += "__gpucc_parallel(" + (cond.empty() ? threads : "(" + cond + ") ? (" + threads + ") : 1") + ") { " + copyin;
        Directive inner = without(d, {"parallel"}, {"num_threads", "if", "copyin", "default", "shared"});
        if (inner.names.empty()) {
            const Data v = data(inner);
            out += v.before + "{" + body(s) + "} " + v.after;
        } else {
            if (inner.names[0] == "loop") inner.names[0] = "for";
            if (inner.names[0] == "for" || inner.names[0] == "sections") inner.clauses.push_back({"nowait", {0, 0}, false});  // the team waits at the end anyway
            else if (inner.names[0] == "taskloop" || inner.names[0] == "master" || inner.names[0] == "masked") {
                for (const Clause& c : d.clauses) if (c.name == "shared" || c.name == "default") inner.clauses.push_back(c);
            }
            out += construct(inner, s);
        }
        return out + "} }";
    }

    // The `n` loops of a loop construct at s
    bool loops(const Directive& d, Range s, int n, std::vector<Loop>& v) {
        size_t i = s.first;
        for (int k = 0; k < n; k++) {
            while (is(i, "{") && k > 0) i++;
            if (!is(i, "for") || !is(i + 1, "(")) { error(d, "a 'for' loop must follow"); return false; }
            const size_t close = match_[i + 1];
            Loop l;
            const size_t semi1 = find({i + 2, close}, ";"), semi2 = find({semi1 + 1, close}, ";");
            const Range init{i + 2, semi1}, cond{semi1 + 1, semi2}, incr{semi2 + 1, close};
            const size_t eq = find(init, "=");
            auto odd = [&] { error(d, "the number of iterations of this loop is not known in advance"); return false; };
            if (semi2 >= close || eq >= semi1 || eq == init.first || !ident(eq - 1) || find(init, ",") != semi1) return odd();
            l.var = std::string(tok(eq - 1));
            l.type = source({init.first, eq - 1});
            l.lower = source({eq + 1, semi1});
            for (const char* rel : {"<", "<=", ">", ">=", "!="}) {
                const size_t r = find(cond, rel);
                if (r == cond.second) continue;
                const Range left{cond.first, r}, right{r + 1, cond.second};
                if (left.second - left.first == 1 && tok(left.first) == l.var) { l.relation = rel; l.upper = source(right); }
                else if (right.second - right.first == 1 && tok(right.first) == l.var) {
                    l.relation = !strcmp(rel, "<") ? ">" : !strcmp(rel, "<=") ? ">=" : !strcmp(rel, ">") ? "<" : !strcmp(rel, ">=") ? "<=" : "!=";
                    l.upper = source(left);
                }
                break;
            }
            if (l.relation.empty()) return odd();
            const size_t a = incr.first, count = incr.second - incr.first;
            bool minus = false;
            if (count == 2 && (is(a, "++") || is(a, "--")) && tok(a + 1) == l.var) { l.step = "1"; minus = is(a, "--"); }
            else if (count == 2 && tok(a) == l.var && (is(a + 1, "++") || is(a + 1, "--"))) { l.step = "1"; minus = is(a + 1, "--"); }
            else if (count > 2 && tok(a) == l.var && (is(a + 1, "+=") || is(a + 1, "-="))) { l.step = source({a + 2, incr.second}); minus = is(a + 1, "-="); }
            else if (count > 4 && tok(a) == l.var && is(a + 1, "=") && tok(a + 2) == l.var && (is(a + 3, "+") || is(a + 3, "-"))) { l.step = source({a + 4, incr.second}); minus = is(a + 3, "-"); }
            else if (count > 4 && tok(a) == l.var && is(a + 1, "=") && is(incr.second - 2, "+") && tok(incr.second - 1) == l.var) l.step = source({a + 2, incr.second - 2});
            else return odd();
            l.down = l.relation[0] == '>' || (l.relation == "!=" && minus);
            if (minus != l.down) l.step = "-(" + l.step + ")";
            l.body = {close + 1, statement_end(close + 1)};
            i = close + 1;
            v.push_back(l);
        }
        // Loops that belong together have nothing between them.
        for (int k = 0; k + 1 < n; k++) {
            Range r = v[k].body;
            while (is(r.first, "{") && match_[r.first] == r.second - 1) { r.first++; r.second--; }
            if (statement_end(r.first) != r.second) { error(d, "only a loop can be in the body of a loop that is collapsed"); return false; }
            for (int m = 0; m <= k; m++) {
                for (const std::string* text : {&v[k + 1].lower, &v[k + 1].upper}) {
                    for (size_t p = text->find(v[m].var); p != std::string::npos; p = text->find(v[m].var, p + 1)) {
                        auto word = [&](size_t q) { return q < text->size() && (isalnum((unsigned char)(*text)[q]) || (*text)[q] == '_'); };
                        if (!word(p + v[m].var.size()) && (p == 0 || !word(p - 1))) { error(d, "the limits of a collapsed loop cannot depend on the loop around it"); return false; }
                    }
                }
            }
        }
        return true;
    }

    // Limits of the loops as variables, and the number of iterations of all together in __omp_n
    std::string limits(const std::vector<Loop>& v) {
        std::string out, product;
        for (size_t k = 0; k < v.size(); k++) {
            const Loop& l = v[k];
            const std::string i = str((int)k), lb = "__omp_lb" + i, ub = "__omp_ub" + i, st = "__omp_st" + i;
            out += l.var_type() + " " + lb + " = " + l.lower + "; __auto_type " + ub + " = (" + l.upper + "); long " + st + " = " + l.step + "; ";
            const std::string diff = l.down ? "(" + lb + " + 0L) - (" + ub + " + 0L)" : "(" + ub + " + 0L) - (" + lb + " + 0L)";
            const bool closed = l.relation == "<=" || l.relation == ">=";
            out += "unsigned long __omp_n" + i + " = " + lb + " " + l.relation + " " + ub + " ? (" + diff + (closed ? "" : l.relation == "!=" ? "" : " + " + st + " - 1") + ") / " + st + (closed ? " + 1" : "") + " : 0; ";
            product += (k ? " * " : "") + ("__omp_n" + i);
        }
        return out + "unsigned long __omp_n = " + product + "; ";
    }

    // Runs the iterations from `from` to `to`
    std::string iterations(const std::vector<Loop>& v, const std::string& from, const std::string& to, const std::string& each) {
        std::string out = "{ ", step, vars;
        const size_t n = v.size();
        if (n > 1) {
            // Each loop has a counter. Division is only needed for the first iteration.
            out += "unsigned long __omp_x = " + from + "; ";
            for (size_t k = n; k-- > 0;) out += "unsigned long __omp_i" + str((int)k) + " = " + (k ? "__omp_n" + str((int)k) + " ? __omp_x % __omp_n" + str((int)k) + " : 0" : "__omp_x") + "; " + (k ? "if (__omp_n" + str((int)k) + ") __omp_x /= __omp_n" + str((int)k) + "; " : "");
            for (size_t k = 0; k < n; k++) step = k == 0 ? "++__omp_i0" : "++__omp_i" + str((int)k) + " < __omp_n" + str((int)k) + " || (__omp_i" + str((int)k) + " = 0, " + step + ")";
            step = ", " + step;
        }
        for (size_t k = 0; k < n; k++) {
            const std::string i = str((int)k), count = n > 1 ? "__omp_i" + i : "__omp_k";
            vars += v[k].var_type() + " " + v[k].var + " = __omp_lb" + i + (v[k].down ? " - " : " + ") + "(long)" + count + (v[k].step == "1" ? "" : " * __omp_st" + i) + "; ";
        }
        return out + "for (unsigned long __omp_k = " + from + "; __omp_k < " + to + "; ++__omp_k" + step + ") { " + vars + each + body(v.back().body) + "} } ";
    }
    static std::string ends(const std::vector<Loop>& v) {  // values of the loop variables behind the loops, for lastprivate
        std::string out;
        for (size_t k = 0; k < v.size(); k++) {
            const std::string i = str((int)k);
            out += v[k].var_type() + " __omp_end_" + v[k].var + " = __omp_lb" + i + (v[k].down ? " - " : " + ") + "(long)__omp_n" + i + " * __omp_st" + i + "; ";
        }
        return out;
    }
    int collapse(const Directive& d) {
        const std::string n = argument(d, "collapse", "1");
        const int value = atoi(n.c_str());
        if (value >= 1 && value <= 64) return value;
        error(d, "collapse needs a number");
        return 1;
    }

    std::string loop(const Directive& d, Range s) {
        std::vector<Loop> v;
        if (!loops(d, s, collapse(d), v)) return ";";
        std::set<std::string> vars;
        for (const Loop& l : v) vars.insert(l.var);
        const Data env = data(d, vars);
        std::string kind = "static", chunk;
        if (const Clause* c = d.get("schedule")) {
            Range r = c->args;
            const size_t colon = find(r, ":");
            if (colon < r.second) r.first = colon + 1;  // monotonic, nonmonotonic, simd
            const std::vector<Range> parts = split(r, ",");
            if (!parts.empty()) kind = source(parts[0]);
            if (parts.size() > 1) chunk = source(parts[1]);
        }
        const Clause* ordered = d.get("ordered");
        if (ordered && ordered->has_args) error(d, "doacross loops are not supported");
        if (kind == "auto") kind = "static";
        if (kind != "static" && kind != "dynamic" && kind != "guided" && kind != "runtime") { error(d, "unknown schedule '" + kind + "'"); return ";"; }
        // The chunk is outside of the scope of the private variables.
        std::string out = "{ " + limits(v) + "long __omp_c = " + (chunk.empty() ? kind == "static" ? "0" : "1" : chunk) + "; " + (env.last.empty() ? "" : "_Bool __omp_last = 0; ") + env.before + env.wait;
        const std::string mark = env.last.empty() ? "" : "if (__omp_e == __omp_n) __omp_last = 1; ";
        if (kind == "static" && !ordered) {
            out += "unsigned long __omp_p = omp_get_num_threads(), __omp_t = omp_get_thread_num(); ";
            if (chunk.empty()) {
                out += "unsigned long __omp_q = __omp_n / __omp_p, __omp_r = __omp_n % __omp_p; if (__omp_t < __omp_r) { __omp_q++; __omp_r = 0; } "
                       "unsigned long __omp_s = __omp_q * __omp_t + __omp_r, __omp_e = __omp_s + __omp_q; if (__omp_s < __omp_e) { " + mark + iterations(v, "__omp_s", "__omp_e", env.each) + "} ";
            } else {
                out += "for (unsigned long __omp_s = __omp_t * __omp_c; __omp_s < __omp_n; __omp_s += __omp_p * __omp_c) { "
                       "unsigned long __omp_e = __omp_s + __omp_c < __omp_n ? __omp_s + __omp_c : __omp_n; " + mark + iterations(v, "__omp_s", "__omp_e", env.each) + "} ";
            }
        } else {
            const std::string f = std::string("GOMP_loop_") + (ordered ? "ordered_" : "") + kind;
            out += "long __omp_s, __omp_e; if (" + f + "_start(0, __omp_n, 1, " + (kind == "runtime" ? "" : "__omp_c, ") + "&__omp_s, &__omp_e)) do { " + mark +
                   iterations(v, "__omp_s", "__omp_e", env.each) + "} while (" + f + "_next(&__omp_s, &__omp_e)); GOMP_loop_end_nowait(); ";
        }
        if (!env.last.empty()) out += "if (__omp_last) { " + ends(v) + env.last + "} ";
        return out + env.after + (d.get("nowait") ? "" : "GOMP_barrier(); ") + "}";
    }

    // simd, distribute and loop: one thread runs all iterations in order, which needs no change to the loop.
    std::string sequential(const Directive& d, Range s) {
        std::string shadows, copies;
        const std::string id = str(++last_id_) + "_";
        for (const std::string& x : names(d, "private")) shadows += like(x) + x + "; ";
        for (const std::string& x : names(d, "firstprivate")) {
            copies += "__typeof__(" + x + ") __omp_f" + id + x + " = " + x + "; ";
            shadows += like(x) + x + " = __omp_f" + id + x + "; ";
        }
        return "{ " + copies + shadows + body(s) + "}";
    }

    std::string sections(const Directive& d, Range s) {
        if (!is(s.first, "{")) { error(d, "a block must follow"); return ";"; }
        const size_t end = match_[s.first];
        std::vector<Range> parts;
        size_t from = s.first + 1;
        for (size_t i = from; i < end;) {
            if (directive(i) && parse(i).is("section")) {
                if (i > from) parts.push_back({from, i});
                const size_t b = behind(i + 1), e = statement_end(b);
                parts.push_back({b, e});
                from = i = e;
            } else {
                i = statement_end(i);
            }
        }
        if (from < end) parts.push_back({from, end});
        const Data env = data(d);
        const std::string n = str((int)parts.size());
        std::string out = "{ " + std::string(env.last.empty() ? "" : "_Bool __omp_last = 0; ") + env.before + env.wait + "long __omp_s, __omp_e; if (GOMP_loop_dynamic_start(0, " + n + ", 1, 1, &__omp_s, &__omp_e)) do { ";
        for (size_t i = 0; i < parts.size(); i++) {
            out += "if (__omp_s == " + str((int)i) + ") { " + (env.last.empty() || i + 1 < parts.size() ? "" : "__omp_last = 1; ") + body(parts[i]) + "} ";
        }
        out += "} while (GOMP_loop_dynamic_next(&__omp_s, &__omp_e)); GOMP_loop_end_nowait(); ";
        if (!env.last.empty()) out += "if (__omp_last) { " + env.last + "} ";
        return out + env.after + (d.get("nowait") ? "" : "GOMP_barrier(); ") + "}";
    }

    std::string single(const Directive& d, Range s) {
        const Data env = data(d);
        const std::vector<std::string> copies = names(d, "copyprivate");
        const std::string wait = d.get("nowait") ? "" : "GOMP_barrier(); ";
        if (copies.empty()) return "{ if (GOMP_single_start()) { " + env.before + "{" + body(s) + "} } " + wait + "}";
        std::string give, take;
        for (size_t i = 0; i < copies.size(); i++) {
            give += "__omp_m[" + str((int)i) + "] = &" + copies[i] + "; ";
            take += "__builtin_memcpy(&" + copies[i] + ", __omp_g[" + str((int)i) + "], sizeof(" + copies[i] + ")); ";
        }
        return "{ void *__omp_m[" + str((int)copies.size()) + "]; void **__omp_g = GOMP_single_copy_start(); if (!__omp_g) { { " + env.before + "{" + body(s) + "} } " + give +
               "GOMP_single_copy_end(__omp_m); } else { " + take + "} GOMP_barrier(); }";
    }

    std::string critical(const Directive& d, Range s) {
        const Clause* c = d.get("()");
        if (!c) return "{ GOMP_critical_start(); {" + body(s) + "} GOMP_critical_end(); }";
        const std::string name = source(c->args);
        criticals_.insert(name);
        const std::string var = "gpucc_omp_critical_" + name;
        return "{ extern void *" + var + "; GOMP_critical_name_start(&" + var + "); {" + body(s) + "} GOMP_critical_name_end(&" + var + "); }";
    }

    // ---- Atomic ----
    struct Update { Range x{0, 0}, value{0, 0}; std::string op; bool reversed = false, step = false, prefix = false, ok = false; };

    // `x++`, `x op= e`, `x = x op e`, `x = e op x`; the range has no semicolon
    Update update(Range r) const {
        static const std::set<std::string> OPS = {"+", "-", "*", "/", "&", "|", "^", "<<", ">>"};
        Update u;
        while (is(r.first, "(") && match_[r.first] == r.second - 1) { r.first++; r.second--; }
        if (r.second <= r.first + 1) return u;
        if (is(r.first, "++") || is(r.first, "--")) { u = {{r.first + 1, r.second}, {0, 0}, std::string(tok(r.first).substr(0, 1)), false, true, true, true}; return u; }
        if (is(r.second - 1, "++") || is(r.second - 1, "--")) { u = {{r.first, r.second - 1}, {0, 0}, std::string(tok(r.second - 1).substr(0, 1)), false, true, false, true}; return u; }
        for (const std::string& op : OPS) {
            const size_t at = find(r, (op + "=").c_str());
            if (at < r.second) { u = {{r.first, at}, {at + 1, r.second}, op, false, false, true, true}; return u; }
        }
        const size_t eq = find(r, "=");
        if (eq == r.second) return u;
        u.x = {r.first, eq};
        const size_t len = eq - r.first, b = eq + 1;
        if (r.second - b > len + 1 && same(u.x, {b, b + len}) && OPS.count(std::string(tok(b + len)))) {
            u.op = tok(b + len); u.value = {b + len + 1, r.second}; u.prefix = u.ok = true;
        } else if (r.second - b > len + 1 && same(u.x, {r.second - len, r.second}) && OPS.count(std::string(tok(r.second - len - 1)))) {
            u.op = tok(r.second - len - 1); u.value = {b, r.second - len - 1}; u.prefix = u.ok = true;
            u.reversed = u.op == "-" || u.op == "/" || u.op == "<<" || u.op == ">>";
        }
        return u;
    }

    // Expression or statements that do the update. With `old` or `now`, the value before or behind it goes there.
    std::string update_text(const Update& u, const std::string& old, const std::string& now) const {
        const std::string x = source(u.x), value = u.step ? "1" : source(u.value);
        if (!u.reversed && old.empty()) {
            const std::string text = "(*(_Atomic __typeof__(" + x + ") *)&(" + x + ")) " + u.op + "= (" + value + ")";
            return (now.empty() ? text : now + " = (" + text + ")") + "; ";
        }
        const std::string change = u.reversed ? "__omp_v " + u.op + " __omp_o" : "__omp_o " + u.op + " __omp_v";
        return "{ __typeof__(" + x + ") *__omp_a = &(" + x + "), __omp_o = *__omp_a, __omp_w; __auto_type __omp_v = (" + value + "); do __omp_w = " + change +
               "; while (!__gpucc_atomic(3, __omp_a, &__omp_o, __omp_w)); " + (old.empty() ? "" : old + " = __omp_o; ") + (now.empty() ? "" : now + " = __omp_w; ") + "} ";
    }

    std::string atomic(const Directive& d, Range s) {
        auto odd = [&] { error(d, "this statement is not an atomic operation of OpenMP"); return std::string(";"); };
        for (const char* later : {"compare", "fail", "weak"}) if (d.get(later)) { error(d, std::string("'atomic ") + later + "' is not supported"); return ";"; }
        std::vector<Range> parts;
        Range r = s;
        while (is(r.first, "{") && match_[r.first] == r.second - 1) { r.first++; r.second--; }
        for (size_t i = r.first; i < r.second;) {
            const size_t e = find({i, r.second}, ";");
            if (e > i) parts.push_back({i, e});
            i = e + 1;
        }
        if (parts.empty()) return odd();
        const Range a = parts[0];
        const size_t eq = find(a, "=");
        if (d.get("read")) {
            if (eq == a.second) return odd();
            return "{ " + source({a.first, eq}) + " = __gpucc_atomic(0, &(" + source({eq + 1, a.second}) + ")); }";
        }
        if (d.get("write")) {
            if (eq == a.second) return odd();
            return "{ __gpucc_atomic(6, &(" + source({a.first, eq}) + "), (" + source({eq + 1, a.second}) + "), " + (d.get("seq_cst") ? "5" : "3") + "); }";
        }
        if (!d.get("capture")) {
            const Update u = update(a);
            return u.ok && parts.size() == 1 ? "{ " + update_text(u, "", "") + "}" : odd();
        }
        if (parts.size() == 1) {  // v = x++, v = x op= e, v = x = x op e
            if (eq == a.second) return odd();
            const Update u = update({eq + 1, a.second});
            const std::string v = source({a.first, eq});
            if (!u.ok) return odd();
            return "{ " + (u.step && !u.prefix ? update_text(u, v, "") : update_text(u, "", v)) + "}";
        }
        if (parts.size() != 2) return odd();
        const Range b = parts[1];
        const size_t eq2 = find(b, "=");
        const Update first = update(a), second = update(b);
        if (first.ok && eq2 < b.second && same({eq2 + 1, b.second}, first.x)) return "{ " + update_text(first, "", source({b.first, eq2})) + "}";
        if (eq == a.second) return odd();
        const Range x{eq + 1, a.second};
        const std::string v = source({a.first, eq});
        if (second.ok && same(x, second.x)) return "{ " + update_text(second, v, "") + "}";
        if (eq2 < b.second && same(x, {b.first, eq2})) return "{ " + v + " = __gpucc_atomic(1, &(" + source(x) + "), (" + source({eq2 + 1, b.second}) + ")); }";
        return odd();
    }

    // ---- Tasks ----
    // Declares the array of a depend clause, __omp_d<last_id_>. False without such a clause.
    bool depend(const Directive& d, std::string& out) {
        std::vector<std::string> writes, reads;
        for (const Clause& c : d.clauses) {
            if (c.name != "depend") continue;
            const size_t colon = find(c.args, ":");
            const std::string kind = source({c.args.first, colon});
            if (colon == c.args.second || (kind != "in" && kind != "out" && kind != "inout" && kind != "mutexinoutset")) { error(d, "depend(" + kind + ") is not supported"); continue; }
            for (Range v : split({colon + 1, c.args.second}, ",")) {
                std::string item;
                for (size_t i = v.first; i < v.second;) {
                    if (is(i, "[")) {  // of a section `a[from:count]`, its first element
                        const size_t close = match_[i], mid = find({i + 1, close}, ":");
                        item += "[" + (mid == i + 1 ? "0" : source({i + 1, mid})) + "]";
                        i = close + 1;
                    } else {
                        item += std::string(tok(i)) + " ";
                        i++;
                    }
                }
                (kind == "in" ? reads : writes).push_back("&(" + item + ")");
            }
        }
        if (writes.empty() && reads.empty()) return false;
        out = "void *__omp_d" + str(++last_id_) + "[] = {(void *)" + str((int)(writes.size() + reads.size())) + ", (void *)" + str((int)writes.size());
        for (const auto& w : writes) out += ", " + w;
        for (const auto& w : reads) out += ", " + w;
        out += "}; ";
        return true;
    }

    // `declarations __gpucc_task(...)`, to put in front of the block of a task
    std::string task_head(const Directive& d, const char* construct, Range s, const std::string& more_shared) {
        for (const char* c : {"in_reduction", "detach", "reduction"}) if (d.get(c)) error(d, std::string("'") + c + "' for tasks is not supported");
        std::string dep;
        const bool has_depend = depend(d, dep);
        const std::string deps = has_depend ? "(long)__omp_d" + str(last_id_) : "0";
        std::string flags = str((d.get("untied") ? 1 : 0) + (d.get("mergeable") ? 4 : 0) + (has_depend ? 8 : 0) + (d.get("priority") ? 16 : 0));
        if (d.get("final")) flags += " + ((" + argument(d, "final", "0") + ") ? 2 : 0)";
        const std::string cond = condition(d, construct);
        std::string shared = more_shared, copied;
        std::set<std::string> listed;
        for (const std::string& x : names(d, "shared")) { shared += " " + x; listed.insert(x); }
        for (const std::string& x : names(d, "firstprivate")) { copied += " " + x; listed.insert(x); }
        const std::string def = argument(d, "default", "");
        if (def == "shared" || def == "firstprivate") {
            for (size_t i = s.first; i < s.second; i++) {
                const std::string x(tok(i));
                if (ident(i) && x.compare(0, 6, "__omp_") != 0 && !is(i, "_Omp_") && listed.insert(x).second && !c_keyword(x)) (def == "shared" ? shared : copied) += " " + x;
            }
        }
        return dep + "__gpucc_task((" + (cond.empty() ? "1" : "(" + cond + ") != 0") + "), " + flags + ", " + deps + ", " + argument(d, "priority", "0") + " :" + shared + " :" + copied + ") ";
    }
    static bool c_keyword(const std::string& w) {
        static const std::set<std::string> WORDS = {"auto", "break", "case", "char", "const", "continue", "default", "do", "double", "else", "enum", "extern", "float", "for", "goto",
            "if", "inline", "int", "long", "register", "restrict", "return", "short", "signed", "sizeof", "static", "struct", "switch", "typedef", "union", "unsigned", "void", "volatile",
            "while", "asm", "typeof"};
        return w[0] == '_' || WORDS.count(w) != 0;
    }

    std::string task(const Directive& d, Range s) {
        const Data env = data(without(d, {}, {"firstprivate", "reduction", "lastprivate"}));
        return "{ " + task_head(d, "task", s, "") + "{ " + env.before + "{" + body(s) + "} } }";
    }

    std::string taskloop(const Directive& d, Range s) {
        std::vector<Loop> v;
        if (!loops(d, s, collapse(d), v)) return ";";
        std::set<std::string> vars;
        for (const Loop& l : v) vars.insert(l.var);
        const Data env = data(without(d, {}, {"firstprivate", "reduction"}), vars);
        const std::string grain = argument(d, "grainsize", ""), tasks = argument(d, "num_tasks", "omp_get_num_threads()");
        std::string shared;
        for (const std::string& x : names(d, "lastprivate")) shared += " " + x;
        const Directive one = without(d, {}, {"lastprivate"});
        std::string out = "{ " + limits(v) + "unsigned long __omp_c = " + (grain.empty() ? "(__omp_n + (" + tasks + ") - 1) / (" + tasks + ")" : grain) + "; if (__omp_c == 0) __omp_c = 1; ";
        if (!d.get("nogroup")) out += "GOMP_taskgroup_start(); ";
        out += "for (unsigned long __omp_s = 0; __omp_s < __omp_n; __omp_s += __omp_c) { unsigned long __omp_e = __omp_s + __omp_c < __omp_n ? __omp_s + __omp_c : __omp_n; " +
               task_head(one, "taskloop", s, shared) + "{ " + env.before + iterations(v, "__omp_s", "__omp_e", env.each);
        if (!env.last.empty()) out += "if (__omp_e == __omp_n) { " + ends(v) + env.last + "} ";
        return out + "} } " + (d.get("nogroup") ? "" : "GOMP_taskgroup_end(); ") + "}";
    }

    // ---- threadprivate ----
    // Puts __thread into the declarations of the variables, which are in front of the directive.
    void find_threadprivate() {
        for (size_t i = 0; i < size(); i++) {
            if (!directive(i) || !is(i + 2, "threadprivate")) continue;
            const Directive d = parse(i);
            const Clause* c = d.get("()");
            if (!c) { error(d, "a list of variables is missing"); continue; }
            std::set<std::string> list;
            for (Range r : split(c->args, ",")) list.insert(source(r));
            std::set<std::string> left = list;
            // Statements backwards, on the level of the directive
            for (size_t e = i; e > 0 && !is(e - 1, "{");) {
                size_t b = e;
                do {
                    b--;
                    if ((is(b, ")") || is(b, "}") || is(b, "]")) && match_[b] != SIZE_MAX) b = match_[b];
                } while (b > 0 && !is(b - 1, ";") && !is(b - 1, "{") && !(is(b - 1, "}") && !is(b, "=") && !is(b, ",") && !is(b, ";") && !(ident(b) && is(match_[b - 1] - (match_[b - 1] > 0), "struct"))));
                if (is(e - 1, ";") && !is(b, "typedef") && !directive(b)) {
                    std::set<std::string> here;
                    bool others = false;
                    for (Range part : split({b, e - 1}, ",")) {
                        size_t name = SIZE_MAX;
                        for (size_t k = part.first; k < part.second && !is(k, "="); k = is(k, "[") || is(k, "{") ? behind(k) : k + 1) if (ident(k)) name = k;
                        if (name == SIZE_MAX) continue;
                        if (list.count(std::string(tok(name)))) here.insert(std::string(tok(name))); else others = true;
                    }
                    if (!here.empty()) {
                        if (others) error(d, "declare thread-private variables apart from others");
                        size_t at = b;
                        bool already = false;
                        while (is(at, "static") || is(at, "extern")) at++;
                        for (size_t k = b; k < e; k++) already |= is(k, "__thread") || is(k, "_Thread_local");
                        if (!already) insert_[at] = "__thread ";
                        for (const auto& x : here) left.erase(x);
                    }
                }
                e = b;
            }
            for (const auto& x : left) error(d, "no declaration of '" + x + "' in front of this directive");
        }
    }
};

}  // namespace host_omp
