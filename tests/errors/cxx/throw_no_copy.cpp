// ERROR: this constructor is deleted
struct S { S() { } S(const S&) = delete; }; void g() { S s; throw s; }
