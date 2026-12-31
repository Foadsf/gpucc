// A short program with 20,000 declarations, as with the headers of Vulkan
#include <stdio.h>
#define D(x) enum { E##x = 1##x - 100000 }; extern int v##x; typedef struct { int m[E##x + 1]; } T##x; static inline int f##x(T##x *p) { return p->m[0] + E##x; }
#define D1(x) D(x##0) D(x##1) D(x##2) D(x##3) D(x##4) D(x##5) D(x##6) D(x##7) D(x##8) D(x##9)
#define D2(x) D1(x##0) D1(x##1) D1(x##2) D1(x##3) D1(x##4) D1(x##5) D1(x##6) D1(x##7) D1(x##8) D1(x##9)
#define D3(x) D2(x##0) D2(x##1) D2(x##2) D2(x##3) D2(x##4) D2(x##5) D2(x##6) D2(x##7) D2(x##8) D2(x##9)
D3(00) D3(01) D3(02) D3(03) D3(04)
int main(void) {
    static T04999 last; static T02500 mid;
    last.m[0] = 1; mid.m[0] = 2;
    int got = f04999(&last) + f02500(&mid) + E00007 + (int)(sizeof last / sizeof(int));
    if (got != 4999 + 1 + 2500 + 2 + 7 + 5000) { printf("many: %d\n", got); return 1; }
    printf("many: passed\n");
}
