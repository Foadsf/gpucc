// ERROR: no such member 'b'
struct s { int a; };
int f(struct s *p) { return p->b; }
