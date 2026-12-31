// ERROR: no function, or no built-in function
#include <sycl/sycl.hpp>
int elsewhere(int);
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { p[0] = elsewhere(5); });
}
