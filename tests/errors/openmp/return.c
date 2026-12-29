// ERROR: 5: error: OpenMP: 'return' leaves the statement
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp critical
    { return 1; }
    return s;
}
