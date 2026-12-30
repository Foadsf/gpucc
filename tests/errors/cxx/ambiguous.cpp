// ERROR: this call is ambiguous: 'g'
void g(int, long);
void g(long, int);
void f() { g(1, 1); }
