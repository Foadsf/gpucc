// Threads, locks, atomic variables and clocks of gpucc's own library
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <mutex>
#include <thread>
#include <vector>
static int bad;
#define CHECK(...) do { if (!(__VA_ARGS__)) { printf("line %d: %s\n", __LINE__, #__VA_ARGS__); bad++; } } while (0)
struct Queue { std::mutex m; std::condition_variable c; std::vector<int> v; bool end = false; };
enum class Color : uint8_t { red, green };
int main() {
    std::atomic<uint32_t> n{0}; std::atomic<uint64_t> sum(0); long plain = 0; std::mutex m;
    std::vector<std::thread> all;
    for (int t = 0; t < 8; t++) all.push_back(std::thread([&, t] {
        for (int i = 0; i < 20000; i++) { n.fetch_add(1, std::memory_order_relaxed); sum += (uint64_t)t; std::lock_guard<std::mutex> l(m); plain++; }
    }));
    for (auto& t : all) t.join();
    CHECK(n == 160000u && plain == 160000 && sum.load() == 28u * 20000);
    Queue q; long got = 0;
    std::thread reader([&] { for (;;) { std::unique_lock<std::mutex> l(q.m); q.c.wait(l, [&] { return q.end || !q.v.empty(); }); if (q.v.empty()) return; got += q.v.back(); q.v.pop_back(); } });
    for (int i = 1; i <= 1000; i++) { { std::lock_guard<std::mutex> l(q.m); q.v.push_back(i); } q.c.notify_one(); }
    { std::unique_lock<std::mutex> l(q.m); q.end = true; } q.c.notify_all(); reader.join();
    CHECK(got == 500500);
    const auto t0 = std::chrono::steady_clock::now(); std::this_thread::sleep_for(std::chrono::milliseconds(20));
    const auto d = std::chrono::steady_clock::now() - t0;
    CHECK(d >= std::chrono::milliseconds(20) && std::chrono::duration<double, std::milli>(d).count() < 5000.0);
    CHECK(std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::nanoseconds(2500)).count() == 2 && std::chrono::nanoseconds(std::chrono::seconds(3)).count() == 3000000000);
    std::atomic<int> x{5}; int was = 4; CHECK(!x.compare_exchange_strong(was, 9) && was == 5 && x.compare_exchange_strong(was, 9) && x == 9 && x-- == 9 && --x == 7 && x.exchange(1) == 7);
    std::atomic<bool> flag{false}; flag = true; CHECK(flag); std::atomic<int*> p{&was}; CHECK(p.load() == &was); std::atomic<Color> c{Color::red}; c.store(Color::green); CHECK(c.load() == Color::green);
    CHECK(std::thread::hardware_concurrency() > 0);
    puts(bad ? "threads: failed" : "threads: passed"); return bad != 0;
}
