// ERROR: 5: error: OpenMP: the limits of a collapsed loop
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp parallel for collapse(2)
    for (i = 0; i < 9; i++) for (j = i; j < 9; j++) s++;
    return s;
}
