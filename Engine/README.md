# 2.x：接入真正的 Kirikiri 引擎

2.x 系列只做一件事：把 krkrsdl2（吉里吉里 SDL2）作为**引擎**接进绘匣，让 KRKR 游戏不再受「只能跑明文 KAG 子集」的限制。

## 为什么需要改动引擎

krkrsdl2 的 iOS 目标是「一个 App 装一个游戏」：它把游戏数据用 `-DEMBED_DATA_PATH` 打进 App 包，游戏根目录来自可执行文件所在目录（`TVPGetAppPath()`）。

绘匣要在一个 App 里装很多游戏，因此需要让引擎从「文件」里的游戏目录启动，而不是从 App 包内启动。这需要一个很小的补丁（见 `patches/0001-app-path-override.patch`）：

- 新增 `krkrsdl2_set_app_path(const char *utf8_path)`；
- `TVPGetAppPath()` 在该值非空时直接返回它。

这样我们的 C 桥接层就能在启动引擎前把游戏目录指过去。

## 构建产物

CMake 里已经有现成的静态库目标：

- `krkrsdl2common`：引擎主体（TJS2 VM、XP3、视频/音频、KAG 插件等）
- `SDL2-static`：iOS 版 SDL2
- `FAudio`、`zlib` 等依赖

iOS 分支会把静态库输出到 `build/out/library/`（见 CMakeLists 的 `CMAKE_ARCHIVE_OUTPUT_DIRECTORY`）。`工具/构建krkr引擎.sh` 会分别构建模拟器和真机两份，并汇总到 `Engine/out/`。

## 嵌入方式

1. 绘匣主 App 保持 SwiftUI；点「用 KRKR 引擎运行」时：
   - 调用 `eki_krkr_run(game_dir)`（`shim/eki_krkr.c`）；
   - 该函数在后台线程里设置游戏目录、准备参数，调用 `krkrsdl2_init_platform()` 和 `krkrsdl2_run_main_loop()`；
   - SDL 会创建自己的 `UIWindow` 覆盖在主界面上（SDL 的 iOS 后端支持在已有 `UIApplicationMain` 里创建窗口）。
2. 绘匣再建一个更高 `windowLevel` 的小窗口，放「返回书架」按钮和运行状态，保证随时能退出。
3. 退出：桥接层请求引擎终止，等主循环返回后清掉 SDL 窗口，重新让绘匣主窗口成为 key window。

## 当前进度（2.2）

- [x] 引擎源码拉取完整（krkrsdl2 + 6 个子模块 + krkrz 的 12 个二级子模块，约 326 MB）。
- [x] 装好 cmake / ninja，模拟器静态库已经编译成功：
  - `Engine/out/sim/libkrkrsdl2common.a`（59 MB）
  - `Engine/out/sim/libSDL2.a`（6.1 MB）
  - `Engine/out/sim/libFAudio.a`（834 KB）
  - `Engine/out/sim/libekikrkr.a`（桥接层，47 KB）
- [x] 三个补丁应用后重新编译，`nm` 能看到 `krkrsdl2_set_app_path` 和 `krkrsdl2_request_quit`。
- [x] 真机（iphoneos）静态库也编译成功：`Engine/out/device/` 下同样四个库，包括 `libekikrkr.a`。
- [x] 合并成 `Engine/out/KRKR.xcframework`（真机 arm64 + 模拟器 arm64 两个切片，带 `eki_krkr.h`），Xcode 可直接添加。
- [ ] 把 XCFramework 链进 App 目标、补框架依赖、点亮引擎窗口。

## 3.5 修复记录（黑屏根因）

引擎此前黑屏，日志里是 `Total 0 file(s) found` + `Fatal Error: Use path delimiter '>' or '/'`。定位到三处：

