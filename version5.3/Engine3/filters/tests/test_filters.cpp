// 滤镜框架的独立测试：不依赖引擎，直接在 macOS 上编译运行。
#include <cstdio>
#include <cstring>
#include <string>
#include <vector>

#include "eki_filters.h"

static int g_failures = 0;

#define CHECK(condition, message)                                              \
    do {                                                                       \
        if (!(condition)) {                                                    \
            std::printf("FAIL: %s (%s:%d)\n", message, __FILE__, __LINE__);    \
            ++g_failures;                                                      \
        } else {                                                               \
            std::printf("ok: %s\n", message);                                  \
        }                                                                      \
    } while (0)

static eki_filter_result_t runFilter(const std::string &name, const std::string &gameId,
                                     std::string &data, const char *config = nullptr) {
    if (config) eki_filters_set_game_config(gameId.c_str(), config);
    eki_filter_meta_t meta{};
    meta.file_name = name.c_str();
    meta.archive_name = "data.xp3";
    meta.game_id = gameId.c_str();
    meta.file_size = data.size();
    eki_filter_buffer_t buffer{reinterpret_cast<uint8_t *>(data.data()), data.size()};
    return eki_filters_transform(&meta, buffer);
}

int main() {
    // 1) 版本与初始化
    CHECK(eki_filters_version() == EKI_FILTER_API_VERSION, "版本号与头文件一致");
    CHECK(eki_filters_init(nullptr) == 0, "初始化成功");

    // 2) 未加密：没有配置 → 直通，数据不变
    {
        std::string data = "caption \"夜灯\"\n你好。@\n";
        auto original = data;
        auto result = runFilter("first.ks", "demo-plain", data);
        CHECK(result.status == EKI_FILTER_PASSTHROUGH, "未加密条目直通");
        CHECK(data == original, "直通不改数据");
    }

    // 3) 单滤镜：配置 key 后，.ks 被占位 xor8 处理
    {
        std::string data = "abc";
        auto original = data;
        auto result = runFilter("first.ks", "demo-xor", data, "key=0x5A\nenabled=1");
        CHECK(result.status == EKI_FILTER_OK, "单滤镜命中并处理");
        CHECK(data != original, "数据已被改写");
        CHECK(static_cast<uint8_t>(data[0]) == (static_cast<uint8_t>('a') ^ 0x5A), "逐字节结果正确");
    }

    // 4) 链式：显式声明 chain=passthrough,xor8，两段都执行
    {
        std::string data = "abc";
        auto result = runFilter("first.ks", "demo-chain", data, "key=0x21\nenabled=1\nchain=local.demo.passthrough,local.demo.xor8");
        CHECK(result.status == EKI_FILTER_OK, "链式处理成功");
        CHECK(static_cast<uint8_t>(data[0]) == (static_cast<uint8_t>('a') ^ 0x21), "链式结果正确");
    }

    // 5) 配置不完整：xor8 没有 key → 视为跳过，直通
    {
        std::string data = "abc";
        auto original = data;
        auto result = runFilter("first.ks", "demo-nokey", data, "enabled=1");
        CHECK(result.status == EKI_FILTER_PASSTHROUGH, "缺少 key 时跳过并直通");
        CHECK(data == original, "跳过不改数据");
    }

    // 6) 扩展名不匹配：xor8 只声明 ks/tjs，这里给 png
    {
        std::string data = "PNGDATA";
        auto original = data;
        auto result = runFilter("bg.png", "demo-png", data, "key=0x11\nenabled=1");
        CHECK(result.status == EKI_FILTER_PASSTHROUGH, "不支持的扩展名直通");
        CHECK(data == original, "扩展名不匹配不改数据");
    }

    // 7) 依赖缺失：显式链里引用不存在的插件 → 直通并带错误信息
    {
        std::string data = "abc";
        auto original = data;
        auto result = runFilter("first.ks", "demo-missing", data, "chain=local.demo.nonexistent");
        CHECK(result.status == EKI_FILTER_PASSTHROUGH, "依赖缺失回退直通");
        CHECK(result.message != nullptr, "回退时给出原因");
        CHECK(data == original, "回退不改数据");
    }

    std::printf("\n%s（失败 %d 项）\n", g_failures == 0 ? "全部通过" : "存在失败", g_failures);
    return g_failures == 0 ? 0 : 1;
}
