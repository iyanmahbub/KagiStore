#include "kagi_native_sign_internal.h"

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    SecKeyRef private_key;
} kagi_native_sign_security_signer;

static int security_rsa_sign(void *context, const uint8_t *message, size_t message_len, kagi_native_sign_buf *signature) {
    kagi_native_sign_security_signer *signer = context;
    if (!signer || !signer->private_key || (!message && message_len) || !signature) return -1;
    CFDataRef input = CFDataCreate(kCFAllocatorDefault, message, (CFIndex)message_len);
    if (!input) return -1;
    CFErrorRef error = NULL;
    CFDataRef signed_data = SecKeyCreateSignature(
        signer->private_key,
        kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256,
        input,
        &error);
    CFRelease(input);
    if (error) CFRelease(error);
    if (!signed_data) return -1;
    int rc = kagi_native_sign_buf_append(signature, CFDataGetBytePtr(signed_data), (size_t)CFDataGetLength(signed_data));
    CFRelease(signed_data);
    return rc;
}

static int security_identity(const uint8_t *p12, size_t p12_len, const char *password,
                             kagi_native_sign_buf *certificate, kagi_native_sign_security_signer *signer,
                             kagi_native_sign_identity *identity,
                             const uint8_t **chain_der, size_t *chain_len, size_t chain_cap) {
    if (!p12 || !p12_len || !password || !certificate || !signer || !identity) return -1;
    CFDataRef data = CFDataCreate(kCFAllocatorDefault, p12, (CFIndex)p12_len);
    CFStringRef pass = CFStringCreateWithCString(kCFAllocatorDefault, password, kCFStringEncodingUTF8);
    if (!data || !pass) { if (data) CFRelease(data); if (pass) CFRelease(pass); return -1; }
    const void *keys[] = { kSecImportExportPassphrase };
    const void *values[] = { pass };
    CFDictionaryRef options = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayRef imported = NULL;
    OSStatus status = options ? SecPKCS12Import(data, options, &imported) : errSecAllocate;
    CFRelease(data); CFRelease(pass); if (options) CFRelease(options);
    if (status != errSecSuccess || !imported || CFArrayGetCount(imported) < 1) {
        if (imported) CFRelease(imported);
        kagi_native_sign_set_error("Security.framework could not import the PKCS#12 identity (%d)", (int)status);
        return -1;
    }
    CFDictionaryRef item = CFArrayGetValueAtIndex(imported, 0);
    SecIdentityRef sec_identity = (SecIdentityRef)CFDictionaryGetValue(item, kSecImportItemIdentity);
    SecCertificateRef cert = NULL;
    OSStatus cert_status = sec_identity ? SecIdentityCopyCertificate(sec_identity, &cert) : errSecDecode;
    OSStatus key_status = sec_identity ? SecIdentityCopyPrivateKey(sec_identity, &signer->private_key) : errSecDecode;
    if (cert_status != errSecSuccess || key_status != errSecSuccess || !cert || !signer->private_key) {
        if (cert) CFRelease(cert);
        if (signer->private_key) CFRelease(signer->private_key);
        CFRelease(imported);
        kagi_native_sign_set_error("PKCS#12 does not contain a usable certificate and private key");
        return -1;
    }
    CFDataRef cert_data = SecCertificateCopyData(cert);
    CFRelease(cert);
    if (!cert_data || kagi_native_sign_buf_append(certificate, CFDataGetBytePtr(cert_data), (size_t)CFDataGetLength(cert_data))) {
        if (cert_data) CFRelease(cert_data);
        CFRelease(signer->private_key); signer->private_key = NULL;
        CFRelease(imported);
        kagi_native_sign_set_error("cannot read the signing certificate");
        return -1;
    }
    CFRelease(cert_data);
    memset(identity, 0, sizeof(*identity));
    identity->cert_der = certificate->data;
    identity->cert_len = certificate->len;
    identity->sign = security_rsa_sign;
    identity->sign_ctx = signer;
    size_t chain_count = kagi_native_sign_apple_chain(identity->cert_der, identity->cert_len,
                                                chain_der, chain_len, chain_cap);
    identity->chain_der = chain_der;
    identity->chain_len = chain_len;
    identity->chain_count = chain_count;
    CFRelease(imported);
    return 0;
}

