// What the compiler believes to know about local variables must be right after every way to change them.
int printf(const char *, ...);
static int bad, checks;
#define CHECK(e) do { checks++; if (!(e)) { bad++; printf("FAIL line %d: %s\n", __LINE__, #e); } } while (0)

static int set(int *n) { *n = 4; return 0; }
static int *saved;
static void save(int *n) { saved = n; }
static void through_saved(void) { *saved += 3; }
struct pair { int *a; int b; };

static int same_expression(void) { int n = 0; if (set(&n) || !n) return 77; return n; }
static int and_expression(void) { int n = 1; if (!set(&n) && n == 1) return 77; return n; }
static int nested(void) { int n = 0; if ((set(&n) || (n == 0)) || !n) return 77; return n; }
static int increment(void) { int n = 0; if (n++ || !n) return 77; if (n-- != 1 || n) return 78; return 4 + n; }
static int assignment(void) { int n = 0; if ((n = 4) == 0 || !n) return 77; return n; }
static int comma(void) { int n = 1; n = 0, set(&n); if (!n) return 77; return n; }
static int comma_in_condition(void) { int n; if (n = 0, set(&n) || !n) return 77; return n; }
static int chosen(void) { int n = 0; return (set(&n) || !n) ? 77 : n; }
static int value(void) { int n = 0; int r = set(&n) || !n; return r ? 77 : n; }
static int initializers(void) { int n = 0, m = set(&n) || !n, k = n; return m ? 77 : k; }
static int in_while(void) { int n = 0; while (set(&n) || !n) return 77; do { } while (0 && n); for (; !n;) return 78; return n; }
static int in_switch(void) { int n = 0; switch (set(&n) || !n) { case 1: return 77; } switch (n) { case 0: return 78; case 4: return 4; } return 79; }
static int pointer_first(void) { int n; int *p = &n; n = 0; *p = 4; if (!n) return 77; return n; }
static int pointer_twice(void) { int n, **q, *p = &n; q = &p; n = 0; if (n) return 76; **q = 4; if (!n) return 77; return n; }
static int kept_pointer(void) { int n; save(&n); n = 1; through_saved(); if (n == 1) return 77; return n; }
static int in_struct(void) { int n; struct pair s = {&n, 1}; n = 0; *s.a = 4; if (!n) return 77; return n; }
static int in_array(void) { int n, m; int *a[2] = {&m, &n}; n = 0; m = 0; *a[1] = 4; if (n == 0) return 77; return m ? 78 : n; }
static int casted(void) { int n; char *c = (char *)&n; n = 0; *c = 4; if (!n) return 77; return n; }
static int parenthesised(void) { int n; int *p = &(n); n = 0; *p = 4; if (!n) return 77; return n; }
static int back(void) { int n = 0, turns = 0; again: if (n == 4) return turns == 4 ? n : 78; n++; if (++turns > 9) return 77; goto again; }
static int back_with_assignment(void) { int n = 0, seen = 0; again: if (n == 0) seen++; if (seen > 1) return 77; if (n) return n; n = 4; goto again; }
static int jumped(int a) { int n = 1; if (a) goto other; n = 4; other: if (n == 4) return 77; return n + 3; }
static int cases(int a) { int n = 0; switch (a) { case 0: n = 1; break; case 1: n = 4; } if (n == 0) return 77; if (n == 1) return 78; return n; }
static int falls(int a) { int n = 0; switch (a) { case 0: n = 1; case 1: if (n == 1) return 77; n += 4; } return n; }
static int branch(int a) { int n = 0; if (a) n = 4; if (!n) return 77; return n; }
static int branches(int a) { int n = 0; if (a) { n = 4; } else { n = 9; } if (n == 9) return 77; return n; }
static int short_circuit(int a) { int n = 0; a && (n = 4); if (!n) return 77; a || (n = 9); return n; }
static int by_choice(int a) { int n = 0; a ? (n = 4) : (n = 9); if (!n || n == 9) return 77; return n; }
static int loops(void) { int n = 0; for (int i = 0; i < 4; i++) { if (n > 0 && i == 0) return 77; n = n + 1; } if (!n) return 78; return n; }
static int loop_break(void) { int n = 0, i; for (i = 0; ; i++) { if (i == 2) { n = 4; break; } if (n) return 77; } if (!n) return 78; return n; }
static int in_do(void) { int n = 0; do { if (n == 4) return n; n = 4; } while (n); return 77; }
static int shadow(void) { int n = 4; { int n = 0; if (n) return 77; n = 1; if (!n) return 78; } if (n != 4) return 79; return n; }
static int statement(void) { int n = 0; int r = ({ int *p = &n; *p = 4; n; }); if (!n) return 77; return r; }
static int four = 4, nine = 9;
#ifndef NO_ASM // only --arch=D has an assembler behind it
static int by_asm(void) { int n = 0; __asm__("movl $4, %0" : "=r"(n)); if (!n) return 77; return n; }
static int by_asm_memory(void) { int n = 0; __asm__("movl $4, %0" : "=m"(n)); if (!n) return 77; return n; }
static int pointer_by_asm(void) { int *p = &nine; int *f = &four; __asm__("movq %1, %0" : "=r"(p) : "r"(f)); return *p; }
#endif
static int narrow(void) { unsigned char n = 0; n -= 1; if (n != 255) return 77; n = 260; if (n != 4) return 78; return n; }
static int by_copy(void) { int n = 0, m = 4; __builtin_memcpy(&n, &m, sizeof n); if (!n) return 77; return n; }
static int atomics(void) { int n; int *p = &n; n = 0; __sync_fetch_and_add(p, 4); if (!n) return 77; return n; }
static int wide(void) { long long n; long long *p = &n; n = 0; ((int *)p)[0] = 4; if (!n) return 77; return (int)n; }
static int not_taken(int a) { int n = 0; a && (n = 9); if (n) return 77; a ? (n = 9) : 0; if (n) return 78; return 4 + n; }
static int nested_choice(int a) { int n = 1; int r = a ? 1 : (n = 0, 5); if (!n) return 77; return n + r + 2; }
static volatile int zero;
static int is_volatile(void) { volatile int n; n = 1; for (int i = zero; i < 3; i++) n++; return n; }
static int pointer_in_loop(void) { int *p = &nine; for (int i = 0; i < 2; i++) { if (i == 1) return *p; p = &four; } return 77; }
static int pointer_through(void) { int *p = &nine, **q = &p; *q = &four; return *p; }
static int pointer_back(void) { int *p = &nine, i = 0; again: if (i++ == 1) return *p; p = &four; goto again; }
static int pointer_moved(void) { static int a[3] = {9, 4, 9}; int *p = a; p++; return *p; }
static int pointer_branch(int a) { int *p = &nine; if (a) p = &four; return *p; }
static int pointer_choice(int a) { int *p = &nine; a ? (p = &four) : 0; return *p; }
static int pointer_and(int a) { int *p = &four; a && (p = &nine); return *p; }

