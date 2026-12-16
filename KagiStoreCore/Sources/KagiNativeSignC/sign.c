#include "kagi_native_sign_internal.h"
#include <ctype.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const char *SUBSTRATE_PATHS[] = {
    "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
    "/var/jb/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
    "@rpath/CydiaSubstrate.framework/CydiaSubstrate",
    "/usr/lib/libsubstrate.dylib",
    "/var/jb/usr/lib/libsubstrate.dylib",
    "@rpath/libsubstrate.dylib",
    "/usr/lib/libsubstitute.dylib",
    "/usr/lib/libsubstitute.0.dylib",
    "/var/jb/usr/lib/libsubstitute.dylib",
    "/usr/lib/libhooker.dylib",
    "/var/jb/usr/lib/libhooker.dylib",
    "/usr/lib/libellekit.dylib",
    "/var/jb/usr/lib/libellekit.dylib",
    "@rpath/libellekit.dylib",
    "/usr/lib/libblackjack.dylib",
    "/var/jb/usr/lib/libblackjack.dylib",
    NULL
};

#define KAGI_NATIVE_SIGN_HOOK_LOAD "@rpath/CydiaSubstrate.framework/CydiaSubstrate"
#define KAGI_NATIVE_SIGN_APP_GROUPS_KEY "com.apple.security.application-groups"

typedef struct {
    kagi_native_sign_pl_node *root_ents;
    kagi_native_sign_pl_node *extra_ents;
    const char *team;
    const kagi_native_sign_identity *id;
    kagi_native_sign_progress_fn progress;
    void *pctx;
    size_t done, total;
} kagi_native_sign_sctx;

static int find_xml(const uint8_t *p, size_t n, const uint8_t **start, size_t *len) {
    const char *open = "<?xml", *close = "</plist>";
    const uint8_t *s = NULL;
    for (size_t i = 0; i + 5 <= n; i++) if (!memcmp(p + i, open, 5)) { s = p + i; break; }
    if (!s) return -1;
    for (const uint8_t *q = s; q + 8 <= p + n; q++) {
        if (!memcmp(q, close, 8)) {
            *start = s;
            *len = (size_t)(q + 8 - s);
            return 0;
        }
    }
    return -1;
}

int kagi_native_sign_provision_plist_xml(const uint8_t *provision, size_t len, kagi_native_sign_buf *xml) {
    const uint8_t *s;
    size_t n;
    kagi_native_sign_buf_init(xml);
    if (find_xml(provision, len, &s, &n)) { kagi_native_sign_set_error("invalid provisioning profile"); return -1; }
    return kagi_native_sign_buf_append(xml, s, n);
}

int kagi_native_sign_provision_entitlements_xml(const uint8_t *provision, size_t len, kagi_native_sign_buf *xml) {
    kagi_native_sign_buf p;
    if (kagi_native_sign_provision_plist_xml(provision, len, &p)) return -1;
    kagi_native_sign_pl_node *root = pl_parse(p.data, p.len);
    kagi_native_sign_buf_free(&p);
    kagi_native_sign_pl_node *e = pl_get(root, "Entitlements");
    if (!e) { pl_free(root); kagi_native_sign_set_error("profile has no entitlements"); return -1; }
    pl_to_xml(e, xml);
    pl_free(root);
    return 0;
}

static bool ends_with(const char *s, const char *suf) {
    size_t a = strlen(s), b = strlen(suf);
    return a >= b && !strcmp(s + a - b, suf);
}

static bool is_code_bundle_dir(const char *name) {
    return ends_with(name, ".app") || ends_with(name, ".appex") || ends_with(name, ".framework") || ends_with(name, ".xctest");
}

static bool file_is_macho(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    uint8_t m[4];
    size_t n = fread(m, 1, 4, f);
    fclose(f);
    return n == 4 && macho_is(m, 4);
}

static void collect(const char *root, const char *rel, kagi_native_sign_strlist *bundles, kagi_native_sign_strlist *machos) {
    char full[4096];
    path_join(full, sizeof full, root, rel);
    DIR *d = opendir(full);
    if (!d) return;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        char sub[4096], subfull[4096];
        if (*rel) snprintf(sub, sizeof sub, "%s/%s", rel, e->d_name);
        else snprintf(sub, sizeof sub, "%s", e->d_name);
        path_join(subfull, sizeof subfull, root, sub);
        struct stat st;
        if (lstat(subfull, &st)) continue;
        if (S_ISDIR(st.st_mode)) {
            char ip[4096];
            path_join(ip, sizeof ip, subfull, "Info.plist");
            if (is_code_bundle_dir(e->d_name) && is_file(ip)) {
                sl_push(bundles, sub);
                continue;
            }
            if (!strcmp(e->d_name, "_CodeSignature")) continue;
            collect(root, sub, bundles, machos);
        } else if (S_ISREG(st.st_mode)) {
            if (file_is_macho(subfull)) sl_push(machos, sub);
        }
    }
    closedir(d);
}

