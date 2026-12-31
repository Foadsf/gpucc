#pragma once
// ============================================================
// host_asm_file.hpp — assembles whole x86-64 files in AT&T syntax
//
// host_mini_x86_asm.hpp encodes instructions. This file adds what a file has around them: symbols and their binding,
// sections, data, and jumps as short as they can be. It serves .s files and asm(...) outside of functions.
//
// The text is assembled again and again, each time with the label positions of the time before, until nothing moves. A jump
// starts short and only ever grows, so this ends.
// ============================================================
#include "host_mini_x86_asm.hpp"
#include <cctype>

namespace host_mini_asm {

struct AsmFileError { uint32_t line = 0; std::string text; };

namespace detail {

struct FileAsm {
    FileSymbols syms;
    std::vector<AsmStmt> stmts;
    std::vector<uint8_t> is_long;
    std::vector<uint32_t> jump_at;
    std::vector<NumLabelLoc> nlabels;
    std::string cleaned, reason;

    // What the directives say about names; it holds for the whole file.
    struct Attr { uint8_t bind = 255, type = 0, other = 0; bool named = false; };
    std::unordered_map<std::string, Attr> attrs;
    struct Common { std::string name; uint64_t size, align; };

    bool no(std::string why) { if (reason.empty()) reason = std::move(why); return false; }

    static bool unquote(std::string_view s, std::string& out) {
        s = trim_sv(s);
        if (s.size() < 2 || s.front() != '"' || s.back() != '"') return false;
        s = s.substr(1, s.size() - 2);
        for (size_t i = 0; i < s.size(); i++) {
            char c = s[i];
            if (c == '"') return false;
            if (c != '\\' || i + 1 == s.size()) { out.push_back(c); continue; }
            c = s[++i];
            if (c >= '0' && c <= '7') {
                int v = 0;
                size_t k = 0;
                for (; k < 3 && i + k < s.size() && s[i + k] >= '0' && s[i + k] <= '7'; k++) v = v * 8 + (s[i + k] - '0');
                i += k - 1;
                out.push_back((char)v);
            } else if (c == 'x' || c == 'X') {
                int v = 0;
                for (; i + 1 < s.size() && isxdigit((unsigned char)s[i + 1]); i++) v = v * 16 + (s[i + 1] <= '9' ? s[i + 1] - '0' : (s[i + 1] | 32) - 'a' + 10);
                out.push_back((char)v);
            } else out.push_back(c == 'n' ? '\n' : c == 't' ? '\t' : c == 'r' ? '\r' : c == 'b' ? '\b' : c == 'f' ? '\f' : c);
        }
        return true;
    }
    static std::string_view plain(std::string_view s) {
        s = trim_sv(s);
        if (s.size() >= 2 && s.front() == '"' && s.back() == '"') s = s.substr(1, s.size() - 2);
        return s;
    }
    static bool is_name(std::string_view s) {
        if (s.empty() || !is_ident_start(s[0])) return false;
        for (char c : s) if (!is_ident_char(c)) return false;
        return true;
    }

