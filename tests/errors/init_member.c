// ERROR: an initializer names a member that the type does not have
struct s { int a; } v = { .b = 1 };
int main(void) { return v.a; }
