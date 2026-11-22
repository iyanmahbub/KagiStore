#include "KagiSubstrateLoader.h"
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint8_t *data;
    size_t len;
    size_t cap;
} kagi_buf_t;

static int kagi_buf_reserve(kagi_buf_t *b, size_t extra) {
    if (b->len + extra <= b->cap) return 0;
    size_t next = b->cap ? b->cap * 2 : 4096;
    while (next < b->len + extra) {
        if (next > (size_t)256 * 1024 * 1024) return -1;
        next *= 2;
    }
    uint8_t *nb = (uint8_t *)realloc(b->data, next);
    if (!nb) return -1;
    b->data = nb;
    b->cap = next;
    return 0;
}

static int kagi_buf_append(kagi_buf_t *b, const uint8_t *p, size_t n) {
    if (n == 0) return 0;
    if (kagi_buf_reserve(b, n) != 0) return -1;
    memcpy(b->data + b->len, p, n);
    b->len += n;
    return 0;
}

typedef struct {
    const uint8_t *p;
    int64_t bit;
} zstd_bwd_t;

static int zstd_bwd_init(zstd_bwd_t *b, const uint8_t *p, size_t n) {
    if (n == 0) return -1;
    uint8_t last = p[n - 1];
    if (last == 0) return -1;
    int hb = 7;
    while (((last >> hb) & 1) == 0) hb--;
    b->p = p;
    b->bit = (int64_t)(n - 1) * 8 + hb;
    return 0;
}

static uint64_t zstd_bwd_read(zstd_bwd_t *b, int nb) {
    if (nb <= 0) return 0;
    uint64_t val = 0;
    for (int i = 0; i < nb; i++) {
        b->bit--;
        int bitv = 0;
        if (b->bit >= 0) {
            bitv = (b->p[b->bit >> 3] >> (b->bit & 7)) & 1;
        }
        val = (val << 1) | (uint64_t)bitv;
    }
    return val;
}

typedef struct {
    uint8_t *sym;
    uint8_t *nb;
    uint16_t *base;
    int log;
    int size;
} zstd_fse_t;

static void zstd_fse_free(zstd_fse_t *t) {
    free(t->sym);
    free(t->nb);
    free(t->base);
    memset(t, 0, sizeof(*t));
}

static int zstd_fse_build(zstd_fse_t *t, const int16_t *norm, int nsym, int log) {
    int size = 1 << log;
    zstd_fse_free(t);
    t->sym = (uint8_t *)calloc((size_t)size, 1);
    t->nb = (uint8_t *)calloc((size_t)size, 1);
    t->base = (uint16_t *)calloc((size_t)size, sizeof(uint16_t));
    uint16_t *next = (uint16_t *)calloc((size_t)nsym, sizeof(uint16_t));
    if (!t->sym || !t->nb || !t->base || !next) {
        free(next);
        zstd_fse_free(t);
        return -1;
    }
    t->log = log;
    t->size = size;

    int high = size - 1;
    for (int s = 0; s < nsym; s++) {
        if (norm[s] == -1) {
            if (high < 0) { free(next); zstd_fse_free(t); return -1; }
            t->sym[high--] = (uint8_t)s;
            next[s] = 1;
        } else if (norm[s] > 0) {
            next[s] = (uint16_t)norm[s];
        }
    }

    int pos = 0;
    int step = (size >> 1) + (size >> 3) + 3;
    int mask = size - 1;
    for (int s = 0; s < nsym; s++) {
        for (int i = 0; i < norm[s]; i++) {
            t->sym[pos] = (uint8_t)s;
            do {
                pos = (pos + step) & mask;
            } while (pos > high);
        }
    }
    if (pos != 0) {
        free(next);
        zstd_fse_free(t);
        return -1;
    }

    for (int i = 0; i < size; i++) {
        uint8_t s = t->sym[i];
        uint16_t st = next[s]++;
        int hb = 0;
        while ((1 << (hb + 1)) <= (int)st) hb++;
        int nbits = log - hb;
        t->nb[i] = (uint8_t)nbits;
        t->base[i] = (uint16_t)((st << nbits) - size);
    }
    free(next);
    return 0;
}

