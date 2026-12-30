// ERROR: the arguments of this template do not follow from the values
template <class A, class B> struct P { P(A) {} };
void f() { P p(1); }
