// ERROR: the initial value of a static variable is not constant
int f(void);
int y;
int z = y;
int w = f();
