// 绘匣 ↔ krkrsdl2 的桥接实现。
// SDL 和 UIKit 都要求窗口/事件在主线程，所以这里不再起后台线程：
// eki_krkr_start() 在主线程初始化引擎，之后由绘匣用 CADisplayLink 每帧调 eki_krkr_pump()。
#include "eki_krkr.h"

#include <atomic>
#include <dirent.h>
#include <vector>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <execinfo.h>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

// 引擎日志：TVP 的日志只有在设置了 log location 后才写文件。
#include "tjs.h"
#include "tjsString.h"
extern bool TVPUtf8ToUtf16(tjs_string &out, const std::string &in);
extern void TVPSetLogLocation(const ttstr &loc);
extern ttstr TVPGetAppPath();
extern void TVPAddAutoPath(const ttstr &name);
extern tjs_char TVPArchiveDelimiter;
extern void TVPStartLogToFile(bool clear);
extern void TVPSetOnLog(void (*func)(const ttstr &line));
extern bool TVPUtf16ToUtf8(std::string &out, const tjs_string &in);

#include <SDL.h>
#include <SDL_syswm.h>

// 引擎导出的 C++ 函数（声明与 src/core/sdl2/SDLApplication.h 一致）。
extern void krkrsdl2_pre_init_platform(void);
extern void krkrsdl2_convert_set_args(int argc, char **argv);
extern bool krkrsdl2_init_platform(void);
extern void krkrsdl2_cleanup(void);

// 由 Engine/patches 打进去的接入函数。
extern "C" void krkrsdl2_set_app_path(const char *utf8_path);
extern "C" void krkrsdl2_request_quit(void);
extern "C" void krkrsdl2_set_embedded(int enabled);
extern "C" const char *eki_krkr_debug_app_path(void);
extern "C" void eki_krkr_set_read_encoding(const char *encoding_utf8);
extern "C" int krkrsdl2_pump_once(void);
extern "C" int krkrsdl2_is_terminating(void);
extern "C" int krkrsdl2_script_failed(void);

extern "C" SDL_Window *krkrsdl2_get_sdl_window(void);
#define EKI_BRIDGE_VERSION "6.16"

