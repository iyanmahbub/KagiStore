// Copyright (c) KagiStore. All rights reserved.

#include "CNativeSigner.h"

#include <CommonCrypto/CommonDigest.h>
#include <Security/Security.h>
#include <Security/SecImportExport.h>

#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

typedef struct kagi_native_bytes {
    uint8_t *bytes;
    size_t length;
    size_t capacity;
} kagi_native_bytes_t;

typedef struct kagi_native_certificate {
    uint8_t *bytes;
    size_t length;
} kagi_native_certificate_t;

typedef struct kagi_native_der_element {
    uint8_t tag;
    size_t header_length;
    size_t value_length;
    size_t start;
    size_t end;
} kagi_native_der_element_t;

static void kagi_native_bytes_dispose(kagi_native_bytes_t *buffer) {
    if (buffer == NULL) {
        return;
    }
    free(buffer->bytes);
    buffer->bytes = NULL;
    buffer->length = 0;
    buffer->capacity = 0;
}

static bool kagi_native_bytes_reserve(kagi_native_bytes_t *buffer, size_t required) {
    if (buffer == NULL) {
        return false;
    }
    if (required <= buffer->capacity) {
        return true;
    }

    size_t capacity = buffer->capacity == 0 ? 128 : buffer->capacity;
    while (capacity < required) {
        if (capacity > SIZE_MAX / 2) {
            capacity = required;
            break;
        }
        capacity *= 2;
    }
    uint8_t *allocation = (uint8_t *)realloc(buffer->bytes, capacity);
    if (allocation == NULL) {
        return false;
    }
    buffer->bytes = allocation;
    buffer->capacity = capacity;
    return true;
}

static bool kagi_native_bytes_append(kagi_native_bytes_t *buffer, const void *bytes, size_t length) {
    if (buffer == NULL || (length > 0 && bytes == NULL) || length > SIZE_MAX - buffer->length) {
        return false;
    }
    const size_t required = buffer->length + length;
    if (!kagi_native_bytes_reserve(buffer, required)) {
        return false;
    }
    if (length > 0) {
        memcpy(buffer->bytes + buffer->length, bytes, length);
    }
    buffer->length = required;
    return true;
}

static size_t kagi_native_der_length_size(size_t length) {
    if (length < 128) {
        return 1;
    }
    size_t bytes = 0;
    for (size_t value = length; value != 0; value >>= 8) {
        bytes += 1;
    }
    return bytes + 1;
}

static bool kagi_native_der_append_tlv(
    kagi_native_bytes_t *buffer,
    uint8_t tag,
    const void *value,
    size_t value_length
) {
    if (buffer == NULL || (value_length > 0 && value == NULL)) {
        return false;
    }
    const size_t length_size = kagi_native_der_length_size(value_length);
    if (length_size > SIZE_MAX - 1 || buffer->length > SIZE_MAX - 1 - length_size) {
        return false;
    }
    const size_t header_length = 1 + length_size;
    if (value_length > SIZE_MAX - buffer->length - header_length) {
        return false;
    }
    const size_t total = header_length + value_length;
    if (!kagi_native_bytes_reserve(buffer, buffer->length + total)) {
        return false;
    }

    uint8_t *destination = buffer->bytes + buffer->length;
    destination[0] = tag;
    size_t cursor = 1;
    if (value_length < 128) {
        destination[cursor++] = (uint8_t)value_length;
    } else {
        const size_t byte_count = length_size - 1;
        destination[cursor++] = (uint8_t)(0x80U | (uint8_t)byte_count);
        size_t encoded_length = value_length;
        for (size_t index = byte_count; index > 0; --index) {
            destination[cursor + index - 1] = (uint8_t)(encoded_length & 0xffU);
            encoded_length >>= 8;
        }
        cursor += byte_count;
    }

    if (value_length > 0) {
        memcpy(destination + cursor, value, value_length);
    }
    buffer->length += total;
    return true;
}

static bool kagi_native_der_wrap(
    uint8_t tag,
    const kagi_native_bytes_t *content,
    kagi_native_bytes_t *output
) {
    if (content == NULL || output == NULL) {
        return false;
    }
    return kagi_native_der_append_tlv(output, tag, content->bytes, content->length);
}

static bool kagi_native_der_append_oid(
    kagi_native_bytes_t *buffer,
    const uint8_t *oid,
    size_t oid_length
) {
    return kagi_native_der_append_tlv(buffer, 0x06, oid, oid_length);
}

