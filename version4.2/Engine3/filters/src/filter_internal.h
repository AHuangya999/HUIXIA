// C++ 内部接口：插件只实现 IFilterPlugin，引擎只调 C 接口。
#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

#include "eki_filters.h"

namespace eki {

enum class FilterKind { Script, Algorithm, Chain };

struct FilterMetadata {
    std::string id;                  // local.xxx.yyy
    std::string version;             // 语义化版本
    FilterKind kind = FilterKind::Algorithm;
    int priority = 0;                // 数值越大越先执行
    std::vector<std::string> supports; // 扩展名标签，如 "ks" "tjs" "*"
    std::vector<std::string> requires; // 依赖的插件 id
    bool streaming = true;           // 是否支持分块处理
    bool enabled_by_default = true;
};

struct BufferView {
    uint8_t *data = nullptr;
    size_t size = 0;
};

struct FilterContext {
    std::string fileName;
    std::string archiveName;
    std::string gameId;
    uint32_t fileHash = 0;
    uint64_t fileSize = 0;
    uint64_t offset = 0;
    BufferView buffer;
    std::string config;      // 插件配置（key=value 文本）
    bool *cancelled = nullptr;
};

struct FilterError {
    int code = EKI_FILTER_ERR_NONE;
    std::string message;
};

struct FilterResult {
    int status = EKI_FILTER_PASSTHROUGH;
    FilterError error;
    std::string pluginId;
};

class IFilterPlugin {
public:
    virtual ~IFilterPlugin() = default;
    virtual const FilterMetadata &metadata() const = 0;
    virtual bool configure(const std::string &config, std::string &error) const = 0;
    // 原地处理 buffer；不允许改变长度。返回 OK / SKIPPED / ERROR。
    virtual FilterResult apply(FilterContext &ctx) const = 0;
    virtual void reset() const {}
};

class FilterRegistry;

// 内置占位插件（builtin_plugins.cpp）
void installBuiltinPlugins(FilterRegistry &registry);

class FilterRegistry {
public:
    bool registerPlugin(std::unique_ptr<IFilterPlugin> plugin, std::string &error);
    const IFilterPlugin *find(const std::string &id) const;
    std::vector<const IFilterPlugin *> forExtension(const std::string &ext) const;
    std::vector<const IFilterPlugin *> all() const;
    bool loadManifest(const std::string &directory, std::string &error); // 扫描 *.filter 清单
    void clear();

private:
    std::vector<std::unique_ptr<IFilterPlugin>> plugins_;
};

// 按「配置覆盖 → 扩展名 → 优先级与依赖」选出有序链；返回空表示直通。
std::vector<const IFilterPlugin *> selectChain(const FilterRegistry &registry,
                                               const FilterContext &ctx,
                                               std::string &error);

// 顺序执行链；失败时回退到链首快照，返回最终结果。
FilterResult executeChain(const std::vector<const IFilterPlugin *> &chain,
                          FilterContext &ctx);

} // namespace eki