static int verify_bundle_tree(const char *bundle) {
    char resources[4096], signature_dir[4096];
    path_join(signature_dir, sizeof signature_dir, bundle, "_CodeSignature");
    path_join(resources, sizeof resources, signature_dir, "CodeResources");
    kagi_native_sign_pl_node *resource_plist = pl_parse_file(resources);
    if (!resource_plist || resource_plist->type != kagi_native_sign_pl_dict) {
        pl_free(resource_plist);
        kagi_native_sign_set_error("missing or malformed CodeResources in %s", bundle);
        return -1;
    }
    pl_free(resource_plist);
    kagi_native_sign_strlist bundles = { 0 }, machos = { 0 };
    collect(bundle, "", &bundles, &machos);
    for (size_t i = 0; i < machos.count; i++) {
        char path[4096];
        path_join(path, sizeof path, bundle, machos.items[i]);
        if (kagi_native_sign_macho_verify_signature(path)) {
            sl_free(&bundles); sl_free(&machos);
            return -1;
        }
    }
    for (size_t i = 0; i < bundles.count; i++) {
        char path[4096];
        path_join(path, sizeof path, bundle, bundles.items[i]);
        if (verify_bundle_tree(path)) {
            sl_free(&bundles); sl_free(&machos);
            return -1;
        }
    }
    sl_free(&bundles);
    sl_free(&machos);
    return 0;
}

int kagi_native_sign_verify_signed_app(const char *app_dir) {
    if (!app_dir || !is_dir(app_dir)) { kagi_native_sign_set_error("signed application directory is missing"); return -1; }
    return verify_bundle_tree(app_dir);
}

static void hash_file(const char *path, uint8_t out[32], bool *ok) {
    kagi_native_sign_buf b;
    if (kagi_native_sign_read_file(path, &b)) { *ok = false; return; }
    kagi_native_sign_sha256(b.data, b.len, out);
    kagi_native_sign_buf_free(&b);
    *ok = true;
}

static bool valid_app_group_id(const char *s) {
    if (!s) return false;
    size_t n = strlen(s);
    if (n <= 6 || n > 255) return false;
    if (strncmp(s, "group.", 6) || s[6] == '.') return false;
    if (s[n - 1] == '.' || strstr(s, "..")) return false;
    for (const char *p = s; *p; p++) {
        unsigned char c = (unsigned char)*p;
        if (!isalnum(c) && c != '.' && c != '-' && c != '_') return false;
    }
    return true;
}

static bool app_group_array_has(const kagi_native_sign_pl_node *arr, const char *group) {
    if (!arr || arr->type != kagi_native_sign_pl_array || !group) return false;
    for (size_t i = 0; i < arr->count; i++) {
        kagi_native_sign_pl_node *it = arr->items[i];
        if (it && it->type == kagi_native_sign_pl_string && it->str && !strcmp(it->str, group)) return true;
    }
    return false;
}

static int app_group_append_unique(kagi_native_sign_pl_node *arr, const char *group) {
    if (app_group_array_has(arr, group)) return 0;
    kagi_native_sign_pl_node *n = pl_new_str(group);
    if (!n) { kagi_native_sign_set_error("out of memory"); return -1; }
    if (pl_push(arr, n)) { pl_free(n); kagi_native_sign_set_error("out of memory"); return -1; }
    return 0;
}

static int validate_group_array(const kagi_native_sign_pl_node *arr, const char *label) {
    if (!arr) return 0;
    if (arr->type != kagi_native_sign_pl_array) {
        kagi_native_sign_set_error("App Groups entitlement in the provisioning profile for %s is malformed", label);
        return -1;
    }
    for (size_t i = 0; i < arr->count; i++) {
        kagi_native_sign_pl_node *it = arr->items[i];
        if (!it || it->type != kagi_native_sign_pl_string || !it->str || !*it->str) {
            kagi_native_sign_set_error("App Groups entitlement in the provisioning profile for %s is malformed", label);
            return -1;
        }
    }
    return 0;
}

static int authorize_app_group(const kagi_native_sign_pl_node *profile_ents, const char *group, const char *label) {
    if (!valid_app_group_id(group)) {
        kagi_native_sign_set_error("Invalid App Group identifier: %s", group ? group : "");
        return -1;
    }
    kagi_native_sign_pl_node *arr = pl_get(profile_ents, KAGI_NATIVE_SIGN_APP_GROUPS_KEY);
    if (arr && arr->type != kagi_native_sign_pl_array) {
        kagi_native_sign_set_error("App Groups entitlement in the provisioning profile for %s is malformed", label);
        return -1;
    }
    if (!app_group_array_has(arr, group)) {
        kagi_native_sign_set_error("App Group %s is not authorized by the provisioning profile for %s", group, label);
        return -1;
    }
    return 0;
}

int kagi_native_sign_validate_app_groups(const uint8_t *provision, size_t len,
                                  const char *const *groups, size_t group_count) {
    if (!provision || !len || (group_count && !groups)) {
        kagi_native_sign_set_error("invalid App Groups validation input");
        return -1;
    }
    kagi_native_sign_buf xml;
    if (kagi_native_sign_provision_plist_xml(provision, len, &xml)) return -1;
    kagi_native_sign_pl_node *profile = pl_parse(xml.data, xml.len);
    kagi_native_sign_buf_free(&xml);
    if (!profile) {
        kagi_native_sign_set_error("cannot parse provisioning profile");
        return -1;
    }
    kagi_native_sign_pl_node *ents = pl_get(profile, "Entitlements");
    if (!ents || ents->type != kagi_native_sign_pl_dict) {
        pl_free(profile);
        kagi_native_sign_set_error("profile has no entitlement dictionary");
        return -1;
    }
    for (size_t i = 0; i < group_count; i++) {
        if (authorize_app_group(ents, groups[i], "the main application")) {
            pl_free(profile);
            return -1;
        }
    }
    pl_free(profile);
    return 0;
}

