// 128-bit integers. The expected values of the tables come from Python's integers.
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

typedef __int128 S;
typedef unsigned __int128 U;
#define W(high, low) ((U)high##ull << 64 | low##ull)

static int failures;
#define CHECK(c) do { if (!(c)) { failures++; printf("line %d: %s\n", __LINE__, #c); } } while (0)

// Each row at run time and as a constant
#define ROWS \
    X(+, U, W(0x0, 0x12c), W(0xffffffffffffffff, 0xfffffffffffffffb), W(0x0, 0x127)) \
    X(+, U, W(0x0, 0x800000000000), W(0x0, 0xf), W(0x0, 0x80000000000f)) \
    X(+, U, W(0x8743fe, 0xb6d4ea65d003d716), W(0x0, 0x1), W(0x8743fe, 0xb6d4ea65d003d717)) \
    X(+, U, W(0x0, 0x80), W(0x0, 0x4000000000000), W(0x0, 0x4000000000080)) \
    X(+, U, W(0x53d08a483a89c91b, 0x8ae0e96fd4cb2577), W(0x0, 0x8d1fe1daff666589), W(0x53d08a483a89c91c, 0x1800cb4ad4318b00)) \
    X(+, S, W(0x0, 0x0), W(0x0, 0x902a174f11fa2ac0), W(0x0, 0x902a174f11fa2ac0)) \
    X(+, S, W(0x22371554c, 0x5e51a3494f13967b), W(0x0, 0xb), W(0x22371554c, 0x5e51a3494f139686)) \
    X(+, S, W(0x0, 0xd), W(0x31d31f33ccb4, 0xff76848fd40643d), W(0x31d31f33ccb4, 0xff76848fd40644a)) \
    X(+, S, W(0xffffffffffffffff, 0xfd56dd587582a487), W(0x0, 0x10), W(0xffffffffffffffff, 0xfd56dd587582a497)) \
    X(+, S, W(0xffffffffffffffff, 0xfffffffffffffffd), W(0x39453, 0x7e7981d03d94796f), W(0x39453, 0x7e7981d03d94796c)) \
    X(-, U, W(0x0, 0x1000000000000), W(0x0, 0x3f5d041a), W(0x0, 0xffffc0a2fbe6)) \
    X(-, U, W(0xffffffffffffffff, 0xfffffffffffffff3), W(0x2000, 0x0), W(0xffffffffffffdfff, 0xfffffffffffffff3)) \
    X(-, U, W(0xffffffffffffffff, 0xfffffffffffffff7), W(0x0, 0x2000000), W(0xffffffffffffffff, 0xfffffffffdfffff7)) \
    X(-, U, W(0x0, 0x150d9b08670fb2d5), W(0x0, 0x1304145212ca3f70), W(0x0, 0x20986b654457365)) \
    X(-, U, W(0x0, 0x4000000000000000), W(0x10000000000000, 0x0), W(0xfff0000000000000, 0x4000000000000000)) \
    X(-, S, W(0x0, 0x400000000), W(0xffffffffffffffff, 0xfffffffffffffff5), W(0x0, 0x40000000b)) \
    X(-, S, W(0xffffffffffffffff, 0xfffffffffffffffc), W(0x0, 0x4000000000000), W(0xffffffffffffffff, 0xfffbfffffffffffc)) \
    X(-, S, W(0x1bea85931a9, 0x53cca0c2282666be), W(0x0, 0x13), W(0x1bea85931a9, 0x53cca0c2282666ab)) \
    X(-, S, W(0x0, 0xe7a28cbdd2df2c20), W(0x0, 0xb869135cede26c2e), W(0x0, 0x2f397960e4fcbff2)) \
    X(-, S, W(0xffffffffffffffff, 0xfffffffffffffffa), W(0x0, 0x40000), W(0xffffffffffffffff, 0xfffffffffffbfffa)) \
    X(*, U, W(0x0, 0x0), W(0xffffffffffffffff, 0xfffffffffffffff5), W(0x0, 0x0)) \
    X(*, U, W(0x0, 0x200000000), W(0x0, 0x859dcac8b0f), W(0x10b3, 0xb959161e00000000)) \
    X(*, U, W(0x0, 0x800000000), W(0x0, 0x112c65c7e), W(0x8, 0x9632e3f000000000)) \
    X(*, U, W(0x0, 0xc), W(0x0, 0x128ae84affd5e6d8), W(0x0, 0xde82e383fe06d220)) \
    X(*, U, W(0x40000000, 0x0), W(0xffffffffd445fd77, 0xae1320c04affc54), W(0x12bff1500000000, 0x0)) \
    X(*, S, W(0x0, 0x7928c6a1af65b9a4), W(0x770cecd254706, 0x50fff641cdba1917), W(0x33c353003107de58, 0x1c9142dce66cb1bc)) \
    X(*, S, W(0x200000000, 0x0), W(0x0, 0x8), W(0x1000000000, 0x0)) \
    X(*, S, W(0x0, 0x5484b3dbba6bc77c), W(0xffffffffffffffff, 0xfffffffffffffbac), W(0xfffffffffffffe92, 0x31a58cfd25849b50)) \
    X(*, S, W(0x0, 0x8), W(0x0, 0x6), W(0x0, 0x30)) \
    X(*, S, W(0x1000000000000000, 0x0), W(0x0, 0x9c9c2d91ad9a6296), W(0x6000000000000000, 0x0)) \
    X(/, U, W(0xffffffffffffffff, 0xffffffffffffffff), W(0xffffffffffffffff, 0xfffffffffffffff3), W(0x0, 0x1)) \
    X(/, U, W(0xffffffffffffffff, 0xfffffffffffc57d7), W(0xffffffffffffffff, 0xfffffffffffffff0), W(0x0, 0x0)) \
    X(/, U, W(0x0, 0x22720c5422dc73ab), W(0x0, 0xe), W(0x0, 0x275dc4f270fbf1e)) \
    X(/, U, W(0xffffffffffffffff, 0xfffffffffffffffd), W(0xffffffffffffffff, 0xfffffffffffffff1), W(0x0, 0x1)) \
    X(/, U, W(0xffffffffffffffff, 0xffff04994161287a), W(0x8000000000000, 0x0), W(0x0, 0x1fff)) \
    X(/, S, W(0x0, 0xb568d623ada219c6), W(0x0, 0xcaa0a141a637a18a), W(0x0, 0x0)) \
    X(/, S, W(0xfffffffffe6ae186, 0xf3d86019e2e40692), W(0x0, 0x24105a49c77d357f), W(0xffffffffffffffff, 0xfffffffff4c44197)) \
    X(/, S, W(0xfffffffbb7849ee2, 0xf5d54f5720ba041d), W(0xffffffffffffffff, 0xffffffff35324bfa), W(0x5, 0x68185b9d49ca97e5)) \
    X(/, S, W(0xffffffffffffffff, 0xfffffffffffffff0), W(0x63a8a2cfa2dc86, 0xc61cfc87c096ecb5), W(0x0, 0x0)) \
    X(/, S, W(0x0, 0xd94874ac64bd7a63), W(0xffffffffffffffff, 0xffffffffffffffee), W(0xffffffffffffffff, 0xf3edc0a116d9076d)) \
    X(%, U, W(0x5011f66a, 0x993341bbba0d790a), W(0x0, 0x4), W(0x0, 0x2)) \
    X(%, U, W(0x800000, 0x0), W(0xffffffffffffffff, 0xfffffffffffffffb), W(0x800000, 0x0)) \
    X(%, U, W(0xffffffff3834bf48, 0x333554c983f25160), W(0x0, 0x3), W(0x0, 0x2)) \
    X(%, U, W(0x0, 0xb7e06d03e8f51608), W(0x0, 0x70dee6930981abb6), W(0x0, 0x47018670df736a52)) \
    X(%, U, W(0x0, 0xdf8899781d179b), W(0x0, 0x6), W(0x0, 0x5)) \
    X(%, S, W(0x0, 0x260f99dd7876c03c), W(0xffffffffffffffff, 0xffffffffffff6bca), W(0x0, 0x3296)) \
    X(%, S, W(0xfffffde4b2597e3e, 0x822431d459ac4f8), W(0x400, 0x0), W(0xfffffffffffffe3e, 0x822431d459ac4f8)) \
    X(%, S, W(0xffffffffffffffff, 0xffffffffffffffee), W(0x0, 0x20000000000000), W(0xffffffffffffffff, 0xffffffffffffffee)) \
    X(%, S, W(0x20, 0x0), W(0x0, 0x20000000), W(0x0, 0x0)) \
    X(%, S, W(0x0, 0xd), W(0x0, 0x80000000), W(0x0, 0xd)) \
    X(&, U, W(0x0, 0x0), W(0x0, 0x2080f2ac7e37a50), W(0x0, 0x0)) \
    X(&, U, W(0x0, 0xd0d2d52ee6a1096b), W(0x0, 0x4f172df2b5b3), W(0x0, 0x450624a00123)) \
    X(&, U, W(0x0, 0x8), W(0x0, 0x9), W(0x0, 0x8)) \
    X(&, U, W(0xffffffffffffffff, 0xffc16aa208a507fa), W(0x8000000000000000, 0x0), W(0x8000000000000000, 0x0)) \
    X(&, U, W(0x0, 0x2), W(0x699f7d74b4ea5b6, 0x651065c4a30181fa), W(0x0, 0x2)) \
    X(&, S, W(0x0, 0x10000000000), W(0x0, 0x80000000000000), W(0x0, 0x0)) \
    X(&, S, W(0x0, 0x400000000), W(0x0, 0x9a66905a50dd1af0), W(0x0, 0x0)) \
    X(&, S, W(0xffffffffffffffff, 0xfffffffffffffff4), W(0x0, 0x9), W(0x0, 0x0)) \
    X(&, S, W(0x0, 0xb), W(0xaf6a3e68, 0xa0c4214d671c82fb), W(0x0, 0xb)) \
    X(&, S, W(0x0, 0x5), W(0x0, 0x81744e12b467fb8a), W(0x0, 0x0)) \
    X(|, U, W(0x0, 0x120fb44ecd872ab4), W(0x0, 0x9), W(0x0, 0x120fb44ecd872abd)) \
    X(|, U, W(0x800000000000000, 0x0), W(0xffffffffffffffff, 0xfffffffffffffffb), W(0xffffffffffffffff, 0xfffffffffffffffb)) \
    X(|, U, W(0xffffff0c6ad3f4dd, 0x94aafef0245de66c), W(0xffffffffffffffff, 0xfffffffffffffeb2), W(0xffffffffffffffff, 0xfffffffffffffefe)) \
    X(|, U, W(0x0, 0xdc), W(0xffffffffffffffff, 0xfffffffffffffff2), W(0xffffffffffffffff, 0xfffffffffffffffe)) \
    X(|, U, W(0xffffffffffffffff, 0xfffffffffffffff4), W(0x0, 0x31f3c57cebff2ec1), W(0xffffffffffffffff, 0xfffffffffffffff5)) \
    X(|, S, W(0x0, 0x10), W(0xffffffffffffffff, 0xfffffffffefdcde0), W(0xffffffffffffffff, 0xfffffffffefdcdf0)) \
    X(|, S, W(0x800000, 0x0), W(0x0, 0xa), W(0x800000, 0xa)) \
    X(|, S, W(0x0, 0x6e803472c46bcb23), W(0xcc1, 0xe0437120fac4a2f5), W(0xcc1, 0xeec37572feefebf7)) \
    X(|, S, W(0x0, 0x19d22b977805ec94), W(0x0, 0x45e1b9523b6b6092), W(0x0, 0x5df3bbd77b6fec96)) \
    X(|, S, W(0xffffffffffffffff, 0xfff9807c7745719f), W(0x0, 0x400000000000), W(0xffffffffffffffff, 0xfff9c07c7745719f)) \
    X(^, U, W(0x194, 0xdd0dff0c057e7c7a), W(0x0, 0x20), W(0x194, 0xdd0dff0c057e7c5a)) \
    X(^, U, W(0xffffffffffffffff, 0xffffffffffffffed), W(0xffffffffffffffff, 0xfffffffffffffffd), W(0x0, 0x10)) \
    X(^, U, W(0x0, 0x8a5d63c38cd094b8), W(0x0, 0x2000000), W(0x0, 0x8a5d63c38ed094b8)) \
    X(^, U, W(0x0, 0x12), W(0x0, 0x7e), W(0x0, 0x6c)) \
    X(^, U, W(0x0, 0x4000), W(0x0, 0x4ff916f1990b84c5), W(0x0, 0x4ff916f1990bc4c5)) \
    X(^, S, W(0x0, 0x450eb763a7b563e5), W(0x0, 0x396522606e06202), W(0x0, 0x4698e545a15501e7)) \
    X(^, S, W(0x0, 0x400), W(0xffffffffffffffff, 0xffffffffe80d68cc), W(0xffffffffffffffff, 0xffffffffe80d6ccc)) \
    X(^, S, W(0xf1c7f4ccb91ad, 0xc4dfd1ffe8794ed5), W(0x0, 0xe7d22e79cc2ef6d4), W(0xf1c7f4ccb91ad, 0x230dff862457b801)) \
    X(^, S, W(0xffffffffffffffff, 0xfffffffffffffff1), W(0x0, 0x6), W(0xffffffffffffffff, 0xfffffffffffffff7)) \
    X(^, S, W(0x3ec460c, 0x4d112fdfdf5bf77a), W(0x0, 0x20000000), W(0x3ec460c, 0x4d112fdfff5bf77a)) \
    X(<<, U, W(0x0, 0xf), W(0x0, 0x6f), W(0x7800000000000, 0x0)) \
    X(<<, U, W(0x0, 0x950), W(0x0, 0x77), W(0xa800000000000000, 0x0)) \
    X(<<, U, W(0xffffffffffffffff, 0xffffffffffffffef), W(0x0, 0x2), W(0xffffffffffffffff, 0xffffffffffffffbc)) \
    X(<<, U, W(0x0, 0x9c1c6a5e4581ccd9), W(0x0, 0x0), W(0x0, 0x9c1c6a5e4581ccd9)) \
    X(<<, U, W(0xffffffffffffffff, 0xfffffffffffffff7), W(0x0, 0x75), W(0xfee0000000000000, 0x0)) \
    X(<<, S, W(0x0, 0x9f93cf9c06e32b27), W(0x0, 0x77), W(0x9380000000000000, 0x0)) \
    X(<<, S, W(0xffffffffff825e88, 0x29af37f00ee1f394), W(0x0, 0xa), W(0xfffffffe097a20a6, 0xbcdfc03b87ce5000)) \
    X(<<, S, W(0x0, 0x22240b7cbeacf87b), W(0x0, 0xb), W(0x111, 0x205be5f567c3d800)) \
    X(<<, S, W(0xffffffffffffffff, 0xfffffffffffffff7), W(0x0, 0x7d), W(0xe000000000000000, 0x0)) \
    X(<<, S, W(0x80000, 0x0), W(0x0, 0x7e), W(0x0, 0x0)) \
    X(>>, U, W(0x0, 0x1ba5b2d30550), W(0x0, 0x0), W(0x0, 0x1ba5b2d30550)) \
    X(>>, U, W(0x0, 0x8), W(0x0, 0x0), W(0x0, 0x8)) \
    X(>>, U, W(0xffffffffffffffff, 0xfffff8fffa58bb6e), W(0x0, 0x5b), W(0x0, 0x1fffffffff)) \
    X(>>, U, W(0xffffffffffffffff, 0xffffffffffff18fd), W(0x0, 0x35), W(0x7ff, 0xffffffffffffffff)) \
    X(>>, U, W(0x0, 0x38a17111514f7eb0), W(0x0, 0x6c), W(0x0, 0x0)) \
    X(>>, S, W(0x0, 0x3), W(0x0, 0x7b), W(0x0, 0x0)) \
    X(>>, S, W(0x0, 0x200000000000), W(0x0, 0x65), W(0x0, 0x0)) \
    X(>>, S, W(0xffffffffffffffff, 0xfffffffffffffff6), W(0x0, 0x7b), W(0xffffffffffffffff, 0xffffffffffffffff)) \
    X(>>, S, W(0x0, 0x200000), W(0x0, 0x9), W(0x0, 0x1000)) \
    X(>>, S, W(0xffffffffffffffff, 0xfffffffffffffff7), W(0x0, 0x6e), W(0xffffffffffffffff, 0xffffffffffffffff)) \
    X(<, U, W(0x0, 0x59b676c264f641a2), W(0x0, 0x7cf043d77e60a159), W(0x0, 0x1)) \
    X(<, U, W(0xfffffd0a64840571, 0x4f2d87017ea92ae), W(0x0, 0x306188f067), W(0x0, 0x0)) \
    X(<, U, W(0x0, 0x13), W(0x10000000, 0x0), W(0x0, 0x1)) \
    X(<, U, W(0x0, 0x17b82c), W(0xffffffffffffffff, 0xfffffffffffffffa), W(0x0, 0x1)) \
    X(<, U, W(0x0, 0xf8423), W(0x0, 0x10), W(0x0, 0x0)) \
    X(<, S, W(0xfffffffffe2cf4b3, 0x45a421603c291925), W(0x0, 0x3), W(0x0, 0x1)) \
    X(<, S, W(0x0, 0x0), W(0xffffffffffffffff, 0xfffffffffffffff8), W(0x0, 0x0)) \
    X(<, S, W(0x0, 0x200000000000000), W(0x4fcd8, 0xa97eff6475bc1ebc), W(0x0, 0x1)) \
    X(<, S, W(0xffffffffffffffff, 0xffffffffffffffc8), W(0x0, 0x1e9fe708f8b), W(0x0, 0x1)) \
    X(<, S, W(0x0, 0x7), W(0xffffffffffffffff, 0xfffffffffffffff9), W(0x0, 0x0)) \
    X(>=, U, W(0x40, 0x0), W(0xffffffffffffffff, 0xfffffffffffffff7), W(0x0, 0x0)) \
    X(>=, U, W(0x1, 0xbfe982a7364f3aea), W(0xffffffffffffffff, 0xfffffffffffffffc), W(0x0, 0x0)) \
    X(>=, U, W(0x0, 0xbdde6946a3103d72), W(0x0, 0x92666db726913812), W(0x0, 0x1)) \
    X(>=, U, W(0x0, 0xe), W(0xffffffffffffffff, 0xfffffffffffffffa), W(0x0, 0x0)) \
    X(>=, U, W(0x0, 0x1000000), W(0x0, 0x13), W(0x0, 0x1)) \
    X(>=, S, W(0x0, 0x0), W(0x0, 0x4), W(0x0, 0x0)) \
    X(>=, S, W(0x0, 0x67cc51404f8d182d), W(0x0, 0xb713ca71aaca2235), W(0x0, 0x0)) \
    X(>=, S, W(0x0, 0x4), W(0x1ba342104, 0x652805ee3ffc81d), W(0x0, 0x0)) \
    X(>=, S, W(0x0, 0xe), W(0x332a3071360c6942, 0x3f76c56636c9c7c9), W(0x0, 0x0)) \
    X(>=, S, W(0xfffffffffffffb5a, 0x8c2b8d90de031625), W(0xffffffffffffffff, 0xffffffffb3a8c72c), W(0x0, 0x0)) \
    X(==, U, W(0x0, 0xaaac1e2c8e3ab724), W(0xffffffffffffffff, 0xfffffffffffffffa), W(0x0, 0x0)) \
    X(==, U, W(0x0, 0x78460e4c901434a5), W(0x0, 0x78460e4c901434a5), W(0x0, 0x1)) \
    X(==, U, W(0xffffffffffffffff, 0xfffffffffffffff8), W(0xffffffffffffffff, 0xffffffffffffffed), W(0x0, 0x0)) \
    X(==, U, W(0x506d885810, 0x9143ca7402af2e33), W(0x506d885810, 0x9143ca7402af2e33), W(0x0, 0x1)) \
    X(==, U, W(0x4bc3315, 0x988a20ef86931299), W(0xffffffffffffffff, 0xffffffffe59f7d72), W(0x0, 0x0)) \
    X(==, S, W(0x0, 0x8), W(0x0, 0xfc4cc944a904cb91), W(0x0, 0x0)) \
    X(==, S, W(0x0, 0x13), W(0x0, 0x13), W(0x0, 0x1)) \
    X(==, S, W(0x200000, 0x0), W(0x0, 0x10000000000), W(0x0, 0x0)) \
    X(==, S, W(0x0, 0x9cace1cb5a416f04), W(0x0, 0x9cace1cb5a416f04), W(0x0, 0x1)) \
    X(==, S, W(0xffffffffffffd7dd, 0x57a4be4a694f4387), W(0xfffffffffffff058, 0x7be93747433f3aad), W(0x0, 0x0))

