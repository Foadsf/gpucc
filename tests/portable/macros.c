// Macros: names stay hidden wherever the text of their expansion goes, spaces in #x, computed #include
#include <stdio.h>
#include <string.h>

static int failures;
#define CHECK(x) do { if (!(x)) { printf("line %d: %s\n", __LINE__, #x); failures++; } } while (0)

#define STR_(...) #__VA_ARGS__
#define STR(...) STR_(__VA_ARGS__)
#define IS(want, ...) CHECK(strcmp(STR(__VA_ARGS__), want) == 0)

#define sub_dir part
#define M sub
#define PART(m) sub_dir/m##_5.h
#include STR(PART(sub))

struct s { struct { struct { int pid; } common; } fields; };
int f(int x) { return 100 + x; }
int g(int x) { return 1000 + x; }
#define pid fields.common.pid
#define ID(x) x
#define LONG(x) ((long)(x))
#define TWO(a, b) LONG(a) + LONG(ID(b))
#define f(x) x + f(1)
#define self self
#define ping pong(ping)
#define pong(x) (x)
#define CAT_(a, b) a ## b
#define CAT(a, b) CAT_(a, b)
#define foo foo bar
#define bar foo
#define va(...) VA_(__VA_ARGS__)
#define VA_(a, ...) a, ## __VA_ARGS__
#define NIL(x) x
#define G_0(arg) NIL(G_1)(arg)
#define G_1(arg) NIL(arg)
#define t(x, y, z) x ## y ## z
#define later g
#define obj obj1
#define obj1 obj
#define N 5
#define NONE
#define F(x) x
#define G(x) [x]
#define EXT .h
int selfish = 9;

int main(void) {
    struct s si = {.pid = 5};
    int self = 3, ping = 4, obj = 7;
    CHECK(si.pid == 5 && LONG(si.pid) == 5 && TWO(si.pid, si.pid) == 10 && LONG(ID(ID(si.pid))) == 5);
    CHECK(ID(f(2)) == 103 && ID(self) == 3 && LONG(f(f(4))) == 206 && ID(ping) == 4 && ID(ID(obj)) == 7);
    CHECK(CAT(self, ish) == 9 && G_0(42) == 42 && ID(later)(5) == 1005 && inc == 77);
    IS("foo foo", foo); IS("foo bar", bar); IS("foo foo", ID(foo)); IS("self", self); IS("self,foo foo, foo bar", va(self, foo, bar));
    IS("selfx", CAT(self, x)); IS("xself", CAT(x, self)); IS("self", G_0(self)); IS("1 self self", t(1,,) t(,self,) t(,,self)); IS("\"\\1\" self", "\1" self);
    IS("-5", -N); IS("a/5.h", a/N.h); IS("5,5", N,N); IS("5 , 5", N , N); IS("12", F(1)F(2)); IS("x y", x NONE y); IS("xNONE y", xNONE y); IS("x", NONE x);
    IS("--", -NONE-); IS("[5]+[5]", G(N)+G( N )); IS("a b", F( a  b )); IS("v v", v F()v); IS("<sys/sub .h>", <sys/M EXT>); IS("+5+", +N+); IS("5.5", N.N);
    IS("--", F(-)-); IS("3", F (3));
#if ID(self) || self
    CHECK(!"self is no number");
#endif
    if (failures) { printf("%d failures\n", failures); return 1; }
    puts("ok: macros");
    return 0;
}
