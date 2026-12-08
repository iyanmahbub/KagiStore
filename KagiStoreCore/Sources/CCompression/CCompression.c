// Copyright (c) KagiStore. All rights reserved.

#include "CCompression.h"
#include <compression.h>

static int resolve_algorithm(int32_t identifier, compression_algorithm *algorithm) {
    switch (identifier) {
        case KAGI_COMPRESSION_ZLIB:
            *algorithm = COMPRESSION_ZLIB;
            return 1;
        case KAGI_COMPRESSION_LZMA:
            *algorithm = COMPRESSION_LZMA;
            return 1;
        default:
            return 0;
    }
}

size_t kagi_compression_decode_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t identifier
) {
    compression_algorithm algorithm;
    if (!resolve_algorithm(identifier, &algorithm)) {
        return 0;
    }
    return compression_decode_buffer(
        destination,
        destination_capacity,
        source,
        source_length,
        NULL,
        algorithm
    );
}

size_t kagi_compression_encode_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t identifier
) {
    compression_algorithm algorithm;
    if (!resolve_algorithm(identifier, &algorithm)) {
        return 0;
    }
    return compression_encode_buffer(
        destination,
        destination_capacity,
        source,
        source_length,
        NULL,
        algorithm
    );
}