int kagi_native_sign_validate_bundle_app_groups(const char *bundle_dir,
                                         const char *const *groups, size_t group_count) {
    if (!bundle_dir || (group_count && !groups)) {
        kagi_native_sign_set_error("invalid bundle App Groups validation input");
        return -1;
    }
    char path[4096];
    if (path_join(path, sizeof path, bundle_dir, "embedded.mobileprovision")) {
        kagi_native_sign_set_error("embedded profile path is too long");
        return -1;
    }
    kagi_native_sign_buf profile;
    if (kagi_native_sign_read_file(path, &profile)) {
        kagi_native_sign_set_error("extension bundle has no embedded.mobileprovision: %s", bundle_dir);
        return -1;
    }
    int rc = kagi_native_sign_validate_app_groups(profile.data, profile.len, groups, group_count);
    kagi_native_sign_buf_free(&profile);
    return rc;
}

static void merge_extra_entitlements(kagi_native_sign_pl_node *dst, const kagi_native_sign_pl_node *extra, bool include_app_groups) {
    if (!dst || dst->type != kagi_native_sign_pl_dict || !extra || extra->type != kagi_native_sign_pl_dict) return;
    for (size_t i = 0; i < extra->count; i++) {
        kagi_native_sign_pl_node *it = extra->items[i];
        if (!it || !it->key) continue;
        if (!include_app_groups && !strcmp(it->key, KAGI_NATIVE_SIGN_APP_GROUPS_KEY)) continue;
        pl_set(dst, it->key, pl_clone(it));
    }
}

/// Builds the App Groups array for the main application. The profile is the
/// only source of authorization: values from the extra entitlements file and
/// manual selections are accepted only when the profile lists them too.
static int build_root_app_groups(kagi_native_sign_pl_node *ents, const kagi_native_sign_pl_node *profile_ents, const kagi_native_sign_pl_node *extra,
                                 const char **requested, size_t count, int manage) {
    kagi_native_sign_pl_node *final = pl_new(kagi_native_sign_pl_array);
    if (!final) { kagi_native_sign_set_error("out of memory"); return -1; }
    int rc = 0;
    if (!manage) {
        kagi_native_sign_pl_node *profile_groups = pl_get(profile_ents, KAGI_NATIVE_SIGN_APP_GROUPS_KEY);
        if (validate_group_array(profile_groups, "the main application")) rc = -1;
        if (!rc && profile_groups) {
            for (size_t i = 0; i < profile_groups->count && !rc; i++)
                rc = app_group_append_unique(final, profile_groups->items[i]->str);
        }
    }
    for (size_t i = 0; i < count && !rc; i++) {
        const char *group = requested ? requested[i] : NULL;
        if (!group || !*group) { kagi_native_sign_set_error("App Group identifier is empty"); rc = -1; break; }
        rc = authorize_app_group(profile_ents, group, "the main application");
        if (!rc) rc = app_group_append_unique(final, group);
    }
    if (!rc && extra) {
        kagi_native_sign_pl_node *extra_groups = pl_get(extra, KAGI_NATIVE_SIGN_APP_GROUPS_KEY);
        if (extra_groups) {
            if (validate_group_array(extra_groups, "the extra entitlements")) rc = -1;
            for (size_t i = 0; i < extra_groups->count && !rc; i++) {
                const char *group = extra_groups->items[i]->str;
                rc = authorize_app_group(profile_ents, group, "the main application");
                if (!rc) rc = app_group_append_unique(final, group);
            }
        }
    }
    if (rc) {
        pl_free(final);
        return -1;
    }
    if (final->count) {
        pl_set(ents, KAGI_NATIVE_SIGN_APP_GROUPS_KEY, final);
    } else {
        pl_free(final);
        pl_remove(ents, KAGI_NATIVE_SIGN_APP_GROUPS_KEY);
    }
    return 0;
}

