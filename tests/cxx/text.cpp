// Strings and characters of all widths: their types choose the functions, their values are code units.
#include <cstdio>
#include <initializer_list>
static int bad;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); bad++; } } while (0)
template <class T, int N> static bool units(const T (&s)[N], std::initializer_list<unsigned> want) {
    if (want.size() != N) return false;
    for (int i = 0; i < N; i++) if ((unsigned)s[i] != want.begin()[i]) { printf("unit %d is %x\n", i, (unsigned)s[i]); return false; }
    return true;
}
static int kind(wchar_t) { return 1; }
static int kind(char16_t) { return 2; }
static int kind(char32_t) { return 3; }
static int kind(char) { return 4; }
static int kind(int) { return 5; }
struct Name { static const char16_t text[]; };
const char16_t Name::text[] = u"w\U0001F600";
int main() {
    CHECK(units(L"é€😀\x1234", {0xe9, 0x20ac, 0x1f600, 0x1234, 0}));
    CHECK(units(u"é€😀", {0xe9, 0x20ac, 0xd83d, 0xde00, 0}));
    CHECK(units(U"é€😀", {0xe9, 0x20ac, 0x1f600, 0}));
    CHECK(units(L"a" "b", {'a', 'b', 0}) && units("a" u"b", {'a', 'b', 0}));
    CHECK(units(LR"(\é)" L"\n", {'\\', 0xe9, '\n', 0}) && units(uR"x(€)😀)x", {0x20ac, ')', 0xd83d, 0xde00, 0}) && units("€" u"b", {0x20ac, 'b', 0}));
    CHECK(sizeof u"😀" == 6 && sizeof R"(\n)" == 3 && sizeof "é" == 3 && sizeof "\u00e9" == 3 && sizeof u8R"(€)" == 4);
    static_assert(u"😀"[1] == 0xde00 && L"é\n"[1] == 10 && "\xff"[0] == -1, "constants");
    CHECK(kind(L'a') == 1 && kind(u'a') == 2 && kind(U'a') == 3 && kind('a') == 4 && kind('\377' + 0) == 5);
    CHECK('\377' == -1 && u'€' == 0x20ac && U'😀' == 0x1f600 && L'\'' == 39);
    static const wchar_t* const table[] = {L"one", L"€"};
    CHECK(table[1][0] == 0x20ac && table[1][1] == 0 && table[0][2] == 'e');
    wchar_t own[] = L"xy€";
    CHECK(sizeof own == 4 * sizeof(wchar_t) && own[2] == 0x20ac);
    CHECK(Name::text[1] == 0xd83d && Name::text[2] == 0xde00);
    auto lambda = [](const char16_t* s) { int n = 0; while (s[n]) n++; return n; };
    CHECK(lambda(u"four" u"teen") == 8);
    printf("text: %s\n", bad ? "failed" : "passed");
    return bad != 0;
}
