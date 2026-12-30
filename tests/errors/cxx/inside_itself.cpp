// ERROR: this needs the definition of 'S'
template<class T> struct S {
    S<T> s;
};
S<int> x;