static bool kagi_native_der_algorithm_identifier(
    const uint8_t *oid,
    size_t oid_length,
    bool include_null,
    kagi_native_bytes_t *output
) {
    kagi_native_bytes_t body = {0};
    const uint8_t null_value[2] = {0x05, 0x00};
    bool success = kagi_native_der_append_oid(&body, oid, oid_length);
    if (success && include_null) {
        success = kagi_native_bytes_append(&body, null_value, sizeof(null_value));
    }
    if (success) {
        success = kagi_native_der_wrap(0x30, &body, output);
    }
    kagi_native_bytes_dispose(&body);
    return success;
}

static bool kagi_native_der_attribute_encoded(
    const uint8_t *oid,
    size_t oid_length,
    const kagi_native_bytes_t *encoded_value,
    kagi_native_bytes_t *output
) {
    if (encoded_value == NULL || output == NULL) {
        return false;
    }
    kagi_native_bytes_t body = {0};
    kagi_native_bytes_t value_set = {0};
    const bool success = kagi_native_der_append_oid(&body, oid, oid_length)
        && kagi_native_der_wrap(0x31, encoded_value, &value_set)
        && kagi_native_bytes_append(&body, value_set.bytes, value_set.length)
        && kagi_native_der_wrap(0x30, &body, output);
    kagi_native_bytes_dispose(&body);
    kagi_native_bytes_dispose(&value_set);
    return success;
}

static int kagi_native_certificate_compare(const void *left, const void *right) {
    const kagi_native_certificate_t *first = (const kagi_native_certificate_t *)left;
    const kagi_native_certificate_t *second = (const kagi_native_certificate_t *)right;
    const size_t common_length = first->length < second->length ? first->length : second->length;
    const int comparison = memcmp(first->bytes, second->bytes, common_length);
    if (comparison != 0) {
        return comparison;
    }
    if (first->length < second->length) {
        return -1;
    }
    return first->length > second->length ? 1 : 0;
}

static int kagi_native_bytes_compare(const void *left, const void *right) {
    const kagi_native_bytes_t *first = (const kagi_native_bytes_t *)left;
    const kagi_native_bytes_t *second = (const kagi_native_bytes_t *)right;
    const size_t common_length = first->length < second->length ? first->length : second->length;
    const int comparison = memcmp(first->bytes, second->bytes, common_length);
    if (comparison != 0) {
        return comparison;
    }
    if (first->length < second->length) {
        return -1;
    }
    return first->length > second->length ? 1 : 0;
}

static bool kagi_native_read_der_element(
    const uint8_t *bytes,
    size_t length,
    size_t *cursor,
    kagi_native_der_element_t *element
) {
    if (bytes == NULL || cursor == NULL || element == NULL || *cursor >= length) {
        return false;
    }
    const size_t start = *cursor;
    const uint8_t tag = bytes[(*cursor)++];
    if (*cursor >= length) {
        return false;
    }
    const uint8_t first_length = bytes[(*cursor)++];
    size_t value_length = 0;
    if ((first_length & 0x80U) == 0) {
        value_length = first_length;
    } else {
        const size_t length_bytes = first_length & 0x7fU;
        if (length_bytes == 0 || length_bytes > sizeof(size_t) || length_bytes > length - *cursor) {
            return false;
        }
        for (size_t index = 0; index < length_bytes; ++index) {
            if (value_length > (SIZE_MAX >> 8)) {
                return false;
            }
            value_length = (value_length << 8) | bytes[(*cursor)++];
        }
        if (value_length < 128) {
            return false;
        }
    }
    if (value_length > length - *cursor) {
        return false;
    }
    element->tag = tag;
    element->header_length = *cursor - start;
    element->value_length = value_length;
    element->start = start;
    element->end = *cursor + value_length;
    *cursor += value_length;
    return true;
}

