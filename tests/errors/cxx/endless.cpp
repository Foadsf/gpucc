// ERROR: this constant takes too long to compute: 'x'
constexpr int spin(int n) { while (true) n++; return n; }
constexpr int x = spin(0);
