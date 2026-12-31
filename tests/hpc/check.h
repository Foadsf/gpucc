// What the programs in this directory have in common: they compute y = a * x + y for N numbers, and say what came out.
// Exit status 77: there is no device for this interface here.
#include <stdio.h>
#include <stdlib.h>

enum { N = 100000, NO_DEVICE = 77 };
static const float A = 2.5f;

static float x_at(int i) { return (float)(i % 1000) * 0.25f; }
static float y_at(int i) { return (float)(i % 77) - 38; }

static int check(const char *interface, const char *device, const float *y) {
    int wrong = 0;
    for (int i = 0; i < N; i++) wrong += y[i] != A * x_at(i) + y_at(i); // without rounding: these are all short numbers
    printf("%s on %s: %d of %d numbers wrong\n", interface, device, wrong, N);
    return wrong != 0;
}

#define DO(call) do { long long r_ = (long long)(call); if (r_) { fprintf(stderr, "line %d: %s: %lld\n", __LINE__, #call, r_); exit(1); } } while (0)
