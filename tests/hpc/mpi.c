// MPI with OpenMP in every process: each has a part of the numbers. Then a few other kinds of messages.
#include <mpi.h>
#include <omp.h>
#include <string.h>
#include "check.h"

struct particle { double position[3]; int id; char name[4]; };

static void add_ids(void *in, void *inout, int *n, MPI_Datatype *type) {
    for (int i = 0; i < *n; i++) ((struct particle *)inout)[i].id += ((struct particle *)in)[i].id;
}

int main(int argc, char **argv) {
    int rank, size, provided, bad = 0, all_bad = 0;
    MPI_Init_thread(&argc, &argv, MPI_THREAD_FUNNELED, &provided);
    MPI_Comm_rank(MPI_COMM_WORLD, &rank);
    MPI_Comm_size(MPI_COMM_WORLD, &size);

    int *counts = malloc(size * sizeof *counts), *starts = malloc(size * sizeof *starts), threads = 0;
    for (int r = 0; r < size; r++) { starts[r] = (int)((long)N * r / size); counts[r] = (int)((long)N * (r + 1) / size) - starts[r]; }
    float *part = malloc((counts[rank] + 1) * sizeof *part), *y = rank ? NULL : malloc(N * sizeof *y);
    double sum = 0, total = 0, expected = 0;
    #pragma omp parallel for reduction(+:sum) reduction(max:threads)
    for (int i = 0; i < counts[rank]; i++) {
        part[i] = A * x_at(starts[rank] + i) + y_at(starts[rank] + i);
        sum += part[i];
        threads = omp_get_num_threads();
    }
    MPI_Gatherv(part, counts[rank], MPI_FLOAT, y, counts, starts, MPI_FLOAT, 0, MPI_COMM_WORLD);
    MPI_Allreduce(&sum, &total, 1, MPI_DOUBLE, MPI_SUM, MPI_COMM_WORLD);
    for (int i = 0; i < N; i++) expected += A * x_at(i) + y_at(i);
    bad |= total != expected;

    // A ring, with a type and an operation of our own
    struct particle mine = {{rank, rank + 0.5, -rank}, rank, "abc"}, got = {{0}}, folded;
    MPI_Datatype type, parts[3] = {MPI_DOUBLE, MPI_INT, MPI_CHAR};
    int lengths[3] = {3, 1, 4};
    MPI_Aint at[3] = {offsetof(struct particle, position), offsetof(struct particle, id), offsetof(struct particle, name)};
    MPI_Type_create_struct(3, lengths, at, parts, &type);
    MPI_Type_commit(&type);
    MPI_Request requests[2];
    MPI_Status states[2];
    const int before = (rank + size - 1) % size;
    MPI_Irecv(&got, 1, type, before, 7, MPI_COMM_WORLD, &requests[0]);
    MPI_Isend(&mine, 1, type, (rank + 1) % size, 7, MPI_COMM_WORLD, &requests[1]);
    MPI_Waitall(2, requests, states);
    bad |= got.id != before || got.position[1] != before + 0.5 || got.position[2] != -before || strcmp(got.name, "abc") || states[0].MPI_SOURCE != before || states[0].MPI_TAG != 7;
    MPI_Op op;
    MPI_Op_create(add_ids, 1, &op);
    MPI_Allreduce(&mine, &folded, 1, type, op, MPI_COMM_WORLD);
    bad |= folded.id != size * (size - 1) / 2;

    // Memory that others can write to
    int *shared, one = 1;
    MPI_Win window;
    MPI_Win_allocate(sizeof *shared, sizeof *shared, MPI_INFO_NULL, MPI_COMM_WORLD, &shared, &window);
    *shared = 0;
    MPI_Win_fence(0, window);
    for (int r = 0; r < size; r++) MPI_Accumulate(&one, 1, MPI_INT, r, 0, 1, MPI_INT, MPI_SUM, window);
    MPI_Win_fence(0, window);
    bad |= *shared != size;
    MPI_Win_free(&window);

    MPI_Op_free(&op);
    MPI_Type_free(&type);
    MPI_Reduce(&bad, &all_bad, 1, MPI_INT, MPI_SUM, 0, MPI_COMM_WORLD);
    if (!rank) {
        char what[100];
        snprintf(what, sizeof what, "%d processes with %d threads, %d with wrong messages", size, threads, all_bad);
        bad = check("MPI", what, y) || all_bad;
    }
    MPI_Bcast(&bad, 1, MPI_INT, 0, MPI_COMM_WORLD);
    MPI_Finalize();
    return bad;
}
