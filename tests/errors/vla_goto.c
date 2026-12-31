// ERROR: a jump to a place behind the declaration of an array of variable length
int f(int n) { goto in; { int a[n]; in: return a[0]; } }
int main(void) { return f(1); }
