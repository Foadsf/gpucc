// Buffers and accessors in one to three dimensions, write back, ranged accessors, host accessors, dependencies.
#include <sycl/sycl.hpp>
#include <cstdio>
#include <vector>

static int bad = 0;
static void check(const char* what, bool ok) { if (!ok) { bad++; std::printf("wrong: %s\n", what); } }

struct Particle { float x[3]; float mass; int cell; };
struct Move {   // a kernel as a class
    sycl::accessor<Particle, 1, sycl::access_mode::read_write> p;
    float dt;
    void operator()(sycl::item<1> i) const {
        Particle& q = p[i];
        for (int k = 0; k < 3; k++) q.x[k] += dt * (float)(k + 1);
        q.cell = (int)i.get_linear_id() * 2;
    }
};
static float scale(const float* v, int n) { float s = 0; for (int i = 0; i < n; i++) s += v[i]; return s; }

int main() {
    sycl::queue q;
    constexpr size_t N = 1000;
    {   // written back when the buffer ends
        std::vector<int> a(N), b(N), c(N);
        for (size_t i = 0; i < N; i++) { a[i] = (int)i; b[i] = (int)(2 * i + 1); }
        {
            sycl::buffer<int, 1> A(a.data(), sycl::range<1>(N)), B(b.data(), sycl::range<1>(N));
            sycl::buffer C(c);
            q.submit([&](sycl::handler& h) {
                sycl::accessor x(A, h, sycl::read_only);
                sycl::accessor y{B, h, sycl::read_only};
                sycl::accessor z(C, h, sycl::write_only, sycl::no_init);
                h.parallel_for<class Add>(sycl::range<1>(N), [=](sycl::id<1> i) { z[i] = x[i] + y[i]; });
            });
        }
        bool ok = true;
        for (size_t i = 0; i < N; i++) ok = ok && c[i] == (int)(3 * i + 1);
        check("vector addition", ok);
    }
    {   // two dimensions, both ways to index
        constexpr size_t H = 17, W = 23;
        sycl::buffer<float, 2> m{sycl::range<2>(H, W)};
        q.submit([&](sycl::handler& h) {
            auto a = m.get_access<sycl::access::mode::discard_write>(h);
            h.parallel_for(sycl::range<2>(H, W), [=](sycl::item<2> i) { a[i] = (float)(i[0] * 100 + i.get_id(1)) + (i.get_range(1) == W ? 0.5f : 0.0f); });
        });
        q.submit([&](sycl::handler& h) {
            sycl::accessor a(m, h, sycl::read_write);
            h.parallel_for(sycl::range(H, W - 1), [=](sycl::id<2> i) { a[i[0]][i[1]] += 1000.0f; });
        });
        sycl::host_accessor r(m, sycl::read_only);
        bool ok = r.size() == H * W;
        for (size_t i = 0; i < H; i++) for (size_t j = 0; j < W; j++) ok = ok && r[i][j] == (float)(i * 100 + j) + 0.5f + (j < W - 1 ? 1000.0f : 0.0f) && r[sycl::id<2>(i, j)] == r[i][j];
        check("matrix", ok);
    }
    {   // three dimensions; a part of a buffer
        sycl::buffer<int, 3> b(sycl::range<3>(4, 5, 6));
        q.submit([&](sycl::handler& h) { sycl::accessor a(b, h, sycl::write_only); h.parallel_for(b.get_range(), [=](sycl::item<3> i) { a[i[0]][i[1]][i[2]] = (int)i.get_linear_id(); }); });
        q.submit([&](sycl::handler& h) {
            sycl::accessor a(b, h, sycl::range<3>(2, 2, 2), sycl::id<3>(1, 2, 3));
            h.parallel_for(sycl::range<3>(2, 2, 2), [=](sycl::id<3> i) { a[i] = -a[i]; });
        });
        sycl::host_accessor r{b};
        int negative = 0;
        bool ok = true;
        for (int i = 0; i < 4; i++) for (int j = 0; j < 5; j++) for (int k = 0; k < 6; k++) {
            const bool part = i >= 1 && i < 3 && j >= 2 && j < 4 && k >= 3 && k < 5;
            const int v = (i * 5 + j) * 6 + k;
            ok = ok && r[i][j][k] == (part ? -v : v);
            negative += r[i][j][k] < 0;
        }
        check("cube", ok && negative == 8);
    }
    {   // a class as kernel, a struct as element, changes by the host in between
        std::vector<Particle> p(100);
        {
            sycl::buffer<Particle> b(p.data(), p.size());
            for (int step = 0; step < 3; step++) {
                q.submit([&](sycl::handler& h) { h.parallel_for(sycl::range<1>(100), Move{b.get_access<sycl::access_mode::read_write>(h), 0.5f}); });
                sycl::host_accessor a(b);
                for (auto& x : a) x.mass += 1.0f;
            }
        }
        bool ok = true;
        for (int i = 0; i < 100; i++) ok = ok && p[i].x[0] == 1.5f && p[i].x[1] == 3.0f && p[i].x[2] == 4.5f && p[i].mass == 3.0f && p[i].cell == 2 * i;
        check("particles", ok);
    }
    {   // const data is not written back; a pointer to the elements goes through functions
        const std::vector<float> in(64, 0.25f);
        std::vector<float> out(16);
        {
            sycl::buffer<float> i(in.data(), sycl::range<1>(64));
            sycl::buffer<float> o(out.data(), sycl::range<1>(16));
            q.submit([&](sycl::handler& h) {
                sycl::accessor<float, 1, sycl::access_mode::read> a(i, h);
                sycl::accessor<float, 1, sycl::access_mode::write> r(o, h);
                h.parallel_for(sycl::range<1>(16), [=](sycl::id<1> k) {
                    float own[4];
                    for (int j = 0; j < 4; j++) own[j] = (float)j;
                    r[k] = scale(&a[k * 4], 4) + scale(own, 4);
                });
            }).wait();
        }
        bool ok = true;
        for (float v : out) ok = ok && v == 7.0f;
        check("pointers", ok);
    }
    {   // set_final_data
        int to[8] = {};
        {
            sycl::buffer<int> b{sycl::range<1>(8)};
            b.set_final_data(to);
            q.submit([&](sycl::handler& h) { sycl::accessor a(b, h, sycl::write_only); h.single_task([=] { for (int i = 0; i < 8; i++) a[i] = i * i; }); });
        }
        bool ok = true;
        for (int i = 0; i < 8; i++) ok = ok && to[i] == i * i;
        check("final data", ok);
    }
    std::printf("buffers: %d wrong\n", bad);
    return bad != 0;
}
