// 绘匣 7z 解压的补充 C 接口：PPMd 解码，以及 x86(BCJ) / Delta 过滤器。
// LZMA / LZMA2 仍在 eki_7z.h 里；这里只放原来缺的三种编码器，供 SevenZip.swift 的通用解码链调用。
// 7-Zip 的 Ppmd7 / Bra86 / Delta 源码是公有领域代码，取自 7-Zip 官方 SDK（C/ 目录），只额外包了文件读写。
#ifndef EKI_7Z_EXTRA_H
#define EKI_7Z_EXTRA_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// PPMd（7z 编码器 ID 0x03 0x04 0x01）解码：从 src 文件的 offset 开始读 packed 字节的 Ppmd7z 范围编码流，
// 解出 unpack 字节写到新建的 dst 文件。
// props 是 7z 目录里的 PPMd 属性：前 5 字节有效——props[0] 是 order，props[1..4] 是小端 memSize
// （7-Zip 的 7zDec.c 里就是 order = props[0]; memSize = GetUi32(props + 1)，额外 2 字节由某些写入器补齐，忽略）。
// 返回：0 成功；-1 参数无效；-2 属性/尺寸不受支持；-3 内存不足；-4 压缩数据损坏；-5 文件读写失败。
int eki_7z_ppmd_decode_file(const char *src, uint64_t offset, uint64_t packed,
                            const uint8_t *props, int props_len,
                            uint64_t unpack, const char *dst);

// 同上的内存版：给 7z 的（可能加密的）目录头用。dst_cap 必须 >= unpack；written 返回实际解出的字节数。
int eki_7z_ppmd_decode_buf(const uint8_t *src, size_t packed,
                           const uint8_t *props, int props_len, uint64_t unpack,
                           uint8_t *dst, size_t dst_cap, size_t *written);

// x86 BCJ 过滤器解码（7z 编码器 ID 0x03 0x03 0x01 0x03）：读 src 全部字节，转换后写 dst。
// 语义与 7-Zip 的 SzFolder_Decode 一致：整块转换，最后转换器没有消费的尾部字节原样输出。
// 内部按 1 MiB 分块并用 x86 的状态/PC 续接，内存占用与文件大小无关。
// 返回：0 成功；-1 参数无效；-5 文件读写失败。
int eki_7z_bcj_x86_file(const char *src, const char *dst);

// Delta 过滤器解码（7z 编码器 ID 0x03）：距离 = props[0] + 1（1..256），读 src 写 dst。
// 返回：0 成功；-1 参数无效；-5 文件读写失败。
int eki_7z_delta_file(const char *src, const char *dst, unsigned distance);

// 内存版过滤器，给目录头用；原地转换 data[0..size)。
// 返回：0 成功；-1 参数无效。
int eki_7z_bcj_x86_buf(uint8_t *data, size_t size);
int eki_7z_delta_buf(uint8_t *data, size_t size, unsigned distance);

#ifdef __cplusplus
}
#endif

#endif