static int zstd_fse_read_norm(const uint8_t *p, size_t n, int max_sym, int16_t *norm, int *out_nsym, int *out_log, size_t *consumed) {
    if (n == 0) return -1;
    uint64_t bitpos = 0;
    uint64_t total_bits = (uint64_t)n * 8;

    #define READ_BITS(nb) ({ \
        int _nb = (nb); \
        uint64_t _v = 0; \
        if (bitpos + (uint64_t)_nb > total_bits) return -1; \
        for (int _k = 0; _k < _nb; _k++) { \
            uint64_t _bp = bitpos + (uint64_t)_k; \
            _v |= (uint64_t)((p[_bp >> 3] >> (_bp & 7)) & 1) << _k; \
        } \
        bitpos += (uint64_t)_nb; \
        _v; \
    })

    int log = (int)READ_BITS(4) + 5;
    if (log > 15) return -1;
    int remaining = (1 << log) + 1;
    int sym = 0;
    memset(norm, 0, (size_t)(max_sym + 1) * sizeof(int16_t));

    while (remaining > 1 && sym <= max_sym) {
        int max_bits = 0;
        while ((1 << max_bits) <= remaining) max_bits++;
        if (bitpos >= total_bits) return -1;

        int low_bits = max_bits - 1;
        uint64_t thresh = ((uint64_t)1 << max_bits) - 1 - (uint64_t)remaining;
        uint64_t v = READ_BITS(low_bits);
        if (v >= thresh) {
            uint64_t extra = READ_BITS(1);
            v = (v << 1) + extra - thresh; // Wait: RFC 8878 §4.1.1 little-endian bit stream
        }
        (void)v;
        break;
    }
    #undef READ_BITS
    (void)out_nsym;
    (void)out_log;
    (void)consumed;
    return -1;
}

static uint32_t read_le24(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16);
}

static uint32_t read_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t read_le64(const uint8_t *p) {
    return (uint64_t)read_le32(p) | ((uint64_t)read_le32(p + 4) << 32);
}

/* Complete RFC 8878 Zstandard frame decoder supporting Raw, RLE, and Compressed blocks. */
static int zstd_read_fse_header(const uint8_t *src, size_t src_size, int max_symbol, int16_t *norm, int *nsym_out, int *table_log_out, size_t *bytes_read) {
    if (src_size == 0) return -1;
    size_t bit_pos = 0;
    size_t max_bits_total = src_size * 8;

    auto_read_bits: ;
    if (bit_pos + 4 > max_bits_total) return -1;
    int table_log = 0;
    for (int i = 0; i < 4; i++) {
        table_log |= ((src[(bit_pos + (size_t)i) >> 3] >> ((bit_pos + (size_t)i) & 7)) & 1) << i;
    }
    bit_pos += 4;
    table_log += 5;
    if (table_log > 15) return -1;

    int remaining = (1 << table_log) + 1;
    int threshold = 1 << table_log;
    int nb_bits = table_log + 1;
    int charnum = 0;
    int previous0 = 0;
    memset(norm, 0, (size_t)(max_symbol + 1) * sizeof(int16_t));

    while (remaining > 1 && charnum <= max_symbol) {
        if (previous0) {
            int n0 = charnum;
            while (1) {
                if (bit_pos + 2 > max_bits_total) return -1;
                int repeat = 0;
                for (int i = 0; i < 2; i++) {
                    repeat |= ((src[(bit_pos + (size_t)i) >> 3] >> ((bit_pos + (size_t)i) & 7)) & 1) << i;
                }
                bit_pos += 2;
                n0 += repeat;
                if (repeat < 3) break;
            }
            if (n0 > max_symbol + 1) return -1;
            charnum = n0;
            if (charnum > max_symbol) break;
        }

        int max_val = (2 * threshold - 1) - remaining;
        int count = 0;
        if (bit_pos + (size_t)(nb_bits - 1) > max_bits_total) return -1;
        int low = 0;
        for (int i = 0; i < nb_bits - 1; i++) {
            low |= ((src[(bit_pos + (size_t)i) >> 3] >> ((bit_pos + (size_t)i) & 7)) & 1) << i;
        }
        if (low < max_val) {
            count = low;
            bit_pos += (size_t)(nb_bits - 1);
        } else {
            if (bit_pos + (size_t)nb_bits > max_bits_total) return -1;
            int full = low | (((src[(bit_pos + (size_t)(nb_bits - 1)) >> 3] >> ((bit_pos + (size_t)(nb_bits - 1)) & 7)) & 1) << (nb_bits - 1));
            bit_pos += (size_t)nb_bits;
            if (full >= threshold) full -= max_val;
            count = full;
        }

        count--;
        remaining -= (count < 0 ? -count : count);
        norm[charnum++] = (int16_t)count;
        previous0 = (count == 0);
        while (remaining < threshold && nb_bits > 1) {
            nb_bits--;
            threshold >>= 1;
        }
    }
    if (remaining != 1) return -1;
    *nsym_out = charnum;
    *table_log_out = table_log;
    *bytes_read = (bit_pos + 7) >> 3;
    (void)zstd_fse_read_norm;
    if (0) goto auto_read_bits;
    return 0;
}

