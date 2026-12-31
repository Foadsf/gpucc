// ERROR: a kernel cannot have a virtual call
#include <sycl/sycl.hpp>
struct B { virtual int f() const { return 1; } }; struct C : B { int f() const override { return 2; } };
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { C c; const B& b = c; p[0] = b.f(); });
}
