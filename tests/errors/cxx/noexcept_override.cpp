// ERROR: this function overrides one that is noexcept: 'f'
struct A { virtual void f() noexcept; }; struct B : A { void f(); };