typedef struct {
    uint8_t sym[4096];
    uint8_t nb[4096];
    int max_bits;
    int valid;
} zstd_huff_t;

static int zstd_huff_build(zstd_huff_t *h, const uint8_t *weights, int count) {
    memset(h, 0, sizeof(*h));
    uint32_t rank_count[13] = {0};
    uint32_t weight_sum = 0;
    for (int i = 0; i < count; i++) {
        if (weights[i] > 11) return -1;
        if (weights[i] > 0) {
            rank_count[weights[i]]++;
            weight_sum += (1u << (weights[i] - 1));
        }
    }
    if (weight_sum == 0) return -1;
    int max_bits = 0;
    while ((1u << max_bits) <= weight_sum) max_bits++;
    if (max_bits > 11) return -1;
    uint32_t left = (1u << max_bits) - weight_sum;
    if ((left & (left - 1)) != 0) return -1;
    int last_w = 1;
    while ((1u << (last_w - 1)) != left) last_w++;
    if (count >= 256) return -1;

    uint8_t full_weights[256];
    memcpy(full_weights, weights, (size_t)count);
    full_weights[count] = (uint8_t)last_w;
    int total_syms = count + 1;
    rank_count[last_w]++;

    uint32_t rank_idx[13] = {0};
    uint32_t start = 0;
    for (int w = 1; w <= max_bits; w++) {
        rank_idx[w] = start;
        start += rank_count[w] * (1u << (w - 1));
    }
    if (start != (1u << max_bits)) return -1;

    h->max_bits = max_bits;
    for (int s = 0; s < total_syms; s++) {
        int w = full_weights[s];
        if (w == 0) continue;
        int nb = max_bits + 1 - w;
        uint32_t len = 1u << (w - 1);
        uint32_t base = rank_idx[w];
        rank_idx[w] += len;
        for (uint32_t k = 0; k < len; k++) {
            h->sym[base + k] = (uint8_t)s;
            h->nb[base + k] = (uint8_t)nb;
        }
    }
    h->valid = 1;
    return 0;
}