    // name [,"flags" [,@type [,entry size]]]
    bool section(std::string_view ops, MiniAsOut& out, uint32_t& idx) {
        std::vector<std::string_view> p;
        if (!split_operands(ops, p) || p.empty() || plain(p[0]).empty()) return no("a section needs a name");
        const std::string name(plain(p[0]));
        auto begins = [&](const char* b) { const size_t n = strlen(b); return name.compare(0, n, b) == 0 && (name.size() == n || name[n] == '.'); };
        uint64_t flags = 0, entsize = 0;
        uint32_t type = begins(".bss") || begins(".tbss") ? 8 : begins(".init_array") ? 14 : begins(".fini_array") ? 15 : begins(".preinit_array") ? 16 : begins(".note") ? 7 : 1;
        if (p.size() < 2) {
            if (begins(".text") || begins(".init") || begins(".fini")) flags = 6;
            else if (begins(".data") || begins(".bss") || begins(".init_array") || begins(".fini_array") || begins(".preinit_array")) flags = 3;
            else if (begins(".tdata") || begins(".tbss")) flags = 0x403;
            else if (begins(".rodata")) flags = 2;
        } else for (char c : plain(p[1])) {
            switch (c) {
                case 'a': flags |= 2; break;      case 'w': flags |= 1; break;    case 'x': flags |= 4; break;
                case 'M': flags |= 0x10; break;   case 'S': flags |= 0x20; break; case 'T': flags |= 0x400; break;
                default: return no(std::string("unknown section flag '") + c + "'");
            }
        }
        if (p.size() > 2) {
            std::string_view t = trim_sv(p[2]);
            if (!t.empty() && (t[0] == '@' || t[0] == '%')) t.remove_prefix(1);
            t = plain(t);
            if (t == "progbits") type = 1;
            else if (t == "nobits") type = 8;
            else if (t == "note") type = 7;
            else if (t == "init_array") type = 14;
            else if (t == "fini_array") type = 15;
            else if (t == "preinit_array") type = 16;
            else return no("unknown section type " + std::string(t));
        }
        if (p.size() > 3) entsize = strtoull(std::string(p[3]).c_str(), nullptr, 0);
        if (p.size() > 4) return no("section groups are not supported");
        idx = out.elf->get_or_add_sec(name, flags, 1);
        MiniElfSec& s = out.elf->secs[idx];
        s.sh_type = type;
        if (entsize) s.sh_entsize = entsize;
        return true;
    }

