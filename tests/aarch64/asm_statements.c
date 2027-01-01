// asm statements for AArch64: operands, constraints, modifiers, clobbers, flags, labels, and asm outside of functions.
// It includes nothing, so that gpucc makes the same object file of it on every system (scripts/smoke.sh).
int printf(const char*, ...), fflush(void*), strcmp(const char*, const char*);
void* memcpy(void*, const void*, unsigned long);

static int failed, checks;
static void check(int ok, int line) { checks++; if (!ok) { failed++; printf("line %d is wrong\n", line); } }
#define CHECK(x) check((x) != 0, __LINE__)

typedef unsigned long u64;
typedef unsigned int u32;

// ---- Registers and their names ----
static void registers(void) {
    u64 a = 40, b = 2, c;
    __asm__("add %0, %1, %2" : "=r"(c) : "r"(a), "r"(b));
    CHECK(c == 42);
    u32 w = 0xFFFFFFFF, w2;
    __asm__("add %w0, %w1, #1" : "=r"(w2) : "r"(w));
    CHECK(w2 == 0);
    __asm__("sub %x[out], %x[left], %x[right]" : [out] "=r"(c) : [left] "r"(a), [right] "r"(b));
    CHECK(c == 38);
    __asm__("mul %0, %0, %1" : "+r"(a) : "r"(b));
    CHECK(a == 80);
    __asm__("add %0, %0, #5" : "=r"(c) : "0"(a));
    CHECK(c == 85);
    signed char sc = -3;
    short sh = -300;
    __asm__("sxtb %w0, %w0\n\tsxth %w1, %w1\n\tadd %w0, %w0, %w1" : "+r"(sc), "+r"(sh));
    CHECK(sc == (signed char)(-303));
    u64 first, second;
    __asm__("mov %0, #1\n\tadd %1, %2, %0" : "=&r"(first), "=r"(second) : "r"(a));
    CHECK(first == 1 && second == 81);
    char* p = (char*)&a;
    char* q;
    __asm__("add %0, %1, 3" : "=r"(q) : "r"(p));
    CHECK(q == p + 3);
}

// ---- Numbers ----
enum { THIRTY = 30 };
static void numbers(void) {
    u64 a = 100, r;
    __asm__("add %0, %1, %2" : "=r"(r) : "r"(a), "I"(4095));       CHECK(r == 4195);
    __asm__("add %0, %1, %2" : "=r"(r) : "r"(a), "Ir"(5000));      CHECK(r == 5100);
    __asm__("add %0, %1, %2" : "=r"(r) : "r"(a), "Ir"(8192));      CHECK(r == 8292);
    __asm__("sub %0, %1, #%n2" : "=r"(r) : "r"(a), "J"(-7));       CHECK(r == 93);
    __asm__("and %0, %1, %2" : "=r"(r) : "r"(a), "L"(0xF0));       CHECK(r == 0x60);
    __asm__("and %0, %1, %2" : "=r"(r) : "r"(a), "Lr"(0x65));      CHECK(r == 0x64);
    __asm__("orr %w0, %w1, %w2" : "=r"(r) : "r"(a), "Kr"(1));      CHECK((u32)r == 101);
    __asm__("mov %w0, %2\n\tadd %0, %0, %1" : "=&r"(r) : "r"(a), "M"(0xFFFF0000));  CHECK(r == 0xFFFF0064);
    __asm__("mov %0, %1" : "=r"(r) : "N"(-2L));                    CHECK(r == (u64)-2);
    __asm__("lsl %0, %1, #%c2" : "=r"(r) : "r"(a), "i"(THIRTY + sizeof(int)));  CHECK(r == 100ull << 34);
    u64 m[2] = {7, 7};
    __asm__("str %x1, [%0]" : : "r"(&m[1]), "rZ"(0) : "memory");   CHECK(m[0] == 7 && m[1] == 0);
    __asm__("str %w1, %0" : "=m"(*(u32*)m) : "rZ"(0));             CHECK((u32)m[0] == 0);
    __asm__("str %x1, %0" : "=Q"(m[1]) : "rZ"(a));                 CHECK(m[1] == 100);
}

