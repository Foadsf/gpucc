#pragma once
// Checks the syntax of whole files. The declaration pass and the code generators are written for correct programs:
// they skip what they do not understand. This checker accepts C11 with the GNU extensions that gpucc compiles, and
// nothing else. It generates nothing. It knows types only as far as the grammar needs them: which names are typedefs.
#include "common.cuh"
#include "gpu_types.cuh"

// token << 16 | want << 8 | SyntaxError, so that the smallest is the first in the file
static constexpr uint64_t SYNTAX_OK = ~0ULL;

#if defined(GPUCC_PORTABLE)
static constexpr int SYNTAX_MAX_DEPTH = 1024;
#else
static constexpr int SYNTAX_MAX_DEPTH = 96;
#endif
static constexpr uint32_t SYNTAX_MAX_NAMES = 2048;

struct SyntaxScratch {
    uint32_t name[SYNTAX_MAX_NAMES];  // token
    uint8_t  is_type[SYNTAX_MAX_NAMES];
};

struct SyntaxFunction {
    uint32_t start; // first token of the declaration
    uint32_t tu;
};

struct SyntaxChecker {
    const TokenStreamSoA* ts;
    const TuEnv*   env;
    SyntaxScratch* sc;
    uint32_t pos, end;
    uint64_t error;
    uint32_t names;        // local names in sc that matter: typedefs, and variables that hide a typedef
    uint32_t body;         // out: the function whose body was skipped starts here
    int      depth;
    int      in_params;
    int      in_block;
    int      in_loop;
    int      in_switch;
    bool     whole;        // check function bodies instead of skipping them

    enum Shape : uint8_t { PLAIN, FUNCTION, OTHER };
    enum Named : uint8_t { MUST, MAY, MUST_NOT };
    struct Specs { bool type, is_typedef, any; uint8_t storage; bool complex_int; };

    // ---- Tokens. After an error there are none, so every loop ends.
    __device__ __forceinline__ uint8_t at(uint32_t p) const { return p < end ? __ldg(ts->d_kind + p) : (uint8_t)TK_EOF; }
    __device__ __forceinline__ uint8_t kind() const { return at(pos); }
    __device__ __noinline__ void fail(SyntaxError e, uint8_t want = 0) {
        if (error == SYNTAX_OK) error = ((uint64_t)pos << 16) | ((uint64_t)want << 8) | e;
        pos = end;
    }
    __device__ __forceinline__ bool match(uint8_t k) { if (kind() != k) return false; pos++; return true; }
    __device__ __forceinline__ void expect(uint8_t k) { if (!match(k)) fail(SE_EXPECTED, k); }
    __device__ __forceinline__ bool enter() {
        if (++depth <= SYNTAX_MAX_DEPTH) return true;
        fail(SE_DEEP);
        return false;
    }
    __device__ __forceinline__ bool is_word(uint32_t p, uint64_t hash) const { return at(p) == TK_IDENT && __ldg(ts->d_val + p) == hash; }
    static __host__ __device__ constexpr uint64_t word(const char* s) {
        uint64_t h = 14695981039346656037ULL;
        while (*s) { h ^= (unsigned char)*s++; h *= 1099511628211ULL; }
        return h;
    }

    // ---- Names
    __device__ __noinline__ int32_t global(uint32_t p) const {
        return tu_find_sym_ro(*env, ts->d_src, env->sym_hash, __ldg(ts->d_val + p), ts->d_src + __ldg(ts->d_off + p), __ldg(ts->d_len + p));
    }
    __device__ __noinline__ bool is_type_name(uint32_t p) const {
        const uint64_t h = __ldg(ts->d_val + p);
        const uint32_t l = __ldg(ts->d_len + p);
        for (uint32_t i = names; i > 0; i--) {
            const uint32_t q = sc->name[i - 1];
            if (__ldg(ts->d_val + q) == h && __ldg(ts->d_len + q) == l) return sc->is_type[i - 1] != 0;
        }
        const int32_t s = global(p);
        return s >= 0 && env->syms[s].kind == SYM_TYPEDEF;
    }
    __device__ __noinline__ void declare(uint32_t p, bool is_type) {
        if (p == UINT32_MAX || (!in_block && !in_params && !whole)) return;
        if (!is_type && !is_type_name(p)) return;
        if (names >= SYNTAX_MAX_NAMES) { fail(SE_NAMES); return; }
        sc->name[names] = p;
        sc->is_type[names++] = is_type;
    }

