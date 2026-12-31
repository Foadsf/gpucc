// ERROR: this function is deleted: 'g'
void g(int) = delete;
void f() { g(1); }
