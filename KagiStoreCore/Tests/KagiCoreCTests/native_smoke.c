#include "kagi_native_sign.h"
#include "kagi_native_sign_internal.h"
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zlib.h>

static int fail(const char *message) {
    fprintf(stderr, "FAIL: %s (%s)\n", message, kagi_native_sign_last_error());
    return 1;
}

static void hex(const uint8_t *bytes, size_t length, char *out) {
    static const char digits[] = "0123456789abcdef";
    for (size_t i = 0; i < length; i++) {
        out[i * 2] = digits[bytes[i] >> 4];
        out[i * 2 + 1] = digits[bytes[i] & 15];
    }
    out[length * 2] = 0;
}

static void octal_field(char *field, size_t width, unsigned value) {
    char buffer[32];
    snprintf(buffer, sizeof buffer, "%0*o", (int)width - 1, value);
    memcpy(field, buffer, width - 1);
    field[width - 1] = '\0';
}

static int join_path(char *out, size_t capacity, const char *root, const char *leaf) {
    size_t root_len = strlen(root), leaf_len = strlen(leaf);
    if (root_len + 1 + leaf_len + 1 > capacity) return -1;
    memcpy(out, root, root_len);
    out[root_len] = '/';
    memcpy(out + root_len + 1, leaf, leaf_len + 1);
    return 0;
}

static int write_tar(const char *path, uint8_t **out, size_t *out_len) {
    const size_t length = 1536;
    uint8_t *tar = calloc(1, length);
    if (!tar) return -1;
    char *header = (char *)tar;
    memcpy(header, "proof.txt", 9);
    octal_field(header + 100, 8, 0644);
    octal_field(header + 108, 8, 0);
    octal_field(header + 116, 8, 0);
    octal_field(header + 124, 12, 3);
    octal_field(header + 136, 12, 0);
    memset(header + 148, ' ', 8);
    header[156] = '0';
    memcpy(header + 257, "ustar", 5);
    header[262] = '\0';
    header[263] = '0';
    header[264] = '0';
    unsigned checksum = 0;
    for (size_t i = 0; i < 512; i++) checksum += tar[i];
    snprintf(header + 148, 7, "%06o", checksum);
    header[154] = '\0';
    header[155] = ' ';
    memcpy(tar + 512, "yes", 3);
    (void)path;
    *out = tar;
    *out_len = length;
    return 0;
}

static int write_deb(const char *path, const uint8_t *tar, size_t tar_len) {
    size_t zstd_len = 10 + 3 + tar_len;
    uint8_t *zstd = malloc(zstd_len);
    if (!zstd) return -1;
    zstd[0] = 0x28; zstd[1] = 0xb5; zstd[2] = 0x2f; zstd[3] = 0xfd;
    zstd[4] = 0xa0;
    zstd[5] = (uint8_t)tar_len;
    zstd[6] = (uint8_t)(tar_len >> 8);
    zstd[7] = (uint8_t)(tar_len >> 16);
    zstd[8] = (uint8_t)(tar_len >> 24);
    uint32_t block = ((uint32_t)tar_len << 3) | 1;
    zstd[9] = (uint8_t)block;
    zstd[10] = (uint8_t)(block >> 8);
    zstd[11] = (uint8_t)(block >> 16);
    memcpy(zstd + 12, tar, tar_len);
    zstd_len = 12 + tar_len;

    FILE *file = fopen(path, "wb");
    if (!file) { free(zstd); return -1; }
    fputs("!<arch>\n", file);
    char header[60];
    memset(header, ' ', sizeof header);
    memcpy(header, "data.tar.zst/", 13);
    memcpy(header + 16, "0", 1);
    memcpy(header + 28, "0", 1);
    memcpy(header + 34, "0", 1);
    memcpy(header + 40, "100644", 6);
    snprintf(header + 48, 11, "%zu", zstd_len);
    header[58] = '`'; header[59] = '\n';
    int ok = fwrite(header, 1, sizeof header, file) == sizeof header
        && fwrite(zstd, 1, zstd_len, file) == zstd_len;
    if (zstd_len & 1) fputc('\n', file);
    fclose(file);
    free(zstd);
    return ok ? 0 : -1;
}


