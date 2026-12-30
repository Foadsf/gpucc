// ERROR: unknown type 'b'
int f(int a, b) { return a; }
int main(void) { return f(1, 2); }
