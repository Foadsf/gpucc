// Function, class, alias and variable templates, packs, specializations, if constexpr, SFINAE
#include <utility>
#include <stdio.h>
#include <stdint.h>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

template <class T> T largest(T a, T b) { return a < b ? b : a; }
template <typename T, int N> int length(const T (&)[N]) { return N; }
template <class T> struct Is_pointer { static constexpr bool value = false; };
template <class T> struct Is_pointer<T*> { static constexpr bool value = true; };
template <class T> struct Remove_ref { using type = T; };
template <class T> struct Remove_ref<T&> { using type = T; };
template <class T> struct Remove_ref<T&&> { using type = T; };
template <class T> using Remove_ref_t = typename Remove_ref<T>::type;
template <bool B, class T = void> struct Enable_if {};
template <class T> struct Enable_if<true, T> { typedef T type; };
template <class T> constexpr bool is_pointer_v = Is_pointer<T>::value;
template <class T> constexpr int bits = sizeof(T) * 8;
template <class A, class B> struct Same { enum { value = 0 }; };
template <class A> struct Same<A, A> { enum { value = 1 }; };

template <class T> typename Enable_if<is_pointer_v<T>, int>::type kind(T) { return 1; }
template <class T> typename Enable_if<!is_pointer_v<T>, int>::type kind(T) { return 2; }
template <class T> Remove_ref_t<T>&& moved(T&& t) { return static_cast<Remove_ref_t<T>&&>(t); }
template <class T> int category(T&&) { return Same<T, Remove_ref_t<T>>::value ? 1 : 2; }

template <class T, uint32_t CAP = 8> struct Stack {
    T        data[CAP];
    uint32_t n = 0;
    void push(const T& v) { if (n < CAP) data[n++] = v; }
    T pop() { return data[--n]; }
    static constexpr uint32_t capacity = CAP;
    template <class F> void each(F f) { for (uint32_t i = 0; i < n; i++) f(data[i]); }
    struct Iterator { T* p; T& operator*() { return *p; } Iterator& operator++() { ++p; return *this; } bool operator!=(const Iterator& o) const { return p != o.p; } };
    Iterator begin() { return {data}; }
    Iterator end() { return {data + n}; }
};

template <typename T> int describe(T v) {
    if constexpr (sizeof(T) == 1) return 1;
    else if constexpr (is_pointer_v<T>) return *v;
    else return (int)v.n;
}
template <class... A> int count(A...) { return sizeof...(A); }
template <class... A> long total(A... a) { return (0L + ... + a); }
template <class T> T add_all(T v) { return v; }
template <class T, class... R> T add_all(T v, R... r) { return v + add_all(r...); }
template <class... A> uint32_t packed(A... a) { const uint32_t v[] = {0u, (uint32_t)a...}; uint32_t s = 0; for (uint32_t x : v) s = s * 10 + x; return s; }
template <bool TRACK = false> int tracked(int x) { if constexpr (TRACK) x += 100; return x; }
template <int N> struct Factorial { static constexpr int value = N * Factorial<N - 1>::value; };
template <> struct Factorial<0> { static constexpr int value = 1; };
template <class T> int chosen(T) { return 1; }
template <class T> int chosen(T*) { return 2; }
template <> int chosen<char>(char) { return 3; }
int chosen(double) { return 4; }
template <class F, class... A> auto apply(F f, A&&... a) { return f(static_cast<A&&>(a)...); }
template <template <class, uint32_t> class C, class T> struct Wrap { C<T, 3> inside; };

template <typename Asm, bool FAST = true> struct Codegen {
    Asm a;
    int total = 0;
    int emit(int x) { a.put(x); if constexpr (FAST) total += 2; else total += 1; return helper(x); }
    int helper(int x) { return x * 2 + a.count; }
};
struct Counting { int count = 0; void put(int) { count++; } };

// Default arguments that only the first declaration has, and a template function as a value
template<bool Twice = false> void add_to(int& sum, int a, const int* more = nullptr, int b = 3);
static int by_default(int x) { int s = 0; add_to<true>(s, x); return s; }
template<bool Twice> void add_to(int& sum, int a, const int* more, int b) { sum += (Twice ? 2 : 1) * a + b + (more ? *more : 0); }
static const void* const add_functions[] = {(const void*)add_to<false>, (const void*)&add_to<true>};

