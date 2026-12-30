// ERROR: this has no members
template<class T> T twice(T x) { return x.no_member; }
int f() { return twice(3); }
