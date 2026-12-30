// ERROR: a kernel cannot have `new`
#include <sycl/sycl.hpp>
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { p[0] = *new int(3); });
}
