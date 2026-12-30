// ERROR: use [=] instead of [&]
#include <sycl/sycl.hpp>
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    int x = 0; q.single_task([&] { x = 1; });
}