/// Loads the effective provisioning profile for an embedded bundle. Apple
/// extensions normally carry their own profile and entitlements; preserving
/// and validating that file is what keeps the main app's App Groups from being
/// copied into an extension that is not authorized for them.
static kagi_native_sign_pl_node *load_nested_profile_ents(kagi_native_sign_sctx *c, const char *dir, const char *bundle_id, bool *ok) {
    *ok = false;
    char pp[4096];
    path_join(pp, sizeof pp, dir, "embedded.mobileprovision");
    kagi_native_sign_buf pb, px;
    kagi_native_sign_buf_init(&pb);
    kagi_native_sign_buf_init(&px);
    if (kagi_native_sign_read_file(pp, &pb)) {
        kagi_native_sign_set_error("missing embedded provisioning profile for %s", bundle_id);
        kagi_native_sign_buf_free(&pb);
        return NULL;
    }
    if (kagi_native_sign_provision_plist_xml(pb.data, pb.len, &px)) {
        kagi_native_sign_buf_free(&pb);
        kagi_native_sign_buf_free(&px);
        return NULL;
    }
    kagi_native_sign_buf_free(&pb);
    kagi_native_sign_pl_node *prof = pl_parse(px.data, px.len);
    kagi_native_sign_buf_free(&px);
    if (!prof) {
        kagi_native_sign_set_error("cannot parse provisioning profile for %s", bundle_id);
        return NULL;
    }
    kagi_native_sign_pl_node *pents = pl_get(prof, "Entitlements");
    if (!pents || pents->type != kagi_native_sign_pl_dict) {
        kagi_native_sign_set_error("provisioning profile for %s has no entitlements", bundle_id);
        pl_free(prof);
        return NULL;
    }
    const char *team = NULL;
    kagi_native_sign_pl_node *teams = pl_get(prof, "TeamIdentifier");
    if (teams && teams->type == kagi_native_sign_pl_array && teams->count && teams->items[0]->type == kagi_native_sign_pl_string)
        team = teams->items[0]->str;
    if (!team || strcmp(team, c->team)) {
        kagi_native_sign_set_error("provisioning profile for %s belongs to a different team", bundle_id);
        pl_free(prof);
        return NULL;
    }
    bool cert_match = false;
    kagi_native_sign_pl_node *certs = pl_get(prof, "DeveloperCertificates");
    if (certs && certs->type == kagi_native_sign_pl_array) {
        for (size_t i = 0; i < certs->count; i++) {
            kagi_native_sign_pl_node *it = certs->items[i];
            if (it && it->type == kagi_native_sign_pl_data && it->data && it->data_len == c->id->cert_len &&
                !memcmp(it->data, c->id->cert_der, it->data_len)) {
                cert_match = true;
                break;
            }
        }
    }
    if (!cert_match) {
        kagi_native_sign_set_error("provisioning profile for %s was not made for this certificate", bundle_id);
        pl_free(prof);
        return NULL;
    }
    const char *profile_appid = pl_get_str(pents, "application-identifier");
    if (profile_appid && *profile_appid && !strchr(profile_appid, '*')) {
        const char *dot = strchr(profile_appid, '.');
        const char *profile_bundle = dot ? dot + 1 : profile_appid;
        if (strcmp(profile_bundle, bundle_id)) {
            kagi_native_sign_set_error("provisioning profile for %s targets %s", bundle_id, profile_bundle);
            pl_free(prof);
            return NULL;
        }
    }
    kagi_native_sign_pl_node *base = pl_clone(pents);
    pl_free(prof);
    if (!base) {
        kagi_native_sign_set_error("out of memory");
        return NULL;
    }
    merge_extra_entitlements(base, c->extra_ents, false);
    if (validate_group_array(pl_get(base, KAGI_NATIVE_SIGN_APP_GROUPS_KEY), bundle_id)) {
        pl_free(base);
        return NULL;
    }
    *ok = true;
    return base;
}

static kagi_native_sign_pl_node *bundle_ents(kagi_native_sign_sctx *c, const char *dir, const char *bundle_id, bool is_root, bool *ok) {
    *ok = false;
    kagi_native_sign_pl_node *base = NULL;
    if (is_root) {
        base = pl_clone(c->root_ents);
        if (!base) kagi_native_sign_set_error("out of memory");
    } else {
        base = load_nested_profile_ents(c, dir, bundle_id, ok);
    }
    if (!base) return NULL;
    if (base->type != kagi_native_sign_pl_dict) {
        kagi_native_sign_set_error("entitlements for %s are not a dictionary", bundle_id);
        pl_free(base);
        return NULL;
    }

    char appid[512];
    const char *prof_appid = pl_get_str(base, "application-identifier");
    if (prof_appid && *prof_appid && !strchr(prof_appid, '*')) {
        snprintf(appid, sizeof appid, "%s", prof_appid);
    } else {
        snprintf(appid, sizeof appid, "%s.%s", c->team, bundle_id);
    }
    pl_set(base, "application-identifier", pl_new_str(appid));

    const char *team_ent = pl_get_str(base, "com.apple.developer.team-identifier");
    if (team_ent && strcmp(team_ent, c->team)) {
        kagi_native_sign_set_error("entitlements for %s belong to a different team", bundle_id);
        pl_free(base);
        return NULL;
    }
    if (!team_ent) pl_set(base, "com.apple.developer.team-identifier", pl_new_str(c->team));

    kagi_native_sign_pl_node *kag = pl_get(base, "keychain-access-groups");
    if (kag && kag->type == kagi_native_sign_pl_array) {
        for (size_t i = 0; i < kag->count; i++) {
            kagi_native_sign_pl_node *it = kag->items[i];
            if (it->type == kagi_native_sign_pl_string && ends_with(it->str, ".*")) {
                free(it->str);
                it->str = strdup(appid);
            }
        }
    }
    *ok = true;
    return base;
}

