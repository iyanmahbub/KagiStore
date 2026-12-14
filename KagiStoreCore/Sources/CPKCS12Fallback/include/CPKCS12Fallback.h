// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_PKCS12_FALLBACK_H
#define KAGI_PKCS12_FALLBACK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct kagi_p12_certificates kagi_p12_certificates;

/// Parses an encrypted PKCS#12 identity with OpenSSL and returns its leaf and CA chain as DER.
/// Returns zero on success, -2 for an invalid password, and -1 for malformed/unsupported input.
int32_t kagi_p12_parse_openssl(
    const uint8_t *bytes,
    size_t length,
    const char *password,
    kagi_p12_certificates **result
);
size_t kagi_p12_certificate_count(const kagi_p12_certificates *result);
const uint8_t *kagi_p12_certificate_der(
    const kagi_p12_certificates *result,
    size_t index,
    size_t *length
);
void kagi_p12_certificates_free(kagi_p12_certificates *result);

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
