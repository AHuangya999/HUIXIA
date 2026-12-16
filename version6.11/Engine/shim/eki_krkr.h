#ifndef EKI_KRKR_H
#define EKI_KRKR_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 绘匣 ↔ krkrsdl2 的 C 桥接。
// 关键约束：SDL/UIKit 的窗口创建和事件处理必须在主线程，所以引擎不再跑在自己的阻塞循环里，
// 而是由绘匣在主线程按帧调用 eki_krkr_pump()。

typedef enum {
    EKI_KRKR_OK = 0,
    EKI_KRKR_ALREADY_RUNNING = 1,
    EKI_KRKR_NOT_RUNNING = 2,
    EKI_KRKR_BAD_PATH = 3,
    EKI_KRKR_INIT_FAILED = 4,
} EkiKrkrStatus;

// 必须在主线程调用。game_dir_utf8 是「文件」里的游戏根目录（含 data.xp3 / startup.tjs）。
EkiKrkrStatus eki_krkr_start(const char *game_dir_utf8);

// 主线程每帧调用一次。返回 1 表示还在跑，0 表示已退出（内部会做清理）。
int eki_krkr_pump(void);

// 请求退出：下一帧 pump 会返回 0。窗口销毁改由 eki_krkr_cleanup() 在下一轮主循环做。
EkiKrkrStatus eki_krkr_request_quit(void);
void eki_krkr_cleanup(void);

int eki_krkr_is_running(void);

// 脚本读取编码：空/NULL = 引擎默认（UTF-8）；支持 "Shift_JIS"、"UTF-8"。
void eki_krkr_set_read_encoding(const char *encoding_utf8);

// 当前启动的游戏 id，仅用于日志（编码缺失/自动路径排查）。
void eki_krkr_set_game_id(const char *game_id_utf8);

// 桥接层版本（设置页「关于」显示用）。
const char *eki_krkr_version(void);

// 引擎的 SDL UIWindow 指针（置前用），未创建时返回 NULL。
void *eki_krkr_engine_window(void);
void eki_krkr_log_window(const char *description);

// 设置日志目录（引擎日志写到 <dir>/engine.log）。
int eki_krkr_capture_log(const char *dir_utf8);

// 安装崩溃捕获：SIGSEGV/SIGABRT 等会尽量把栈写进 <dir>/crash.log。
void eki_krkr_install_crash_handler(const char *dir_utf8);

#ifdef __cplusplus
}
#endif

#endif
