// ERROR: this class is abstract
struct S { virtual int m() = 0; virtual int n() = 0; };
struct T : S { int m() override { return 1; } };
S* f() { return new T; }
