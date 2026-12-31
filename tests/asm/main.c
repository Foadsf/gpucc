// Uses what sections.s and instructions.s define.
#include <pthread.h>
#include <stdio.h>
#include <string.h>
static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)
long sum3(long, long, long), other_name(long, long, long), through_table(int), weak_one(void);
int far_jumps(int), calls(void), next_of_thread(void);
extern const char text[];
extern const long text_size;
extern struct { signed char b[4]; short s[2]; int i[3]; long q[2]; float f; double d; } __attribute__((packed)) numbers;
extern long (*pointer)(long, long, long);
extern int room[12];
extern long shared_room[8];
extern __thread int per_thread;
void *copy(void*, const void*, size_t), *fill(void*, int, size_t);
void vectors(const float*, const float*, double*), x87(double*);
long bits_of(unsigned long), high(unsigned long, unsigned long);
size_t strings(const char*);
int from_c(int v) { return v * 2; }
__asm__(".text\n.globl at_top\nat_top: mov top_value(%rip), %eax\n ret\n.section .rodata\ntop_value: .long 1234\n.text\n");
int at_top(void);
static void* thread(void* p) { next_of_thread(); *(int*)p = next_of_thread() * 10 + per_thread; return 0; }
int main(void) {
    CHECK(sum3(1, 2, 3) == 6 && other_name(1, 2, 3) == 6 && pointer == sum3 && far_jumps(0) == 103 && far_jumps(1) == 3);
    CHECK(through_table(0) == 'a' && through_table(1) == 'b' && through_table(2) == 19 && through_table(3) == 0x123456789abcdef0);
    CHECK(strcmp(text, "one\t\"two\" AB;#/* no comment */") == 0 && text_size == (long)((strlen(text) + 1 + ((size_t)text & 7) + 7 & ~7ul) - ((size_t)text & 7)));
    CHECK(numbers.b[0] == 1 && numbers.b[1] == -1 && numbers.b[2] == 127 && numbers.b[3] == 'x' && numbers.s[0] == 0x1234 && numbers.s[1] == -2);
    CHECK(numbers.i[0] == 7 && numbers.i[1] == -1 && numbers.i[2] == 1 && numbers.q[0] == 0x1122334455667788 && numbers.q[1] == (long)&numbers + 4 && numbers.f == 1.5f && numbers.d == -2.25);
    CHECK(room[1] == 77 && room[0] == 0 && ((size_t)room & 15) == 0 && shared_room[1] == 11 && ((size_t)shared_room & 31) == 0 && weak_one() == 1 && calls() == 84);
    pthread_t t;
    int in_thread = 0;
    next_of_thread();
    pthread_create(&t, 0, thread, &in_thread);
    pthread_join(t, 0);
    CHECK(in_thread == 22 && next_of_thread() == 2 && per_thread == 2);
    char from[100], to[108];
    for (int i = 0; i < 100; i++) from[i] = (char)(i * 7);
    for (int n = 0; n < 60; n++) for (int o = 0; o < 9; o++) {
        CHECK(fill(to, 'z', sizeof to) == to && copy(to + o, from + 3, n) == to + o && memcmp(to + o, from + 3, n) == 0 && to[o + n] == 'z' && (!o || to[o - 1] == 'z'));
    }
    double r[4], x = -3.3;
    vectors((float[]){2, 3, 4, 5}, (float[]){8, 1, 1, 1}, r);
    x87(&x);
    CHECK(r[0] == 10 && r[1] == 4 && r[2] == 4 && r[3] == 1 && x == 8);
    CHECK(high(~0ul, 10) == 3 && strings("twelve chars") == 12 && strings("") == 0 && at_top() == 1234);
    printf("%lx %lx\n", bits_of(0x123450), bits_of(1));
    if (failures) { printf("%d failures\n", failures); return 1; }
    puts("ok: files in assembly language");
    return 0;
}
