// Copyright (c) KagiStore. All rights reserved.
// Minimal OpenSSL boundary for protected PKCS#12 export. Import/parsing remains
// in KagiStoreKit's Swift PBES2 reader and platform Security APIs.

#include "CPKCS12Fallback.h"

#include <OpenSSL/err.h>
#include <OpenSSL/evp.h>
#include <OpenSSL/pkcs12.h>
#include <OpenSSL/provider.h>
#include <OpenSSL/x509.h>

#include <limits.h>
#include <pthread.h>
#include <stdlib.h>

static pthread_once_t provider_once = PTHREAD_ONCE_INIT;
static OSSL_PROVIDER *default_provider;
static OSSL_PROVIDER *legacy_provider;

static void load_providers(void) {
    default_provider = OSSL_PROVIDER_load(NULL, "default");
    legacy_provider = OSSL_PROVIDER_load(NULL, "legacy");
}

int32_t kagi_p12_reprotect_openssl(
    const uint8_t *bytes,
    size_t length,
    const char *old_password,
    const char *new_password,
    uint8_t **output,
    size_t *output_length
) {
    if (bytes == NULL || length == 0 || output == NULL || output_length == NULL) return -1;
    *output = NULL;
    *output_length = 0;
    if (length > INT_MAX) return -1;
    (void)pthread_once(&provider_once, load_providers);
    ERR_clear_error();

    BIO *input = BIO_new_mem_buf(bytes, (int)length);
    if (input == NULL) return -1;
    PKCS12 *source = d2i_PKCS12_bio(input, NULL);
    BIO_free(input);
    if (source == NULL) return -1;

    EVP_PKEY *private_key = NULL;
    X509 *certificate = NULL;
    STACK_OF(X509) *chain = NULL;
    const char *old_pass = old_password == NULL ? "" : old_password;
    const char *new_pass = new_password == NULL ? "" : new_password;
    int parsed = PKCS12_parse(source, old_pass, &private_key, &certificate, &chain);
    PKCS12_free(source);
    if (parsed != 1 || private_key == NULL || certificate == NULL) goto cleanup;

    PKCS12 *modern = PKCS12_create(
        new_pass, NULL, private_key, certificate, chain,
        NID_aes_256_cbc, NID_aes_256_cbc, 100000, 100000, 0
    );
    if (modern == NULL || PKCS12_set_mac(modern, new_pass, -1, NULL, 0, 100000, EVP_sha256()) != 1) {
        PKCS12_free(modern);
        goto cleanup;
    }

    int encoded_length = i2d_PKCS12(modern, NULL);
    if (encoded_length <= 0) {
        PKCS12_free(modern);
        goto cleanup;
    }
    uint8_t *encoded = malloc((size_t)encoded_length);
    if (encoded == NULL) {
        PKCS12_free(modern);
        goto cleanup;
    }
    unsigned char *cursor = encoded;
    if (i2d_PKCS12(modern, &cursor) != encoded_length) {
        free(encoded);
        PKCS12_free(modern);
        goto cleanup;
    }
    PKCS12_free(modern);
    *output = encoded;
    *output_length = (size_t)encoded_length;
    EVP_PKEY_free(private_key);
    X509_free(certificate);
    sk_X509_pop_free(chain, X509_free);
    return 0;

cleanup:
    EVP_PKEY_free(private_key);
    X509_free(certificate);
    sk_X509_pop_free(chain, X509_free);
    return -1;
}

void kagi_p12_data_free(uint8_t *bytes) { free(bytes); }
