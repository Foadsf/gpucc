// ERROR: gpucc does not know members of class templates defined outside of the class: 'n'
template<class T> struct Counter { static int n; };
template<class T> int Counter<T>::n = 0;
int f() { return Counter<int>::n; }
