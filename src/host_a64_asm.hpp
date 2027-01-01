#pragma once
// ============================================================
// host_a64_asm.hpp — instructions of AArch64, from text to machine code
//
// It knows ARMv8.0 with floating-point numbers and Advanced SIMD, and the usual extensions: CRC, AES, SHA, the atomic
// instructions of ARMv8.1, acquire loads of ARMv8.3, pointer authentication, and half precision.
//
// Most of them differ only in a few bits, so tables have those, one table for each form of the operands. What a file has around
// its instructions is in host_asm_file.hpp.
// ============================================================
#include "host_mini_x86_asm.hpp"
#include "gpu_a64_enc.cuh"
#include "host_a64_names.hpp"
#include <cctype>
#include <cmath>
#include <deque>

namespace host_mini_asm {
namespace a64 {

using detail::AsmStmt;
using detail::AsmVal;
using detail::ExprCtx;
using detail::MiniAsOut;
using detail::eval_expr;
using detail::trim_sv;

enum RegClassA : uint8_t { R_NONE = 0, R_W, R_X, R_WSP, R_SP, R_B, R_H, R_S, R_D, R_Q, R_V };
enum OpndKind : uint8_t { O_NONE = 0, O_REG, O_LIST, O_IMM, O_FLOAT, O_MEM, O_SHIFT, O_NAME, O_LITERAL };
enum ShiftKind : uint8_t { S_LSL = 0, S_LSR, S_ASR, S_ROR, S_MSL, S_UXTB = 8, S_UXTH, S_UXTW, S_UXTX, S_SXTB, S_SXTH, S_SXTW, S_SXTX };

struct Reg {
    uint8_t cls = R_NONE, n = 0;
    uint8_t es = 0;      // of R_V: log2 of the bytes in an element
    uint8_t lanes = 0;   // of R_V: elements, 0 if the name does not say it
    int     index = -1;  // of R_V: v0.s[index]
};

struct Opnd {
    uint8_t kind = O_NONE;
    Reg     r;                    // O_REG, the first of O_LIST, the base of O_MEM
    uint8_t count = 0;            // O_LIST
    Reg     x;                    // O_MEM: the index
    bool    pre = false;          // O_MEM: with !
    bool    has_off = false;      // O_MEM: with a number
    AsmVal  v;                    // O_IMM, O_LITERAL, the number of O_MEM
    std::string_view how;         // what stands between colons, as in :lo12:name
    double  f = 0;                // O_FLOAT
    uint8_t shift = 0;            // O_SHIFT, and that of the index of O_MEM
    bool    shifted = false;      // O_MEM: the index has one
    bool    has_amount = false;
    int64_t amount = 0;
    bool    sharp = false;        // O_IMM: with #
    std::string_view text;
};

using Aliases = std::unordered_map<std::string, std::string>;   // name .req register

static inline std::string lower(std::string_view s) {
    std::string r(s);
    for (char& c : r) if (c >= 'A' && c <= 'Z') c = (char)(c + 32);
    return r;
}

static inline int cond_code(std::string_view s) {
    static const char* const NAMES[] = {"eq", "ne", "cs", "cc", "mi", "pl", "vs", "vc", "hi", "ls", "ge", "lt", "gt", "le", "al", "nv"};
    const std::string t = lower(s);
    for (int i = 0; i < 16; i++) if (t == NAMES[i]) return i;
    return t == "hs" ? 2 : t == "lo" ? 3 : -1;
}

static inline bool parse_reg(std::string_view text, const Aliases* aliases, Reg& r) {
    std::string s = lower(trim_sv(text));
    if (aliases && !aliases->empty()) {
        auto it = aliases->find(std::string(trim_sv(text)));
        if (it != aliases->end()) s = it->second;
    }
    r = Reg();
    if (s == "sp") { r.cls = R_SP; r.n = 31; return true; }
    if (s == "wsp") { r.cls = R_WSP; r.n = 31; return true; }
    if (s == "xzr") { r.cls = R_X; r.n = 31; return true; }
    if (s == "wzr") { r.cls = R_W; r.n = 31; return true; }
    if (s == "lr") { r.cls = R_X; r.n = 30; return true; }
    if (s == "fp") { r.cls = R_X; r.n = 29; return true; }
    if (s == "ip0") { r.cls = R_X; r.n = 16; return true; }
    if (s == "ip1") { r.cls = R_X; r.n = 17; return true; }
    if (s.size() < 2 || s[1] < '0' || s[1] > '9') return false;
    size_t p = 1;
    uint32_t n = 0;
    while (p < s.size() && s[p] >= '0' && s[p] <= '9' && p < 4) n = n * 10 + (uint32_t)(s[p++] - '0');
    if (p > 2 && s[1] == '0') return false;
    r.n = (uint8_t)n;
    switch (s[0]) {
        case 'w': r.cls = R_W; break;  case 'x': r.cls = R_X; break;  case 'b': r.cls = R_B; break;  case 'h': r.cls = R_H; break;
        case 's': r.cls = R_S; break;  case 'd': r.cls = R_D; break;  case 'q': r.cls = R_Q; break;  case 'v': r.cls = R_V; break;
        default: return false;
    }
    if (n > (r.cls <= R_X ? 30u : 31u)) return false;
    if (p == s.size()) return r.cls != R_V || true;
    if (r.cls != R_V || s[p] != '.') return false;
    p++;
    uint32_t lanes = 0;
    while (p < s.size() && s[p] >= '0' && s[p] <= '9') lanes = lanes * 10 + (uint32_t)(s[p++] - '0');
    if (p >= s.size()) return false;
    switch (s[p++]) { case 'b': r.es = 0; break; case 'h': r.es = 1; break; case 's': r.es = 2; break; case 'd': r.es = 3; break; case 'q': r.es = 4; break; default: return false; }
    const uint32_t bytes = lanes << r.es;
    if (lanes && bytes != 8 && bytes != 16 && bytes != 4) return false;
    r.lanes = (uint8_t)lanes;
    if (lanes == 0) r.lanes = 255;   // an element without its number: v0.s[1], or v0.s in a list
    if (p < s.size()) {
        if (s[p] != '[' || s.back() != ']') return false;
        uint32_t i = 0;
        bool any = false;
        for (p++; p + 1 < s.size(); p++) { if (s[p] == ' ') continue; if (s[p] < '0' || s[p] > '9') return false; i = i * 10 + (uint32_t)(s[p] - '0'); any = true; }
        if (!any || i > 15 || (lanes && bytes != 4)) return false;
        r.index = (int)i;
    }
    return true;
}

static inline bool split(std::string_view s, std::vector<std::string_view>& out) {
    out.clear();
    s = trim_sv(s);
    if (s.empty()) return true;
    int depth = 0;
    bool quoted = false;
    size_t at = 0;
    for (size_t i = 0; i <= s.size(); i++) {
        if (i == s.size() || (s[i] == ',' && depth == 0 && !quoted)) {
            out.push_back(trim_sv(s.substr(at, i - at)));
            if (out.back().empty()) return false;
            at = i + 1;
        } else if (s[i] == '"') quoted = !quoted;
        else if (quoted) { if (s[i] == '\\') i++; }
        else if (s[i] == '[' || s[i] == '{' || s[i] == '(') depth++;
        else if (s[i] == ']' || s[i] == '}' || s[i] == ')') { if (--depth < 0) return false; }
    }
    return depth == 0 && !quoted;
}

static inline bool is_float_text(std::string_view s) {
    size_t i = 0;
    bool digits = false, real = false;
    if (i < s.size() && (s[i] == '+' || s[i] == '-')) i++;
    for (; i < s.size(); i++) {
        if (s[i] >= '0' && s[i] <= '9') digits = true;
        else if (s[i] == '.' && !real) real = true;
        else if ((s[i] == 'e' || s[i] == 'E') && digits && i + 1 < s.size()) { real = true; if (s[i + 1] == '+' || s[i + 1] == '-') i++; }
        else return false;
    }
    return digits && real;
}

// An entry of the global offset table belongs to a name, so a local name must not become its section and a distance then.
// Returns the place of such a name in its section.
static inline const int64_t* own_entry(const ExprCtx& ctx, const AsmVal& v, uint32_t type) {
    static thread_local int64_t off;
    const bool got = (type >= 300 && type <= 313) || (type >= 512 && type <= 573 && !(type >= 523 && type <= 538) && !(type >= 544 && type <= 559));
    if (v.kind != detail::VK_SEC_OFF || !got || v.sym.empty() || v.sym.compare(0, 2, ".L") == 0 || !ctx.file) return nullptr;
    auto it = ctx.file->defs.find(std::string(v.sym));
    if (it == ctx.file->defs.end()) return nullptr;
    off = (int64_t)it->second.off;
    return &off;
}

struct Assembler {
    const ExprCtx& ctx;
    MiniAsOut& out;
    std::string& why;
    const Aliases* aliases;
    Opnd o[6];
    int n = 0;
    std::string m;   // the instruction, in small letters

    // What the 32 bits still need from the linker, or from a label of this file.
    bool no(const char* text) { if (why.empty()) why = text; return false; }
    bool emit(uint32_t w) { out.emit32(w); return true; }

    // ---- Operands ----
    bool number(std::string_view s, Opnd& p) {
        s = trim_sv(s);
        if (!s.empty() && s[0] == '#') { p.sharp = true; s = trim_sv(s.substr(1)); }
        if (!s.empty() && s[0] == ':') {
            const size_t e = s.find(':', 1);
            if (e == std::string_view::npos) return false;
            p.how = s.substr(1, e - 1);
            s = trim_sv(s.substr(e + 1));
        } else if (is_float_text(s)) {
            p.f = strtod(std::string(s).c_str(), nullptr);
            p.kind = O_FLOAT;
            return true;
        }
        p.kind = O_IMM;
        return eval_expr(s, ctx, p.v) && !p.v.how;
    }
    static int shift_code(std::string_view s) {
        static const struct { const char* name; uint8_t code; } T[] = {
            {"lsl", S_LSL}, {"lsr", S_LSR}, {"asr", S_ASR}, {"ror", S_ROR}, {"msl", S_MSL}, {"uxtb", S_UXTB}, {"uxth", S_UXTH},
            {"uxtw", S_UXTW}, {"uxtx", S_UXTX}, {"sxtb", S_SXTB}, {"sxth", S_SXTH}, {"sxtw", S_SXTW}, {"sxtx", S_SXTX}};
        const std::string t = lower(s);
        for (const auto& e : T) if (t == e.name) return e.code;
        return -1;
    }
    bool shift_of(std::string_view s, Opnd& p) {
        size_t e = 0;
        while (e < s.size() && isalpha((unsigned char)s[e])) e++;
        const int c = shift_code(s.substr(0, e));
        if (c < 0 || (e < s.size() && s[e] != ' ' && s[e] != '\t' && s[e] != '#')) return false;
        p.shift = (uint8_t)c;
        p.has_amount = false;
        p.amount = 0;
        s = trim_sv(s.substr(e));
        if (s.empty()) return true;
        Opnd a;
        if (!number(s, a) || a.kind != O_IMM || a.v.kind != detail::VK_ABS || !a.how.empty()) return false;
        p.amount = a.v.val;
        p.has_amount = true;
        return true;
    }
    bool operand(std::string_view s, Opnd& p) {
        p = Opnd();
        p.text = s;
        if (s.empty()) return false;
        if (s[0] == '[') {
            p.kind = O_MEM;
            if (s.back() == '!') { p.pre = true; s = trim_sv(s.substr(0, s.size() - 1)); }
            if (s.back() != ']') return false;
            std::vector<std::string_view> in;
            if (!split(s.substr(1, s.size() - 2), in) || in.empty() || in.size() > 3 || !parse_reg(in[0], aliases, p.r)) return false;
            if (p.r.cls != R_X && p.r.cls != R_SP) return false;
            if (p.r.cls == R_X && p.r.n == 31) return false;
            if (in.size() == 1) return true;
            if (parse_reg(in[1], aliases, p.x)) {
                if (p.x.cls != R_X && p.x.cls != R_W) return false;
                if (in.size() == 3) { if (!shift_of(in[2], p)) return false; p.shifted = true; }
                return !p.pre;
            }
            Opnd t;
            if (in.size() != 2 || !number(in[1], t) || t.kind != O_IMM) return false;
            p.v = t.v; p.how = t.how; p.has_off = true;
            return true;
        }
        if (s[0] == '{') {
            p.kind = O_LIST;
            const size_t e = s.find('}');
            if (e == std::string_view::npos) return false;
            const std::string_view tail = trim_sv(s.substr(e + 1));
            std::string_view in = trim_sv(s.substr(1, e - 1));
            const size_t dash = in.find('-');
            if (dash != std::string_view::npos) {
                Reg last;
                if (!parse_reg(in.substr(0, dash), aliases, p.r) || !parse_reg(in.substr(dash + 1), aliases, last) || last.cls != p.r.cls || last.es != p.r.es || last.lanes != p.r.lanes) return false;
                p.count = (uint8_t)(((last.n - p.r.n) & 31) + 1);
            } else {
                std::vector<std::string_view> names;
                if (!split(in, names) || names.empty()) return false;
                for (size_t i = 0; i < names.size(); i++) {
                    Reg r;
                    if (!parse_reg(names[i], aliases, r)) return false;
                    if (i == 0) p.r = r;
                    else if (r.cls != p.r.cls || r.es != p.r.es || r.lanes != p.r.lanes || r.n != ((p.r.n + i) & 31)) return false;
                }
                p.count = (uint8_t)names.size();
            }
            if (p.r.cls != R_V || p.r.lanes == 0 || p.count > 4) return false;
            if (!tail.empty()) {
                if (p.r.lanes != 255 || tail.front() != '[' || tail.back() != ']') return false;
                Opnd t;
                if (!number(tail.substr(1, tail.size() - 2), t) || t.kind != O_IMM || t.v.kind != detail::VK_ABS || t.v.val < 0 || t.v.val > 15) return false;
                p.r.index = (int)t.v.val;
            }
            return true;
        }
        if (s[0] == '=') { p.kind = O_LITERAL; return eval_expr(trim_sv(s.substr(1)), ctx, p.v) && !p.v.how; }
        if (parse_reg(s, aliases, p.r)) { p.kind = O_REG; return true; }
        if (shift_of(s, p)) { p.kind = O_SHIFT; return true; }
        p.kind = O_NAME;
        if (s[0] == '#' || s[0] == ':' || s[0] == '.' || s[0] == '-' || s[0] == '+' || s[0] == '(' || s[0] == '~' || (s[0] >= '0' && s[0] <= '9')) return number(s, p);
        return true;
    }
    // A name can be a place, a constant, a condition or a register of the system. Here it is one of the first two.
    bool as_number(Opnd& p) {
        if (p.kind == O_IMM) return true;
        return p.kind == O_NAME && number(p.text, p) && p.kind == O_IMM;
    }

