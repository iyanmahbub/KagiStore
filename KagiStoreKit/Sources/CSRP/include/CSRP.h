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


typedef struct kagi_pair_setup_context kagi_pair_setup_context;

/// Starts the accessory/server side of Apple Pair-Setup SRP-6a (RFC 5054
/// 3072-bit group, generator 5, SHA-512). The setup code is consumed only
/// inside the native boundary; it is never returned or retained by Swift.
int32_t kagi_pair_setup_begin(
    const uint8_t *salt, size_t salt_length,
    const uint8_t *setup_code, size_t setup_code_length,
    kagi_pair_setup_context **context,
    uint8_t **server_public, size_t *server_public_length
);

/// Verifies the controller M3 proof and returns K and the accessory M4 proof.
/// The caller must compare the controller proof in constant time.
int32_t kagi_pair_setup_finish(
    kagi_pair_setup_context *context,
    const uint8_t *client_public, size_t client_public_length,
    const uint8_t *client_proof, size_t client_proof_length,
    uint8_t *session_key, size_t session_key_capacity,
    uint8_t *server_proof, size_t server_proof_capacity,
    size_t *proof_length
);

void kagi_pair_setup_context_free(kagi_pair_setup_context *context);

#ifdef __cplusplus
}
#endif

#endif