    // Directives of files. Returns 1: done, 0: not one of these, -1: wrong.
    int directive(const AsmStmt& st, const ExprCtx& ctx, MiniAsOut& out, uint32_t& before, std::vector<uint32_t>& stack) {
        const std::string_view mn = st.mn, ops = st.ops;
        auto enter = [&](uint32_t idx) { before = out.cur_sec; out.cur_sec = idx; stack.back() = idx; return 1; };
        if (mn == ".text" || mn == ".data" || mn == ".bss") {
            uint32_t idx = 0;
            if (!ops.empty() && ops != "0") { no("subsections are not supported"); return -1; }
            return section(mn, out, idx) ? enter(idx) : -1;
        }
        if (mn == ".section") { uint32_t idx = 0; return section(ops, out, idx) ? enter(idx) : -1; }
        if (mn == ".previous") { const uint32_t b = before; return enter(b); }
        if (mn == ".pushsection") { uint32_t idx = 0; if (!section(ops, out, idx)) return -1; before = out.cur_sec; stack.push_back(idx); out.cur_sec = idx; return 1; }

        int bind = mn == ".global" || mn == ".globl" ? 1 : mn == ".weak" ? 2 : mn == ".local" ? 0 : -1;
        int other = mn == ".hidden" ? 2 : mn == ".protected" ? 3 : mn == ".internal" ? 1 : -1;
        if (bind >= 0 || other >= 0) {
            std::vector<std::string_view> p;
            if (!split_operands(ops, p) || p.empty()) { no("a name is missing"); return -1; }
            for (auto n : p) {
                n = plain(n);
                if (!is_name(n)) { no("not a name: " + std::string(n)); return -1; }
                Attr& a = attrs[std::string(n)];
                a.named = true;
                if (bind >= 0 && !(a.bind == 2 && bind == 1)) a.bind = (uint8_t)bind;   // weak wins over global, as with as
                if (other >= 0) a.other = (uint8_t)other;
            }
            return 1;
        }
        if (mn == ".type") {
            std::vector<std::string_view> p;
            if (!split_operands(ops, p) || p.size() != 2 || !is_name(plain(p[0]))) { no("expected: .type name, @kind"); return -1; }
            std::string_view t = trim_sv(p[1]);
            if (!t.empty() && (t[0] == '@' || t[0] == '%')) t.remove_prefix(1);
            t = plain(t);
            const int k = t == "function" || t == "STT_FUNC" ? 2 : t == "object" || t == "STT_OBJECT" ? 1 : t == "tls_object" ? 6 : t == "gnu_indirect_function" ? 10 : t == "notype" ? 0 : -1;
            if (k < 0) { no("unknown symbol type " + std::string(t)); return -1; }
            attrs[std::string(plain(p[0]))].type = (uint8_t)k;
            return 1;
        }
        if (mn == ".size") {
            std::vector<std::string_view> p;
            AsmVal v;
            if (!split_operands(ops, p) || p.size() != 2 || !eval_expr(p[1], ctx, v) || v.kind != VK_ABS) { no("expected: .size name, number"); return -1; }
            sizes[std::string(plain(p[0]))] = (uint64_t)v.val;
            return 1;
        }
        if (mn == ".set" || mn == ".equ") {
            std::vector<std::string_view> p;
            AsmVal v;
            if (!split_operands(ops, p) || p.size() != 2 || !is_name(plain(p[0]))) { no("expected: .set name, value"); return -1; }
            const std::string n(plain(p[0]));
            if (!eval_expr(p[1], ctx, v)) return -1;
            if (v.unresolved) { syms.grown = true; return 1; }
            if (v.kind == VK_SYM_OFF && v.sec_idx) { v.kind = VK_SEC_OFF; v.val += v.def_off; }
            if (v.kind != VK_ABS && v.kind != VK_SEC_OFF) { no(".set to a name of another file is not supported"); return -1; }
            next[n] = {v.kind == VK_ABS ? FileSymbols::ABS : v.sec_idx, (uint64_t)v.val};
            set_from[n] = is_name(trim_sv(p[1])) ? std::string(trim_sv(p[1])) : std::string();
            return 1;
        }
        if (mn == ".comm" || mn == ".lcomm") {
            std::vector<std::string_view> p;
            AsmVal n, al;
            al.val = 1;
            if (!split_operands(ops, p) || p.size() < 2 || p.size() > 3 || !is_name(plain(p[0])) || !eval_expr(p[1], ctx, n) || n.kind != VK_ABS || n.val < 0 ||
                (p.size() == 3 && (!eval_expr(p[2], ctx, al) || al.kind != VK_ABS || al.val < 1 || (al.val & (al.val - 1))))) { no("expected: name, size, alignment"); return -1; }
            const std::string name(plain(p[0]));
            if (mn == ".lcomm" || (attrs.count(name) && attrs[name].bind == 0)) {
                const uint32_t b = out.elf->get_or_add_sec(".bss", 3, (uint64_t)al.val);
                std::vector<uint8_t>& d = out.elf->secs[b].data;
                out.elf->secs[b].sh_type = 8;
                MiniElfBuilder::pad_vec(d, (size_t)al.val);
                next[name] = {b, d.size()};
                d.resize(d.size() + (size_t)n.val);
            } else {
                commons.push_back({name, (uint64_t)n.val, (uint64_t)al.val});
            }
            if (!attrs[name].type) attrs[name].type = 1;
            if (!sizes.count(name)) sizes[name] = (uint64_t)n.val;
            return 1;
        }
        if (mn == ".ascii" || mn == ".asciz" || mn == ".string") {
            std::vector<std::string_view> p;
            if (!split_operands(ops, p)) { no("a string is not closed"); return -1; }
            for (auto s : p) {
                std::string v;
                if (!unquote(s, v)) { no("a string is missing"); return -1; }
                if (mn != ".ascii") v.push_back('\0');
                for (char c : v) out.emit8((uint8_t)c);
            }
            return 1;
        }
        if (mn == ".zero" || mn == ".skip" || mn == ".space" || mn == ".fill") {
            std::vector<std::string_view> p;
            AsmVal n, size, val;
            size.val = 1;
            const bool fill = mn == ".fill";
            if (!split_operands(ops, p) || p.empty() || p.size() > (fill ? 3u : 2u) || !eval_expr(p[0], ctx, n) ||
                (p.size() > 1 && !eval_expr(p[1], ctx, fill ? size : val)) || (p.size() > 2 && !eval_expr(p[2], ctx, val)) ||
                n.kind != VK_ABS || size.kind != VK_ABS || val.kind != VK_ABS || n.val < 0 || size.val < 0 || size.val > 8 || n.val > (1 << 30)) { no("expected a number of bytes"); return -1; }
            for (int64_t i = 0; i < n.val; i++) for (int64_t b = 0; b < size.val; b++) out.emit8(b < 4 ? (uint8_t)((uint64_t)val.val >> (b * 8)) : 0);
            return 1;
        }
        // Notes for debuggers, unwinders and people: no code depends on them.
        if (mn == ".file" || mn == ".ident" || mn == ".loc" || mn.substr(0, 5) == ".cfi_" || mn == ".version" || mn == ".att_syntax" || mn == ".addrsig") return 1;
        return 0;
    }