static U at_run_time(int row, U a, U b) {
    const S x = a, y = b;
    int n = 0;
#define X(op, type, p, q, r) if (n++ == row) return *#type == 'S' ? (U)(x op y) : (U)(a op b);
    ROWS
#undef X
    return 0;
}

static void tables(void) {
#define X(op, type, p, q, r) { p, q, r, (U)((type)(p) op (type)(q)) },
    static const struct { U a, b, r, constant; } rows[] = { ROWS };
#undef X
    for (int i = 0; i < (int)(sizeof rows / sizeof rows[0]); i++) {
        if (rows[i].constant != rows[i].r) { failures++; printf("row %d: wrong constant\n", i); }
        if (at_run_time(i, rows[i].a, rows[i].b) != rows[i].r) { failures++; printf("row %d: wrong result\n", i); }
    }
}

struct Mixed { char c; S s; unsigned char d; U u[2]; };
static struct Mixed turn(struct Mixed p) { const U t = p.u[0]; p.u[0] = p.u[1]; p.u[1] = t; p.s = -p.s; return p; }
static S weigh(int a, S b, int c, S d, int e, S f, int g, S h) { return a + b * 2 + c * 3 + d * 4 + e * 5 + f * 6 + g * 7 + h * 8; }
struct Wide { _Alignas(16) long a; };   // its second half is padding and takes no register
struct Pair { long a; double b; };
struct Small { char c[3]; };
static long wide(struct Wide a, long b, long c, struct Wide d, long e, long f, struct Wide g) { return a.a + b * 2 + c * 3 + d.a * 4 + e * 5 + f * 6 + g.a * 7; }

