// Copyright (c) KagiStore. All rights reserved.
// Narrow OpenSSL BIGNUM bridge for GrandSlam SRP. Swift receives only the
// client public value and SHA-256(S); BIGNUM handles and raw S remain in C.

#include "CSRP.h"

#include <OpenSSL/bn.h>
#include <OpenSSL/crypto.h>
#include <OpenSSL/evp.h>

#include <limits.h>
#include <stdlib.h>

struct kagi_srp_context {
    BIGNUM *modulus;
    BIGNUM *private_exponent;
    BIGNUM *generator;
    size_t width;
};

static BIGNUM *number_from_bytes(const uint8_t *bytes, size_t length) {
    if (bytes == NULL || length == 0 || length > INT_MAX) return NULL;
    return BN_bin2bn(bytes, (int)length, NULL);
}

int32_t kagi_srp_begin(
    const uint8_t *modulus,
    size_t modulus_length,
    kagi_srp_context **context,
    uint8_t **client_public,
    size_t *client_public_length
) {
    if (context == NULL || client_public == NULL || client_public_length == NULL) return -1;
    *context = NULL;
    *client_public = NULL;
    *client_public_length = 0;
    if (modulus == NULL || modulus_length < 128 || modulus_length > 1024
        || modulus_length > INT_MAX) return -1;

    kagi_srp_context *state = calloc(1, sizeof(*state));
    if (state == NULL) return -2;
    state->modulus = number_from_bytes(modulus, modulus_length);
    state->private_exponent = BN_secure_new();
    state->generator = BN_new();
    state->width = modulus_length;
    BIGNUM *public_value = BN_new();
    BN_CTX *bn_context = BN_CTX_secure_new();
    uint8_t *public_bytes = NULL;
    int32_t status = -2;

    if (state->modulus == NULL || state->private_exponent == NULL
        || state->generator == NULL || public_value == NULL || bn_context == NULL) goto cleanup;
    if (BN_num_bits(state->modulus) < 1024 || BN_num_bits(state->modulus) > 8192
        || BN_is_negative(state->modulus) || !BN_is_odd(state->modulus)
        || BN_set_word(state->generator, 2) != 1
        || BN_priv_rand(state->private_exponent, 256, BN_RAND_TOP_ONE, BN_RAND_BOTTOM_ANY) != 1) goto cleanup;

    BN_set_flags(state->private_exponent, BN_FLG_CONSTTIME);
    if (BN_mod_exp_mont_consttime(public_value, state->generator,
                                  state->private_exponent, state->modulus,
                                  bn_context, NULL) != 1) goto cleanup;
    public_bytes = malloc(modulus_length);
    if (public_bytes == NULL
        || BN_bn2binpad(public_value, public_bytes, (int)modulus_length) != (int)modulus_length) goto cleanup;

    *context = state;
    *client_public = public_bytes;
    *client_public_length = modulus_length;
    state = NULL;
    public_bytes = NULL;
    status = 0;

cleanup:
    if (public_bytes != NULL) free(public_bytes);
    BN_clear_free(public_value);
    BN_CTX_free(bn_context);
    if (state != NULL) kagi_srp_context_free(state);
    return status;
}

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
) {
    if (session_key == NULL || session_key_length == NULL) return -1;
    *session_key_length = 0;
    if (session_key_capacity > 0) OPENSSL_cleanse(session_key, session_key_capacity);
    if (context == NULL || context->modulus == NULL || context->private_exponent == NULL
        || server_public == NULL || verifier_exponent == NULL || multiplier == NULL
        || scrambling_parameter == NULL || server_public_length == 0
        || verifier_exponent_length == 0 || multiplier_length == 0
        || scrambling_parameter_length == 0 || session_key_capacity < 32) return -1;

    BIGNUM *B = number_from_bytes(server_public, server_public_length);
    BIGNUM *x = number_from_bytes(verifier_exponent, verifier_exponent_length);
    BIGNUM *k = number_from_bytes(multiplier, multiplier_length);
    BIGNUM *u = number_from_bytes(scrambling_parameter, scrambling_parameter_length);
    BIGNUM *gx = BN_secure_new();
    BIGNUM *kgx = BN_secure_new();
    BIGNUM *difference = BN_secure_new();
    BIGNUM *ux = BN_secure_new();
    BIGNUM *exponent = BN_secure_new();
    BIGNUM *shared_secret = BN_secure_new();
    BIGNUM *reduced_B = BN_new();
    BN_CTX *bn_context = BN_CTX_secure_new();
    uint8_t *secret_bytes = NULL;
    unsigned int digest_length = 0;
    int32_t status = -2;

    if (B == NULL || x == NULL || k == NULL || u == NULL || gx == NULL
        || kgx == NULL || difference == NULL || ux == NULL || exponent == NULL
        || shared_secret == NULL || reduced_B == NULL || bn_context == NULL) goto cleanup;
    if (BN_is_zero(x) || BN_is_zero(k) || BN_is_zero(u)
        || BN_nnmod(reduced_B, B, context->modulus, bn_context) != 1
        || BN_is_zero(reduced_B)) goto cleanup;

    BN_set_flags(x, BN_FLG_CONSTTIME);
    if (BN_mod_exp_mont_consttime(gx, context->generator, x,
                                  context->modulus, bn_context, NULL) != 1
        || BN_mod_mul(kgx, k, gx, context->modulus, bn_context) != 1
        || BN_mod_sub(difference, B, kgx, context->modulus, bn_context) != 1
        || BN_is_zero(difference)
        || BN_mul(ux, u, x, bn_context) != 1
        || BN_add(exponent, context->private_exponent, ux) != 1) goto cleanup;
    BN_set_flags(exponent, BN_FLG_CONSTTIME);
    if (BN_mod_exp_mont_consttime(shared_secret, difference, exponent,
                                  context->modulus, bn_context, NULL) != 1
        || BN_is_zero(shared_secret)) goto cleanup;

    secret_bytes = malloc(context->width);
    if (secret_bytes == NULL
        || BN_bn2binpad(shared_secret, secret_bytes, (int)context->width) != (int)context->width
        || EVP_Digest(secret_bytes, context->width, session_key, &digest_length,
                      EVP_sha256(), NULL) != 1 || digest_length != 32) goto cleanup;
    *session_key_length = 32;
    status = 0;

cleanup:
    if (secret_bytes != NULL) {
        OPENSSL_cleanse(secret_bytes, context->width);
        free(secret_bytes);
    }
    if (status != 0) OPENSSL_cleanse(session_key, session_key_capacity);
    BN_clear_free(B);
    BN_clear_free(x);
    BN_clear_free(k);
    BN_clear_free(u);
    BN_clear_free(gx);
    BN_clear_free(kgx);
    BN_clear_free(difference);
    BN_clear_free(ux);
    BN_clear_free(exponent);
    BN_clear_free(shared_secret);
    BN_clear_free(reduced_B);
    BN_CTX_free(bn_context);
    return status;
}

void kagi_srp_context_free(kagi_srp_context *context) {
    if (context == NULL) return;
    BN_clear_free(context->modulus);
    BN_clear_free(context->private_exponent);
    BN_clear_free(context->generator);
    OPENSSL_cleanse(context, sizeof(*context));
    free(context);
}

void kagi_srp_data_free(uint8_t *bytes, size_t length) {
    if (bytes == NULL) return;
    OPENSSL_cleanse(bytes, length);
    free(bytes);
}

void kagi_srp_secure_clear(uint8_t *bytes, size_t length) {
    if (bytes != NULL) OPENSSL_cleanse(bytes, length);
}
