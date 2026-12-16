#include "eki_inflate.h"

#include <bzlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define EKI_CHUNK (1 << 15)

static int inflate_range(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len, int window_bits) {
    FILE *in = fopen(src, "rb");
    if (!in) return -1;
    if (fseeko(in, (off_t)offset, SEEK_SET) != 0) {
        fclose(in);
        return -2;
    }
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -3;
    }

    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (inflateInit2(&strm, window_bits) != Z_OK) {
        fclose(in);
        fclose(out);
        return -4;
    }

    unsigned char inbuf[EKI_CHUNK];
    unsigned char outbuf[EKI_CHUNK];
    uint64_t remaining = length;
    uint64_t produced = 0;
    int ret = Z_OK;

    while (ret != Z_STREAM_END) {
        if (strm.avail_in == 0) {
            if (remaining == 0) {
                ret = Z_DATA_ERROR;
                break;
            }
            size_t want = remaining > sizeof(inbuf) ? sizeof(inbuf) : (size_t)remaining;
            size_t got = fread(inbuf, 1, want, in);
            if (got == 0) {
                ret = Z_DATA_ERROR;
                break;
            }
            remaining -= got;
            strm.next_in = inbuf;
            strm.avail_in = (uInt)got;
        }
        strm.next_out = outbuf;
        strm.avail_out = (uInt)sizeof(outbuf);
        ret = inflate(&strm, Z_NO_FLUSH);
        size_t have = sizeof(outbuf) - strm.avail_out;
        if (have > 0) {
            if (fwrite(outbuf, 1, have, out) != have) {
                ret = Z_ERRNO;
                break;
            }
            produced += have;
        }
        if (ret == Z_STREAM_END) break;
        if (ret != Z_OK) break;
    }

    inflateEnd(&strm);
    fclose(in);
    if (fclose(out) != 0) return -5;
    if (out_len) *out_len = produced;
    return ret == Z_STREAM_END ? 0 : -6;
}

static int inflate_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len, int window_bits) {
    if (!src || !dst) return -1;
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (inflateInit2(&strm, window_bits) != Z_OK) return -2;
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)src_len;
    strm.next_out = dst;
    strm.avail_out = (uInt)dst_cap;
    int ret = inflate(&strm, Z_FINISH);
    size_t produced = dst_cap - strm.avail_out;
    inflateEnd(&strm);
    if (out_len) *out_len = produced;
    return ret == Z_STREAM_END ? 0 : -3;
}

int eki_inflate_raw_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) {
    return inflate_range(src, offset, length, dst, out_len, -15);
}

int eki_inflate_zlib_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) {
    return inflate_range(src, offset, length, dst, out_len, 15);
}

int eki_inflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) {
    return inflate_buf(src, src_len, dst, dst_cap, out_len, 15);
}

int eki_inflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) {
    return inflate_buf(src, src_len, dst, dst_cap, out_len, -15);
}

static int deflate_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len, int window_bits) {
    if (!src || !dst) return -1;
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    int init = deflateInit2(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, window_bits, 8, Z_DEFAULT_STRATEGY);
    if (init != Z_OK) return -2;
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)src_len;
    strm.next_out = dst;
    strm.avail_out = (uInt)dst_cap;
    int ret = deflate(&strm, Z_FINISH);
    if (out_len) *out_len = dst_cap - strm.avail_out;
    deflateEnd(&strm);
    return ret == Z_STREAM_END ? 0 : -3;
}

int eki_deflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) {
    return deflate_buf(src, src_len, dst, dst_cap, out_len, 15);
}

int eki_deflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) {
    return deflate_buf(src, src_len, dst, dst_cap, out_len, -15);
}

int eki_bz2_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) {
    FILE *in = fopen(src, "rb");
    if (!in) return -1;
    if (fseeko(in, (off_t)offset, SEEK_SET) != 0) {
        fclose(in);
        return -2;
    }
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -3;
    }

    bz_stream strm;
    memset(&strm, 0, sizeof(strm));
    if (BZ2_bzDecompressInit(&strm, 0, 0) != BZ_OK) {
        fclose(in);
        fclose(out);
        return -4;
    }

    char inbuf[EKI_CHUNK];
    char outbuf[EKI_CHUNK];
    uint64_t remaining = length;
    uint64_t produced = 0;
    int ret = BZ_OK;

    while (ret != BZ_STREAM_END) {
        if (strm.avail_in == 0) {
            if (remaining == 0) {
                ret = BZ_DATA_ERROR;
                break;
            }
            size_t want = remaining > sizeof(inbuf) ? sizeof(inbuf) : (size_t)remaining;
            size_t got = fread(inbuf, 1, want, in);
            if (got == 0) {
                ret = BZ_DATA_ERROR;
                break;
            }
            remaining -= got;
            strm.next_in = inbuf;
            strm.avail_in = (unsigned int)got;
        }
        strm.next_out = outbuf;
        strm.avail_out = (unsigned int)sizeof(outbuf);
        ret = BZ2_bzDecompress(&strm);
        size_t have = sizeof(outbuf) - strm.avail_out;
        if (have > 0) {
            if (fwrite(outbuf, 1, have, out) != have) {
                ret = BZ_DATA_ERROR;
                break;
            }
            produced += have;
        }
        if (ret == BZ_STREAM_END) break;
        if (ret != BZ_OK) break;
    }

    BZ2_bzDecompressEnd(&strm);
    fclose(in);
    if (fclose(out) != 0) return -5;
    if (out_len) *out_len = produced;
    return ret == BZ_STREAM_END ? 0 : -6;
}
