// 内置占位插件：只用于验证调度链路，不包含任何厂商算法。
// 1) passthrough：什么都不做，用来验证“命中但直通”。
// 2) xor8：可配置密钥的占位算法（默认禁用），用来验证单滤镜与错误回退。
// 3) chain：把 requires 里声明的插件按顺序串起来，验证复杂链路建模。
#include "filter_internal.h"

#include <algorithm>
#include <sstream>
#include <unordered_map>

namespace eki {
namespace {

std::string lowercase(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return value;
}

class PassthroughPlugin final : public IFilterPlugin {
public:
    const FilterMetadata &metadata() const override { return meta_; }
    bool configure(const std::string &, std::string &) const override { return true; }
    FilterResult apply(FilterContext &ctx) const override {
        FilterResult result;
        result.status = EKI_FILTER_SKIPPED; // 命中但不动数据
        result.pluginId = meta_.id;
        if (!ctx.buffer.data || ctx.buffer.size == 0) {
            result.status = EKI_FILTER_ERROR;
            result.error = {EKI_FILTER_ERR_INVALID_DATA, "空缓冲区"};
        }
        return result;
    }

private:
    FilterMetadata meta_{
        "local.demo.passthrough", "1.0.0", FilterKind::Algorithm, 100,
        {"*"}, {}, true, true};
};

// 占位算法：逐字节异或。仅用于测试调度，不针对任何真实格式。
class Xor8Plugin final : public IFilterPlugin {
public:
    const FilterMetadata &metadata() const override { return meta_; }

    bool configure(const std::string &config, std::string &error) const override {
        key_ = 0;
        enabled_ = false;
        std::istringstream stream(config);
        std::string line;
        while (std::getline(stream, line)) {
            auto pos = line.find('=');
            if (pos == std::string::npos) continue;
            auto name = line.substr(0, pos);
            auto value = line.substr(pos + 1);
            if (name == "key") {
                key_ = static_cast<uint8_t>(std::stoul(value, nullptr, 0));
            } else if (name == "enabled") {
                enabled_ = value == "1" || value == "true";
            }
        }
        if (key_ == 0) {
            error = "xor8 需要非零 key（占位算法，仅测试用）";
            return false;
        }
        return true;
    }

    FilterResult apply(FilterContext &ctx) const override {
        FilterResult result;
        result.pluginId = meta_.id;
        if (!enabled_) { // 没启用就跳过，交给后面的插件或直通
            result.status = EKI_FILTER_SKIPPED;
            return result;
        }
        if (!ctx.buffer.data || ctx.buffer.size == 0) {
            result.status = EKI_FILTER_ERROR;
            result.error = {EKI_FILTER_ERR_INVALID_DATA, "空缓冲区"};
            return result;
        }
        for (size_t i = 0; i < ctx.buffer.size; ++i) {
            ctx.buffer.data[i] ^= key_;
        }
        result.status = EKI_FILTER_OK;
        return result;
    }

private:
    FilterMetadata meta_{
        "local.demo.xor8", "1.0.0", FilterKind::Algorithm, 50,
        {"ks", "tjs"}, {}, true, false};
    mutable uint8_t key_ = 0;
    mutable bool enabled_ = false;
};

// 链路插件：不自己写算法，只声明依赖，由 ChainExecutor 展开。
class ChainPlugin final : public IFilterPlugin {
public:
    ChainPlugin(std::string id, std::vector<std::string> requires)
        : requires_(std::move(requires)) {
        meta_.id = std::move(id);
        meta_.kind = FilterKind::Chain;
        meta_.priority = 10;
        meta_.supports = {"*"};
        meta_.requires = requires_;
    }
    const FilterMetadata &metadata() const override { return meta_; }
    bool configure(const std::string &, std::string &) const override { return true; }
    FilterResult apply(FilterContext &) const override {
        FilterResult result;
        result.status = EKI_FILTER_SKIPPED; // 链本身不处理，交给子插件
        result.pluginId = meta_.id;
        return result;
    }

private:
    FilterMetadata meta_;
    std::vector<std::string> requires_;
};

} // namespace

void installBuiltinPlugins(FilterRegistry &registry) {
    std::string error;
    registry.registerPlugin(std::make_unique<PassthroughPlugin>(), error);
    registry.registerPlugin(std::make_unique<Xor8Plugin>(), error);
    // 示例链路：xor8 → passthrough（顺序由 priority 与 requires 决定）
    registry.registerPlugin(
        std::make_unique<ChainPlugin>("local.demo.chain", std::vector<std::string>{"local.demo.xor8", "local.demo.passthrough"}),
        error);
}

} // namespace eki