    bool reg(int i, uint8_t cls) const { return i < n && o[i].kind == O_REG && o[i].r.cls == cls; }
    bool gpr(int i) const { return reg(i, R_W) || reg(i, R_X); }
    bool vec(int i) const { return reg(i, R_V) && o[i].r.lanes && o[i].r.lanes != 255 && o[i].r.index < 0 && ((uint32_t)o[i].r.lanes << o[i].r.es) >= 8; }
    bool elem(int i) const { return reg(i, R_V) && o[i].r.index >= 0 && o[i].r.index < (16 >> o[i].r.es); }
    bool scalar(int i) const { return i < n && o[i].kind == O_REG && o[i].r.cls >= R_B && o[i].r.cls <= R_Q; }
    uint32_t sz(int i) const { return (uint32_t)(o[i].r.cls - R_B); }            // of b h s d q: 0 ... 4
    uint32_t sf(int i) const { return o[i].r.cls == R_X || o[i].r.cls == R_SP ? 0x80000000u : 0u; }
    uint32_t q(int i) const { return ((uint32_t)o[i].r.lanes << o[i].r.es) == 16 ? 0x40000000u : 0u; }
    uint32_t es(int i) const { return o[i].r.es; }
    bool same(int i, int j) const { return vec(i) && vec(j) && o[i].r.es == o[j].r.es && o[i].r.lanes == o[j].r.lanes; }
    uint32_t rd(int i) const { return o[i].r.n; }
    uint32_t rn(int i) const { return (uint32_t)o[i].r.n << 5; }
    uint32_t ra(int i) const { return (uint32_t)o[i].r.n << 10; }
    uint32_t rm(int i) const { return (uint32_t)o[i].r.n << 16; }
    // A constant between lo and hi. One that the next pass will know counts as lo.
    bool imm(int i, int64_t lo, int64_t hi, int64_t& v) {
        if (i >= n || !as_number(o[i]) || !o[i].how.empty() || o[i].v.kind != detail::VK_ABS) return false;
        v = o[i].v.val;
        if (o[i].v.unresolved) { v = lo; return true; }
        return v >= lo && v <= hi ? true : no("a number is out of range");
    }
    bool real(int i, double& f) {
        if (i >= n) return false;
        if (o[i].kind == O_FLOAT) { f = o[i].f; return true; }
        if (o[i].kind == O_IMM && o[i].how.empty() && o[i].v.kind == detail::VK_ABS) { f = (double)o[i].v.val; return true; }
        return false;
    }
    bool zero(int i) { double f = 1; return real(i, f) && f == 0 && !std::signbit(f); }

    // ---- Places ----
    void reloc(const AsmVal& v, uint32_t type) {
        const uint32_t at = out.pos();
        if (const int64_t* of = own_entry(ctx, v, type)) out.add_reloc_sym(at, v.sym, type, v.val - *of);
        else if (v.kind == detail::VK_SEC_OFF) out.add_reloc_sec(at, v.sec_idx, type, v.val);
        else out.add_reloc_sym(at, v.sym, type, v.val);
    }
    // A jump or address relative to this instruction: `bits` bits at bit `lsb`, in units of 1 << unit bytes.
    bool relative(int i, uint32_t w, uint32_t type, uint32_t bits, uint32_t lsb, uint32_t unit) {
        if (i >= n || !as_number(o[i]) || !o[i].how.empty()) return false;
        const AsmVal& v = o[i].v;
        if (v.unresolved) return emit(w);
        int64_t d = 0;
        if (v.kind == detail::VK_ABS) { if (!o[i].sharp) return no("a jump needs a name"); d = v.val; }
        else if (v.kind == detail::VK_SEC_OFF && v.sec_idx == ctx.cur_sec) d = v.val - (int64_t)ctx.cur_off;
        else if (v.kind == detail::VK_SEC_OFF || v.kind == detail::VK_SYM_OFF) { reloc(v, type); return emit(w); }
        else return false;
        if (d & ((1 << unit) - 1)) return no("the place is not a multiple of 4 bytes away");
        d >>= unit;
        if (d < -(1LL << (bits - 1)) || d >= (1LL << (bits - 1))) return no("the place is too far away");
        const uint32_t u = (uint32_t)d & (uint32_t)((1ULL << bits) - 1);
        return emit(unit == 0 ? w | ((u & 3) << 29) | ((u >> 2) << 5) : w | (u << lsb));
    }
    struct How { const char* name; uint16_t type; };
    template <size_t N> static uint32_t how_type(std::string_view h, const How (&t)[N]) {
        for (const How& e : t) if (h == e.name) return e.type;
        return 0;
    }
    bool place(const Opnd& p) const { return p.v.kind == detail::VK_SEC_OFF || p.v.kind == detail::VK_SYM_OFF || p.v.unresolved; }

