// The library in include/: the same program has to pass with the library of another compiler.
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <deque>
#include <filesystem>
#include <fstream>
#include <functional>
#include <iterator>
#include <map>
#include <memory>
#include <queue>
#include <set>
#include <sstream>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

static int bad, alive;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); bad++; } } while (0)
struct Counted {
    int v; std::string s;
    Counted(int x = 0) : v(x), s(std::to_string(x)) { alive++; }
    Counted(const Counted& o) : v(o.v), s(o.s) { alive++; }
    Counted(Counted&& o) noexcept : v(o.v), s(std::move(o.s)) { alive++; o.v = -1; }
    Counted& operator=(const Counted&) = default;
    Counted& operator=(Counted&& o) noexcept { v = o.v; s = std::move(o.s); o.v = -1; return *this; }
    ~Counted() { alive--; }
    bool operator<(const Counted& o) const { return v < o.v; }
    bool operator==(const Counted& o) const { return v == o.v; }
};
static unsigned seed = 1;
static int rnd(int n) { seed = seed * 1103515245u + 12345u; return (int)((seed >> 16) % (unsigned)n); }

static void strings() {
    std::string a = "short", b("a text that does not fit into the object itself"), c(b), e;
    CHECK(e.empty() && e.size() == 0 && *e.c_str() == 0 && a.size() == 5 && b == c);
    c = std::move(b); b = "x";
    CHECK(c.size() == 47 && b == "x" && b != a && a < b);
    std::swap(a, c);
    CHECK(c == "short" && a.back() == 'f' && a.rfind("it") == 41 && a.find("it") == 22 && a.find("nothing") == std::string::npos);
    a = "a.b.c"; a += a; a += '/'; a = "[" + a + ']' + "!";
    CHECK(a == "[a.b.ca.b.c/]!" && a.substr(1, 3) == "a.b" && a.find_first_of("/!") == 11 && a.find_last_of('.') == 9 && a.find_last_not_of("!]/") == 10 && a.find_first_not_of("[a.") == 3);
    a.erase(0, 1); a.insert(0, "<<"); a.replace(2, 3, "Q"); a.insert(a.begin() + 1, '-'); a.erase(a.begin()); a.pop_back();
    CHECK(a == "-<Q.ca.b.c/]");
    a.append(a, 1, 2).append(3, 'z').assign(a, 2, std::string::npos);
    CHECK(a == "Q.ca.b.c/]<Qzzz");
    a.resize(2); a.resize(4, '+'); a.insert(2, a);
    CHECK(a == "Q.Q.++++" && a.compare("Q.Q") > 0 && a.compare(0, 3, "Q.Q") == 0 && std::string(3, 'x') == "xxx" && std::string(a.begin(), a.begin() + 2) == "Q.");
    std::string_view v = a, w("abc\0def", 7);
    CHECK(v == a && a == v && v.substr(2, 2) == "Q." && w.size() == 7 && w.find('d') == 4 && std::string(w).size() == 7 && v != "Q" && "Q" != v);
    v.remove_prefix(1); v.remove_suffix(3);
    CHECK(v == ".Q.+" && v.front() == '.' && v.back() == '+' && std::string_view("b") > "a" && v.rfind('.') == 2 && v.compare(1, 2, "Q.") == 0 && v.compare(3, 9, "*") > 0 && v.compare(0, 2, ".Qx", 2) == 0);
    CHECK(std::to_string(-7) + std::to_string(7ull) + std::to_string(1.5) == "-771.500000" && std::stoi("42") == 42 && std::stod("2.5") == 2.5);
    bool thrown = false;
    try { (void)a.at(99); } catch (const std::out_of_range&) { thrown = true; }
    CHECK(thrown);
}
static void vectors() {
    std::vector<int> v = {5, 3, 9, 1}, w(3, 7), x(v.begin() + 1, v.end());
    v.insert(v.begin() + 1, 8); v.insert(v.end(), {2, 2}); v.insert(v.begin(), 2, 6); v.insert(v.begin() + 3, w.begin(), w.end());
    CHECK(v == std::vector<int>{6, 6, 5, 7, 7, 7, 8, 3, 9, 1, 2, 2} && x.size() == 3 && x[0] == 3);
    v.erase(std::remove(v.begin(), v.end(), 7), v.end()); v.erase(std::unique(v.begin(), v.end()), v.end()); v.erase(v.begin() + 1, v.begin() + 3);
    CHECK(v == std::vector<int>({6, 3, 9, 1, 2}));
    std::vector<Counted> c;
    for (int i = 0; i < 20; i++) c.push_back(i);
    c.insert(c.begin() + 5, c[3]); c.insert(c.begin(), Counted(77)); c.erase(c.begin() + 2); c.emplace(c.begin() + 1, 5); c.emplace_back(8);
    CHECK(c.size() == 23 && c[0].v == 77 && c[1].v == 5 && c[2].s == "0" && c[6].v == 3 && c.back().s == "8" && alive == 23);
    std::vector<Counted> d = c, e(std::move(c));
    c = {1, 2, 3};
    CHECK(d == e && c.size() == 3 && c[2].s == "3" && alive == 49);
    std::reverse(c.begin(), c.end());
    std::string s;
    for (auto i = c.rbegin(); i != c.rend(); ++i) s += i->s;
    CHECK(s == "123" && *std::max_element(d.begin(), d.end()) == Counted(77));
    std::vector<std::vector<std::string>> n = {{"a"}, {}, {"b", "c"}};
    n[1].push_back("d"); n.push_back(n[2]);
    CHECK(n.size() == 4 && n[3][1] == "c" && n[1][0] == "d" && n < std::vector<std::vector<std::string>>{{"b"}});
}
static void sorting() {
    std::vector<std::pair<int, int>> v;
    for (int i = 0; i < 5000; i++) v.emplace_back(rnd(300), i);
    auto s = v, p = v;
    std::sort(v.begin(), v.end());
    std::stable_sort(s.begin(), s.end(), [](const auto& a, const auto& b) { return a.first < b.first; });
    std::partial_sort(p.begin(), p.begin() + 24, p.end());
    CHECK(v == s && std::equal(p.begin(), p.begin() + 24, v.begin()));
    auto at = std::lower_bound(v.begin(), v.end(), 100, [](const std::pair<int, int>& a, int k) { return a.first < k; });
    auto to = std::upper_bound(v.begin(), v.end(), 100, [](int k, const std::pair<int, int>& a) { return k < a.first; });
    CHECK(to - at == std::count_if(v.begin(), v.end(), [](const auto& a) { return a.first == 100; }) && at->first == 100);
    std::vector<Counted> c;
    for (int i = 0; i < 300; i++) c.push_back(rnd(1000));
    const int n = alive;
    std::stable_sort(c.begin(), c.end());
    CHECK(alive == n && std::is_sorted(c.begin(), c.end()) && c[9].s == std::to_string(c[9].v));
    std::priority_queue<int> q;
    for (int i : {4, 9, 1, 7}) q.push(i);
    std::string o;
    while (!q.empty()) { o += std::to_string(q.top()); q.pop(); }
    CHECK(o == "9741");
}
template <class A, class B> bool alike(const A& a, const B& b) { if (a.size() != b.size()) return false; for (const auto& x : a) { auto i = b.find(x.first); if (i == b.end() || !(i->second == x.second)) return false; } return true; }
template <class C> static bool compares(const C& a, const C& same, const C& other) {
    return a == same && !(a != same) && !(a == other) && a != other && !(C() == a) && C() == C();
}
static void equality() {
    using std::string;
    CHECK(compares<std::map<int, string>>({{1, "a"}, {2, "b"}}, {{2, "b"}, {1, "a"}}, {{1, "a"}, {2, "c"}}));
    CHECK(compares<std::multimap<int, int>>({{1, 1}, {1, 2}}, {{1, 1}, {1, 2}}, {{1, 1}, {2, 2}}));
    CHECK(compares<std::set<string>>({"x", "y"}, {"y", "x"}, {"x", "z"}));
    CHECK(compares<std::multiset<int>>({1, 1, 2}, {2, 1, 1}, {1, 2, 2}));
    std::unordered_map<string, int> a, b, c;
    std::unordered_set<int> d, e, f;
    for (int i = 0; i < 500; i++) {
        a[std::to_string(i)] = i; b[std::to_string(499 - i)] = 499 - i; c[std::to_string(i)] = i == 77 ? 0 : i;
        d.insert(i); e.insert(499 - i); f.insert(i + 1);
    }
    CHECK(compares(a, b, c) && compares(d, e, f));
}

