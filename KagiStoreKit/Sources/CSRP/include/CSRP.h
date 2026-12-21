// Copyright (c) KagiStore. All rights reserved.

#ifndef KAGI_CSRP_H
#define KAGI_CSRP_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct kagi_srp_context kagi_srp_context;

/// Starts SRP by creating a fresh private exponent and client public A.
/// BIGNUM values remain behind this opaque C handle. The returned A buffer is
/// modulus-width, big-endian and allocated by this function.
int32_t kagi_srp_begin(
    const uint8_t *modulus,
    size_t modulus_length,
    kagi_srp_context **context,
    uint8_t **client_public,
    size_t *client_public_length
);

/// Completes SRP after receiving server B. Returns SHA-256(S) in a caller
/// buffer; the raw shared secret never leaves the C boundary.
int32_t kagi_srp_finish(
    kagi_srp_context *context,
    const uint8_t *server_public,
    size_t server_public_length,
    const uint8_t *verifier_exponent,
    size_t verifier_exponent_length,
    const uint8_t *multiplier,
    size_t multiplier_length,
    const uint8_t *scrambling_parameter,
    size_t scrambling_parameter_length,
    uint8_t *session_key,
    size_t session_key_capacity,
    size_t *session_key_length
);

/// Releases a context and clears its private exponent.
void kagi_srp_context_free(kagi_srp_context *context);
/// Releases a buffer allocated by `kagi_srp_begin`.
void kagi_srp_data_free(uint8_t *bytes, size_t length);
/// Clears caller-owned sensitive memory with OpenSSL's non-optimizable cleanse.
void kagi_srp_secure_clear(uint8_t *bytes, size_t length);

#ifdef __cplusplus
}
#endif

#endif