    // ---- Integers ----
    // `a` is the place of the result or -1, then follow the operand and the last one.
    bool add_sub(bool sub, bool flags, int d, int a, int b) {
        const int last = b + 1;
        if (b >= n || n > b + 2) return false;
        const bool d_sp = d >= 0 && (reg(d, R_SP) || reg(d, R_WSP)), a_sp = reg(a, R_SP) || reg(a, R_WSP);
        if ((d >= 0 && !d_sp && !gpr(d)) || (!a_sp && !gpr(a)) || (d_sp && flags)) return false;
        const uint32_t s = sf(a), dst = d < 0 ? 31u : rd(d);
        if (d >= 0 && sf(d) != s) return false;
        const uint32_t op = s | (sub ? 0x40000000u : 0u) | (flags ? 0x20000000u : 0u);
        if (o[b].kind == O_REG) {
            if (!gpr(b)) return false;
            const bool has = n > last;
            if (has && o[last].kind != O_SHIFT) return false;
            uint32_t how = has ? o[last].shift : 0u;
            const int64_t k = has ? o[last].amount : 0;
            if (!d_sp && !a_sp && how < S_ROR) {
                if (sf(b) != s || k < 0 || k > (s ? 63 : 31) || (has && !o[last].has_amount)) return false;
                return emit(op | 0x0B000000 | (how << 22) | rm(b) | ((uint32_t)k << 10) | rn(a) | dst);
            }
            if (how == S_LSL) how = s ? S_UXTX : S_UXTW;
            if (how < S_UXTB || k < 0 || k > 4) return false;
            const bool wide = (how & 3) == 3;
            if ((sf(b) != 0) != (s && wide)) return false;
            if (!flags && d >= 0 && !d_sp && rd(d) == 31) return false;
            if (!a_sp && rd(a) == 31) return false;
            return emit(op | 0x0B200000 | rm(b) | ((how - S_UXTB) << 13) | ((uint32_t)k << 10) | rn(a) | dst);
        }
        if ((!a_sp && rd(a) == 31) || (d >= 0 && !flags && !d_sp && rd(d) == 31)) return false;
        if (!as_number(o[b])) return false;
        uint32_t high = 0;
        if (n > last) {
            if (o[last].kind != O_SHIFT || o[last].shift != S_LSL || (o[last].amount != 0 && o[last].amount != 12)) return false;
            high = o[last].amount == 12;
        }
        if (!o[b].how.empty()) {
            static const How T[] = {{"lo12", 277}, {"tprel_hi12", 549}, {"tprel_lo12", 550}, {"tprel_lo12_nc", 551}, {"dtprel_hi12", 528}, {"dtprel_lo12", 529},
                                    {"dtprel_lo12_nc", 530}, {"tlsdesc_lo12", 564}, {"tlsgd_lo12", 514}};
            const uint32_t type = how_type(o[b].how, T);
            if (!type || sub || flags || !place(o[b])) return false;
            if (type == 549 || type == 528) high = 1;
            if (!o[b].v.unresolved) reloc(o[b].v, type);
            return emit(op | 0x11000000 | (high << 22) | rn(a) | dst);
        }
        int64_t v = 0;
        if (o[b].v.kind != detail::VK_ABS) return false;
        v = o[b].v.val;
        uint32_t w = op;
        if (v < 0) { v = -v; w ^= 0x40000000u; }
        if (n == last && v > 4095 && (v & 4095) == 0) { high = 1; v >>= 12; }
        if (v > 4095) return no("a number is out of range");
        return emit(w | 0x11000000 | (high << 22) | ((uint32_t)v << 10) | rn(a) | dst);
    }
    bool bits_of(int i, bool wide, bool invert, uint32_t& m13) {
        if (i >= n || !as_number(o[i]) || !o[i].how.empty() || o[i].v.kind != detail::VK_ABS) return false;
        if (o[i].v.unresolved) { m13 = 0; return true; }
        uint64_t v = (uint64_t)o[i].v.val;
        if (!wide && (v >> 32) != 0 && (v >> 31) != 0x1FFFFFFFFULL) return no("a number is out of range");
        if (invert) v = ~v;
        m13 = a64_bitmask(v, wide);
        return m13 != UINT32_MAX ? true : no("this number cannot be part of the instruction");
    }
    bool logic(uint32_t opc, bool invert, int d, int a, int b) {
        if (b >= n || n > b + 2) return false;
        const uint32_t s = a >= 0 ? sf(a) : sf(b), dst = d < 0 ? 31u : rd(d), src = a < 0 ? 31u << 5 : rn(a);
        if (a >= 0 && !gpr(a)) return false;
        const bool d_sp = d >= 0 && (reg(d, R_SP) || reg(d, R_WSP));
        if (d >= 0 && ((!d_sp && !gpr(d)) || sf(d) != s)) return false;
        if (o[b].kind == O_REG) {
            if (!gpr(b) || sf(b) != s || d_sp) return false;
            uint32_t how = 0, k = 0;
            if (n == b + 2) {
                if (o[b + 1].kind != O_SHIFT || o[b + 1].shift > S_ROR || !o[b + 1].has_amount || o[b + 1].amount < 0 || o[b + 1].amount > (s ? 63 : 31)) return false;
                how = o[b + 1].shift; k = (uint32_t)o[b + 1].amount;
            }
            return emit(s | 0x0A000000 | (opc << 29) | (how << 22) | (invert ? 0x00200000u : 0u) | rm(b) | (k << 10) | src | dst);
        }
        uint32_t m13 = 0;
        if (n != b + 1 || (opc == 3 && d_sp) || !bits_of(b, s != 0, invert, m13)) return false;
        if (d >= 0 && !d_sp && rd(d) == 31 && opc != 3) return false;
        return emit(s | 0x12000000 | (opc << 29) | (m13 << 10) | src | dst);
    }
    bool move() {
        if (n != 2) return false;
        if (reg(0, R_V) || reg(1, R_V) || scalar(0)) return move_vector();
        const bool d_sp = reg(0, R_SP) || reg(0, R_WSP), s_sp = reg(1, R_SP) || reg(1, R_WSP);
        if (d_sp || s_sp) {
            if (o[1].kind == O_REG) {
                if ((!d_sp && !gpr(0)) || (!s_sp && !gpr(1)) || sf(0) != sf(1)) return false;
                if ((!d_sp && rd(0) == 31) || (!s_sp && rd(1) == 31)) return false;
                return emit(sf(0) | 0x11000000 | rn(1) | rd(0));
            }
            uint32_t m13 = 0;
            if (!bits_of(1, sf(0) != 0, false, m13)) return false;
            return emit(sf(0) | 0x320003E0 | (m13 << 10) | rd(0));
        }
        if (!gpr(0)) return false;
        if (o[1].kind == O_REG) return gpr(1) && sf(0) == sf(1) ? emit(sf(0) | 0x2A0003E0 | rm(1) | rd(0)) : false;
        if (!as_number(o[1]) || !o[1].how.empty() || o[1].v.kind != detail::VK_ABS) return false;
        uint64_t v = (uint64_t)o[1].v.val;
        const bool wide = sf(0) != 0;
        if (!wide && (v >> 32) != 0 && (v >> 31) != 0x1FFFFFFFFULL) return no("a number is out of range");
        uint32_t w = 0;
        if (!wide_move(v, wide, w)) {
            const uint32_t m13 = a64_bitmask(v, wide);
            if (m13 == UINT32_MAX) return no("one instruction cannot make this number");
            w = 0x320003E0 | (m13 << 10);
        }
        return emit(sf(0) | w | rd(0));
    }
    static bool wide_move(uint64_t v, bool wide, uint32_t& w) {
        const uint64_t all = wide ? ~0ULL : 0xFFFFFFFFULL;
        v &= all;
        for (uint32_t neg = 0; neg < 2; neg++) {
            const uint64_t t = neg ? ~v & all : v;
            for (uint32_t i = 0; i < (wide ? 4u : 2u); i++)
                if ((t & ~(0xFFFFULL << (16 * i))) == 0) { w = (neg ? 0x12800000u : 0x52800000u) | (i << 21) | ((uint32_t)(t >> (16 * i)) << 5); return true; }
        }
        return false;
    }
    bool move_wide(uint32_t op) {
        if (n < 2 || n > 3 || !gpr(0) || !as_number(o[1])) return false;
        uint32_t hw = 0;
        if (n == 3) {
            if (o[2].kind != O_SHIFT || o[2].shift != S_LSL || (o[2].amount & 15) || o[2].amount < 0 || o[2].amount > (sf(0) ? 48 : 16)) return false;
            hw = (uint32_t)o[2].amount >> 4;
        }
        if (!o[1].how.empty()) {
            static const How T[] = {{"abs_g0", 263}, {"abs_g0_nc", 264}, {"abs_g1", 265}, {"abs_g1_nc", 266}, {"abs_g2", 267}, {"abs_g2_nc", 268}, {"abs_g3", 269},
                                    {"abs_g0_s", 270}, {"abs_g1_s", 271}, {"abs_g2_s", 272}, {"prel_g0", 287}, {"prel_g0_nc", 288}, {"prel_g1", 289}, {"prel_g1_nc", 290},
                                    {"prel_g2", 291}, {"prel_g2_nc", 292}, {"prel_g3", 293}, {"tprel_g2", 544}, {"tprel_g1", 545}, {"tprel_g1_nc", 546}, {"tprel_g0", 547}, {"tprel_g0_nc", 548}};
            const uint32_t type = how_type(o[1].how, T);
            const size_t g = o[1].how.find("_g");
            if (!type || n == 3) return false;
            hw = (uint32_t)(o[1].how[g + 2] - '0');
            if (o[1].v.kind == detail::VK_ABS && !o[1].v.unresolved) return emit(sf(0) | op | (hw << 21) | (((uint32_t)((uint64_t)o[1].v.val >> (16 * hw)) & 0xFFFF) << 5) | rd(0));
            if (!o[1].v.unresolved) reloc(o[1].v, type);
            return emit(sf(0) | op | (hw << 21) | rd(0));
        }
        int64_t v = 0;
        if (!imm(1, 0, 65535, v)) return false;
        return emit(sf(0) | op | (hw << 21) | ((uint32_t)v << 5) | rd(0));
    }
    // ubfm and its relatives; r and s are the two numbers of the instruction
    bool bitfield(uint32_t opc, int64_t r, int64_t s, bool from_w = false) {
        if (!gpr(0) || !gpr(1) || (sf(0) != sf(1) && !from_w)) return false;
        const int64_t top = sf(0) ? 63 : 31;
        if (r < 0 || s < 0 || r > top || s > top) return no("a number is out of range");
        return emit(sf(0) | (sf(0) ? 0x00400000u : 0u) | 0x13000000 | (opc << 29) | ((uint32_t)r << 16) | ((uint32_t)s << 10) | rn(1) | rd(0));
    }
    bool shift(uint32_t kind) {   // lsl, lsr, asr, ror
        if (n != 3 || !gpr(0) || !gpr(1) || sf(0) != sf(1)) return false;
        if (o[2].kind == O_REG) return gpr(2) && sf(2) == sf(0) ? emit(sf(0) | 0x1AC02000 | (kind << 10) | rm(2) | rn(1) | rd(0)) : false;
        const int64_t bits = sf(0) ? 64 : 32;
        int64_t k = 0;
        if (!imm(2, 0, bits - 1, k)) return false;
        if (kind == S_LSL) return bitfield(2, (bits - k) % bits, bits - 1 - k);
        if (kind == S_ROR) return emit(sf(0) | (sf(0) ? 0x00400000u : 0u) | 0x13800000 | rm(1) | ((uint32_t)k << 10) | rn(1) | rd(0));
        return bitfield(kind == S_LSR ? 2 : 0, k, bits - 1);
    }
    bool field() {
        static const struct { const char* name; uint8_t opc, how; } T[] = {
            {"sbfm", 0, 0}, {"bfm", 1, 0}, {"ubfm", 2, 0}, {"sbfx", 0, 1}, {"bfxil", 1, 1}, {"ubfx", 2, 1}, {"sbfiz", 0, 2}, {"bfi", 1, 2}, {"ubfiz", 2, 2}};
        for (const auto& t : T) {
            if (m != t.name) continue;
            int64_t a = 0, b = 0;
            if (n != 4 || !gpr(0) || !imm(2, 0, sf(0) ? 63 : 31, a) || !imm(3, t.how ? 1 : 0, t.how ? 64 : 63, b)) return false;
            if (t.how == 0) return bitfield(t.opc, a, b);
            if (t.how == 1) return bitfield(t.opc, a, a + b - 1);
            const int64_t bits = sf(0) ? 64 : 32;
            return a + b <= bits ? bitfield(t.opc, (bits - a) % bits, b - 1) : no("a number is out of range");
        }
        static const struct { const char* name; uint8_t opc, top; } X[] = {{"sxtb", 0, 7}, {"sxth", 0, 15}, {"sxtw", 0, 31}, {"uxtb", 2, 7}, {"uxth", 2, 15}, {"uxtw", 2, 31}};
        for (const auto& t : X) {
            if (m != t.name) continue;
            if (n != 2 || !gpr(0) || !gpr(1)) return false;
            if (t.top == 31 && t.opc == 0 && !sf(0)) return false;
            if (t.opc == 2 && t.top < 31) return !sf(1) ? emit(0x53000000 | ((uint32_t)t.top << 10) | rn(1) | rd(0)) : false;
            return bitfield(t.opc, 0, t.top, true);
        }
        if (m == "bfc") {
            int64_t a = 0, b = 0;
            const int64_t bits = n > 0 && gpr(0) && sf(0) ? 64 : 32;
            if (n != 3 || !gpr(0) || !imm(1, 0, bits - 1, a) || !imm(2, 1, bits - a, b)) return false;
            return emit(sf(0) | (sf(0) ? 0x00400000u : 0u) | 0x33000000 | ((uint32_t)((bits - a) % bits) << 16) | ((uint32_t)(b - 1) << 10) | (31u << 5) | rd(0));
        }
        return false;
    }
    bool conditional() {
        static const struct { const char* name; uint32_t op; uint8_t form; } T[] = {
            {"csel", 0x1A800000, 0}, {"csinc", 0x1A800400, 0}, {"csinv", 0x5A800000, 0}, {"csneg", 0x5A800400, 0},
            {"cset", 0x1A800400, 1}, {"csetm", 0x5A800000, 1}, {"cinc", 0x1A800400, 2}, {"cinv", 0x5A800000, 2}, {"cneg", 0x5A800400, 2}};
        for (const auto& t : T) {
            if (m != t.name) continue;
            const int c = t.form == 0 ? 3 : t.form == 1 ? 1 : 2;
            if (n != c + 1 || o[c].kind != O_NAME || !gpr(0)) return false;
            const int cc = cond_code(o[c].text);
            if (cc < 0 || (t.form && cc > 13)) return false;
            for (int i = 1; i < c; i++) if (!gpr(i) || sf(i) != sf(0)) return false;
            const uint32_t regs = t.form == 0 ? rm(2) | rn(1) : t.form == 1 ? (31u << 16) | (31u << 5) : rm(1) | rn(1);
            return emit(sf(0) | t.op | regs | ((uint32_t)(t.form ? cc ^ 1 : cc) << 12) | rd(0));
        }
        if (m == "ccmp" || m == "ccmn") {
            int64_t v = 0, f = 0;
            const int cc = n == 4 && o[3].kind == O_NAME ? cond_code(o[3].text) : -1;
            if (cc < 0 || !gpr(0) || !imm(2, 0, 15, f)) return false;
            const uint32_t w = sf(0) | (m == "ccmp" ? 0x7A400000u : 0x3A400000u) | ((uint32_t)cc << 12) | rn(0) | (uint32_t)f;
            if (o[1].kind == O_REG) return gpr(1) && sf(1) == sf(0) ? emit(w | rm(1)) : false;
            return imm(1, 0, 31, v) ? emit(w | 0x800 | ((uint32_t)v << 16)) : false;
        }
        return false;
    }
    struct Simple { const char* name; uint32_t op; };
    template <size_t N> const Simple* find(const Simple (&t)[N]) const {
        for (const Simple& e : t) if (m == e.name) return &e;
        return nullptr;
    }
    bool integer() {
        static const Simple THREE[] = {{"udiv", 0x1AC00800}, {"sdiv", 0x1AC00C00}, {"lslv", 0x1AC02000}, {"lsrv", 0x1AC02400}, {"asrv", 0x1AC02800}, {"rorv", 0x1AC02C00},
                                       {"adc", 0x1A000000}, {"adcs", 0x3A000000}, {"sbc", 0x5A000000}, {"sbcs", 0x7A000000}};
        if (const Simple* t = find(THREE)) return n == 3 && gpr(0) && gpr(1) && gpr(2) && sf(0) == sf(1) && sf(0) == sf(2) ? emit(sf(0) | t->op | rm(2) | rn(1) | rd(0)) : false;
        static const Simple NEG[] = {{"ngc", 0x5A0003E0}, {"ngcs", 0x7A0003E0}};
        if (const Simple* t = find(NEG)) return n == 2 && gpr(0) && gpr(1) && sf(0) == sf(1) ? emit(sf(0) | t->op | rm(1) | rd(0)) : false;
        static const Simple ONE[] = {{"rbit", 0x5AC00000}, {"rev16", 0x5AC00400}, {"clz", 0x5AC01000}, {"cls", 0x5AC01400}};
        if (n == 2 && gpr(0)) {
            if (const Simple* t = find(ONE)) return gpr(1) && sf(0) == sf(1) ? emit(sf(0) | t->op | rn(1) | rd(0)) : false;
            if (m == "rev" || m == "rev64") return gpr(1) && sf(0) == sf(1) && (sf(0) || m == "rev") ? emit(sf(0) | 0x5AC00800 | (sf(0) ? 0x400 : 0) | rn(1) | rd(0)) : false;
            if (m == "rev32") return reg(0, R_X) && reg(1, R_X) ? emit(0xDAC00800 | rn(1) | rd(0)) : false;
        }
        static const Simple FOUR[] = {{"madd", 0x1B000000}, {"msub", 0x1B008000}};
        static const Simple MUL[] = {{"mul", 0x1B007C00}, {"mneg", 0x1B00FC00}};
        if (const Simple* t = find(FOUR)) return n == 4 && gpr(0) && gpr(1) && gpr(2) && gpr(3) && sf(0) == sf(1) && sf(0) == sf(2) && sf(0) == sf(3) ? emit(sf(0) | t->op | rm(2) | ra(3) | rn(1) | rd(0)) : false;
        if (n == 3 && gpr(0)) if (const Simple* t = find(MUL)) return gpr(1) && gpr(2) && sf(0) == sf(1) && sf(0) == sf(2) ? emit(sf(0) | t->op | rm(2) | rn(1) | rd(0)) : false;
        static const Simple LONG4[] = {{"smaddl", 0x9B200000}, {"smsubl", 0x9B208000}, {"umaddl", 0x9BA00000}, {"umsubl", 0x9BA08000}};
        static const Simple LONG3[] = {{"smull", 0x9B207C00}, {"smnegl", 0x9B20FC00}, {"umull", 0x9BA07C00}, {"umnegl", 0x9BA0FC00}};
        static const Simple HIGH[] = {{"smulh", 0x9B407C00}, {"umulh", 0x9BC07C00}};
        if (const Simple* t = find(LONG4)) return n == 4 && reg(0, R_X) && reg(1, R_W) && reg(2, R_W) && reg(3, R_X) ? emit(t->op | rm(2) | ra(3) | rn(1) | rd(0)) : false;
        if (n == 3 && reg(0, R_X)) {
            if (const Simple* t = find(LONG3)) return reg(1, R_W) && reg(2, R_W) ? emit(t->op | rm(2) | rn(1) | rd(0)) : false;
            if (const Simple* t = find(HIGH)) return reg(1, R_X) && reg(2, R_X) ? emit(t->op | rm(2) | rn(1) | rd(0)) : false;
        }
        static const Simple CRC[] = {{"crc32b", 0x1AC04000}, {"crc32h", 0x1AC04400}, {"crc32w", 0x1AC04800}, {"crc32x", 0x9AC04C00},
                                     {"crc32cb", 0x1AC05000}, {"crc32ch", 0x1AC05400}, {"crc32cw", 0x1AC05800}, {"crc32cx", 0x9AC05C00}};
        if (const Simple* t = find(CRC)) return n == 3 && reg(0, R_W) && reg(1, R_W) && reg(2, t->op >> 31 ? R_X : R_W) ? emit(t->op | rm(2) | rn(1) | rd(0)) : false;
        if (m == "extr") {
            int64_t k = 0;
            return n == 4 && gpr(0) && gpr(1) && gpr(2) && sf(0) == sf(1) && sf(0) == sf(2) && imm(3, 0, sf(0) ? 63 : 31, k)
                 ? emit(sf(0) | (sf(0) ? 0x00400000u : 0u) | 0x13800000 | rm(2) | ((uint32_t)k << 10) | rn(1) | rd(0)) : false;
        }
        static const struct { const char* name; uint8_t sub, flags; } ADD[] = {{"add", 0, 0}, {"adds", 0, 1}, {"sub", 1, 0}, {"subs", 1, 1}};
        if (n >= 3 && !reg(0, R_V) && !scalar(0)) for (const auto& t : ADD) if (m == t.name) return add_sub(t.sub, t.flags, 0, 1, 2);
        if (m == "cmp" || m == "cmn") return add_sub(m == "cmp", true, -1, 0, 1);
        if ((m == "neg" || m == "negs") && n >= 2 && gpr(0)) {
            if (!gpr(1) || sf(0) != sf(1) || n > 3) return false;
            uint32_t how = 0, k = 0;
            if (n == 3) { if (o[2].kind != O_SHIFT || o[2].shift > S_ASR || !o[2].has_amount || o[2].amount < 0 || o[2].amount > (sf(0) ? 63 : 31)) return false; how = o[2].shift; k = (uint32_t)o[2].amount; }
            return emit(sf(0) | (m == "negs" ? 0x6B0003E0u : 0x4B0003E0u) | (how << 22) | rm(1) | (k << 10) | rd(0));
        }
        static const struct { const char* name; uint8_t opc, invert; } LOG[] = {{"and", 0, 0}, {"bic", 0, 1}, {"orr", 1, 0}, {"orn", 1, 1}, {"eor", 2, 0}, {"eon", 2, 1}, {"ands", 3, 0}, {"bics", 3, 1}};
        if (n >= 3 && !reg(0, R_V)) for (const auto& t : LOG) if (m == t.name) return logic(t.opc, t.invert, 0, 1, 2);
        if (m == "tst") return logic(3, false, -1, 0, 1);
        if (m == "mvn" && n >= 2 && gpr(0)) return o[1].kind == O_REG ? logic(1, true, 0, -1, 1) : false;
        if (m == "mov") return move();
        if (m == "movz") return move_wide(0x52800000);
        if (m == "movn") return move_wide(0x12800000);
        if (m == "movk") return move_wide(0x72800000);
        static const struct { const char* name; uint8_t kind; } SH[] = {{"lsl", S_LSL}, {"lsr", S_LSR}, {"asr", S_ASR}, {"ror", S_ROR}};
        for (const auto& t : SH) if (m == t.name) return shift(t.kind);
        return field() || conditional();
    }

