// ERROR: 5: error: OpenMP: unknown schedule 'funny'
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp parallel for schedule(funny)
    for (i = 0; i < 9; i++) s++;
    return s;
}
