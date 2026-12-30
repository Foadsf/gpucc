// Memory that the program and the device share; events; linked data; functions of numbers.
#include <sycl/sycl.hpp>
#include <cmath>
#include <cstdio>
#include <vector>

static int bad = 0;
static void check(const char* what, bool ok) { if (!ok) { bad++; std::printf("wrong: %s\n", what); } }
struct Node { int value; Node* next; };
template <class T> static T poly(T x) { return sycl::fma(x, x, T(1)) + sycl::pown(x, 3); }
static const int table[8] = {3, 1, 4, 1, 5, 9, 2, 6};

int main() {
    try {
        sycl::queue q;
        constexpr size_t N = 500;
        {
            float *x = sycl::malloc_shared<float>(N, q), *y = sycl::malloc_shared<float>(N, q), *d = sycl::malloc_device<float>(N, q);
            for (size_t i = 0; i < N; i++) { x[i] = (float)i; y[i] = 1; }
            sycl::event e = q.memcpy(d, x, N * sizeof(float));
            const float a = 2.5f;
            sycl::event f = q.parallel_for(N, e, [=](sycl::id<1> i) { y[i] = a * d[i] + y[i]; });
            f.wait();
            bool ok = true;
            for (size_t i = 0; i < N; i++) ok = ok && y[i] == 2.5f * (float)i + 1;
            check("axpy", ok);
            q.fill(d, 7.0f, N).wait();
            std::vector<float> back(N);
            q.memcpy(back.data(), d, N * sizeof(float)).wait();
            q.memset(x, 0, N * sizeof(float)).wait();
            check("fill, memcpy, memset", back[0] == 7 && back[N - 1] == 7 && x[N - 1] == 0);
            sycl::free(x, q); sycl::free(y, q); sycl::free(d, q);
        }
        {   // pointers inside the shared memory, and pointers to pointers
            Node* n = sycl::malloc_shared<Node>(10, q);
            int** rows = sycl::malloc_shared<int*>(4, q);
            int* cells = sycl::malloc_shared<int>(4 * 5, q);
            for (int i = 0; i < 10; i++) { n[i].value = i + 1; n[i].next = i < 9 ? &n[9 - i == i ? i + 1 : i + 1] : nullptr; }
            for (int i = 0; i < 4; i++) rows[i] = cells + 5 * i;
            int* sum = sycl::malloc_shared<int>(1, q);
            q.single_task([=] { int s = 0; for (const Node* p = n; p; p = p->next) s += p->value; *sum = s; }).wait();
            q.parallel_for(sycl::range<2>(4, 5), [=](sycl::id<2> i) { rows[i[0]][i[1]] = (int)(i[0] * 10 + i[1]); }).wait();
            check("list", *sum == 55);
            check("rows", cells[0] == 0 && cells[7] == 12 && cells[19] == 34);
            sycl::free(n, q); sycl::free(rows, q); sycl::free(cells, q); sycl::free(sum, q);
        }
        {   // numbers, the same in the kernel and here
            float* r = sycl::malloc_shared<float>(16 * 20, q);
            q.parallel_for(sycl::range<1>(16), [=](sycl::item<1> it) {
                const float x = 0.25f + (float)it.get_id(0) * 0.375f;
                float* o = r + it.get_id(0) * 20;
                o[0] = sycl::sin(x); o[1] = sycl::cos(x); o[2] = sycl::exp(x); o[3] = sycl::log(x); o[4] = sycl::sqrt(x); o[5] = sycl::pow(x, 1.5f); o[6] = sycl::atan2(x, 2.0f); o[7] = sycl::fabs(-x);
                o[8] = sycl::floor(x * 3); o[9] = sycl::hypot(x, 1.0f); o[10] = sycl::fmod(x * 5, 1.5f); o[11] = std::sqrt(x) + std::fabs(-x); o[12] = poly(x);
                o[13] = sycl::clamp(x, 1.0f, 3.0f); o[14] = sycl::mix(x, 2.0f, 0.5f); o[15] = (float)sycl::max((int)(x * 4), 7) + (float)sycl::abs((int)it.get_id(0) - 8);
                o[16] = (float)(sycl::popcount((unsigned)it.get_id(0) * 77u) + sycl::clz((int)it.get_id(0) + 1)); o[17] = sycl::tanh(x) + sycl::cbrt(x); o[18] = (float)table[it.get_id(0) % 8]; o[19] = sycl::rsqrt(x) + sycl::native::sin(x);
            }).wait();
            int wrong = 0;
            for (int i = 0; i < 16; i++) {
                const float x = 0.25f + (float)i * 0.375f;
                const float w[20] = {std::sin(x), std::cos(x), std::exp(x), std::log(x), std::sqrt(x), std::pow(x, 1.5f), std::atan2(x, 2.0f), x, std::floor(x * 3), std::sqrt(x * x + 1), std::fmod(x * 5, 1.5f), std::sqrt(x) + x,
                    x * x + 1 + x * x * x, x < 1 ? 1 : x > 3 ? 3 : x, x + (2.0f - x) * 0.5f, (float)((int)(x * 4) > 7 ? (int)(x * 4) : 7) + (float)(i < 8 ? 8 - i : i - 8),
                    (float)(__builtin_popcount((unsigned)i * 77u) + __builtin_clz((unsigned)i + 1)), std::tanh(x) + std::cbrt(x), (float)table[i % 8], 1.0f / std::sqrt(x) + std::sin(x)};
                for (int k = 0; k < 20; k++) if (!(std::fabs(r[i * 20 + k] - w[k]) <= 2e-5f * (1 + std::fabs(w[k])))) { wrong++; std::printf("function %d at %g: %.9g, not %.9g\n", k, (double)x, (double)r[i * 20 + k], (double)w[k]); }
            }
            check("functions", wrong == 0);
            sycl::free(r, q);
        }
        if (q.get_device().has(sycl::aspect::fp64)) {
            double* r = sycl::malloc_shared<double>(8, q);
            q.parallel_for(8, [=](sycl::id<1> i) { r[i] = sycl::exp((double)i[0]) / 3.0; }).wait();
            check("double", std::fabs(r[7] - std::exp(7.0) / 3.0) < 1e-10);
            sycl::free(r, q);
        }
        bool thrown = false;
        try { q.submit([&](sycl::handler&) { throw 5; }); } catch (int x) { thrown = x == 5; }
        check("an exception of a command group", thrown);
        check("device", !q.get_device().get_info<sycl::info::device::name>().empty() && q.get_device().get_info<sycl::info::device::max_work_group_size>() > 0);
    } catch (const sycl::exception& e) { std::printf("exception: %s\n", e.what()); bad++; }
    std::printf("usm: %d wrong\n", bad);
    return bad != 0;
}
