// ERROR: this function would change a const object: 'm'
struct S { void m(); };
void f(const S& s) { s.m(); }
