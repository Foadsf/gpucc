// Thread-local variables. Compiled twice into one program: with -DOTHER, the part that defines what the first part
// only declares.
#ifdef OTHER
__thread int shared_a = 11;
_Thread_local double shared_z[4];
__thread struct { char c; long l; const char *s; } shared_s = {'q', -5, "text"};
int *address_of_shared_a(void) { return &shared_a; }
#else
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

static int bad, checks;
#define CHECK(e) do { __sync_fetch_and_add(&checks, 1); if (!(e)) { __sync_fetch_and_add(&bad, 1); printf("FAIL line %d: %s\n", __LINE__, #e); } } while (0)

extern __thread int shared_a;
extern _Thread_local double shared_z[4];
extern __thread struct { char c; long l; const char *s; } shared_s;
int *address_of_shared_a(void);
static __thread int a = 5, zero;
__thread long numbers[5] = {1, 2, 3};
static __thread char name[16] = "start";
static __thread int *pointer;
const __thread int fixed = 77;
static __thread struct { int x; struct { short y[3]; } in; } nested = {1, {{2, 3, 4}}};
__thread _Alignas(64) int aligned_int = 9;
int plain = 1;

static int next(void) { static __thread int n = 100; static __thread int from_zero; from_zero += 2; return n++ + from_zero; }
static int by_index(int i) { return (int)numbers[i] + nested.in.y[i]; }

static void *work(void *arg) {
    int id = (int)(long)arg;
    CHECK(a == 5 && zero == 0 && pointer == 0 && aligned_int == 9 && fixed == 77); CHECK(!strcmp(name, "start")); CHECK(numbers[2] == 3 && numbers[4] == 0); CHECK(shared_a == 11 && shared_z[3] == 0);
    CHECK(shared_s.l == -5 && !strcmp(shared_s.s, "text")); CHECK(((unsigned long)&aligned_int & 63) == 0); CHECK(address_of_shared_a() == &shared_a);
    CHECK(next() == 102); CHECK(next() == 105);
    for (int i = 0; i < 20000; i++) { a += id; zero++; numbers[i % 5] += id; shared_a -= id; shared_z[i & 3] += 0.5; nested.in.y[1]++; ++*(&zero); pointer = &zero; (*pointer)--; errno = id; shared_s.c = (char)id; if (errno != id) CHECK(0); }
    CHECK(a == 5 + 20000 * id); CHECK(zero == 20000); CHECK(by_index(2) == 3 + 4000 * id + 4); CHECK(shared_a == 11 - 20000 * id); CHECK(shared_z[1] == 2500); CHECK(nested.in.y[1] == (short)(3 + 20000)); CHECK(shared_s.c == id); CHECK(nested.x == 1);
    name[0] = 'A' + id; CHECK(name[0] == 'A' + id && !strcmp(name + 1, "tart")); __sync_fetch_and_add(&plain, 1);
    return &a;
}

int main(void) {
    pthread_t t[6]; void *where[6];
    for (long i = 0; i < 6; i++) CHECK(!pthread_create(&t[i], 0, work, (void *)(i + 1)));
    for (int i = 0; i < 6; i++) pthread_join(t[i], &where[i]);
    CHECK(where[0] != (void *)&a); CHECK(a == 5 && zero == 0 && shared_a == 11 && shared_z[1] == 0); CHECK(plain == 7);
    work((void *)7L); CHECK(a == 5 + 140000 && plain == 8); CHECK(sizeof name == 16);
    printf("tls: %d checks, %d failed\n", checks, bad);
    return bad != 0;
}
#endif