// ---- Memory ----
struct pair { u64 a, b; };
#ifdef __clang__   // which does not know Ump
#define PAIR "m"
#define LOW "w"
#else
#define PAIR "Ump"
#define LOW "x"
#endif
static void memory(void) {
    u64 x = 5, old;
    __asm__("ldr %0, %1" : "=r"(old) : "m"(x));                    CHECK(old == 5);
    __asm__("str %1, %0" : "=m"(x) : "r"(old + 1));                CHECK(x == 6);
    u32 failed_to_store;
    u64 sum;
    __asm__("1:\tldxr %0, %2\n\tadd %0, %0, %3\n\tstxr %w1, %0, %2\n\tcbnz %w1, 1b" : "=&r"(sum), "=&r"(failed_to_store), "+Q"(x) : "r"(10ull) : "memory");
    CHECK(x == 16 && sum == 16 && failed_to_store == 0);
    struct pair p = {1, 2}, q;
    u64 t1, t2;
    __asm__("ldp %0, %1, %3\n\tstp %1, %0, %2" : "=&r"(t1), "=&r"(t2), "=" PAIR(q) : PAIR(p));
    CHECK(q.a == 2 && q.b == 1);
    unsigned char bytes[4] = {1, 2, 3, 4};
    unsigned char* at = bytes;
    __asm__("ldrb %w0, [%1, 2]\n\tstrb %w0, [%1], 1" : "=&r"(t1), "+r"(at) : : "memory");
    CHECK(bytes[0] == 3 && at == bytes + 1);
    __asm__ volatile("prfm pldl1keep, %a0" : : "p"(bytes));
}

// ---- Floating-point numbers and vectors ----
static void vectors(void) {
    double d = 2.25, r;
    float f = 9, g;
    __asm__("fsqrt %d0, %d1" : "=w"(r) : "w"(d));                  CHECK(r == 1.5);
    __asm__("fsqrt %s0, %s1" : "=w"(g) : "w"(f));                  CHECK(g == 3);
    __asm__("fadd %d0, %d0, %d1" : "+w"(r) : "w"(d));              CHECK(r == 3.75);
    long n;
    __asm__("fcvtzs %0, %d1" : "=r"(n) : "w"(r));                  CHECK(n == 3);
    unsigned bits;
    __asm__("cnt %0.8b, %0.8b\n\taddv %b0, %0.8b\n\tfmov %w1, %s0" : "+w"(d), "=r"(bits));
    CHECK(bits == 2);  // 2.25 = 0x4002000000000000
    unsigned char a[16], b[16];
    for (int i = 0; i < 16; i++) a[i] = (unsigned char)(i * 3);
    __asm__("ld1 {v0.16b}, [%0]\n\tmovi v9.16b, #1\n\tadd v0.16b, v0.16b, v9.16b\n\trev64 v20.16b, v0.16b\n\tst1 {v20.16b}, [%1]" : : "r"(a), "r"(b) : "v0", "v9", "v20", "memory");
    int ok = 1;
    for (int i = 0; i < 16; i++) ok &= b[i] == (unsigned char)((i ^ 7) * 3 + 1);
    CHECK(ok);
    __asm__("fmov d31, #2.0\n\tfmul %d0, %d0, d31" : "+" LOW(r) : : "d31");  CHECK(r == 7.5);
    register double v8 __asm__("d8") = 1.25;
    __asm__("fadd d8, d8, d8" : "+w"(v8));                         CHECK(v8 == 2.5);
    u64 integer = 0x0102030405060708;
    __asm__("rev64 %0.8b, %0.8b" : "+w"(integer));                 CHECK(integer == 0x0807060504030201);
}

