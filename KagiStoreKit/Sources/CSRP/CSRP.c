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


// MARK: - Apple RemotePairing Pair-Setup SRP server

struct kagi_pair_setup_context {
    BIGNUM *modulus;
    BIGNUM *private_exponent;
    BIGNUM *verifier;
    BIGNUM *server_public;
    size_t width;
    uint8_t salt[16];
    uint8_t server_proof[EVP_MAX_MD_SIZE];
    size_t server_proof_length;
};

static const char *PAIR_SETUP_MODULUS_HEX =
    "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74"
    "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437"
    "4FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
    "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF05"
    "98DA48361C55D39A69163FA8FD24CF5F83655D23DCA3AD961C62F356208552BB"
    "9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B"
    "E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF695581718"
    "3995497CEA956AE515D2261898FA051015728E5A8AAAC42DAD33170D04507A33"
    "A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7"
    "ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864"
    "D87602733EC86A64521F2B18177B200CBBE117577A615D6C770988C0BAD946E2"
    "08E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF";

static int digest_sha512(const uint8_t *bytes, size_t length, uint8_t output[64]) {
    unsigned int output_length = 0;
    return EVP_Digest(bytes, length, output, &output_length, EVP_sha512(), NULL) == 1
        && output_length == 64;
}

static int digest_parts_sha512(
    const uint8_t *a, size_t a_length,
    const uint8_t *b, size_t b_length,
    const uint8_t *c, size_t c_length,
    uint8_t output[64]
) {
    EVP_MD_CTX *md = EVP_MD_CTX_new();
    unsigned int output_length = 0;
    int ok = md != NULL
        && EVP_DigestInit_ex(md, EVP_sha512(), NULL) == 1
        && (a_length == 0 || EVP_DigestUpdate(md, a, a_length) == 1)
        && (b_length == 0 || EVP_DigestUpdate(md, b, b_length) == 1)
        && (c_length == 0 || EVP_DigestUpdate(md, c, c_length) == 1)
        && EVP_DigestFinal_ex(md, output, &output_length) == 1
        && output_length == 64;
    EVP_MD_CTX_free(md);
    return ok;
}

static int bn_minimal_bytes(const BIGNUM *number, uint8_t *output, size_t capacity, size_t *length) {
    if (number == NULL || output == NULL || length == NULL || BN_is_negative(number)) return 0;
    int bytes = BN_num_bytes(number);
    if (bytes <= 0 || (size_t)bytes > capacity) return 0;
    if (BN_bn2bin(number, output) != bytes) return 0;
    *length = (size_t)bytes;
    return 1;
}