static int sign_bundle(kagi_native_sign_sctx *c, const char *dir, bool is_app, bool is_root) {
    char ip[4096];
    path_join(ip, sizeof ip, dir, "Info.plist");
    kagi_native_sign_pl_node *info = pl_parse_file(ip);
    if (!info) return -1;
    const char *exe = pl_get_str(info, "CFBundleExecutable");
    const char *bid = pl_get_str(info, "CFBundleIdentifier");
    char exe_s[1024] = "", bid_s[1024] = "";
    if (exe) snprintf(exe_s, sizeof exe_s, "%s", exe);
    if (bid) snprintf(bid_s, sizeof bid_s, "%s", bid);
    pl_free(info);
    if (!*bid_s) {
        const char *b = strrchr(dir, '/');
        snprintf(bid_s, sizeof bid_s, "%s", b ? b + 1 : dir);
    }

    kagi_native_sign_strlist bundles = { 0 }, machos = { 0 };
    collect(dir, "", &bundles, &machos);
    sl_sort(&bundles);
    sl_sort(&machos);
    for (size_t i = 0; i < bundles.count; i++) {
        char sub[4096];
        path_join(sub, sizeof sub, dir, bundles.items[i]);
        bool sub_app = ends_with(sub, ".appex") || ends_with(sub, ".app");
        if (sign_bundle(c, sub, sub_app, false)) { sl_free(&bundles); sl_free(&machos); return -1; }
    }
    for (size_t i = 0; i < machos.count; i++) {
        if (*exe_s && !strcmp(machos.items[i], exe_s)) continue;
        char mp[4096];
        path_join(mp, sizeof mp, dir, machos.items[i]);
        const char *base = strrchr(machos.items[i], '/');
        base = base ? base + 1 : machos.items[i];
        char ident[1024];
        snprintf(ident, sizeof ident, "%s", base);
        char *dot = strrchr(ident, '.');
        if (dot && dot != ident) *dot = 0;
        uint8_t cdh[20];
        if (macho_sign(mp, ident, c->team, NULL, 0, NULL, 0, NULL, false, NULL, false, false, false, c->id, cdh)) {
            sl_free(&bundles); sl_free(&machos); return -1;
        }
        c->done++;
        if (c->progress) c->progress(c->pctx, 0.3 + 0.6 * (double)c->done / (double)(c->total ? c->total : 1), "sign");
    }
    sl_free(&bundles);
    sl_free(&machos);

    char sigdir[4096], crp[4096];
    path_join(sigdir, sizeof sigdir, dir, "_CodeSignature");
    rmtree(sigdir);
    kagi_native_sign_buf xml;
    if (code_resources(dir, *exe_s ? exe_s : NULL, NULL, NULL, NULL, &xml)) return -1;
    mkdirs(sigdir);
    path_join(crp, sizeof crp, sigdir, "CodeResources");
    int rc = kagi_native_sign_write_file(crp, xml.data, xml.len);
    uint8_t res_hash[32];
    kagi_native_sign_sha256(xml.data, xml.len, res_hash);
    kagi_native_sign_buf_free(&xml);
    if (rc) return -1;
    if (!*exe_s) return 0;

    char ep[4096];
    path_join(ep, sizeof ep, dir, exe_s);
    if (!is_file(ep)) { kagi_native_sign_set_error("missing executable %s", ep); return -1; }
    uint8_t info_hash[32];
    bool ok;
    hash_file(ip, info_hash, &ok);
    if (!ok) return -1;

    kagi_native_sign_buf exml, eder;
    kagi_native_sign_buf_init(&exml);
    kagi_native_sign_buf_init(&eder);
    bool gta = false;
    if (is_app) {
        bool ents_ok = false;
        kagi_native_sign_pl_node *e = bundle_ents(c, dir, bid_s, is_root, &ents_ok);
        if (!e || !ents_ok) { sl_free(&bundles); sl_free(&machos); return -1; }
        kagi_native_sign_pl_node *g = pl_get(e, "get-task-allow");
        gta = g && g->type == kagi_native_sign_pl_bool && g->i;
        pl_to_xml(e, &exml);
        ent_to_der(e, &eder);
        pl_free(e);
    }
    uint8_t cdh[20];
    rc = macho_sign(ep, bid_s, c->team, exml.len ? exml.data : NULL, exml.len, eder.len ? eder.data : NULL, eder.len,
                    info_hash, true, res_hash, true, is_app, gta, c->id, cdh);
    kagi_native_sign_buf_free(&exml);
    kagi_native_sign_buf_free(&eder);
    c->done++;
    if (c->progress) c->progress(c->pctx, 0.3 + 0.6 * (double)c->done / (double)(c->total ? c->total : 1), "sign");
    return rc;
}

static size_t count_macho(const char *dir) {
    kagi_native_sign_strlist all = { 0 };
    list_tree(dir, "", &all, false);
    size_t n = 0;
    for (size_t i = 0; i < all.count; i++) {
        char p[4096];
        path_join(p, sizeof p, dir, all.items[i]);
        if (is_file(p) && file_is_macho(p)) n++;
    }
    sl_free(&all);
    return n;
}

static void replace_prefix(kagi_native_sign_pl_node *info, const char *old_main, const char *new_main) {
    const char *b = pl_get_str(info, "CFBundleIdentifier");
    if (!b) return;
    size_t ol = strlen(old_main);
    if (!strncmp(b, old_main, ol) && (b[ol] == '.' || b[ol] == 0)) {
        char nb[1024];
        snprintf(nb, sizeof nb, "%s%s", new_main, b + ol);
        pl_set(info, "CFBundleIdentifier", pl_new_str(nb));
    }
    kagi_native_sign_pl_node *ext = pl_get(info, "NSExtension");
    kagi_native_sign_pl_node *attrs = ext ? pl_get(ext, "NSExtensionAttributes") : NULL;
    const char *wk = attrs ? pl_get_str(attrs, "WKAppBundleIdentifier") : NULL;
    if (wk && !strncmp(wk, old_main, ol)) {
        char nb[1024];
        snprintf(nb, sizeof nb, "%s%s", new_main, wk + ol);
        pl_set(attrs, "WKAppBundleIdentifier", pl_new_str(nb));
    }
    const char *comp = pl_get_str(info, "WKCompanionAppBundleIdentifier");
    if (comp && !strncmp(comp, old_main, ol)) {
        char nb[1024];
        snprintf(nb, sizeof nb, "%s%s", new_main, comp + ol);
        pl_set(info, "WKCompanionAppBundleIdentifier", pl_new_str(nb));
    }
}

