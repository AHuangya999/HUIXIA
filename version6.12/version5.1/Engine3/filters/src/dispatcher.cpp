// C 接口实现：引擎与 Swift 只调这里。
#include "eki_filters.h"
#include "filter_internal.h"

#include <map>
#include <mutex>
#include <string>
#include <vector>

extern "C" int eki_filters_run_tests(void); // tests 里提供，生产构建为空

namespace {
std::mutex g_mutex;
eki::FilterRegistry g_registry;
std::map<std::string, std::string> g_gameConfigs; // gameId → 配置文本
std::string g_lastPlugin;
std::string g_lastMessage;
bool g_initialized = false;

std::string baseName(const std::string &path) {
    auto pos = path.find_last_of("/\\");
    return pos == std::string::npos ? path : path.substr(pos + 1);
}
} // namespace

extern "C" int eki_filters_init(const char *manifest_dir_utf8) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_registry.clear();
    eki::installBuiltinPlugins(g_registry);
    if (manifest_dir_utf8 && manifest_dir_utf8[0]) {
        std::string error;
        g_registry.loadManifest(manifest_dir_utf8, error); // 目录不存在时沿用内置插件
    }
    g_initialized = true;
    return 0;
}

extern "C" int eki_filters_reload(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_registry.clear();
    eki::installBuiltinPlugins(g_registry);
    g_initialized = true;
    return 0;
}

extern "C" int eki_filters_set_game_config(const char *game_id, const char *config_text) {
    if (!game_id || !config_text) return -1;
    std::lock_guard<std::mutex> lock(g_mutex);
    g_gameConfigs[game_id] = config_text;
    return 0;
}

extern "C" eki_filter_result_t eki_filters_transform(const eki_filter_meta_t *meta,
                                                     eki_filter_buffer_t buffer) {
    eki_filter_result_t output{};
    output.status = EKI_FILTER_PASSTHROUGH;

    if (!meta || !buffer.data || buffer.size == 0) {
        output.status = EKI_FILTER_ERROR;
        output.error_code = EKI_FILTER_ERR_INVALID_DATA;
        return output;
    }

    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_initialized) {
        eki::installBuiltinPlugins(g_registry);
        g_initialized = true;
    }

    eki::FilterContext ctx;
    ctx.fileName = meta->file_name ? meta->file_name : "";
    ctx.archiveName = meta->archive_name ? meta->archive_name : "";
    ctx.gameId = meta->game_id ? meta->game_id : "";
    ctx.fileHash = meta->file_hash;
    ctx.fileSize = meta->file_size;
    ctx.offset = meta->chunk_offset;
    ctx.buffer = {buffer.data, buffer.size};

    if (!ctx.gameId.empty()) {
        auto it = g_gameConfigs.find(ctx.gameId);
        if (it != g_gameConfigs.end()) ctx.config = it->second;
    }

    std::string error;
    auto chain = eki::selectChain(g_registry, ctx, error);
    if (chain.empty()) {
        output.status = EKI_FILTER_PASSTHROUGH;
        if (!error.empty()) {
            g_lastMessage = error;
            output.message = g_lastMessage.c_str();
        }
        return output;
    }

    auto result = eki::executeChain(chain, ctx);
    g_lastPlugin = result.pluginId;
    g_lastMessage = result.error.message;
    output.status = result.status;
    output.error_code = result.error.code;
    output.plugin_id = result.pluginId.empty() ? nullptr : result.pluginId.c_str();
    output.message = result.error.message.empty() ? nullptr : g_lastMessage.c_str();
    return output;
}

extern "C" uint32_t eki_filters_version(void) { return EKI_FILTER_API_VERSION; }

extern "C" const char *eki_filters_last_plugin(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_lastPlugin.empty() ? nullptr : g_lastPlugin.c_str();
}
