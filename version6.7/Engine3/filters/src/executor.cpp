// 链执行：顺序应用、失败回退、取消与上限。
#include "filter_internal.h"

#include <algorithm>
#include <cstring>
#include <vector>

namespace eki {

FilterResult executeChain(const std::vector<const IFilterPlugin *> &chain,
                          FilterContext &ctx) {
    FilterResult finalResult;
    finalResult.status = EKI_FILTER_PASSTHROUGH;
    if (chain.empty()) return finalResult;

    // 链超过一段时留一份快照，失败时回退（上限 16 MB，避免大文件翻倍占内存）。
    const bool needSnapshot = chain.size() > 1 && ctx.buffer.size <= 16u * 1024u * 1024u;
    std::vector<uint8_t> snapshot;
    if (needSnapshot) snapshot.assign(ctx.buffer.data, ctx.buffer.data + ctx.buffer.size);

    std::vector<std::string> visited;
    for (const auto *plugin : chain) {
        if (ctx.cancelled && *ctx.cancelled) {
            if (needSnapshot) std::memcpy(ctx.buffer.data, snapshot.data(), snapshot.size());
            finalResult.status = EKI_FILTER_CANCELLED;
            finalResult.error = {EKI_FILTER_ERR_NONE, "已取消"};
            return finalResult;
        }
        const auto &id = plugin->metadata().id;
        if (std::find(visited.begin(), visited.end(), id) != visited.end()) {
            // 运行期重复进入同一插件，视为环
            if (needSnapshot) std::memcpy(ctx.buffer.data, snapshot.data(), snapshot.size());
            finalResult.status = EKI_FILTER_ERROR;
            finalResult.error = {EKI_FILTER_ERR_CYCLE, "链内重复插件：" + id};
            finalResult.pluginId = id;
            return finalResult;
        }
        visited.push_back(id);

        plugin->reset();
        std::string configureError;
        if (!plugin->configure(ctx.config, configureError)) {
            // 配置不完整（比如占位算法没给 key）→ 跳过这一环，不算是错误
            continue;
        }
        FilterResult result;
        try {
            result = plugin->apply(ctx);
        } catch (...) {
            result.status = EKI_FILTER_ERROR;
            result.error = {EKI_FILTER_ERR_INTERNAL, "插件抛出异常"};
            result.pluginId = id;
        }
        if (result.pluginId.empty()) result.pluginId = id;

        if (result.status == EKI_FILTER_ERROR || result.status == EKI_FILTER_CANCELLED) {
            if (needSnapshot) std::memcpy(ctx.buffer.data, snapshot.data(), snapshot.size());
            finalResult.status = result.status;
            finalResult.error = result.error;
            finalResult.pluginId = id;
            return finalResult;
        }
        if (result.status == EKI_FILTER_OK) {
            finalResult = result;
        }
    }

    if (finalResult.status != EKI_FILTER_OK) {
        finalResult.status = EKI_FILTER_PASSTHROUGH; // 全部跳过，交给引擎按明文处理
    }
    return finalResult;
}

} // namespace eki
