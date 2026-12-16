/* ONScripter 启动接口（绘匣 6.19）。
 * 游戏目录、存档目录、字体和编码由书架传入。脚本结束或返回书架时回到调用方，不退出进程。
 */
#pragma once

#ifdef __cplusplus
extern "C" {
#endif

/* 0 正常结束（脚本走完或返回书架）
 * 1 没有游戏目录
 * 2 找不到脚本
 * 3 窗口没有起来
 * 4 上一部还在跑
 * 5 脚本出错，已经退出
 */
int eki_ons_start(const char *root, const char *save_dir, const char *font_file, const char *encoding);
void eki_ons_request_quit(void);
/* 上一部留下的窗口。返回书架后下一轮主循环再拆，避免拆在点击回调里。 */
void eki_ons_release_window(void);
/* 游戏进行中的导航。1 自动  2 快进  3 菜单  4 回想 */
void eki_ons_command(int command);
/* 0 普通  1 快进中  2 自动播放中 */
int eki_ons_mode(void);
const char *eki_ons_version(void);

#ifdef __cplusplus
}
#endif
