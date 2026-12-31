// ERROR: the class has no such member: 'b'
struct S { int a; };
int f(S s) { return s.b; }