    // ---- Jumps and the system ----
    bool jump() {
        if (m == "b" || m == "bl") return n == 1 && relative(0, m == "b" ? 0x14000000 : 0x94000000, m == "b" ? 282 : 283, 26, 0, 2);
        if (m.size() >= 4 && m[0] == 'b' && m[1] == '.') { const int cc = cond_code(std::string_view(m).substr(2)); return cc >= 0 && n == 1 && relative(0, 0x54000000 | (uint32_t)cc, 280, 19, 5, 2); }
        if (m.size() == 3 && m[0] == 'b' && n == 1 && o[0].kind != O_REG) { const int cc = cond_code(std::string_view(m).substr(1)); if (cc >= 0) return relative(0, 0x54000000 | (uint32_t)cc, 280, 19, 5, 2); }
        if (m == "cbz" || m == "cbnz") return n == 2 && gpr(0) && relative(1, sf(0) | (m == "cbz" ? 0x34000000u : 0x35000000u) | rd(0), 280, 19, 5, 2);
        if (m == "tbz" || m == "tbnz") {
            int64_t b = 0;
            if (n != 3 || !gpr(0) || !imm(1, 0, sf(0) ? 63 : 31, b)) return false;
            return relative(2, ((uint32_t)b >> 5 << 31) | (m == "tbz" ? 0x36000000u : 0x37000000u) | (((uint32_t)b & 31) << 19) | rd(0), 279, 14, 5, 2);
        }
        if (m == "adr") return n == 2 && reg(0, R_X) && relative(1, 0x10000000 | rd(0), 274, 21, 0, 0);
        if (m == "adrp") {
            static const How T[] = {{"", 275}, {"pg_hi21", 275}, {"pg_hi21_nc", 276}, {"got", 311}, {"gottprel", 541}, {"tlsdesc", 562}, {"tlsgd", 513}, {"tlsldm", 518}};
            if (n != 2 || !reg(0, R_X) || !as_number(o[1])) return false;
            const uint32_t type = how_type(o[1].how, T);
            if (!type) return false;
            if (o[1].v.kind == detail::VK_ABS && o[1].sharp && !(o[1].v.val & 4095)) {
                const uint32_t u = (uint32_t)(o[1].v.val >> 12);
                return emit(0x90000000 | ((u & 3) << 29) | (((u >> 2) & 0x7FFFF) << 5) | rd(0));
            }
            if (!place(o[1])) return false;
            if (!o[1].v.unresolved) reloc(o[1].v, type);
            return emit(0x90000000 | rd(0));
        }
        static const Simple BR[] = {{"br", 0xD61F0000}, {"blr", 0xD63F0000}, {"braaz", 0xD61F081F}, {"brabz", 0xD61F0C1F}, {"blraaz", 0xD63F081F}, {"blrabz", 0xD63F0C1F}};
        if (const Simple* t = find(BR)) return n == 1 && reg(0, R_X) ? emit(t->op | rn(0)) : false;
        static const Simple BRA[] = {{"braa", 0xD71F0800}, {"brab", 0xD71F0C00}, {"blraa", 0xD73F0800}, {"blrab", 0xD73F0C00}};
        if (const Simple* t = find(BRA)) return n == 2 && reg(0, R_X) && (reg(1, R_X) || reg(1, R_SP)) && !(reg(1, R_X) && rd(1) == 31) ? emit(t->op | rn(0) | rd(1)) : false;
        if (m == "ret") return n == 0 ? emit(0xD65F03C0) : n == 1 && reg(0, R_X) ? emit(0xD65F0000 | rn(0)) : false;
        static const Simple PAC1[] = {{"pacia", 0xDAC10000}, {"pacib", 0xDAC10400}, {"pacda", 0xDAC10800}, {"pacdb", 0xDAC10C00}, {"autia", 0xDAC11000}, {"autib", 0xDAC11400}, {"autda", 0xDAC11800}, {"autdb", 0xDAC11C00}};
        if (const Simple* t = find(PAC1)) return n == 2 && reg(0, R_X) && (reg(1, R_X) || reg(1, R_SP)) && !(reg(1, R_X) && rd(1) == 31) ? emit(t->op | rn(1) | rd(0)) : false;
        static const Simple PACZ[] = {{"paciza", 0xDAC123E0}, {"pacizb", 0xDAC127E0}, {"pacdza", 0xDAC12BE0}, {"pacdzb", 0xDAC12FE0}, {"autiza", 0xDAC133E0}, {"autizb", 0xDAC137E0},
                                      {"autdza", 0xDAC13BE0}, {"autdzb", 0xDAC13FE0}, {"xpaci", 0xDAC143E0}, {"xpacd", 0xDAC147E0}};
        if (const Simple* t = find(PACZ)) return n == 1 && reg(0, R_X) ? emit(t->op | rd(0)) : false;
        if (m == "pacga") return n == 3 && reg(0, R_X) && reg(1, R_X) && (reg(2, R_X) || reg(2, R_SP)) && !(reg(2, R_X) && rd(2) == 31) ? emit(0x9AC03000 | rm(2) | rn(1) | rd(0)) : false;
        return false;
    }
    static bool system_register(std::string_view name, uint32_t& code);
    static bool system_operation(const std::string& kind, std::string_view name, uint32_t& code, bool& has_reg);
    bool system() {
        static const Simple PLAIN[] = {
            {"nop", 0xD503201F}, {"yield", 0xD503203F}, {"wfe", 0xD503205F}, {"wfi", 0xD503207F}, {"sev", 0xD503209F}, {"sevl", 0xD50320BF}, {"dgh", 0xD50320DF},
            {"xpaclri", 0xD50320FF}, {"pacia1716", 0xD503211F}, {"pacib1716", 0xD503215F}, {"autia1716", 0xD503219F}, {"autib1716", 0xD50321DF}, {"esb", 0xD503221F},
            {"csdb", 0xD503229F}, {"paciaz", 0xD503231F}, {"paciasp", 0xD503233F}, {"pacibz", 0xD503235F}, {"pacibsp", 0xD503237F}, {"autiaz", 0xD503239F},
            {"autiasp", 0xD50323BF}, {"autibz", 0xD50323DF}, {"autibsp", 0xD50323FF}, {"eret", 0xD69F03E0}, {"eretaa", 0xD69F0BFF}, {"eretab", 0xD69F0FFF},
            {"retaa", 0xD65F0BFF}, {"retab", 0xD65F0FFF}, {"drps", 0xD6BF03E0}, {"ssbb", 0xD503309F}, {"pssbb", 0xD503349F}, {"sb", 0xD50330FF}, {"cfinv", 0xD500401F}};
        if (n == 0) if (const Simple* t = find(PLAIN)) return emit(t->op);
        if (n == 0 && (m == "axflag" || m == "xaflag")) return emit(m == "axflag" ? 0xD500405F : 0xD500403F);
        if (m == "setf8" || m == "setf16") return n == 1 && reg(0, R_W) ? emit((m == "setf8" ? 0x3A00080Du : 0x3A00480Du) | rn(0)) : false;
        if (m == "rmif") { int64_t a = 0, b = 0; return n == 3 && reg(0, R_X) && imm(1, 0, 63, a) && imm(2, 0, 15, b) ? emit(0xBA000400 | ((uint32_t)a << 15) | rn(0) | (uint32_t)b) : false; }
        int64_t v = 0;
        if (m == "hint") return n == 1 && imm(0, 0, 127, v) ? emit(0xD503201F | ((uint32_t)v << 5)) : false;
        if (m == "bti") {
            const std::string t = n == 1 ? lower(o[0].text) : std::string();
            const int k = n == 0 ? 0 : t == "c" ? 1 : t == "j" ? 2 : t == "jc" ? 3 : -1;
            return k >= 0 ? emit(0xD503241F | ((uint32_t)k << 6)) : false;
        }
        static const Simple TRAP[] = {{"svc", 0xD4000001}, {"hvc", 0xD4000002}, {"smc", 0xD4000003}, {"brk", 0xD4200000}, {"hlt", 0xD4400000}, {"dcps1", 0xD4A00001}, {"dcps2", 0xD4A00002}, {"dcps3", 0xD4A00003}};
        if (const Simple* t = find(TRAP)) return (n == 0 && m[0] == 'd') ? emit(t->op) : n == 1 && imm(0, 0, 65535, v) ? emit(t->op | ((uint32_t)v << 5)) : false;
        if (m == "udf") return n == 1 && imm(0, 0, 65535, v) ? emit((uint32_t)v) : false;
        if (m == "clrex") return n == 0 ? emit(0xD5033F5F) : n == 1 && imm(0, 0, 15, v) ? emit(0xD503305F | ((uint32_t)v << 8)) : false;
        if (m == "dmb" || m == "dsb" || m == "isb") {
            const uint32_t op = m == "dmb" ? 0xD50330BF : m == "dsb" ? 0xD503309F : 0xD50330DF;
            if (n == 0) return m == "isb" ? emit(op | 0xF00) : false;
            static const struct { const char* name; uint8_t code; } T[] = {{"sy", 15}, {"st", 14}, {"ld", 13}, {"ish", 11}, {"ishst", 10}, {"ishld", 9}, {"nsh", 7}, {"nshst", 6}, {"nshld", 5}, {"osh", 3}, {"oshst", 2}, {"oshld", 1}};
            const std::string t = lower(o[0].text);
            if (n == 1) for (const auto& e : T) if (t == e.name && (m != "isb" || e.code == 15)) return emit(op | ((uint32_t)e.code << 8));
            return n == 1 && imm(0, 0, 15, v) ? emit(op | ((uint32_t)v << 8)) : false;
        }
        uint32_t code = 0;
        if (m == "mrs") return n == 2 && reg(0, R_X) && o[1].kind == O_NAME && system_register(o[1].text, code) ? emit(0xD5200000 | code | rd(0)) : false;
        if (m == "msr") {
            if (n != 2 || o[0].kind != O_NAME) return false;
            if (o[1].kind == O_REG) return reg(1, R_X) && system_register(o[0].text, code) ? emit(0xD5000000 | code | rd(1)) : false;
            static const struct { const char* name; uint8_t op1, op2, top; } T[] = {{"spsel", 0, 5, 1}, {"daifset", 3, 6, 15}, {"daifclr", 3, 7, 15}, {"pan", 0, 4, 1}, {"uao", 0, 3, 1}, {"dit", 3, 2, 1}, {"ssbs", 3, 1, 1}, {"tco", 3, 4, 1}};
            const std::string t = lower(o[0].text);
            for (const auto& e : T) if (t == e.name) return imm(1, 0, e.top, v) ? emit(0xD500401F | ((uint32_t)e.op1 << 16) | ((uint32_t)v << 8) | ((uint32_t)e.op2 << 5)) : false;
            return false;
        }
        if (m == "sys" || m == "sysl") {
            const int b = m == "sysl" ? 1 : 0;
            int64_t op1 = 0, op2 = 0;
            uint32_t c[2] = {0, 0};
            if (n < b + 4 || n > 5 || (b && (n != 5 || !reg(0, R_X))) || !imm(b, 0, 7, op1) || !imm(b + 3, 0, 7, op2)) return false;
            for (int i = 0; i < 2; i++) {
                const std::string t = lower(o[b + 1 + i].text);
                if (t.size() < 2 || t.size() > 3 || t[0] != 'c') return false;
                c[i] = (uint32_t)atoi(t.c_str() + 1);
                if (c[i] > 15) return false;
            }
            if (!b && n == 5 && !reg(4, R_X)) return false;
            return emit((b ? 0xD5280000u : 0xD5080000u) | ((uint32_t)op1 << 16) | (c[0] << 12) | (c[1] << 8) | ((uint32_t)op2 << 5) | (b ? rd(0) : n == 5 ? rd(4) : 31u));
        }
        if (m == "ic" || m == "dc" || m == "at" || m == "tlbi") {
            bool has = false;
            if (n < 1 || !system_operation(m, o[0].text, code, has) || n != (has ? 2 : 1) || (has && !reg(1, R_X))) return false;
            return emit(0xD5080000 | code | (has ? rd(1) : 31u));
        }
        return false;
    }

