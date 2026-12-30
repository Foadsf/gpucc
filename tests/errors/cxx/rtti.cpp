// ERROR: gpucc does not know types at run time
struct S { };
void* f(S* s) { return dynamic_cast<void*>(s); }
