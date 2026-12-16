// 绘匣 7z 解压的补充实现：PPMd 解码 + x86(BCJ) / Delta 过滤器。
// 这里只做「一层编码器」的直接转换，编码链的组合（AES -> 解压 -> 过滤器）由 Swift 侧的
// SevenZipExtractor 按绑定对走一遍，并在中间结果之间用临时文件衔接。
// 用到的 7-Zip 源码：
//   Ppmd7.c / Ppmd7.h / Ppmd7Dec.c / Ppmd.h  —— PPMd var.H，公有领域（Dmitry Shkarin / Igor Pavlov）
//   Bra.c / Bra.h / Bra86.c / RotateDefs.h   —— 分支转换器，公有领域（Igor Pavlov）
//   Delta.c / Delta.h                         —— Delta 转换器，公有领域（Igor Pavlov）
#include "eki_7z_extra.h"

#include "lzma/Bra.h"
#include "lzma/Delta.h"
#include "lzma/Ppmd7.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// ---------- 通用小工具 ----------

static void *eki_7z_extra_alloc(ISzAllocPtr p, size_t size) {
    (void)p;
    return malloc(size == 0 ? 1 : size);
}

static void eki_7z_extra_free(ISzAllocPtr p, void *address) {
    (void)p;
    free(address);
}

// PPMd 的 7z 属性解析：前 5 字节有效。
// 7-Zip 的 7zDec.c（SzDecodePpmd）里写的是：
//   order   = props[0]
//   memSize = GetUi32(props + 1)   // 小端 4 字节
// py7zr 写 7 字节（order:u8 + memSize:u32 + 2 个保留 0），前 5 字节含义完全相同。
// 注意：7z 的 order 是原样字节（不拆高低 4 位），memSize 是原始字节数（不是 1<<n）。
static int eki_ppmd_parse_props(const uint8_t *props, int props_len, unsigned *order_out, UInt32 *mem_out) {
    if (!props || props_len < 5) return -2;
    unsigned order = props[0];
    UInt32 mem = (UInt32)props[1] | ((UInt32)props[2] << 8) | ((UInt32)props[3] << 16) | ((UInt32)props[4] << 24);
    if (order < PPMD7_MIN_ORDER || order > PPMD7_MAX_ORDER) return -2;
    if (mem < PPMD7_MIN_MEM_SIZE || mem > PPMD7_MAX_MEM_SIZE) return -2;
    *order_out = order;
    *mem_out = mem;
    return 0;
}

// ---------- PPMd 字节输入：既支持内存缓冲，也支持文件 ----------

typedef struct {
    IByteIn vt; // 必须是第一个成员，IByteInPtr 才能用 container_of 找回结构体
    const Byte *mem; // 非 NULL：从内存读
    size_t mem_size;
    size_t mem_pos;
    FILE *file; // 非 NULL：从文件读
    uint64_t left; // 文件模式还剩多少 packed 字节
    uint64_t read; // 已经读出的字节数，用来和 packed 大小核对
    int over; // 读过了 packed 的末尾：说明流被截断或数据是坏的
} EkiPpmdIn;

static Byte eki_ppmd_read(IByteInPtr pp) {
    Z7_CONTAINER_FROM_VTBL_TO_DECL_VAR_pp_vt_p(EkiPpmdIn)
    if (p->over) return 0;
    if (p->mem) {
        if (p->mem_pos >= p->mem_size) {
            p->over = 1;
            return 0;
        }
        p->read++;
        return p->mem[p->mem_pos++];
    }
    if (p->left == 0) {
        p->over = 1;
        return 0;
    }
    {
        int c = fgetc(p->file);
        if (c == EOF) {
            p->over = 1;
            return 0;
        }
        p->left--;
        p->read++;
        return (Byte)c;
    }
}

// PPMd 输出：每解出一块字节就交给 sink，避免把整段输出放在内存里。
typedef int (*EkiPpmdSink)(void *ctx, const Byte *data, size_t size);

