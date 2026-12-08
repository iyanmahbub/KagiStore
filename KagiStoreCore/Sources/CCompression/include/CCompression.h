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

size_t kagi_compression_encode_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t algorithm
);

#endif
