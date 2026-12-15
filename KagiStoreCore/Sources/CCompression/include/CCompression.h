// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_STORE_C_COMPRESSION_H
#define KAGI_STORE_C_COMPRESSION_H

#include <stddef.h>
#include <stdint.h>

#define KAGI_COMPRESSION_ZLIB 0
#define KAGI_COMPRESSION_LZMA 1

size_t kagi_compression_decode_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t algorithm
);

size_t kagi_compression_decode_stream_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t algorithm
);

size_t kagi_compression_encode_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t algorithm
);

/// Streams one compressed file region to a file descriptor without buffering the decoded entry.
/// Returns 0 on success, -1 for malformed/unsupported compression, -2 for I/O failure,
/// and -3 when the decoded output exceeds `maximum_output`.
int32_t kagi_compression_decode_fd_region(
    int32_t source_fd,
    uint64_t source_offset,
    uint64_t source_length,
    int32_t destination_fd,
    uint64_t maximum_output,
    uint64_t *decoded_length
);

#endif
