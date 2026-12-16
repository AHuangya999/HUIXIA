#include "eki_7z.h"

#include "lzma/Lzma2Dec.h"
#include "lzma/LzmaDec.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

// 7-Zip 的 LZMA 解码器是公有领域代码。这里只包一层文件读取，绘匣自己解析 7z 目录。

static void *eki_lzma_alloc(ISzAllocPtr unused, size_t size) {
    (void)unused;
    return malloc(size == 0 ? 1 : size);
}

static void eki_lzma_free(ISzAllocPtr unused, void *address) {
    (void)unused;
    free(address);
}

struct EkiLzmaReader {
    FILE *file;
    uint64_t packed_left;
    uint64_t unpack_left;
    int is_lzma2;
    ISzAlloc alloc;
    CLzmaDec lzma;
    CLzma2Dec lzma2;
    unsigned char inbuf[1 << 16];
    size_t in_len;
    size_t in_pos;
    int failed;
};

static int fill_input(EkiLzmaReader *reader) {
    if (reader->in_pos < reader->in_len || reader->packed_left == 0) return 0;
    size_t want = reader->packed_left > sizeof(reader->inbuf) ? sizeof(reader->inbuf) : (size_t)reader->packed_left;
    size_t got = fread(reader->inbuf, 1, want, reader->file);
    if (got == 0) return -1;
    reader->packed_left -= got;
    reader->in_len = got;
    reader->in_pos = 0;
    return 0;
}

int eki_lzma_reader_open(EkiLzmaReader **out, const char *path, uint64_t offset, uint64_t packed, uint64_t unpack, const uint8_t *props, int props_len, int is_lzma2) {
    if (!out || !path || !props) return -1;
    EkiLzmaReader *reader = calloc(1, sizeof(*reader));
    if (!reader) return -2;
    reader->alloc.Alloc = eki_lzma_alloc;
    reader->alloc.Free = eki_lzma_free;
    reader->file = fopen(path, "rb");
    if (!reader->file) {
        free(reader);
        return -3;
    }
    if (fseeko(reader->file, (off_t)offset, SEEK_SET) != 0) {
        fclose(reader->file);
        free(reader);
        return -4;
    }
    reader->packed_left = packed;
    reader->unpack_left = unpack;
    reader->is_lzma2 = is_lzma2;
    SRes code;
    if (is_lzma2) {
        Lzma2Dec_Construct(&reader->lzma2);
        code = Lzma2Dec_Allocate(&reader->lzma2, props[0], &reader->alloc);
        if (code == SZ_OK) Lzma2Dec_Init(&reader->lzma2);
    } else {
        LzmaDec_Construct(&reader->lzma);
        code = LzmaDec_Allocate(&reader->lzma, props, (unsigned)props_len, &reader->alloc);
        if (code == SZ_OK) LzmaDec_Init(&reader->lzma);
    }
    if (code != SZ_OK) {
        fclose(reader->file);
        free(reader);
        return -5;
    }
    *out = reader;
    return 0;
}

int eki_lzma_reader_read(EkiLzmaReader *reader, uint8_t *dst, size_t dst_len, size_t *got) {
    if (got) *got = 0;
    if (!reader || reader->failed) return -1;
    size_t produced = 0;
    while (produced < dst_len && reader->unpack_left > 0) {
        if (fill_input(reader) != 0 && reader->in_pos >= reader->in_len) {
            reader->failed = 1;
            return -2;
        }
        SizeT src_len = reader->in_len - reader->in_pos;
        SizeT dest_len = dst_len - produced;
        if (dest_len > reader->unpack_left) dest_len = (SizeT)reader->unpack_left;
        int at_end = reader->unpack_left == dest_len;
        ELzmaFinishMode finish = at_end ? LZMA_FINISH_END : LZMA_FINISH_ANY;
        ELzmaStatus status = LZMA_STATUS_NOT_SPECIFIED;
        SRes code;
        if (reader->is_lzma2) {
            code = Lzma2Dec_DecodeToBuf(&reader->lzma2, dst + produced, &dest_len, reader->inbuf + reader->in_pos, &src_len, finish, &status);
        } else {
            code = LzmaDec_DecodeToBuf(&reader->lzma, dst + produced, &dest_len, reader->inbuf + reader->in_pos, &src_len, finish, &status);
        }
        reader->in_pos += src_len;
        produced += dest_len;
        reader->unpack_left -= dest_len;
        if (got) *got = produced;
        if (code != SZ_OK) {
            reader->failed = 1;
            return -3;
        }
        if (dest_len == 0 && src_len == 0) {
            if (status == LZMA_STATUS_NEEDS_MORE_INPUT && reader->packed_left > 0) continue;
            reader->failed = 1;
            return -4;
        }
    }
    if (got) *got = produced;
    return 0;
}

int eki_lzma_reader_write_file(EkiLzmaReader *reader, const char *dst, uint64_t count) {
    FILE *out = fopen(dst, "wb");
    if (!out) return -1;
    unsigned char buf[1 << 16];
    uint64_t left = count;
    while (left > 0) {
        size_t want = left > sizeof(buf) ? sizeof(buf) : (size_t)left;
        size_t got = 0;
        int code = eki_lzma_reader_read(reader, buf, want, &got);
        if (code != 0 || got == 0) {
            fclose(out);
            return -2;
        }
        if (fwrite(buf, 1, got, out) != got) {
            fclose(out);
            return -3;
        }
        left -= got;
    }
    return fclose(out) == 0 ? 0 : -4;
}

void eki_lzma_reader_close(EkiLzmaReader *reader) {
    if (!reader) return;
    if (reader->is_lzma2) Lzma2Dec_Free(&reader->lzma2, &reader->alloc);
    else LzmaDec_Free(&reader->lzma, &reader->alloc);
    if (reader->file) fclose(reader->file);
    free(reader);
}

int eki_lzma_decode_buf(const char *path, uint64_t offset, uint64_t packed, uint64_t unpack, const uint8_t *props, int props_len, int is_lzma2, uint8_t *dst, size_t dst_cap, size_t *written) {
    if (unpack > dst_cap) return -1;
    EkiLzmaReader *reader = NULL;
    int code = eki_lzma_reader_open(&reader, path, offset, packed, unpack, props, props_len, is_lzma2);
    if (code != 0) return code;
    size_t got = 0;
    code = eki_lzma_reader_read(reader, dst, (size_t)unpack, &got);
    eki_lzma_reader_close(reader);
    if (written) *written = got;
    if (code != 0) return code;
    return got == unpack ? 0 : -5;
}

uint32_t eki_crc32(uint32_t crc, const uint8_t *data, size_t len) {
    return (uint32_t)crc32(crc, data, (uInt)len);
}
