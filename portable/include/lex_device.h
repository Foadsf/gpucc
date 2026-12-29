/* Interface between gpucc and a plugin that runs the data-parallel lexer on a device. Plain C.
 * Every function returns 0 on success. All pointers are host memory. A stage uses what the stages before
 * it left on the device; what the CPU needs next is copied back at the end of each stage. */
#ifndef GPUCC_LEX_DEVICE_H
#define GPUCC_LEX_DEVICE_H
#include <stdint.h>

struct gpucc_lex_device {
    const char *name;
    int (*reduce)(const char *src, uint32_t n, uint64_t *trans, uint32_t chunks);  /* k_dfa_chunk_reduce */
    int (*starts)(const uint64_t *prefix, uint32_t *starts);                       /* k_lex_find_starts */
    int (*count)(uint32_t *counts);                                                /* k_lex_count_chunks */
    int (*emit)(const uint32_t *offsets, uint32_t tokens,                          /* k_lex_emit_chunks */
                uint8_t *kind, uint32_t *off, uint32_t *len, uint16_t *flags);
    void (*release)(void);                                                         /* frees the buffers */
    const char *(*error)(void);                                                    /* text of the last failure */
};

/* The one symbol a plugin exports. want: part of a device name, or "" for the first GPU, then any device.
 * Returns NULL and sets *why if there is none. */
#define GPUCC_LEX_DEVICE_OPEN "gpucc_lex_device_open"
typedef const struct gpucc_lex_device *(*gpucc_lex_device_open_fn)(const char *want, const char **why);
#endif
