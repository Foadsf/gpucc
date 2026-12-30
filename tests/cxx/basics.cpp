// References, default arguments, overloads, namespaces, enums, casts, scopes
#include <stdio.h>
#include <stdint.h>
#include <string.h>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

namespace a {
int value = 3;
namespace b { int twice(int x) { return 2 * x; } }
using namespace b;
inline namespace v1 { int version() { return 1; } }
enum class Color : uint8_t { red, green = 5, blue };
enum Plain { P0, P1 = 7, P2 };
}
namespace short_name = a::b;

static void swap_them(int& x, int& y) { int t = x; x = y; y = t; }
static int over(int) { return 1; }
static int over(unsigned) { return 2; }
static int over(long) { return 3; }
static int over(double) { return 4; }
static int over(const char*) { return 5; }
static int over(char*) { return 6; }
static int over(bool) { return 7; }
static int defaults(int a, int b = 2, int c = a::value * 10) { return a * 100 + b * 10 + c; }
static int& pick(int* v, int i) { return v[i]; }
static const int& larger(const int& x, const int& y) { return x < y ? y : x; }
static int count_down(int n) { return n ? count_down(n - 1) + 1 : 0; }
extern "C" int c_function(int x) { return x + 1; }
extern "C" { static int c_static = 4; }
static int by_ref_array(const int (&v)[3]) { return v[0] + v[1] * v[2]; }

int counter() { static int n = 10; return ++n; }

int main() {
    int x = 1, y = 2;
    swap_them(x, y);
    CHECK(x == 2 && y == 1);
    CHECK(over(1u) == 2 && over(1L) == 3 && over(1.0) == 4 && over(1.0f) == 4 && over("x") == 5 && over(true) == 7);
    char text[4] = "abc";
    CHECK(over(text) == 6 && over('c') == 1 && over((short)3) == 1);
    CHECK(defaults(1) == 150 && defaults(1, 1) == 140 && defaults(1, 1, 1) == 111);
    int v[4] = {1, 2, 3};
    pick(v, 3) = 9;
    pick(v, 0) += 4;
    ++pick(v, 1);
    CHECK(v[3] == 9 && v[0] == 5 && v[1] == 3);
    (x = 5) += 2;
    CHECK(x == 7);
    int& r = (y > 0 ? x : y);
    r = 11;
    CHECK(x == 11 && &r == &x);
    CHECK(larger(3, x) == 11 && larger(30, x) == 30);
    const int& life = 5 + x;
    CHECK(life == 16);
    CHECK(count_down(5) == 5 && c_function(1) == 2 && ::c_static == 4);
    int w[3] = {1, 2, 3};
    CHECK(by_ref_array(w) == 7);
    CHECK(a::value == 3 && a::b::twice(4) == 8 && a::twice(4) == 8 && short_name::twice(1) == 2 && a::version() == 1);
    a::Color c = a::Color::blue;
    CHECK(c == a::Color::blue && (int)c == 6 && sizeof(c) == 1 && static_cast<uint8_t>(a::Color::green) == 5);
    CHECK(a::P2 == 8 && a::P1 + 1 == 8);
    switch (c) { case a::Color::red: CHECK(false); break; case a::Color::blue: y = 77; break; default: CHECK(false); }
    CHECK(y == 77);
    auto z = 3.5f;
    CHECK(sizeof(z) == 4 && z * 2 == 7);
    auto* pz = &z;
    *pz = 1;
    CHECK(z == 1);
    decltype(x) dx = 4;
    CHECK(sizeof dx == 4);
    CHECK(sizeof('a') == 1 && sizeof(true) == 1);
    if (int k = x - 10; k == 1) CHECK(k == 1); else CHECK(false);
    if (const char* s = strchr(text, 'b')) CHECK(*s == 'b'); else CHECK(false);
    int sum = 0;
    for (int q : v) sum += q;
    for (auto& q : v) q = 1;
    for (const auto& q : v) sum += q;
    CHECK(sum == 5 + 3 + 3 + 9 + 4);
    for (int i = 0, j = 10; i < j; i++, j--) sum = i * j;
    CHECK(sum == 4 * 6);
    CHECK(counter() == 11 && counter() == 12);
    void* vp = &x;
    CHECK(*static_cast<int*>(vp) == 11 && reinterpret_cast<uintptr_t>(vp) == (uintptr_t)&x);
    const int* cp = &x;
    *const_cast<int*>(cp) = 12;
    CHECK(x == 12);
    CHECK(1'000'000 == 1000000 && 0b1011 == 11 && 'ab' != 0);
    CHECK(strlen(R"(a"b\n)") == 5 && strcmp(R"x(1)2)x" "3", "1)23") == 0);
    int* nothing = nullptr;
    CHECK(!nothing && nothing == nullptr);
    CHECK((not false) and true);
    long big = 1L << 40;
    CHECK(big >> 40 == 1 && (int8_t)300 == 44 && int(3.9) == 3 && unsigned(-1) == 4294967295u);
    { int x = 1; { int x = 2; CHECK(x == 2); } CHECK(x == 1); }
again:
    if (++x < 20) goto again;
    CHECK(x == 20);
    static_assert(sizeof(long) == 8, "64 bits");
    printf(failures ? "%d failed\n" : "basics ok\n", failures);
    return failures != 0;
}
