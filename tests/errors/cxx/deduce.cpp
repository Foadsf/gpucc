// ERROR: no function fits these arguments: 'g'
template<class T> void g(T, T);
void f() { g(1, 2.0); }