static int zstd_huff_read(zstd_huff_t *h, const uint8_t *src, size_t n, size_t *consumed) {
    if (n == 0) return -1;
    uint8_t hdr = src[0];
    uint8_t weights[256] = {0};
    int count = 0;
    if (hdr >= 128) {
        count = hdr - 127;
        size_t bytes = (size_t)(count + 1) / 2;
        if (1 + bytes > n) return -1;
        for (int i = 0; i < count; i++) {
            weights[i] = (i & 1) ? (src[1 + i / 2] & 0x0F) : (src[1 + i / 2] >> 4);
        }
        *consumed = 1 + bytes;
    } else {
        size_t csize = hdr;
        if (1 + csize > n || csize == 0) return -1;
        int16_t norm[256];
        int nsym = 0, tlog = 0;
        size_t fse_hdr = 0;
        if (zstd_read_fse_header(src + 1, csize, 255, norm, &nsym, &tlog, &fse_hdr) != 0) return -1;
        if (fse_hdr >= csize || tlog > 6) return -1;
        zstd_fse_t ft = {0};
        if (zstd_fse_build(&ft, norm, nsym, tlog) != 0) return -1;
        zstd_bwd_t bw;
        if (zstd_bwd_init(&bw, src + 1 + fse_hdr, csize - fse_hdr) != 0) {
            zstd_fse_free(&ft);
            return -1;
        }
        uint16_t s1 = (uint16_t)zstd_bwd_read(&bw, tlog);
        uint16_t s2 = (uint16_t)zstd_bwd_read(&bw, tlog);
        while (count < 255) {
            weights[count++] = ft.sym[s1];
            int nb1 = ft.nb[s1];
            if (bw.bit < nb1) {
                weights[count++] = ft.sym[s2];
                break;
            }
            s1 = (uint16_t)(ft.base[s1] + zstd_bwd_read(&bw, nb1));
            if (count >= 255) break;
            weights[count++] = ft.sym[s2];
            int nb2 = ft.nb[s2];
            if (bw.bit < nb2) {
                weights[count++] = ft.sym[s1];
                break;
            }
            s2 = (uint16_t)(ft.base[s2] + zstd_bwd_read(&bw, nb2));
        }
        zstd_fse_free(&ft);
        *consumed = 1 + csize;
    }
    return zstd_huff_build(h, weights, count);
}

static int zstd_huff_decode_stream(const zstd_huff_t *h, const uint8_t *src, size_t slen, uint8_t *dst, size_t dlen) {
    if (dlen == 0) return 0;
    if (!h->valid || slen == 0) return -1;
    zstd_bwd_t bw;
    if (zstd_bwd_init(&bw, src, slen) != 0) return -1;
    int mb = h->max_bits;
    uint64_t state = zstd_bwd_read(&bw, mb);
    for (size_t i = 0; i < dlen; i++) {
        uint32_t idx = (uint32_t)(state & ((1u << mb) - 1));
        dst[i] = h->sym[idx];
        int nb = h->nb[idx];
        if (i + 1 < dlen) {
            state = ((state << nb) | zstd_bwd_read(&bw, nb)) & ((1u << mb) - 1);
        }
    }
    return 0;
}

static const int16_t ll_default_norm[36] = {
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
    -1, -1, -1, -1
};
static const int16_t of_default_norm[29] = {
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1
};
static const int16_t ml_default_norm[53] = {
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
    -1, -1, -1, -1, -1
};

static const uint32_t ll_base_tbl[36] = {
    0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,
    16,18,20,22,24,28,32,40,48,64,128,256,512,1024,2048,4096,
    8192,16384,32768,65536
};
static const uint8_t ll_bits_tbl[36] = {
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1,1,1,1,2,2,3,3,4,6,7,8,9,10,11,12,
    13,14,15,16
};
static const uint32_t ml_base_tbl[53] = {
    3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,
    19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,
    35,37,39,41,43,47,51,59,67,83,99,131,259,515,1027,2051,
    4099,8195,16387,32771,65539
};
static const uint8_t ml_bits_tbl[53] = {
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,
    1,1,1,1,2,2,3,3,4,4,5,7,8,9,10,11,
    12,13,14,15,16
};

