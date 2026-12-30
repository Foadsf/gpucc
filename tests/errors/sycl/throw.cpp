// ERROR: a kernel cannot have `throw`
#include <sycl/sycl.hpp>
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { if (p[0]) throw 1; });
}
