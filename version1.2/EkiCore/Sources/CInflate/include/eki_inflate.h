// 绘匣封包解压的 C 接口：按文件偏移调用 zlib / bzip2，不把整个封包读进内存。
// 正 windowBits（+15）要 zlib 头，负的（-15）是 zip 用的裸 deflate；由具体函数选好，调用方不用传。
// 返回 0 表示解到了流结束；非 0 是错误码，Swift 侧据此抛 EkiError。
#ifndef EKI_INFLATE_H
#define EKI_INFLATE_H

#include <stddef.h>
#include <stdint.h>

// 把 src 文件 [offset, offset+length) 解成新文件 dst。
// 成功返回 0，out_len 写出解压后的字节数。
int eki_inflate_raw_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len); /* raw deflate：windowBits=-15，给 zip 方法 8，不读 zlib 头 */
int eki_inflate_zlib_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len); /* 带 zlib 头：windowBits=+15，给 XP3 分段 */
int eki_bz2_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len); /* bzip2，给 NSA 压缩方式 2；length 限制输入，避免吃进下一个成员 */

// 小块内存解压，给必须先解开才能解析的 XP3 索引。成功返回 0。
int eki_inflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len); /* 内存 zlib 解压，输出不得超过 dst_cap */
int eki_inflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len); /* 内存 raw deflate，无 zlib 头 */
int eki_deflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len); /* 压成带 zlib 头的缓冲 */
int eki_deflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len); /* 压成无头 raw deflate，对应 zip 方法 8 */

#endif
