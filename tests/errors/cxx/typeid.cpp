// ERROR: typeid needs #include <typeinfo>
const char* f() { return typeid(int).name(); }