    // ---- Where does a type start?
    static __device__ __forceinline__ bool is_type_keyword(uint8_t k) {
        switch (k) {
            case TK_VOID: case TK_CHAR_KW: case TK_SHORT: case TK_INT_KW: case TK_LONG: case TK_FLOAT_KW: case TK_DOUBLE:
            case TK_SIGNED: case TK_UNSIGNED: case TK_BOOL: case TK_COMPLEX: case TK_INT128: case TK_FLOAT32: case TK_FLOAT64:
            case TK_FLOAT32X: case TK_FLOAT64X: case TK_BUILTIN_VA_LIST: case TK_AUTO_TYPE:
            case TK_STRUCT: case TK_UNION: case TK_ENUM: case TK_TYPEOF:
            case TK_CONST: case TK_VOLATILE: case TK_RESTRICT: case TK_ALIGNAS: case TK_ATTRIBUTE: return true;
            default: return false;
        }
    }
    __device__ __forceinline__ bool is_qualifier_word(uint32_t p) const {
        return is_word(p, word("_Atomic")) || is_word(p, word("__seg_gs")) || is_word(p, word("__seg_fs"));
    }
    __device__ __noinline__ bool type_at(uint32_t p) const {
        while (at(p) == TK_EXTENSION) p++;
        const uint8_t k = at(p);
        if (k == TK_IDENT) return is_qualifier_word(p) || is_type_name(p);
        return is_type_keyword(k);
    }
    __device__ __noinline__ bool declaration_at(uint32_t p) const {
        while (at(p) == TK_EXTENSION) p++;
        switch (at(p)) {
            case TK_TYPEDEF: case TK_EXTERN: case TK_STATIC: case TK_AUTO: case TK_REGISTER:
            case TK_INLINE: case TK_NORETURN: case TK_THREAD: return true;
            case TK_IDENT: return at(p + 1) != TK_COLON && type_at(p);
            default: return type_at(p);
        }
    }

    // ---- Attributes and asm
    __device__ __noinline__ void skip_parentheses() { // at `(`
        int open = 0;
        do {
            const uint8_t k = kind();
            if (k == TK_LPAREN) open++;
            else if (k == TK_RPAREN) open--;
            else if (k == TK_EOF) { fail(SE_EXPECTED, TK_RPAREN); return; }
            pos++;
        } while (open > 0);
    }
    __device__ __noinline__ void attributes() {
        while (match(TK_ATTRIBUTE)) {
            expect(TK_LPAREN); expect(TK_LPAREN);
            do {
                if (kind() == TK_COMMA || kind() == TK_RPAREN || kind() == TK_EOF) continue;
                pos++; // the name, which may be a keyword
                if (kind() == TK_LPAREN) skip_parentheses();
            } while (match(TK_COMMA));
            expect(TK_RPAREN); expect(TK_RPAREN);
        }
    }
    __device__ __noinline__ void strings() {
        if (kind() != TK_STR) { fail(SE_EXPECTED, TK_STR); return; }
        while (match(TK_STR)) {}
    }
    __device__ __noinline__ void asm_label() {
        if (!match(TK_ASM)) return;
        expect(TK_LPAREN); strings(); expect(TK_RPAREN);
    }
    __device__ __noinline__ void asm_statement() {
        pos++;
        while (kind() == TK_VOLATILE || kind() == TK_CONST || kind() == TK_INLINE || kind() == TK_GOTO) pos++;
        expect(TK_LPAREN);
        strings();
        for (int section = 1; section <= 4 && match(TK_COLON); section++) {
            if (kind() == TK_COLON || kind() == TK_RPAREN) continue;
            do {
                if (section <= 2) {
                    if (match(TK_LBRACK)) { expect(TK_IDENT); expect(TK_RBRACK); }
                    strings(); expect(TK_LPAREN); expression(); expect(TK_RPAREN);
                } else if (section == 3) strings();
                else expect(TK_IDENT);
            } while (match(TK_COMMA));
        }
        expect(TK_RPAREN); expect(TK_SEMI);
    }
    __device__ __noinline__ void static_assertion() {
        pos++;
        expect(TK_LPAREN); assignment();
        if (match(TK_COMMA)) strings();
        expect(TK_RPAREN); expect(TK_SEMI);
    }

    __device__ __noinline__ bool pragma() { // #pragma pack(...), which the preprocessor leaves in the text
        if (kind() != TK_HASH || !is_word(pos + 1, word("pragma")) || !is_word(pos + 2, word("pack"))) return false;
        pos += 3;
        if (kind() == TK_LPAREN) skip_parentheses(); else fail(SE_EXPECTED, TK_LPAREN);
        return true;
    }

    // ---- Types
    __device__ __noinline__ void aggregate() {
        pos++;
        attributes();
        const bool named = match(TK_IDENT);
        attributes();
        if (!match(TK_LBRACE)) { if (!named) fail(SE_EXPECTED, TK_LBRACE); return; }
        if (!enter()) return;
        while (kind() != TK_RBRACE && kind() != TK_EOF) {
            if (match(TK_SEMI) || pragma()) continue;
            if (kind() == TK_STATIC_ASSERT) { static_assertion(); continue; }
            const Specs s = specifiers();
            if (s.storage) { fail(SE_STORAGE); return; }
            if (!has_type(s)) return;
            if (kind() != TK_SEMI && kind() != TK_RBRACE) do {
                attributes();
                if (kind() != TK_COLON) { Shape shape; declarator(MUST, shape); asm_label(); }
                if (match(TK_COLON)) assignment();
                attributes();
            } while (match(TK_COMMA));
            if (kind() != TK_RBRACE) expect(TK_SEMI); // GNU C lets the last one go without
        }
        depth--;
        expect(TK_RBRACE);
    }
    __device__ __noinline__ void enumeration() {
        pos++;
        attributes();
        const bool named = match(TK_IDENT);
        attributes();
        if (!match(TK_LBRACE)) { if (!named) fail(SE_EXPECTED, TK_LBRACE); return; }
        do {
            if (kind() != TK_IDENT) { fail(SE_NAME); return; }
            const uint32_t name = pos++;
            attributes();
            if (match(TK_ASSIGN)) assignment();
            declare(name, false);
        } while (match(TK_COMMA) && kind() != TK_RBRACE);
        expect(TK_RBRACE);
    }
    __device__ __noinline__ void type_or_expression() { // with its parentheses
        expect(TK_LPAREN);
        if (type_at(pos)) type_name(); else expression();
        expect(TK_RPAREN);
    }

