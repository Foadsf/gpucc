// ERROR: 6: error: OpenMP: 'goto out' leaves the statement
int a, b, c[9];
int main(void) {
    int i, j, s = 0;
    s = 1;
    #pragma omp parallel
    { goto in; in: goto out; }
out:
    s = 2;
    return s;
}
