// 调用 zlib/bzip2 解封包里的一段字节。路径版按 offset/length 读文件，缓冲版给小索引。
// windowBits=+15 要求 zlib 头（XP3）；-15 是裸 deflate（zip 方法 8）。输入长度用完仍未结束则当数据损坏。
// 出错返回负值，并尽量关掉已打开的文件，避免把半截输出当成成功。
#include "eki_inflate.h"

#include <bzlib.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

#define EKI_CHUNK (1 << 15) // 32 KiB：流式解压的读写块，兼顾系统调用次数和栈上缓冲大小

static int inflate_range(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len, int window_bits) { // 从 src 的 offset 起只读 length 字节，解压写入 dst
    FILE *in = fopen(src, "rb");
    if (!in) return -1; // 封包打不开
    if (fseeko(in, (off_t)offset, SEEK_SET) != 0) { // 定位失败说明偏移超出文件，不能从 0 开始误读别的成员
        fclose(in);
        return -2;
    }
    FILE *out = fopen(dst, "wb"); // 截断创建输出；失败要先关掉输入，避免泄漏句柄
    if (!out) {
        fclose(in);
        return -3;
    }

    z_stream strm;
    memset(&strm, 0, sizeof(strm)); // z_stream 含函数指针，不清零会让 inflateInit2 读到垃圾
    if (inflateInit2(&strm, window_bits) != Z_OK) { // +15 要 zlib 头，-15 是裸 deflate；头类型不对会在 inflate 时失败
        fclose(in);
        fclose(out);
        return -4;
    }

    unsigned char inbuf[EKI_CHUNK]; // 32 KiB 输入块，避免一次读完整段压缩数据
    unsigned char outbuf[EKI_CHUNK];
    uint64_t remaining = length; // 还允许从封包读取的压缩字节；用完就不能再读，否则会吃进下一个成员
    uint64_t produced = 0;
    int ret = Z_OK;

    while (ret != Z_STREAM_END) {
        if (strm.avail_in == 0) { // 上次喂进的输入已经用完
            if (remaining == 0) { // 声明的压缩长度耗尽仍未结束，数据被截断或窗口位不对
                ret = Z_DATA_ERROR;
                break;
            }
            size_t want = remaining > sizeof(inbuf) ? sizeof(inbuf) : (size_t)remaining; // 最后一块可能短于 32 KiB
            size_t got = fread(inbuf, 1, want, in);
            if (got == 0) { // 文件比 length 短
                ret = Z_DATA_ERROR;
                break;
            }
            remaining -= got;
            strm.next_in = inbuf;
            strm.avail_in = (uInt)got;
        }
        strm.next_out = outbuf; // 每轮都把输出指回 outbuf，否则 avail_out 用尽后 inflate 不再吐数据
        strm.avail_out = (uInt)sizeof(outbuf);
        ret = inflate(&strm, Z_NO_FLUSH); // 流式解压；Z_NO_FLUSH 让 zlib 自己决定何时吐出
        size_t have = sizeof(outbuf) - strm.avail_out; // 本轮实际解出的字节
        if (have > 0) {
            if (fwrite(outbuf, 1, have, out) != have) { // 磁盘写失败不能当成解压成功
                ret = Z_ERRNO;
                break;
            }
            produced += have;
        }
        if (ret == Z_STREAM_END) break; // 压缩流正常结束
        if (ret != Z_OK) break; // Z_DATA_ERROR 等不是成功，不能继续写
    }

    inflateEnd(&strm); // 释放 zlib 状态，即使前面失败也要调用
    fclose(in);
    if (fclose(out) != 0) return -5; // 关闭时刷盘失败，输出文件不完整
    if (out_len) *out_len = produced; // 允许调用方传 NULL
    return ret == Z_STREAM_END ? 0 : -6; // 只有流正常结束才算成功
}

static int inflate_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len, int window_bits) { // 把整段 src 解进 dst；给必须先解开才能解析的 XP3 索引
    if (!src || !dst) return -1; // 空指针不能交给 zlib
    z_stream strm;
    memset(&strm, 0, sizeof(strm)); // 清零后再初始化，避免未填的回调被调用
    if (inflateInit2(&strm, window_bits) != Z_OK) return -2;
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)src_len; // 输入一次性给完
    strm.next_out = dst;
    strm.avail_out = (uInt)dst_cap; // 输出上限，防止解压结果写越界
    int ret = inflate(&strm, Z_FINISH); // 要求这一轮走到流结束；缓冲不够会得到 Z_BUF_ERROR
    size_t produced = dst_cap - strm.avail_out; // 实际写入 dst 的字节
    inflateEnd(&strm);
    if (out_len) *out_len = produced;
    return ret == Z_STREAM_END ? 0 : -3; // 没到 STREAM_END 就失败，调用方不会把半截索引当目录
}

int eki_inflate_raw_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) { // 文件版裸 deflate，给 zip 方法 8
    return inflate_range(src, offset, length, dst, out_len, -15); // -15：不读 zlib/gzip 头，否则 zip 数据会被当成损坏
}

