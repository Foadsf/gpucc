// nd_range, group barriers, local memory, atomics.
#include <sycl/sycl.hpp>
#include <cstdio>
#include <vector>

static int bad = 0;
static void check(const char* what, bool ok) { if (!ok) { bad++; std::printf("wrong: %s\n", what); } }

int main() {
    sycl::queue q{sycl::property::queue::in_order()};
    constexpr size_t N = 256, L = 16;
    {   // each group sums up its part in steps: a tree with barriers
        std::vector<int> v(N), sums(N / L);
        long want = 0;
        for (size_t i = 0; i < N; i++) { v[i] = (int)(i * 7 % 31); want += v[i]; }
        {
            sycl::buffer<int> b(v.data(), sycl::range<1>(N)), s(sums.data(), sycl::range<1>(N / L));
            q.submit([&](sycl::handler& h) {
                sycl::accessor a(b, h, sycl::read_only);
                sycl::accessor r(s, h, sycl::write_only);
                sycl::local_accessor<int, 1> t(sycl::range<1>(L), h);
                h.parallel_for(sycl::nd_range<1>(sycl::range<1>(N), sycl::range<1>(L)), [=](sycl::nd_item<1> it) {
                    const size_t l = it.get_local_id(0);
                    t[l] = a[it.get_global_id()];
                    for (size_t step = 1; step < it.get_local_range(0); step *= 2) {
                        sycl::group_barrier(it.get_group());
                        if (l % (2 * step) == 0) t[l] += t[l + step];
                    }
                    it.barrier(sycl::access::fence_space::local_space);
                    if (it.get_group().leader()) r[it.get_group(0)] = t[0];
                });
            });
        }
        long got = 0;
        for (int x : sums) got += x;
        check("sums of the groups", got == want && sums[1] != 0);
    }
    {   // two dimensions: the numbers of items and groups
        constexpr size_t H = 12, W = 20;
        std::vector<int> v(H * W);
        {
            sycl::buffer<int, 2> b(v.data(), sycl::range<2>(H, W));
            q.submit([&](sycl::handler& h) {
                sycl::accessor a(b, h, sycl::write_only);
                h.parallel_for(sycl::nd_range<2>({H, W}, {3, 5}), [=](sycl::nd_item<2> it) {
                    a[it.get_global_id()] = (int)(it.get_group(0) * 1000000 + it.get_group(1) * 10000 + it.get_local_id(0) * 100 + it.get_local_linear_id()) + (int)(it.get_group_range(1) == 4 && it.get_global_linear_id() == it.get_global_id(0) * W + it.get_global_id(1)) * 100000000;
                });
            });
        }
        bool ok = true;
        for (size_t i = 0; i < H; i++) for (size_t j = 0; j < W; j++) ok = ok && v[i * W + j] == (int)(100000000 + i / 3 * 1000000 + j / 5 * 10000 + i % 3 * 100 + i % 3 * 5 + j % 5);
        check("numbers of the items", ok);
    }
    {   // a histogram, and other atomic operations
        std::vector<unsigned> in(1000), bins(10);
        int most[5] = {0, 1 << 30, 0, 0, -1};
        float total = 0;
        for (size_t i = 0; i < in.size(); i++) in[i] = (unsigned)(i * i + 3 * i);
        {
            sycl::buffer i(in);
            sycl::buffer b(bins);
            sycl::buffer<int> m(most, sycl::range<1>(5));
            sycl::buffer<float> t(&total, sycl::range<1>(1));
            q.submit([&](sycl::handler& h) {
                sycl::accessor x(i, h, sycl::read_only);
                sycl::accessor c(b, h, sycl::read_write);
                sycl::accessor e(m, h, sycl::read_write);
                sycl::accessor f(t, h, sycl::read_write);
                h.parallel_for(sycl::range<1>(1000), [=](sycl::id<1> k) {
                    using sycl::memory_order; using sycl::memory_scope;
                    sycl::atomic_ref<unsigned, memory_order::relaxed, memory_scope::device, sycl::access::address_space::global_space> bin(c[x[k] % 10]);
                    bin.fetch_add(1);
                    const int v = (int)(k[0] * 37 % 1000);
                    sycl::atomic_ref<int, memory_order::relaxed, memory_scope::device>(e[0]).fetch_max(v);
                    sycl::atomic_ref<int, memory_order::relaxed, memory_scope::device>(e[1]).fetch_min(v - 500);
                    sycl::atomic_ref<int, memory_order::relaxed, memory_scope::device>(e[2]) += 2;
                    sycl::atomic_ref<int, memory_order::relaxed, memory_scope::device>(e[3]) |= 1 << (int)(k[0] % 12);
                    int seen = -1;
                    sycl::atomic_ref<int, memory_order::relaxed, memory_scope::device>(e[4]).compare_exchange_strong(seen, 77);
                    sycl::atomic_ref<float, memory_order::relaxed, memory_scope::device>(f[0]).fetch_add(0.5f);
                });
            });
        }
        std::vector<unsigned> want(10);
        for (unsigned v : in) want[v % 10]++;
        check("histogram", bins == want);
        check("atomics", most[0] == 999 && most[1] == -500 && most[2] == 2000 && most[3] == 4095 && most[4] == 77 && total == 500.0f);
    }
    {   // local memory in two dimensions: a matrix product by blocks
        constexpr int M = 32, B = 8;
        std::vector<float> a(M * M), b(M * M), c(M * M);
        for (int i = 0; i < M * M; i++) { a[i] = (float)(i % 13); b[i] = (float)(i % 7) - 3; }
        {
            sycl::buffer<float, 2> A(a.data(), sycl::range<2>(M, M)), B_(b.data(), sycl::range<2>(M, M)), C(c.data(), sycl::range<2>(M, M));
            q.submit([&](sycl::handler& h) {
                sycl::accessor x(A, h, sycl::read_only); sycl::accessor y(B_, h, sycl::read_only); sycl::accessor z(C, h, sycl::write_only);
                sycl::local_accessor<float, 2> column(sycl::range<2>(M, B), h);
                h.parallel_for(sycl::nd_range<2>(sycl::range<2>(M, M), sycl::range<2>(B, B)), [=](sycl::nd_item<2> it) {
                    const int i = (int)it.get_global_id(0), j = (int)it.get_global_id(1), li = (int)it.get_local_id(0), lj = (int)it.get_local_id(1);
                    for (int k = li; k < M; k += B) column[k][lj] = y[k][j];
                    sycl::group_barrier(it.get_group());
                    float s = 0;
                    for (int k = 0; k < M; k++) s += x[i][k] * column[k][lj];
                    z[i][j] = s;
                });
            });
        }
        bool ok = true;
        for (int i = 0; i < M; i++) for (int j = 0; j < M; j++) { float s = 0; for (int k = 0; k < M; k++) s += a[i * M + k] * b[k * M + j]; ok = ok && s == c[i * M + j]; }
        check("matrix product", ok);
    }
    try {
        q.parallel_for(sycl::nd_range<1>(sycl::range<1>(10), sycl::range<1>(3)), [=](sycl::nd_item<1>) {}).wait_and_throw();
        check("a local range that does not fit", false);
    } catch (const sycl::exception& e) { check("the error for it", e.code() == sycl::errc::nd_range); }
    std::printf("groups: %d wrong\n", bad);
    return bad != 0;
}
