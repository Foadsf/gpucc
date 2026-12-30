// ERROR: the lambda does not capture this variable: 'x'
int f(int x) { auto g = [] { return x; }; return g(); }
