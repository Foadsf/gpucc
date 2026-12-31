// ERROR: this class is abstract
struct S { virtual void m() = 0; };
void f() { S s; }