static bool kagi_native_certificate_issuer_and_serial(
    const uint8_t *certificate,
    size_t certificate_length,
    kagi_native_bytes_t *output
) {
    size_t cursor = 0;
    kagi_native_der_element_t outer = {0};
    if (!kagi_native_read_der_element(certificate, certificate_length, &cursor, &outer)
        || outer.tag != 0x30 || cursor != certificate_length) {
        return false;
    }

    size_t outer_content_cursor = outer.start + outer.header_length;
    kagi_native_der_element_t tbs = {0};
    if (!kagi_native_read_der_element(certificate, outer.end, &outer_content_cursor, &tbs)
        || tbs.tag != 0x30) {
        return false;
    }

    size_t field_cursor = tbs.start + tbs.header_length;
    kagi_native_der_element_t field = {0};
    if (!kagi_native_read_der_element(certificate, tbs.end, &field_cursor, &field)) {
        return false;
    }
    if (field.tag == 0xa0) {
        if (!kagi_native_read_der_element(certificate, tbs.end, &field_cursor, &field)) {
            return false;
        }
    }
    if (field.tag != 0x02) {
        return false;
    }
    const kagi_native_der_element_t serial = field;
    if (!kagi_native_read_der_element(certificate, tbs.end, &field_cursor, &field) || field.tag != 0x30) {
        return false;
    }
    kagi_native_der_element_t issuer = {0};
    if (!kagi_native_read_der_element(certificate, tbs.end, &field_cursor, &issuer) || issuer.tag != 0x30) {
        return false;
    }

    kagi_native_bytes_t body = {0};
    const size_t issuer_length = issuer.end - issuer.start;
    const size_t serial_length = serial.end - serial.start;
    const bool success = kagi_native_bytes_append(&body, certificate + issuer.start, issuer_length)
        && kagi_native_bytes_append(&body, certificate + serial.start, serial_length)
        && kagi_native_der_wrap(0x30, &body, output);
    kagi_native_bytes_dispose(&body);
    return success;
}

static bool kagi_native_copy_certificate(
    SecCertificateRef certificate,
    kagi_native_certificate_t *output
) {
    if (certificate == NULL || output == NULL) {
        return false;
    }
    CFDataRef certificate_data = SecCertificateCopyData(certificate);
    if (certificate_data == NULL) {
        return false;
    }
    const CFIndex length = CFDataGetLength(certificate_data);
    if (length <= 0) {
        CFRelease(certificate_data);
        return false;
    }
    const uint8_t *bytes = CFDataGetBytePtr(certificate_data);
    output->bytes = (uint8_t *)malloc((size_t)length);
    if (output->bytes == NULL) {
        CFRelease(certificate_data);
        return false;
    }
    memcpy(output->bytes, bytes, (size_t)length);
    output->length = (size_t)length;
    CFRelease(certificate_data);
    return true;
}

static void kagi_native_release_certificates(kagi_native_certificate_t *certificates, size_t count) {
    if (certificates == NULL) {
        return;
    }
    for (size_t index = 0; index < count; ++index) {
        free(certificates[index].bytes);
    }
    free(certificates);
}

static bool kagi_native_add_certificate_if_missing(
    kagi_native_certificate_t *certificates,
    size_t *count,
    size_t capacity,
    SecCertificateRef certificate
) {
    if (certificates == NULL || count == NULL || certificate == NULL) {
        return false;
    }
    kagi_native_certificate_t candidate = {0};
    if (!kagi_native_copy_certificate(certificate, &candidate)) {
        return false;
    }
    for (size_t index = 0; index < *count; ++index) {
        if (certificates[index].length == candidate.length
            && memcmp(certificates[index].bytes, candidate.bytes, candidate.length) == 0) {
            free(candidate.bytes);
            return true;
        }
    }
    if (*count >= capacity) {
        free(candidate.bytes);
        return false;
    }
    certificates[(*count)++] = candidate;
    return true;
}

