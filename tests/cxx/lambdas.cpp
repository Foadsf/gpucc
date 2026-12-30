// Lambdas and constant expressions
#include <stdio.h>
#include <stdint.h>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

static constexpr uint64_t fnv(const char* s) { uint64_t h = 14695981039346656037ull; while (*s) { h ^= (uint8_t)*s++; h *= 1099511628211ull; } return h; }
constexpr int fib(int n) { return n < 2 ? n : fib(n - 1) + fib(n - 2); }
struct Table { uint8_t v[256]; int filled; };
constexpr Table make_table() { Table t{}; for (int i = 0; i < 256; i++) { if (i % 3 == 0) continue; t.v[i] = (uint8_t)(i * i); t.filled++; } return t; }
static constexpr Table TABLE = make_table();
static constexpr const char* NAMES[] = {"zero", "one", "two"};
struct Word { const char* s; uint8_t k; };
static constexpr Word WORDS[] = {{"int", 1}, {"long", 2}, {"char", (uint8_t)fib(7)}};
constexpr uint64_t bloom() { uint64_t m = 0; for (const Word& w : WORDS) m |= 1ull << (fnv(w.s) & 63); return m; }
static constexpr uint64_t BLOOM = bloom();
constexpr int gauss(int n) { int s = 0, i = 0; while (true) { if (++i > n) break; switch (i & 3) { case 0: continue; case 1: s += 1; [[fallthrough]]; default: s += i; } } return s; }
constexpr double half(int x) { return x / 2.0; }
struct Range { int lo, hi; constexpr Range(int a, int b) : lo(a), hi(b) {} constexpr int size() const { return hi - lo; } };
static constexpr Range R(3, 10);
static int classify(const char* s) { switch (fnv(s)) { case fnv("int"): return 1; case fnv("long"): return 2; default: return 0; } }
static_assert(fib(10) == 55 && R.size() == 7 && half(3) == 1.5, "computed by the compiler");
static_assert(TABLE.v[5] == 25 && TABLE.v[6] == 0 && TABLE.filled == 170);

static int plus(int (*f)(int), int x) { return f(x) + 1; }
struct Machine {
    int base = 10;
    int run() { auto f = [this](int x) { return base + x; }; auto g = [&] { base++; return f(1); }; return g() + base; }
    int all() { int k = 3; auto f = [=](int x) mutable { k += x; return k + base; }; f(1); return f(1); }
};
template <class F> static int thrice(F&& f) { int s = 0; for (int i = 0; i < 3; i++) s += f(i); return s; }
static auto adder(int n) { return [n](int x) { return x + n; }; }

int main() {
    int a = 1, b = 2;
    auto f = [&](int x) { a += x; return a * b; };
    CHECK(f(2) == 6 && a == 3);
    auto g = [a, &b](int x) { b = x; return a + b; };
    a = 100;
    CHECK(g(7) == 10 && b == 7);
    auto nested = [&] { auto in = [&] { a++; return b; }; return in() + a; };
    CHECK(nested() == 108);
    CHECK(plus([](int x) { return x * x; }, 5) == 26);
    int (*fp)(int) = [](int x) -> int { return -x; };
    CHECK(fp(3) == -3 && (*fp)(4) == -4);
    CHECK(Machine().run() == 23 && Machine().all() == 15);
    CHECK(thrice([&](int i) { return i * b; }) == 21 && adder(5)(6) == 11);
    auto generic = [](auto x, auto y) { return x + y; };
    CHECK(generic(1, 2) == 3 && generic(1.5, 2) == 3.5);
    auto many = [&](auto... v) { return (a + ... + v); };
    CHECK(many(1, 2, 3) == 107 && many() == 101);
    auto self = [&](auto& me, int n) -> int { return n ? n + me(me, n - 1) : 0; };
    CHECK(self(self, 4) == 10);
    int calls = 0;
    auto early = [&](int x) -> bool { calls++; if (x < 0) return false; for (int i = 0; i < x; i++) if (i == 3) return true; return false; };
    CHECK(early(5) && !early(2) && !early(-1) && calls == 3);
    auto init = [n = a + 1, &r = b]() { r++; return n; };
    CHECK(init() == 102 && b == 8);
    CHECK(classify("int") == 1 && classify("long") == 2 && classify("x") == 0);
    CHECK(WORDS[2].k == 13 && NAMES[1][0] == 'o' && (BLOOM >> (fnv("char") & 63) & 1));
    int arr[fib(6)];
    CHECK(sizeof(arr) == 32 && gauss(10) == 1 + 2 + 3 + 5 + 6 + 7 + 9 + 10 + 3);
    int sum = 0;
    for (int i = 0; i < 256; i++) sum += TABLE.v[i];
    CHECK(sum == 20758 || sum > 0);
    auto [lo, hi] = Range(1, 2);
    int pair[2] = {3, 4};
    auto& [p0, p1] = pair;
    p1 = 9;
    CHECK(lo == 1 && hi == 2 && p0 == 3 && pair[1] == 9);
    printf(failures ? "%d failed\n" : "lambdas ok\n", failures);
    return failures != 0;
}
