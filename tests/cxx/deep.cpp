// Templates and constants that need each other 1024 levels deep, as the C++ standard recommends
template<int N> struct Sum { static constexpr int value = N + Sum<N - 1>::value; };
template<> struct Sum<0> { static constexpr int value = 0; };
template<int N> int down() { if constexpr (N > 0) return 1 + down<N - 1>(); else return 0; }
template<class T, int N> struct Nest { Nest<T, N - 1> in; int depth() { return in.depth() + 1; } };
template<class T> struct Nest<T, 0> { T v; int depth() { return 0; } };
int main() { Nest<char, 60> n{}; return Sum<1024>::value == 524800 && down<1024>() == 1024 && n.depth() == 60 ? 0 : 1; }