    // ---- Memory ----
    bool offset(const Opnd& p, int64_t& v) const {
        if (p.x.cls || !p.how.empty()) return false;
        v = p.has_off ? p.v.val : 0;
        return !p.has_off || p.v.kind == detail::VK_ABS;
    }
    // One register. `size` is that of the access, `w` has the bits for size and opc.
    bool one(uint32_t w, uint32_t size, uint32_t literal, uint32_t t) {
        const int a = 1;
        if (n < 2 || n > 3) return false;
        if (o[a].kind != O_MEM) {
            if (n != 2 || !literal) return false;
            if (o[a].kind == O_LITERAL) return false;   // see the file
            return relative(a, literal | t, 273, 19, 5, 2);
        }
        const Opnd& p = o[a];
        const uint32_t base = rn(a);
        int64_t v = 0;
        if (n == 3) {
            if (p.pre || p.has_off || p.x.cls || !imm(2, -256, 255, v)) return false;
            return emit(w | 0x400 | (((uint32_t)v & 511) << 12) | base | t);
        }
        if (p.x.cls) {
            uint32_t how = p.shifted ? p.shift : (uint32_t)S_LSL;
            if (how == S_LSL) { if (p.x.cls != R_X || (p.shifted && !p.has_amount)) return false; how = S_UXTX; }
            else if (how == S_UXTX) return false;
            if (how != S_UXTW && how != S_UXTX && how != S_SXTW && how != S_SXTX) return false;
            if ((p.x.cls == R_X) != ((how & 1) != 0)) return false;
            const uint32_t s = p.shifted && p.has_amount && (p.amount != 0 || size == 0);
            if (p.shifted && p.has_amount && p.amount != 0 && p.amount != (int64_t)size) return false;
            return emit(w | 0x200800 | ((uint32_t)p.x.n << 16) | ((how - S_UXTB) << 13) | (s << 12) | base | t);
        }
        if (!p.how.empty()) {
            static const How PLAIN[] = {{"lo12", 278}, {"tprel_lo12", 552}, {"tprel_lo12_nc", 553}, {"dtprel_lo12", 531}, {"dtprel_lo12_nc", 532}};
            static const How GOT[] = {{"got_lo12", 312}, {"gottprel_lo12", 542}, {"tlsdesc_lo12", 563}};
            uint32_t type = size == 3 ? how_type(p.how, GOT) : 0;
            if (!type) {
                type = how_type(p.how, PLAIN);
                if (!type) return false;
                static const uint16_t LO12[] = {278, 284, 285, 286, 299};
                if (type == 278) type = LO12[size];
                else if (size > 3) return false;
                else type += size * 2;
            }
            if (p.pre || !place(p)) return false;
            if (!p.v.unresolved) reloc(p.v, type);
            return emit(w | 0x01000000 | base | t);
        }
        if (!offset(p, v)) return false;
        if (p.pre) return v >= -256 && v <= 255 ? emit(w | 0xC00 | (((uint32_t)v & 511) << 12) | base | t) : no("a number is out of range");
        if (v >= 0 && (v & ((1LL << size) - 1)) == 0 && (v >> size) < 4096) return emit(w | 0x01000000 | ((uint32_t)(v >> size) << 10) | base | t);
        if (v >= -256 && v <= 255) return emit(w | (((uint32_t)v & 511) << 12) | base | t);
        return no("a number is out of range");
    }
    bool unscaled(uint32_t w, uint32_t extra, uint32_t t, int at = 1) {
        int64_t v = 0;
        if (n != at + 1 || o[at].kind != O_MEM || o[at].pre || !offset(o[at], v)) return false;
        return v >= -256 && v <= 255 ? emit(w | extra | (((uint32_t)v & 511) << 12) | rn(at) | t) : no("a number is out of range");
    }
    static int prefetch(std::string_view s) {
        const std::string t = lower(s);
        if (t.size() < 9) return -1;
        const int kind = t.compare(0, 3, "pld") == 0 ? 0 : t.compare(0, 3, "pli") == 0 ? 1 : t.compare(0, 3, "pst") == 0 ? 2 : -1;
        if (kind < 0 || t[3] != 'l' || t[4] < '1' || t[4] > '3') return -1;
        const std::string r = t.substr(5);
        return r == "keep" ? kind * 8 + (t[4] - '1') * 2 : r == "strm" ? kind * 8 + (t[4] - '1') * 2 + 1 : -1;
    }
    // The bits for a register of ldr or str: size, V and opc.
    bool access(int i, bool load, uint32_t& w, uint32_t& size, uint32_t& literal) const {
        if (reg(i, R_W)) { w = 0xB8000000; size = 2; literal = 0x18000000; }
        else if (reg(i, R_X)) { w = 0xF8000000; size = 3; literal = 0x58000000; }
        else if (scalar(i)) {
            size = sz(i);
            w = 0x3C000000 | (size < 4 ? size << 30 : 0x00800000u);
            literal = size < 2 ? 0 : 0x1C000000 | ((size - 2) << 30);
        } else return false;
        if (load) w |= 0x00400000; else literal = 0;
        return true;
    }
    bool memory() {
        if (n == 0) return false;
        uint32_t w = 0, size = 0, literal = 0;
        if (m == "ldr" || m == "str") return access(0, m == "ldr", w, size, literal) && one(w, size, literal, rd(0));
        if (m == "ldur" || m == "stur") return access(0, m == "ldur", w, size, literal) && unscaled(w, 0, rd(0));
        if (m == "ldtr" || m == "sttr") return gpr(0) && access(0, m == "ldtr", w, size, literal) && unscaled(w, 0x800, rd(0));
        if (m == "prfm" || m == "prfum") {
            int64_t v = 0;
            int p = o[0].kind == O_NAME ? prefetch(o[0].text) : -1;
            if (p < 0) { if (!imm(0, 0, 31, v)) return false; p = (int)v; }
            return m == "prfm" ? (n == 2 && one(0xF8800000, 3, 0xD8000000, (uint32_t)p)) : unscaled(0xF8800000, 0, (uint32_t)p);
        }
        // ldr b, h and their signed forms, with the letters after ldr, ldur, ldtr, ldapur
        static const struct { const char* name; uint32_t w; uint8_t size, sign; } PART[] = {
            {"strb", 0x38000000, 0, 0}, {"ldrb", 0x38400000, 0, 0}, {"ldrsb", 0x38800000, 0, 1}, {"strh", 0x78000000, 1, 0}, {"ldrh", 0x78400000, 1, 0}, {"ldrsh", 0x78800000, 1, 1}, {"ldrsw", 0xB8800000, 2, 2}};
        std::string t = m;
        uint32_t form = 0;
        if (t.size() > 4 && (t.compare(0, 3, "ldu") == 0 || t.compare(0, 3, "stu") == 0) && t[3] == 'r') { form = 1; t.erase(2, 1); }
        else if (t.size() > 4 && (t.compare(0, 3, "ldt") == 0 || t.compare(0, 3, "stt") == 0) && t[3] == 'r') { form = 2; t.erase(2, 1); }
        for (const auto& e : PART) {
            if (t != e.name) continue;
            if (!(e.sign == 1 ? gpr(0) : e.sign == 2 ? reg(0, R_X) : reg(0, R_W))) return false;
            w = e.w | (e.sign == 1 && reg(0, R_W) ? 0x00400000u : 0u);
            if (form) return unscaled(w, form == 2 ? 0x800 : 0, rd(0));
            return one(w, e.size, e.sign == 2 ? 0x98000000 : 0, rd(0));
        }
        static const struct { const char* name; uint32_t w; uint8_t cls; } RCPC[] = {
            {"stlurb", 0x19000000, 0}, {"ldapurb", 0x19400000, 0}, {"ldapursb", 0x19800000, 1}, {"stlurh", 0x59000000, 0}, {"ldapurh", 0x59400000, 0}, {"ldapursh", 0x59800000, 1},
            {"stlur", 0x99000000, 3}, {"ldapur", 0x99400000, 3}, {"ldapursw", 0x99800000, 2}};
        for (const auto& e : RCPC) {
            if (m != e.name) continue;
            if (!(e.cls == 0 ? reg(0, R_W) : e.cls == 2 ? reg(0, R_X) : gpr(0))) return false;
            return unscaled(e.w | (e.cls == 1 && reg(0, R_W) ? 0x00400000u : 0u) | (e.cls == 3 && reg(0, R_X) ? 0x40000000u : 0u), 0, rd(0));
        }
        if (m == "ldp" || m == "stp" || m == "ldnp" || m == "stnp" || m == "ldpsw") return pair();
        if (m == "ldraa" || m == "ldrab") {
            int64_t v = 0;
            if (n != 2 || !reg(0, R_X) || o[1].kind != O_MEM || !offset(o[1], v) || (v & 7) || v < -4096 || v > 4088) return false;
            const uint32_t u = (uint32_t)(v >> 3) & 1023;
            return emit(0xF8200400 | (m == "ldrab" ? 0x00800000u : 0u) | (u >> 9 << 22) | ((u & 511) << 12) | (o[1].pre ? 0x800u : 0u) | rn(1) | rd(0));
        }
        return exclusive() || atomic() || structures();
    }
    bool pair() {
        uint32_t w = 0, size = 0;
        if (n < 3 || n > 4 || o[0].kind != O_REG || o[1].kind != O_REG || o[0].r.cls != o[1].r.cls || o[2].kind != O_MEM) return false;
        if (m == "ldpsw") { if (!reg(0, R_X)) return false; w = 0x68000000; size = 2; }
        else if (reg(0, R_W)) { w = 0x28000000; size = 2; }
        else if (reg(0, R_X)) { w = 0xA8000000; size = 3; }
        else if (scalar(0) && sz(0) >= 2) { size = sz(0); w = 0x2C000000 | ((size - 2) << 30); }
        else return false;
        if (m[0] == 'l') w |= 0x00400000;
        int64_t v = 0;
        uint32_t mode = 2;
        if (n == 4) { if (o[2].has_off || o[2].pre || !imm(3, -1024, 1008, v)) return false; mode = 1; }
        else { if (!offset(o[2], v)) return false; if (o[2].pre) mode = 3; }
        if (m == "ldnp" || m == "stnp") { if (mode != 2) return false; mode = 0; }
        if ((v & ((1LL << size) - 1)) || (v >> size) < -64 || (v >> size) > 63 || o[2].x.cls) return no("a number is out of range");
        return emit(w | (mode << 23) | (((uint32_t)(v >> size) & 127) << 15) | ra(1) | rn(2) | rd(0));
    }
    bool at_base(int i) const { return i == n - 1 && o[i].kind == O_MEM && !o[i].pre && !o[i].x.cls && (!o[i].has_off || (o[i].v.kind == detail::VK_ABS && o[i].v.val == 0 && o[i].how.empty())); }
    bool exclusive() {
        static const struct { const char* name; uint32_t op; uint8_t status, pair; } T[] = {
            {"stxr", 0x08007C00, 1, 0}, {"stlxr", 0x0800FC00, 1, 0}, {"ldxr", 0x085F7C00, 0, 0}, {"ldaxr", 0x085FFC00, 0, 0}, {"stlr", 0x089FFC00, 0, 0}, {"ldar", 0x08DFFC00, 0, 0},
            {"stllr", 0x089F7C00, 0, 0}, {"ldlar", 0x08DF7C00, 0, 0}, {"ldapr", 0x38BFC000, 0, 0}, {"stxp", 0x08200000, 1, 1}, {"stlxp", 0x08208000, 1, 1}, {"ldxp", 0x087F0000, 0, 1}, {"ldaxp", 0x087F8000, 0, 1}};
        for (const auto& t : T) {
            const size_t l = strlen(t.name);
            if (m.compare(0, l, t.name) != 0 || m.size() > l + 1) continue;
            const char part = m.size() > l ? m[l] : 0;
            if (part && (t.pair || (part != 'b' && part != 'h'))) continue;
            const int r = t.status;
            if (n != r + t.pair + 2 || !gpr(r) || !at_base(n - 1) || (t.status && !reg(0, R_W)) || (part && !reg(r, R_W))) return false;
            if (t.pair && (!gpr(r + 1) || sf(r) != sf(r + 1))) return false;
            const uint32_t size = part == 'b' ? 0u : part == 'h' ? 1u : sf(r) ? 3u : 2u;
            return emit((size << 30) | t.op | (t.status ? rm(0) : 0u) | (t.pair ? ra(r + 1) : 0u) | rn(n - 1) | rd(r));
        }
        return false;
    }
    bool atomic() {
        static const struct { const char* name; uint32_t op; uint8_t store; } T[] = {
            {"ldadd", 0x38200000, 0}, {"ldclr", 0x38201000, 0}, {"ldeor", 0x38202000, 0}, {"ldset", 0x38203000, 0}, {"ldsmax", 0x38204000, 0}, {"ldsmin", 0x38205000, 0},
            {"ldumax", 0x38206000, 0}, {"ldumin", 0x38207000, 0}, {"swp", 0x38208000, 0}, {"stadd", 0x38200000, 1}, {"stclr", 0x38201000, 1}, {"steor", 0x38202000, 1},
            {"stset", 0x38203000, 1}, {"stsmax", 0x38204000, 1}, {"stsmin", 0x38205000, 1}, {"stumax", 0x38206000, 1}, {"stumin", 0x38207000, 1}, {"casp", 0, 2}, {"cas", 0x08A07C00, 3}};
        for (const auto& t : T) {
            const size_t l = strlen(t.name);
            if (m.compare(0, l, t.name) != 0) continue;
            std::string r = m.substr(l);
            uint32_t acquire = 0, release = 0, size = 4;
            if (!r.empty() && r[0] == 'a') { acquire = 1; r.erase(0, 1); }
            if (!r.empty() && r[0] == 'l') { release = 1; r.erase(0, 1); }
            if (r == "b" || r == "h") { size = r == "b" ? 0 : 1; r.clear(); }
            if (!r.empty()) continue;
            if (!gpr(0) || !at_base(n - 1) || (size < 2 && !reg(0, R_W))) return false;
            if (size == 4) size = sf(0) ? 3 : 2;
            if (t.store == 2) {
                if (n != 5 || size < 2 || !gpr(1) || !gpr(2) || !gpr(3) || sf(1) != sf(0) || sf(2) != sf(0) || sf(3) != sf(0) || (rd(0) & 1) || (rd(2) & 1) || rd(1) != ((rd(0) + 1) & 31) || rd(3) != ((rd(2) + 1) & 31)) return false;
                return emit(((size - 2) << 30) | 0x08207C00 | (acquire << 22) | (release << 15) | rm(0) | rn(4) | rd(2));
            }
            if (t.store == 1) return n == 2 && !acquire ? emit((size << 30) | t.op | (release << 22) | rm(0) | rn(1) | 31u) : false;
            if (n != 3 || !gpr(1) || sf(1) != sf(0)) return false;
            if (t.store == 3) return emit((size << 30) | t.op | (acquire << 22) | (release << 15) | rm(0) | rn(2) | rd(1));
            return emit((size << 30) | t.op | (acquire << 23) | (release << 22) | rm(0) | rn(2) | rd(1));
        }
        return false;
    }
    // ld1 ... st4, all elements, one of them, or one for all
    bool structures() {
        if (m.size() < 3 || m.size() > 4 || (m.compare(0, 2, "ld") != 0 && m.compare(0, 2, "st") != 0) || m[2] < '1' || m[2] > '4') return false;
        const bool load = m[0] == 'l', all = m.size() == 4;
        const uint32_t k = (uint32_t)(m[2] - '0');
        if (all && (m[3] != 'r' || !load)) return false;
        if (n < 2 || n > 3 || o[0].kind != O_LIST || o[1].kind != O_MEM || o[1].pre || o[1].has_off || o[1].x.cls) return false;
        const uint32_t e = es(0), count = o[0].count;
        uint32_t w = load ? 0x00400000u : 0u, bytes = 0;
        if (o[0].r.index >= 0) {
            if (all || count != k || e > 3 || o[0].r.index >= (16 >> e)) return false;
            const uint32_t i = (uint32_t)o[0].r.index;
            uint32_t opcode = (e == 0 ? 0u : e == 1 ? 2u : 4u) | ((k - 1) >> 1), size = 0, s = 0, qb = 0;
            if (e == 0) { qb = i >> 3; s = (i >> 2) & 1; size = i & 3; }
            else if (e == 1) { qb = i >> 2; s = (i >> 1) & 1; size = (i & 1) << 1; }
            else if (e == 2) { qb = i >> 1; s = i & 1; }
            else { qb = i; size = 1; }
            w |= 0x0D000000 | (qb << 30) | (((k - 1) & 1) << 21) | (opcode << 13) | (s << 12) | (size << 10);
            bytes = k << e;
        } else {
            if (o[0].r.lanes == 255 || (((uint32_t)o[0].r.lanes << e) < 8) || e > 3) return false;
            w |= q(0) | (e << 10);
            if (all) { if (count != k) return false; w |= 0x0D00C000 | (((k - 1) & 1) << 21) | (((k - 1) >> 1) << 13); bytes = k << e; }
            else {
                static const uint8_t ONES[] = {0, 7, 10, 6, 2};
                static const uint8_t MORE[] = {0, 0, 8, 4, 0};
                if (k > 1 && (count != k || (e == 3 && o[0].r.lanes == 1))) return false;
                w |= 0x0C000000 | ((uint32_t)(k == 1 ? ONES[count] : MORE[k]) << 12);
                bytes = count * (q(0) ? 16 : 8);
            }
        }
        if (n == 3) {
            w |= 0x00800000;
            if (o[2].kind == O_REG) { if (!reg(2, R_X) || rd(2) == 31) return false; w |= rm(2); }
            else { int64_t v = 0; if (!imm(2, bytes, bytes, v)) return false; w |= 31u << 16; }
        }
        return emit(w | rn(1) | rd(0));
    }

