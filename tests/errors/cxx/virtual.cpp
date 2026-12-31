// ERROR: gpucc does not know virtual base classes
struct S { virtual void m(); };
struct T : virtual S { };