namespace {
std::chrono::steady_clock::time_point g_start_time;

std::atomic<bool> g_running{false};
std::atomic<bool> g_finished{false};
std::atomic<bool> g_pump_started{false};
std::atomic<bool> g_session_used{false}; // 引擎还占着上一部的状态，不能再启动
std::string g_game_dir;
std::string g_log_dir;
std::string g_read_encoding;
std::string g_game_id;

const char *kStubMenuTjs =
"class MenuItem\n"
"{\n"
"    var caption = \"\";\n"
"    var enabled = true;\n"
"    var visible = true;\n"
"    var checked = false;\n"
"    var radio = false;\n"
"    var group = 0;\n"
"    var accessible = true;\n"
"    var autoEnable = false;\n"
"    var stopRecur = false;\n"
"    var wait = 0;\n"
"    var lwait = 0;\n"
"    var owner = void;\n"
"    var onClick = void;\n"
"    var children = [];\n"
"    function MenuItem(a = void, b = void)\n"
"    {\n"
"        if (typeof a == \"String\") caption = a;\n"
"        else if (typeof b == \"String\") caption = b;\n"
"    }\n"
"    function add(item) { if (item !== void) children.add(item); return this; }\n"
"    function insert(item) { return add(item); }\n"
"    function addSeparator() { return this; }\n"
"    function remove(item) { return this; }\n"
"    function clear() { children = []; return this; }\n"
"    function enable(v = true) { enabled = v; return this; }\n"
"    function disable() { enabled = false; return this; }\n"
"    function check(v = true) { checked = v; return this; }\n"
"    function uncheck() { checked = false; return this; }\n"
"    function setCaption(v) { caption = v; return this; }\n"
"    function getCaption() { return caption; }\n"
"    function setHandler(h) { return this; }\n"
"    function onClick() { return; }\n"
"    function click() { onClick(); return; }\n"
"    function finalize() { }\n"
"}\n"
"var menu = new MenuItem();\n"
"var innerSunken = false;\n"
"var innerLeft = false;\n"
"var innerTop = false;\n"
"var innerRight = false;\n"
"var innerBottom = false;\n";

const char *kBootTjs =
"Scripts.execStorage(\"eki_stub_menu.tjs\");\n"
"Scripts.execStorage(\"startup.tjs\");\n";

// 把兼容桩写进游戏目录（已存在则跳过）。这样用户不用手动拷贝文件。
std::FILE *g_log_stream = nullptr;
static void deploy_compat_stubs()
{
    struct { const char *name; const char *content; } files[] = {
        {"eki_stub_menu.tjs", kStubMenuTjs},
        {"eki_boot.tjs", kBootTjs},
    };
    for (auto &file : files)
    {
        std::string path = g_game_dir + "/" + file.name;
        if (access(path.c_str(), F_OK) == 0)
        {
            if (g_log_stream) { std::fprintf(g_log_stream, "eki-stub exists=%s\n", file.name); std::fflush(g_log_stream); }
            continue;
        }
        FILE *fp = std::fopen(path.c_str(), "wb");
        if (!fp)
        {
            if (g_log_stream) { std::fprintf(g_log_stream, "eki-stub write-failed=%s\n", file.name); std::fflush(g_log_stream); }
            continue;
        }
        std::fwrite(file.content, 1, std::strlen(file.content), fp);
        std::fclose(fp);
        if (g_log_stream) { std::fprintf(g_log_stream, "eki-stub deployed=%s\n", file.name); std::fflush(g_log_stream); }
    }
}



// 初始化阶段打点：写入 engine.log，附相对启动的毫秒数，卡住时能看出停在哪一步。
void stage(const char *name)
{
    if (!g_log_stream) return;
    auto now = std::chrono::steady_clock::now();
    auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(now - g_start_time).count();
    std::fprintf(g_log_stream, "eki-stage +%lldms %s\n", (long long)ms, name);
    std::fflush(g_log_stream);
}


// 引擎每写一行日志就会回调这里；我们直接落盘，避免依赖 TVP 自己的日志文件逻辑。
void eki_log_line(const ttstr &line)
{
    if (!g_log_stream) return;
    std::string utf8;
    if (!TVPUtf16ToUtf8(utf8, line.AsStdString())) return;
    std::fwrite(utf8.c_str(), 1, utf8.size(), g_log_stream);
    std::fputc('\n', g_log_stream);
    std::fflush(g_log_stream);
}
}

extern "C" void eki_allow_events(void);

