// ERROR: a handler around a constructor cannot return
struct S { int a; S() try : a(1) { } catch (...) { return; } }; S s;