static int sign_with_p12(const char *app_dir, const char *ipa_in, const char *ipa_out, const char *work_dir,
                         const uint8_t *provision, size_t provision_len,
                         const uint8_t *p12, size_t p12_len, const char *password,
                         const kagi_native_sign_sign_options *opts, kagi_native_sign_progress_fn progress, void *ctx) {
    kagi_native_sign_buf certificate;
    kagi_native_sign_buf_init(&certificate);
    kagi_native_sign_security_signer signer = { 0 };
    kagi_native_sign_identity identity = { 0 };
    const uint8_t *chain_der[8] = { 0 };
    size_t chain_len[8] = { 0 };
    int rc = security_identity(p12, p12_len, password, &certificate, &signer, &identity,
                               chain_der, chain_len, 8);
    if (!rc) {
        rc = app_dir
            ? kagi_native_sign_sign_app(app_dir, provision, provision_len, &identity, opts, progress, ctx)
            : kagi_native_sign_sign_ipa(ipa_in, ipa_out, work_dir, provision, provision_len, &identity, opts, progress, ctx);
    }
    if (signer.private_key) CFRelease(signer.private_key);
    kagi_native_sign_buf_free(&certificate);
    return rc;
}

int kagi_native_sign_sign_ipa_pkcs12(const char *ipa_in, const char *ipa_out, const char *work_dir,
                              const uint8_t *provision, size_t provision_len,
                              const uint8_t *p12, size_t p12_len, const char *password,
                              const kagi_native_sign_sign_options *opts,
                              kagi_native_sign_progress_fn progress, void *ctx) {
    return sign_with_p12(NULL, ipa_in, ipa_out, work_dir, provision, provision_len,
                         p12, p12_len, password, opts, progress, ctx);
}

int kagi_native_sign_sign_app_pkcs12(const char *app_dir, const uint8_t *provision, size_t provision_len,
                              const uint8_t *p12, size_t p12_len, const char *password,
                              const kagi_native_sign_sign_options *opts,
                              kagi_native_sign_progress_fn progress, void *ctx) {
    return sign_with_p12(app_dir, NULL, NULL, NULL, provision, provision_len,
                         p12, p12_len, password, opts, progress, ctx);
}
#else
int kagi_native_sign_sign_ipa_pkcs12(const char *ipa_in, const char *ipa_out, const char *work_dir,
                              const uint8_t *provision, size_t provision_len,
                              const uint8_t *p12, size_t p12_len, const char *password,
                              const kagi_native_sign_sign_options *opts,
                              kagi_native_sign_progress_fn progress, void *ctx) {
    (void)ipa_in; (void)ipa_out; (void)work_dir; (void)provision; (void)provision_len;
    (void)p12; (void)p12_len; (void)password; (void)opts; (void)progress; (void)ctx;
    kagi_native_sign_set_error("PKCS#12-backed signing requires Apple Security.framework");
    return -1;
}
int kagi_native_sign_sign_app_pkcs12(const char *app_dir, const uint8_t *provision, size_t provision_len,
                              const uint8_t *p12, size_t p12_len, const char *password,
                              const kagi_native_sign_sign_options *opts,
                              kagi_native_sign_progress_fn progress, void *ctx) {
    (void)app_dir; (void)provision; (void)provision_len; (void)p12; (void)p12_len;
    (void)password; (void)opts; (void)progress; (void)ctx;
    kagi_native_sign_set_error("PKCS#12-backed signing requires Apple Security.framework");
    return -1;
}
#endif
