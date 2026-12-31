// ERROR: no constructor fits these arguments: 'S'
struct S { S(int*); };
void f() { S s(1.5); }
