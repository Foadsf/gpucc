// Class templates whose arguments follow from the values, conversion operators that are templates, friends, <vector>, <string>.
#include <cstdio>
#include <string>
#include <type_traits>
#include <utility>
#include <vector>

static int bad = 0;
#define CHECK(x) do { if (!(x)) { bad++; std::printf("wrong in line %d: %s\n", __LINE__, #x); } } while (0)

template <class A, class B> struct Two { A a; B b; Two(A x, B y) : a(x), b(y) {} };             // from the constructor
template <class T, int N> struct Fixed { T v[N]; Fixed(const T (&x)[N]) { for (int i = 0; i < N; i++) v[i] = x[i]; } };
template <int D> struct Range {
    unsigned long v[D];
    template <int N = D, std::enable_if_t<N == 1, int> = 0> Range(unsigned long a) { v[0] = a; }
    template <int N = D, std::enable_if_t<N == 2, int> = 0> Range(unsigned long a, unsigned long b) { v[0] = a; v[1] = b; }
    template <int N = D, class = std::enable_if_t<N == 1>> operator unsigned long() const { return v[0]; }
    template <class T, class = std::enable_if_t<std::is_integral<T>::value>> friend Range operator*(const Range& r, T k) { Range s = r; for (int i = 0; i < D; i++) s.v[i] *= (unsigned long)k; return s; }
};
Range(unsigned long) -> Range<1>;
Range(unsigned long, unsigned long) -> Range<2>;
struct Read {}; inline constexpr Read reading{};
template <class T, bool R = false> struct View { static constexpr bool read = R; T* p; View(T* q) : p(q) {} View(T* q, Read) : p(q) {} };
template <class T> View(T*) -> View<T>;
template <class T> View(T*, Read) -> View<T, true>;
struct Text { std::string s; template <class T> Text(const std::vector<T>& v) { for (const T& x : v) s += std::to_string(x) + ","; } };

class Shop; class Box { int secret = 42; friend class Shop; template <class T> friend class Key; public: Shop open() const; };
class Shop { Box b; public: explicit Shop(const Box& x) : b(x) {} int look() const { return b.secret; } };
inline Shop Box::open() const { return Shop(*this); }
template <class T> class Key { public: static int look(const Box& b) { return b.secret; } };

struct Rows { float m[4][4]; int tag; };   // copied as bytes, more than once in a file
struct Holder { Rows r; std::string name; };
template <class F, class... A> int run(F f, A... a) { if constexpr (std::is_invocable_v<F, A...>) return f(a...); else return f(); }

int main() {
    Two t(1, 2.5);
    static_assert(std::is_same<decltype(t), Two<int, double>>::value, "from the constructor");
    Two copy{t};
    static_assert(std::is_same<decltype(copy), Two<int, double>>::value, "a copy, not Two<Two<..>>");
    CHECK(copy.b == 2.5 && Two('a', 3L).b == 3);
    int raw[3] = {4, 5, 6};
    Fixed f(raw);
    CHECK(sizeof f == 12 && f.v[2] == 6);
    const Range r{3, 4};
    static_assert(std::is_same<decltype(r), const Range<2>>::value, "from a guide");
    CHECK((r * 2).v[1] == 8 && Range(7).v[0] == 7);
    unsigned long n = Range(9);
    CHECK(n == 9 && raw[(unsigned long)Range(1)] == 5);
    View a(raw); View b(raw, reading);
    CHECK(!a.read && b.read && a.p == b.p);
    CHECK(Box().open().look() == 42 && Key<int>::look(Box()) == 42);

    Holder h{}; h.r.m[3][3] = 7; h.name = "first";
    Holder g(h), k; k = g;
    auto closure = [g, h] { return g.r.m[3][3] + h.r.m[3][3]; };
    CHECK(k.r.m[3][3] == 7 && k.name == "first" && closure() == 14);
    CHECK(run([](int x) { return x; }, 5) == 5 && run([] { return 1; }, 5) == 1);

    std::vector<std::string> v;
    for (int i = 0; i < 100; i++) v.push_back(std::to_string(i * i));
    v.emplace_back("end"); v.push_back(v[3]);
    std::vector<std::string> w(v);
    w.erase(w.begin()); v.clear();
    CHECK(w.size() == 101 && w[0] == "1" && w.back() == "9" && w[99] == "end" && v.empty());
    std::string s = "abc"; s += s; s += std::string("-") + "x"; std::string moved(std::move(s));
    CHECK(moved == "abcabc-x" && moved.find("ca") == 2 && moved.substr(3, 3) == "abc" && moved.find('q') == std::string::npos);
    std::vector<int> three(3, 7);
    CHECK(Text(three).s == "7,7,7,");
    int parsed = 0;
    CHECK(std::sscanf("42 rest", "%d", &parsed) == 1 && parsed == 42);   // the C library gives it another name
    std::printf("deduction: %d wrong\n", bad);
    return bad != 0;
}
