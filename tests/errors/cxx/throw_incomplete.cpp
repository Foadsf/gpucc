// ERROR: this class is not complete
struct S; S& s(); void g() { throw s(); }