    // ---- Floating-point numbers ----
    static bool small_float(double f, uint32_t& b) {   // those that fit in 8 bits
        uint64_t u;
        memcpy(&u, &f, 8);
        if (u & 0x0000FFFFFFFFFFFFULL) return false;
        const uint32_t h = (uint32_t)(u >> 48), e = (h >> 4) & 0x7FF;
        const uint32_t b6 = (e >> 10) ^ 1;
        if (((e >> 2) & 0xFF) != (b6 ? 0xFFu : 0u)) return false;
        b = ((h >> 15) << 7) | (b6 << 6) | ((e & 3) << 4) | (h & 15);
        return true;
    }
    bool fp_type(int i, uint32_t& t) const { if (reg(i, R_S)) t = 0; else if (reg(i, R_D)) t = 1; else if (reg(i, R_H)) t = 3; else return false; t <<= 22; return true; }
    bool same_scalar(int i, int j) const { return scalar(i) && scalar(j) && o[i].r.cls == o[j].r.cls; }
    bool floating() {
        uint32_t t = 0;
        if (n == 0) return false;
        static const Simple ONE[] = {{"fmov", 0x1E204000}, {"fabs", 0x1E20C000}, {"fneg", 0x1E214000}, {"fsqrt", 0x1E21C000}, {"frintn", 0x1E244000}, {"frintp", 0x1E24C000}, {"frintm", 0x1E254000},
                                     {"frintz", 0x1E25C000}, {"frinta", 0x1E264000}, {"frintx", 0x1E274000}, {"frinti", 0x1E27C000}};
        if (n == 2 && fp_type(0, t) && same_scalar(0, 1)) if (const Simple* e = find(ONE)) return emit(e->op | t | rn(1) | rd(0));
        static const Simple TWO[] = {{"fmul", 0x1E200800}, {"fdiv", 0x1E201800}, {"fadd", 0x1E202800}, {"fsub", 0x1E203800}, {"fmax", 0x1E204800}, {"fmin", 0x1E205800}, {"fmaxnm", 0x1E206800},
                                     {"fminnm", 0x1E207800}, {"fnmul", 0x1E208800}};
        if (n == 3 && fp_type(0, t) && same_scalar(0, 1) && same_scalar(0, 2)) if (const Simple* e = find(TWO)) return emit(e->op | t | rm(2) | rn(1) | rd(0));
        static const Simple THREE[] = {{"fmadd", 0x1F000000}, {"fmsub", 0x1F008000}, {"fnmadd", 0x1F200000}, {"fnmsub", 0x1F208000}};
        if (const Simple* e = find(THREE)) return n == 4 && fp_type(0, t) && same_scalar(0, 1) && same_scalar(0, 2) && same_scalar(0, 3) ? emit(e->op | t | rm(2) | ra(3) | rn(1) | rd(0)) : false;
        if (m == "fcmp" || m == "fcmpe") {
            if (n != 2 || !fp_type(0, t)) return false;
            const uint32_t w = 0x1E202000 | t | rn(0) | (m == "fcmpe" ? 16u : 0u);
            return same_scalar(0, 1) ? emit(w | rm(1)) : zero(1) ? emit(w | 8) : false;
        }
        if (m == "fccmp" || m == "fccmpe") {
            int64_t f = 0;
            const int cc = n == 4 && o[3].kind == O_NAME ? cond_code(o[3].text) : -1;
            return cc >= 0 && fp_type(0, t) && same_scalar(0, 1) && imm(2, 0, 15, f) ? emit(0x1E200400 | t | rm(1) | ((uint32_t)cc << 12) | rn(0) | (m == "fccmpe" ? 16u : 0u) | (uint32_t)f) : false;
        }
        if (m == "fcsel") {
            const int cc = n == 4 && o[3].kind == O_NAME ? cond_code(o[3].text) : -1;
            return cc >= 0 && fp_type(0, t) && same_scalar(0, 1) && same_scalar(0, 2) ? emit(0x1E200C00 | t | rm(2) | ((uint32_t)cc << 12) | rn(1) | rd(0)) : false;
        }
        if (m == "fcvt" && n == 2) {
            uint32_t to = 0;
            return fp_type(1, t) && fp_type(0, to) && t != to ? emit(0x1E224000 | t | (to >> 7) | rn(1) | rd(0)) : false;
        }
        if (m == "fjcvtzs") return n == 2 && reg(0, R_W) && reg(1, R_D) ? emit(0x1E7E0000 | rn(1) | rd(0)) : false;
        if (m == "fmov") {
            if (n != 2) return false;
            if (gpr(0) && fp_type(1, t)) return (t == 3u << 22 || (t != 0) == (sf(0) != 0)) ? emit(sf(0) | 0x1E260000 | t | rn(1) | rd(0)) : false;
            if (gpr(1) && fp_type(0, t)) return (t == 3u << 22 || (t != 0) == (sf(1) != 0)) ? emit(sf(1) | 0x1E270000 | t | rn(1) | rd(0)) : false;
            if (reg(0, R_X) && elem(1) && es(1) == 3 && o[1].r.index == 1) return emit(0x9EAE0000 | rn(1) | rd(0));
            if (reg(1, R_X) && elem(0) && es(0) == 3 && o[0].r.index == 1) return emit(0x9EAF0000 | rn(1) | rd(0));
            double f = 0;
            uint32_t b = 0;
            if (fp_type(0, t) && real(1, f)) {
                if (f == 0 && !std::signbit(f)) return emit((t == 1u << 22 ? 0x9E670000u : 0x1E270000u | t) | (31u << 5) | rd(0));
                return small_float(f, b) ? emit(0x1E201000 | t | (b << 13) | rd(0)) : no("this number cannot be part of the instruction");
            }
            return false;
        }
        static const struct { const char* name; uint32_t op; uint8_t fixed; } CV[] = {
            {"fcvtns", 0x1E200000, 0}, {"fcvtnu", 0x1E210000, 0}, {"fcvtas", 0x1E240000, 0}, {"fcvtau", 0x1E250000, 0}, {"fcvtps", 0x1E280000, 0}, {"fcvtpu", 0x1E290000, 0},
            {"fcvtms", 0x1E300000, 0}, {"fcvtmu", 0x1E310000, 0}, {"fcvtzs", 0x1E380000, 1}, {"fcvtzu", 0x1E390000, 1}, {"scvtf", 0x1E220000, 2}, {"ucvtf", 0x1E230000, 2}};
        for (const auto& e : CV) {
            if (m != e.name) continue;
            const int g = e.fixed == 2 ? 1 : 0;
            if (n < 2 || !gpr(g) || !fp_type(1 - g, t)) return false;
            if (n == 2) return emit(sf(g) | e.op | t | rn(1) | rd(0));
            int64_t k = 0;
            return n == 3 && e.fixed && imm(2, 1, sf(g) ? 64 : 32, k) ? emit(sf(g) | (e.op & ~0x00200000u) | t | ((uint32_t)(64 - k) << 10) | rn(1) | rd(0)) : false;
        }
        return false;
    }