extern "C" EkiKrkrStatus eki_krkr_start(const char *game_dir_utf8)
{
    if (!game_dir_utf8 || !game_dir_utf8[0])
        return EKI_KRKR_BAD_PATH;
    if (g_running)
        return EKI_KRKR_ALREADY_RUNNING;
    if (g_session_used)
    {
        // 上一部没有正常拆干净（启动脚本失败，或热启动拆卸中途出错）。
        // 这时再 init 会复用旧项目目录和旧归档。
        stage("eki-session stale-refused");
        return EKI_KRKR_ALREADY_RUNNING;
    }
    g_finished = false;
    g_pump_started = false;
    // 上一部若在拆引擎前把事件停掉了，这里一定要打开，否则新游戏画面在但点击没反应。
    eki_allow_events();

    g_start_time = std::chrono::steady_clock::now();
    g_game_dir = game_dir_utf8;
    // iOS 上 /var 与 /private/var 是同一位置；引擎内部用 realpath 后的路径。
    // 先规范化，避免自动路径扫描时因符号链接前缀不一致而找不到目录。
    {
        char resolved[1024];
        if (realpath(g_game_dir.c_str(), resolved) != nullptr) g_game_dir = resolved;
    }
    if (!g_log_dir.empty())
    {
        std::string path = g_log_dir + "/engine.log";
        g_log_stream = std::fopen(path.c_str(), "w");
        if (g_log_stream)
        {
            TVPSetOnLog(eki_log_line); // 引擎日志逐行回调，直接写文件
        }
    }

    // argv[0] 指到游戏目录里的启动文件，兼容引擎按参数推断路径的老逻辑。
    static std::string arg0;
    static std::string arg1;
    arg0 = g_game_dir + "/startup.tjs";
    // 如果目录里有 data.xp3，把它作为项目参数传给引擎。
    // 引擎会把项目目录设成 "data.xp3>"（归档内），这样 startup.tjs 里
    // execStorage("system/Initialize.tjs") 这类嵌套路径才能解析。
    deploy_compat_stubs();

    // 如果游戏目录里有 eki_boot.tjs，用 -startup 让它先跑（桩注入入口，不改游戏包）。
    static std::string startupArg;
    startupArg.clear();
    {
        std::string bootPath = g_game_dir + "/eki_boot.tjs";
        if (access(bootPath.c_str(), F_OK) == 0) startupArg = "-startup=eki_boot.tjs";
    }

    std::string primaryArchive;
    {
        std::string candidate = g_game_dir + "/data.xp3";
        if (access(candidate.c_str(), F_OK) == 0) primaryArchive = candidate;
    }
    arg1 = primaryArchive;
    static std::string readEncodingArg;
    // 每部游戏都显式带上编码。不带的话，上一部的 Shift_JIS / UTF-8 会留在引擎里。
    readEncodingArg = "-readencoding=" + (g_read_encoding.empty() ? std::string("UTF-8") : g_read_encoding);
    static std::string dataPathArg;
    {
        std::string saveDir = g_game_dir + "/savedata";
        mkdir(saveDir.c_str(), 0755); // 已存在则忽略
        dataPathArg = "-datapath=" + saveDir + "/";
    }
    // 调试用：EKI_EXTRA_ARGS="-readencoding=Shift_JIS -startup=boot.tjs" 会把额外参数
    // 追加到 argv，用来验证引擎是否真的解析这些选项（发布前可移除）。
    static std::vector<std::string> extraArgs;
    extraArgs.clear();
    if (const char *extra = getenv("EKI_EXTRA_ARGS"))
    {
        std::string text(extra);
        size_t pos = 0;
        while (pos < text.size())
        {
            size_t next = text.find(' ', pos);
            if (next == std::string::npos) next = text.size();
            if (next > pos) extraArgs.push_back(text.substr(pos, next - pos));
            pos = next + 1;
        }
    }
    std::vector<char *> argvVec;
    argvVec.push_back(const_cast<char *>(arg0.c_str()));
    if (!primaryArchive.empty()) argvVec.push_back(const_cast<char *>(arg1.c_str()));
    argvVec.push_back(const_cast<char *>(readEncodingArg.c_str()));
    argvVec.push_back(const_cast<char *>(dataPathArg.c_str()));
    if (g_log_stream)
    {
        std::fprintf(g_log_stream, "eki-encoding set=%s game=%s\n",
                     g_read_encoding.empty() ? "UTF-8" : g_read_encoding.c_str(), g_game_id.c_str());
        std::fprintf(g_log_stream, "eki-save-dir %s\n", dataPathArg.c_str());
        std::fflush(g_log_stream);
    }
    if (!startupArg.empty())
    {
        argvVec.push_back(const_cast<char *>(startupArg.c_str()));
        if (g_log_stream)
        {
            std::fprintf(g_log_stream, "eki-startup arg=eki_boot.tjs\n");
            std::fflush(g_log_stream);
        }
    }
    else if (g_log_stream)
    {
        std::fprintf(g_log_stream, "eki-startup arg=(none, no eki_boot.tjs)\n");
        std::fflush(g_log_stream);
    }
    for (auto &item : extraArgs) argvVec.push_back(const_cast<char *>(item.c_str()));
    argvVec.push_back(nullptr);
    char **argv = argvVec.data();
    int argc = (int)argvVec.size() - 1;

    stage("log-and-args-ready");
    SDL_SetMainReady(); // 生命周期归绘匣的 SwiftUI 管，不走 SDL_main
    krkrsdl2_set_embedded(1); // 改成按帧驱动，不再无限等事件
    // 关键：引擎初始化时用 getcwd() 当项目目录，iOS 下是 "/"，
    // 不切目录会走到空项目目录并抛 "Use path delimiter '>' or '/'"。
    int chdir_result = chdir(g_game_dir.c_str());

    // 把桥接版本、目录内容和自动路径写进日志，方便确认装的是哪一版、引擎到底看到了什么。
    if (g_log_stream)
    {
        char cwd[1024] = {0};
        (void)getcwd(cwd, sizeof(cwd));
        std::fprintf(g_log_stream, "eki-bridge %s: game=%s\n", EKI_BRIDGE_VERSION, g_game_dir.c_str());
        std::fprintf(g_log_stream, "eki-bridge: chdir=%d cwd=%s\n", chdir_result, cwd);
        DIR *dir = opendir(g_game_dir.c_str());
        int count = 0;
        if (dir)
        {
            struct dirent *entry;
            while ((entry = readdir(dir)) != nullptr && count < 40)
            {
                if (entry->d_name[0] == '.') continue;
                std::fprintf(g_log_stream, "eki-bridge: entry=%s\n", entry->d_name);
                ++count;
            }
            closedir(dir);
        }
        else
        {
            std::fprintf(g_log_stream, "eki-bridge: opendir failed (%d)\n", errno);
        }
        std::fflush(g_log_stream);
    }
    krkrsdl2_set_app_path(g_game_dir.c_str());
    // 把游戏目录和目录里的 .xp3 都登记为自动搜索路径。
    // 只加目录不够：脚本在 data.xp3 里，必须让引擎把归档挂载进 Auto Path Table。
    {
        std::string base = "file://." + g_game_dir + "/";
        auto addPath = [&](const std::string &storageName) {
            try
            {
                tjs_string u16;
                if (!TVPUtf8ToUtf16(u16, storageName)) return;
                TVPAddAutoPath(ttstr(u16));
                if (g_log_stream)
                {
                    std::fprintf(g_log_stream, "eki-bridge: autoPath=%s\n", storageName.c_str());
                    std::fflush(g_log_stream);
                }
            }
            catch (...)
            {
                if (g_log_stream)
                {
                    std::fprintf(g_log_stream, "eki-bridge: autoPath FAILED=%s\n", storageName.c_str());
                    std::fflush(g_log_stream);
                }
            }
        };
        addPath(base); // 散文件（plugin 目录等）
        std::vector<std::string> archives;
        DIR *dir = opendir(g_game_dir.c_str());
        if (dir)
        {
            struct dirent *entry;
            while ((entry = readdir(dir)) != nullptr)
            {
                std::string name = entry->d_name;
                if (name.size() > 4 && (name.compare(name.size() - 4, 4, ".xp3") == 0))
                    archives.push_back(name);
            }
            closedir(dir);
        }
        // 排序保证每次启动顺序一致（patch.xp3 覆盖顺序依赖这一点），并让日志可对比。
        std::sort(archives.begin(), archives.end());
        for (const auto &name : archives)
        {
            std::string archive = base + name;
            archive += static_cast<char>(TVPArchiveDelimiter);
            addPath(archive);
        }
        stage("autopath-done");
    }

    stage("app-path-and-autopath-done");
    krkrsdl2_pre_init_platform();
    krkrsdl2_convert_set_args(argc, argv);
    stage("pre-init-done");

    int init_result = krkrsdl2_init_platform() ? 1 : 0;
    {
        char line[128];
        std::snprintf(line, sizeof(line), "init-platform-returned=%d", init_result);
        stage(line);
    }
    if (init_result)
    {
        g_running = false;
        if (g_log_stream) { std::fprintf(g_log_stream, "eki-init-failed\n"); std::fflush(g_log_stream); }
        return EKI_KRKR_INIT_FAILED;
    }
    g_session_used = true;
    stage("init-platform-done");
    if (krkrsdl2_script_failed())
    {
        // 启动脚本抛过异常：TJS 状态已坏，任何后续 tick（定时器→GC）都会 terminate。
        // 直接判定启动失败，不进入 pump，也不做 TVPSystemUninit。
        stage("startup-script-failed");
        g_running = false;
        g_finished = true;
        return EKI_KRKR_OK;
    }
    if (krkrsdl2_is_terminating())
    {
        // 启动脚本失败/没有窗口时引擎已要求退出。此时绝不能进入 pump：
        // process_events 会先跑定时器→TJS GC，在坏状态上 std::terminate。
        stage("init-terminated");
        krkrsdl2_cleanup(); // 只销毁 Application/窗口，不做 TVPSystemUninit
        stage("init-terminated-cleanup");
        g_running = false;
        g_finished = true;
        return EKI_KRKR_OK;
    }
    g_running = true;
    g_finished = false;
    return EKI_KRKR_OK;
}

