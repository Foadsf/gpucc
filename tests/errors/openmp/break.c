// ERROR: 6: error: OpenMP: 'break' leaves the statement
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    s = 1;
    #pragma omp parallel for
    for (i = 0; i < 9; i++) { while (s) break; if (i == 3) break; }
    return s;
}
