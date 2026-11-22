#ifndef KAGI_SUBSTRATE_LOADER_H
#define KAGI_SUBSTRATE_LOADER_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Decompresses a Zstandard (RFC 8878) stream into a newly malloc'd buffer.
/// Returns 0 on success and sets *out_buf / *out_len (caller frees *out_buf with free()), or -1 on error.
int kagi_zstd_decompress(
    const uint8_t *src,
    size_t src_len,
    uint8_t **out_buf,
    size_t *out_len
);

#ifdef __cplusplus
}
#endif

#endif /* KAGI_SUBSTRATE_LOADER_H */
