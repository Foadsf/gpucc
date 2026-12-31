// ERROR: 6: error: OpenMP: 'goto in' jumps into the statement
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    if (s) goto in;
    #pragma omp parallel
    { in: s = 1; }
    return s;
}