// "Less than" inside template arguments
struct Two { static constexpr int n = 2; };
template<int N> int number() { return N; }
template<int N> int fewer() { if constexpr (N > 1) return 1 + fewer<N < 9>(); else return N; }

// Parameters without a name, and templates as parameters
template<class T, unsigned N> unsigned size_by_ref(T (&)[N]) { return N; }
template<class R, class A> int result_size(R (*)(A)) { return sizeof(R); }
static short halve(int x) { return (short)(x / 2); }
static int twice_of(int (&)[2], int (*)(int)), pair_of[2];
static int twice_of(int (&a)[2], int (*f)(int)) { return 2 * f(a[0]); }
template<class T> struct Holder { T v; };
template<class T, class U> struct Couple { T a; U b; };
template<template<class> class H, class T> int hold(H<T>);
template<template<class> class H, class T> int hold(H<T> h) { return sizeof(h.v); }
template<class T> struct Parts;
template<template<class, class> class H, class A, class B> struct Parts<H<A, B>> { using first = A; static constexpr int n = sizeof(B); };

// Packs of values, packs behind other arguments, aliases, decltype(auto)
namespace packs {
template<int... I> struct Seq { };
template<int N, int... I> struct Make : Make<N - 1, N - 1, I...> { };
template<int... I> struct Make<0, I...> { using type = Seq<I...>; };
template<int F, int... R> int head(Seq<F, R...>) { return F * 10 + sizeof...(R); }
template<int... I> int count(Seq<I...>, Seq<(I * 2)...>) { return sizeof...(I); }
template<class T, T... V> struct Values { static constexpr int n = sizeof...(V); };
template<class T> struct Sum;
template<class T, T A, T... V> struct Sum<Values<T, A, V...>> { static constexpr T v = A + Sum<Values<T, V...>>::v; };
template<class T> struct Sum<Values<T>> { static constexpr T v = 0; };
template<class T, class A, class B> struct Join;
template<class T, T... I, T... J> struct Join<T, Values<T, I...>, Values<T, J...>> { typedef Values<T, I..., (T(sizeof...(I)) + J)...> type; };
static_assert(std::is_same_v<Join<long, Values<long, 0, 1>, Values<long, long(0)>>::type, Values<long, 0, 1, 2>>);
template<class... T, unsigned long... I> int backwards(std::index_sequence<I...>, T... t) { int a[] = {t...}; int s = 0; ((s = s * 10 + a[sizeof...(I) - 1 - I]), ...); return s; }
static_assert(std::is_same_v<std::make_index_sequence<5>, std::index_sequence<0, 1, 2, 3, 4>> && std::make_integer_sequence<int, 300>::size() == 300);
template<class A, int N> struct Array { A d[N]; };
template<int K, class B> using Turned = Array<B, K>;
template<class T, int M> int length_of(Turned<M, T>&) { return M * 10 + sizeof(T); }
template<class... T> struct Tuple;
template<> struct Tuple<> { int size() const { return 0; } };
template<class H, class... T> struct Tuple<H, T...> : Tuple<T...> { H h; Tuple(H a, T... t) : Tuple<T...>(t...), h(a) { } int size() const { return 1 + Tuple<T...>::size(); } };
template<int N, class H, class... T> auto& get(Tuple<H, T...>& t) { if constexpr (N == 0) return t.h; else return get<N - 1>(static_cast<Tuple<T...>&>(t)); }
}
static int shared = 5;
static int& reference() { return shared; }
static int value() { return shared; }
struct Way { int m = 3; int& r = m; decltype(auto) a() { return (m); } decltype(auto) b() { return m; } decltype(auto) c() { return r; } auto d() -> decltype(auto) { return m; } };
static decltype(auto) onward() { return reference(); }
template<class F> decltype(auto) calls(F f) { return f(); }