static double sum(int n, ...) {
    va_list ap, again;
    double r = 0;
    va_start(ap, n);
    va_copy(again, ap);
    for (int i = 0; i < n; i++) {
        r = r * 3 + (double)va_arg(ap, S) + va_arg(ap, int);
        const struct Pair p = va_arg(ap, struct Pair);
        const struct Small s = va_arg(ap, struct Small);
        r += p.a * 3 + p.b + s.c[0] * 100 + s.c[2];
        r += va_arg(ap, struct Wide).a * 9;
        const struct Mixed m = va_arg(ap, struct Mixed);
        r += m.c + (double)m.s + va_arg(ap, double);
    }
    r += (double)va_arg(again, S);
    va_end(again);
    va_end(ap);
    return r;
}

static void statements(void) {
    volatile int seven = 7;
    U u = W(0x1, 0xffffffffffffffff);
    S s = -seven;
    CHECK(++u == W(0x2, 0x0) && u++ == W(0x2, 0x0) && --u == W(0x2, 0x0) && u-- == W(0x2, 0x0) && u == W(0x1, 0xffffffffffffffff));
    u += seven; CHECK(u == W(0x2, 0x6));
    u -= 7u; CHECK(u == W(0x1, 0xffffffffffffffff));
    u *= -1; CHECK(u == W(0xfffffffffffffffe, 0x1));
    u >>= seven; CHECK(u == W(0x1ffffffffffffff, 0xfc00000000000000));
    s <<= 70; CHECK(s == -(S)7 << 70 && s < 0 && s >> 70 == -7 && s / ((S)1 << 69) == -14 && s % 1000 == -968);
    s /= seven; CHECK(s == -((S)1 << 70));
    s %= 1000; CHECK(s == -424);
    long l = 5; l *= u; CHECK(l == (long)0xec00000000000000);
    unsigned char c = 9; c -= u >> 58; CHECK(c == 10);
    CHECK((seven ? s : 1u) == -424 && (seven ? 1 : u) == 1 && (u ?: 3) == u && !!u && !(u - u) && (u && s) && (0 * u || s));
    CHECK((s ? 1 : 2) == 1 && ~s == 423 && -s == 424 && +s == -424);
    int loops = 0; for (U t = u; t; t >>= 30) loops++; CHECK(loops == 5);
    CHECK((S)(unsigned)-1 == 4294967295 && (S)-1u == 4294967295 && (S)(unsigned long)-1 == W(0x0, 0xffffffffffffffff) && (U)(long)-1 == W(0xffffffffffffffff, 0xffffffffffffffff));
    unsigned long big = -seven; s = big; CHECK(s > 0 && s == W(0x0, 0xfffffffffffffff9));
    __uint128_t alias = 0; alias--; __int128_t other = alias; CHECK(alias > 0 && other < 0);
    CHECK((double)u == 0x1p121 && (float)-(S)u == -0x1p121f && (double)(S)-3 == -3.0 && (double)W(0x8000000000000000, 0x0) == 0x1p127);
    volatile double d = 1e30; volatile float f = -2.5f;
    CHECK((S)d == W(0xc9f2c9cd0, 0x4675000000000000) && (S)-d == -(S)d && (U)d == (U)(S)d && (S)f == -2 && (S)(f * 1e20f) == W(0xfffffffffffffff2, 0x728d900000000000));
    CHECK(s + 0.5 > 1.8e19 && (u > 1e30) && s != 1.5f);
    d = 2; d += s; CHECK(d == 0x1p64);
    struct Mixed m = { 1, -5, 2, { 3, W(0x7, 0x9) } };
    m = turn(m); CHECK(m.s == 5 && m.u[0] == W(0x7, 0x9) && m.u[1] == 3 && m.d == 2 && sizeof m == 80 && _Alignof(S) == 16);
    m.u[seven & 1] += 5; CHECK(m.u[1]++ == 8 && m.u[1] == 9);
    CHECK(weigh(1, (S)1 << 90, 2, -5, 3, (S)1 << 100, 4, -7) == ((S)1 << 91) + ((S)6 << 100) - 26);
    const struct Wide w = { 11 };
    CHECK(wide(w, 1, 2, w, 3, 4, w) == 11 * 12 + 2 + 6 + 15 + 24);
    const struct Pair p = { 9, 1.5 }; const struct Small t = { { 1, 2, 3 } };
    CHECK(sum(2, (S)-4, 5, p, t, w, m, 0.25, (S)1 << 80, 6, p, t, w, m, 0.5) == 0x1p80 + 3 * 243.75 + 247.0 - 4 - 0.25 + 0.5);
}