static kagi_native_status_t kagi_native_make_cms(
    SecIdentityRef identity,
    CFArrayRef certificate_chain,
    const uint8_t *content,
    size_t content_length,
    kagi_native_bytes_t *output
) {
    if (identity == NULL || output == NULL || (content_length > 0 && content == NULL)) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }

    SecKeyRef private_key = NULL;
    SecCertificateRef leaf_certificate = NULL;
    if (SecIdentityCopyPrivateKey(identity, &private_key) != errSecSuccess || private_key == NULL
        || SecIdentityCopyCertificate(identity, &leaf_certificate) != errSecSuccess || leaf_certificate == NULL) {
        if (private_key != NULL) CFRelease(private_key);
        if (leaf_certificate != NULL) CFRelease(leaf_certificate);
        return KAGI_NATIVE_STATUS_INVALID_IDENTITY;
    }

    CFDictionaryRef key_attributes = SecKeyCopyAttributes(private_key);
    CFTypeRef key_type = key_attributes == NULL
        ? NULL
        : CFDictionaryGetValue(key_attributes, kSecAttrKeyType);
    SecKeyAlgorithm signature_algorithm = NULL;
    const uint8_t *signature_oid = NULL;
    size_t signature_oid_length = 0;
    bool include_signature_null = false;
    static const uint8_t rsa_signature_oid[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01};
    static const uint8_t ecdsa_sha256_oid[] = {0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02};
    if (key_type != NULL && CFGetTypeID(key_type) == CFStringGetTypeID()
        && CFStringCompare((CFStringRef)key_type, kSecAttrKeyTypeRSA, 0) == kCFCompareEqualTo) {
        signature_algorithm = kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256;
        signature_oid = rsa_signature_oid;
        signature_oid_length = sizeof(rsa_signature_oid);
        include_signature_null = true;
    } else if (key_type != NULL && CFGetTypeID(key_type) == CFStringGetTypeID()
        && CFStringCompare((CFStringRef)key_type, kSecAttrKeyTypeECSECPrimeRandom, 0) == kCFCompareEqualTo) {
        signature_algorithm = kSecKeyAlgorithmECDSASignatureMessageX962SHA256;
        signature_oid = ecdsa_sha256_oid;
        signature_oid_length = sizeof(ecdsa_sha256_oid);
    }
    if (key_attributes != NULL) CFRelease(key_attributes);
    if (signature_algorithm == NULL
        || !SecKeyIsAlgorithmSupported(private_key, kSecKeyOperationTypeSign, signature_algorithm)) {
        CFRelease(private_key);
        CFRelease(leaf_certificate);
        return KAGI_NATIVE_STATUS_UNSUPPORTED_KEY;
    }

    uint8_t content_digest[CC_SHA256_DIGEST_LENGTH];
    const kagi_native_status_t digest_status = kagi_native_sha256(content, content_length, content_digest);
    if (digest_status != KAGI_NATIVE_STATUS_OK) {
        CFRelease(private_key);
        CFRelease(leaf_certificate);
        return digest_status;
    }

    static const uint8_t oid_sha256[] = {0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01};
    static const uint8_t oid_content_type[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x03};
    static const uint8_t oid_message_digest[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x09, 0x04};
    static const uint8_t oid_data[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01};
    static const uint8_t oid_signed_data[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02};

    kagi_native_bytes_t content_type_value = {0};
    kagi_native_bytes_t message_digest_value = {0};
    kagi_native_bytes_t content_type_attribute = {0};
    kagi_native_bytes_t message_digest_attribute = {0};
    kagi_native_bytes_t attributes_content = {0};
    kagi_native_bytes_t signed_attributes = {0};
    kagi_native_bytes_t digest_algorithm = {0};
    kagi_native_bytes_t signature_algorithm_identifier = {0};
    kagi_native_bytes_t signer_identifier = {0};
    kagi_native_bytes_t signer_body = {0};
    kagi_native_bytes_t signer_info = {0};
    kagi_native_bytes_t signer_set = {0};
    kagi_native_bytes_t digest_set_content = {0};
    kagi_native_bytes_t digest_set = {0};
    kagi_native_bytes_t encap_content = {0};
    kagi_native_bytes_t encap_info = {0};
    kagi_native_bytes_t signed_data_content = {0};
    kagi_native_bytes_t signed_data = {0};
    kagi_native_bytes_t content_info_content = {0};
    kagi_native_certificate_t *certificates = NULL;
    kagi_native_certificate_t signer_certificate = {0};
    size_t certificate_count = 0;
    size_t certificate_capacity = 1;
    CFDataRef signed_attributes_data = NULL;
    CFDataRef signature_data = NULL;
    CFErrorRef signing_error = NULL;
    bool success = false;

    if (certificate_chain != NULL && CFGetTypeID(certificate_chain) == CFArrayGetTypeID()) {
        const CFIndex chain_count = CFArrayGetCount(certificate_chain);
        if (chain_count < 0 || (uint64_t)chain_count >= (uint64_t)(SIZE_MAX - 1)) {
            goto cleanup;
        }
        certificate_capacity = (size_t)chain_count + 1;
    }
    certificates = (kagi_native_certificate_t *)calloc(certificate_capacity, sizeof(*certificates));
    if (certificates == NULL || !kagi_native_copy_certificate(leaf_certificate, &signer_certificate)) {
        goto cleanup;
    }
    if (!kagi_native_add_certificate_if_missing(certificates, &certificate_count, certificate_capacity, leaf_certificate)) {
        goto cleanup;
    }
    if (certificate_chain != NULL && CFGetTypeID(certificate_chain) == CFArrayGetTypeID()) {
        const CFIndex chain_count = CFArrayGetCount(certificate_chain);
        for (CFIndex index = 0; index < chain_count; ++index) {
            CFTypeRef candidate = CFArrayGetValueAtIndex(certificate_chain, index);
            if (candidate != NULL && CFGetTypeID(candidate) == SecCertificateGetTypeID()
                && !kagi_native_add_certificate_if_missing(
                    certificates,
                    &certificate_count,
                    certificate_capacity,
                    (SecCertificateRef)candidate
                )) {
                goto cleanup;
            }
        }
    }
    qsort(certificates, certificate_count, sizeof(*certificates), kagi_native_certificate_compare);

    if (!kagi_native_der_append_oid(&content_type_value, oid_data, sizeof(oid_data))
        || !kagi_native_der_append_tlv(
            &message_digest_value,
            0x04,
            content_digest,
            sizeof(content_digest)
        )
        || !kagi_native_der_attribute_encoded(
            oid_content_type,
            sizeof(oid_content_type),
            &content_type_value,
            &content_type_attribute
        )
        || !kagi_native_der_attribute_encoded(
            oid_message_digest,
            sizeof(oid_message_digest),
            &message_digest_value,
            &message_digest_attribute
        )) {
        goto cleanup;
    }

    kagi_native_bytes_t attributes[2] = {content_type_attribute, message_digest_attribute};
    qsort(attributes, 2, sizeof(attributes[0]), kagi_native_bytes_compare);
    if (!kagi_native_bytes_append(&attributes_content, attributes[0].bytes, attributes[0].length)
        || !kagi_native_bytes_append(&attributes_content, attributes[1].bytes, attributes[1].length)
        || !kagi_native_der_wrap(0x31, &attributes_content, &signed_attributes)) {
        goto cleanup;
    }

    signed_attributes_data = CFDataCreate(
        kCFAllocatorDefault,
        signed_attributes.bytes,
        (CFIndex)signed_attributes.length
    );
    if (signed_attributes_data == NULL) {
        goto cleanup;
    }
    signature_data = SecKeyCreateSignature(
        private_key,
        signature_algorithm,
        signed_attributes_data,
        &signing_error
    );
    if (signature_data == NULL) {
        goto cleanup;
    }

    if (!kagi_native_der_algorithm_identifier(oid_sha256, sizeof(oid_sha256), true, &digest_algorithm)
        || !kagi_native_der_algorithm_identifier(
            signature_oid,
            signature_oid_length,
            include_signature_null,
            &signature_algorithm_identifier
        )
        || !kagi_native_certificate_issuer_and_serial(
            signer_certificate.bytes,
            signer_certificate.length,
            &signer_identifier
        )) {
        goto cleanup;
    }

    const uint8_t version_one[] = {0x02, 0x01, 0x01};
    if (!kagi_native_bytes_append(&signer_body, version_one, sizeof(version_one))
        || !kagi_native_bytes_append(&signer_body, signer_identifier.bytes, signer_identifier.length)
        || !kagi_native_bytes_append(&signer_body, digest_algorithm.bytes, digest_algorithm.length)
        || !kagi_native_der_append_tlv(
            &signer_body,
            0xa0,
            attributes_content.bytes,
            attributes_content.length
        )
        || !kagi_native_bytes_append(
            &signer_body,
            signature_algorithm_identifier.bytes,
            signature_algorithm_identifier.length
        )
        || !kagi_native_der_append_tlv(
            &signer_body,
            0x04,
            CFDataGetBytePtr(signature_data),
            (size_t)CFDataGetLength(signature_data)
        )
        || !kagi_native_der_wrap(0x30, &signer_body, &signer_info)
        || !kagi_native_der_wrap(0x31, &signer_info, &signer_set)) {
        goto cleanup;
    }

    if (!kagi_native_der_algorithm_identifier(oid_sha256, sizeof(oid_sha256), true, &digest_set_content)
        || !kagi_native_der_wrap(0x31, &digest_set_content, &digest_set)
        || !kagi_native_der_append_oid(&encap_content, oid_data, sizeof(oid_data))
        || !kagi_native_der_wrap(0x30, &encap_content, &encap_info)) {
        goto cleanup;
    }

    kagi_native_bytes_t certificate_content = {0};
    for (size_t index = 0; index < certificate_count; ++index) {
        if (!kagi_native_bytes_append(
                &certificate_content,
                certificates[index].bytes,
                certificates[index].length
            )) {
            kagi_native_bytes_dispose(&certificate_content);
            goto cleanup;
        }
    }
    kagi_native_bytes_t certificate_field = {0};
    const bool certificates_built = kagi_native_der_append_tlv(
        &certificate_field,
        0xa0,
        certificate_content.bytes,
        certificate_content.length
    );
    kagi_native_bytes_dispose(&certificate_content);
    if (!certificates_built) {
        kagi_native_bytes_dispose(&certificate_field);
        goto cleanup;
    }

    if (!kagi_native_bytes_append(&signed_data_content, version_one, sizeof(version_one))
        || !kagi_native_bytes_append(&signed_data_content, digest_set.bytes, digest_set.length)
        || !kagi_native_bytes_append(&signed_data_content, encap_info.bytes, encap_info.length)
        || !kagi_native_bytes_append(&signed_data_content, certificate_field.bytes, certificate_field.length)
        || !kagi_native_bytes_append(&signed_data_content, signer_set.bytes, signer_set.length)
        || !kagi_native_der_wrap(0x30, &signed_data_content, &signed_data)
        || !kagi_native_der_append_oid(&content_info_content, oid_signed_data, sizeof(oid_signed_data))) {
        kagi_native_bytes_dispose(&certificate_field);
        goto cleanup;
    }
    kagi_native_bytes_dispose(&certificate_field);

    if (!kagi_native_der_append_tlv(
            &content_info_content,
            0xa0,
            signed_data.bytes,
            signed_data.length
        )
        || !kagi_native_der_wrap(0x30, &content_info_content, output)) {
        goto cleanup;
    }
    success = output->length > 0;

