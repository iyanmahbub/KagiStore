// Copyright (c) KagiStore. All rights reserved.

#include <compression.h>
#include "CCompression.h"
#include <errno.h>
#include <limits.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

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

size_t kagi_compression_decode_stream_buffer(
    uint8_t *destination,
    size_t destination_capacity,
    const uint8_t *source,
    size_t source_length,
    int32_t identifier
) {
    compression_algorithm algorithm;
    if (destination == NULL || source == NULL || !resolve_algorithm(identifier, &algorithm)) {
        return 0;
    }
    compression_stream stream = {0};
    if (compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm)
        != COMPRESSION_STATUS_OK) {
        return 0;
    }
    stream.src_ptr = source;
    stream.src_size = source_length;
    size_t total_output = 0;
    compression_status status = COMPRESSION_STATUS_OK;
    while (status == COMPRESSION_STATUS_OK && total_output < destination_capacity) {
        stream.dst_ptr = destination + total_output;
        stream.dst_size = destination_capacity - total_output;
        size_t available = stream.dst_size;
        size_t source_remaining = stream.src_size;
        status = compression_stream_process(&stream, COMPRESSION_STREAM_FINALIZE);
        total_output += available - stream.dst_size;
        if (status == COMPRESSION_STATUS_OK
            && available == stream.dst_size
            && source_remaining == stream.src_size) {
            break;
        }
    }
    compression_stream_destroy(&stream);
    return status == COMPRESSION_STATUS_END ? total_output : 0;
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

static int write_all(int32_t fd, const uint8_t *buffer, size_t length) {
    size_t written = 0;
    while (written < length) {
        ssize_t result = write(fd, buffer + written, length - written);
        if (result < 0 && errno == EINTR) continue;
        if (result <= 0) return 0;
        written += (size_t)result;
    }
    return 1;
}

int32_t kagi_compression_decode_fd_region(
    int32_t source_fd,
    uint64_t source_offset,
    uint64_t source_length,
    int32_t destination_fd,
    uint64_t maximum_output,
    uint64_t *decoded_length
) {
    if (decoded_length == NULL) return -1;
    *decoded_length = 0;

    compression_stream stream = {0};
    if (compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        != COMPRESSION_STATUS_OK) {
        return -1;
    }

    uint8_t input[64 * 1024];
    uint8_t output[64 * 1024];
    uint64_t unread = source_length;
    uint64_t next_offset = source_offset;
    uint64_t total_output = 0;
    int32_t result = 0;

    for (;;) {
        if (stream.src_size == 0 && unread > 0) {
            size_t requested = unread < sizeof(input) ? (size_t)unread : sizeof(input);
            ssize_t count;
            do {
                count = pread(source_fd, input, requested, (off_t)next_offset);
            } while (count < 0 && errno == EINTR);
            if (count <= 0) {
                result = -2;
                break;
            }
            stream.src_ptr = input;
            stream.src_size = (size_t)count;
            unread -= (uint64_t)count;
            next_offset += (uint64_t)count;
        }

        stream.dst_ptr = output;
        stream.dst_size = sizeof(output);
        int finalize = unread == 0 ? COMPRESSION_STREAM_FINALIZE : 0;
        compression_status status = compression_stream_process(&stream, finalize);
        size_t produced = sizeof(output) - stream.dst_size;
        if (total_output > maximum_output
            || (uint64_t)produced > maximum_output - total_output) {
            result = -3;
            break;
        }
        if (produced > 0 && !write_all(destination_fd, output, produced)) {
            result = -2;
            break;
        }
        total_output += (uint64_t)produced;

        if (status == COMPRESSION_STATUS_END) break;
        if (status == COMPRESSION_STATUS_ERROR) {
            result = -1;
            break;
        }
        if (produced == 0 && stream.src_size == 0 && unread == 0) {
            result = -1;
            break;
        }
    }

    compression_stream_destroy(&stream);
    if (result == 0) *decoded_length = total_output;
    return result;
}

int32_t kagi_compression_encode_raw_fd_region(
    int32_t source_fd,
    uint64_t source_offset,
    uint64_t source_length,
    int32_t destination_fd,
    kagi_compression_cancel_callback cancel_callback,
    void *cancel_context,
    uint64_t *encoded_length,
    uint32_t *crc32_value
) {
    if (encoded_length == NULL || crc32_value == NULL
        || source_offset > (uint64_t)INT64_MAX
        || source_length > (uint64_t)INT64_MAX - source_offset) {
        return -3;
    }
    *encoded_length = 0;
    *crc32_value = 0;

    struct stat before;
    if (fstat(source_fd, &before) != 0 || !S_ISREG(before.st_mode)
        || before.st_size < 0
        || (uint64_t)before.st_size != source_offset + source_length) {
        return -2;
    }
    if (cancel_callback != NULL && cancel_callback(cancel_context) != 0) return -4;

    z_stream stream = {0};
    int status = deflateInit2(
        &stream,
        Z_DEFAULT_COMPRESSION,
        Z_DEFLATED,
        -MAX_WBITS,
        8,
        Z_DEFAULT_STRATEGY
    );
    if (status != Z_OK) return -1;

    uint8_t input[64 * 1024];
    uint8_t output[64 * 1024];
    uint64_t unread = source_length;
    uint64_t next_offset = source_offset;
    uint64_t total_output = 0;
    uLong crc = crc32(0L, Z_NULL, 0);
    int32_t result = 0;

    for (;;) {
        if (cancel_callback != NULL && cancel_callback(cancel_context) != 0) {
            result = -4;
            break;
        }
        if (stream.avail_in == 0 && unread > 0) {
            size_t requested = unread < sizeof(input) ? (size_t)unread : sizeof(input);
            ssize_t count;
            do {
                count = pread(source_fd, input, requested, (off_t)next_offset);
            } while (count < 0 && errno == EINTR);
            if (count <= 0) {
                result = -2;
                break;
            }
            crc = crc32(crc, input, (uInt)count);
            stream.next_in = input;
            stream.avail_in = (uInt)count;
            unread -= (uint64_t)count;
            next_offset += (uint64_t)count;
        }

        stream.next_out = output;
        stream.avail_out = (uInt)sizeof(output);
        // Finish as soon as the last byte has been *read*, not once the
        // compressor has drained it: zlib buffers a whole small file rather
        // than emitting anything under Z_NO_FLUSH, and a pass that consumed the
        // last input while producing no output is not a stall — it is the point
        // where the stream has to be finished.
        int flush = unread == 0 ? Z_FINISH : Z_NO_FLUSH;
        status = deflate(&stream, flush);
        size_t produced = sizeof(output) - stream.avail_out;
        if (total_output > UINT64_MAX - (uint64_t)produced) {
            result = -3;
            break;
        }
        if (produced > 0 && !write_all(destination_fd, output, produced)) {
            result = -2;
            break;
        }
        total_output += (uint64_t)produced;

        if (status == Z_STREAM_END) break;
        if (status != Z_OK) {
            result = -1;
            break;
        }
        if (produced == 0 && stream.avail_in == 0 && unread == 0) {
            result = -1;
            break;
        }
    }

    int end_status = deflateEnd(&stream);
    if (result == 0 && end_status != Z_OK) result = -1;
    if (result != 0) return result;

    struct stat after;
    if (fstat(source_fd, &after) != 0 || after.st_dev != before.st_dev
        || after.st_ino != before.st_ino || after.st_size != before.st_size
        || after.st_mtime != before.st_mtime) {
        return -2;
    }
    *encoded_length = total_output;
    *crc32_value = (uint32_t)crc;
    return 0;
}