    std::unordered_map<std::string, uint64_t> sizes;
    std::unordered_map<std::string, FileSymbols::Def> next;
    std::unordered_map<std::string, std::string> set_from;
    std::vector<Common> commons;
    std::unordered_set<std::string> common_names;

    bool assemble(std::string_view text, std::vector<uint8_t>& obj, AsmFileError& err) {
        if (!parse_asm_statements(text, cleaned, stmts)) { 
            err.line = bad_line(text);
            size_t at = 0;
            for (uint32_t l = 1; l < err.line && at != std::string_view::npos; l++) { at = text.find('\n', at); if (at != std::string_view::npos) at++; }
            const std::string_view line = at == std::string_view::npos ? std::string_view() : trim_sv(text.substr(at, text.find('\n', at) - at));
            err.text = "gpucc's assembler does not know: " + std::string(line);
            return false;
        }
        for (const AsmStmt& st : stmts) {
            if (st.is_str_label) syms.names.insert(std::string(st.label_str));
            else if (st.mn == ".set" || st.mn == ".equ" || st.mn == ".comm" || st.mn == ".lcomm") syms.names.insert(std::string(plain(st.ops.substr(0, st.ops.find(',')))));
        }
        syms.commons = &common_names;
        is_long.assign(stmts.size(), 0);
        jump_at.assign(stmts.size(), 0);
        syms.is_long = &is_long;
        syms.jump_at = &jump_at;
        for (int pass = 0; pass < 200; pass++) {
            MiniElfBuilder elf;
            MiniAsOut out;
            out.emit = true;
            out.elf = &elf;
            MiniFuncAsmCtx fctx;
            out.fctx = &fctx;
            std::vector<uint32_t> stack(1, elf.get_or_add_sec(".text", 6, 1));
            out.cur_sec = stack[0];
            uint32_t before = out.cur_sec;
            std::vector<NumLabelLoc> labels;
            syms.grown = false;
            attrs.clear(); sizes.clear(); next.clear(); set_from.clear(); commons.clear();
            for (uint32_t i = 0; i < (uint32_t)stmts.size(); i++) {
                const AsmStmt& st = stmts[i];
                if (st.is_num_label) { labels.push_back({st.label_num, i, out.cur_sec, out.pos()}); continue; }
                if (st.is_str_label) {
                    if (!next.emplace(std::string(st.label_str), FileSymbols::Def{out.cur_sec, out.pos()}).second) {
                        err = {st.line, "defined twice: " + std::string(st.label_str)}; return false;
                    }
                    continue;
                }
                ExprCtx ctx{i, out.cur_sec, out.pos(), pass > 0, pass > 0 ? &nlabels : &labels, nullptr};
                ctx.file = &syms;
                reason.clear();
                int r = st.mn[0] == '.' ? directive(st, ctx, out, before, stack) : 0;
                if (r == 0) r = (st.mn[0] == '.' ? emit_directive(st, ctx, out, stack) : emit_insn(st, ctx, out)) ? 1 : -1;
                if (r < 0) {
                    std::string s(st.mn);
                    if (!st.ops.empty()) { s += ' '; s.append(st.ops); }
                    err = {st.line, reason.empty() ? "gpucc's assembler does not know: " + s : reason + ": " + s};
                    return false;
                }
            }
            bool same = pass > 0 && !syms.grown && labels.size() == nlabels.size() && next == syms.defs;
            for (size_t i = 0; same && i < labels.size(); i++) same = labels[i].offset == nlabels[i].offset && labels[i].sec_idx == nlabels[i].sec_idx;
            nlabels = std::move(labels);
            common_names.clear();
            for (const Common& c : commons) common_names.insert(c.name);
            syms.defs = next;
            syms.global.clear();
            syms.strong.clear();
            for (const auto& a : attrs) if (a.second.bind == 1) syms.strong.insert(a.first);
            for (const auto& a : attrs) if (a.second.bind == 1 || a.second.bind == 2) syms.global.insert(a.first);
            if (!same) continue;
            finish(elf);
            elf.emit_elf(obj);
            return true;
        }
        err = {0, "the positions of the labels do not settle"};
        return false;
    }

