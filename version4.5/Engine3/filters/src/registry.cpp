// 注册表、清单加载、选择与拓扑排序。
#include "filter_internal.h"

#include <algorithm>
#include <filesystem>
#include <fstream>
#include <map>
#include <set>
#include <sstream>

namespace eki {

void installBuiltinPlugins(FilterRegistry &registry); // builtin_plugins.cpp

namespace {

std::string lower(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(),
                   [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return value;
}

std::string extensionOf(const std::string &name) {
    auto slash = name.find_last_of("/\\");
    auto dot = name.find_last_of('.');
    if (dot == std::string::npos) return {};
    if (slash != std::string::npos && dot < slash) return {};
    return lower(name.substr(dot + 1));
}

std::map<std::string, std::string> parseKeyValues(const std::string &text) {
    std::map<std::string, std::string> values;
    std::istringstream stream(text);
    std::string line;
    while (std::getline(stream, line)) {
        if (line.empty() || line[0] == '#') continue;
        auto pos = line.find('=');
        if (pos == std::string::npos) continue;
        values[line.substr(0, pos)] = line.substr(pos + 1);
    }
    return values;
}

std::vector<std::string> splitList(const std::string &value) {
    std::vector<std::string> items;
    std::stringstream stream(value);
    std::string item;
    while (std::getline(stream, item, ',')) {
        if (!item.empty()) items.push_back(item);
    }
    return items;
}

// DFS 拓扑排序：既排依赖顺序，也检测环。
bool visit(const std::string &id,
           const FilterRegistry &registry,
           std::map<std::string, int> &state,
           std::vector<const IFilterPlugin *> &order,
           std::string &error,
           int depth) {
    if (depth > 8) {
        error = "滤镜链超过 8 层";
        return false;
    }
    auto it = state.find(id);
    if (it != state.end()) {
        if (it->second == 1) { // 正在访问 → 环
            error = "滤镜依赖成环：" + id;
            return false;
        }
        if (it->second == 2) return true;
    }
    auto plugin = registry.find(id);
    if (!plugin) {
        error = "缺少依赖插件：" + id;
        return false;
    }
    state[id] = 1;
    for (const auto &dependency : plugin->metadata().requires) {
        if (!visit(dependency, registry, state, order, error, depth + 1)) return false;
    }
    state[id] = 2;
    order.push_back(plugin);
    return true;
}

} // namespace

bool FilterRegistry::registerPlugin(std::unique_ptr<IFilterPlugin> plugin, std::string &error) {
    if (!plugin) {
        error = "空插件";
        return false;
    }
    const auto &id = plugin->metadata().id;
    if (id.empty()) {
        error = "插件缺少 id";
        return false;
    }
    for (auto &existing : plugins_) {
        if (existing->metadata().id != id) continue;
        // 同 id 高版本覆盖低版本（简化比较：字典序足够表达 1.10 > 1.9 之外的大多数场景）
        if (plugin->metadata().version < existing->metadata().version) {
            error = "已存在更高版本的插件：" + id;
            return false;
        }
        existing = std::move(plugin);
        return true;
    }
    plugins_.push_back(std::move(plugin));
    return true;
}

const IFilterPlugin *FilterRegistry::find(const std::string &id) const {
    for (const auto &plugin : plugins_) {
        if (plugin->metadata().id == id) return plugin.get();
    }
    return nullptr;
}

std::vector<const IFilterPlugin *> FilterRegistry::forExtension(const std::string &ext) const {
    std::vector<const IFilterPlugin *> result;
    for (const auto &plugin : plugins_) {
        const auto &meta = plugin->metadata();
        if (meta.kind == FilterKind::Chain) continue; // 链路单独展开
        if (std::find(meta.supports.begin(), meta.supports.end(), ext) != meta.supports.end() ||
            std::find(meta.supports.begin(), meta.supports.end(), "*") != meta.supports.end()) {
            result.push_back(plugin.get());
        }
    }
    return result;
}

std::vector<const IFilterPlugin *> FilterRegistry::all() const {
    std::vector<const IFilterPlugin *> result;
    for (const auto &plugin : plugins_) result.push_back(plugin.get());
    return result;
}

void FilterRegistry::clear() { plugins_.clear(); }

// 清单格式（每个 *.filter 文件一组 key=value）：
//   plugin=local.demo.xor8
//   enabled=1
//   key=0x5A
// 这里把配置缓存到插件实例，方便测试与内置插件使用；真实外部插件可扩展为 dlopen/脚本。
bool FilterRegistry::loadManifest(const std::string &directory, std::string &error) {
    namespace fs = std::filesystem;
    std::error_code ec;
    if (!fs::is_directory(directory, ec)) {
        error = "插件目录不存在：" + directory;
        return false;
    }
    std::vector<std::pair<std::string, std::string>> configs; // plugin id → 配置文本
    for (const auto &entry : fs::directory_iterator(directory, ec)) {
        if (!entry.is_regular_file()) continue;
        if (entry.path().extension() != ".filter") continue;
        std::ifstream stream(entry.path());
        std::stringstream buffer;
        buffer << stream.rdbuf();
        auto values = parseKeyValues(buffer.str());
        if (values.count("plugin")) configs.emplace_back(values["plugin"], buffer.str());
    }
    for (const auto &[id, config] : configs) {
        auto plugin = find(id);
        if (!plugin) continue; // 外部插件暂不支持动态加载，跳过而不是报错
        std::string configureError;
        plugin->configure(config, configureError);
    }
    return true;
}

std::vector<const IFilterPlugin *> selectChain(const FilterRegistry &registry,
                                               const FilterContext &ctx,
                                               std::string &error) {
    std::vector<const IFilterPlugin *> order;
    std::map<std::string, int> state;

    // 1) 游戏配置里显式声明的链优先（config 形如 "chain=id1,id2"）
    auto values = parseKeyValues(ctx.config);
    if (values.count("chain")) {
        for (const auto &id : splitList(values["chain"])) {
            if (!visit(id, registry, state, order, error, 0)) return {};
        }
        return order;
    }

    // 2) 扩展名匹配 + 优先级降序 + 依赖拓扑
    auto candidates = registry.forExtension(extensionOf(ctx.fileName));
    std::sort(candidates.begin(), candidates.end(), [](const auto *a, const auto *b) {
        return a->metadata().priority > b->metadata().priority;
    });
    for (const auto *plugin : candidates) {
        if (!visit(plugin->metadata().id, registry, state, order, error, 0)) return {};
    }
    return order;
}

} // namespace eki
