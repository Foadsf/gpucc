// ERROR: this is const and cannot be changed
struct S { int a; void m() const { a = 1; } };