    // ---- Vectors ----
    enum : uint8_t { B = 1, H = 2, S = 4, D = 8, BH = 3, BHS = 7, ALL = 15, HS = 6, SD = 12, HSD = 14 };
    struct Row { const char* name; uint8_t u, op, sizes, scalars; };
    template <size_t N> const Row* row(const Row (&t)[N]) const {
        for (const Row& e : t) if (m == e.name) return &e;
        return nullptr;
    }
    // v.T, v.T, v.T or b h s d three times
    bool three_same() {
        static const Row T[] = {
            {"shadd", 0, 0, BHS, 0}, {"sqadd", 0, 1, ALL, ALL}, {"srhadd", 0, 2, BHS, 0}, {"shsub", 0, 4, BHS, 0}, {"sqsub", 0, 5, ALL, ALL}, {"cmgt", 0, 6, ALL, D}, {"cmge", 0, 7, ALL, D},
            {"sshl", 0, 8, ALL, D}, {"sqshl", 0, 9, ALL, ALL}, {"srshl", 0, 10, ALL, D}, {"sqrshl", 0, 11, ALL, ALL}, {"smax", 0, 12, BHS, 0}, {"smin", 0, 13, BHS, 0}, {"sabd", 0, 14, BHS, 0},
            {"saba", 0, 15, BHS, 0}, {"add", 0, 16, ALL, D}, {"cmtst", 0, 17, ALL, D}, {"mla", 0, 18, BHS, 0}, {"mul", 0, 19, BHS, 0}, {"smaxp", 0, 20, BHS, 0}, {"sminp", 0, 21, BHS, 0},
            {"sqdmulh", 0, 22, HS, HS}, {"addp", 0, 23, ALL, 0}, {"uhadd", 1, 0, BHS, 0}, {"uqadd", 1, 1, ALL, ALL}, {"urhadd", 1, 2, BHS, 0}, {"uhsub", 1, 4, BHS, 0}, {"uqsub", 1, 5, ALL, ALL},
            {"cmhi", 1, 6, ALL, D}, {"cmhs", 1, 7, ALL, D}, {"ushl", 1, 8, ALL, D}, {"uqshl", 1, 9, ALL, ALL}, {"urshl", 1, 10, ALL, D}, {"uqrshl", 1, 11, ALL, ALL}, {"umax", 1, 12, BHS, 0},
            {"umin", 1, 13, BHS, 0}, {"uabd", 1, 14, BHS, 0}, {"uaba", 1, 15, BHS, 0}, {"sub", 1, 16, ALL, D}, {"cmeq", 1, 17, ALL, D}, {"mls", 1, 18, BHS, 0}, {"pmul", 1, 19, B, 0},
            {"umaxp", 1, 20, BHS, 0}, {"uminp", 1, 21, BHS, 0}, {"sqrdmulh", 1, 22, HS, HS}};
        // The same with the operands the other way round
        static const struct { const char* name; const char* other; } SWAP[] = {{"cmlt", "cmgt"}, {"cmle", "cmge"}, {"cmlo", "cmhi"}, {"cmls", "cmhs"}, {"fcmlt", "fcmgt"}, {"fcmle", "fcmge"}, {"faclt", "facgt"}, {"facle", "facge"}};
        if (n != 3 || o[0].kind != O_REG || o[1].kind != O_REG || o[2].kind != O_REG) return false;
        for (const auto& s : SWAP) if (m == s.name) { m = s.other; const Opnd t = o[1]; o[1] = o[2]; o[2] = t; break; }
        const bool sc = same_scalar(0, 1) && same_scalar(0, 2);
        if (!sc && !(same(0, 1) && same(0, 2))) return false;
        const uint32_t regs = rm(2) | rn(1) | rd(0), form = sc ? 0x5E200400u : 0x0E200400u | q(0), e = sc ? sz(0) : es(0);
        if (e > 3) return false;
        if (const Row* t = row(T)) return ((sc ? t->scalars : t->sizes) >> e & 1) && !(!sc && e == 3 && !q(0)) ? emit(form | ((uint32_t)t->u << 29) | (e << 22) | ((uint32_t)t->op << 11) | regs) : false;
        static const Simple LOGIC[] = {{"and", 0x0E201C00}, {"bic", 0x0E601C00}, {"orr", 0x0EA01C00}, {"orn", 0x0EE01C00}, {"eor", 0x2E201C00}, {"bsl", 0x2E601C00}, {"bit", 0x2EA01C00}, {"bif", 0x2EE01C00}};
        if (!sc && e == 0) if (const Simple* t = find(LOGIC)) return emit(t->op | q(0) | regs);
        // u, op, and 2 for the half of them with the high bit of the size
        static const Row F[] = {
            {"fmaxnm", 0, 24, 0, 0}, {"fmla", 0, 25, 0, 0}, {"fadd", 0, 26, 0, 0}, {"fmulx", 0, 27, 0, 1}, {"fcmeq", 0, 28, 0, 1}, {"fmax", 0, 30, 0, 0}, {"frecps", 0, 31, 0, 1}, {"fminnm", 0, 24, 2, 0},
            {"fmls", 0, 25, 2, 0}, {"fsub", 0, 26, 2, 0}, {"fmin", 0, 30, 2, 0}, {"frsqrts", 0, 31, 2, 1}, {"fmaxnmp", 1, 24, 0, 0}, {"faddp", 1, 26, 0, 0}, {"fmul", 1, 27, 0, 0}, {"fcmge", 1, 28, 0, 1},
            {"facge", 1, 29, 0, 1}, {"fmaxp", 1, 30, 0, 0}, {"fdiv", 1, 31, 0, 0}, {"fminnmp", 1, 24, 2, 0}, {"fabd", 1, 26, 2, 1}, {"fcmgt", 1, 28, 2, 1}, {"facgt", 1, 29, 2, 1}, {"fminp", 1, 30, 2, 0}};
        if (const Row* t = row(F)) {
            if (e == 0 || (sc && !t->scalars) || (!sc && e == 3 && !q(0))) return false;
            const uint32_t u = (uint32_t)t->u << 29, high = (uint32_t)t->sizes << 22;
            if (e == 1) return emit((form & ~0x00200000u) | 0x00400000 | u | high | (((uint32_t)t->op & 7) << 11) | regs);
            return emit(form | u | high | ((e - 2) << 22) | ((uint32_t)t->op << 11) | regs);
        }
        static const Simple EXTRA[] = {{"sqrdmlah", 0x2E008400}, {"sqrdmlsh", 0x2E008C00}};
        if (const Simple* t = find(EXTRA)) return e == 1 || e == 2 ? emit(t->op | (sc ? 0x50000000u : q(0)) | (e << 22) | regs) : false;
        return false;
    }
    // Two registers, perhaps with 0 behind them
    bool two_misc() {
        if (n < 2 || o[0].kind != O_REG || o[1].kind != O_REG) return false;
        const bool sc = same_scalar(0, 1);
        const uint32_t regs = rn(1) | rd(0);
        if (sc || same(0, 1)) {
            const uint32_t e = sc ? sz(0) : es(0), form = sc ? 0x5E200800u : 0x0E200800u | q(0);
            if (e > 3) return false;
            const bool one_d = !sc && e == 3 && !q(0);
            static const Row T[] = {
                {"rev64", 0, 0, BHS, 0}, {"rev16", 0, 1, B, 0}, {"suqadd", 0, 3, ALL, ALL}, {"cls", 0, 4, BHS, 0}, {"cnt", 0, 5, B, 0}, {"sqabs", 0, 7, ALL, ALL}, {"abs", 0, 11, ALL, D},
                {"rev32", 1, 0, BH, 0}, {"usqadd", 1, 3, ALL, ALL}, {"clz", 1, 4, BHS, 0}, {"sqneg", 1, 7, ALL, ALL}, {"neg", 1, 11, ALL, D}, {"not", 1, 5, B, 0}, {"mvn", 1, 5, B, 0}};
            static const Row Z[] = {{"cmgt", 0, 8, ALL, D}, {"cmeq", 0, 9, ALL, D}, {"cmlt", 0, 10, ALL, D}, {"cmge", 1, 8, ALL, D}, {"cmle", 1, 9, ALL, D}};
            const Row* t = n == 2 ? row(T) : n == 3 && zero(2) ? row(Z) : nullptr;
            if (t) return ((sc ? t->scalars : t->sizes) >> e & 1) && !one_d ? emit(form | ((uint32_t)t->u << 29) | (e << 22) | ((uint32_t)t->op << 12) | regs) : false;
            if (m == "rbit" && n == 2) return !sc && e == 0 ? emit(0x2E605800 | q(0) | regs) : false;
            static const Row FZ[] = {{"fcmgt", 0, 12, 2, 1}, {"fcmeq", 0, 13, 2, 1}, {"fcmlt", 0, 14, 2, 1}, {"fcmge", 1, 12, 2, 1}, {"fcmle", 1, 13, 2, 1}};
            static const Row F[] = {
                {"frintn", 0, 24, 0, 0}, {"frintm", 0, 25, 0, 0}, {"fcvtns", 0, 26, 0, 1}, {"fcvtms", 0, 27, 0, 1}, {"fcvtas", 0, 28, 0, 1}, {"scvtf", 0, 29, 0, 1}, {"fabs", 0, 15, 2, 0}, {"frintp", 0, 24, 2, 0},
                {"frintz", 0, 25, 2, 0}, {"fcvtps", 0, 26, 2, 1}, {"fcvtzs", 0, 27, 2, 1}, {"frecpe", 0, 29, 2, 1}, {"frecpx", 0, 31, 2, 3}, {"frinta", 1, 24, 0, 0}, {"frintx", 1, 25, 0, 0}, {"fcvtnu", 1, 26, 0, 1},
                {"fcvtmu", 1, 27, 0, 1}, {"fcvtau", 1, 28, 0, 1}, {"ucvtf", 1, 29, 0, 1}, {"fneg", 1, 15, 2, 0}, {"frinti", 1, 25, 2, 0}, {"fcvtpu", 1, 26, 2, 1}, {"fcvtzu", 1, 27, 2, 1}, {"frsqrte", 1, 29, 2, 1}, {"fsqrt", 1, 31, 2, 0}};
            t = n == 2 ? row(F) : n == 3 && zero(2) ? row(FZ) : nullptr;
            if (t) {
                if (e == 0 || one_d || (sc ? !(t->scalars & 1) : t->scalars == 3)) return false;
                const uint32_t w = form | ((uint32_t)t->u << 29) | ((uint32_t)t->sizes << 22) | ((uint32_t)t->op << 12) | regs;
                return emit(e == 1 ? w | 0x00580000 : w | ((e - 2) << 22));
            }
            if (m == "urecpe" || m == "ursqrte") return !sc && n == 2 && e == 2 ? emit((m == "urecpe" ? 0x0EA1C800u : 0x2EA1C800u) | q(0) | regs) : false;
        }
        // Elements of twice or half the size
        std::string t = m;
        const bool second = t.size() > 2 && t.back() == '2';
        if (second) t.pop_back();
        static const struct { const char* name; uint32_t op; uint8_t scalar; } NARROW[] = {{"xtn", 0x0E212800, 0}, {"sqxtn", 0x0E214800, 1}, {"sqxtun", 0x2E212800, 1}, {"uqxtn", 0x2E214800, 1}};
        for (const auto& e : NARROW) {
            if (t != e.name || n != 2) continue;
            if (scalar(0) && scalar(1)) return e.scalar && !second && sz(1) == sz(0) + 1 && sz(0) < 3 ? emit(e.op | 0x50000000 | (sz(0) << 22) | regs) : false;
            return vec(0) && vec(1) && es(1) == es(0) + 1 && q(1) && (q(0) != 0) == second && es(0) < 3 ? emit(e.op | q(0) | (es(0) << 22) | regs) : false;
        }
        if (t == "fcvtn" || t == "fcvtxn") {
            if (n != 2) return false;
            if (t == "fcvtxn" && reg(0, R_S) && reg(1, R_D) && !second) return emit(0x7E616800 | regs);
            if (!vec(0) || !vec(1) || es(1) != es(0) + 1 || !q(1) || (q(0) != 0) != second || es(0) < 1 || es(0) > 2 || (t == "fcvtxn" && es(0) != 2)) return false;
            return emit((t == "fcvtn" ? 0x0E216800u : 0x2E216800u) | q(0) | ((es(0) - 1) << 22) | regs);
        }
        if (t == "fcvtl") return n == 2 && vec(0) && vec(1) && es(0) == es(1) + 1 && q(0) && (q(1) != 0) == second && es(1) >= 1 && es(1) <= 2 ? emit(0x0E217800 | q(1) | ((es(1) - 1) << 22) | regs) : false;
        if (t == "shll") { int64_t k = 0; return n == 3 && vec(0) && vec(1) && es(0) == es(1) + 1 && q(0) && (q(1) != 0) == second && es(1) < 3 && imm(2, 8 << es(1), 8 << es(1), k) ? emit(0x2E213800 | q(1) | (es(1) << 22) | regs) : false; }
        static const Simple PAIRS[] = {{"saddlp", 0x0E202800}, {"uaddlp", 0x2E202800}, {"sadalp", 0x0E206800}, {"uadalp", 0x2E206800}};
        if (const Simple* p = find(PAIRS)) return n == 2 && vec(0) && vec(1) && es(0) == es(1) + 1 && q(0) == q(1) && es(1) < 3 ? emit(p->op | q(1) | (es(1) << 22) | regs) : false;
        // All elements of one register into one
        static const struct { const char* name; uint32_t op; uint8_t wide; } ACROSS[] = {{"saddlv", 0x0E303800, 1}, {"uaddlv", 0x2E303800, 1}, {"smaxv", 0x0E30A800, 0}, {"umaxv", 0x2E30A800, 0}, {"sminv", 0x0E31A800, 0},
                                                                                       {"uminv", 0x2E31A800, 0}, {"addv", 0x0E31B800, 0}};
        for (const auto& e : ACROSS) if (m == e.name) return n == 2 && scalar(0) && vec(1) && es(1) < 3 && sz(0) == es(1) + e.wide && !(es(1) == 2 && !q(1)) ? emit(e.op | q(1) | (es(1) << 22) | regs) : false;
        static const Simple FACROSS[] = {{"fmaxnmv", 0x2E30C800}, {"fmaxv", 0x2E30F800}, {"fminnmv", 0x2EB0C800}, {"fminv", 0x2EB0F800}};
        if (const Simple* f = find(FACROSS)) return n == 2 && reg(0, R_S) && vec(1) && es(1) == 2 && q(1) ? emit(f->op | q(1) | regs) : n == 2 && reg(0, R_H) && vec(1) && es(1) == 1 ? emit((f->op & ~0x20000000u) | q(1) | regs) : false;
        if (m == "addp") return n == 2 && reg(0, R_D) && vec(1) && es(1) == 3 && q(1) ? emit(0x5EF1B800 | regs) : false;
        static const Simple FPAIR[] = {{"fmaxnmp", 0x7E30C800}, {"faddp", 0x7E30D800}, {"fmaxp", 0x7E30F800}, {"fminnmp", 0x7EB0C800}, {"fminp", 0x7EB0F800}};
        if (const Simple* f = find(FPAIR)) {
            if (n != 2 || !scalar(0) || !reg(1, R_V) || es(1) != sz(0) || o[1].r.lanes != 2) return false;
            return es(1) == 1 ? emit((f->op & ~0x20000000u) | regs) : es(1) <= 3 ? emit(f->op | ((es(1) - 2) << 22) | regs) : false;
        }
        return false;
    }
    // saddl, addhn and the like: the elements differ in size
    bool three_different() {
        static const struct { const char* name; uint8_t u, op, form, sizes; } T[] = {   // form 0 long, 1 wide, 2 narrow
            {"saddl", 0, 0, 0, BHS}, {"saddw", 0, 1, 1, BHS}, {"ssubl", 0, 2, 0, BHS}, {"ssubw", 0, 3, 1, BHS}, {"addhn", 0, 4, 2, BHS}, {"sabal", 0, 5, 0, BHS}, {"subhn", 0, 6, 2, BHS}, {"sabdl", 0, 7, 0, BHS},
            {"smlal", 0, 8, 0, BHS}, {"sqdmlal", 0, 9, 0, HS}, {"smlsl", 0, 10, 0, BHS}, {"sqdmlsl", 0, 11, 0, HS}, {"smull", 0, 12, 0, BHS}, {"sqdmull", 0, 13, 0, HS}, {"pmull", 0, 14, 0, B | D},
            {"uaddl", 1, 0, 0, BHS}, {"uaddw", 1, 1, 1, BHS}, {"usubl", 1, 2, 0, BHS}, {"usubw", 1, 3, 1, BHS}, {"raddhn", 1, 4, 2, BHS}, {"uabal", 1, 5, 0, BHS}, {"rsubhn", 1, 6, 2, BHS}, {"uabdl", 1, 7, 0, BHS},
            {"umlal", 1, 8, 0, BHS}, {"umlsl", 1, 10, 0, BHS}, {"umull", 1, 12, 0, BHS}};
        if (n != 3) return false;
        std::string s = m;
        const bool second = s.back() == '2';
        if (second) s.pop_back();
        for (const auto& t : T) {
            if (s != t.name) continue;
            const uint32_t regs = rm(2) | rn(1) | rd(0), w = 0x0E200000 | ((uint32_t)t.u << 29) | ((uint32_t)t.op << 12) | regs;
            if (scalar(0)) return (t.op == 9 || t.op == 11 || t.op == 13) && !second && same_scalar(1, 2) && sz(0) == sz(1) + 1 && (t.sizes >> sz(1) & 1) ? emit(w | 0x50000000 | (sz(1) << 22)) : false;
            if (o[2].kind != O_REG || !vec(0) || !vec(1) || !vec(2)) return false;
            const int small = t.form == 2 ? 0 : 2;
            const uint32_t e = es(small);
            const bool fits = t.form == 0 ? same(1, 2) && es(0) == e + 1 && q(0) : t.form == 1 ? same(0, 1) && es(0) == e + 1 && q(0) : same(1, 2) && es(1) == e + 1 && q(1);
            return fits && (q(small) != 0) == second && (t.sizes >> e & 1) ? emit(w | q(small) | (e << 22)) : false;
        }
        return false;
    }
    // The last operand is one element: v2.s[1]
    bool indexed() {
        if (n != 3 || !elem(2) || o[0].kind != O_REG || o[1].kind != O_REG) return false;
        const uint32_t e = es(2), i = (uint32_t)o[2].r.index;
        uint32_t place = 0;
        static const struct { const char* name; uint8_t u, op, form; } T[] = {   // form 0 same size, 1 long; 2 more: scalars too; 4 more: floating point; 8 dot product
            {"mla", 1, 0, 0}, {"umlal", 1, 2, 1}, {"mls", 1, 4, 0}, {"umlsl", 1, 6, 1}, {"umull", 1, 10, 1}, {"smlal", 0, 2, 1}, {"sqdmlal", 0, 3, 3}, {"smlsl", 0, 6, 1}, {"sqdmlsl", 0, 7, 3}, {"mul", 0, 8, 0},
            {"smull", 0, 10, 1}, {"sqdmull", 0, 11, 3}, {"sqdmulh", 0, 12, 2}, {"sqrdmulh", 0, 13, 2}, {"sqrdmlah", 1, 13, 2}, {"sqrdmlsh", 1, 15, 2}, {"fmla", 0, 1, 6}, {"fmls", 0, 5, 6}, {"fmul", 0, 9, 6}, {"fmulx", 1, 9, 6},
            {"sdot", 0, 14, 8}, {"udot", 1, 14, 8}};
        std::string s = m;
        const bool second = s.back() == '2';
        if (second) s.pop_back();
        for (const auto& t : T) {
            if (s != t.name) continue;
            uint32_t w = 0x0F000000 | ((uint32_t)t.u << 29) | ((uint32_t)t.op << 12) | rn(1) | rd(0);
            if (t.form == 8) {   // v2.4b[1]
                if (second || o[2].r.lanes != 4 || e != 0 || i > 3 || !vec(0) || es(0) != 2 || !vec(1) || es(1) != 0 || q(0) != q(1)) return false;
                return emit(w | q(0) | 0x00800000 | rm(2) | ((i & 1) << 21) | (i >> 1 << 11));
            }
            if (o[2].r.lanes != 255) return false;
            if (e == 1) { if (o[2].r.n > 15) return no("only v0 to v15 can be here"); place = ((i >> 2) << 11) | (((i >> 1) & 1) << 21) | ((i & 1) << 20); }
            else if (e == 2) place = ((i >> 1) << 11) | ((i & 1) << 21);
            else if (e == 3 && (t.form & 4)) place = i << 11;
            else return false;
            w |= place | rm(2);
            w |= (t.form & 4) ? (e == 1 ? 0u : e << 22) : e << 22;
            if (scalar(0)) return (t.form & 2) && !second && scalar(1) && sz(1) == e && sz(0) == e + (t.form & 1) ? emit(w | 0x50000000) : false;
            if (!vec(0) || !vec(1) || es(1) != e || es(0) != e + (t.form & 1)) return false;
            if (t.form & 1) return q(0) && (q(1) != 0) == second ? emit(w | q(1)) : false;
            return !second && q(0) == q(1) && !(e == 3 && !q(0)) ? emit(w | q(0)) : false;
        }
        return false;
    }
    bool shift_vector() {
        static const struct { const char* name; uint8_t u, op, form, scalars; } T[] = {   // form 0 right, 1 left, 2 narrow, 3 long, 4 fixed point
            {"sshr", 0, 0, 0, D}, {"ssra", 0, 2, 0, D}, {"srshr", 0, 4, 0, D}, {"srsra", 0, 6, 0, D}, {"shl", 0, 10, 1, D}, {"sqshl", 0, 14, 1, ALL}, {"shrn", 0, 16, 2, 0}, {"rshrn", 0, 17, 2, 0}, {"sqshrn", 0, 18, 2, BHS},
            {"sqrshrn", 0, 19, 2, BHS}, {"sshll", 0, 20, 3, 0}, {"scvtf", 0, 28, 4, HSD}, {"fcvtzs", 0, 31, 4, HSD}, {"ushr", 1, 0, 0, D}, {"usra", 1, 2, 0, D}, {"urshr", 1, 4, 0, D}, {"ursra", 1, 6, 0, D}, {"sri", 1, 8, 0, D},
            {"sli", 1, 10, 1, D}, {"sqshlu", 1, 12, 1, ALL}, {"uqshl", 1, 14, 1, ALL}, {"sqshrun", 1, 16, 2, BHS}, {"sqrshrun", 1, 17, 2, BHS}, {"uqshrn", 1, 18, 2, BHS}, {"uqrshrn", 1, 19, 2, BHS}, {"ushll", 1, 20, 3, 0},
            {"ucvtf", 1, 28, 4, HSD}, {"fcvtzu", 1, 31, 4, HSD}};
        std::string s = m;
        const bool second = s.size() > 2 && s.back() == '2';
        if (second) s.pop_back();
        const bool extend = s == "sxtl" || s == "uxtl";
        if (n != (extend ? 2 : 3) || o[0].kind != O_REG || o[1].kind != O_REG) return false;
        if (extend) s = s[0] == 's' ? "sshll" : "ushll";
        for (const auto& t : T) {
            if (s != t.name) continue;
            const bool sc = scalar(0) && scalar(1);
            if (!sc && (!vec(0) || !vec(1))) return false;
            const int small = t.form == 3 ? 1 : 0;
            const uint32_t e = sc ? sz(small) : es(small), other = sc ? sz(1 - small) : es(1 - small);
            const int64_t bits = 8LL << e;
            int64_t k = 0;
            if (e > 3) return false;
            if (sc && !(t.scalars >> e & 1)) return false;
            if (t.form == 2 || t.form == 3) { if (other != e + 1 || e > 2 || (!sc && (!q(1 - small) || (q(small) != 0) != second)) || (sc && second)) return false; }
            else if (other != e || second || (!sc && (q(0) != q(1) || (e == 3 && !q(0))))) return false;
            if (t.form == 4 && e == 0) return false;
            const bool left = t.form == 1 || t.form == 3;
            if (!extend && !imm(2, left ? 0 : 1, left ? bits - 1 : bits, k)) return false;
            const uint32_t code = (uint32_t)(left ? bits + k : 2 * bits - k);
            return emit((sc ? 0x5F000400u : 0x0F000400u | q(small)) | ((uint32_t)t.u << 29) | (code << 16) | ((uint32_t)t.op << 11) | rn(1) | rd(0));
        }
        return false;
    }
    bool move_vector() {
        // mov is dup, ins, umov or orr
        if (vec(0) && vec(1)) return same(0, 1) && es(0) == 0 ? emit(0x0EA01C00 | q(0) | rm(1) | rn(1) | rd(0)) : false;
        if (elem(0)) return insert();
        if (gpr(0) && elem(1)) return (es(1) == 3) == (sf(0) != 0) && es(1) >= 2 ? to_general(0x0E003C00) : false;
        if (scalar(0) && elem(1)) return duplicate();
        return false;
    }
    uint32_t imm5(int i) const { return ((uint32_t)(o[i].r.index * 2 + 1) << es(i)) << 16; }
    bool insert() {
        if (n != 2 || !elem(0)) return false;
        if (gpr(1)) return (es(0) == 3) == (sf(1) != 0) ? emit(0x4E001C00 | imm5(0) | rn(1) | rd(0)) : false;
        return elem(1) && es(1) == es(0) ? emit(0x6E000400 | imm5(0) | ((uint32_t)o[1].r.index << es(1) << 11) | rn(1) | rd(0)) : false;
    }
    bool to_general(uint32_t op) { return emit(op | (sf(0) >> 1) | imm5(1) | rn(1) | rd(0)); }
    bool duplicate() {
        if (n != 2) return false;
        if (scalar(0) && elem(1)) return sz(0) == es(1) && es(1) < 4 ? emit(0x5E000400 | imm5(1) | rn(1) | rd(0)) : false;
        if (!vec(0) || es(0) > 3 || (es(0) == 3 && !q(0))) return false;
        if (elem(1)) return es(1) == es(0) ? emit(0x0E000400 | q(0) | imm5(1) | rn(1) | rd(0)) : false;
        return gpr(1) && (es(0) == 3) == (sf(1) != 0) ? emit(0x0E000C00 | q(0) | (1u << (16 + es(0))) | rn(1) | rd(0)) : false;
    }
    static uint32_t abc(uint32_t b) { return ((b >> 5) << 16) | ((b & 31) << 5); }
    bool constant_vector() {
        const bool negate = m == "mvni", movi = m == "movi", keep = m == "orr" || m == "bic";
        if (m == "fmov") {
            double f = 0;
            uint32_t b = 0;
            if (n != 2 || !vec(0) || !real(1, f) || es(0) == 0 || (es(0) == 3 && !q(0))) return false;
            if (!small_float(f, b)) return no("this number cannot be part of the instruction");
            return emit(0x0F00F400 | q(0) | (es(0) == 3 ? 0x20000000u : es(0) == 1 ? 0x800u : 0u) | abc(b) | rd(0));
        }
        if (!(negate || movi || keep) || n < 2 || n > 3 || o[1].kind == O_REG || !as_number(o[1]) || o[1].v.kind != detail::VK_ABS) return false;
        if (movi && n == 2 && (reg(0, R_D) || (vec(0) && es(0) == 3 && q(0)))) {
            const uint64_t v = (uint64_t)o[1].v.val;
            uint32_t b = 0;
            for (uint32_t i = 0; i < 8; i++) { const uint32_t x = (uint32_t)(v >> (8 * i)) & 255; if (x == 255) b |= 1u << i; else if (x) return no("this number cannot be part of the instruction"); }
            return emit((reg(0, R_D) ? 0x2F00E400u : 0x6F00E400u) | abc(b) | rd(0));
        }
        int64_t v = 0;
        if (!vec(0) || es(0) > 2 || !imm(1, 0, 255, v)) return false;
        const uint32_t e = es(0);
        uint32_t k = 0;
        bool ones = false;
        if (n == 3) {
            if (o[2].kind != O_SHIFT || (o[2].shift != S_LSL && o[2].shift != S_MSL) || o[2].amount < 0 || (o[2].amount & 7)) return false;
            ones = o[2].shift == S_MSL;
            k = (uint32_t)o[2].amount >> 3;
        }
        if (k >= (1u << e) || (ones && (e != 2 || k < 1 || k > 2 || keep))) return false;
        if (e == 0) return movi ? emit(0x0F00E400 | q(0) | abc((uint32_t)v) | rd(0)) : false;
        uint32_t cmode = ones ? 12 + (k - 1) : e == 2 ? k * 2 : 8 + k * 2;
        if (keep) cmode |= 1;
        return emit(0x0F000400 | q(0) | (negate || m == "bic" ? 0x20000000u : 0u) | (cmode << 12) | abc((uint32_t)v) | rd(0));
    }
    bool vectors() {
        if (n < 2) return false;
        static const Simple PERM[] = {{"uzp1", 0x0E001800}, {"trn1", 0x0E002800}, {"zip1", 0x0E003800}, {"uzp2", 0x0E005800}, {"trn2", 0x0E006800}, {"zip2", 0x0E007800}};
        if (const Simple* t = find(PERM)) return n == 3 && same(0, 1) && same(0, 2) && es(0) < 4 && !(es(0) == 3 && !q(0)) ? emit(t->op | q(0) | (es(0) << 22) | rm(2) | rn(1) | rd(0)) : false;
        if (m == "ext") { int64_t k = 0; return n == 4 && same(0, 1) && same(0, 2) && es(0) == 0 && imm(3, 0, q(0) ? 15 : 7, k) ? emit(0x2E000000 | q(0) | rm(2) | ((uint32_t)k << 11) | rn(1) | rd(0)) : false; }
        if (m == "tbl" || m == "tbx") return n == 3 && vec(0) && es(0) == 0 && same(0, 2) && o[1].kind == O_LIST && o[1].r.index < 0 && es(1) == 0 && o[1].r.lanes == 16 ? emit(0x0E000000 | q(0) | rm(2) | ((uint32_t)(o[1].count - 1) << 13) | (m == "tbx" ? 0x1000u : 0u) | rn(1) | rd(0)) : false;
        if (m == "fcadd" || m == "fcmla") {   // complex numbers, ARMv8.3: the last number is a quarter turn times 1 to 3
            int64_t k = 0;
            const bool add = m == "fcadd";
            if (n != 4 || !same(0, 1) || es(0) == 0 || es(0) > 3 || (es(0) == 3 && !q(0)) || !imm(3, 0, 270, k) || k % 90 || (add && k % 180 == 0)) return false;
            const uint32_t turn = (uint32_t)(k / 90), regs = rm(2) | rn(1) | rd(0) | (es(0) << 22) | q(0);
            if (same(0, 2)) return emit(add ? 0x2E00E400 | (turn >> 1 << 12) | regs : 0x2E00C400 | (turn << 11) | regs);
            if (add || !elem(2) || o[2].r.lanes != 255 || es(2) != es(0) || es(0) > 2) return false;
            const uint32_t i = (uint32_t)o[2].r.index;
            if (i >= (q(0) ? 8u : 4u) >> es(0) || (es(0) == 2 && !q(0))) return false;
            return emit(0x2F001000 | (turn << 13) | (es(0) == 1 ? ((i >> 1) << 11) | ((i & 1) << 21) : i << 11) | regs);
        }
        if (m == "dup") return duplicate();
        if (m == "ins") return insert();
        if (m == "umov") return n == 2 && gpr(0) && elem(1) && (es(1) == 3) == (sf(0) != 0) ? to_general(0x0E003C00) : false;
        if (m == "smov") return n == 2 && gpr(0) && elem(1) && es(1) < (sf(0) ? 3u : 2u) ? to_general(0x0E002C00) : false;
        if ((m == "sdot" || m == "udot") && n == 3 && vec(2)) return same(1, 2) && vec(0) && es(1) == 0 && es(0) == 2 && q(0) == q(1) ? emit((m == "sdot" ? 0x0E809400u : 0x2E809400u) | q(0) | rm(2) | rn(1) | rd(0)) : false;
        if (constant_vector()) return true;
        if (!why.empty()) return false;
        return indexed() || three_same() || two_misc() || three_different() || (why.empty() && shift_vector()) || crypto();
    }
    bool crypto() {
        static const struct { const char* name; uint32_t op; const char* form; } T[] = {   // v: .16b, w: .4s, x: .2d, r: .2d with q0
            {"aese", 0x4E284800, "vv"}, {"aesd", 0x4E285800, "vv"}, {"aesmc", 0x4E286800, "vv"}, {"aesimc", 0x4E287800, "vv"}, {"sha1h", 0x5E280800, "ss"}, {"sha1su1", 0x5E281800, "ww"}, {"sha256su0", 0x5E282800, "ww"},
            {"sha1c", 0x5E000000, "qsw"}, {"sha1p", 0x5E001000, "qsw"}, {"sha1m", 0x5E002000, "qsw"}, {"sha1su0", 0x5E003000, "www"}, {"sha256h", 0x5E004000, "qqw"}, {"sha256h2", 0x5E005000, "qqw"}, {"sha256su1", 0x5E006000, "www"},
            {"sha512h", 0xCE608000, "qqx"}, {"sha512h2", 0xCE608400, "qqx"}, {"sha512su0", 0xCEC08000, "xx"}, {"sha512su1", 0xCE608800, "xxx"}, {"rax1", 0xCE608C00, "xxx"}, {"eor3", 0xCE000000, "vvvv"}, {"bcax", 0xCE200000, "vvvv"}};
        for (const auto& t : T) {
            if (m != t.name) continue;
            if (n != (int)strlen(t.form)) return false;
            for (int i = 0; i < n; i++) {
                const char c = t.form[i];
                if (!(c == 's' ? reg(i, R_S) : c == 'q' ? reg(i, R_Q) : vec(i) && q(i) && es(i) == (c == 'v' ? 0u : c == 'w' ? 2u : 3u))) return false;
            }
            return emit(t.op | (n > 3 ? ra(3) : 0u) | (n > 2 ? rm(2) : 0u) | rn(1) | rd(0));
        }
        int64_t k = 0;
        if (m == "xar") return n == 4 && same(0, 1) && same(0, 2) && es(0) == 3 && q(0) && imm(3, 0, 63, k) ? emit(0xCE800000 | rm(2) | ((uint32_t)k << 10) | rn(1) | rd(0)) : false;
        return false;
    }