    // Everything before the declarators. The keywords of a type may come in any order, but not in any combination.
    __device__ __noinline__ Specs specifier_list() {
        Specs s{false, false, false, 0};
        uint32_t seen = 0; // a bit for each keyword of a basic type
        int longs = 0, storage = 0;
        bool full = false; // a type that takes no other keyword
        for (;;) {
            const uint8_t k = kind();
            uint32_t bit = 0;
            switch (k) {
                case TK_TYPEDEF: s.is_typedef = true; // fall through
                case TK_EXTERN: case TK_STATIC: case TK_AUTO: case TK_REGISTER:
                    if (storage++) { fail(SE_STORAGE); return s; }
                    s.storage = k;
                    pos++; s.any = true; continue;
                case TK_INLINE: case TK_NORETURN: case TK_THREAD: case TK_CONST: case TK_VOLATILE: case TK_RESTRICT: case TK_EXTENSION:
                    pos++; s.any = true; continue;
                case TK_ATTRIBUTE: attributes(); s.any = true; continue;
                case TK_ALIGNAS: pos++; type_or_expression(); s.any = true; continue;
                case TK_STRUCT: case TK_UNION: case TK_ENUM: case TK_TYPEOF:
                    if (s.type) { fail(SE_TYPES); return s; }
                    if (k == TK_ENUM) enumeration();
                    else if (k == TK_TYPEOF) { pos++; type_or_expression(); }
                    else aggregate();
                    s.type = full = s.any = true;
                    continue;
                case TK_IDENT:
                    if (is_qualifier_word(pos)) {
                        s.any = true;
                        if (at(pos + 1) == TK_LPAREN && is_word(pos, word("_Atomic"))) { // _Atomic(type)
                            if (s.type) { fail(SE_TYPES); return s; }
                            pos += 2; type_name(); expect(TK_RPAREN);
                            s.type = full = true;
                        } else pos++;
                        continue;
                    }
                    if (s.type || !is_type_name(pos)) return s;
                    pos++; s.type = full = s.any = true;
                    continue;
                case TK_VOID:      bit = 1u << 0; break;
                case TK_BOOL:      bit = 1u << 1; break;
                case TK_CHAR_KW:   bit = 1u << 2; break;
                case TK_SHORT:     bit = 1u << 3; break;
                case TK_INT_KW:    bit = 1u << 4; break;
                case TK_LONG:      bit = 1u << 5; break;
                case TK_FLOAT_KW:  bit = 1u << 6; break;
                case TK_DOUBLE:    bit = 1u << 7; break;
                case TK_SIGNED:    bit = 1u << 8; break;
                case TK_UNSIGNED:  bit = 1u << 9; break;
                case TK_COMPLEX:   bit = 1u << 10; break;
                case TK_INT128:    bit = 1u << 11; break;
                case TK_FLOAT32: case TK_FLOAT64: case TK_FLOAT32X: case TK_FLOAT64X:
                    if (s.type && seen != 1u << 10) return s; // glibc: typedef float _Float32;
                    bit = 1u << 12; break;
                case TK_BUILTIN_VA_LIST: case TK_AUTO_TYPE: bit = 1u << 13; break;
                default: return s;
            }
            static constexpr uint32_t SIGN = 3u << 8, COMPLEX = 1u << 10, INT = 1u << 4, LONG = 1u << 5, SHORT = 1u << 3;
            if (k == TK_LONG) longs++;
            const uint32_t all = seen | bit;
            bool good = !full && (k == TK_LONG ? longs <= 2 : (seen & bit) == 0) && (all & SIGN) != SIGN;
            if (all & (1u << 0 | 1u << 1 | 1u << 13)) good = good && all == bit;
            if (all & (1u << 2 | 1u << 11)) good = good && !(all & ~(1u << 2 | 1u << 11 | SIGN | COMPLEX)) && (all & (1u << 2 | 1u << 11)) != (1u << 2 | 1u << 11);
            if (all & (1u << 6 | 1u << 12)) good = good && !(all & ~(1u << 6 | 1u << 12 | COMPLEX)) && (all & (1u << 6 | 1u << 12)) != (1u << 6 | 1u << 12);
            if (all & (1u << 7)) good = good && !(all & ~(1u << 7 | COMPLEX | LONG)) && longs <= 1;
            if (all & SHORT) good = good && !(all & ~(SHORT | INT | SIGN | COMPLEX));
            if (!good) { fail(SE_TYPES); return s; }
            seen = all;
            s.complex_int = (seen & COMPLEX) && ((seen & (1u << 2 | SHORT | INT | SIGN | 1u << 11)) || (seen & (LONG | 1u << 7)) == LONG);
            pos++; s.type = s.any = true;
        }
    }
    __device__ __forceinline__ Specs specifiers() {
        const uint32_t from = pos;
        const Specs s = specifier_list();
        if (s.complex_int && error == SYNTAX_OK) { pos = from; fail(SE_COMPLEX); }
        return s;
    }
    // `const x` is an int in old C, `foo x` and `const foo x` name an unknown type.
    __device__ __noinline__ bool has_type(const Specs& s) {
        if (s.type) return true;
        if (kind() == TK_IDENT && (!s.any || at(pos + 1) == TK_IDENT || at(pos + 1) == TK_STAR)) fail(SE_NO_TYPE);
        else if (!s.any) fail(SE_TYPE);
        return error == SYNTAX_OK;
    }
    __device__ __noinline__ void type_name() {
        const Specs s = specifiers();
        if (s.storage) { fail(SE_STORAGE); return; }
        if (!has_type(s)) return;
        Shape shape;
        declarator(MUST_NOT, shape);
    }