extern "C" void eki_hide_engine_frame(void);

static int g_in_pump = 0;

extern "C" int eki_krkr_pump(void)
{
    if (!g_running)
        return 0;
    // 错误框或 UIKit 会在 pump 里再跑主循环，显示回调会嵌套进来。嵌套再进引擎会 SIGSEGV。
    if (g_in_pump)
        return 1;
    if (!g_pump_started)
    {
        g_pump_started = true;
        stage("pump-start");
    }
    g_in_pump = 1;
    int result = 1;
    try
    {
        if (!krkrsdl2_pump_once())
        {
            // 不要在 CADisplayLink 回调里销毁 UIWindow。Swift 会在下一轮主循环调用 cleanup。
            stage("pump-exit ret=0");
            g_running = false;
            result = 0;
        }
    }
    catch (...)
    {
        g_in_pump = 0;
        throw;
    }
    g_in_pump = 0;
    return result;
}

extern "C" void eki_shutdown_for_relaunch(void);
extern "C" void eki_release_krkr_audio(void);
extern void TVPReleaseDirectSound();

extern "C" void eki_krkr_cleanup(void)
{
    if (g_finished) return;
    stage("cleanup-enter");
    eki_hide_engine_frame();
    bool relaunch = true;
    try
    {
        eki_shutdown_for_relaunch();
    }
    catch (...)
    {
        relaunch = false;
        stage("cleanup-relaunch-failed");
    }
    // 脚本停完再拆 FAudio。DirectSound 那层拆了也停不掉正在响的 BGM。
    try { eki_release_krkr_audio(); }
    catch (...)
    {
        relaunch = false;
        stage("cleanup-audio-failed");
    }
    try { TVPReleaseDirectSound(); }
    catch (...) { stage("cleanup-dsound-failed"); }
    krkrsdl2_cleanup();
    stage(relaunch ? "cleanup-relaunch-ready" : "cleanup-relaunch-blocked");
    if (g_log_stream) { std::fclose(g_log_stream); g_log_stream = nullptr; }
    g_running = false;
    g_finished = true;
    g_pump_started = false;
    // 拆干净才允许下一部热启动。拆失败就保持占用，避免带着坏状态再 init。
    if (relaunch) g_session_used = false;
}

