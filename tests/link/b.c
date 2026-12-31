// The other half of the program in a.c. gcc or clang compile it, so that forms are there which gpucc itself does not write.
#include <stdint.h>
int tentative[20];
int given = 42;
int weak_one(void) { return 11; }
__thread int counter = 5;
typedef int (*fn)(void);
static int three(void) { return 3; }
__attribute__((section("registry"), used)) static fn third = three;
int from_c(int);
static int plain(int x) { return x + 1; }
static int better(int x) { return x + 1; }
static int (*pick(void))(int) { return sizeof(void *) == 8 ? better : plain; }
int choose(int) __attribute__((ifunc("pick")));
static int hidden_twice(int x) { return 2 * x; }
static int local(int) __attribute__((ifunc("pick_local")));
static int (*pick_local(void))(int) { return hidden_twice; }
int from_b(int x) { return from_c(x) + local(x) + counter * 0; }
int use_table(void) {
    static int (*const table[])(int) = {choose, from_c, local};
    int s = 0;
    for (int i = 0; i < 3; i++) s = s * 100 + table[i](i + 4);
    return s;
}
