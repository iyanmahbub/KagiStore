#ifndef KAGI_CORE_H
#define KAGI_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} kagi_core_buf;

void kagi_core_buf_init(kagi_core_buf *b);
void kagi_core_buf_free(kagi_core_buf *b);
int kagi_core_buf_reserve(kagi_core_buf *b, size_t extra);
int kagi_core_buf_append(kagi_core_buf *b, const void *p, size_t n);
int kagi_core_buf_byte(kagi_core_buf *b, uint8_t v);
int kagi_core_buf_be32(kagi_core_buf *b, uint32_t v);
int kagi_core_buf_be64(kagi_core_buf *b, uint64_t v);
int kagi_core_buf_str(kagi_core_buf *b, const char *s);
int kagi_core_buf_fill(kagi_core_buf *b, uint8_t v, size_t n);
int kagi_core_read_file(const char *path, kagi_core_buf *out);
int kagi_core_write_file(const char *path, const void *p, size_t n);

void kagi_core_sha1(const void *p, size_t n, uint8_t out[20]);
void kagi_core_sha256(const void *p, size_t n, uint8_t out[32]);

typedef int (*kagi_core_rsa_sign_fn)(void *ctx, const uint8_t *msg, size_t msg_len, kagi_core_buf *sig);

typedef struct {
    const uint8_t *cert_der;
    size_t cert_len;
    const uint8_t **chain_der;
    const size_t *chain_len;
    size_t chain_count;
    kagi_core_rsa_sign_fn sign;
    void *sign_ctx;
} kagi_core_identity;

typedef struct {
    const char *bundle_id;
    const char *display_name;
    const char *version;
    const char *short_version;
    const char *icon_png_path;
    const char *entitlements_xml_path;
    /* App Groups requested for the main application. When manage_app_groups
     * is non-zero the profile's list is replaced by this list; otherwise the
     * profile's list is preserved and these entries are appended. Each entry
     * must still be authorized by the provisioning profile. */
    const char **app_groups;
    size_t app_group_count;
    int manage_app_groups;
    const char **inject_paths;
    size_t inject_count;
    const char *hook_framework_path;
    int remove_plugins;
    int remove_watch;
    int remove_url_schemes;
    int file_sharing;
    int min_ios_override;
    const char *min_ios;
    int compression_level;
} kagi_core_sign_options;

typedef void (*kagi_core_progress_fn)(void *ctx, double fraction, const char *stage);

int kagi_core_unzip(const char *zip_path, const char *dest_dir, kagi_core_progress_fn progress, void *ctx);
int kagi_core_zip_dir(const char *src_dir, const char *zip_path, int level, kagi_core_progress_fn progress, void *ctx);

int kagi_core_sign_app(const char *app_dir,
                  const uint8_t *provision, size_t provision_len,
                  const kagi_core_identity *identity,
                  const kagi_core_sign_options *opts,
                  kagi_core_progress_fn progress, void *ctx);

int kagi_core_sign_ipa(const char *ipa_in, const char *ipa_out, const char *work_dir,
                  const uint8_t *provision, size_t provision_len,
                  const kagi_core_identity *identity,
                  const kagi_core_sign_options *opts,
                  kagi_core_progress_fn progress, void *ctx);
int kagi_core_sign_ipa_pkcs12(const char *ipa_in, const char *ipa_out, const char *work_dir,
                  const uint8_t *provision, size_t provision_len,
                  const uint8_t *p12, size_t p12_len, const char *password,
                  const kagi_core_sign_options *opts,
                  kagi_core_progress_fn progress, void *ctx);
int kagi_core_sign_app_pkcs12(const char *app_dir,
                  const uint8_t *provision, size_t provision_len,
                  const uint8_t *p12, size_t p12_len, const char *password,
                  const kagi_core_sign_options *opts,
                  kagi_core_progress_fn progress, void *ctx);

int kagi_core_extract_deb(const char *deb_path, const char *dest_dir);
int kagi_core_collect_tweak_dylibs(const char *root, char ***out_paths, size_t *out_count);
void kagi_core_free_paths(char **paths, size_t count);

int kagi_core_provision_entitlements_xml(const uint8_t *provision, size_t len, kagi_core_buf *xml);
int kagi_core_provision_plist_xml(const uint8_t *provision, size_t len, kagi_core_buf *xml);
int kagi_core_entitlements_encode_xml_der(const uint8_t *xml, size_t len,
                                           kagi_core_buf *canonical_xml, kagi_core_buf *der);
int kagi_core_validate_app_groups(const uint8_t *provision, size_t len,
                                  const char *const *groups, size_t group_count);