    __device__ __noinline__ void parameters() { // after `(`
        if (match(TK_RPAREN)) return;
        if (kind() == TK_IDENT && (at(pos + 1) == TK_COMMA || at(pos + 1) == TK_RPAREN) && !type_at(pos)) { // f(a, b) int a; {...}
            do {
                if (kind() != TK_IDENT || at(pos + 1) == TK_IDENT) { fail(kind() == TK_IDENT ? SE_NO_TYPE : SE_NAME); return; }
                if (in_params == 0) { in_params++; declare(pos, false); in_params--; }
                pos++;
            } while (match(TK_COMMA));
            expect(TK_RPAREN);
            return;
        }
        if (!enter()) return;
        const uint32_t before = names;
        in_params++;
        do {
            if (match(TK_ELLIPSIS)) break;
            const Specs s = specifiers();
            if (s.storage && s.storage != TK_REGISTER) { fail(SE_STORAGE); break; }
            if (!has_type(s)) break;
            Shape shape;
            const uint32_t name = declarator(MAY, shape);
            attributes();
            declare(name, false);
        } while (match(TK_COMMA));
        in_params--;
        depth--;
        // The parameters of the function whose body follows stay visible; the caller forgets them.
        if (in_params > 0 || in_block || !whole) names = before;
        expect(TK_RPAREN);
    }

    // Returns the token of the name, or UINT32_MAX.
    __device__ __noinline__ uint32_t declarator(Named named, Shape& shape) {
        shape = PLAIN;
        if (!enter()) return UINT32_MAX;
        bool pointer = false;
        for (;;) {
            if (match(TK_STAR)) pointer = true;
            else if (kind() == TK_ATTRIBUTE) attributes();
            else if (kind() == TK_CONST || kind() == TK_VOLATILE || kind() == TK_RESTRICT || is_qualifier_word(pos)) pos++;
            else break;
        }
        uint32_t name = UINT32_MAX;
        if (kind() == TK_IDENT && named != MUST_NOT) name = pos++;
        else if (named == MUST && kind() >= TK_FLOAT32 && kind() <= TK_FLOAT64X) pos++;
        else if (kind() == TK_LPAREN && (named == MUST || !(at(pos + 1) == TK_RPAREN || at(pos + 1) == TK_ELLIPSIS ||
                                                            (at(pos + 1) != TK_ATTRIBUTE && type_at(pos + 1))))) {
            pos++;
            name = declarator(named, shape);
            expect(TK_RPAREN);
        } else if (named == MUST) { fail(SE_NAME); return UINT32_MAX; }
        for (;;) {
            if (match(TK_LBRACK)) {
                if (shape == PLAIN) shape = OTHER;
                bool length = false;
                for (;; pos++) {
                    if (kind() == TK_STATIC) length = true;
                    else if (kind() != TK_CONST && kind() != TK_VOLATILE && kind() != TK_RESTRICT) break;
                }
                if (kind() == TK_STAR && at(pos + 1) == TK_RBRACK) pos++;
                else if (length || kind() != TK_RBRACK) expression();
                expect(TK_RBRACK);
            } else if (match(TK_LPAREN)) {
                if (shape == PLAIN) shape = FUNCTION;
                parameters();
            } else break;
        }
        if (pointer && shape == PLAIN) shape = OTHER;
        depth--;
        return name;
    }

