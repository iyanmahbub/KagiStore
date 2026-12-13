// Copyright (c) KagiStore. All rights reserved.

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

struct kagi_p12_certificates {
    uint8_t **items;
    size_t *lengths;
    size_t count;
};

static int append_certificate(kagi_p12_certificates *result, X509 *certificate) {
    int der_length = i2d_X509(certificate, NULL);
    if (der_length <= 0) return 0;

    uint8_t *der = malloc((size_t)der_length);
    if (der == NULL) return 0;
    unsigned char *cursor = der;
    if (i2d_X509(certificate, &cursor) != der_length) {
        free(der);
        return 0;
    }

    uint8_t **items = realloc(result->items, (result->count + 1) * sizeof(*items));
    if (items == NULL) {
        free(der);
        return 0;
    }
    result->items = items;
    size_t *lengths = realloc(result->lengths, (result->count + 1) * sizeof(*lengths));
    if (lengths == NULL) {
        free(der);
        return 0;
    }
    result->lengths = lengths;
    result->items[result->count] = der;
    result->lengths[result->count] = (size_t)der_length;
    result->count++;
    return 1;
}

static int parse_once(
    const uint8_t *bytes,
    size_t length,
    const char *password,
    kagi_p12_certificates *result
) {
    if (length > INT_MAX) return 0;
    BIO *bio = BIO_new_mem_buf(bytes, (int)length);
    if (bio == NULL) return 0;
    PKCS12 *container = d2i_PKCS12_bio(bio, NULL);
    BIO_free(bio);
    if (container == NULL) return 0;

    EVP_PKEY *private_key = NULL;
    X509 *leaf = NULL;
    STACK_OF(X509) *chain = NULL;
    int parsed = PKCS12_parse(container, password, &private_key, &leaf, &chain);
    PKCS12_free(container);
    if (parsed != 1 || leaf == NULL) {
        EVP_PKEY_free(private_key);
        X509_free(leaf);
        sk_X509_pop_free(chain, X509_free);
        return 0;
    }

    int ok = append_certificate(result, leaf);
    for (int index = 0; ok && chain != NULL && index < sk_X509_num(chain); index++) {
        ok = append_certificate(result, sk_X509_value(chain, index));
    }
    EVP_PKEY_free(private_key);
    X509_free(leaf);
    sk_X509_pop_free(chain, X509_free);
    return ok;
}

int32_t kagi_p12_parse_openssl(
    const uint8_t *bytes,
    size_t length,
    const char *password,
    kagi_p12_certificates **output
) {
    if (output == NULL || bytes == NULL || length == 0) return -1;
    *output = NULL;

    /* AES is in the default provider; legacy enables older PBE variants when needed. */
    (void)pthread_once(&provider_once, load_providers);
    ERR_clear_error();

    kagi_p12_certificates *result = calloc(1, sizeof(*result));
    if (result == NULL) return -1;
    const char *resolved_password = password == NULL ? "" : password;
    int success = parse_once(bytes, length, resolved_password, result);
    if (!success && resolved_password[0] == '\0') {
        kagi_p12_certificates_free(result);
        result = calloc(1, sizeof(*result));
        if (result == NULL) return -1;
        ERR_clear_error();
        success = parse_once(bytes, length, NULL, result);
    }
    if (!success || result->count == 0) {
        kagi_p12_certificates_free(result);
        return -2;
    }
    *output = result;
    return 0;
}

size_t kagi_p12_certificate_count(const kagi_p12_certificates *result) {
    return result == NULL ? 0 : result->count;
}

const uint8_t *kagi_p12_certificate_der(
    const kagi_p12_certificates *result,
    size_t index,
    size_t *length
) {
    if (result == NULL || index >= result->count || length == NULL) return NULL;
    *length = result->lengths[index];
    return result->items[index];
}

void kagi_p12_certificates_free(kagi_p12_certificates *result) {
    if (result == NULL) return;
    for (size_t index = 0; index < result->count; index++) free(result->items[index]);
    free(result->items);
    free(result->lengths);
    free(result);
}