static S one = -5, list[70] = { 1, [3] = -2, [69] = (S)1 << 100 };
static struct Mixed fixed[2] = { { 1, -2, 3 }, { .u = { (U)1e30, -7.9 } } };
static double as_double = (double)W(0x7, 0x0) / 2;
static void constants(void) {
    static U local[] = { ~(U)0 / 3, (U)-1 % 1000, (S)-7 / 2, 1 ? (S)3 : 4u };
    CHECK(one == -5 && list[0] == 1 && list[1] == 0 && list[3] == -2 && list[69] >> 100 == 1 && fixed[0].s == -2 && fixed[1].u[0] == (U)1e30 && fixed[1].s == 0);
    CHECK(as_double == 0x1.cp65 && local[0] == W(0x5555555555555555, 0x5555555555555555) && local[1] == 455 && (S)local[2] == -3 && local[3] == 3);
    _Static_assert((U)-1 > 0 && (S)-1 < 0 && ((U)1 << 100) >> 99 == 2, "constant expressions");
}

// Unsigned numbers of 32 bits that a step makes smaller than 0 or too large, in a register
static void steps(void) {
    volatile int zero = 0;
    unsigned a = zero; a--; const unsigned long b = a;
    unsigned c = zero; --c; const unsigned long d = c;
    unsigned e = b; e++; const unsigned long f = e;
    CHECK(b == 0xffffffff && d == 0xffffffff && f == 0);
}