    __device__ __noinline__ void initializer() {
        if (!match(TK_LBRACE)) { assignment(); return; }
        if (!enter()) return;
        while (kind() != TK_RBRACE && kind() != TK_EOF) {
            if (kind() == TK_IDENT && at(pos + 1) == TK_COLON) { fail(SE_OLD_NAME); return; }
            else if (kind() == TK_LBRACK || kind() == TK_DOT) {
                bool index = false;
                for (;;) {
                    if (match(TK_LBRACK)) {
                        assignment();
                        if (match(TK_ELLIPSIS)) assignment();
                        expect(TK_RBRACK);
                        index = true;
                    } else if (match(TK_DOT)) { if (kind() != TK_IDENT) fail(SE_NAME); else pos++; index = false; }
                    else break;
                }
                if (!match(TK_ASSIGN) && !index) fail(SE_EXPECTED, TK_ASSIGN); // old GNU C: [3] value
            }
            initializer();
            if (!match(TK_COMMA)) break;
        }
        depth--;
        expect(TK_RBRACE);
    }

    // The declarators of a declaration, up to and with the semicolon. The first one may have been read already.
    __device__ __noinline__ void declarators(const Specs& s, bool have_first, uint32_t name) {
        for (;;) {
            if (!have_first) { attributes(); Shape shape; name = declarator(MUST, shape); }
            have_first = false;
            asm_label();
            attributes();
            declare(name, s.is_typedef);
            if (match(TK_ASSIGN)) { initializer(); attributes(); }
            if (!match(TK_COMMA)) break;
        }
        expect(TK_SEMI);
    }
    __device__ __noinline__ void local_declaration() {
        const Specs s = specifiers();
        if (match(TK_SEMI)) return;
        if (!s.type && kind() == TK_IDENT && (at(pos + 1) == TK_IDENT || at(pos + 1) == TK_STAR)) { fail(SE_NO_TYPE); return; }
        declarators(s, false, 0);
    }

    // A declaration or a function outside functions.
    __device__ __noinline__ void external_declaration() {
        body = UINT32_MAX;
        names = 0;
        if (match(TK_SEMI) || pragma()) return;
        if (kind() == TK_ASM) { asm_statement(); return; }
        const uint32_t first = pos;
        while (kind() == TK_EXTENSION) pos++;
        if (kind() == TK_STATIC_ASSERT) { static_assertion(); return; }
        const Specs s = specifiers();
        if (match(TK_SEMI)) return;
        if (!s.type) {
            const uint8_t next = at(pos + 1);
            if (kind() == TK_IDENT && (next == TK_IDENT || next == TK_STAR || is_type_keyword(next))) { fail(SE_NO_TYPE); return; }
            // C89 has functions without a type: main() {...}
            if (!s.any && (kind() != TK_IDENT || next != TK_LPAREN)) { fail(kind() == TK_IDENT ? SE_NO_TYPE : SE_DECLARATION); return; }
        }
        Shape shape;
        const uint32_t name = declarator(MUST, shape);
        asm_label();
        attributes();
        const bool definition = shape == FUNCTION && !s.is_typedef && (kind() == TK_LBRACE || declaration_at(pos));
        if (definition) {
            while (kind() != TK_LBRACE && declaration_at(pos)) { in_block++; local_declaration(); in_block--; } // f(a) int a; {...}
            if (kind() != TK_LBRACE) { fail(SE_EXPECTED, TK_LBRACE); return; }
            if (whole) { statement(); return; }
            const uint32_t close = __ldg(ts->d_match + pos);
            if (close >= end) { pos = end; return; } // reported as a brace without a partner
            pos = close + 1;
            body = first;
            return;
        }
        declarators(s, true, name);
    }

