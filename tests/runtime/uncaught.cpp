// Exceptions that nobody catches, and no memory left for one. scripts/test.sh compares messages and exit codes with those
// of another compiler's C++ library.
#include <stdexcept>
#include <new>
#include <cstdio>
#include <cstdlib>
#include <sys/resource.h>

namespace a { struct b { }; }
struct Throws { ~Throws() noexcept(false) { throw 1; } };
static void never() noexcept { throw std::invalid_argument("out of a noexcept function"); }

int main(int, char** v) {
    switch (atoi(v[1])) {
    case 0: throw std::out_of_range("far");
    case 1: throw a::b();
    case 2: throw 5;
    case 3: throw "text";
    case 4: std::terminate();
    case 5: { Throws t; throw 2; }
    case 6: throw;
    case 7: never();
    case 8: {
        const rlimit r = {64 << 20, 64 << 20};
        setrlimit(RLIMIT_AS, &r);
        for (int size = 1 << 20; size; size /= 2)
            try { for (;;) new char[size]; } catch (const std::bad_alloc& e) { if (size == 1) puts(e.what()); }
        return 0;
    }
    }
    return 1;
}
