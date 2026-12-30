// Correct code in unusual forms. The syntax checker must accept all of it.
typedef int number;
typedef struct pair { int a, b; } pair;
typedef int (*binary)(int, int);
typedef unsigned long size;
extern int printf(const char*, ...);

;
static int long unsigned long mixed = 1UL;
int const volatile static order = 3;
number typedef same_number;
struct empty {};
struct bits { unsigned x : 3, : 2, y : 4; int : 0; unsigned char z; };
struct tail { int n; union { int i; float f; }; struct { int p, q; } in[2]; int more[]; };
#pragma pack(push, 1)
struct packed { char c; int i; };
#pragma pack(pop)
struct nested { struct inner { int v; } one, *two; enum color { RED, GREEN = 5, BLUE, } c; };
enum { LAST = BLUE + 1 };
union both { int i; char c[4]; } __attribute__((aligned(8)));
struct __attribute__((packed)) small { char c; int i; };
_Static_assert(sizeof(struct small) == 5, "packed");
int table[] = { 1, 2, [4] = 5, [6 ... 8] = 7, };
pair pairs[2] = { { .a = 1, .b = 2 }, { .b = 4, .a = 3 } };
struct tail filled = { .n = 1, .i = 2, .in[1].q = 9, .in = { [0] = { 5, 6 } } };
int old_index[3] = { [1] 8 };
char text[] = "ab" "cd";
char letters[2][3] = { "ab", { 'c', 'd' } };
int *(*pointers[3])(int, char*), scalar = 4;
int (*(*returns_pointer(int x))(void))[3];
extern int hidden __asm__("scalar");
static int add(int a, int b) { return a + b; }
binary operations[2] = { add, &add };
int sized = sizeof(int[3]) + sizeof(pair) * 2 + sizeof table[0] + _Alignof(double);
size far = (size)&((pair*)0)->b;
double real = 1.5e3 + .5 + 2. + 0x1p4 + 1e-2f;
long whole = 0x1F + 017 + 0b101 + 10ull + 3LU;
__extension__ typedef long long wide;
__attribute__((unused)) static inline int marked(void) { return 1; }
_Noreturn void stop(void);
_Thread_local int per_thread = 2;
_Alignas(16) int aligned_one = 1;
int unnamed(int, char*, int[], int (*)(int), number, ...);
int takes(int number), after(number x);
int void_list(void), empty_list();

int classic(a, b, p) int a, b; char* p; { return a * b + (p != 0); }
main_helper() { return 7; }
static int with_array(int n, int m[const n], int k[static 1], int r[restrict]) { return m[0] + k[0] + r[0]; }
static int with_function(int f(int, int)) { return f(1, 2); }
static int hides(int number) { return number * 2; }

static int statements(int n) {
    int sum = 0;
    ;
    for (int i = 0, *p = &i; i < n; i++) sum += *p;
    for (;;) break;
    while (n > 0) { if (n & 1) sum++; else if (n == 2) sum += 2; else { sum += 3; } n--; }
    do sum++; while (sum < 0);
    switch (sum) case 1: sum = 2;
    switch (n) {
        int unused;
        case 0: case 7: sum++;
        case 1 ... 5: sum++; break;
        default: ;
    }
    goto end;
inside: __attribute__((unused));
    sum = 0;
end:
    { typedef char number; number c = 1; sum += sizeof(number) + c; }
    { int number = 3; sum += number * 2; (number); }
    { number number = 4; sum += number; }
    __asm__ volatile ("" : "+r"(sum) : : "memory");
    __asm__("");
    asm("" : [out] "=r"(sum) : [in] "0"(sum));
    return sum;
}

static int expressions(int n) {
    pair p = { 1, 2 }, *q = &p;
    int v[3] = { 1, 2, 3 }, (*w)[3] = &v;
    int m[n + 1];
    m[n] = 1;
    n = n ? : 5;
    n += n > 3 ? 1, 2 : 3;
    n += ({ int t = n; t++; t; });
    n += (pair){ 3, 4 }.b + ((int[]){ 1, 2 })[1] + sizeof((pair){ 1, 2 }) + sizeof (n) + sizeof -n;
    n += _Generic(n, int: 1, default: 2) + _Generic((char)1, char: 3, int*: 4);
    n += (*q).a + q->b + (*w)[1] + 1[v] + -+n + !~n + - -n;
    n += __builtin_offsetof(struct tail, in[1].q) + __builtin_types_compatible_p(int, number);
    n += __builtin_choose_expr(1, 2, 3) + __builtin_expect(n, 1);
    __typeof__(n) copy = n; __typeof__(int*) at = &copy; __auto_type guess = copy;
    n = copy = *at, n <<= 1, n ^= guess;
    n += (number)n + (number)(n) + (number)-n + (int)sizeof(number*) + (int)(sizeof(int)) - (int)*&n;
    (void)n, (void)0;
    __extension__ n++;
    return n + operations[1](1, 2) + (*operations[0])(1, 2) + (n, 3);
}

int main(void) {
    int one = 1;
    int sum = statements(5) + (expressions(3) != 0) + with_array(1, &one, &one, &one) + with_function(add) + hides(2);
    sum += marked() + classic(2, 3, 0) + main_helper() + per_thread + aligned_one + old_index[1] + letters[1][1] + table[7];
    if (filled.in[0].q != 6 || pairs[1].b != 4 || LAST != 7 || sizeof(struct packed) != 5 || mixed != 1 || whole != 0x1F + 017 + 5 + 13) return 1;
    printf("syntax: passed\n");
    return sum == 0;
}