int kagi_core_validate_bundle_app_groups(const char *bundle_dir,
                                         const char *const *groups, size_t group_count);

int kagi_core_ocsp_request(const uint8_t *cert_der, size_t cert_len,
                      const uint8_t *issuer_der, size_t issuer_len,
                      kagi_core_buf *req, char *url, size_t url_cap);
int kagi_core_ocsp_parse(const uint8_t *resp, size_t len, int *status, int64_t *revoked_at);

int kagi_core_csr_info(const uint8_t *pubkey_pkcs1, size_t pub_len, const char *cn, kagi_core_buf *tbs);
int kagi_core_csr_finish(const uint8_t *tbs, size_t tbs_len, const uint8_t *sig, size_t sig_len, kagi_core_buf *csr);

typedef struct {
    char subject_cn[256];
    char subject_ou[128];
    char subject_o[256];
    char issuer_cn[256];
    char issuer_ou[128];
    char serial_hex[80];
    int64_t not_before;
    int64_t not_after;
} kagi_core_cert_info;

int kagi_core_cert_parse(const uint8_t *der, size_t len, kagi_core_cert_info *ci);
int kagi_core_cert_issued_by(const uint8_t *cert, size_t cl, const uint8_t *issuer, size_t il);
size_t kagi_core_apple_chain(const uint8_t *leaf, size_t leaf_len, const uint8_t **out, size_t *out_len, size_t cap);
int kagi_core_macho_inject(const char *binary, const char *load_path, int weak);
int kagi_core_macho_verify_signature(const char *binary);
int kagi_core_verify_signed_app(const char *app_dir);
int kagi_core_zstd_decode(const uint8_t *p, size_t n, kagi_core_buf *out);

int kagi_core_x509_tbs(uint64_t serial, const char *issuer_cn, const char *subject_cn, const char *org,
                  int64_t not_before, int64_t not_after,
                  const uint8_t *pub, size_t pl, const uint8_t *issuer_pub, size_t ipl,
                  int is_ca, const char *dns, const char *ip, kagi_core_buf *tbs);
int kagi_core_x509_finish(const uint8_t *tbs, size_t tl, const uint8_t *sig, size_t sl, kagi_core_buf *cert);

typedef struct {
    uint8_t a[32];
    uint8_t A[256];
    uint8_t K[32];
    uint8_t M1[32];
    uint8_t M2[32];
} kagi_core_srp;

int kagi_core_srp_init(kagi_core_srp *s, const uint8_t random32[32]);
int kagi_core_srp_process(kagi_core_srp *s, const char *username, const uint8_t *pass_key, size_t pkl,
                     const uint8_t *salt, size_t sl, const uint8_t *B, size_t bl);
int kagi_core_aes_cbc_decrypt(const uint8_t *key, size_t keylen, const uint8_t iv[16], const uint8_t *in, size_t n, kagi_core_buf *out);
int kagi_core_aes_cbc_encrypt(const uint8_t *key, size_t keylen, const uint8_t iv[16], const uint8_t *in, size_t n, kagi_core_buf *out);
int kagi_core_aes_gcm_decrypt(const uint8_t *key, size_t keylen, const uint8_t *iv, size_t ivlen,
                         const uint8_t *aad, size_t aadlen, const uint8_t *in, size_t n,
                         const uint8_t tag[16], kagi_core_buf *out);
void kagi_core_hmac_sha256(const uint8_t *key, size_t kl, const uint8_t *msg, size_t ml, uint8_t out[32]);
void kagi_core_pbkdf2_sha256(const uint8_t *pw, size_t pl, const uint8_t *salt, size_t sl, uint32_t iter, uint8_t *out, size_t ol);

/* Reads a .p12 (PBES2/AES or unencrypted bags, SHA-1/SHA-256 MAC) into the certificate DER
 * and the RSA private key (PKCS#1 DER). Returns 0, -2 for a wrong password, -1 otherwise. */
int kagi_core_p12_parse(const uint8_t *p12, size_t n, const char *password, kagi_core_buf *cert_der, kagi_core_buf *rsa_key);

/* embedded-container style: turns an app's main executable (thin or fat) into a loadable dylib in
 * place (MH_EXECUTE -> MH_DYLIB, __PAGEZERO moved to 0xFFFFC000/0x4000). Call before signing. */
int kagi_core_macho_make_dylib(const char *path);

const char *kagi_core_last_error(void);
void kagi_core_set_error(const char *fmt, ...);

#ifdef __cplusplus
}
#endif

#endif