static void rename_nested(const char *dir, const char *old_main, const char *new_main) {
    kagi_native_sign_strlist bundles = { 0 }, machos = { 0 };
    collect(dir, "", &bundles, &machos);
    for (size_t i = 0; i < bundles.count; i++) {
        char sub[4096], ip[4096];
        path_join(sub, sizeof sub, dir, bundles.items[i]);
        path_join(ip, sizeof ip, sub, "Info.plist");
        if (!ends_with(sub, ".framework")) {
            kagi_native_sign_pl_node *info = pl_parse_file(ip);
            if (info) {
                replace_prefix(info, old_main, new_main);
                pl_write_file(info, ip);
                pl_free(info);
            }
        }
        rename_nested(sub, old_main, new_main);
    }
    sl_free(&bundles);
    sl_free(&machos);
}

static void copy_provision(const char *dir, const uint8_t *prov, size_t len, bool overwrite) {
    char p[4096];
    path_join(p, sizeof p, dir, "embedded.mobileprovision");
    if (overwrite || !is_file(p)) kagi_native_sign_write_file(p, prov, len);
}

static void fix_substrate_refs(const char *bin) {
    kagi_native_sign_strlist deps = { 0 };
    if (macho_list_dylibs(bin, &deps)) return;
    for (size_t i = 0; i < deps.count; i++) {
        for (int k = 0; SUBSTRATE_PATHS[k]; k++) {
            if (!strcmp(deps.items[i], SUBSTRATE_PATHS[k]) && strcmp(deps.items[i], KAGI_NATIVE_SIGN_HOOK_LOAD)) {
                macho_change_dylib(bin, deps.items[i], KAGI_NATIVE_SIGN_HOOK_LOAD);
                break;
            }
        }
    }
    sl_free(&deps);
}

static bool needs_hook(const char *bin) {
    kagi_native_sign_strlist deps = { 0 };
    bool need = false;
    if (macho_list_dylibs(bin, &deps)) return false;
    for (size_t i = 0; i < deps.count && !need; i++)
        if (!strcmp(deps.items[i], KAGI_NATIVE_SIGN_HOOK_LOAD)) need = true;
    sl_free(&deps);
    return need;
}

static int inject(const char *app, const char *exe_path, const kagi_native_sign_sign_options *o) {
    char fw[4096];
    path_join(fw, sizeof fw, app, "Frameworks");
    mkdirs(fw);
    bool hook = false;
    for (size_t i = 0; i < o->inject_count; i++) {
        const char *src = o->inject_paths[i];
        const char *base = strrchr(src, '/');
        base = base ? base + 1 : src;
        char dst[4096], load[2048];
        path_join(dst, sizeof dst, fw, base);
        rmtree(dst);
        if (copy_tree(src, dst)) return -1;
        char bin[4096];
        if (ends_with(base, ".framework")) {
            char ip[4096];
            path_join(ip, sizeof ip, dst, "Info.plist");
            kagi_native_sign_pl_node *info = pl_parse_file(ip);
            const char *ex = info ? pl_get_str(info, "CFBundleExecutable") : NULL;
            char exn[1024];
            snprintf(exn, sizeof exn, "%s", ex ? ex : base);
            if (!ex) { char *d = strrchr(exn, '.'); if (d) *d = 0; }
            pl_free(info);
            path_join(bin, sizeof bin, dst, exn);
            snprintf(load, sizeof load, "@rpath/%s/%s", base, exn);
        } else {
            snprintf(bin, sizeof bin, "%s", dst);
            snprintf(load, sizeof load, "@rpath/%s", base);
        }
        if (!file_is_macho(bin)) { kagi_native_sign_set_error("%s is not a Mach-O library", base); return -1; }
        fix_substrate_refs(bin);
        if (needs_hook(bin)) hook = true;
        if (macho_add_dylib(exe_path, load, false)) return -1;
    }
    if (hook || (o->inject_count && o->hook_framework_path)) {
        if (o->hook_framework_path) {
            char dst[4096];
            path_join(dst, sizeof dst, fw, "CydiaSubstrate.framework");
            rmtree(dst);
            if (copy_tree(o->hook_framework_path, dst)) return -1;
        } else if (hook) {
            kagi_native_sign_set_error("tweak needs a hooking framework but none is bundled");
            return -1;
        }
    }
    if (o->inject_count) macho_add_rpath(exe_path, "@executable_path/Frameworks");
    return 0;
}

