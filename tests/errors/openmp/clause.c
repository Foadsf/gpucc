// ERROR: 5: error: OpenMP: unknown clause 'num_thread'
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    #pragma omp parallel num_thread(4)
    s++;
    return s;
}
