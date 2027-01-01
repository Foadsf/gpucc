// What the operations of an OpenMP runtime library cost. To compare gpucc's own with GCC's, which -fopenmp links where it is installed:
//   gpucc -fopenmp scripts/openmp_speed.c -o a && gpucc -fopenmp scripts/openmp_speed.c include/support/openmp.c -o b
//   OMP_PLACES=cores OMP_NUM_THREADS=2 ./a; OMP_PLACES=cores OMP_NUM_THREADS=2 ./b
// Each line: name, nanoseconds per operation (best of five).
#include <omp.h>
#include <stdio.h>
static double best(double (*f)(void)) { double b = 1e30; for (int i = 0; i < 5; i++) { double t = f(); if (t < b) b = t; } return b * 1e9; }
#define T(name, n, code) static double name(void) { double t = omp_get_wtime(); { code } return (omp_get_wtime() - t) / (n); }
static volatile int sink; static long cell[64];
T(regions, 20000, for (int i = 0; i < 20000; i++) {
#pragma omp parallel
  sink = 1; })
T(barriers, 50000,
#pragma omp parallel
 for (int i = 0; i < 50000; i++) {
#pragma omp barrier
 })
T(singles, 50000,
#pragma omp parallel
 for (int i = 0; i < 50000; i++) {
#pragma omp single
  sink = i; })
T(dynamic1, 1000000,
#pragma omp parallel for schedule(dynamic, 1)
 for (int i = 0; i < 1000000; i++) cell[8 * omp_get_thread_num()]++; )
T(guided1, 1000000,
#pragma omp parallel for schedule(guided)
 for (int i = 0; i < 1000000; i++) cell[8 * omp_get_thread_num()]++; )
T(ordered1, 100000,
#pragma omp parallel for schedule(dynamic, 1) ordered
 for (int i = 0; i < 100000; i++) {
#pragma omp ordered
  sink = i; })
T(critical1, 400000,
#pragma omp parallel for
 for (int i = 0; i < 400000; i++) {
#pragma omp critical
  sink++; })
T(tasks1, 200000,
#pragma omp parallel
#pragma omp single
 for (int i = 0; i < 200000; i++) {
#pragma omp task
  cell[8 * omp_get_thread_num()]++; })
static long fib(int n) { if (n < 2) return n; long a, b;
#pragma omp task shared(a)
  a = fib(n - 1);
#pragma omp task shared(b)
  b = fib(n - 2);
#pragma omp taskwait
  return a + b; }
T(fib24, 150048,
#pragma omp parallel
#pragma omp single
 sink = fib(24); )
static void work(void) { for (volatile int i = 0; i < 300; i++) {} }
static long wfib(int n) { if (n < 2) { work(); return n; } long a, b;
#pragma omp task shared(a)
  a = wfib(n - 1);
#pragma omp task shared(b)
  b = wfib(n - 2);
#pragma omp taskwait
  return a + b; }
T(fib_work, 28656,
#pragma omp parallel
#pragma omp single
 sink = wfib(20) + wfib(17); )
T(deps, 40000,
#pragma omp parallel
#pragma omp single
 for (int i = 0; i < 40000; i++) {
#pragma omp task depend(inout: cell[i % 8])
  cell[i % 8]++; })
T(nested, 2000, omp_set_max_active_levels(2); for (int i = 0; i < 1000; i++) {
#pragma omp parallel num_threads(2)
#pragma omp parallel num_threads(2)
  sink = 1; })
int main(void) {
#define P(f) printf("%-10s %9.0f\n", #f, best(f)); fflush(stdout);
  P(regions) P(barriers) P(singles) P(dynamic1) P(guided1) P(ordered1) P(critical1) P(tasks1) P(fib24) P(fib_work) P(deps) P(nested) }
