// ERROR: this cannot become the pointer that is needed
void g(int, char*);
void f() { g(1, 2.5); }
