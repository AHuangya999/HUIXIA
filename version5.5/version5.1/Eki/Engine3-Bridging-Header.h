// 滤镜框架的 C 接口（Engine3/filters）。
#import "eki_filters.h"
#import "eki_krkr.h"
#import "eki_ons.h"

// 真机 xcframework 头曾漏掉这个声明，SourceKit 按 iphoneos 头文件索引时会报找不到。
void eki_krkr_log_window(const char *description);
void eki_krkr_cleanup(void);
// 引擎刚画完的一帧。指针只维持到下一次 eki_krkr_pump()。
const uint8_t *eki_engine_frame_bgra(int *width, int *height, int *pitch, int *generation);
// 存档确认框在引擎的模态循环里绘制。这个回调把刚画完的一帧贴到画面上。
void eki_set_frame_flush_block(void (^ _Nullable block)(void));

// SDL 静态库里的窗口仍可能走 initWithFrame:。启动引擎前装上这个钩子，
// 让它在创建当下就挂到当前 UIWindowScene。
void eki_install_sdl_window_scene_hook(void);