cleanup:
    if (signing_error != NULL) CFRelease(signing_error);
    if (signature_data != NULL) CFRelease(signature_data);
    if (signed_attributes_data != NULL) CFRelease(signed_attributes_data);
    if (certificates != NULL) kagi_native_release_certificates(certificates, certificate_count);
    free(signer_certificate.bytes);
    if (private_key != NULL) CFRelease(private_key);
    if (leaf_certificate != NULL) CFRelease(leaf_certificate);
    kagi_native_bytes_dispose(&content_type_value);
    kagi_native_bytes_dispose(&message_digest_value);
    kagi_native_bytes_dispose(&content_type_attribute);
    kagi_native_bytes_dispose(&message_digest_attribute);
    kagi_native_bytes_dispose(&attributes_content);
    kagi_native_bytes_dispose(&signed_attributes);
    kagi_native_bytes_dispose(&digest_algorithm);
    kagi_native_bytes_dispose(&signature_algorithm_identifier);
    kagi_native_bytes_dispose(&signer_identifier);
    kagi_native_bytes_dispose(&signer_body);
    kagi_native_bytes_dispose(&signer_info);
    kagi_native_bytes_dispose(&signer_set);
    kagi_native_bytes_dispose(&digest_set_content);
    kagi_native_bytes_dispose(&digest_set);
    kagi_native_bytes_dispose(&encap_content);
    kagi_native_bytes_dispose(&encap_info);
    kagi_native_bytes_dispose(&signed_data_content);
    kagi_native_bytes_dispose(&signed_data);
    kagi_native_bytes_dispose(&content_info_content);
    if (!success) {
        kagi_native_bytes_dispose(output);
    }
    return success ? KAGI_NATIVE_STATUS_OK : KAGI_NATIVE_STATUS_CRYPTO_FAILURE;
}