int eki_inflate_zlib_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) { // 文件版 zlib，给 XP3 分段
    return inflate_range(src, offset, length, dst, out_len, 15); // +15：要求 CMF/FLG 头；用 -15 会把头当成压缩数据
}

int eki_inflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) { // 内存版 zlib，XP3 压缩索引用这个
    return inflate_buf(src, src_len, dst, dst_cap, out_len, 15); // 同样要求 zlib 头
}

int eki_inflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) { // 内存版裸 deflate
    return inflate_buf(src, src_len, dst, dst_cap, out_len, -15); // 无 zlib 头
}

static int deflate_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len, int window_bits) { // 把内存块压进 dst；window_bits 决定写不写 zlib 头
    if (!src || !dst) return -1;
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    int init = deflateInit2(&strm, Z_DEFAULT_COMPRESSION, Z_DEFLATED, window_bits, 8, Z_DEFAULT_STRATEGY); // memLevel=8 是默认；window_bits 负值表示不写头
    if (init != Z_OK) return -2;
    strm.next_in = (Bytef *)src;
    strm.avail_in = (uInt)src_len;
    strm.next_out = dst;
    strm.avail_out = (uInt)dst_cap; // 输出上限，不够就失败而不是写越界
    int ret = deflate(&strm, Z_FINISH); // 一次压完；dst_cap 不够会得到 Z_BUF_ERROR 而不是 STREAM_END
    if (out_len) *out_len = dst_cap - strm.avail_out; // 即使失败也写出已产生的长度，调用方仍以返回码为准
    deflateEnd(&strm);
    return ret == Z_STREAM_END ? 0 : -3;
}

int eki_deflate_zlib_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) { // 压成带 zlib 头的缓冲
    return deflate_buf(src, src_len, dst, dst_cap, out_len, 15); // +15：写出 CMF/FLG
}

int eki_deflate_raw_buf(const uint8_t *src, size_t src_len, uint8_t *dst, size_t dst_cap, size_t *out_len) { // 压成无头 raw deflate，对应 zip 方法 8
    return deflate_buf(src, src_len, dst, dst_cap, out_len, -15); // -15：不写 zlib 头
}

int eki_bz2_path(const char *src, uint64_t offset, uint64_t length, const char *dst, uint64_t *out_len) { // 从封包偏移解 bzip2；length 限制输入，避免吃进下一个成员
    FILE *in = fopen(src, "rb");
    if (!in) return -1; // 封包打不开
    if (fseeko(in, (off_t)offset, SEEK_SET) != 0) { // 定位到成员数据，而不是从文件头解
        fclose(in);
        return -2;
    }
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -3; // 输出创建失败，输入句柄已关
    }

    bz_stream strm;
    memset(&strm, 0, sizeof(strm)); // bz_stream 同样要清零，未填的分配回调不能是垃圾
    if (BZ2_bzDecompressInit(&strm, 0, 0) != BZ_OK) { // verbosity=0 不打印；small=0 用正常内存，避免慢速解码
        fclose(in);
        fclose(out);
        return -4;
    }

    char inbuf[EKI_CHUNK];
    char outbuf[EKI_CHUNK];
    uint64_t remaining = length; // 只允许再读这么多压缩字节
    uint64_t produced = 0;
    int ret = BZ_OK;

    while (ret != BZ_STREAM_END) {
        if (strm.avail_in == 0) {
            if (remaining == 0) { // 声明长度用完仍未结束，当数据损坏
                ret = BZ_DATA_ERROR;
                break;
            }
            size_t want = remaining > sizeof(inbuf) ? sizeof(inbuf) : (size_t)remaining;
            size_t got = fread(inbuf, 1, want, in);
            if (got == 0) { // 文件比 length 短
                ret = BZ_DATA_ERROR;
                break;
            }
            remaining -= got;
            strm.next_in = inbuf;
            strm.avail_in = (unsigned int)got;
        }
        strm.next_out = outbuf; // 每轮重置输出缓冲，否则 avail_out 耗尽后不再写出
        strm.avail_out = (unsigned int)sizeof(outbuf);
        ret = BZ2_bzDecompress(&strm);
        size_t have = sizeof(outbuf) - strm.avail_out; // 本轮解出的字节
        if (have > 0) {
            if (fwrite(outbuf, 1, have, out) != have) { // 写盘失败不能当成解压成功
                ret = BZ_DATA_ERROR;
                break;
            }
            produced += have;
        }
        if (ret == BZ_STREAM_END) break; // bzip2 流正常结束
        if (ret != BZ_OK) break; // 魔数不对或数据损坏
    }

    BZ2_bzDecompressEnd(&strm); // 释放 bzip2 状态
    fclose(in);
    if (fclose(out) != 0) return -5; // 刷盘失败
    if (out_len) *out_len = produced;
    return ret == BZ_STREAM_END ? 0 : -6; // 只有流正常结束才返回 0
}