extern "C" EkiKrkrStatus eki_krkr_request_quit(void)
{
    if (!g_running)
        return EKI_KRKR_NOT_RUNNING;
    krkrsdl2_request_quit();
    return EKI_KRKR_OK;
}

extern "C" void eki_krkr_set_read_encoding(const char *encoding_utf8)
{
    // 空字符串 / NULL 表示用引擎默认（UTF-8）。目前 TextStream 只认 UTF-8 和 Shift_JIS。
    g_read_encoding = encoding_utf8 ? encoding_utf8 : "";
}

extern "C" const char *eki_krkr_debug_app_path(void)
{
    // 调试用：把引擎实际认为的 app path 打出来，验证存储路径转换是否生效。
    static std::string out;
    ttstr p = TVPGetAppPath();
    std::string utf8;
    if (TVPUtf16ToUtf8(utf8, p.AsStdString())) out = utf8;
    return out.c_str();
}

// ---- 崩溃取证：用 open/write 这类 async-signal-safe 调用写文件，再交给系统默认处理 ----
namespace {
int g_crash_fd = -1;
char g_crash_path[1024];

void eki_crash_handler(int sig, siginfo_t *, void *)
{
    if (g_crash_fd >= 0)
    {
        const char *name = sig == SIGSEGV ? "SIGSEGV" : sig == SIGABRT ? "SIGABRT"
                         : sig == SIGBUS ? "SIGBUS" : sig == SIGILL ? "SIGILL"
                         : sig == SIGFPE ? "SIGFPE" : "SIGNAL";
        char header[256];
        int n = std::snprintf(header, sizeof(header), "\n=== engine crash: %s (%d) ===\n", name, sig);
        (void)write(g_crash_fd, header, (size_t)n);
        void *frames[64];
        int count = backtrace(frames, 64);
        backtrace_symbols_fd(frames, count, g_crash_fd);
        const char *tail = "=== crash end ===\n";
        (void)write(g_crash_fd, tail, std::strlen(tail));
        (void)fsync(g_crash_fd);
    }
    // 恢复默认处理并重新抛出，保留系统崩溃报告
    signal(sig, SIG_DFL);
    raise(sig);
}
} // namespace