// ---- Registers that the program chooses, and those that a function must keep ----
static long system_call(long number, long a, long b, long c) {
    register long x8 __asm__("x8") = number;
    register long x0 __asm__("x0") = a;
    register long x1 __asm__("x1") = b;
    register long x2 __asm__("x2") = c;
    __asm__ volatile("svc #0" : "=r"(x0) : "r"(x8), "0"(x0), "r"(x1), "r"(x2) : "memory", "cc");
    return x0;
}
__attribute__((noinline)) static void destroys_everything(void) {
    __asm__ volatile("mov x19, 1\n\tmov x20, 2\n\tmov x21, 3\n\tmov x22, 4\n\tmov x23, 5\n\tmov x24, 6\n\tmov x25, 7\n\tmov x26, 8\n\tmov x27, 9\n\tmov x28, 10\n\t"
                     "fmov d8, 1.0\n\tfmov d9, 1.0\n\tfmov d10, 1.0\n\tfmov d11, 1.0\n\tfmov d12, 1.0\n\tfmov d13, 1.0\n\tfmov d14, 1.0\n\tfmov d15, 1.0\n\tmov x30, 0"
                     : : : "x19", "x20", "x21", "x22", "x23", "x24", "x25", "x26", "x27", "x28", "x30", "v8", "v9", "v10", "v11", "v12", "v13", "v14", "v15");
}
static void kept(void) {
    static const char text[] = "written by a system call\n";
    CHECK(system_call(64, 1, (long)"", 0) == 0);
    CHECK(system_call(64, 1, (long)text, sizeof text - 1) == sizeof text - 1);
    CHECK(system_call(64, -1, (long)text, 1) == -9);
    u64 kept[18];
    __asm__ volatile("mov x19, 119\n\tmov x24, 124\n\tmov x28, 128\n\tfmov d8, #8.0\n\tfmov d15, #15.0\n\tbl %1\n\t"
                     "stp x19, x24, [%0]\n\tstr x28, [%0, 16]\n\tstp d8, d15, [%0, 24]"
                     : : "r"(kept), "S"(destroys_everything)
                     : "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x19", "x24", "x28", "x30", "v8", "v15", "cc", "memory");
    double two[2];
    memcpy(two, kept + 3, 16);
    CHECK(kept[0] == 119 && kept[1] == 124 && kept[2] == 128 && two[0] == 8 && two[1] == 15);
}
// x16 and x17 too, in a function whose variables are far from its frame pointer
__attribute__((noinline)) static u64 far_away(u64 n) {
    volatile char large[70000];
    large[n] = 1;
    register u64 a __asm__("x16") = n + 1;
    register u64 b __asm__("x17") = n + 2;
    register u64 c __asm__("x9") = n + 3;
    int zero;
    __asm__("add x16, x16, x17\n\tadd x17, x16, x9\n\tadd x9, x9, 1\n\tcmp x9, 0" : "+r"(a), "+r"(b), "+r"(c), "=@cceq"(zero));
    return a * 10000 + b * 100 + c + large[n] + zero * 1000000;
}

