// ERROR: this class is not complete
struct S; int f(); int g() { try { return f(); } catch (S& s) { return 2; } }