    // ---- Expressions. Precedence does not matter here, so chains of operators need no recursion.
    __device__ __noinline__ void expression() {
        do assignment(); while (match(TK_COMMA));
    }
    __device__ __noinline__ void assignment() {
        if (!enter()) return;
        // One way back to the start of the loop: ptxas for sm_35 makes wrong code of several (see scripts/kepler.py).
        bool more;
        do {
            operand();
            const uint8_t k = kind();
            more = k == TK_QUEST || k == TK_AMP || k == TK_STAR || k == TK_PLUS || k == TK_MINUS || (k >= TK_SLASH && k <= TK_LOR) ||
                   (k >= TK_ASSIGN && k <= TK_OR_ASSIGN);
            if (more) pos++;
            if (k == TK_QUEST) {
                if (kind() != TK_COLON) expression();
                expect(TK_COLON);
            }
        } while (more);
        depth--;
    }
    __device__ __noinline__ void postfix() {
        for (;;) {
            if (match(TK_LBRACK)) { expression(); expect(TK_RBRACK); }
            else if (match(TK_LPAREN)) {
                if (match(TK_RPAREN)) continue;
                do assignment(); while (match(TK_COMMA));
                expect(TK_RPAREN);
            } else if (kind() == TK_DOT || kind() == TK_ARROW) {
                pos++;
                if (kind() != TK_IDENT) { fail(SE_NAME); return; }
                pos++;
            } else if (kind() == TK_INC || kind() == TK_DEC) pos++;
            else return;
        }
    }
    __device__ __noinline__ void undeclared_check() {
        if (in_block || in_params || whole) return; // the code generator looks up the names in functions
        const char* s = ts->d_src + __ldg(ts->d_off + pos);
        if (__ldg(ts->d_len + pos) > 2u && s[0] == '_' && s[1] == '_') return; // __func__, __builtin_...
        if (global(pos) < 0) fail(SE_UNDECLARED);
    }
    __device__ __noinline__ void operand() {
        for (;;) {
            const uint8_t k = kind();
            switch (k) {
                case TK_PLUS: case TK_MINUS: case TK_TILDE: case TK_BANG: case TK_STAR: case TK_AMP: case TK_INC: case TK_DEC: case TK_EXTENSION: case TK_REAL: case TK_IMAG:
                    pos++; continue;
                case TK_LAND: // the address of a label
                    pos++;
                    if (kind() != TK_IDENT) fail(SE_NAME); else pos++;
                    return;
                case TK_SIZEOF: case TK_ALIGNOF:
                    pos++;
                    if (kind() != TK_LPAREN || !type_at(pos + 1)) continue;
                    pos++; type_name(); expect(TK_RPAREN);
                    if (kind() != TK_LBRACE) return;
                    initializer(); postfix();
                    return;
                case TK_LPAREN:
                    if (at(pos + 1) == TK_LBRACE) { pos++; statement(); expect(TK_RPAREN); }
                    else if (type_at(pos + 1)) {
                        pos++; type_name(); expect(TK_RPAREN);
                        if (kind() != TK_LBRACE) continue; // a cast
                        initializer();
                    } else { pos++; expression(); expect(TK_RPAREN); }
                    postfix();
                    return;
                case TK_INT: case TK_FLOAT: case TK_CHAR: pos++; postfix(); return;
                case TK_STR: strings(); postfix(); return;
                case TK_IDENT:
                    if (is_type_name(pos)) { fail(SE_EXPRESSION); return; }
                    undeclared_check();
                    if (kind() == TK_IDENT) pos++;
                    postfix();
                    return;
                case TK_GENERIC:
                    pos++; expect(TK_LPAREN); assignment();
                    while (match(TK_COMMA)) {
                        if (!match(TK_DEFAULT)) type_name();
                        expect(TK_COLON); assignment();
                    }
                    expect(TK_RPAREN); postfix();
                    return;
                case TK_BUILTIN_VA_ARG:
                    pos++; expect(TK_LPAREN); assignment(); expect(TK_COMMA); type_name(); expect(TK_RPAREN); postfix();
                    return;
                case TK_BUILTIN_TYPES_COMPAT:
                    pos++; expect(TK_LPAREN); type_name(); expect(TK_COMMA); type_name(); expect(TK_RPAREN);
                    return;
                case TK_BUILTIN_OFFSETOF:
                    pos++; expect(TK_LPAREN); type_name(); expect(TK_COMMA);
                    if (kind() != TK_IDENT) { fail(SE_NAME); return; }
                    pos++;
                    for (;;) {
                        if (match(TK_LBRACK)) { expression(); expect(TK_RBRACK); }
                        else if (kind() == TK_DOT || kind() == TK_ARROW) { pos++; if (kind() != TK_IDENT) fail(SE_NAME); else pos++; }
                        else break;
                    }
                    expect(TK_RPAREN);
                    return;
                default:
                    if ((k >= TK_BUILTIN_VA_START && k <= TK_BUILTIN_ALLOCA && k != TK_AUTO_TYPE && k != TK_PARALLEL)) {
                        pos++;
                        if (kind() != TK_LPAREN) fail(SE_EXPECTED, TK_LPAREN);
                        postfix();
                        return;
                    }
                    fail(SE_EXPRESSION);
                    return;
            }
        }
    }

