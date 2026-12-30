// ERROR: dynamic_cast cannot remove const
struct S { virtual ~S(); };
struct T : S { };
T* f(const S* s) { return dynamic_cast<T*>(s); }
