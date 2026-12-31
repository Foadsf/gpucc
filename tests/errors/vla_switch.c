// ERROR: a jump to a place behind the declaration of an array of variable length
int f(int n) { switch (n) { case 0:; int a[n]; case 1: return a[0]; } return 0; }
int main(void) { return f(1); }
