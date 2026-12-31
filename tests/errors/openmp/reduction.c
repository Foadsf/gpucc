// ERROR: 5: error: OpenMP: 'declare reduction' is not supported
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp declare reduction(foo : int : omp_out += omp_in)
    return s;
}
