# 绘匣（Eki）项目交接文档

> 给接手者/AI：先读这一份，再动代码。工作目录 `/Users/ahuangya_/Desktop/AHY/DeepSeek harness/galgame`（路径含空格，命令行请加引号）。

## 1. 项目是什么

iPad 上的 Galgame 播放器「绘匣」：

- **SwiftUI 外壳**：书架、导入（文件 App 的「绘匣/游戏库/安装包」与「已解压」）、封面（VNDB）、游玩时长、设置。
- **EkiCore**（本地 Swift Package）：ZIP/7z/SAR/NSA/XP3 解包、KAG 子集与 ONS 脚本解释器、书签等。
- **两条运行通道**：
  - **通道 A（稳定）**：自研 SwiftUI 播放器 + ScenarioEngine，只读明文 KAG 子集/ONS。就是 version1.x 的能力。
  - **通道 B（开发中）**：真引擎 **krkrsdl2**（C++ 静态库 + SDL），通过 `Engine/shim/eki_krkr.{h,cpp}` 桥接。用于跑商业模式 XP3 游戏。
- 平台：iOS 17+，设备族 iPad，Xcode 26.2，Swift 5 模式。

## 2. 版本策略（非常重要）

- 每个改动都单独建目录：`versionX.Y`。**用户明确要求：保留所有版本，永不删除。**
- 当前完整目录：`version1.0`–`version1.5`、`version2.1`–`version2.5`、`version3.2`–`version3.11`、`version4.1`–`version4.15`。
  - 注意：`version3.1` 曾被旧规则删除，不必找回；以后不要再删。
- **最新工作版：`version4.15`**。所有新开发在最新目录里做，做完复制成下一个 `version4.16`。
- 版本号有三处硬编码，必须同时改（否则「关于」显示旧号）：
  1. `Eki.xcodeproj/project.pbxproj` → `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`（两处 build config 都要）；
  2. `Engine/shim/eki_krkr.cpp` → `#define EKI_BRIDGE_VERSION`；
  3. 目录名本身。
- 根目录下没有 `Eki/` 工程（曾被清理）；工程在 `version4.15/` 里。`version4.15/Engine` 是指向根 `Engine/` 的**符号链接**，所以引擎源码/产物是全版本共享的。

## 3. 目录结构

```
galgame/
├── Engine/                     # krkrsdl2 源码 + 补丁 + 构建产物（全版本共享）
│   ├── krkrsdl2/               # 引擎源码（约 326MB，gitignored）
│   ├── patches/                # 0001..0009 补丁（构建时必须按序应用）
│   ├── shim/                   # eki_krkr.{h,cpp} 桥接层
│   ├── build-sim/ build-device/  # CMake 构建目录
│   └── out/                    # sim/device/combine 静态库 + KRKR.xcframework
├── Engine3/                    # KrKr2-Next（Flutter+ANGLE）分析与 host 骨架；未使用
├── version1.x                  # 稳定外壳（无真引擎）
├── version2.x                  # krkrsdl2 早期尝试（引擎默认关闭）
├── version3.x                  # 滤镜框架（3.2）+ 真引擎接入 + 日志/崩溃取证
├── version4.x                  # 当前主线：修 KRKR 内容（KAGParser/字体/窗口…）
└── 绘匣-源码/、绘匣-源码.zip     # 旧导出，已过时，不要用
```

## 4. 通道 B 当前状态（核心）

### 已经跑通

