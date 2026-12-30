// ERROR: the object of a kernel has to be copied like bytes
#include <sycl/sycl.hpp>
#include <string>
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    std::string s("x"); q.single_task([=] { p[0] = (int)s.size(); });
}