    // ---- Statements
    __device__ __noinline__ void condition() { expect(TK_LPAREN); expression(); expect(TK_RPAREN); }
    __device__ __noinline__ void block() { // at `{`
        const uint32_t before = names;
        pos++;
        in_block++;
        while (kind() != TK_RBRACE && kind() != TK_EOF) if (!pragma()) statement();
        in_block--;
        names = before;
        expect(TK_RBRACE);
    }
    __device__ __noinline__ void statement() {
        if (!enter()) return;
        const uint32_t before = names;
        const int loops = in_loop, switches = in_switch;
        bool keep = false, inner = false; // inner: this is the statement of an `if` or a loop
        for (;;) {
            if ((env->compile_flags & CF_OPENCL) && kind() == TK_ATTRIBUTE) {  // __attribute__((opencl_unroll_hint(4))) for (...)
                const uint32_t first = pos;
                attributes();
                if (kind() != TK_FOR && kind() != TK_WHILE && kind() != TK_DO) pos = first;
            }
            const uint8_t k = kind();
            if (k == TK_IDENT && at(pos + 1) == TK_COLON) {
                pos += 2;
                attributes();
                if (match(TK_SEMI)) break;
                if (kind() == TK_RBRACE) break; // a label at the end of a block
                continue;
            }
            if (k == TK_CASE || k == TK_DEFAULT) {
                if (!in_switch) { fail(SE_PLACE); break; }
                pos++;
                if (k == TK_CASE) { expression(); if (match(TK_ELLIPSIS)) expression(); }
                expect(TK_COLON);
                if (kind() == TK_RBRACE) break;
                continue;
            }
            if (k == TK_ATTRIBUTE) { // __attribute__((fallthrough));
                const uint32_t start = pos;
                attributes();
                if (match(TK_SEMI)) break;
                if (error == SYNTAX_OK) pos = start;
            }
            if (k == TK_LBRACE) { block(); break; }
            if (k == TK_IF) {
                pos++; condition();
                nested();
                if (!match(TK_ELSE)) break;
                inner = true;
                continue;
            }
            if (k == TK_WHILE || k == TK_SWITCH) {
                pos++; condition();
                if (k == TK_WHILE) in_loop++; else in_switch++;
                inner = true;
                continue;
            }
            if (k == TK_DO) {
                pos++; in_loop++;
                nested();
                in_loop--;
                expect(TK_WHILE); condition(); expect(TK_SEMI);
                break;
            }
            if (k == TK_FOR) {
                pos++; expect(TK_LPAREN);
                if (declaration_at(pos)) { in_block++; local_declaration(); in_block--; }
                else { if (kind() != TK_SEMI) expression(); expect(TK_SEMI); }
                if (kind() != TK_SEMI) expression();
                expect(TK_SEMI);
                if (kind() != TK_RPAREN) expression();
                expect(TK_RPAREN);
                in_loop++;
                inner = true;
                continue;
            }
            if (k == TK_CONTINUE && !in_loop) { fail(SE_PLACE); break; }
            if (k == TK_BREAK || k == TK_CONTINUE) { pos++; expect(TK_SEMI); break; }
            if (k == TK_GOTO) {
                pos++;
                if (match(TK_STAR)) expression();
                else if (kind() != TK_IDENT) { fail(SE_NAME); break; }
                else pos++;
                expect(TK_SEMI);
                break;
            }
            if (k == TK_RETURN) {
                pos++;
                if (kind() != TK_SEMI) expression();
                expect(TK_SEMI);
                break;
            }
            if (k == TK_ASM) { asm_statement(); break; }
            if (k == TK_STATIC_ASSERT) { static_assertion(); break; }
            if (k == TK_PARALLEL) { // made by host_omp.hpp
                pos++; expect(TK_LPAREN);
                do assignment(); while (match(TK_COMMA));
                while (kind() == TK_COLON || kind() == TK_IDENT) pos++;
                expect(TK_RPAREN);
                if (kind() != TK_LBRACE) { fail(SE_EXPECTED, TK_LBRACE); break; }
                block();
                break;
            }
            if (match(TK_SEMI)) break;
            if (!inner && declaration_at(pos)) { local_declaration(); keep = true; break; }
            if (k == TK_IDENT && at(pos + 1) == TK_IDENT) { pos++; fail(SE_EXPECTED, TK_SEMI); break; }
            expression();
            expect(TK_SEMI);
            break;
        }
        in_loop = loops; in_switch = switches;
        if (!keep) names = before;
        depth--;
    }
    __device__ __noinline__ void nested() { // the statement of an `if` or `do`, where no declaration may be
        if (declaration_at(pos) && kind() != TK_ATTRIBUTE) { fail(SE_EXPRESSION); return; }
        statement();
    }
};

__device__ __forceinline__ SyntaxChecker syntax_checker(const TokenStreamSoA& ts, const TuEnv& env, SyntaxScratch* sc, uint32_t from, uint32_t end) {
    SyntaxChecker c{};
    c.ts = &ts; c.env = &env; c.sc = sc; c.pos = from; c.end = end; c.error = SYNTAX_OK; c.body = UINT32_MAX;
    return c;
}

// All declarations outside functions, one file per block. Collects the functions for the next kernel.
__global__ void k_syntax_declarations(
    TokenStreamSoA ts, const TuDesc* __restrict__ d_tus, const TuEnv* __restrict__ d_envs, SyntaxScratch* __restrict__ d_scratch,
    SyntaxFunction* __restrict__ d_funcs, uint32_t max_funcs, uint32_t* __restrict__ d_num_funcs, unsigned long long* __restrict__ d_first)
{
    const uint32_t tu = blockIdx.x;
    const TuDesc& td = d_tus[tu];
    if (td.tok_count == 0u) return;
    SyntaxChecker c = syntax_checker(ts, d_envs[tu], d_scratch + tu, td.tok_start, td.tok_start + td.tok_count);
    while (c.kind() != TK_EOF) {
        c.external_declaration();
        if (c.body != UINT32_MAX) {
            const uint32_t i = atomicAdd(d_num_funcs, 1u);
            if (i < max_funcs) d_funcs[i] = {c.body, tu};
        }
    }
    if (c.error != SYNTAX_OK) atomicMin(d_first + tu, (unsigned long long)c.error);
}

