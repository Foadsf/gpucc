// ERROR: 5: error: OpenMP: this statement is not an atomic operation of OpenMP
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp atomic
    s = main();
    return s;
}
