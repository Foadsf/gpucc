// ERROR: this cannot become
enum class E { a };
int f() { int x = E::a; return x; }
