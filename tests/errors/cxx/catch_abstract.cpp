// ERROR: this class is abstract
struct S { virtual int m() = 0; }; int f(); int g() { try { return f(); } catch (S s) { return 2; } }
