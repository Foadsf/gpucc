/* embed: writes files as a C table that ends up in the executable (struct gpucc_embedded_file, src/host_os.hpp).
 * The bytes are string literals: compilers read these many times faster than lists of numbers.
 *   embed OUT.c NAME=FILE...     Sorted by NAME, for the binary search in the compiler. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

int main(int argc, char **argv)
{
    FILE *out;
    int i, n = argc - 2;
    size_t *size;
    if (argc < 2) { fprintf(stderr, "usage: embed OUT.c NAME=FILE...\n"); return 2; }
    for (i = 2; i < argc; i++) {
        char *eq = strchr(argv[i], '=');
        if (!eq) { fprintf(stderr, "embed: %s: expected NAME=FILE\n", argv[i]); return 2; }
        *eq = 1; /* sorts before every character of a name */
    }
    qsort(argv + 2, (size_t)n, sizeof *argv, by_name);
    size = calloc((size_t)n + 1, sizeof *size);
    out = fopen(argv[1], "w");
    if (!out || !size) { perror(argv[1]); return 1; }
    fprintf(out, "#include <stddef.h>\nstruct gpucc_embedded_file { const char *name; const unsigned char *data; size_t size; };\n");
    for (i = 0; i < n; i++) {
        char *file = strchr(argv[i + 2], 1);
        FILE *in;
        int c, next;
        *file++ = 0;
        in = fopen(file, "rb");
        if (!in) { perror(file); return 1; }
        fprintf(out, "static const unsigned char f%d[] __attribute__((aligned(8))) = \"", i);
        for (c = getc(in); c != EOF; c = next) {
            next = getc(in);
            if (size[i] && size[i] % 64 == 0) fprintf(out, "\"\n\"");
            size[i]++;
            if (c >= 32 && c < 127 && c != '"' && c != '\\' && c != '?') putc(c, out);
            else fprintf(out, next >= '0' && next <= '7' ? "\\%03o" : "\\%o", (unsigned)c);
        }
        fprintf(out, "\";\n");
        fclose(in);
    }
    fprintf(out, "const struct gpucc_embedded_file gpucc_embedded[] = {\n");
    for (i = 0; i < n; i++) fprintf(out, "{\"%s\", f%d, %lu},\n", argv[i + 2], i, (unsigned long)size[i]);
    fprintf(out, "{0, 0, 0}};\nconst size_t gpucc_embedded_count = %d;\n", n);
    if (fclose(out)) { perror(argv[1]); return 1; }
    return 0;
}