    bool instruction(const AsmStmt& st) {
        m = lower(st.mn);
        std::vector<std::string_view> parts;
        if (!split(st.ops, parts) || parts.size() > 6) return false;
        n = (int)parts.size();
        for (int i = 0; i < n; i++) if (!operand(parts[(size_t)i], o[i])) return false;
        return integer() || jump() || memory() || floating() || vectors() || system();
    }
};

// The code holds op0's low bit, op1, CRn, CRm and op2; in the instruction they begin at bit 5.
inline bool Assembler::system_register(std::string_view name, uint32_t& code) {
    const std::string t = lower(name);
    for (const SystemName& r : SYSTEM_REGISTERS) if (t == r.name) { code = (0x8000u | r.code) << 5; return true; }
    unsigned a = 0, b = 0, c = 0, d = 0, e = 0;
    char tail = 0;
    if (sscanf(t.c_str(), "s%u_%u_c%u_c%u_%u%c", &a, &b, &c, &d, &e, &tail) == 5 && a <= 3 && b < 8 && c < 16 && d < 16 && e < 8) {
        code = ((a << 14) | (b << 11) | (c << 7) | (d << 3) | e) << 5;
        return true;
    }
    static const struct { const char* form; uint16_t base; uint8_t count; } ROWS[] = {
        {"dbgbvr%u_el1%c", 0x0004, 16}, {"dbgbcr%u_el1%c", 0x0005, 16}, {"dbgwvr%u_el1%c", 0x0006, 16}, {"dbgwcr%u_el1%c", 0x0007, 16}, {"pmevcntr%u_el0%c", 0x5F40, 31}, {"pmevtyper%u_el0%c", 0x5F60, 31}};
    for (const auto& r : ROWS) {
        const size_t stem = strcspn(r.form, "%");
        if (t.compare(0, stem, r.form, stem) != 0) continue;
        const size_t back = t.rfind("_el");
        if (back == std::string::npos || t.substr(back) != std::string(r.form + stem + 2, 4) || sscanf(t.c_str() + stem, "%u", &a) != 1 || a >= r.count) return false;
        code = (0x8000u | (r.base + (r.base < 8 ? a << 3 : a))) << 5;
        return true;
    }
    return false;
}
inline bool Assembler::system_operation(const std::string& kind, std::string_view name, uint32_t& code, bool& has_reg) {
    const std::string t = lower(name);
    auto look = [&](const SystemName* table, size_t count) {
        for (size_t i = 0; i < count; i++) if (t == table[i].name) { code = (uint32_t)(table[i].code & 0x3FFF) << 5; has_reg = (table[i].code & 0x8000) != 0; return true; }
        return false;
    };
    if (kind == "ic") return look(IC_OPERATIONS, sizeof(IC_OPERATIONS) / sizeof(SystemName));
    if (kind == "dc") return look(DC_OPERATIONS, sizeof(DC_OPERATIONS) / sizeof(SystemName));
    if (kind == "at") return look(AT_OPERATIONS, sizeof(AT_OPERATIONS) / sizeof(SystemName));
    return look(TLBI_OPERATIONS, sizeof(TLBI_OPERATIONS) / sizeof(SystemName));
}

// Comments are // and /* */, and # at the beginning of a line, which a preprocessor leaves. ; divides statements. `kept` holds
// the text of `name = value`, which becomes .set.
static inline bool parse_statements(std::string_view raw, std::string& text, std::deque<std::string>& kept, std::vector<AsmStmt>& stmts, uint32_t& line) {
    stmts.clear();
    kept.clear();
    text.clear();
    text.reserve(raw.size() + 16);
    line = 1;
    bool quoted = false, fresh = true;
    for (size_t i = 0; i < raw.size();) {
        const char c = raw[i];
        if (!quoted && c == '/' && i + 1 < raw.size() && raw[i + 1] == '/') { while (i < raw.size() && raw[i] != '\n') i++; continue; }
        if (!quoted && fresh && c == '#') { while (i < raw.size() && raw[i] != '\n') i++; continue; }
        if (!quoted && c == '/' && i + 1 < raw.size() && raw[i + 1] == '*') {
            const size_t e = raw.find("*/", i + 2);
            if (e == std::string_view::npos) return false;
            for (; i < e + 2; i++) if (raw[i] == '\n') { text.push_back('\n'); line++; }
            text.push_back(' ');
            continue;
        }
        if (!quoted && c == '\'') {   // a character is its number
            if (++i >= raw.size() || raw[i] == '\n') return false;
            unsigned char v = (unsigned char)raw[i++];
            if (v == '\\') {
                if (i >= raw.size()) return false;
                v = (unsigned char)raw[i++];
                v = v == 'n' ? 10 : v == 't' ? 9 : v == 'r' ? 13 : v == 'b' ? 8 : v == 'f' ? 12 : v == '0' ? 0 : v;
            }
            if (i < raw.size() && raw[i] == '\'') i++;
            text += std::to_string((unsigned)v);
            fresh = false;
            continue;
        }
        if (c == '"') quoted = !quoted;
        else if (quoted && c == '\\' && i + 1 < raw.size()) text.push_back(raw[i++]);
        if (raw[i] == '\n') { line++; fresh = true; } else if (raw[i] != ' ' && raw[i] != '\t' && raw[i] != '\r') fresh = false;
        text.push_back(raw[i++]);
    }
    const std::string_view s = text;
    line = 1;
    size_t at = 0;
    while (at < s.size()) {
        size_t e = at;
        for (quoted = false; e < s.size() && s[e] != '\n' && (quoted || s[e] != ';'); e++) { if (s[e] == '"') quoted = !quoted; else if (quoted && s[e] == '\\') e++; }
        if (e > s.size()) e = s.size();
        std::string_view part = trim_sv(s.substr(at, e - at));
        while (!part.empty() && part.back() == '\r') part = trim_sv(part.substr(0, part.size() - 1));
        const uint32_t here = line;
        if (e < s.size() && s[e] == '\n') line++;
        at = e + 1;
        while (!part.empty()) {   // labels
            size_t p = 0;
            while (p < part.size() && (detail::is_ident_char(part[p]))) p++;
            size_t colon = p;
            while (colon < part.size() && (part[colon] == ' ' || part[colon] == '\t')) colon++;
            if (p == 0 || colon >= part.size() || part[colon] != ':') break;
            const std::string_view name = part.substr(0, p);
            AsmStmt l;
            l.line = here;
            if (name[0] >= '0' && name[0] <= '9') {
                for (char c : name) { if (c < '0' || c > '9') { line = here; return false; } l.label_num = l.label_num * 10 + (uint32_t)(c - '0'); }
                l.is_num_label = true;
            } else { l.is_str_label = true; l.label_str = name; }
            stmts.push_back(l);
            part = trim_sv(part.substr(colon + 1));
        }
        if (part.empty()) continue;
        size_t p = 0;
        while (p < part.size() && part[p] != ' ' && part[p] != '\t' && part[p] != '=') p++;
        AsmStmt st;
        st.line = here;
        st.mn = part.substr(0, p);
        st.ops = trim_sv(part.substr(p));
        if (!st.ops.empty() && st.ops[0] == '=' && (st.ops.size() < 2 || st.ops[1] != '=')) {
            kept.push_back(std::string(st.mn) + ", " + std::string(trim_sv(st.ops.substr(1))));
            st.mn = ".set";
            st.ops = kept.back();
        }
        if (st.mn.empty()) { line = here; return false; }
        stmts.push_back(st);
    }
    return true;
}

} // namespace a64
} // namespace host_mini_asm