static int choose(S v) {
    switch (v) {
    case (S)1 << 100: return 1;
    case -((S)1 << 90): return 2;
    case -3 ... 2: return 3;
    case ((S)1 << 64) - 1 ... ((S)1 << 64) + 1: return 4;
    default: return 0;
    }
}
static void uses(void) {
    volatile S o = 1;
    CHECK(choose(o << 100) == 1 && choose(-(o << 90)) == 2 && choose(-1) == 3 && choose(3) == 0 && choose(o << 64) == 4 && choose((o << 64) - 1) == 4 && choose((o << 64) + 2) == 0);
    int a[5] = { 1, 2, 3, 4, 5 }, *p = a + o;
    CHECK(a[o + 1] == 3 && (o + 1)[a] == 3 && *(p += o) == 3 && *(p - o) == 2);
    const U v = W(0x00f0, 0x1000000000000001);
    CHECK(__builtin_clzll(v >> 64) == 56 && __builtin_ctzll(v) == 0 && __builtin_popcountll(v) == 2 && __builtin_ffsll(v >> 64) == 5 && __builtin_bswap64(v >> 64) == 0xf000000000000000);
    CHECK(__builtin_expect(v > 1, 1) && sizeof(char[(U)3]) == 3);
}

// The exact result decides, whatever the types are
#define OVER(op, R, x, y, over, result) do { R r; CHECK(__builtin_##op##_overflow(x, y, &r) == over && r == (R)(result)); } while (0)
static void overflows(void) {
    volatile int one = 1, less = -1;
    volatile long big = 1l << 40, most = 0x7fffffffffffffff;
    volatile unsigned long all = -1ul, three = 3000000000ul;
    OVER(add, int, big, one, 1, 1); OVER(add, unsigned, less, one, 0, 0); OVER(add, long, 0x7fffffff, one, 0, 0x80000000l); OVER(add, long, all, one, 1, 0);
    OVER(sub, unsigned, one, 2, 1, -1); OVER(sub, unsigned long, all, less, 1, 0); OVER(sub, signed char, -100 * one, 100, 1, 56); OVER(sub, int, 2147483648u, one, 0, 2147483647);
    OVER(mul, unsigned long, three, three, 0, 9000000000000000000ul); OVER(mul, long, three, three, 0, 9000000000000000000l); OVER(mul, long, all, one, 1, -1); OVER(mul, unsigned long, all, all, 1, 1);
    OVER(mul, unsigned, 65536u * one, 65536u, 1, 0); OVER(mul, unsigned char, 15 * one, 17, 0, 255); OVER(mul, unsigned char, 16 * one, 16, 1, 0); OVER(mul, unsigned long, less, less, 0, 1);
    OVER(mul, S, most, most, 0, (S)most * most); OVER(mul, U, all, all, 0, (U)all * all); OVER(add, S, (S)most << 64 | all, one, 1, (U)1 << 127); OVER(sub, U, 0 * one, one, 1, -1);
    OVER(mul, S, (S)1 << 64, (S)less << 63, 0, (S)less << 127); OVER(mul, S, (S)1 << 64, (S)1 << 63, 1, (S)less << 127); OVER(mul, U, (U)1 << 64, (U)1 << 64, 1, 0); OVER(add, long, (S)1 << 64, (S)less << 64, 0, 0);
}

int main(void) {
    uses();
    overflows();
    tables();
    statements();
    constants();
    steps();
    if (failures) printf("%d failed\n", failures); else puts("int128: passed");
    return failures != 0;
}