    // In the order of the names: that of a hash table depends on the C++ library, and so would the file.
    template <class T> static std::vector<const typename T::value_type*> sorted(const T& table) {
        std::vector<const typename T::value_type*> v;
        for (const auto& e : table) v.push_back(&e);
        std::sort(v.begin(), v.end(), [](const typename T::value_type* a, const typename T::value_type* b) { return a->first < b->first; });
        return v;
    }

    void finish(MiniElfBuilder& elf) {
        for (const Common& c : commons) {
            MiniElfSym& s = elf.syms[elf.intern_sym(c.name)];
            s.sec_idx = 0xfff2; s.value = c.align;   // SHN_COMMON: the value is the alignment
        }
        for (const auto* dp : sorted(syms.defs)) {
            const auto& d = *dp;
            if (d.first.compare(0, 2, ".L") == 0) continue;
            MiniElfSym& s = elf.syms[elf.intern_sym(d.first)];
            s.sec_idx = d.second.sec == FileSymbols::ABS ? 0xfff1 : (uint16_t)d.second.sec;
            s.value = d.second.off;
            s.bind = 0;
        }
        for (const auto* ap : sorted(attrs)) {
            const auto& a = *ap;
            // A name that is only declared matters if it is weak: then it may be missing. Others appear when used.
            if (!elf.sym_map.count(a.first) && !(a.second.named && a.second.bind == 2)) continue;
            MiniElfSym& s = elf.syms[elf.intern_sym(a.first)];
            if (a.second.bind != 255) s.bind = a.second.bind;
            s.type = a.second.type;
            s.other = a.second.other;
        }
        for (const MiniElfSec& sec : elf.secs) for (const auto& r : sec.relocs)   // x@tpoff and its like: x is a thread's own
            if (r.sym_idx >= 0 && (r.rtype == 19 || r.rtype == 21 || r.rtype == 22 || r.rtype == 23 || r.rtype == 34)) elf.syms[r.sym_idx].type = 6;
        for (const auto& z : sizes) { auto it = elf.sym_map.find(z.first); if (it != elf.sym_map.end()) elf.syms[it->second].size = z.second; }
        for (const auto& f : set_from) {   // a second name has the first one's kind
            std::string from = f.second;   // which may be a second name itself
            for (size_t n = 0; n < set_from.size(); n++) { auto i = set_from.find(from); if (i == set_from.end()) break; from = i->second; }
            auto a = elf.sym_map.find(f.first), b = elf.sym_map.find(from);
            if (a == elf.sym_map.end() || b == elf.sym_map.end()) continue;
            if (!elf.syms[a->second].type) elf.syms[a->second].type = elf.syms[b->second].type;
            if (!elf.syms[a->second].size) elf.syms[a->second].size = elf.syms[b->second].size;
        }
    }

    // The first line that the statement parser rejects.
    static uint32_t bad_line(std::string_view text) {
        std::string clean;
        std::vector<AsmStmt> v;
        uint32_t line = 0;
        for (size_t at = 0; at <= text.size();) {
            size_t nl = text.find('\n', at);
            if (nl == std::string_view::npos) nl = text.size();
            line++;
            if (!parse_asm_statements(text.substr(0, nl), clean, v) && !trailing_prefix(text.substr(at, nl - at))) return line;
            if (line > 2000) return 0;
            at = nl + 1;
        }
        return line;
    }
    static bool trailing_prefix(std::string_view l) {
        l = trim_sv(l);
        return l == "rep" || l == "repz" || l == "repe" || l == "repnz" || l == "repne" || l == "lock" || l.find("/*") != std::string_view::npos;
    }
};

} // namespace detail

static inline bool assemble_file(std::string_view text, std::vector<uint8_t>& obj, AsmFileError& err) {
    detail::FileAsm f;
    return f.assemble(text, obj, err);
}

} // namespace host_mini_asm
