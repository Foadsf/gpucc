// The functions of functions.s, and the words of instructions.s.
#include <stdio.h>
#include <string.h>

long sum(const long*, long), call_back(long (*)(long), long), constant(void), tail(long);
const char* text_of(int);
int next_id(void), pick(int), counted(void);
long (*sections_ok(void))(long);
extern const long numbers[4];
extern const unsigned instructions[], instructions_end[], expected[];

long from_c(long x) { return x * 3; }
static long square(long x) { return x * x; }

static int failed;
static void check(int ok, const char* what) { if (!ok) { printf("wrong: %s\n", what); failed = 1; } }
#define CHECK(x) check((x) != 0, #x)

int main(void) {
    CHECK(sum(numbers, 4) == 254 && sum(numbers, 0) == 0);
    CHECK(!strcmp(text_of(0), "zero") && !strcmp(text_of(1), "one; // no comment") && !strcmp(text_of(2), "two"));
    CHECK(next_id() == 110);
    CHECK(next_id() == 120);
    CHECK(pick(2) == 11 && pick(3) == 22);
    CHECK(constant() == 0x1122334455667788 + 120 + 0x10000);
    CHECK(call_back(square, 7) == 49 + 21 && tail(5) == 15);
    CHECK(counted() == 1);
    CHECK(counted() == 2);
    CHECK(sections_ok() == from_c);
    const long n = instructions_end - instructions;
    for (long i = 0; i < n; i++)
        if (instructions[i] != expected[i]) { printf("instruction %ld, line %ld of instructions.s: %08x, not %08x\n", i, i + 5, instructions[i], expected[i]); failed = 1; }
    printf("%ld instructions, %s\n", n, failed ? "FAILED" : "all right");
    return failed;
}
