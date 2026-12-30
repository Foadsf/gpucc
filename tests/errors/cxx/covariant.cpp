// ERROR: the result does not fit
struct S { virtual int m(); };
struct T : S { long m() override; };
