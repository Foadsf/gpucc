// ERROR: a kernel can use only variables that are constant
#include <sycl/sycl.hpp>
int counter;
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { counter = 1; });
}