1. **项目目录是空的**：krkrsdl2 iOS 初始化里，找不到随包数据时会把空字符串当项目目录交给 `TVPSetCurrentDirectory`，直接抛致命错误。补丁 `0004-ios-project-dir.patch` 修正条件。
2. **进程工作目录是 `/`**：引擎用 `getcwd()` 兜底当项目目录，iOS 下是根目录。桥接层启动时 `chdir` 到游戏目录。
3. **游戏路径格式不对**：引擎要 TJS 存储路径（`file://./...`），不是原始文件路径。补丁 `0001` 里用 `TVPNormalizeStorageName` 转换并补尾部分隔符。

修复后引擎能完整初始化并**执行游戏自己的 startup 脚本**（日志里能看到脚本层报错，例如 `Script exception raised`），说明引擎已经真正跑起来了。游戏内的「返回书架」浮层和引擎日志查看也已接好。

## 3.10 修复记录（xp3 挂载）

设备日志显示游戏目录里有 `data.xp3`，但引擎 `Total 0 file(s) found`。原因是只把**文件夹**加进自动路径不够：脚本在归档里，必须把归档本身也登记成自动路径条目。

现在桥接层会扫描游戏目录，把每个 `.xp3` 以 `file://./<游戏目录>/data.xp3>` 的形式加进自动路径（`>` 是 Kirikiri 的归档分隔符），引擎才会在 Auto Path Table 里挂载它。每条登记都会写进日志（成功 `autoPath=`，失败 `autoPath FAILED=`），方便确认。

模拟器上散文件目录已验证：`Total 1 file(s) found` → `Loading startup script` → `Startup script ended`。

## 3.11 修复记录（归档项目目录 + 去掉模态框）

设备日志显示：`data.xp3` 已挂载（2379 个文件），`startup.tjs` 也执行了，但里面 `execStorage("system/Initialize.tjs")` 报找不到——因为项目目录还是「文件夹」，嵌套路径解析不到归档内部。

两个修复：

1. 有 `data.xp3` 时把它作为参数传给引擎，让引擎把项目目录设为 `data.xp3>`（归档内），嵌套路径即可解析。
2. 嵌入模式下不再弹模态错误框（原来脚本异常会弹 `SDL_ShowSimpleMessageBox` 堵死主线程，表现为黑屏卡住、「返回书架」点不动），改为只写日志，界面始终可控。

## 4.2 验证记录（-startup / -readencoding / 桩）

模拟器实测（日志证据）：

| 实验 | 条件 | 结果 |
|---|---|---|
| V1 | CP932 无 BOM 的 `startup.tjs`，默认编码 | `Script exception raised / Cannot convert given narrow string to wide string`（复现游戏 2） |
| V2 | 同上 + `-readencoding=Shift_JIS` | `Loading startup script` → `Startup script ended.`（参数有效，诊断成立） |
| V3 | `-startup=boot.tjs` | 日志变为 `Loading startup script : boot.tjs` 且 `boot ran`（参数有效） |
| V4 | 修正语法的 MenuItem 桩 + `class KAGMenuItem extends MenuItem` | `stub ok: changed`，`Startup script ended.`（桩语法与继承成立） |
| V5 | 设置页读取编码=Shift_JIS（不传环境变量） | `Startup script ended.`（App 内选项生效） |

结论：`-startup` 与 `-readencoding` 都是 krkrsdl2 真实支持的选项，不需要换实现路径；桩方案成立。

手动验证步骤（设备上）：

1. 游戏 1：把 `工具/桩/eki_stub_menu.tjs` 放进游戏目录；在 `startup.tjs` 最前面加 `Scripts.execStorage("eki_stub_menu.tjs");`（需改包或用解压后的目录运行）。预期不再报 `Member "MenuItem" does not exist`，继续观察下一个缺失成员。
2. 游戏 2：把 `patch.xp3` 改名移走先试；再在设置页把「脚本读取编码」改成 `Shift_JIS` 启动。若报错消失，诊断成立。

## 4.3 修复记录（异常退出路径 + 注入 + 按游戏编码）

真机三份日志停在 `Script exception raised` 且只有 pre-init-done，模拟器复现后定位到两层原因：

