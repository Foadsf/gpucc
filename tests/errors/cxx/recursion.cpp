// ERROR: this is nested too deeply
template<int N> struct Deep { static constexpr int value = Deep<N + 1>::value; };
int x = Deep<0>::value;
