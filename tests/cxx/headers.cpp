// The C++ headers that come with gpucc
#include <algorithm>
#include <cctype>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>
#include <type_traits>
#include <utility>

static int failures;
#define CHECK(...) do { if (!(__VA_ARGS__)) { std::printf("line %d: %s\n", __LINE__, #__VA_ARGS__); failures++; } } while (0)

enum class E : short { a };
struct Plain { int a; };
struct Busy { int a; Busy() : a(1) {} Busy(const Busy& o) : a(o.a + 1) {} ~Busy() {} };
struct Child : Plain {};
template <class T, typename std::enable_if<std::is_integral<T>::value, int>::type = 0> static int which(T) { return 1; }
template <class T, typename std::enable_if<std::is_floating_point<T>::value, int>::type = 0> static int which(T) { return 2; }

int main() {
    CHECK(std::is_same<std::remove_reference<int&&>::type, int>::value && std::is_same_v<std::decay_t<const int&>, int> && std::is_same_v<std::decay_t<int[3]>, int*>);
    CHECK(std::is_pointer_v<int* const> && !std::is_pointer_v<int> && std::is_unsigned_v<uint8_t> && std::is_signed_v<long> && std::is_signed_v<double> && !std::is_unsigned_v<Plain>);
    CHECK(std::is_enum_v<E> && std::is_same_v<std::underlying_type_t<E>, short> && std::is_class<Plain>::value && std::is_base_of<Plain, Child>::value);
    CHECK(std::is_trivially_copyable_v<Plain> && !std::is_trivially_copyable_v<Busy> && !std::is_trivially_destructible<Busy>::value);
    CHECK(std::is_same_v<std::conditional_t<(sizeof(int) > 2), char, long>, char> && std::true_type() && std::integral_constant<int, 4>()() == 4);
    CHECK(which(1) == 1 && which('a') == 1 && which(1.0f) == 2);
    CHECK(std::min(3, 2) == 2 && std::max(1.5, 2.5) == 2.5 && std::max<uint64_t>(3, 4u) == 4 && std::clamp(9, 1, 5) == 5);
    int v[] = {5, 3, 9, 1, 7, 3, 8};
    std::sort(v, v + 7);
    CHECK(v[0] == 1 && v[1] == 3 && v[2] == 3 && v[6] == 9 && std::count(v, v + 7, 3) == 2 && std::lower_bound(v, v + 7, 5) == v + 3 && std::upper_bound(v, v + 7, 3) == v + 3);
    std::sort(v, v + 7, [](int a, int b) { return a > b; });
    CHECK(v[0] == 9 && v[6] == 1 && *std::find_if(v, v + 7, [](int x) { return x < 6; }) == 5);
    std::reverse(v, v + 7);
    std::swap(v[0], v[6]);
    CHECK(v[0] == 9 && v[6] == 1 && std::exchange(v[0], 4) == 9 && v[0] == 4);
    int w[7];
    std::copy(v, v + 7, w);
    CHECK(std::equal(v, v + 7, w) && std::any_of(w, w + 7, [&](int x) { return x == 7; }));
    std::fill(w, w + 7, 2);
    CHECK(w[6] == 2);
    alignas(Busy) char room[sizeof(Busy)];
    Busy* b = new (room) Busy();
    CHECK(b->a == 1);
    b->~Busy();
    auto p = std::make_pair(1, 2.5);
    CHECK(p.first == 1 && p.second == 2.5 && p == std::pair<int, double>(1, 2.5) && std::pair<int, int>(1, 2) < std::pair<int, int>(1, 3));
    CHECK(std::abs(-3) == 3 && std::abs(-2.5) == 2.5 && std::sqrt(4.0f) == 2.0f && sizeof(std::sqrt(4.0f)) == 4 && std::floor(2.7) == 2 && std::isnan(NAN) && !std::isinf(1.0) && std::pow(2.0, 10) == 1024);
    CHECK(std::sqrt(4) == 2 && std::pow(2, 10) == 1024 && sizeof(std::pow(2.0f, 3)) == 8 && sizeof(std::pow(2.0f, 3.0f)) == 4 && std::fmax(1, 2.5) == 2.5 && std::floor(7u) == 7 && std::pow(2.0, 3) == 8);
    CHECK(std::strlen("abc") == 3 && std::isdigit('4') && INT_MAX == 2147483647 && std::memcmp("a", "a", 1) == 0);
    std::size_t n = 0; std::nullptr_t none = nullptr;
    CHECK(n == 0 && none == nullptr);
    std::printf(failures ? "%d failed\n" : "headers ok\n", failures);
    return failures != 0;
}
