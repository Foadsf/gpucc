// ERROR: the initial value has another type than the variable
struct s { int a; };
int main(void) { struct s v = 5; return v.a; }