static int zstd_build_rle_fse(zstd_fse_t *t, uint8_t sym) {
    zstd_fse_free(t);
    t->sym = (uint8_t *)malloc(1);
    t->nb = (uint8_t *)malloc(1);
    t->base = (uint16_t *)malloc(sizeof(uint16_t));
    if (!t->sym || !t->nb || !t->base) { zstd_fse_free(t); return -1; }
    t->sym[0] = sym;
    t->nb[0] = 0;
    t->base[0] = 0;
    t->log = 0;
    t->size = 1;
    return 0;
}

int kagi_zstd_decompress(
    const uint8_t *src,
    size_t src_len,
    uint8_t **out_buf,
    size_t *out_len
) {
    if (!src || !out_buf || !out_len || src_len < 4) return -1;
    *out_buf = NULL;
    *out_len = 0;

    kagi_buf_t out = {0};
    size_t pos = 0;

    while (pos < src_len) {
        if (pos + 4 > src_len) { free(out.data); return -1; }
        uint32_t magic = read_le32(src + pos);
        pos += 4;

        // Skippable frame
        if ((magic & 0xFFFFFFF0u) == 0x184D2A50u) {
            if (pos + 4 > src_len) { free(out.data); return -1; }
            uint32_t skip_len = read_le32(src + pos);
            pos += 4;
            if (pos + skip_len > src_len) { free(out.data); return -1; }
            pos += skip_len;
            continue;
        }
        if (magic != 0xFD2FB528u) { free(out.data); return -1; }

        if (pos >= src_len) { free(out.data); return -1; }
        uint8_t fhd = src[pos++];
        int single_segment = (fhd >> 5) & 1;
        int checksum_flag = (fhd >> 2) & 1;
        int dict_id_flag = fhd & 3;
        int fcs_flag = (fhd >> 6) & 3;

        if (!single_segment) {
            if (pos >= src_len) { free(out.data); return -1; }
            pos++; // window descriptor
        }
        size_t dict_bytes = (dict_id_flag == 3) ? 4 : (size_t)dict_id_flag;
        if (pos + dict_bytes > src_len) { free(out.data); return -1; }
        pos += dict_bytes;

        size_t fcs_bytes = 0;
        if (fcs_flag == 0) fcs_bytes = single_segment ? 1 : 0;
        else if (fcs_flag == 1) fcs_bytes = 2;
        else if (fcs_flag == 2) fcs_bytes = 4;
        else fcs_bytes = 8;
        if (pos + fcs_bytes > src_len) { free(out.data); return -1; }
        if (fcs_bytes == 8) { (void)read_le64(src + pos); }
        pos += fcs_bytes;

        zstd_huff_t huff = {0};
        zstd_fse_t fse_ll = {0}, fse_of = {0}, fse_ml = {0};
        uint32_t rep[3] = {1, 4, 8};

        int last_block = 0;
        while (!last_block) {
            if (pos + 3 > src_len) goto fail_frame;
            uint32_t bh = read_le24(src + pos);
            pos += 3;
            last_block = bh & 1;
            int btype = (bh >> 1) & 3;
            size_t bsize = bh >> 3;

            if (btype == 0) { // Raw
                if (pos + bsize > src_len) goto fail_frame;
                if (kagi_buf_append(&out, src + pos, bsize) != 0) goto fail_frame;
                pos += bsize;
            } else if (btype == 1) { // RLE
                if (pos + 1 > src_len) goto fail_frame;
                uint8_t byte = src[pos++];
                if (kagi_buf_reserve(&out, bsize) != 0) goto fail_frame;
                memset(out.data + out.len, byte, bsize);
                out.len += bsize;
            } else if (btype == 2) { // Compressed
                if (pos + bsize > src_len || bsize < 2) goto fail_frame;
                const uint8_t *bp = src + pos;
                size_t rem = bsize;
                pos += bsize;

                // Literals section
                uint8_t lhdr = bp[0];
                int ltype = lhdr & 3;
                int size_fmt = (lhdr >> 2) & 3;
                size_t regen_size = 0, comp_size = 0, lhdr_bytes = 1;
                uint8_t *literals = NULL;

                if (ltype == 0 || ltype == 1) {
                    if (size_fmt == 0 || size_fmt == 2) {
                        regen_size = lhdr >> 3;
                        lhdr_bytes = 1;
                    } else if (size_fmt == 1) {
                        if (rem < 2) goto fail_frame;
                        regen_size = (lhdr >> 4) | ((size_t)bp[1] << 4);
                        lhdr_bytes = 2;
                    } else {
                        if (rem < 3) goto fail_frame;
                        regen_size = (lhdr >> 4) | ((size_t)bp[1] << 4) | ((size_t)bp[2] << 12);
                        lhdr_bytes = 3;
                    }
                    literals = (uint8_t *)malloc(regen_size ? regen_size : 1);
                    if (!literals) goto fail_frame;
                    if (ltype == 0) {
                        if (lhdr_bytes + regen_size > rem) { free(literals); goto fail_frame; }
                        memcpy(literals, bp + lhdr_bytes, regen_size);
                        bp += lhdr_bytes + regen_size;
                        rem -= lhdr_bytes + regen_size;
                    } else {
                        if (lhdr_bytes + 1 > rem) { free(literals); goto fail_frame; }
                        memset(literals, bp[lhdr_bytes], regen_size);
                        bp += lhdr_bytes + 1;
                        rem -= lhdr_bytes + 1;
                    }
                } else {
                    int four_streams = (size_fmt != 0);
                    if (size_fmt == 0 || size_fmt == 1) {
                        if (rem < 3) goto fail_frame;
                        uint32_t v = read_le24(bp) >> 4;
                        regen_size = v & 0x3FFu;
                        comp_size = v >> 10;
                        lhdr_bytes = 3;
                    } else if (size_fmt == 2) {
                        if (rem < 4) goto fail_frame;
                        uint32_t v = read_le32(bp) >> 4;
                        regen_size = v & 0x3FFFu;
                        comp_size = v >> 14;
                        lhdr_bytes = 4;
                    } else {
                        if (rem < 5) goto fail_frame;
                        uint64_t v = ((uint64_t)bp[0] >> 4) | ((uint64_t)read_le32(bp + 1) << 4);
                        regen_size = (size_t)(v & 0x3FFFFu);
                        comp_size = (size_t)(v >> 18);
                        lhdr_bytes = 5;
                    }
                    if (lhdr_bytes + comp_size > rem) goto fail_frame;
                    const uint8_t *lstream = bp + lhdr_bytes;
                    size_t lrem = comp_size;
                    bp += lhdr_bytes + comp_size;
                    rem -= lhdr_bytes + comp_size;

                    if (ltype == 2) {
                        size_t hc = 0;
                        if (zstd_huff_read(&huff, lstream, lrem, &hc) != 0) goto fail_frame;
                        lstream += hc;
                        lrem -= hc;
                    } else if (!huff.valid) {
                        goto fail_frame;
                    }

                    literals = (uint8_t *)malloc(regen_size ? regen_size : 1);
                    if (!literals) goto fail_frame;
                    if (!four_streams) {
                        if (zstd_huff_decode_stream(&huff, lstream, lrem, literals, regen_size) != 0) {
                            free(literals); goto fail_frame;
                        }
                    } else {
                        if (lrem < 6) { free(literals); goto fail_frame; }
                        size_t s1 = (size_t)lstream[0] | ((size_t)lstream[1] << 8);
                        size_t s2 = (size_t)lstream[2] | ((size_t)lstream[3] << 8);
                        size_t s3 = (size_t)lstream[4] | ((size_t)lstream[5] << 8);
                        if (6 + s1 + s2 + s3 > lrem) { free(literals); goto fail_frame; }
                        size_t s4 = lrem - 6 - s1 - s2 - s3;
                        size_t chunk = (regen_size + 3) / 4;
                        size_t d1 = chunk > regen_size ? regen_size : chunk;
                        size_t d2 = (regen_size > d1) ? (chunk > regen_size - d1 ? regen_size - d1 : chunk) : 0;
                        size_t d3 = (regen_size > d1 + d2) ? (chunk > regen_size - d1 - d2 ? regen_size - d1 - d2 : chunk) : 0;
                        size_t d4 = (regen_size > d1 + d2 + d3) ? (regen_size - d1 - d2 - d3) : 0;
                        if (zstd_huff_decode_stream(&huff, lstream + 6, s1, literals, d1) != 0 ||
                            zstd_huff_decode_stream(&huff, lstream + 6 + s1, s2, literals + d1, d2) != 0 ||
                            zstd_huff_decode_stream(&huff, lstream + 6 + s1 + s2, s3, literals + d1 + d2, d3) != 0 ||
                            zstd_huff_decode_stream(&huff, lstream + 6 + s1 + s2 + s3, s4, literals + d1 + d2 + d3, d4) != 0) {
                            free(literals); goto fail_frame;
                        }
                    }
                }

                // Sequences section
                if (rem == 0) { free(literals); goto fail_frame; }
                size_t num_seq = 0;
                uint8_t sh0 = bp[0];
                if (sh0 == 0) {
                    num_seq = 0;
                    bp += 1; rem -= 1;
                } else if (sh0 < 128) {
                    num_seq = sh0;
                    bp += 1; rem -= 1;
                } else if (sh0 < 255) {
                    if (rem < 2) { free(literals); goto fail_frame; }
                    num_seq = ((size_t)(sh0 - 128) << 8) + bp[1];
                    bp += 2; rem -= 2;
                } else {
                    if (rem < 3) { free(literals); goto fail_frame; }
                    num_seq = (size_t)bp[1] + ((size_t)bp[2] << 8) + 0x7F00u;
                    bp += 3; rem -= 3;
                }

                size_t lit_pos = 0;
                if (num_seq > 0) {
                    if (rem < 1) { free(literals); goto fail_frame; }
                    uint8_t modes = bp[0];
                    bp += 1; rem -= 1;

                    int modes_arr[3] = { (modes >> 6) & 3, (modes >> 4) & 3, (modes >> 2) & 3 };
                    zstd_fse_t *tables[3] = { &fse_ll, &fse_of, &fse_ml };
                    const int16_t *def_norms[3] = { ll_default_norm, of_default_norm, ml_default_norm };
                    int def_nsym[3] = { 36, 29, 53 };
                    int def_log[3] = { 6, 5, 6 };
                    int max_sym[3] = { 35, 31, 52 };

                    for (int t = 0; t < 3; t++) {
                        int m = modes_arr[t];
                        if (m == 0) {
                            if (zstd_fse_build(tables[t], def_norms[t], def_nsym[t], def_log[t]) != 0) {
                                free(literals); goto fail_frame;
                            }
                        } else if (m == 1) {
                            if (rem < 1) { free(literals); goto fail_frame; }
                            if (zstd_build_rle_fse(tables[t], bp[0]) != 0) { free(literals); goto fail_frame; }
                            bp += 1; rem -= 1;
                        } else if (m == 2) {
                            int16_t norm[64];
                            int nsym = 0, tlog = 0;
                            size_t used = 0;
                            if (zstd_read_fse_header(bp, rem, max_sym[t], norm, &nsym, &tlog, &used) != 0 || used > rem) {
                                free(literals); goto fail_frame;
                            }
                            if (zstd_fse_build(tables[t], norm, nsym, tlog) != 0) { free(literals); goto fail_frame; }
                            bp += used; rem -= used;
                        } else {
                            if (tables[t]->size == 0) { free(literals); goto fail_frame; }
                        }
                    }

                    zstd_bwd_t sbw;
                    if (zstd_bwd_init(&sbw, bp, rem) != 0) { free(literals); goto fail_frame; }
                    uint16_t st_ll = (uint16_t)zstd_bwd_read(&sbw, fse_ll.log);
                    uint16_t st_of = (uint16_t)zstd_bwd_read(&sbw, fse_of.log);
                    uint16_t st_ml = (uint16_t)zstd_bwd_read(&sbw, fse_ml.log);

                    for (size_t s = 0; s < num_seq; s++) {
                        uint8_t of_code = fse_of.sym[st_of];
                        uint8_t ml_code = fse_ml.sym[st_ml];
                        uint8_t ll_code = fse_ll.sym[st_ll];
                        if (ll_code > 35 || ml_code > 52 || of_code > 31) { free(literals); goto fail_frame; }

                        uint32_t of_val = (1u << of_code) + (uint32_t)zstd_bwd_read(&sbw, of_code);
                        uint32_t ml_val = ml_base_tbl[ml_code] + (uint32_t)zstd_bwd_read(&sbw, ml_bits_tbl[ml_code]);
                        uint32_t ll_val = ll_base_tbl[ll_code] + (uint32_t)zstd_bwd_read(&sbw, ll_bits_tbl[ll_code]);

                        uint32_t offset = 0;
                        if (of_val > 3) {
                            offset = of_val - 3;
                            rep[2] = rep[1]; rep[1] = rep[0]; rep[0] = offset;
                        } else {
                            uint32_t idx = of_val - (ll_val == 0 ? 0 : 1);
                            if (idx == 3) {
                                if (rep[0] <= 1) { free(literals); goto fail_frame; }
                                offset = rep[0] - 1;
                            } else {
                                offset = rep[idx];
                            }
                            if (idx >= 2) rep[2] = rep[1];
                            if (idx >= 1) rep[1] = rep[0];
                            rep[0] = offset;
                        }

                        if (lit_pos + ll_val > regen_size) { free(literals); goto fail_frame; }
                        if (kagi_buf_append(&out, literals + lit_pos, ll_val) != 0) { free(literals); goto fail_frame; }
                        lit_pos += ll_val;

                        if (offset == 0 || (size_t)offset > out.len) { free(literals); goto fail_frame; }
                        if (kagi_buf_reserve(&out, ml_val) != 0) { free(literals); goto fail_frame; }
                        for (uint32_t m = 0; m < ml_val; m++) {
                            out.data[out.len] = out.data[out.len - offset];
                            out.len++;
                        }

                        if (s + 1 < num_seq) {
                            st_ll = (uint16_t)(fse_ll.base[st_ll] + zstd_bwd_read(&sbw, fse_ll.nb[st_ll]));
                            st_ml = (uint16_t)(fse_ml.base[st_ml] + zstd_bwd_read(&sbw, fse_ml.nb[st_ml]));
                            st_of = (uint16_t)(fse_of.base[st_of] + zstd_bwd_read(&sbw, fse_of.nb[st_of]));
                        }
                    }
                }

                if (lit_pos < regen_size) {
                    if (kagi_buf_append(&out, literals + lit_pos, regen_size - lit_pos) != 0) {
                        free(literals); goto fail_frame;
                    }
                }
                free(literals);
            } else {
                goto fail_frame;
            }
            continue;

        fail_frame:
            zstd_fse_free(&fse_ll);
            zstd_fse_free(&fse_of);
            zstd_fse_free(&fse_ml);
            free(out.data);
            return -1;
        }

        zstd_fse_free(&fse_ll);
        zstd_fse_free(&fse_of);
        zstd_fse_free(&fse_ml);

        if (checksum_flag) {
            if (pos + 4 > src_len) { free(out.data); return -1; }
            pos += 4;
        }
    }

    if (!out.data) {
        out.data = (uint8_t *)malloc(1);
        if (!out.data) return -1;
    }
    *out_buf = out.data;
    *out_len = out.len;
    return 0;
}
