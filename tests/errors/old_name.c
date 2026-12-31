// ERROR: write '.b = value'
struct pair { int a, b; } p = { b: 4 };
int main(void) { return p.a; }
