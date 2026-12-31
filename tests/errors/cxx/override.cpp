// ERROR: this function overrides nothing
struct S { virtual void m(int); };
struct T : S { void m(long) override; };