static void set_icon(const char *app, kagi_native_sign_pl_node *info, const char *png) {
    char p[4096];
    path_join(p, sizeof p, app, "KagiIcon60x60@2x.png");
    copy_file(png, p);
    path_join(p, sizeof p, app, "KagiIcon60x60@3x.png");
    copy_file(png, p);
    path_join(p, sizeof p, app, "KagiIcon76x76@2x~ipad.png");
    copy_file(png, p);
    const char *keys[] = { "CFBundleIcons", "CFBundleIcons~ipad" };
    for (int k = 0; k < 2; k++) {
        kagi_native_sign_pl_node *icons = pl_new(kagi_native_sign_pl_dict);
        kagi_native_sign_pl_node *prim = pl_new(kagi_native_sign_pl_dict);
        kagi_native_sign_pl_node *files = pl_new(kagi_native_sign_pl_array);
        pl_push(files, pl_new_str(k ? "KagiIcon76x76" : "KagiIcon60x60"));
        if (k) pl_push(files, pl_new_str("KagiIcon60x60"));
        pl_set(prim, "CFBundleIconFiles", files);
        pl_set(prim, "CFBundleIconName", pl_new_str(""));
        pl_remove(prim, "CFBundleIconName");
        pl_set(icons, "CFBundlePrimaryIcon", prim);
        pl_set(info, keys[k], icons);
    }
    pl_remove(info, "CFBundleIconFile");
    pl_remove(info, "CFBundleIconFiles");
}

int kagi_native_sign_sign_app(const char *app, const uint8_t *provision, size_t provision_len,
                  const kagi_native_sign_identity *id, const kagi_native_sign_sign_options *o,
                  kagi_native_sign_progress_fn progress, void *pctx) {
    static const kagi_native_sign_sign_options none = { 0 };
    if (!o) o = &none;
    kagi_native_sign_buf px;
    if (kagi_native_sign_provision_plist_xml(provision, provision_len, &px)) return -1;
    kagi_native_sign_pl_node *prof = pl_parse(px.data, px.len);
    kagi_native_sign_buf_free(&px);
    if (!prof) { kagi_native_sign_set_error("cannot parse provisioning profile"); return -1; }

    kagi_native_sign_pl_node *profile_ents = pl_clone(pl_get(prof, "Entitlements"));
    kagi_native_sign_pl_node *teams = pl_get(prof, "TeamIdentifier");
    char team[64] = "";
    if (teams && teams->type == kagi_native_sign_pl_array && teams->count && teams->items[0]->type == kagi_native_sign_pl_string)
        snprintf(team, sizeof team, "%s", teams->items[0]->str);
    pl_free(prof);
    if (!profile_ents || profile_ents->type != kagi_native_sign_pl_dict || !*team) {
        pl_free(profile_ents);
        kagi_native_sign_set_error("profile is missing entitlements or team");
        return -1;
    }

    kagi_native_sign_pl_node *extra = NULL;
    if (o->entitlements_xml_path) {
        extra = pl_parse_file(o->entitlements_xml_path);
        if (extra && extra->type != kagi_native_sign_pl_dict) {
            pl_free(extra);
            extra = NULL;
        }
    }

    kagi_native_sign_pl_node *root_ents = pl_clone(profile_ents);
    if (!root_ents) {
        pl_free(profile_ents);
        pl_free(extra);
        kagi_native_sign_set_error("out of memory");
        return -1;
    }
    merge_extra_entitlements(root_ents, extra, true);
    if (build_root_app_groups(root_ents, profile_ents, extra,
                              o->app_groups, o->app_group_count, o->manage_app_groups)) {
        pl_free(profile_ents);
        pl_free(root_ents);
        pl_free(extra);
        return -1;
    }
    pl_free(profile_ents);

    const char *appid = pl_get_str(root_ents, "application-identifier");
    char prof_bid[512] = "";
    bool wildcard = true;
    if (appid) {
        const char *dot = strchr(appid, '.');
        if (dot) snprintf(prof_bid, sizeof prof_bid, "%s", dot + 1);
        wildcard = strchr(prof_bid, '*') != NULL;
    }

    if (progress) progress(pctx, 0.2, "prepare");
    char ip[4096];
    path_join(ip, sizeof ip, app, "Info.plist");
    kagi_native_sign_pl_node *info = pl_parse_file(ip);
    if (!info) { pl_free(root_ents); pl_free(extra); return -1; }
    const char *old = pl_get_str(info, "CFBundleIdentifier");
    char old_bid[512];
    snprintf(old_bid, sizeof old_bid, "%s", old ? old : "");
    char new_bid[512];
    if (o->bundle_id && *o->bundle_id) snprintf(new_bid, sizeof new_bid, "%s", o->bundle_id);
    else snprintf(new_bid, sizeof new_bid, "%s", old_bid);
    /* Explicit profile: use its bundle ID unless the caller asked for one (e.g. the app's own). */
    if (!wildcard && *prof_bid && !(o->bundle_id && *o->bundle_id)) snprintf(new_bid, sizeof new_bid, "%s", prof_bid);
    else if (wildcard && strlen(prof_bid) > 1) {
        size_t prefix_len = strlen(prof_bid) - 1;
        if (strncmp(new_bid, prof_bid, prefix_len)) {
            size_t suffix_len = strlen(new_bid);
            if (prefix_len + suffix_len >= sizeof new_bid) {
                pl_free(info);
                pl_free(root_ents);
                pl_free(extra);
                kagi_native_sign_set_error("custom bundle identifier is too long for the provisioning profile prefix");
                return -1;
            }
            memmove(new_bid + prefix_len, new_bid, suffix_len + 1);
            memcpy(new_bid, prof_bid, prefix_len);
        }
    }
    pl_set(info, "CFBundleIdentifier", pl_new_str(new_bid));
    if (o->display_name && *o->display_name) {
        pl_set(info, "CFBundleDisplayName", pl_new_str(o->display_name));
        pl_set(info, "CFBundleName", pl_new_str(o->display_name));
    }
    if (o->version && *o->version) pl_set(info, "CFBundleVersion", pl_new_str(o->version));
    if (o->short_version && *o->short_version) pl_set(info, "CFBundleShortVersionString", pl_new_str(o->short_version));
    if (o->file_sharing) {
        kagi_native_sign_pl_node *t = pl_new(kagi_native_sign_pl_bool); t->i = 1;
        pl_set(info, "UIFileSharingEnabled", t);
        t = pl_new(kagi_native_sign_pl_bool); t->i = 1;
        pl_set(info, "LSSupportsOpeningDocumentsInPlace", t);
    }
    if (o->remove_url_schemes) pl_remove(info, "CFBundleURLTypes");
    if (o->min_ios && *o->min_ios) pl_set(info, "MinimumOSVersion", pl_new_str(o->min_ios));
    pl_remove(info, "UISupportedDevices");
    if (o->icon_png_path && *o->icon_png_path) set_icon(app, info, o->icon_png_path);
    const char *exe = pl_get_str(info, "CFBundleExecutable");
    char exe_path[4096];
    path_join(exe_path, sizeof exe_path, app, exe ? exe : "");
    if (pl_write_file(info, ip)) { pl_free(info); pl_free(root_ents); pl_free(extra); return -1; }
    pl_free(info);

    char pp[4096];
    path_join(pp, sizeof pp, app, "PlugIns");
    if (o->remove_plugins || (!wildcard && is_dir(pp))) {
        rmtree(pp);
        path_join(pp, sizeof pp, app, "Extensions");
        rmtree(pp);
    }
    if (o->remove_watch || !wildcard) {
        path_join(pp, sizeof pp, app, "Watch");
        rmtree(pp);
    }
    path_join(pp, sizeof pp, app, "SC_Info");
    rmtree(pp);
    if (strcmp(old_bid, new_bid)) rename_nested(app, old_bid, new_bid);

    if (o->inject_count || o->hook_framework_path) {
        if (progress) progress(pctx, 0.25, "inject");
        if (o->inject_count && inject(app, exe_path, o)) { pl_free(root_ents); pl_free(extra); return -1; }
    }

    copy_provision(app, provision, provision_len, true);
    kagi_native_sign_sctx c = { root_ents, extra, team, id, progress, pctx, 0, count_macho(app) };
    int rc = sign_bundle(&c, app, true, true);
    pl_free(root_ents);
    pl_free(extra);
    if (progress && rc == 0) progress(pctx, 0.9, "sign");
    return rc;
}