- XP3 挂载（`data.xp3`/`patch.xp3`，含 zlib 索引）、`startup.tjs` 执行。
- KAG 3.32 初始化：`KAG : 3.32 stable rev. 2`、`Startup script ended.`。
- `KAGParser` 原生类：已从 KrKr2-Next 移植（GPL-3.0），文件在 `Engine/krkrsdl2/src/core/base/sdl2/KAGParser.{h,cpp}`，已在 `TVPInitScriptEngine` 注册。
- `MenuItem`/`menu` 桩：桥接层启动时**自动写入**游戏目录 `eki_stub_menu.tjs` + `eki_boot.tjs`（纯 ASCII），并用 `-startup=eki_boot.tjs` 注入。
- 字体：iOS 上用 CoreText 注册系统 CJK 字体进 FreeType（`SDLPApplication.cpp` 的 `TVPGetAllFontList`/`eki_register_ios_fonts`），并剥离 KAG 的 `$s` 字体风格后缀（`FreeTypeFontRasterizer.cpp`）。
- 插件兼容：`Plugins.link` 在嵌入模式下对 `wuvorbis.dll` 等 Windows 插件“假成功”并记 `eki-plugin-stub`。
- 多窗口：iOS SDL 只允许一个窗口，次级 TJS Window 复用主窗口（`SDLPApplication.cpp` 的 `TVPWindowWindow` 里 `reused_window`）。
- 崩溃防护：脚本异常后不进入 pump、跳过 `TVPSystemUninit`（补丁 0006/0007），避免 TJS Shutdown 的 `std::terminate`。
- 日志：`engine.log` / `engine.prev.log` / `crash.log` 写在 **Documents/EngineLogs**，文件 App 可见（我的 iPad → 绘匣 → EngineLogs）。
- 同进程限制：一次 App 进程只允许启动一次引擎，第二次拒绝（`eki-session stale-refused`），界面提示重启 App。

### 当前唯一阻塞：游戏画面不上屏

模拟器实测：引擎逻辑在跑、`title.ks` 已执行到 `[s]`（等待点击），但截图仍是书架。

已做但未验证成功的尝试：

1. `SDL_ShowWindow` / `SDL_RaiseWindow` / 全屏；
2. `eki_krkr_engine_window()` 返回 SDL 的 `UIWindow*`，Swift 侧 `windowLevel = .normal + 1`、`makeKeyAndVisible`；
3. **4.15 新增**：iOS 13+ scene 关联——若 `window.windowScene == nil`，赋活跃 `UIWindowScene`，`frame` 对齐 scene bounds，并打印 `EKI engine window: scene=... level=... hidden=...`。

**下一步排查顺序（接手者照做）：**

1. 把窗口信息同时写进 `engine.log`（不要只 NSLog，unified log 有时抓不到）。确认 `scene=` 是否仍为 nil、`level`、`hidden`、`rootViewController` 类名。
2. 若 `eki_krkr_engine_window()` 为 null：用 `connectedScenes → UIWindowScene.windows` 遍历，按 `rootViewController` 类名含 `SDL_uikitviewcontroller` 或 `view` 含 `SDL_uikitview` 识别。
3. 加 present 计数：在 `Engine/krkrsdl2/src/core/sdl2/SDLApplication.cpp` 搜 `SDL_RenderPresent`、`SDL_GL_SwapWindow`，每 60 帧打 `eki-present n=`。若 present 不增长，是渲染后端没提交（不是窗口层级问题）。
4. 若 scene/level/present 都正常仍不上屏，按概率查：
   - 没有走 `SDL_RunApp`，UIKit 生命周期不完整（窗口能建但 surface 未 attach）；
   - `rootViewController.view.bounds` 为 0；
   - 软件 surface 路径未 `SDL_UpdateWindowSurface`；
   - KREngine 的 `CADisplayLink` 与 SDL 主循环抢主线程；
   - SwiftUI 主窗口在同 scene 内层级高于 SDL（可临时把主窗口 `alpha=0` 验证，不要 `isHidden`）。
5. 验收标准：`xcrun simctl io booted screenshot /tmp/check.png` 出现游戏标题画面（不是书架）。

### 其他已知问题

- 游戏 2「同居恋人洛丽塔」在模拟器里也能过 KAGParser；两者同样卡在上屏。
- `Engine3/`（KrKr2-Next）只是分析与 Swift host 骨架，未编译、未接线。
- version3.2 的滤镜框架（`Engine3/filters`）已编成静态库但**未接入 XP3 读取链路**；设计文档在 `Engine3/4.x-KRKR修复方案.md` / `version3.1/Engine3/插件调度设计.md`。
- 授权：krkrsdl2 为 MIT；移植的 KAGParser 来自 KrKr2-Next（GPL-3.0）。**自用可以，分发需整体 GPL-3.0 开源。**

## 5. 构建与测试

### Xcode 构建

```bash
cd "version4.15"
xcodebuild -project Eki.xcodeproj -scheme Eki \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
  -derivedDataPath /tmp/v415 -packageCachePath /tmp/spm-cache build
# 真机（未签名验证）：
xcodebuild -project Eki.xcodeproj -scheme Eki -destination 'generic/platform=iOS' \
  -derivedDataPath /tmp/v415-dev -packageCachePath /tmp/spm-cache CODE_SIGNING_ALLOWED=NO build
```