static int contains_bytes(const uint8_t *data, size_t len, const char *text) { size_t n=strlen(text); if(n>len)return 0; for(size_t i=0;i+n<=len;i++) if(!memcmp(data+i,text,n)) return 1; return 0; }
static void put_le16(uint8_t *p, uint16_t v) { p[0]=(uint8_t)v; p[1]=(uint8_t)(v>>8); }
static void put_le32(uint8_t *p, uint32_t v) { for (int i=0;i<4;i++) p[i]=(uint8_t)(v>>(8*i)); }
static void put_le64(uint8_t *p, uint64_t v) { for (int i=0;i<8;i++) p[i]=(uint8_t)(v>>(8*i)); }
static void put_be32(uint8_t *p, uint32_t v) { p[0]=(uint8_t)(v>>24);p[1]=(uint8_t)(v>>16);p[2]=(uint8_t)(v>>8);p[3]=(uint8_t)v; }

static int write_zip64_fixture(const char *path, const char *name, const uint8_t *data, size_t n) {
    size_t nl=strlen(name); if (nl>255 || n>UINT32_MAX) return -1;
    uint32_t crc=(uint32_t)crc32(0L, data, (uInt)n);
    size_t local=30+nl+20+n, central=46+nl+28, total=local+central+56+20+22;
    uint8_t *b=calloc(1,total); if(!b) return -1;
    size_t o=0;
    put_le32(b+o,0x04034b50);put_le16(b+o+4,45);put_le32(b+o+14,crc);put_le32(b+o+18,UINT32_MAX);put_le32(b+o+22,UINT32_MAX);put_le16(b+o+26,(uint16_t)nl);put_le16(b+o+28,20);o+=30;
    memcpy(b+o,name,nl);o+=nl;put_le16(b+o,1);put_le16(b+o+2,16);put_le64(b+o+4,n);put_le64(b+o+12,n);o+=20;memcpy(b+o,data,n);o+=n;
    size_t cd_off=o;
    put_le32(b+o,0x02014b50);put_le16(b+o+4,45);put_le16(b+o+6,45);put_le32(b+o+16,crc);put_le32(b+o+20,UINT32_MAX);put_le32(b+o+24,UINT32_MAX);put_le16(b+o+28,(uint16_t)nl);put_le16(b+o+30,28);put_le32(b+o+42,UINT32_MAX);o+=46;
    memcpy(b+o,name,nl);o+=nl;put_le16(b+o,1);put_le16(b+o+2,24);put_le64(b+o+4,n);put_le64(b+o+12,n);put_le64(b+o+20,0);o+=28;
    size_t cd_len=o-cd_off;
    put_le32(b+o,0x06064b50);put_le64(b+o+4,44);put_le16(b+o+12,45);put_le16(b+o+14,45);put_le32(b+o+20,0);put_le32(b+o+24,0);put_le64(b+o+24,1);put_le64(b+o+32,1);put_le64(b+o+40,cd_len);put_le64(b+o+48,cd_off);o+=56;
    put_le32(b+o,0x07064b50);put_le32(b+o+4,0);put_le64(b+o+8,o-56);put_le32(b+o+16,1);o+=20;
    put_le32(b+o,0x06054b50);put_le16(b+o+8,UINT16_MAX);put_le16(b+o+10,UINT16_MAX);put_le32(b+o+12,UINT32_MAX);put_le32(b+o+16,UINT32_MAX);o+=22;
    FILE *f=fopen(path,"wb");if(!f){free(b);return -1;}int ok=fwrite(b,1,o,f)==o;fclose(f);free(b);return ok?0:-1;
}

static int write_code_directory_macho(const char *path) {
    enum { CODE_LIMIT=48, CD_LEN=77, CMS_LEN=12, SUPER_LEN=117, TOTAL=48+SUPER_LEN };
    uint8_t b[TOTAL]; memset(b,0,sizeof b);
    b[0]=0xcf;b[1]=0xfa;b[2]=0xed;b[3]=0xfe; put_le32(b+12,2);put_le32(b+16,1);put_le32(b+20,16);
    put_le32(b+32,0x1d);put_le32(b+36,16);put_le32(b+40,CODE_LIMIT);put_le32(b+44,SUPER_LEN);
    uint8_t *super=b+CODE_LIMIT;put_be32(super,0xfade0cc0);put_be32(super+4,SUPER_LEN);put_be32(super+8,2);
    put_be32(super+12,0);put_be32(super+16,28);put_be32(super+20,0x10000);put_be32(super+24,28+CD_LEN);
    uint8_t *cd=super+28;put_be32(cd,0xfade0c02);put_be32(cd+4,CD_LEN);put_be32(cd+8,0x20001);put_be32(cd+16,45);put_be32(cd+20,44);put_be32(cd+28,1);put_be32(cd+32,CODE_LIMIT);cd[36]=32;cd[37]=2;cd[39]=12;cd[44]=0;
    kagi_native_sign_sha256(b,CODE_LIMIT,cd+45);
    uint8_t *cms=super+28+CD_LEN;put_be32(cms,0xfade0b01);put_be32(cms+4,CMS_LEN);put_be32(cms+8,0);
    FILE *f=fopen(path,"wb");if(!f)return -1;int ok=fwrite(b,1,sizeof b,f)==sizeof b;fclose(f);return ok?0:-1;
}

