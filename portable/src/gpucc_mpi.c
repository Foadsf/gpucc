/* gpucc-mpi: compiles many C files on many processes or machines.
 *
 *   mpirun -np 4 gpucc-mpi [--gpucc path] --outdir DIR [gpucc options] a.c b.c ...
 *
 * Every rank gets a share of the files, balanced by size, and runs one gpucc on it. The ranks need
 * a common file system. Plain C99, so that gpucc can compile this file itself.
 */
#include <errno.h>
#include <mpi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

struct file { const char *path; long size; int index; };

static int by_size(const void *a, const void *b)
{
    const struct file *x = a, *y = b;
    if (x->size != y->size) return x->size < y->size ? 1 : -1;
    return x->index - y->index;             /* every rank must sort the same way */
}

static int run(char **args)
{
    int status = 0;
    pid_t pid = fork();
    if (pid < 0) { perror("gpucc-mpi: fork"); return 1; }
    if (pid == 0) {
        execvp(args[0], args);
        fprintf(stderr, "gpucc-mpi: %s: %s\n", args[0], strerror(errno));
        _exit(127);
    }
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR) return 1;
    return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
}

int main(int argc, char **argv)
{
    int rank, ranks, i, k, nfiles = 0, nargs = 1, mine = 0, rc = 0, worst = 0, outdir = 0;
    struct file *files;
    long *load;
    char **args;
    double t;

    MPI_Init(&argc, &argv);
    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &ranks);
    files = calloc((size_t)argc + 1, sizeof *files);
    args = calloc((size_t)argc + 2, sizeof *args);
    load = calloc((size_t)ranks, sizeof *load);
    if (!files || !args || !load) MPI_Abort(MPI_COMM_WORLD, 1);

    args[0] = "gpucc";
    for (i = 1; i < argc; i++) {
        size_t len = strlen(argv[i]);
        if (strcmp(argv[i], "--gpucc") == 0 && i + 1 < argc) { args[0] = argv[++i]; continue; }
        if (argv[i][0] != '-' && len > 2 && strcmp(argv[i] + len - 2, ".c") == 0) {
            struct stat st;
            files[nfiles].path = argv[i];
            files[nfiles].size = stat(argv[i], &st) == 0 ? (long)st.st_size : 0;
            files[nfiles].index = nfiles;
            nfiles++;
            continue;
        }
        if (strcmp(argv[i], "--outdir") == 0) outdir = 1;
        args[nargs++] = argv[i];
    }
    if (!outdir || nfiles == 0) {
        if (rank == 0) fprintf(stderr, "usage: mpirun -np N gpucc-mpi [--gpucc path] --outdir DIR [options] files.c...\n");
        MPI_Finalize();
        return 2;
    }

    /* Largest file first, always to the rank with the least work. */
    qsort(files, (size_t)nfiles, sizeof *files, by_size);
    for (i = 0; i < nfiles; i++) {
        int best = 0;
        for (k = 1; k < ranks; k++) if (load[k] < load[best]) best = k;
        load[best] += files[i].size + 4096;   /* 4096: headers cost something for small files too */
        if (best == rank) { args[nargs++] = (char *)files[i].path; mine++; }
    }
    args[nargs] = NULL;

    MPI_Barrier(MPI_COMM_WORLD);
    t = MPI_Wtime();
    if (mine) rc = run(args);
    if (rc) fprintf(stderr, "gpucc-mpi: rank %d failed with status %d on %d files\n", rank, rc, mine);
    MPI_Allreduce(&rc, &worst, 1, MPI_INT, MPI_MAX, MPI_COMM_WORLD);
    t = MPI_Wtime() - t;
    if (rank == 0) printf("gpucc-mpi: %d files on %d ranks, %.3f s%s\n", nfiles, ranks, t, worst ? ", FAILED" : "");
    MPI_Finalize();
    return worst ? 1 : 0;
}