int main(void) {
    CHECK(not_taken(0) == 4); CHECK(nested_choice(1) == 4); CHECK(is_volatile() == 4); CHECK(pointer_in_loop() == 4); CHECK(pointer_through() == 4);
    CHECK(pointer_back() == 4); CHECK(pointer_moved() == 4); CHECK(pointer_branch(1) == 4); CHECK(pointer_choice(1) == 4);
    CHECK(pointer_and(0) == 4);
    CHECK(same_expression() == 4); CHECK(and_expression() == 4); CHECK(nested() == 4); CHECK(increment() == 4); CHECK(assignment() == 4);
    CHECK(comma() == 4); CHECK(comma_in_condition() == 4); CHECK(chosen() == 4); CHECK(value() == 4); CHECK(initializers() == 4);
    CHECK(in_while() == 4); CHECK(in_switch() == 4); CHECK(pointer_first() == 4); CHECK(pointer_twice() == 4); CHECK(kept_pointer() == 4);
    CHECK(in_struct() == 4); CHECK(in_array() == 4); CHECK(casted() == 4); CHECK(parenthesised() == 4); CHECK(back() == 4);
    CHECK(back_with_assignment() == 4); CHECK(jumped(1) == 4); CHECK(cases(1) == 4); CHECK(falls(1) == 4); CHECK(branch(1) == 4);
    CHECK(branches(1) == 4); CHECK(short_circuit(1) == 4); CHECK(by_choice(1) == 4); CHECK(loops() == 4); CHECK(loop_break() == 4);
    CHECK(in_do() == 4); CHECK(shadow() == 4); CHECK(statement() == 4);
    CHECK(narrow() == 4); CHECK(by_copy() == 4); CHECK(atomics() == 4); CHECK(wide() == 4);
#ifndef NO_ASM
    CHECK(by_asm() == 4); CHECK(by_asm_memory() == 4); CHECK(pointer_by_asm() == 4);
#endif
    printf("known: %d checks, %d failed\n", checks, bad);
    return bad != 0;
}
