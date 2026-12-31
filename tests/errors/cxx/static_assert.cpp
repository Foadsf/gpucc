// ERROR: this static_assert is false
template<class T> struct S { static_assert(sizeof(T) == 4, "size"); };
S<char> s;