kagi_native_status_t kagi_native_sha256(
    const uint8_t *input,
    size_t input_length,
    uint8_t output[CC_SHA256_DIGEST_LENGTH]
) {
    if ((input_length > 0 && input == NULL) || output == NULL) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }
    CC_SHA256_CTX context;
    if (CC_SHA256_Init(&context) != 1) {
        return KAGI_NATIVE_STATUS_CRYPTO_FAILURE;
    }
    size_t offset = 0;
    while (offset < input_length) {
        const size_t remaining = input_length - offset;
        const CC_LONG chunk_length = remaining > UINT32_MAX ? UINT32_MAX : (CC_LONG)remaining;
        if (CC_SHA256_Update(&context, input + offset, chunk_length) != 1) {
            return KAGI_NATIVE_STATUS_CRYPTO_FAILURE;
        }
        offset += chunk_length;
    }
    return CC_SHA256_Final(output, &context) == 1
        ? KAGI_NATIVE_STATUS_OK
        : KAGI_NATIVE_STATUS_CRYPTO_FAILURE;
}

kagi_native_status_t kagi_native_create_detached_cms(
    const uint8_t *pkcs12_bytes,
    size_t pkcs12_length,
    const char *passphrase,
    const uint8_t *content_bytes,
    size_t content_length,
    kagi_native_buffer_t *output
) {
    if (output == NULL) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }
    output->bytes = NULL;
    output->length = 0;
    if (pkcs12_bytes == NULL || pkcs12_length == 0 || passphrase == NULL
        || (content_length > 0 && content_bytes == NULL)
        || pkcs12_length > (size_t)LONG_MAX || content_length > (size_t)LONG_MAX) {
        return KAGI_NATIVE_STATUS_INVALID_ARGUMENT;
    }

    CFDataRef p12_data = CFDataCreate(kCFAllocatorDefault, pkcs12_bytes, (CFIndex)pkcs12_length);
    CFStringRef password = CFStringCreateWithCString(kCFAllocatorDefault, passphrase, kCFStringEncodingUTF8);
    if (p12_data == NULL || password == NULL) {
        if (p12_data != NULL) CFRelease(p12_data);
        if (password != NULL) CFRelease(password);
        return KAGI_NATIVE_STATUS_ALLOCATION_FAILURE;
    }

    const void *keys[] = {kSecImportExportPassphrase};
    const void *values[] = {password};
    CFDictionaryRef options = CFDictionaryCreate(
        kCFAllocatorDefault,
        keys,
        values,
        1,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks
    );
    CFArrayRef imported_items = NULL;
    const OSStatus import_status = options == NULL
        ? errSecAllocate
        : SecPKCS12Import(p12_data, options, &imported_items);
    CFRelease(p12_data);
    CFRelease(password);
    if (options != NULL) CFRelease(options);
    if (import_status != errSecSuccess || imported_items == NULL || CFArrayGetCount(imported_items) < 1) {
        if (imported_items != NULL) CFRelease(imported_items);
        return import_status == errSecAllocate
            ? KAGI_NATIVE_STATUS_ALLOCATION_FAILURE
            : KAGI_NATIVE_STATUS_INVALID_IDENTITY;
    }

    CFTypeRef item_value = CFArrayGetValueAtIndex(imported_items, 0);
    if (item_value == NULL || CFGetTypeID(item_value) != CFDictionaryGetTypeID()) {
        CFRelease(imported_items);
        return KAGI_NATIVE_STATUS_INVALID_IDENTITY;
    }
    CFDictionaryRef item = (CFDictionaryRef)item_value;
    SecIdentityRef identity = (SecIdentityRef)CFDictionaryGetValue(item, kSecImportItemIdentity);
    CFArrayRef certificate_chain = (CFArrayRef)CFDictionaryGetValue(item, kSecImportItemCertChain);
    if (identity == NULL || CFGetTypeID(identity) != SecIdentityGetTypeID()) {
        CFRelease(imported_items);
        return KAGI_NATIVE_STATUS_INVALID_IDENTITY;
    }

    kagi_native_bytes_t cms = {0};
    const kagi_native_status_t cms_status = kagi_native_make_cms(
        identity,
        certificate_chain,
        content_bytes,
        content_length,
        &cms
    );
    CFRelease(imported_items);
    if (cms_status != KAGI_NATIVE_STATUS_OK) {
        kagi_native_bytes_dispose(&cms);
        return cms_status;
    }
    output->bytes = cms.bytes;
    output->length = cms.length;
    return KAGI_NATIVE_STATUS_OK;
}

void kagi_native_buffer_release(kagi_native_buffer_t *buffer) {
    if (buffer == NULL) {
        return;
    }
    free(buffer->bytes);
    buffer->bytes = NULL;
    buffer->length = 0;
}
