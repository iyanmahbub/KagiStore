// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_NATIVE_SIGNER_H
#define KAGI_NATIVE_SIGNER_H

#include "CNativeHookRuntime.h"
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef int32_t kagi_native_status_t;

#define KAGI_NATIVE_STATUS_OK ((kagi_native_status_t)0)
#define KAGI_NATIVE_STATUS_INVALID_ARGUMENT ((kagi_native_status_t)1)
#define KAGI_NATIVE_STATUS_INVALID_IDENTITY ((kagi_native_status_t)2)
#define KAGI_NATIVE_STATUS_MALFORMED_DATA ((kagi_native_status_t)3)
#define KAGI_NATIVE_STATUS_UNSUPPORTED_KEY ((kagi_native_status_t)4)
#define KAGI_NATIVE_STATUS_CRYPTO_FAILURE ((kagi_native_status_t)5)
#define KAGI_NATIVE_STATUS_ALLOCATION_FAILURE ((kagi_native_status_t)6)

typedef struct kagi_native_buffer {
    uint8_t *bytes;
    size_t length;
} kagi_native_buffer_t;

typedef struct kagi_native_macho_info {
    uint32_t file_type;
    uint32_t load_command_count;
    uint32_t architecture_count;
    uint8_t is_64_bit;
    uint8_t is_fat;
    uint8_t has_code_signature;
    uint8_t reserved;
} kagi_native_macho_info_t;

typedef struct kagi_native_zip_info {
    uint64_t entry_count;
    uint64_t central_directory_offset;
    uint64_t central_directory_size;
    uint8_t is_zip64;
    uint8_t reserved[7];
} kagi_native_zip_info_t;

kagi_native_status_t kagi_native_sha256(
    const uint8_t *input,
    size_t input_length,
    uint8_t output[32]
);

kagi_native_status_t kagi_native_macho_inspect(
    const uint8_t *input,
    size_t input_length,
    kagi_native_macho_info_t *output
);

kagi_native_status_t kagi_native_zip_inspect(
    const uint8_t *input,
    size_t input_length,
    kagi_native_zip_info_t *output
);

kagi_native_status_t kagi_native_create_detached_cms(
    const uint8_t *pkcs12_bytes,
    size_t pkcs12_length,
    const char *passphrase,
    const uint8_t *content_bytes,
    size_t content_length,
    kagi_native_buffer_t *output
);

void kagi_native_buffer_release(kagi_native_buffer_t *buffer);

#ifdef __cplusplus
}
#endif

#endif
