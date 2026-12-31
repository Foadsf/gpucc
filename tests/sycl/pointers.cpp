// Pointers in kernels whose memory gpucc has to find out: global, local, private and constant ones through the same functions,
// members, results, conditions and variables that get their value late.
#include <sycl/sycl.hpp>
#include <cstdio>

static const int primes[6] = {2, 3, 5, 7, 11, 13};
template <class T> static T total(const T* p, int n) { T s = 0; for (const T* e = p + n; p != e; ++p) s += *p; return s; }
static const int* longest(const int* a, const int* b, int n) { return total(a, n) >= total(b, n) ? a : b; }
static int* skip(int* p, int n) { while (n-- > 0) p++; return p; }
static int*& pick(int** list, int i) { return list[i]; }
static void swap(int& a, int& b) { int t = a; a = b; b = t; }
template <class T> static void sort(T* p, int n) { for (int i = 1; i < n; i++) for (int j = i; j > 0 && p[j] < p[j - 1]; j--) swap(p[j], p[j - 1]); }
struct Span { const int* first; int n; int sum() const { return total(first, n); } const int& operator[](int i) const { return first[i]; } };
struct Cursor { int* at; Cursor(int* p) : at(p) {} Cursor& operator++() { ++at; return *this; } int& operator*() const { return *at; } };
struct Tree { int value; Tree *left, *right; };
static int depth(const Tree* t, const Tree** stack) {   // no recursion in a kernel
    int most = 0, n = 0;
    if (t) stack[n++] = t;
    while (n) { const Tree* x = stack[--n]; most = sycl::max(most, x->value); if (x->left) stack[n++] = x->left; if (x->right) stack[n++] = x->right; }
    return most;
}

int main() {
    sycl::queue q;
    constexpr int N = 40, K = 12;
    int *in = sycl::malloc_shared<int>(N * 6, q), *out = sycl::malloc_shared<int>(N * K, q);
    Tree* tree = sycl::malloc_shared<Tree>(7, q);
    for (int i = 0; i < N * 6; i++) in[i] = (i * 53 + 17) % 97;
    for (int i = 0; i < 7; i++) { tree[i].value = i * 3; tree[i].left = 2 * i + 1 < 7 ? tree + 2 * i + 1 : nullptr; tree[i].right = 2 * i + 2 < 7 ? tree + 2 * i + 2 : nullptr; }
    auto body = [=](int i, int* shared, int* r) {
        const int* mine = in + i * 6;
        int own[6];
        for (int k = 0; k < 6; k++) own[k] = mine[5 - k] + k;
        r[0] = total(mine, 6) * 1000 + total(own, 6) + total(primes, 6);
        r[1] = *longest(mine, in + (i * 7 % N) * 6, 6);
        r[2] = *longest(own, own + 1, 5);
        int* late = nullptr;                      // private, but nothing says so here
        if (i % 2) late = own; else late = skip(own, 2);
        r[3] = late ? *late : -1;
        const int* place;                         // no value at all at first
        place = i % 3 ? mine : &in[0];
        r[4] = place[1];
        sort(own, 6);
        int* rows[3];
        for (int k = 0; k < 3; k++) rows[k] = own + 2 * k;
        pick(rows, 1) = own + 5;
        r[5] = *rows[0] + 100 * *rows[1] + 10000 * *pick(rows, 2);
        const Span s{mine, 6};
        r[6] = s.sum() + s[i % 6];
        Cursor c(own); ++c; ++c; *c += 1000;
        r[7] = own[2];
        const Tree* stack[8];
        r[8] = depth(i % 4 ? tree + 1 : tree, stack);
        for (int k = 0; k < 4; k++) shared[k] = primes[(i + k) % 6];
        sort(shared, 4);
        r[9] = shared[0] + 100 * shared[3] + (int)total(shared, 4) * 10000;
        float f[2] = {1.5f, (float)i}; const float* g = f;
        r[10] = (int)(total(g, 2) * 2);
        const int* end = mine + 6; r[11] = (int)(end - mine) + (mine < end) + (late == nullptr);
    };
    q.submit([&](sycl::handler& h) {
        sycl::local_accessor<int, 1> t(sycl::range<1>(4), h);
        h.parallel_for(sycl::nd_range<1>(sycl::range<1>(N), sycl::range<1>(1)), [=](sycl::nd_item<1> it) { const int i = (int)it.get_global_id(0); body(i, &t[0], out + i * K); });
    }).wait();
    int bad = 0;
    for (int i = 0; i < N; i++) {
        int shared[4], want[K];
        body(i, shared, want);
        for (int k = 0; k < K; k++) if (out[i * K + k] != want[k]) { if (bad++ < 5) std::printf("item %d, result %d: %d, not %d\n", i, k, out[i * K + k], want[k]); }
    }
    // a value that does not depend on the compiler of the host either
    long all = 0;
    for (int i = 0; i < N * K; i++) all = (all * 31 + out[i]) % 1000003;
    std::printf("pointers: %d wrong, sum %ld\n", bad, all);
    return bad != 0;
}