static void maps() {
    std::map<std::string, int> m = {{"b", 2}, {"a", 1}, {"c", 3}, {"a", 9}};
    std::string s;
    for (const auto& [k, v] : m) s += k + std::to_string(v);
    CHECK(s == "a1b2c3" && m.at("b") == 2 && m.count("z") == 0 && !m.insert({"a", 5}).second && m.emplace("d", 4).second && m["e"] == 0 && m.size() == 5);
    m.erase("b"); m.erase(m.begin());
    CHECK(m.begin()->first == "c" && m.lower_bound("cc")->first == "d" && std::prev(m.end())->first == "e" && m.rbegin()->first == "e");
    // random changes, compared with a plain array
    std::map<int, Counted> t; std::unordered_map<int, Counted> h;
    int have[200], n = 0;
    memset(have, -1, sizeof have);
    const int start = alive;
    for (int i = 0; i < 20000; i++) {
        const int k = rnd(200), v = rnd(1000);
        if (rnd(2)) { t[k] = v; h[k] = Counted(v); n += have[k] < 0; have[k] = v; }
        else { const size_t c = t.erase(k); CHECK(c == h.erase(k) && c == (have[k] >= 0)); n -= have[k] >= 0; have[k] = -1; }
    }
    int last = -1, seen = 0;
    for (auto& e : t) { CHECK(e.first > last && have[e.first] == e.second.v); last = e.first; seen++; }
    CHECK(seen == n && (int)t.size() == n && alike(t, h) && alike(h, t) && alive == start + 2 * n);
    auto t2 = t; auto h2 = h;
    for (auto i = t.begin(); i != t.end();) i = i->first % 2 ? t.erase(i) : std::next(i);
    for (auto i = h.begin(); i != h.end();) i = i->first % 2 ? h.erase(i) : ++i;
    CHECK(alike(t, h) && alike(h, t) && t2.size() == h2.size() && t2.size() > t.size());
    t2 = std::move(t); h2.clear(); h2[5] = 5;
    CHECK(t2.size() == h.size() && h2.size() == 1 && h2.find(5)->second.s == "5");
    std::unordered_multimap<unsigned, int> mm;
    for (int i = 0; i < 1000; i++) mm.insert({(unsigned)(i % 37), i});
    int sum = 0, c = 0;
    const auto r = mm.equal_range(5);
    for (auto i = r.first; i != r.second; ++i) { c++; sum += i->second; }
    CHECK(c == 27 && sum == 27 * 5 + 37 * (26 * 27 / 2) && mm.count(36) == 27 && mm.size() == 1000 && mm.erase(5) == 27);
    std::set<std::string> a = {"x", "y", "x"}, b;
    b.insert(a.begin(), a.end()); b.insert("w");
    CHECK(a.size() == 2 && b.size() == 3 && *b.begin() == "w" && a != b && b.erase("w") == 1 && a == b);
    std::multiset<int> ms = {3, 1, 3, 2};
    CHECK(ms.count(3) == 2 && ms.size() == 4 && *ms.rbegin() == 3);
    std::unordered_set<std::string> us;
    for (int i = 0; i < 500; i++) us.insert(std::to_string(i % 250));
    CHECK(us.size() == 250 && us.count("249") && !us.count("250"));
    std::map<std::pair<uint32_t, int64_t>, std::set<std::string>> deep = {{{1, -1}, {"p", "q"}}, {{0, 5}, {}}};
    CHECK(deep.begin()->second.empty() && deep.rbegin()->second.count("q"));
}
static void queues() {
    std::deque<Counted> d; std::vector<int> v;
    const int start = alive;
    for (int i = 0; i < 20000; i++) {
        const int k = rnd(5);
        if (k == 0) { d.push_front(i); v.insert(v.begin(), i); }
        else if (k == 1) { d.emplace_back(i); v.push_back(i); }
        else if (k == 2 && !v.empty()) { d.pop_front(); v.erase(v.begin()); }
        else if (k == 3 && !v.empty()) { d.pop_back(); v.pop_back(); }
    }
    bool same = d.size() == v.size();
    for (size_t i = 0; same && i < v.size(); i++) same = d[i].v == v[i];
    CHECK(same && alive == start + (int)v.size());
    Counted& first = d.emplace_back(4711);
    for (int i = 0; i < 3000; i++) d.push_back(i);
    CHECK(first.v == 4711 && std::count_if(d.begin(), d.end(), [](const Counted& c) { return c.v == 4711; }) == 1);
    std::queue<int32_t> q;
    long sum = 0;
    for (int i = 0; i < 5000; i++) { q.push(i); if (i % 3) { sum += q.front(); q.pop(); } }
    CHECK(q.size() == 1667 && q.front() == 3333 && sum == 3332l * 3333 / 2);
}
struct Base { virtual int f() { return 1; } virtual ~Base() { alive--; } Base() { alive++; } };
struct Derived : Base { int f() override { return 2; } };
static int plain(int x) { return x + 1; }
static void pointers() {
    const int start = alive;
    {
        std::unique_ptr<Base> u(new Derived), u2 = std::make_unique<Derived>();
        CHECK(u->f() == 2 && alive == start + 2);
        u = std::move(u2);
        CHECK(!u2 && u && alive == start + 1);
        std::unique_ptr<Counted[]> a;
        a.reset(new Counted[5]); a[2] = 9;
        CHECK(a[2].s == "9" && alive == start + 6);
        std::shared_ptr<Counted> s = std::make_shared<Counted>(3), t = s;
        std::weak_ptr<Counted> w = s;
        CHECK(s.use_count() == 2 && w.lock()->v == 3 && t == s);
        s.reset(); t = nullptr;
        CHECK(w.expired() && !w.lock() && alive == start + 6);
        int ends = 0;
        { std::shared_ptr<int> x((int*)&ends, [&](int*) { ends++; }), y = x; std::shared_ptr<Base> b = std::make_shared<Derived>(), b2(new Derived); CHECK(b->f() + b2->f() == 4); }
        CHECK(ends == 1);
    }
    CHECK(alive == start);
    int n = 0;
    std::function<int(int)> f, g = plain, h = [&n](int x) { return n += x; };
    CHECK(!f && g && g(1) == 2 && h(3) == 3 && h(4) == 7 && n == 7);
    f = h; h = nullptr; g = std::move(f);
    CHECK(!h && g(1) == 8);
    std::vector<std::function<std::string(const std::string&, int)>> fs;
    for (int k = 0; k < 3; k++) fs.push_back([k, c = Counted(k)](const std::string& s, int i) { return s + c.s + std::to_string(i * k); });
    CHECK(fs[2]("a", 5) == "a210" && fs[0]("b", 5) == "b00");
    std::function<void(size_t)> nothing = [](size_t) {};
    nothing(1);
    bool thrown = false;
    try { std::function<void()>()(); } catch (const std::bad_function_call&) { thrown = true; }
    CHECK(thrown);
}
static void files() {
    namespace fs = std::filesystem;
    const fs::path d = fs::temp_directory_path() / ("gpucc-library-test-" + std::to_string((long)rnd(30000)) + std::to_string((size_t)&d));
    std::error_code ec;
    CHECK(!fs::exists(d) && fs::create_directories(d / "a" / "b", ec) && !ec && !fs::create_directories(d / "a" / "b", ec) && !ec && fs::is_directory(d / "a", ec));
    { std::ofstream o(d / "a/t.txt", std::ios::binary); o << "one 2" << ' ' << 3 << '\n' << std::string("line\n") << 1.5 << "\nlast"; CHECK(o.good()); }
    CHECK(fs::file_size(d / "a/t.txt") == 21 && fs::is_regular_file(d / "a/t.txt"));
    {
        std::ifstream i((d / "a/t.txt").string());
        std::string l, all;
        while (std::getline(i, l)) all += l + "|";
        CHECK(all == "one 2 3|line|1.5|last|" && i.eof());
        std::ifstream j(d / "a/t.txt", std::ios::binary);
        const std::string whole((std::istreambuf_iterator<char>(j)), std::istreambuf_iterator<char>());
        CHECK(whole == "one 2 3\nline\n1.5\nlast");
        std::ifstream k(d / "a/t.txt");
        std::string w; int x = 0, y = 0;
        k >> w >> x >> y;
        CHECK(w == "one" && x == 2 && y == 3 && k);
        k.seekg(0, std::ios::end);
        CHECK(k.tellg() == std::streampos(21));
        std::ifstream none(d / "none");
        CHECK(!none && !none.is_open());
    }
    CHECK(!fs::create_directory(d / "x" / "y", ec) && ec);
    {
        std::set<std::string> found;
        for (const auto& e : fs::directory_iterator(d / "a")) found.insert(e.path().filename().string() + (e.is_directory() ? "/" : ""));
        CHECK(found.size() == 2 && found.count("b/") && found.count("t.txt"));
        int empty = 0;
        for (fs::directory_iterator i(d / "a" / "b", ec), e; !ec && i != e; i.increment(ec)) empty++;
        CHECK(empty == 0 && !ec && fs::directory_iterator(d / "none", ec) == fs::directory_iterator() && ec);
    }
    CHECK(fs::weakly_canonical(d / "a" / ".." / "a" / "new" / "." / "z", ec) == fs::canonical(d) / "a/new/z" && !ec);
    CHECK(fs::remove_all(d, ec) == 4 && !ec && !fs::exists(d));
    fs::path p = "/usr/lib/x.tar.gz";
    CHECK(p.parent_path() == "/usr/lib" && p.filename() == "x.tar.gz" && p.extension() == ".gz" && p.stem() == "x.tar" && p.parent_path().parent_path().parent_path() == "/" && fs::path("x").parent_path().empty() && (fs::path("a") / "/b") == "/b");
    CHECK(fs::path("a/./b/../c//d").lexically_normal() == "a/c/d" && fs::path("../../x").lexically_normal() == "../../x" && fs::path("a/..").lexically_normal() == "." && fs::path("/../a/").lexically_normal() == "/a/" && fs::path(".hidden").extension() == "");
    std::ostringstream o;
    o << "x=" << 12u << ',' << std::string_view("y") << 'z' << -3l << std::endl;
    CHECK(o.str() == "x=12,yz-3\n");
    std::istringstream i("  7 -8 word 2.5e1 x");
    int a = 0, b = 0; std::string w; double r = 0; char c = 0;
    i >> a >> b >> w >> r >> c;
    CHECK(a == 7 && b == -8 && w == "word" && r == 25 && c == 'x' && i);
    i >> a;
    CHECK(!i && i.eof());
}
int main() {
    strings(); vectors(); sorting(); maps(); equality(); queues(); pointers(); files();
    CHECK(alive == 0);
    printf("library: %s\n", bad ? "failed" : "passed");
    return bad != 0;
}