extern "C" void eki_krkr_install_crash_handler(const char *dir_utf8)
{
    if (!dir_utf8 || !dir_utf8[0]) return;
    std::snprintf(g_crash_path, sizeof(g_crash_path), "%s/crash.log", dir_utf8);
    g_crash_fd = open(g_crash_path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (g_crash_fd < 0) return;
    struct sigaction action;
    std::memset(&action, 0, sizeof(action));
    action.sa_sigaction = eki_crash_handler;
    action.sa_flags = SA_SIGINFO | SA_RESETHAND;
    sigaction(SIGSEGV, &action, nullptr);
    sigaction(SIGABRT, &action, nullptr);
    sigaction(SIGBUS, &action, nullptr);
    sigaction(SIGILL, &action, nullptr);
    sigaction(SIGFPE, &action, nullptr);
}

extern "C" void eki_krkr_set_game_id(const char *game_id_utf8)
{
    g_game_id = game_id_utf8 ? game_id_utf8 : "";
}

extern "C" void *eki_krkr_engine_window(void)
{
    // 取 SDL 在 iOS 上创建的 UIWindow，供 Swift 侧置前（否则会被绘匣主窗口盖住）。
    SDL_Window *window = krkrsdl2_get_sdl_window();
    if (!window) return nullptr;
    SDL_SysWMinfo info;
    SDL_VERSION(&info.version);
    if (!SDL_GetWindowWMInfo(window, &info)) return nullptr;
#if defined(SDL_VIDEO_DRIVER_UIKIT)
    return info.subsystem == SDL_SYSWM_UIKIT ? info.info.uikit.window : nullptr;
#else
    return nullptr;
#endif
}

extern "C" void eki_krkr_log_window(const char *description)
{
    if (description) stage(description);
}

extern "C" const char *eki_krkr_version(void)
{
    return EKI_BRIDGE_VERSION;
}

extern "C" int eki_krkr_capture_log(const char *dir_utf8)
{
    // 参数是目录；引擎日志会写到 <dir>/engine.log。
    g_log_dir = dir_utf8 ? dir_utf8 : "";
    return 0;
}

extern "C" int eki_krkr_is_running(void)
{
    return g_running ? 1 : 0;
}
