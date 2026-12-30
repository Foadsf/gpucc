// ERROR: this constructor is deleted: 'S'
struct S { S(); S(const S&) = delete; };
S f(S& s) { return s; }