注意：如果 Xcode 报 SwiftPM 缓存无权限，`-packageCachePath /tmp/spm-cache` 或给足沙盒权限。

### 重建引擎库（改了 C++ 后必须做）

```bash
export PATH="/opt/homebrew/bin:$PATH"
cmake --build Engine/build-sim --target krkrsdl2common -j 8
cmake --build Engine/build-device --target krkrsdl2common -j 8
cp Engine/build-sim/out/library/*.a Engine/out/sim/
cp Engine/build-device/out/library/*.a Engine/out/device/
libtool -static -o Engine/out/combine/sim/libKRKR.a \
  Engine/out/sim/libkrkrsdl2common.a Engine/out/sim/libSDL2.a \
  Engine/out/sim/libFAudio.a Engine/out/sim/libekikrkr.a
libtool -static -o Engine/out/combine/device/libKRKR.a \
  Engine/out/device/libkrkrsdl2common.a Engine/out/device/libSDL2.a \
  Engine/out/device/libFAudio.a Engine/out/device/libekikrkr.a
rm -rf Engine/out/KRKR.xcframework
xcodebuild -create-xcframework \
  -library Engine/out/combine/device/libKRKR.a -headers Engine/out/headers \
  -library Engine/out/combine/sim/libKRKR.a -headers Engine/out/headers \
  -output Engine/out/KRKR.xcframework
```

改了 `Engine/shim` 后还要重编桥接层（两条 clang++ 命令见历史，或参考 `工具/` 脚本），并更新 `Engine/out/headers/eki_krkr.h`；**改完桥接层一定要同时更新 sim 和 device 两个 slice**，否则真机构建会报 `Undefined symbol: _eki_krkr_*`。

### 补丁（Engine/patches，按序应用）

- 0001 app path 规范化（`file://./`）
- 0002 嵌入模式（按帧 pump、不阻塞、不弹模态）
- 0003 freetype gzip iOS 编译修复
- 0004 项目目录修复 + `TVPTerminateSync` 嵌入模式不 exit
- 0005 `MessageDlg` 嵌入模式 no-op
- 0006 `process_events` 跳过 `TVPSystemUninit`
- 0007 脚本异常标记 + KAGParser 注册（`ScriptMgnIntf.cpp`）
- 0008 KAGParser/插件兼容（CMake 源列表、`PluginImpl.cpp`）
- 0009-kagparser-files/（KAGParser.h/cpp 新文件，构建脚本需拷贝）

### 模拟器测试

- 模拟器 UDID：`9BC57B08-DCA2-4565-9B30-50EE8C772300`（iPad Pro 13-inch M5）。
- 测试游戏在 App 沙盒 `Documents/游戏库/已解压/`（彼女、甘い彼女；同居恋人洛丽塔）。
- 调试入口（DEBUG）：
  - `SIMCTL_CHILD_EKI_SMOKE_GAME=<游戏根目录>`：App 启动即用真引擎跑该游戏；
  - `SIMCTL_CHILD_EKI_READ_ENCODING=Shift_JIS`：强制脚本读取编码；
  - `SIMCTL_CHILD_EKI_EXTRA_ARGS="-startup=xxx.tjs"`：追加引擎参数（实验）。
- 日志：`xcrun simctl get_app_container booted app.eki.galgame data` 下的 `Documents/EngineLogs/`。
- 一次 App 进程只能跑一次引擎；测试第二个游戏前要 `simctl terminate` 重开。

## 6. 给接手者的建议顺序

1. 先按第 4 节「当前唯一阻塞」把**画面呈现**打通（以截图出现标题画面为验收）。
2. 画面出来后：接输入（点击/滑动）、退出浮层、存档、横竖屏、真机签名。
3. 再把「一次进程一次引擎」限制解除（需要干净的 `TVPSystemUninit` 或进程重启方案）。
4. 之后再考虑加密 XP3 的滤镜接线（3.2 已有框架）与 KrKr2-Next 路线。
5. 每次改动：新版本目录 + 三处版本号 + 保留旧版本。

## 7. 快捷键/口径约定

- 用户中文交流；代码/路径/接口名英文。
- 回答要如实报告“做到了/没做到”，不把未验证的说成已验证。
- 不要给商业游戏密钥/DRM 规避步骤；只做用户合法持有资源的兼容性工作。
