// ERROR: a kernel cannot use the address of a function
#include <sycl/sycl.hpp>
static int one() { return 1; }
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { int (*f)() = one; p[0] = f(); });
}
