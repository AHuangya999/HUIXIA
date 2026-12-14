#ifndef EKI_7Z_H
#define EKI_7Z_H

#include <stddef.h>
#include <stdint.h>

// 流式解 7z 里的 LZMA / LZMA2。调用方按文件大小分段读取，避免把整个固实包读进内存。
typedef struct EkiLzmaReader EkiLzmaReader;

// is_lzma2 为 0 时 props 是 5 字节 LZMA 属性；为 1 时 props 是 1 字节 LZMA2 字典属性。
// unpack 是这一段压缩流解开后的总字节数，用来在没有结束标记时停住。
int eki_lzma_reader_open(EkiLzmaReader **out, const char *path, uint64_t offset, uint64_t packed, uint64_t unpack, const uint8_t *props, int props_len, int is_lzma2);
int eki_lzma_reader_read(EkiLzmaReader *reader, uint8_t *dst, size_t dst_len, size_t *got);
int eki_lzma_reader_write_file(EkiLzmaReader *reader, const char *dst, uint64_t count);
void eki_lzma_reader_close(EkiLzmaReader *reader);

// 把整段 LZMA/LZMA2 解进调用方提供的缓冲区。7z 的压缩头很小，用这个就够。
int eki_lzma_decode_buf(const char *path, uint64_t offset, uint64_t packed, uint64_t unpack, const uint8_t *props, int props_len, int is_lzma2, uint8_t *dst, size_t dst_cap, size_t *written);

uint32_t eki_crc32(uint32_t crc, const uint8_t *data, size_t len);

#endif
