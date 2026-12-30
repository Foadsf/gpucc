// ERROR: this needs the definition of 'S'
struct S;
int f(S* p) { return sizeof(*p); }
