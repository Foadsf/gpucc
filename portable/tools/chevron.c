/* chevron: lowers CUDA kernel launches to plain C++ for the gpurt host backend.
 *
 *   k<a, b><<<grid, block>>>(args)
 *     ->  ::gpurt::launch("k", [](auto... a_) { k<a, b>(a_...); }, grid, block)(args)
 *
 * It copies everything else unchanged and keeps line numbers. Plain C99 on purpose:
 * gpucc has to be able to compile this file itself.
 *
 * With --host, kernels keep only their declaration, but static ones stay as they are. The other half, the kernels,
 * can then come from another compiler, see GPUCC_PART in common.cuh.
 *
 * usage: chevron [--host] input.cu output.cpp
 */
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static char  *src, *out;
static size_t n, out_len, out_cap;

static void put(const char *s, size_t len)
{
    if (out_len + len + 1 > out_cap) {
        out_cap = (out_len + len + 1) * 2;
        out = realloc(out, out_cap);
        if (!out) { perror("chevron"); exit(1); }
    }
    memcpy(out + out_len, s, len);
    out_len += len;
}
static void puts_(const char *s) { put(s, strlen(s)); }

static int is_id(int c) { return isalnum(c) || c == '_'; }

/* Length of a comment, string or character literal at i, else 0. */
static size_t skip_len(size_t i)
{
    size_t j = i;
    if (src[i] == '/' && src[i + 1] == '/') {
        while (j < n && src[j] != '\n') j++;
        return j - i;
    }
    if (src[i] == '/' && src[i + 1] == '*') {
        j += 2;
        while (j < n && !(src[j] == '*' && src[j + 1] == '/')) j++;
        return j + 2 - i;
    }
    if (src[i] == '"' || (src[i] == '\'' && !(i && isalnum((unsigned char)src[i - 1])))) {
        char q = src[i];
        for (j++; j < n && src[j] != q; j++)
            if (src[j] == '\\') j++;
        return j + 1 - i;
    }
    return 0;
}

/* The kernel whose `__global__` is at i: writes the declaration, and returns the position behind the body, or 0. */
static size_t only_declaration(size_t i)
{
    size_t b = out_len, j, skip;
    int depth = 0;

    /* What stands before it, up to the end of the last declaration */
    while (b && out[b - 1] != ';' && out[b - 1] != '}' && out[b - 1] != '\n') b--;
    for (j = b; j < out_len; j++) if (is_id((unsigned char)out[j])) return 0;   /* static */
    for (j = i; j < n && !(src[j] == '{' && !depth); j++) {
        skip = skip_len(j);
        if (skip) { j += skip - 1; continue; }
        if (src[j] == '(') depth++;
        if (src[j] == ')') depth--;
        if (src[j] == ';' && !depth) return 0;
    }
    put(src + i, j - i);
    puts_(";");
    for (; j < n; j++) {
        skip = skip_len(j);
        if (skip) { size_t k; for (k = j; k < j + skip; k++) if (src[k] == '\n') puts_("\n"); j += skip - 1; continue; }
        if (src[j] == '\n') puts_("\n");
        if (src[j] == '{') depth++;
        if (src[j] == '}' && !--depth) return j + 1;
    }
    return 0;
}

int main(int argc, char **argv)
{
    FILE *f;
    long size;
    size_t i = 0;
    int host = 0;

    if (argc == 4 && strcmp(argv[1], "--host") == 0) { host = 1; argv++; argc--; }
    if (argc != 3) { fprintf(stderr, "usage: chevron [--host] input output\n"); return 2; }
    f = fopen(argv[1], "rb");
    if (!f) { perror(argv[1]); return 1; }
    fseek(f, 0, SEEK_END);
    size = ftell(f);
    fseek(f, 0, SEEK_SET);
    src = calloc((size_t)size + 4, 1);
    if (!src || fread(src, 1, (size_t)size, f) != (size_t)size) { perror(argv[1]); return 1; }
    fclose(f);
    n = (size_t)size;

    puts_("#line 1 \"");
    puts_(argv[1]);
    puts_("\"\n");

    while (i < n) {
        size_t skip = skip_len(i);
        if (skip) { put(src + i, skip); i += skip; continue; }
        if (host && strncmp(src + i, "__global__", 10) == 0 && !(i && is_id((unsigned char)src[i - 1]))) {
            const size_t end = only_declaration(i);
            if (end) { i = end; continue; }
        }
        if (strncmp(src + i, "<<<", 3) == 0) {
            size_t end = out_len, beg, id_end, j;
            int depth = 0;
            char *callee;

            /* The callee is already in the output: identifier, optional template arguments. */
            while (end && isspace((unsigned char)out[end - 1])) end--;
            beg = end;
            if (beg && out[beg - 1] == '>') {
                do {
                    beg--;
                    if (out[beg] == '>') depth++;
                    if (out[beg] == '<') depth--;
                } while (beg && depth);
            }
            id_end = beg;
            while (beg && is_id((unsigned char)out[beg - 1])) beg--;
            if (beg == id_end) { fprintf(stderr, "%s: cannot find the kernel of a launch\n", argv[1]); return 1; }

            for (j = i + 3; j < n && strncmp(src + j, ">>>", 3) != 0; j++)
                if (src[j] == '(') { int d = 0; do { if (src[j] == '(') d++; if (src[j] == ')') d--; j++; } while (j < n && d); j--; }
            if (j >= n) { fprintf(stderr, "%s: unterminated launch\n", argv[1]); return 1; }

            callee = malloc(end - beg + 1);
            if (!callee) { perror("chevron"); return 1; }
            memcpy(callee, out + beg, end - beg);
            callee[end - beg] = 0;
            out_len = beg;
            puts_("::gpurt::launch(\"");
            put(callee, id_end - beg);
            puts_("\", [](auto... a_) { ");
            puts_(callee);
            puts_("(a_...); }, ");
            put(src + i + 3, j - i - 3);
            puts_(")");
            free(callee);
            i = j + 3;
            continue;
        }
        put(src + i, 1);
        i++;
    }

    f = fopen(argv[2], "wb");
    if (!f || fwrite(out, 1, out_len, f) != out_len || fclose(f)) { perror(argv[2]); return 1; }
    return 0;
}