// 核心解码：解出恰好 unpack 字节。返回值同 eki_7z_ppmd_decode_file。
// 严格程度对齐 7zDec.c 的 SzDecodePpmd：每个符号都必须正常，packed 必须刚好读完，
// 范围编码器结束时 Code 必须归零；任何一条不满足都当作数据错误，加密包据此判定密码不对。
static int eki_ppmd_decode_core(EkiPpmdIn *in, uint64_t packed_total, const uint8_t *props, int props_len,
                                uint64_t unpack, EkiPpmdSink sink, void *ctx, size_t *written) {
    unsigned order = 0;
    UInt32 mem = 0;
    int code = eki_ppmd_parse_props(props, props_len, &order, &mem);
    if (code != 0) return code;

    ISzAlloc alloc;
    alloc.Alloc = eki_7z_extra_alloc;
    alloc.Free = eki_7z_extra_free;

    CPpmd7 *ppmd = (CPpmd7 *)malloc(sizeof(CPpmd7));
    if (!ppmd) return -3;
    Ppmd7_Construct(ppmd);
    if (!Ppmd7_Alloc(ppmd, mem, &alloc)) {
        free(ppmd);
        return -3;
    }
    Ppmd7_Init(ppmd, order);
    ppmd->rc.dec.Stream = &in->vt;

    code = -4;
    if (Ppmd7z_RangeDec_Init(&ppmd->rc.dec) && !in->over) {
        Byte *buf = (Byte *)malloc(1 << 16);
        if (!buf) {
            code = -3;
        } else {
            uint64_t left = unpack;
            code = 0;
            while (left > 0) {
                size_t chunk = left > (1 << 16) ? (1 << 16) : (size_t)left;
                size_t i;
                for (i = 0; i < chunk; i++) {
                    int sym = Ppmd7z_DecodeSymbol(ppmd);
                    if (sym < 0 || in->over) {
                        code = -4;
                        break;
                    }
                    buf[i] = (Byte)sym;
                }
                if (code != 0) break;
                if (sink && sink(ctx, buf, chunk) != 0) {
                    code = -5;
                    break;
                }
                left -= chunk;
                if (written) *written += chunk;
            }
            if (code == 0) {
                // 必须刚好用完 packed 字节，并且范围编码器正常收尾。
                if (in->over || in->read != packed_total) code = -4;
                else if (!Ppmd7z_RangeDec_IsFinishedOK(&ppmd->rc.dec)) code = -4;
            }
            free(buf);
        }
    }

    Ppmd7_Free(ppmd, &alloc);
    free(ppmd);
    return code;
}

// ---------- PPMd：文件 -> 文件 ----------

typedef struct {
    FILE *file;
} EkiFileSink;

static int eki_file_sink_write(void *ctx, const Byte *data, size_t size) {
    EkiFileSink *s = (EkiFileSink *)ctx;
    return fwrite(data, 1, size, s->file) == size ? 0 : -1;
}

int eki_7z_ppmd_decode_file(const char *src, uint64_t offset, uint64_t packed,
                            const uint8_t *props, int props_len,
                            uint64_t unpack, const char *dst) {
    if (!src || !dst) return -1;
    FILE *in = fopen(src, "rb");
    if (!in) return -5;
    if (fseeko(in, (off_t)offset, SEEK_SET) != 0) {
        fclose(in);
        return -5;
    }
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -5;
    }
    EkiPpmdIn reader;
    memset(&reader, 0, sizeof(reader));
    reader.vt.Read = eki_ppmd_read;
    reader.file = in;
    reader.left = packed;
    EkiFileSink sink;
    sink.file = out;
    size_t written = 0;
    int code = eki_ppmd_decode_core(&reader, packed, props, props_len, unpack, eki_file_sink_write, &sink, &written);
    if (code == 0 && written != unpack) code = -4;
    fclose(in);
    if (fclose(out) != 0 && code == 0) code = -5;
    return code;
}

// ---------- PPMd：内存 -> 内存（目录头用） ----------

typedef struct {
    Byte *dst;
    size_t cap;
    size_t pos;
} EkiMemSink;

static int eki_mem_sink_write(void *ctx, const Byte *data, size_t size) {
    EkiMemSink *s = (EkiMemSink *)ctx;
    if (s->pos + size > s->cap) return -1;
    memcpy(s->dst + s->pos, data, size);
    s->pos += size;
    return 0;
}

int eki_7z_ppmd_decode_buf(const uint8_t *src, size_t packed,
                           const uint8_t *props, int props_len, uint64_t unpack,
                           uint8_t *dst, size_t dst_cap, size_t *written) {
    if (!src || !dst || !written) return -1;
    if (unpack > dst_cap) return -1;
    *written = 0;
    unsigned order = 0;
    UInt32 mem = 0;
    int code = eki_ppmd_parse_props(props, props_len, &order, &mem);
    if (code != 0) return code;
    EkiPpmdIn reader;
    memset(&reader, 0, sizeof(reader));
    reader.vt.Read = eki_ppmd_read;
    reader.mem = src;
    reader.mem_size = packed;
    EkiMemSink sink;
    sink.dst = dst;
    sink.cap = dst_cap;
    sink.pos = 0;
    size_t produced = 0;
    code = eki_ppmd_decode_core(&reader, packed, props, props_len, unpack, eki_mem_sink_write, &sink, &produced);
    *written = sink.pos;
    return code;
}