1. `TVPShowScriptException` 会调用 `Application->MessageDlg(...)`，iOS 上是**阻塞模态框**，导致 `init_platform` 永不返回（卡死、浮层点不动）。补丁 `0005-message-dlg-noop.patch` 在嵌入模式下直接返回。
2. 禁用模态框后流程继续走到 `TVPTerminateSync` → `exit(code)`，会直接杀掉整个 App（进程消失、crash.log 为空）。补丁 `0004` 扩展：嵌入模式下不 exit，只记日志并返回。

修复后的异常路径（模拟器实测）：

```
Script exception raised
eki: TVPTerminateSync skipped in embedded mode
eki-stage +8ms init-platform-returned=0
eki-stage +8ms init-platform-done
eki-stage +27ms pump-start
eki-stage +27ms pump-exit ret=0
eki-stage +27ms cleanup-enter
eki-stage +27ms cleanup-exit
```

另外 4.3 补上了：`eki_boot.tjs` 自动注入（`-startup=eki_boot.tjs`）、按游戏 id 的脚本编码（`eki.readEncoding.<gameId>`）、`eki-encoding` / `eki-startup` 日志、启动脚本异常摘要提示。

## 4.7–4.8 真机日志分析与修复

真机日志（4.6）暴露两个问题：

1. **同一 App 进程内连续启动两个游戏**：桥接日志是游戏 2 的路径，但引擎 `Selected project directory` 是游戏 1 的，`Total 2484 file(s)` 是两次会话残留的并集；随后报 `Cannot convert given narrow string to wide string`，这是脏状态造成的假象，不是编码问题。根因：跳过 `TVPSystemUninit` 后 TJS/存储无法安全重建。
2. **KAG3 废弃 API**：krkrsdl2 默认关闭 `USE_OBSOLETE_FUNCTIONS`，KAG3.32 需要的 `innerSunken`/`showScrollBars` 等属性不存在。补丁 `0008` 重新打开该宏并重编引擎。

修复：4.8 起桥接层限制**一次 App 进程只运行一次引擎**，第二次直接拒绝并写日志 `eki-session stale-refused`，界面提示需要完全重启绘匣。

两个真实游戏在干净进程下的最终阻塞点一致：

```
class BaseConductor extends KAGParser   (system/Conductor.tjs:13)
Member "KAGParser" does not exist
```

`KAGParser` 是 KAG3 的 `kagparser.dll` 原生插件，krkrsdl2 没有实现；需要移植（来源项目 GPL，自用可接受，分发需开源）。

## 踩过的坑

- 本机 CMake 是 4.x，模块里 `cmake_minimum_required` 较旧，配置时要加 `-DCMAKE_POLICY_VERSION_MINIMUM=3.5`。
- freetype 自带的 gzip 代码在 iOS 上编不过：`zconf.h` 用 `TARGET_OS_MAC` 判断，而 iOS 上该宏也是 1，导致 `Byte` 没被 typedef。补丁 0003 已修。
- `TVPUtf8ToUtf16` 的第二参是 `tjs_string&` 而不是 `ttstr&`，补丁 0001 已按真实签名写。

## 里程碑

- **2.1**：引擎源码接入、补丁、C 桥接层、构建脚本；App 侧留好开关（默认关闭，不影响现有功能）。
- **2.2**：静态库链接进 Xcode 工程，模拟器里用 `data/startup.tjs` 示例跑通「黑屏→引擎窗口」。
- **2.3**：真机签名、退出流程、横竖屏、触摸坐标、音频会话。
- **2.4**：书架里 KRKR 游戏从「子集播放器」切换到「真实引擎」，失败时回退。

## 许可

- krkrsdl2：MIT（见仓库 LICENSE）。
- 其子模块（SDL2、zlib、FAudio、kirikiri 核心）各自许可不同，kirikiri 核心是 W.Dee 的授权条款，分发时需保留版权声明。
- 本目录只放补丁、桥接代码和构建脚本，不复制引擎源码；源码通过 `工具/构建krkr引擎.sh` 拉取到 `Engine/krkrsdl2/`（不进入版本快照）。
