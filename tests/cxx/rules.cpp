// Smaller rules of the language that gpucc's own source needs. The program prints "rules: passed".
#include <cstdio>
#include <cstddef>
#include <cstring>

static int bad;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); bad++; } } while (0)

// a specification like this one makes the constant external, though it is const and has no braces
extern "C" const int shared_table[];
extern "C" const int shared_count;
static int last() { return shared_table[shared_count - 1]; }
extern "C" { extern const int shared_table[3] = {4, 5, 6}; extern const int shared_count = 3; }

// of two pointers, the one with less const is nearer; then the nearer class; void* comes last
static int v(void*) { return 1; }
static int v(const void*) { return 2; }
struct A { int a; };
struct B : A { int b; };
struct C : B { int c; };
static int k(A*) { return 1; }
static int k(B*) { return 2; }
static int w(void*) { return 1; }
static int w(const A*) { return 2; }

// a variable of type nullptr_t becomes any pointer
static bool none(const char* p, A* a) { return !p && !a; }
template <class F, class... T> static bool pass(F f, T... t) { return f(t...); }

// a name in decltype is not used, so the lambda does not have to capture it
template <class F> static void run(void (*f)(void*), F* arg) { f(arg); }
template <class F> static void call(F body) { run([](void* p) { (*static_cast<decltype(body)*>(p))(); }, &body); }

int main() {
    CHECK(last() == 6);
    char text[] = "a#b";
    const char* fixed = text;
    CHECK(v(text) == 1 && v(fixed) == 2);
    CHECK((const char*)memchr(text, '#', 3) == text + 1 && (const char*)memchr(fixed, '#', 3) == text + 1);
    C c{};
    CHECK(k(&c) == 2 && w(&c) == 2 && w(text) == 1);
    CHECK(pass([](auto... a) { return none(a...); }, nullptr, nullptr));
    std::nullptr_t zero = nullptr;
    const char* p = text;
    p = zero;
    CHECK(!p && none(zero, zero));
    int n = 0;
    call([&] { n += 3; });
    CHECK(n == 3);
    if (!bad) puts("rules: passed");
    return bad != 0;
}