// ---------- x86 BCJ 过滤器 ----------

// 每块 1 MiB；转换器最多留下 3 字节未处理，多留 16 字节余量足够。
#define EKI_BCJ_CHUNK (1 << 20)
#define EKI_BCJ_TAIL 16

int eki_7z_bcj_x86_file(const char *src, const char *dst) {
    if (!src || !dst) return -1;
    FILE *in = fopen(src, "rb");
    if (!in) return -5;
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -5;
    }
    Byte *buf = (Byte *)malloc(EKI_BCJ_CHUNK + EKI_BCJ_TAIL);
    if (!buf) {
        fclose(in);
        fclose(out);
        return -5;
    }
    size_t have = 0;
    UInt32 pc = 0; // 已转换的绝对位置，分块续接时传给 x86 转换器
    UInt32 state = Z7_BRANCH_CONV_ST_X86_STATE_INIT_VAL;
    int code = 0;
    for (;;) {
        size_t got = fread(buf + have, 1, EKI_BCJ_CHUNK, in);
        have += got;
        {
            int eof = (got == 0);
            if (have > 0) {
                // 与 7-Zip 整块调用相同：转换器返回第一个没有处理的字节，尾部原样保留。
                Byte *end = z7_BranchConvSt_X86_Dec(buf, have, pc, &state);
                size_t processed = (size_t)(end - buf);
                if (processed > 0) {
                    if (fwrite(buf, 1, processed, out) != processed) {
                        code = -5;
                        break;
                    }
                    pc += (UInt32)processed;
                    memmove(buf, buf + processed, have - processed);
                    have -= processed;
                }
            }
            if (eof) {
                // 文件结束：转换器留下没消费的尾部字节不做转换，直接写出（7-Zip 也是这个语义）。
                if (have > 0 && fwrite(buf, 1, have, out) != have) code = -5;
                break;
            }
            if (have > EKI_BCJ_CHUNK + EKI_BCJ_TAIL) { // 理论上不会发生：转换器至少会消费掉大部分
                code = -5;
                break;
            }
        }
    }
    free(buf);
    fclose(in);
    if (fclose(out) != 0 && code == 0) code = -5;
    return code;
}

int eki_7z_bcj_x86_buf(uint8_t *data, size_t size) {
    if (!data && size != 0) return -1;
    if (size == 0) return 0;
    UInt32 state = Z7_BRANCH_CONV_ST_X86_STATE_INIT_VAL;
    (void)z7_BranchConvSt_X86_Dec(data, size, 0, &state); // 整块转换，尾部不处理，和 7-Zip 一致
    return 0;
}

// ---------- Delta 过滤器 ----------

int eki_7z_delta_file(const char *src, const char *dst, unsigned distance) {
    if (!src || !dst || distance < 1 || distance > DELTA_STATE_SIZE) return -1;
    FILE *in = fopen(src, "rb");
    if (!in) return -5;
    FILE *out = fopen(dst, "wb");
    if (!out) {
        fclose(in);
        return -5;
    }
    Byte *buf = (Byte *)malloc(1 << 16);
    if (!buf) {
        fclose(in);
        fclose(out);
        return -5;
    }
    Byte state[DELTA_STATE_SIZE];
    Delta_Init(state);
    int code = 0;
    for (;;) {
        size_t got = fread(buf, 1, 1 << 16, in);
        if (got == 0) break;
        Delta_Decode(state, distance, buf, got); // 状态跨块保留，分块解码与整块等价
        if (fwrite(buf, 1, got, out) != got) {
            code = -5;
            break;
        }
    }
    if (ferror(in)) code = -5;
    free(buf);
    fclose(in);
    if (fclose(out) != 0 && code == 0) code = -5;
    return code;
}

int eki_7z_delta_buf(uint8_t *data, size_t size, unsigned distance) {
    if ((!data && size != 0) || distance < 1 || distance > DELTA_STATE_SIZE) return -1;
    if (size == 0) return 0;
    Byte state[DELTA_STATE_SIZE];
    Delta_Init(state);
    Delta_Decode(state, distance, data, size);
    return 0;
}
