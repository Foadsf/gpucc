// Strings and characters of all widths: L u U u8, characters outside ASCII, \u and \U, as values, initial values and in constants
#include <stddef.h>
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

typedef unsigned short c16;
typedef unsigned int c32;
#define COUNT(a) (int)(sizeof(a) / sizeof((a)[0]))
#define LIST(...) (const c32[]){__VA_ARGS__, 0}

// The units of a text up to the zero, as 32 bits each
static int same(const void* text, int unit, const c32* want) {
    for (int i = 0;; i++) {
        c32 u = unit == 1 ? ((const unsigned char*)text)[i] : unit == 2 ? ((const c16*)text)[i] : ((const c32*)text)[i];
        if (u != want[i]) return 0;
        if (!u) return 1;
    }
}
#define W(text, ...) CHECK(same(text, 4, LIST(__VA_ARGS__)))
#define S(text, ...) CHECK(same(text, 2, LIST(__VA_ARGS__)))
#define B(text, ...) CHECK(same(text, 1, LIST(__VA_ARGS__)))

static const wchar_t *g = L"glob\u20ac", *const gt[] = {L"one", L"three", 0, L"z"};
static wchar_t ga[] = L"g\u00e9\U0001f600x", two[][4] = {L"ab", L"c", {L"def"}};
static const c16 g16[] = u"a\u20ac\U0001f600", *p16 = u"p16", *behind = u"offset" + 3, t16[2][3] = {u"ab", {u'x', u'\u20ac'}};
static const c32 g32[] = U"a\u20ac\U0001f600";
static const char g8[] = u8"a\u20ac\U0001f600", gn[] = "\u00e9é€";
static struct { int a; const wchar_t* w; wchar_t in[6]; c16 s[4]; } gs = {1, L"mem", L"in", u"xy"};

static int which(int c) {
    switch (c) { case L'é': return 1; case L'€': return 2; case u'\u20ac' + 1: return 3; case '\377': return 4; }
    return 0;
}
#if ('\377' < 0 || '\377' == 255) && L'\xe9' == 0xe9 && u'€' == 0x20ac && 'ab' == 24930
static int in_directive = 1;
#else
static int in_directive = 0;
#endif

int main(void) {
    W(g, 'g', 'l', 'o', 'b', 0x20ac); W(gt[0], 'o', 'n', 'e'); W(gt[1], 't', 'h', 'r', 'e', 'e'); CHECK(!gt[2]); W(gt[3], 'z');
    W(ga, 'g', 0xe9, 0x1f600, 'x'); W(two[1], 'c'); W(two[2], 'd', 'e', 'f');
    S(g16, 'a', 0x20ac, 0xd83d, 0xde00); S(p16, 'p', '1', '6'); S(behind, 's', 'e', 't'); CHECK(t16[0][1] == 'b' && t16[1][0] == 'x' && t16[1][1] == 0x20ac);
    W(g32, 'a', 0x20ac, 0x1f600); B(g8, 'a', 0xe2, 0x82, 0xac, 0xf0, 0x9f, 0x98, 0x80); B(gn, 0xc3, 0xa9, 0xc3, 0xa9, 0xe2, 0x82, 0xac);
    W(gs.w, 'm', 'e', 'm'); W(gs.in, 'i', 'n'); S(gs.s, 'x', 'y');
    CHECK(sizeof L"abc" == 16 && COUNT(u"a\U0001f600") == 4 && COUNT(U"a\U0001f600") == 3 && COUNT(u8"a€") == 5 && sizeof "€" == 4);
    CHECK(COUNT(ga) == 5 && COUNT(g16) == 5 && COUNT(g32) == 4 && COUNT(gn) == 8);
    W(L"direct\x1234\777é€😀", 'd', 'i', 'r', 'e', 'c', 't', 0x1234, 0777, 0xe9, 0x20ac, 0x1f600);
    W(L"" "nar" L"w", 'n', 'a', 'r', 'w'); W("nar" L"w", 'n', 'a', 'r', 'w'); W(1 ? L"cond" : L"other", 'c', 'o', 'n', 'd');
    S(u"é€😀\xabcd", 0xe9, 0x20ac, 0xd83d, 0xde00, 0xabcd); W(U"é€😀\xabcdef01", 0xe9, 0x20ac, 0x1f600, 0xabcdef01);
    B("é€\u20ac\x80\0z", 0xc3, 0xa9, 0xe2, 0x82, 0xac, 0xe2, 0x82, 0xac, 0x80);
    wchar_t l[] = L"local€", cut[3] = L"abc";
    c16 l16[] = u"lo€";
    c32 l32[8] = U"l😀";
    static wchar_t ls[] = L"sta€";
    static const wchar_t* lp = L"stat";
    W(l, 'l', 'o', 'c', 'a', 'l', 0x20ac); S(l16, 'l', 'o', 0x20ac); W(l32, 'l', 0x1f600); CHECK(cut[0] == 'a' && cut[2] == 'c' && COUNT(l) == 7 && l32[7] == 0);
    W(ls, 's', 't', 'a', 0x20ac); W(lp, 's', 't', 'a', 't'); W((wchar_t[]){L"lit"}, 'l', 'i', 't'); W(__extension__ L"ext", 'e', 'x', 't');
    CHECK(L"xyz"[1] == 'y' && u"x€"[1] == 0x20ac && *L"q" == 'q' && L'é' == 0xe9 && L'\x1234' == 0x1234 && u'€' == 0x20ac && U'😀' == 0x1f600);
    CHECK(sizeof L'a' == 4 && sizeof u'a' == 2 && sizeof U'a' == 4 && sizeof 'a' == 4 && U'a' - U'b' > 0 && (L'a' - L'b' < 0) == ((wchar_t)-1 < 0));
    CHECK(_Generic(L"a", wchar_t*: 1, const wchar_t*: 2, default: 0) && _Generic(u"a", c16*: 1, const c16*: 2, default: 0) && _Generic(U"a", c32*: 1, const c32*: 2, default: 0));
    CHECK(_Generic(L'a', wchar_t: 1, default: 0) && _Generic(u'a', c16: 1, default: 0) && _Generic(U'a', c32: 1, default: 0));
    char c = -1;
    static int s = '\377';
    static const char high = '\200';
#if '\377' < 0
    enum { MINUS = -1 };
#else
    enum { MINUS = 255 };
#endif
#if L'\0' - 1 < 0
    CHECK((wchar_t)-1 < 0 && L'\xffffffff' < 0);
#else
    CHECK((wchar_t)-1 > 0 && L'\xffffffff' > 0);
#endif
    CHECK('\377' == MINUS && '\xff' == c && ('\200' < 0) == (c < 0) && (high < 0) == (c < 0) && s == c && c == MINUS && 'ab' == 24930 && 'é' == 0xc3a9 && in_directive);
    CHECK(which(0xe9) == 1 && which(0x20ac) == 2 && which(0x20ad) == 3 && which('\377') == 4);
    int u = 5, U = 6, L = 7, u8 = 8;
    CHECK(u + U + L + u8 == 26);
    if (failures) { printf("%d failures\n", failures); return 1; }
    puts("ok: strings and characters of all widths");
    return 0;
}
