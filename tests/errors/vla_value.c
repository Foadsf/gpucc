// ERROR: an array of variable length cannot be used here
int f(int n) { int a[n] = { 1 }; return a[0]; }
int main(void) { return f(1); }