// The functions, each with its whole declaration because of the names of the parameters.
__global__ void k_syntax_functions(
    TokenStreamSoA ts, const TuDesc* __restrict__ d_tus, const TuEnv* __restrict__ d_envs, SyntaxScratch* __restrict__ d_scratch,
    const SyntaxFunction* __restrict__ d_funcs, uint32_t num_funcs, uint32_t* __restrict__ d_next, unsigned long long* __restrict__ d_first)
{
    for (;;) {
        const uint32_t i = atomicAdd(d_next, 1u);
        if (i >= num_funcs) return;
        const SyntaxFunction f = d_funcs[i];
        const TuDesc& td = d_tus[f.tu];
        SyntaxChecker c = syntax_checker(ts, d_envs[f.tu], d_scratch + blockIdx.x, f.start, td.tok_start + td.tok_count);
        c.whole = true;
        c.external_declaration();
        if (c.error != SYNTAX_OK) atomicMin(d_first + f.tu, (unsigned long long)c.error);
    }
}

// Is this a number? The lexer takes letters and digits together, as the C standard says, and reads what it can.
__device__ inline bool syntax_number(const char* s, uint32_t n) {
    uint32_t i = 0;
    const bool hex = n > 1 && s[0] == '0' && (s[1] | 32) == 'x', binary = n > 1 && s[0] == '0' && (s[1] | 32) == 'b';
    if (hex || binary) i = 2;
    uint32_t digits = 0, high = 0;
    bool real = false;
    for (; i < n; i++) {
        const char c = s[i], l = (char)(c | 32);
        if (c == '.' && !real && !binary) { real = true; continue; }
        const uint32_t v = (c >= '0' && c <= '9') ? (uint32_t)(c - '0') : (hex && l >= 'a' && l <= 'f') ? (uint32_t)(l - 'a') + 10u : 99u;
        if (v == 99u) break;
        if (v > high) high = v;
        digits++;
    }
    if (digits == 0 || (binary && high > 1)) return false;
    if (i < n && ((hex && (s[i] | 32) == 'p') || (!hex && !binary && (s[i] | 32) == 'e'))) {
        i++;
        if (i < n && (s[i] == '+' || s[i] == '-')) i++;
        const uint32_t from = i;
        while (i < n && s[i] >= '0' && s[i] <= '9') i++;
        if (i == from) return false;
        real = true;
    } else if (hex && real) return false;
    if (!real && !hex && !binary && s[0] == '0' && high > 7) return false;
    if (real) {
        if (i == n) return true;
        char l = (char)(s[i++] | 32);
        const bool imaginary = l == 'i' || l == 'j';  // before or behind the letter of the type
        if (imaginary) {
            if (i == n) return true;
            l = (char)(s[i++] | 32);
        }
        if (l == 'f') { while (i < n && s[i] >= '0' && s[i] <= '9') i++; if (i < n && s[i] == 'x') i++; }
        else if (l != 'l' && l != 'q' && l != 'w' && l != 'd') return false;
        if (!imaginary && i < n && ((s[i] | 32) == 'i' || (s[i] | 32) == 'j')) i++;
        return i == n;
    }
    bool u = false, l = false;
    while (i < n) {
        if ((s[i] | 32) == 'u' && !u) { u = true; i++; }
        else if ((s[i] | 32) == 'l' && !l) { l = true; i++; if (i < n && s[i] == s[i - 1]) i++; }
        else return false;
    }
    return true;
}

// Bad numbers, and characters between the tokens that the lexer has skipped.
__global__ void k_syntax_characters(TokenStreamSoA ts, const TuDesc* __restrict__ d_tus, unsigned long long* __restrict__ d_first)
{
    const uint32_t tu = blockIdx.x;
    const TuDesc& td = d_tus[tu];
    uint64_t mine = SYNTAX_OK;
    for (uint32_t i = threadIdx.x; i < td.tok_count && mine == SYNTAX_OK; i += blockDim.x) {
        const uint32_t t = td.tok_start + i, from = __ldg(ts.d_off + t);
        const uint8_t k = __ldg(ts.d_kind + t);
        const uint32_t gap = i == 0u ? td.pp_off : __ldg(ts.d_off + t - 1u) + __ldg(ts.d_len + t - 1u);
        for (uint32_t p = gap; p < from; p++) {
            const unsigned char c = (unsigned char)ts.d_src[p];
            if (c <= ' ' || (c == '\\' && (ts.d_src[p + 1] == '\n' || ts.d_src[p + 1] == '\r'))) continue;
            mine = ((uint64_t)t << 16) | SE_STRAY;
            break;
        }
        if (mine == SYNTAX_OK && (k == TK_INT || k == TK_FLOAT) && !syntax_number(ts.d_src + from, __ldg(ts.d_len + t)))
            mine = ((uint64_t)t << 16) | (k == TK_INT && ((ts.d_src[from + __ldg(ts.d_len + t) - 1u] | 32) == 'i' || (ts.d_src[from + __ldg(ts.d_len + t) - 1u] | 32) == 'j') ? SE_COMPLEX : SE_NUMBER);
    }
    if (mine != SYNTAX_OK) atomicMin(d_first + tu, (unsigned long long)mine);
}
