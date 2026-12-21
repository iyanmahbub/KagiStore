// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_PKCS12_FALLBACK_H
#define KAGI_PKCS12_FALLBACK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Re-encrypts an identity using PBES2/AES-256 and SHA-256 integrity, returning DER bytes.
int32_t kagi_p12_reprotect_openssl(
    const uint8_t *bytes,
    size_t length,
    const char *old_password,
    const char *new_password,
    uint8_t **output,
    size_t *output_length
);
void kagi_p12_data_free(uint8_t *bytes);

#ifdef __cplusplus
}
#endif

#endif