int native_smoke_main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    uint8_t digest[32];
    char digest_text[65];
    kagi_native_sign_sha256("abc", 3, digest);
    hex(digest, sizeof digest, digest_text);
    if (strcmp(digest_text, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"))
        return fail("SHA-256 vector");
    puts("PASS SHA-256");

    uint8_t derived[32];
    char derived_text[65];
    kagi_native_sign_pbkdf2_sha256((const uint8_t *)"password", 8, (const uint8_t *)"salt", 4, 1, derived, sizeof derived);
    hex(derived, sizeof derived, derived_text);
    if (strcmp(derived_text, "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b"))
        return fail("PBKDF2-HMAC-SHA256 vector");
    puts("PASS PBKDF2-HMAC-SHA256");

    uint8_t key[16] = { 0 }, iv[12] = { 0 };
    const uint8_t ciphertext[16] = { 0x03,0x88,0xda,0xce,0x60,0xb6,0xa3,0x92,0xf3,0x28,0xc2,0xb9,0x71,0xb2,0xfe,0x78 };
    const uint8_t tag[16] = { 0xab,0x6e,0x47,0xd4,0x2c,0xec,0x13,0xbd,0xf5,0x3a,0x67,0xb2,0x12,0x57,0xbd,0xdf };
    kagi_native_sign_buf plain;
    if (kagi_native_sign_aes_gcm_decrypt(key, sizeof key, iv, sizeof iv, NULL, 0, ciphertext, sizeof ciphertext, tag, &plain))
        return fail("AES-GCM decrypt vector");
    int zero_plain = plain.len == 16;
    for (size_t i = 0; i < plain.len; i++) zero_plain &= plain.data[i] == 0;
    kagi_native_sign_buf_free(&plain);
    if (!zero_plain) return fail("AES-GCM plaintext mismatch");
    puts("PASS AES-GCM");

    const char *entitlements = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>get-task-allow</key><true/><key>application-identifier</key><string>TEAM.example.app</string></dict></plist>";
    kagi_native_sign_buf canonical_xml, ent_der;
    if (kagi_native_sign_entitlements_encode_xml_der((const uint8_t *)entitlements, strlen(entitlements), &canonical_xml, &ent_der))
        return fail("XML/DER entitlements encoding");
    if (!canonical_xml.len || !ent_der.len || ent_der.data[0] != 0x70)
        return fail("XML/DER parity outputs");
    kagi_native_sign_buf_free(&canonical_xml);
    kagi_native_sign_buf_free(&ent_der);
    puts("PASS XML/DER entitlements from one dictionary");

    const char *profile = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>com.apple.security.application-groups</key><array><string>group.allowed</string></array></dict></dict></plist>";
    const char *allowed[] = { "group.allowed" };
    const char *blocked[] = { "group.not-authorized" };
    if (kagi_native_sign_validate_app_groups((const uint8_t *)profile, strlen(profile), allowed, 1))
        return fail("authorized App Group");
    if (!kagi_native_sign_validate_app_groups((const uint8_t *)profile, strlen(profile), blocked, 1))
        return fail("unauthorized App Group was accepted");
    puts("PASS App Group authorization/rejection");

    uint8_t zstd_frame[] = { 0x28,0xb5,0x2f,0xfd,0x20,0x03,0x19,0x00,0x00,'z','s','t' };
    kagi_native_sign_buf decoded;
    if (kagi_native_sign_zstd_decode(zstd_frame, sizeof zstd_frame, &decoded)) return fail("zstd raw-frame decode");
    int zstd_ok = decoded.len == 3 && !memcmp(decoded.data, "zst", 3);
    if (!zstd_ok) fprintf(stderr, "zstd decoded len=%zu bytes=%02x %02x %02x\n", decoded.len, decoded.len>0?decoded.data[0]:0, decoded.len>1?decoded.data[1]:0, decoded.len>2?decoded.data[2]:0);
    kagi_native_sign_buf_free(&decoded);
    if (!zstd_ok) return fail("zstd raw-frame content");
    puts("PASS zstd raw frame");

    char extension_temp[] = "/tmp/kagi-core-extensions-XXXXXX";
    char *extension_root = mkdtemp(extension_temp);
    if (!extension_root) return fail("extension profile fixture root");
    const char *extension_profiles[2] = {
        "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>com.apple.security.application-groups</key><array><string>group.extension.one</string></array></dict></dict></plist>",
        "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Entitlements</key><dict><key>com.apple.security.application-groups</key><array><string>group.extension.two</string></array></dict></dict></plist>"
    };
    const char *extension_groups[2] = { "group.extension.one", "group.extension.two" };
    char appex_paths[2][512], profile_paths[2][512];
    for (int i=0;i<2;i++) {
        char leaf[32];snprintf(leaf,sizeof leaf,"PlugIns/Extension%d.appex",i+1);
        if(join_path(appex_paths[i],sizeof appex_paths[i],extension_root,leaf))return fail("appex fixture path");
        char plugins[512];if(join_path(plugins,sizeof plugins,extension_root,"PlugIns"))return fail("PlugIns fixture path");
        if(i==0 && mkdir(plugins,0700))return fail("PlugIns fixture directory");
        if(mkdir(appex_paths[i],0700))return fail("appex fixture directory");
        if(join_path(profile_paths[i],sizeof profile_paths[i],appex_paths[i],"embedded.mobileprovision"))return fail("appex profile path");
        FILE *pf=fopen(profile_paths[i],"wb");if(!pf)return fail("appex profile fixture write");
        fwrite(extension_profiles[i],1,strlen(extension_profiles[i]),pf);fclose(pf);
        const char *authorized[]={extension_groups[i]};
        const char *unauthorized[]={extension_groups[1-i]};
        if(kagi_native_sign_validate_bundle_app_groups(appex_paths[i],authorized,1) ||
           !kagi_native_sign_validate_bundle_app_groups(appex_paths[i],unauthorized,1)) return fail("nested appex profile isolation");
    }
    char ext_cleanup[600];snprintf(ext_cleanup,sizeof ext_cleanup,"rm -rf '%s'",extension_root);(void)system(ext_cleanup);
    puts("PASS nested .appex profile authorization isolation");


    char temp[] = "/tmp/kagi-native-smoke-XXXXXX";
    char *root = mkdtemp(temp);
    if (!root) return fail("temporary directory");
    char macho_path[512], app_fixture[512], info_path[512], resource_path[512], sigdir[512], code_resources_path[512];
    if (join_path(macho_path, sizeof macho_path, root, "CodeDirectory.macho") || write_code_directory_macho(macho_path)) return fail("Mach-O CodeDirectory fixture");
    if (kagi_native_sign_macho_verify_signature(macho_path)) return fail("Mach-O/CodeDirectory validation");
    FILE *mut=fopen(macho_path,"r+b");if(!mut)return fail("Mach-O tamper fixture");if(fseek(mut,0,SEEK_SET)||fputc(0,mut)==EOF){fclose(mut);return fail("Mach-O tamper write");}fclose(mut);
    if (!kagi_native_sign_macho_verify_signature(macho_path)) return fail("tampered CodeDirectory was accepted");
    puts("PASS Mach-O CodeDirectory validation and tamper rejection");

    if (join_path(app_fixture,sizeof app_fixture,root,"Fixture.app") || mkdir(app_fixture,0700)) return fail("CodeResources fixture directory");
    if (join_path(info_path,sizeof info_path,app_fixture,"Info.plist")) return fail("CodeResources Info.plist path");
    FILE *info_file=fopen(info_path,"wb");if(!info_file)return fail("CodeResources Info.plist create");
    const char *info_xml="<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>example.fixture</string></dict></plist>";
    fwrite(info_xml,1,strlen(info_xml),info_file);fclose(info_file);
    if (join_path(resource_path,sizeof resource_path,app_fixture,"payload.dat")) return fail("resource path");
    FILE *resource=fopen(resource_path,"wb");if(!resource)return fail("resource create");fwrite("resource",1,8,resource);fclose(resource);
    kagi_native_sign_buf resources_xml;
    if (kagi_native_sign_code_resources(app_fixture,NULL,NULL,NULL,NULL,&resources_xml)) return fail("CodeResources generation");
    int has_payload=resources_xml.len && contains_bytes(resources_xml.data,resources_xml.len,"payload.dat");
    kagi_native_sign_buf_free(&resources_xml);
    if (!has_payload) return fail("CodeResources resource seal");
    if (join_path(sigdir,sizeof sigdir,app_fixture,"_CodeSignature") || mkdir(sigdir,0700) || join_path(code_resources_path,sizeof code_resources_path,sigdir,"CodeResources")) return fail("CodeResources output path");
    kagi_native_sign_buf resources_written;
    if (kagi_native_sign_code_resources(app_fixture,NULL,NULL,NULL,NULL,&resources_written)) return fail("CodeResources regeneration");
    FILE *resources_file=fopen(code_resources_path,"wb");if(!resources_file)return fail("CodeResources output open");fwrite(resources_written.data,1,resources_written.len,resources_file);fclose(resources_file);kagi_native_sign_buf_free(&resources_written);
    puts("PASS _CodeSignature/CodeResources generation");

    char source[512], archive[512], extracted[512], zip64[512], zip64_out[512], deb_path[512], deb_out[512], proof[512];
    snprintf(source, sizeof source, "%s/source", root);
    snprintf(archive, sizeof archive, "%s/test.ipa", root);
    snprintf(extracted, sizeof extracted, "%s/unpacked", root);
    snprintf(deb_path, sizeof deb_path, "%s/test.deb", root);
    snprintf(deb_out, sizeof deb_out, "%s/deb-unpacked", root);
    if (join_path(proof, sizeof proof, deb_out, "proof.txt")) return fail(".deb output path");
    FILE *f = NULL;
    if (join_path(zip64,sizeof zip64,root,"strict-zip64.ipa") || join_path(zip64_out,sizeof zip64_out,root,"strict-zip64-unpacked")) return fail("ZIP64 fixture paths");
    if (write_zip64_fixture(zip64,"roundtrip.txt",(const uint8_t *)"zip64-roundtrip",15) || kagi_native_sign_unzip(zip64,zip64_out,NULL,NULL)) return fail("ZIP64 archive fixture extraction");
    char zip64_file[512];if(join_path(zip64_file,sizeof zip64_file,zip64_out,"roundtrip.txt"))return fail("ZIP64 extracted file path");
    f=fopen(zip64_file,"rb");char zip64_content[16]={0};if(!f||fread(zip64_content,1,15,f)!=15||strcmp(zip64_content,"zip64-roundtrip"))return fail("ZIP64 archive content");fclose(f);
    puts("PASS ZIP64 entry and end-record round-trip");

    if (mkdir(source, 0700)) return fail("source directory creation");
    char source_file[512];
    if (join_path(source_file, sizeof source_file, source, "roundtrip.txt")) return fail("source file path");
    f = fopen(source_file, "wb");
    if (!f || fwrite("zip64-roundtrip", 1, 15, f) != 15) return fail("source file write");
    fclose(f);
    if (kagi_native_sign_zip_dir(source, archive, 6, NULL, NULL)) return fail("ZIP64 archive write");
    if (kagi_native_sign_unzip(archive, extracted, NULL, NULL)) return fail("ZIP64 archive extraction");
    char roundtrip[512];
    if (join_path(roundtrip, sizeof roundtrip, extracted, "roundtrip.txt")) return fail("round-trip path");
    f = fopen(roundtrip, "rb");
    char zip_data[16] = { 0 };
    if (!f || fread(zip_data, 1, 15, f) != 15 || strcmp(zip_data, "zip64-roundtrip")) return fail("ZIP64 round-trip content");
    fclose(f);
    puts("PASS ZIP64 IPA round-trip");

    uint8_t *tar_data = NULL;
    size_t tar_len = 0;
    if (write_tar("", &tar_data, &tar_len) || write_deb(deb_path, tar_data, tar_len)) return fail(".deb fixture creation");
    free(tar_data);
    if (kagi_native_sign_extract_deb(deb_path, deb_out)) return fail(".deb with built-in zstd extraction");
    f = fopen(proof, "rb");
    char proof_data[4] = { 0 };
    if (!f || fread(proof_data, 1, 3, f) != 3 || strcmp(proof_data, "yes")) return fail(".deb extracted file");
    fclose(f);
    puts("PASS .deb + zstd extraction");

    char cleanup[600];
    snprintf(cleanup, sizeof cleanup, "rm -rf '%s'", root);
    (void)system(cleanup);
    puts("Native C smoke suite passed");
    return 0;
}
