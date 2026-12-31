// ERROR: this function overrides one that is final
struct S { virtual void m() final; };
struct T : S { void m(); };