// ---- Flags and labels ----
static void flags(void) {
    int eq, ne, lo, hs, lt, ge, hi, mi;
    long a = -1, b = 1;
    __asm__("cmp %8, %9" : "=@cceq"(eq), "=@ccne"(ne), "=@cclo"(lo), "=@cccs"(hs), "=@cclt"(lt), "=@ccge"(ge), "=@cchi"(hi), "=@ccmi"(mi) : "r"(a), "r"(b));
    CHECK(!eq && ne && !lo && hs && lt && !ge && hi && mi);
    u64 sum;
    _Bool carry, overflow;
    __asm__("adds %0, %3, %4" : "=r"(sum), "=@cccs"(carry), "=@ccvs"(overflow) : "r"(~0ull), "r"(1ull));
    CHECK(sum == 0 && carry && !overflow);
}
static int jumps(int x) {
    __asm__ goto("cbz %w0, %l[zero]\n\ttbnz %w0, #0, %l2" : : "r"(x), "i"(1) : "cc" : odd, zero);
    return 2;
odd:
    return 1;
zero:
    return 0;
}
// Who jumps out finds the outputs stored, and the registers that a function has to keep as they were.
__attribute__((noinline, used)) int jumps_out(int a, int b) {
    __asm__ goto("mov x19, 5\n\tmov x27, 5\n\tfmov d9, 1.0\n\tadd %w0, %w0, 10\n\tcbz %w1, %l[out]\n\tadd %w0, %w0, 1" : "+r"(a) : "r"(b) : "x19", "x27", "d9" : out);
    return a * 2;
out:
    return a + 100;
}
static long kept_by_jumps(int b) {
    long r;
    __asm__ volatile("mov x19, 77\n\tmov x27, 2\n\tfmov d9, 3.0\n\tmov w1, %w1\n\tmov w0, 3\n\tbl jumps_out\n\tmov x1, 1000\n\tmul x0, x0, x1\n\tadd x0, x0, x19\n\tadd x0, x0, x27\n\tfcvtzs x1, d9\n\tadd %0, x0, x1"
                     : "=r"(r) : "r"(b) : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x19", "x27", "x30", "d9", "memory", "cc");
    return r;
}
static int loops(int n) {
    int sum = 0;
    for (int i = 0; i < n; i++) {
        __asm__ goto("tbz %w0, #1, %l1" : : "r"(i) : : skip);
        sum += i;
        skip:;
    }
    return sum;
}

// ---- Outside of functions ----
__asm__(".text\n"
        "\t.globl twice_and_one\n"
        "\t.type twice_and_one, %function\n"
        "twice_and_one:\n"
        "\tlsl x0, x0, 1       // a comment\n"
        "\tadrp x1, one\n"
        "\tldr x1, [x1, :lo12:one]\n"
        "\tadd x0, x0, x1; ret\n"
        "\t.size twice_and_one, . - twice_and_one\n"
        "\t.data\n\t.align 3\n"
        "one:\t.xword 1\n"
        "\t.text\n");
long twice_and_one(long);
static int counter = 41;
int shared_counter = 7;
static long answer(void) { return 4200 + counter; }
extern int renamed __asm__("shared_counter");
register u64 stack_pointer __asm__("sp");
typedef struct { const char* file; int line; } note;

static void names(void) {
    CHECK(twice_and_one(20) == 41);
    long* p;
    __asm__("adrp %0, %1\n\tadd %0, %0, :lo12:%1" : "=r"(p) : "S"(&counter));
    CHECK(*(int*)p == 41);
    __asm__("adrp %0, :got:shared_counter\n\tldr %0, [%0, :got_lo12:shared_counter]" : "=r"(p));
    CHECK(*(int*)p == 7 && renamed == 7);
    long r;
    __asm__("str x30, [sp, -16]!\n\tbl %c1\n\tldr x30, [sp], 16\n\tmov %0, x0" : "=r"(r) : "i"(answer)
            : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x30", "memory", "cc",
              "v0", "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v16", "v17", "v18", "v19", "v20", "v21", "v22", "v23", "v24", "v25", "v26", "v27", "v28", "v29", "v30", "v31");
    CHECK(r == 4241);
    // A table that several statements fill, in a section of its own
    for (int i = 0; i < 2; i++) __asm__ volatile(".pushsection notes, \"a\"\n\t.align 3\n\t.xword %c0\n\t.word %c1, 0\n\t.popsection" : : "i"("a file"), "i"(__LINE__));
    __asm__ volatile(".pushsection notes, \"a\"\n\t.align 3\n\t.xword %c0\n\t.word %c1, 0\n\t.popsection" : : "i"("another"), "i"(5));
    extern const note __start_notes[], __stop_notes[];
    CHECK(__stop_notes - __start_notes >= 2 && !strcmp(__start_notes[0].file, "a file") && !strcmp(__stop_notes[-1].file, "another") && __stop_notes[-1].line == 5);
    u64 sp, same = stack_pointer;
    __asm__("mov %0, sp" : "=r"(sp));
    CHECK(sp == same && (sp & 15) == 0);
    __asm__("ldr %0, =0x123456789abcdef0\n\tb 1f\n\t.ltorg\n1:" : "=r"(r));
    CHECK(r == 0x123456789abcdef0);
}
static __thread int per_thread = 12;
static void threads(void) {
    int* p;
    __asm__("mrs %0, tpidr_el0\n\tadd %0, %0, :tprel_hi12:per_thread\n\tadd %0, %0, :tprel_lo12_nc:per_thread" : "=r"(p));
    CHECK(p == &per_thread && *p == 12);
}
__attribute__((weak)) int replaced(void) { __asm__ volatile("nop"); return 3; }
extern int second_name(void) __attribute__((alias("replaced")));

#define rotate(x, by) ({ u32 r_; __asm__("ror %w0, %w1, %2" : "=r"(r_) : "r"(x), "I"(by)); r_; })
static int many(int a, int b, int c, int d, int e, int f, int g, int h) {
    int r;
    __asm__("add %w0, %w1, %w2\n\tadd %w0, %w0, %w3\n\tadd %w0, %w0, %w4\n\tadd %w0, %w0, %w5\n\tadd %w0, %w0, %w6\n\tadd %w0, %w0, %w7\n\tadd %w0, %w0, %w8\n\t"
            "add %w0, %w0, %w9\n\tadd %w0, %w0, %w10\n\tadd %w0, %w0, %w11" : "=&r"(r) : "r"(a), "r"(b), "r"(c), "r"(d), "r"(e), "r"(f), "r"(g), "r"(h), "r"(a), "r"(100), "r"(1000));
    return r;
}

int main(void) {
    registers();
    numbers();
    memory();
    vectors();
    fflush(0);
    kept();
    CHECK(far_away(5) == 13 * 10000 + 21 * 100 + 9 + 1);
    flags();
    CHECK(jumps(0) == 0 && jumps(7) == 1 && jumps(8) == 2);
    CHECK(loops(8) == 2 + 3 + 6 + 7);
    CHECK(kept_by_jumps(1) == 28082 && kept_by_jumps(0) == 113082);
    names();
    threads();
    CHECK(replaced() == 3 && second_name() == 3);
    CHECK(rotate(1, 4) == 0x10000000 && rotate(0x12345678, 8) == 0x78123456);
    CHECK(many(1, 2, 3, 4, 5, 6, 7, 8) == 36 + 1 + 1100);
    printf("%d checks, %d failed\n", checks, failed);
    return failed != 0;
}