int main() {
    {
        using namespace packs;
        CHECK(head(Seq<4, 5, 6>{}) == 42 && head(Seq<7>{}) == 70 && head(Make<3>::type{}) == 2 && count(Seq<1, 2>{}, Seq<2, 4>{}) == 2 && Sum<Values<int, 1, 2, 3>>::v == 6);
        CHECK(backwards(std::make_index_sequence<3>{}, 1, 2, 3) == 321);
        Array<short, 3> a; CHECK(length_of(a) == 32);
        Tuple<int, char, double> t(1, 'a', 2.5); get<1>(t) = 9; get<2>(t) *= 2;
        CHECK(get<0>(t) == 1 && get<1>(t) == 9 && get<2>(t) == 5 && t.size() == 3 && sizeof t == 16);
    }
    {
        onward() = 7; decltype(auto) x = reference(); x++; decltype(auto) y = value(); y = 1; Way w; w.a() = 9; w.c()++; calls(reference) += 2; CHECK(shared == 10 && w.b() + w.d() == 20);
        decltype(auto) z = shared; z = 0; CHECK(shared == 10 && y == 1 && z == 0);
    }
    { int five[5]; CHECK(size_by_ref(five) == 5 && result_size(halve) == 2); pair_of[0] = 4; CHECK(twice_of(pair_of, [](int x) { return x + 1; }) == 10); }
    CHECK(hold(Holder<short>{3}) == 2 && hold<Holder>(Holder<char>{1}) == 1 && Parts<Couple<char, long>>::n == 8 && sizeof(Parts<Couple<char, long>>::first) == 1);
    CHECK(number<1 < 2>() == 1 && number<Two::n < 2>() == 0 && number<(Two::n < 3) + 4>() == 5 && fewer<4>() == 2);
    CHECK(largest(3, 4) == 4 && largest<double>(3, 4.5) == 4.5 && largest('a', 'b') == 'b');
    int v[7];
    CHECK(length(v) == 7 && length("abc") == 4);
    CHECK(Is_pointer<int*>::value && !Is_pointer<int>::value && is_pointer_v<char**> && bits<long> == 64);
    CHECK(kind(v) == 1 && kind(3) == 2);
    int i = 5;
    CHECK(category(i) == 2 && category(5) == 1 && moved(i) == 5);
    Stack<int> s;
    s.push(3); s.push(4); s.push(5);
    int sum = 0;
    s.each([&](int& x) { sum += x; x++; });
    for (int x : s) sum += 100 * x;
    CHECK(sum == 12 + 1500 && s.pop() == 6 && Stack<int>::capacity == 8 && Stack<char, 3>::capacity == 3 && sizeof(Stack<char, 3>) == 8);
    CHECK(describe('x') == 1 && describe(&i) == 5 && describe(s) == 2);
    CHECK(count() == 0 && count(1, "x", 2.0) == 3 && total(1, 2L, 3u) == 6 && total() == 0 && add_all(1, 2, 3, 4) == 10 && packed(1, 2, 3) == 123 && packed() == 0);
    CHECK(tracked(1) == 1 && tracked<true>(1) == 101);
    CHECK(Factorial<5>::value == 120);
    CHECK(chosen(1) == 1 && chosen(&i) == 2 && chosen('c') == 3 && chosen(1.0) == 4);
    CHECK(apply([](int a, int& b) { b += a; return b; }, 2, i) == 7 && i == 7);
    Wrap<Stack, long> wr{};
    wr.inside.push(9);
    CHECK(wr.inside.data[0] == 9 && sizeof(wr) == 32);
    Codegen<Counting> g;
    Codegen<Counting, false> h;
    CHECK(g.emit(5) == 11 && g.emit(5) == 12 && g.total == 4 && h.emit(1) == 3 && h.total == 1);
    {
        int s = 0;
        add_to(s, 4);
        CHECK(s == 7 && by_default(5) == 13);
        ((void (*)(int&, int, const int*, int))add_functions[1])(s, 1, &s, 0);
        CHECK(s == 16 && add_functions[0] != add_functions[1]);
    }
    printf(failures ? "%d failed\n" : "templates ok\n", failures);
    return failures != 0;
}
