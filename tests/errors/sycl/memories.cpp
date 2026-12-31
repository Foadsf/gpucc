// ERROR: one pointer or reference is used for different kinds of memory
#include <sycl/sycl.hpp>
static int total(const int** list) { return *list[0] + *list[1]; }
int main() {
    sycl::queue q;
    int* p = sycl::malloc_shared<int>(8, q); (void)p;
    q.single_task([=] { int own = 1; const int* list[2]; list[0] = p; list[1] = &own; p[1] = total(list); });
}