int32_t kagi_pair_setup_begin(
    const uint8_t *salt, size_t salt_length,
    const uint8_t *setup_code, size_t setup_code_length,
    kagi_pair_setup_context **context,
    uint8_t **server_public, size_t *server_public_length
) {
    if (context == NULL || server_public == NULL || server_public_length == NULL) return -1;
    *context = NULL;
    *server_public = NULL;
    *server_public_length = 0;
    if (salt == NULL || salt_length != 16 || setup_code == NULL
        || setup_code_length == 0 || setup_code_length > 64) return -1;

    kagi_pair_setup_context *state = calloc(1, sizeof(*state));
    if (state == NULL) return -2;
    state->width = 384;
    memcpy(state->salt, salt, 16);
    BN_CTX *bn_context = BN_CTX_secure_new();
    BIGNUM *generator = BN_new();
    BIGNUM *multiplier = BN_new();
    BIGNUM *x = BN_secure_new();
    BIGNUM *temporary = BN_secure_new();
    BIGNUM *power = BN_secure_new();
    uint8_t n_bytes[384], g_bytes[384], inner_digest[64], x_digest[64];
    uint8_t multiplier_digest[64], *public_bytes = NULL;
    int32_t status = -2;
    memset(n_bytes, 0, sizeof(n_bytes));
    memset(g_bytes, 0, sizeof(g_bytes));
    memset(inner_digest, 0, sizeof(inner_digest));
    memset(x_digest, 0, sizeof(x_digest));
    memset(multiplier_digest, 0, sizeof(multiplier_digest));

    if (BN_hex2bn(&state->modulus, PAIR_SETUP_MODULUS_HEX) == 0
        || (state->private_exponent = BN_secure_new()) == NULL
        || (state->verifier = BN_secure_new()) == NULL
        || (state->server_public = BN_new()) == NULL
        || bn_context == NULL || generator == NULL || multiplier == NULL
        || x == NULL || temporary == NULL || power == NULL) goto cleanup;
    if (BN_num_bits(state->modulus) != 3072 || BN_set_word(generator, 5) != 1
        || BN_bn2binpad(state->modulus, n_bytes, sizeof(n_bytes)) != (int)sizeof(n_bytes)
        || BN_bn2binpad(generator, g_bytes, sizeof(g_bytes)) != (int)sizeof(g_bytes)) goto cleanup;

    // x = H(s | H("Pair-Setup" ":" code)), with SHA-512.
    EVP_MD_CTX *inner = EVP_MD_CTX_new();
    unsigned int inner_length = 0;
    static const uint8_t user_and_separator[] = "Pair-Setup:";
    int inner_ok = inner != NULL
        && EVP_DigestInit_ex(inner, EVP_sha512(), NULL) == 1
        && EVP_DigestUpdate(inner, user_and_separator, sizeof(user_and_separator) - 1) == 1
        && EVP_DigestUpdate(inner, setup_code, setup_code_length) == 1
        && EVP_DigestFinal_ex(inner, inner_digest, &inner_length) == 1
        && inner_length == 64;
    EVP_MD_CTX_free(inner);
    if (!inner_ok || !digest_parts_sha512(salt, salt_length, inner_digest, 64, NULL, 0, x_digest)
        || BN_bin2bn(x_digest, 64, x) == NULL
        || BN_mod_exp_mont_consttime(state->verifier, generator, x, state->modulus, bn_context, NULL) != 1) goto cleanup;

    // k = H(N | PAD(g)); the pair-setup group uses a 384-byte padded generator.
    if (!digest_parts_sha512(n_bytes, sizeof(n_bytes), g_bytes, sizeof(g_bytes), NULL, 0, multiplier_digest)
        || BN_bin2bn(multiplier_digest, 64, multiplier) == NULL) goto cleanup;

    BN_set_flags(state->private_exponent, BN_FLG_CONSTTIME);
    int generated = 0;
    for (int attempt = 0; attempt < 32; attempt++) {
        uint8_t random_exponent[32];
        if (RAND_bytes(random_exponent, sizeof(random_exponent)) != 1
            || BN_bin2bn(random_exponent, sizeof(random_exponent), state->private_exponent) == NULL) {
            OPENSSL_cleanse(random_exponent, sizeof(random_exponent));
            goto cleanup;
        }
        OPENSSL_cleanse(random_exponent, sizeof(random_exponent));
        if (BN_is_zero(state->private_exponent)
            || BN_mod_exp_mont_consttime(power, generator, state->private_exponent,
                                         state->modulus, bn_context, NULL) != 1
            || BN_mod_mul(temporary, multiplier, state->verifier, state->modulus, bn_context) != 1
            || BN_mod_add(state->server_public, temporary, power, state->modulus, bn_context) != 1) goto cleanup;
        if (BN_num_bytes(state->server_public) == (int)state->width) {
            generated = 1;
            break;
        }
    }
    if (!generated) goto cleanup;
    public_bytes = malloc(state->width);
    if (public_bytes == NULL
        || BN_bn2binpad(state->server_public, public_bytes, (int)state->width) != (int)state->width) goto cleanup;

    *context = state;
    *server_public = public_bytes;
    *server_public_length = state->width;
    state = NULL;
    public_bytes = NULL;
    status = 0;

cleanup:
    if (public_bytes != NULL) {
        OPENSSL_cleanse(public_bytes, state ? state->width : 0);
        free(public_bytes);
    }
    BN_CTX_free(bn_context);
    BN_free(generator);
    BN_clear_free(multiplier);
    BN_clear_free(x);
    BN_clear_free(temporary);
    BN_clear_free(power);
    OPENSSL_cleanse(n_bytes, sizeof(n_bytes));
    OPENSSL_cleanse(g_bytes, sizeof(g_bytes));
    OPENSSL_cleanse(inner_digest, sizeof(inner_digest));
    OPENSSL_cleanse(x_digest, sizeof(x_digest));
    OPENSSL_cleanse(multiplier_digest, sizeof(multiplier_digest));
    if (state != NULL) kagi_pair_setup_context_free(state);
    return status;
}

