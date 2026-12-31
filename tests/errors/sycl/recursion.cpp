// ERROR: has no recursion
#include <sycl/sycl.hpp>
static int fact(int n) { return n < 2 ? 1 : n * fact(n - 1); }
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { p[0] = fact(5); });
}
