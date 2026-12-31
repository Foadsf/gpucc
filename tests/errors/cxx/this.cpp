// ERROR: there is no 'this' here
struct S { int a; static int m() { return this->a; } };