int32_t kagi_pair_setup_finish(
    kagi_pair_setup_context *context,
    const uint8_t *client_public, size_t client_public_length,
    const uint8_t *client_proof, size_t client_proof_length,
    uint8_t *session_key, size_t session_key_capacity,
    uint8_t *server_proof, size_t server_proof_capacity,
    size_t *proof_length
) {
    if (proof_length == NULL || session_key == NULL || server_proof == NULL) return -1;
    *proof_length = 0;
    if (session_key_capacity > 0) OPENSSL_cleanse(session_key, session_key_capacity);
    if (server_proof_capacity > 0) OPENSSL_cleanse(server_proof, server_proof_capacity);
    if (context == NULL || client_public == NULL || client_proof == NULL
        || client_public_length == 0 || client_public_length > context->width
        || client_proof_length != 64 || session_key_capacity < 64
        || server_proof_capacity < 64) return -1;

    BN_CTX *bn_context = BN_CTX_secure_new();
    BIGNUM *A = number_from_bytes(client_public, client_public_length);
    BIGNUM *u = BN_secure_new();
    BIGNUM *vu = BN_secure_new();
    BIGNUM *base = BN_secure_new();
    BIGNUM *shared = BN_secure_new();
    uint8_t padded_A[384], padded_B[384], n_bytes[384], g_bytes[384];
    uint8_t u_digest[64], key[64], h_n[64], h_g[64], xor_hash[64], h_user[64];
    uint8_t expected_proof[64], *minimal_A = NULL, *minimal_S = NULL;
    size_t minimal_A_length = 0, minimal_S_length = 0;
    int32_t status = -2;
    memset(padded_A, 0, sizeof(padded_A));
    memset(padded_B, 0, sizeof(padded_B));
    memset(n_bytes, 0, sizeof(n_bytes));
    memset(g_bytes, 0, sizeof(g_bytes));
    memset(u_digest, 0, sizeof(u_digest));
    memset(key, 0, sizeof(key));
    memset(h_n, 0, sizeof(h_n));
    memset(h_g, 0, sizeof(h_g));
    memset(xor_hash, 0, sizeof(xor_hash));
    memset(h_user, 0, sizeof(h_user));
    memset(expected_proof, 0, sizeof(expected_proof));

    if (bn_context == NULL || A == NULL || u == NULL || vu == NULL || base == NULL || shared == NULL
        || BN_is_zero(A) || BN_is_negative(A)
        || BN_nnmod(base, A, context->modulus, bn_context) != 1 || BN_is_zero(base)
        || BN_bn2binpad(context->modulus, n_bytes, sizeof(n_bytes)) != (int)sizeof(n_bytes)
        || BN_bn2binpad(context->server_public, padded_B, sizeof(padded_B)) != (int)sizeof(padded_B)
        || BN_bn2binpad(BN_value_one(), g_bytes, sizeof(g_bytes)) != (int)sizeof(g_bytes)) goto cleanup;
    // Replace the temporary one with the RFC generator g=5.
    g_bytes[sizeof(g_bytes) - 1] = 5;
    if (BN_bn2binpad(A, padded_A, sizeof(padded_A)) != (int)sizeof(padded_A)
        || !digest_parts_sha512(padded_A, sizeof(padded_A), padded_B, sizeof(padded_B), NULL, 0, u_digest)
        || BN_bin2bn(u_digest, sizeof(u_digest), u) == NULL || BN_is_zero(u)) goto cleanup;

    if (BN_mod_exp_mont_consttime(vu, context->verifier, u, context->modulus, bn_context, NULL) != 1
        || BN_mod_mul(base, A, vu, context->modulus, bn_context) != 1
        || BN_mod_exp_mont_consttime(shared, base, context->private_exponent,
                                     context->modulus, bn_context, NULL) != 1
        || BN_is_zero(shared)) goto cleanup;
    minimal_S = malloc(context->width);
    if (minimal_S == NULL || !bn_minimal_bytes(shared, minimal_S, context->width, &minimal_S_length)
        || !digest_sha512(minimal_S, minimal_S_length, key)) goto cleanup;

    // M1 = H(H(N) xor H(g) | H("Pair-Setup") | salt | minimal(A) | B | K).
    if (!digest_sha512(n_bytes, sizeof(n_bytes), h_n)
        || !digest_sha512((const uint8_t *)"\x05", 1, h_g)) goto cleanup;
    for (size_t i = 0; i < 64; i++) xor_hash[i] = h_n[i] ^ h_g[i];
    if (!digest_sha512((const uint8_t *)"Pair-Setup", 10, h_user)) goto cleanup;
    minimal_A = malloc(context->width);
    if (minimal_A == NULL || !bn_minimal_bytes(A, minimal_A, context->width, &minimal_A_length)) goto cleanup;
    EVP_MD_CTX *proof = EVP_MD_CTX_new();
    unsigned int proof_size = 0;
    int proof_ok = proof != NULL
        && EVP_DigestInit_ex(proof, EVP_sha512(), NULL) == 1
        && EVP_DigestUpdate(proof, xor_hash, 64) == 1
        && EVP_DigestUpdate(proof, h_user, 64) == 1
        && EVP_DigestUpdate(proof, context->salt, sizeof(context->salt)) == 1
        && EVP_DigestUpdate(proof, minimal_A, minimal_A_length) == 1
        && EVP_DigestUpdate(proof, padded_B, sizeof(padded_B)) == 1
        && EVP_DigestUpdate(proof, key, sizeof(key)) == 1
        && EVP_DigestFinal_ex(proof, expected_proof, &proof_size) == 1
        && proof_size == 64;
    EVP_MD_CTX_free(proof);
    if (!proof_ok || CRYPTO_memcmp(expected_proof, client_proof, 64) != 0) {
        status = -3;
        goto cleanup;
    }

    // M2 = H(minimal(A) | M1 | K).
    if (!digest_parts_sha512(minimal_A, minimal_A_length, expected_proof, 64, key, 64, server_proof)) goto cleanup;
    memcpy(session_key, key, 64);
    memcpy(context->server_proof, server_proof, 64);
    context->server_proof_length = 64;
    *proof_length = 64;
    status = 0;

cleanup:
    if (status != 0) {
        OPENSSL_cleanse(session_key, session_key_capacity);
        OPENSSL_cleanse(server_proof, server_proof_capacity);
    }
    if (minimal_A != NULL) {
        OPENSSL_cleanse(minimal_A, context->width);
        free(minimal_A);
    }
    if (minimal_S != NULL) {
        OPENSSL_cleanse(minimal_S, context->width);
        free(minimal_S);
    }
    BN_CTX_free(bn_context);
    BN_clear_free(A);
    BN_clear_free(u);
    BN_clear_free(vu);
    BN_clear_free(base);
    BN_clear_free(shared);
    OPENSSL_cleanse(padded_A, sizeof(padded_A));
    OPENSSL_cleanse(padded_B, sizeof(padded_B));
    OPENSSL_cleanse(n_bytes, sizeof(n_bytes));
    OPENSSL_cleanse(g_bytes, sizeof(g_bytes));
    OPENSSL_cleanse(u_digest, sizeof(u_digest));
    OPENSSL_cleanse(key, sizeof(key));
    OPENSSL_cleanse(h_n, sizeof(h_n));
    OPENSSL_cleanse(h_g, sizeof(h_g));
    OPENSSL_cleanse(xor_hash, sizeof(xor_hash));
    OPENSSL_cleanse(h_user, sizeof(h_user));
    OPENSSL_cleanse(expected_proof, sizeof(expected_proof));
    return status;
}

void kagi_pair_setup_context_free(kagi_pair_setup_context *context) {
    if (context == NULL) return;
    BN_clear_free(context->modulus);
    BN_clear_free(context->private_exponent);
    BN_clear_free(context->verifier);
    BN_clear_free(context->server_public);
    OPENSSL_cleanse(context, sizeof(*context));
    free(context);
}
