// Half of a program for the linker, see scripts/link.sh. b.c has the other half.
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(NO_COMMON)
extern int tentative[20], given;
#else
int tentative[10];                       // b.c has a bigger one
int given;                               // and a value for this
#endif
extern int elsewhere[] __attribute__((weak));
extern int absent(void) __attribute__((weak));
int weak_one(void) __attribute__((weak));
int weak_one(void) { return 1; }         // b.c has the strong one
int from_b(int), use_table(void), choose(int);
extern __thread int counter;
static __thread char zeros[100];
static __thread long mine = 77;
extern char __executable_start[], etext[], edata[], end[];

typedef int (*fn)(void);
#define ENTRY __attribute__((section("registry"), used))
static int one(void) { return 1; }
static int two(void) { return 2; }
static fn first ENTRY = one, second ENTRY = two;
extern fn __start_registry[], __stop_registry[];

static char order[8];
static int n;
__attribute__((constructor)) static void last_ctor(void) { order[n++] = 'c'; }
__attribute__((constructor(200))) static void middle_ctor(void) { order[n++] = 'b'; }
__attribute__((constructor(150))) static void first_ctor(void) { order[n++] = 'a'; }
__attribute__((destructor)) static void at_the_end(void) { puts("destructor"); fflush(stdout); }

int (*volatile chosen)(int) = choose;    // the address of a function with several implementations
static const char *const words[] = {"alpha", "beta"};

int main(int argc, char **argv) {
    printf("common %d %d\n", (int)(tentative[19] = 5), given);
    printf("weak %d %d %d\n", weak_one(), elsewhere == 0, absent == 0);
    int sum = 0;
    for (fn *f = __start_registry; f < __stop_registry; f++) sum = sum * 10 + (*f)();
    printf("registry %d entries, %s\n", (int)(__stop_registry - __start_registry), sum == 12 || sum == 21 || sum > 100 ? "right" : "wrong");
    printf("constructors %s\n", order);
    counter += 2; zeros[99] = 3;
    printf("threads %d %ld %d %d\n", counter, mine, zeros[0], zeros[99]);
    printf("chosen %d %d %s\n", choose(20), chosen(20), chosen == choose ? "same address" : "other address");
    printf("table %d, b %d\n", use_table(), from_b(6));
    printf("limits %d\n", __executable_start < etext && etext <= edata && edata <= end && (char *)&tentative[0] < end && (uintptr_t)words % 8 == 0);
    char text[32];
    snprintf(text, sizeof text, "%s-%s", words[0], strrchr("x/y/beta", '/') + 1);
    printf("%s %d\n", text, (int)strlen(text));
    exit(argc > 5);
}
