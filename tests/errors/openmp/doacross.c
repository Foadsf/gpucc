// ERROR: 5: error: OpenMP: doacross loops are not supported
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp parallel for ordered(1)
    for (i = 0; i < 9; i++) {
        #pragma omp ordered depend(sink : i - 1)
        s++;
    }
    return s;
}
