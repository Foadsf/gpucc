// ERROR: dynamic_cast needs a class with virtual functions
struct S { };
struct T : S { };
T* f(S* s) { return dynamic_cast<T*>(s); }
