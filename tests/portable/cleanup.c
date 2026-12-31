// __attribute__((cleanup)): the function runs on every way out of the block
#include <stdio.h>
#include <string.h>

static int failures;
static char text[64];
static void done(int *p) { char b[16]; sprintf(b, "%d ", *p); strcat(text, b); }
#define AUTO __attribute__((cleanup(done))) int
#define EXPECT(call, want) do { text[0] = 0; call; if (strcmp(text, want)) { printf("line %d: %s: \"%s\", not \"%s\"\n", __LINE__, #call, text, want); failures++; } } while (0)

static int end(int k) { { AUTO a = 2; a = 3; } { AUTO a = 4; if (k == 1) return 7; a = k; } return 0; }
static int jumps(int k) {
    AUTO a = 1;
    { AUTO b = 2; if (k == 1) goto out; if (k == 2) return 7; b = 3; }
    for (int i = 0; i < 3; i++) {
        AUTO c = 10 + i;
        if (i == 1) { AUTO d = 5; if (k == 3) goto out; if (k == 4) break; continue; }
    }
    { again:; AUTO d = 20; if (k == 5) { k = 0; goto again; } if (k == 6) goto same; d++; same: d++; }
out:
    return 0;
}
static int in_for(int k) {
    for (AUTO i = 0; i < 9; i++) if (i == k) goto out;
    { AUTO b = 50; for (AUTO i = 0; i < 9; i++) { if (i == 2 * k) goto inside; } inside: b++; }
out:
    return 0;
}
static int with_switch(int k) {
    switch (k) { case 0: { AUTO a = 1; break; } case 1: { AUTO a = 2; goto two; } two: default: { AUTO a = 3; } }
    return 0;
}

int main(void) {
    EXPECT(end(0), "3 0 "); EXPECT(end(1), "3 4 ");
    EXPECT(jumps(0), "3 10 5 11 12 22 1 "); EXPECT(jumps(1), "2 1 "); EXPECT(jumps(2), "2 1 ");
    EXPECT(jumps(3), "3 10 5 11 1 "); EXPECT(jumps(4), "3 10 5 11 22 1 "); EXPECT(jumps(5), "3 10 5 11 12 20 22 1 "); EXPECT(jumps(6), "3 10 5 11 12 21 1 ");
    EXPECT(in_for(4), "4 "); EXPECT(in_for(20), "9 9 51 ");
    EXPECT(with_switch(0), "1 "); EXPECT(with_switch(1), "2 3 "); EXPECT(with_switch(2), "3 ");
    if (failures) printf("%d failed\n", failures); else puts("cleanup: passed");
    return failures != 0;
}