static int find_app(const char *payload, char *out, size_t cap) {
    DIR *d = opendir(payload);
    if (!d) { kagi_native_sign_set_error("IPA has no Payload folder"); return -1; }
    struct dirent *e;
    int rc = -1;
    while ((e = readdir(d))) {
        if (ends_with(e->d_name, ".app")) {
            path_join(out, cap, payload, e->d_name);
            rc = 0;
            break;
        }
    }
    closedir(d);
    if (rc) kagi_native_sign_set_error("no .app inside Payload");
    return rc;
}

typedef struct {
    kagi_native_sign_progress_fn fn;
    void *ctx;
    double base, kagi_native_sign_span;
} kagi_native_sign_sub_progress;

static void sub_cb(void *v, double f, const char *stage) {
    kagi_native_sign_sub_progress *s = v;
    if (s->fn) s->fn(s->ctx, s->base + s->kagi_native_sign_span * f, stage);
}

int kagi_native_sign_sign_ipa(const char *ipa_in, const char *ipa_out, const char *work,
                  const uint8_t *provision, size_t provision_len,
                  const kagi_native_sign_identity *id, const kagi_native_sign_sign_options *o,
                  kagi_native_sign_progress_fn progress, void *pctx) {
    rmtree(work);
    if (mkdirs(work)) return -1;
    kagi_native_sign_sub_progress sp = { progress, pctx, 0.0, 0.2 };
    if (kagi_native_sign_unzip(ipa_in, work, sub_cb, &sp)) return -1;
    char payload[4096], app[4096];
    path_join(payload, sizeof payload, work, "Payload");
    if (find_app(payload, app, sizeof app)) return -1;
    if (kagi_native_sign_sign_app(app, provision, provision_len, id, o, progress, pctx)) return -1;
    char pk[4096];
    snprintf(pk, sizeof pk, "%s.pack", work);
    rmtree(pk);
    mkdirs(pk);
    char dst[4096];
    path_join(dst, sizeof dst, pk, "Payload");
    if (rename(payload, dst)) { kagi_native_sign_set_error("cannot move Payload"); return -1; }
    kagi_native_sign_sub_progress zp = { progress, pctx, 0.9, 0.1 };
    int level = o ? o->compression_level : 6;
    if (level < 0 || level > 9) level = 6;
    int rc = kagi_native_sign_zip_dir(pk, ipa_out, level, sub_cb, &zp);
    rmtree(pk);
    rmtree(work);
    return rc;
}

int kagi_native_sign_macho_inject(const char *binary, const char *load_path, int weak) {
    return macho_add_dylib(binary, load_path, weak != 0);
}
