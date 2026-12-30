// Addresses and pointers in the initial values of static variables
#include <stdio.h>
#include <stddef.h>
#include <string.h>
static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

struct b { int a; char b; };
struct p { int a; char b; } __attribute__((packed));
struct d { struct p f; char c; };
static const struct d k = { { 4, 3 }, 5 };
const struct b *p1 = &(*(const struct b *)&k.f), *p2 = (const struct b *)&k.f, *p3 = &*(const struct b *)&k;
const char *p4 = &(*(const struct b *)&k.f).b, *p5 = &((const struct b *)&k)->b, *p6 = &(*&k).c, *p7 = &(*(struct b *)((char *)&k + 0)).b;
const char *p8 = (const char *)&k + 4, *p9 = (const char *)&((const struct b *)((char *)&k + 4))->b;

struct node { int a; struct node *next; char name[8]; int m[3][4]; };
static struct node one, two = { 1, &one, "two" }, *list[] = { &one, &two, 0 }, **last = &list[2] - 1, *all[2] = { (&two), (struct node *)(void *)&one };
static char *s0 = two.name, *s1 = &two.name[2], *s2 = two.name + 1, *s3 = &*two.name, *s4 = 1 ? two.name + 2 : 0;
static int *m0 = &two.m[1][2], *m1 = two.m[2] + 1, *m2 = *two.m + 3, *m3 = &(&two)->m[2][3], (*m4)[4] = two.m + 1, *m5 = (int *)((char *)&two + offsetof(struct node, m)) + 5;
int arr[4] = { 1, 2, 3, 4 }, *a0 = arr + 1, *a1 = &arr[3] - 1, *a2 = arr - 1 + 2, *a3 = &arr[sizeof(int) - 1], *a4 = &*(arr + 2);
unsigned long n0 = (unsigned long)&arr[1], n1 = (unsigned long)arr + 8;
extern struct node later; struct node *l0 = &later; int *l1 = &later.m[0][1]; struct node later = { 5, &later };

typedef void (*fn)(void);
static int own(int x) { return x + 1; }
static int after(int);
static struct row { const char *n; fn f, g; } rows[] = { { "a", (fn)strlen, 0 }, { "b", (fn)own, (fn)0 }, { "c", (fn)&own, (void *)0 }, { "d", (fn)*own, (fn)(void *)after } };
static int (*const calls[2])(int) = { after, own };
static int after(int x) { return x * 3; }
long off = (long)&((struct node *)0)->name;
int size0 = sizeof one.m, size1 = sizeof(arr) / sizeof *arr, size2 = sizeof two.name + sizeof (&one)->m[0];

// Operands of sizeof are not values
static char letter = 1, letters[3];
static struct { int *p; } in_struct;
static unsigned long sizes[] = { sizeof +letters[0], sizeof -letters[0] * 2, sizeof letter++, sizeof ~letter, sizeof !letter, sizeof -(char)letter,
    sizeof (letter) + 1, sizeof *in_struct.p++, sizeof (in_struct).p, sizeof -(long)(letter) + 1, sizeof letters / sizeof letters[0], sizeof(-letter) };
static const unsigned long right_sizes[] = { 4, 8, 1, 4, 4, 4, 2, 4, 8, 9, 3, 4 };

// Differences of addresses, also as in the offsetof of some C libraries
struct part { int a; char c[5]; struct { long q; int z[4]; } s; } part, parts[4];
#define OFF(type, member) ((size_t)((char *)&(((type *)0)->member) - (char *)0))
static long diffs[] = { &arr[3] - &arr[1], (char *)&arr[3] - (char *)arr, (arr + 2) - arr, (char *)&part.s - (char *)&part, ((char *)&((struct part *)0)->s.z[2] - (char *)0) / 4,
    OFF(struct part, s), OFF(struct part, c[2]) * 2 + 1, &parts[3] - parts, &parts[1].s.z[3] - &parts[0].s.z[1], -(&arr[3] - arr), sizeof(int) - (arr + 1 - arr), &arr[0] - &arr[2] < 0 ? 5 : 6 };
static const long right_diffs[] = { 2, 12, 2, 16, 8, 16, 13, 3, 12, -3, 3, 5 };
static char by_offset[OFF(struct part, s.z[1])];
enum { E_OFF = (int)OFF(struct part, s), E_DIFF = &((struct part *)0)->s.z[3] - &((struct part *)0)->s.z[0] };
static int by_enum[E_DIFF] = { [(char *)&((struct part *)0)->a - (char *)0] = 7 }, *moved = arr + (&arr[3] - &arr[1]);
struct bits { int low : (char *)&part.c - (char *)&part; };
_Static_assert(OFF(struct part, s) == __builtin_offsetof(struct part, s), "offsets");

int main(void) {
    static int *inner = &arr[2], *own_static[2] = { &arr[0], arr + 3 };
    static struct node local, *to_local = &local; static int *in_local = &((struct node *)&local)->m[1][1];
    CHECK((void *)p1 == &k && (void *)p2 == &k && (void *)p3 == &k);
    CHECK(p4 == (char *)&k + 4 && p5 == p4 && p6 == (char *)&k + 5 && p7 == p4 && p8 == p4 && p9 == (char *)&k + 8);
    CHECK(list[1]->next == &one && *last == &two && all[0] == &two && all[1] == &one);
    CHECK(s0 == two.name && s1 == s0 + 2 && s2 == s0 + 1 && s3 == s0 && s4 == s1 && !strcmp(s2, "wo"));
    CHECK(m0 == &two.m[1][2] && m1 == &two.m[2][1] && m2 == &two.m[0][3] && m3 == &two.m[2][3] && m4 == &two.m[1] && m5 == &two.m[1][1]);
    CHECK(*a0 == 2 && *a1 == 3 && *a2 == 2 && *a3 == 4 && *a4 == 3 && *(int *)n0 == 2 && *(int *)n1 == 3);
    CHECK(l0->a == 5 && l1 == &later.m[0][1] && later.next == l0);
    CHECK(rows[0].f == (fn)strlen && rows[1].f == (fn)own && rows[2].f == (fn)own && rows[3].f == (fn)own && rows[3].g == (fn)after && calls[0](5) == 15 && calls[1](5) == 6);
    CHECK(off == offsetof(struct node, name) && size0 == 48 && size1 == 4 && size2 == 24);
    CHECK(*inner == 3 && *own_static[1] == 4 && to_local == &local && in_local == &local.m[1][1]);
    CHECK(!memcmp(sizes, right_sizes, sizeof sizes));
    CHECK(!memcmp(diffs, right_diffs, sizeof diffs));
    static long inside = (char *)&arr[2] - (char *)&arr[1];
    int seen = 0;
    switch (16) { case OFF(struct part, s): seen = 1; }
    struct bits low = { 7 };
    CHECK(sizeof by_offset == 28 && E_OFF == 16 && E_DIFF == 3 && sizeof by_enum == 12 && by_enum[0] == 7 && moved == arr + 2 && inside == 4 && seen && low.low == 7);
    puts(failures ? "static_address: failed" : "static_address: passed");
    return failures != 0;
}
