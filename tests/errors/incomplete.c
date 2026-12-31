// ERROR: incomplete.c:4: error: in function 'step': this needs the size of a struct or union that has no definition
// ERROR: in function 'copy': this needs the size of a struct or union that has no definition
struct s; struct e {};
struct s *step(struct s *p, int i) { return p + i; }
void copy(struct s *p, struct s *q) { *p = *q; }
// ERROR: in function 'item': this needs
void item(struct s *p, struct s *q, int i) { p[i] = q[i]; }
// ERROR: in function 'next': this needs
struct s *next(struct s *p) { return ++p; }
// ERROR: in function 'size': this needs
unsigned long size(struct s *p) { return sizeof *p; }
// ERROR: in function 'between': this needs
long between(struct s *p, struct s *q) { return p - q; }
// These are fine
struct s *same(struct s *p) { return &*p; }
struct e *empty(struct e *p, struct e *q) { *p = *q; return p + sizeof *p; }
