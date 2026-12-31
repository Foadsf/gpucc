// The parts one after another; scripts/files.sh makes the list.
#include "parts.h"
#define P(n) int part_##n(int);
#include "list.h"
#undef P
int renamed(int v) { return v * 1000; }
int main(void) {
    int bad = 0, n = 0;
#define P(n) { int want = (5 * 4 + n + 2 * 8) + (5 + n) + 1 + (n % 4 == 0 ? 1 : n % 4 == 1 ? -1 : n % 4 == 2 ? 1 : 7) + 5 + n * 1000, got = part_##n(5); if (got != want) { printf("part %d: %d, not %d\n", n, got, want); bad++; } }
#include "list.h"
#undef P
#define P(k) n++;
#include "list.h"
    if (bad) return 1;
    printf("ok: %d files share their headers\n", n);
    return 0;
}
