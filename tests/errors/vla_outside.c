// ERROR: an array outside of functions, or a member of a struct, has a length that is not constant
int n = 3;
int a[n];
int main(void) { return a[0]; }
