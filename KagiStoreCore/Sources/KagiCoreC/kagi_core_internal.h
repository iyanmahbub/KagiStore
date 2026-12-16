#ifndef KAGI_CORE_INTERNAL_H
#define KAGI_CORE_INTERNAL_H

#include "kagi_core.h"
#include "kagi_core_compat.h"
#include <stdbool.h>

/* Keep implementation-only global symbols isolated from Native and Standard. */
#define pl_parse kagi_core_pl_parse
#define pl_parse_file kagi_core_pl_parse_file
#define pl_free kagi_core_pl_free
#define pl_get kagi_core_pl_get
#define pl_get_str kagi_core_pl_get_str
#define pl_new kagi_core_pl_new
#define pl_new_str kagi_core_pl_new_str
#define pl_set kagi_core_pl_set
#define pl_remove kagi_core_pl_remove
#define pl_push kagi_core_pl_push
#define pl_to_xml kagi_core_pl_to_xml
#define pl_write_file kagi_core_pl_write_file
#define pl_clone kagi_core_pl_clone
#define der_tlv kagi_core_der_tlv
#define der_len kagi_core_der_len
#define der_wrap kagi_core_der_wrap
#define der_oid kagi_core_der_oid
#define der_int_u64 kagi_core_der_int_u64
#define der_utf8 kagi_core_der_utf8
#define der_null kagi_core_der_null
#define der_utctime kagi_core_der_utctime
#define der_next kagi_core_der_next
#define der_enter kagi_core_der_enter
#define ent_to_der kagi_core_ent_to_der
#define path_join kagi_core_path_join
#define mkdirs kagi_core_mkdirs
#define rmtree kagi_core_rmtree
#define copy_file kagi_core_copy_file
#define copy_tree kagi_core_copy_tree
#define is_dir kagi_core_is_dir
#define is_file kagi_core_is_file
#define sl_push kagi_core_sl_push
#define sl_free kagi_core_sl_free
#define sl_sort kagi_core_sl_sort
#define list_tree kagi_core_list_tree
#define macho_is kagi_core_macho_is
#define macho_sign kagi_core_macho_sign
#define macho_add_dylib kagi_core_macho_add_dylib
#define macho_change_dylib kagi_core_macho_change_dylib
#define macho_list_dylibs kagi_core_macho_list_dylibs
#define macho_add_rpath kagi_core_macho_add_rpath
#define cms_sign kagi_core_cms_sign
#define code_resources kagi_core_code_resources
#define tar_extract kagi_core_tar_extract
#define decompress_any kagi_core_decompress_any

typedef enum {
    kagi_core_pl_dict, kagi_core_pl_array, kagi_core_pl_string, kagi_core_pl_int, kagi_core_pl_real, kagi_core_pl_bool, kagi_core_pl_data, kagi_core_pl_date
} kagi_core_pl_type;

typedef struct kagi_core_pl_node {
    kagi_core_pl_type type;
    char *key;
    char *str;
    int64_t i;
    double r;
    uint8_t *data;
    size_t data_len;
    struct kagi_core_pl_node **items;
    size_t count;
} kagi_core_pl_node;

kagi_core_pl_node *pl_parse(const uint8_t *p, size_t n);
kagi_core_pl_node *pl_parse_file(const char *path);
void pl_free(kagi_core_pl_node *n);
kagi_core_pl_node *pl_get(const kagi_core_pl_node *dict, const char *key);
const char *pl_get_str(const kagi_core_pl_node *dict, const char *key);
kagi_core_pl_node *pl_new(kagi_core_pl_type t);
kagi_core_pl_node *pl_new_str(const char *s);
int pl_set(kagi_core_pl_node *dict, const char *key, kagi_core_pl_node *val);
int pl_remove(kagi_core_pl_node *dict, const char *key);
int pl_push(kagi_core_pl_node *arr, kagi_core_pl_node *val);
int pl_to_xml(const kagi_core_pl_node *n, kagi_core_buf *out);
int pl_write_file(const kagi_core_pl_node *n, const char *path);
kagi_core_pl_node *pl_clone(const kagi_core_pl_node *n);

typedef struct {
    kagi_core_buf b;
} kagi_core_der_w;

int der_tlv(kagi_core_buf *out, uint8_t tag, const uint8_t *p, size_t n);
int der_len(kagi_core_buf *out, size_t n);
int der_wrap(kagi_core_buf *out, uint8_t tag, kagi_core_buf *inner);
int der_oid(kagi_core_buf *out, const char *dotted);
int der_int_u64(kagi_core_buf *out, uint64_t v);
int der_utf8(kagi_core_buf *out, const char *s);
int der_null(kagi_core_buf *out);
int der_utctime(kagi_core_buf *out, int64_t unix_time);

typedef struct {
    const uint8_t *p;
    size_t n;
} kagi_core_der_r;

typedef struct {
    uint8_t tag;
    const uint8_t *val;
    size_t len;
    const uint8_t *raw;
    size_t raw_len;
} kagi_core_der_item;

int der_next(kagi_core_der_r *r, kagi_core_der_item *it);
int der_enter(const kagi_core_der_item *it, kagi_core_der_r *r);

int ent_to_der(const kagi_core_pl_node *dict, kagi_core_buf *out);

int path_join(char *out, size_t cap, const char *a, const char *b);
int mkdirs(const char *path);
int rmtree(const char *path);
int copy_file(const char *src, const char *dst);
int copy_tree(const char *src, const char *dst);
bool is_dir(const char *path);
bool is_file(const char *path);

typedef struct {
    char **items;
    size_t count;
    size_t cap;
} kagi_core_strlist;

void sl_push(kagi_core_strlist *l, const char *s);
void sl_free(kagi_core_strlist *l);
void sl_sort(kagi_core_strlist *l);
int list_tree(const char *root, const char *rel, kagi_core_strlist *out, bool include_dirs);

bool macho_is(const uint8_t *p, size_t n);
int macho_sign(const char *path, const char *ident, const char *team_id,
               const uint8_t *ent_xml, size_t ent_xml_len,
               const uint8_t *ent_der, size_t ent_der_len,
               const uint8_t info_hash[32], bool has_info,
               const uint8_t res_hash[32], bool has_res,
               bool main_exec, bool get_task_allow,
               const kagi_core_identity *id, uint8_t cdhash_out[20]);
int macho_add_dylib(const char *path, const char *dylib_path, bool weak);
int macho_change_dylib(const char *path, const char *from, const char *to);
int macho_list_dylibs(const char *path, kagi_core_strlist *out);
int macho_add_rpath(const char *path, const char *rpath);

int cms_sign(const kagi_core_identity *id, const uint8_t *cd, size_t cd_len,
             const uint8_t cd_hash256[32], kagi_core_buf *out);

int code_resources(const char *bundle_dir, const char *main_exec_name,
                   const kagi_core_strlist *nested_rel, const uint8_t (*nested_cdhash)[20],
                   const char **nested_req, kagi_core_buf *xml);

int tar_extract(const uint8_t *p, size_t n, const char *dest);
int decompress_any(const uint8_t *p, size_t n, kagi_core_buf *out);

#endif
