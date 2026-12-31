// ERROR: gpucc does not know pointers to members
struct S { int a; };
int S::* p = &S::a;
