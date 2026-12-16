// 绘匣滤镜框架 —— 唯一对外头文件。
// 设计目标：引擎只认识这几个函数；滤镜算法、规则、链路全部在插件侧，可插拔。
#ifndef EKI_FILTERS_H
#define EKI_FILTERS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define EKI_FILTER_API_VERSION 0x01000001u

typedef enum eki_filter_status_t {
    EKI_FILTER_OK = 0,          // 已处理（原地改写）
    EKI_FILTER_PASSTHROUGH = 1, // 没有插件命中，按明文直通
    EKI_FILTER_SKIPPED = 2,     // 插件明确表示不适用
    EKI_FILTER_ERROR = -1,      // 处理失败，调用方应回退直通
    EKI_FILTER_CANCELLED = -2,
    EKI_FILTER_TOO_LARGE = -3   // 超过缓冲上限
} eki_filter_status_t;

typedef enum eki_filter_error_code_t {
    EKI_FILTER_ERR_NONE = 0,
    EKI_FILTER_ERR_NOT_FOUND = 1,
    EKI_FILTER_ERR_UNSUPPORTED = 2,
    EKI_FILTER_ERR_NEEDS_KEY = 3,
    EKI_FILTER_ERR_INVALID_DATA = 4,
    EKI_FILTER_ERR_TIMEOUT = 5,
    EKI_FILTER_ERR_CYCLE = 6,
    EKI_FILTER_ERR_DEPENDENCY = 7,
    EKI_FILTER_ERR_INTERNAL = 8
} eki_filter_error_code_t;

// 一次变换的输入输出。data 可原地改写；size 不允许变化（流式约束）。
typedef struct eki_filter_buffer_t {
    uint8_t *data;
    size_t size;
} eki_filter_buffer_t;

// 条目元数据，来自 XP3 索引。
typedef struct eki_filter_meta_t {
    const char *file_name;    // UTF-8
    const char *archive_name; // UTF-8，可为空
    const char *game_id;      // 由上层探测，可为空
    uint32_t file_hash;       // XP3 索引里的哈希
    uint64_t file_size;
    uint64_t chunk_offset;    // 当前块在文件中的偏移
} eki_filter_meta_t;

typedef struct eki_filter_result_t {
    int status;       // eki_filter_status_t
    int error_code;   // eki_filter_error_code_t
    const char *message; // 静态字符串或插件持有的字符串，不要 free
    const char *plugin_id; // 实际命中的最后一环，可为空
} eki_filter_result_t;

// 初始化：加载内置插件 + 指定目录里的 manifest。返回 0 成功。
int eki_filters_init(const char *manifest_dir_utf8);

// 重新扫描插件目录（用户导入新插件后调用）。
int eki_filters_reload(void);

// 设置某个游戏的规则覆盖（简单 key=value 文本，具体格式由插件约定）。
int eki_filters_set_game_config(const char *game_id, const char *config_text);

// 对一块数据执行滤镜链。原地改写 data。调用方负责在失败时回退。
eki_filter_result_t eki_filters_transform(const eki_filter_meta_t *meta,
                                          eki_filter_buffer_t buffer);

// 版本号，供界面显示“滤镜框架已链接”。
uint32_t eki_filters_version(void);

// 最近一次失败的插件 id（用于审计，可为空）。
const char *eki_filters_last_plugin(void);

#ifdef __cplusplus
}
#endif

#endif
