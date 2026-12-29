// ERROR: 5: error: OpenMP: the number of iterations of this loop is not known in advance
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp parallel for
    for (i = 0; c[i]; i++) s++;
    return s;
}
