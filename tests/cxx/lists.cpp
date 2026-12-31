// std::initializer_list: which constructor a list takes, and how long its hidden array lives
#include <initializer_list>
#include <cstdio>
#include <cstring>

static int bad, alive;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); bad++; } } while (0)

struct Counted {
    int v;
    Counted(int x) : v(x) { alive++; }
    Counted(const Counted& o) : v(o.v) { alive++; }
    ~Counted() { alive--; }
};
struct Text {
    char s[24];
    Text(const char* p) { strcpy(s, p); alive++; }
    Text(const Text& o) { memcpy(s, o.s, sizeof s); alive++; }
    ~Text() { alive--; }
};
int sum(std::initializer_list<int> l) { int s = 0; for (int x : l) s += x; return s; }
int sum(std::initializer_list<Counted> l, int from) { int s = from; for (const Counted& c : l) s += c.v; return s * 100 + alive; }
template <class T> T most(std::initializer_list<T> l) { const T* b = l.begin(); for (const T* p = b; p != l.end(); ++p) if (*b < *p) b = p; return *b; }

struct Box {
    int how, n;
    Box() : how(1), n(0) {}
    Box(int a) : how(2), n(a) {}
    Box(int a, int b) : how(3), n(a + b) {}
    Box(std::initializer_list<int> l) : how(4), n((int)l.size()) {}
};
struct Words {
    int how, n;
    Words(std::initializer_list<Text> l) : how(1), n(0) { for (const Text& t : l) n = n * 10 + (int)strlen(t.s); }
    Words(const char* a, const char* b) : how(2), n((int)(b - a)) {}
};
template <class A, class B> struct Two { A a; B b; Two(const A& x, const B& y) : a(x), b(y) {} };
struct Table {
    int n;
    Table(std::initializer_list<Two<const Text, Words>> l) : n(0) { for (auto& t : l) n = n * 1000 + (int)strlen(t.a.s) * 100 + t.b.n; }
};
template <class T> struct Row { T first; int n; Row(std::initializer_list<T> l) : first(*l.begin()), n((int)l.size()) {} Row(int k, T v) : first(v), n(-k) {} };

static const Table fixed = {{"ab", {"x", "yz"}}, {"c", {"vwx"}}};
static std::initializer_list<int> global = {5, 6, 7};
static std::initializer_list<Text> texts = {"one", "three"};
static Counted pair[2] = {1, 2};
int twice(int x) { static const Table t = {{"q", {"rs", "t"}}}; static Counted c[3] = {1, 2, 3}; return t.n + c[x].v; }
struct Fails { Fails(int x) { if (x == 3) throw x; alive++; } Fails(const Fails&) { alive++; } ~Fails() { alive--; } };
int fails(std::initializer_list<Fails> l) { return (int)l.size(); }

int main() {
    const int start = alive;
    CHECK(sum({1, 2, 3}) == 6);
    CHECK(sum({}) == 0);
    CHECK(sum({1, 2, 3}, 4) == 1000 + start + 3);
    CHECK(alive == start);
    CHECK(most({3, 9, 4}) == 9);
    CHECK(most({1.5, 0.5}) == 1.5);
    Box a, b{}, c{7}, d(7), e{7, 8}, f(7, 8), g = {1, 2, 3}, h({4});
    CHECK(a.how == 1 && b.how == 1 && c.how == 4 && c.n == 1 && d.how == 2 && e.how == 4 && e.n == 2 && f.how == 3 && g.n == 3 && h.how == 4);
    Words w{"ab", "c"}, v = {"abc"};
    CHECK(w.how == 1 && w.n == 21 && v.n == 3);
    CHECK(fixed.n == (200 + 12) * 1000 + 100 + 3);
    CHECK(alive == start);
    int s = 0;
    for (int x : {1, 2, 4}) s = s * 10 + x;
    for (const Counted& x : {Counted(1), Counted(2)}) s = s * 10 + x.v + (alive - start);
    CHECK(s == 12434);
    CHECK(alive == start);
    auto l = {1, 2, 3};
    CHECK(l.size() == 3 && l.begin()[2] == 3 && sizeof l == 16);
    {
        std::initializer_list<Text> t = {"a", "bc"};
        CHECK(alive == start + 2 && !strcmp(t.begin()[1].s, "bc"));
        const std::initializer_list<Text>& r = {"a", "bc", "d"};
        CHECK(alive == start + 5 && r.size() == 3);
    }
    CHECK(alive == start);
    CHECK(global.size() == 3 && global.begin()[1] == 6 && texts.size() == 2 && !strcmp(texts.begin()[1].s, "three"));
    CHECK(pair[1].v == 2);
    Row r{1.5, 2.5};
    Row q(3, 4.5f);
    CHECK(sizeof r.first == 8 && r.n == 2 && q.n == -3 && sizeof q.first == 4);
    CHECK(twice(0) == 121 + 1 && twice(2) == 121 + 3);
    CHECK(alive == start + 3);
    try { fails({1, 2, 3}); CHECK(false); } catch (int x) { CHECK(x == 3); }
    CHECK(alive == start + 3);
    CHECK(fails({1, 2}) == 2);
    CHECK(alive == start + 3);
    printf("lists: %s\n", bad ? "failed" : "passed");
    return bad;
}
