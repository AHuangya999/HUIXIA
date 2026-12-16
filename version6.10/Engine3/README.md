# 3.x：集成 KrKr2-Next

3.x 从 **version1.5**（1.x 最后一版，稳定壳）长出来，目标是把 [reAAAq/KrKr2-Next](https://github.com/reAAAq/KrKr2-Next) 的架构接到绘匣里，让 KRKR 游戏由现代引擎跑，而不是我们自研的 KAG 子集。

## 它是什么

- 基于 [2468785842/krkr2](https://github.com/2468785842/krkr2) 重构的 Kirikiri2 运行环境，**Flutter + ANGLE**。
- 引擎核心是 C++（`cpp/core`：tjs2、XP3、图形/音频、插件），对外只暴露一层 C ABI：`bridge/engine_api`。
- 渲染：ANGLE EGL 离屏渲染（GLES2），结果通过平台原生纹理共享给 UI——macOS 走 IOSurface，Android 走 SurfaceTexture，iOS 也走 IOSurface。
- 许可：**GPL-3.0**。自用侧载没问题，一旦分发，绘匣整体需要按 GPL-3.0 开源。

## 我们复用什么、改什么、不要什么

| 模块 | 处理 | 原因 |
|---|---|---|
| `cpp/core`（tjs2 / XP3 / 图形 / 音频 / 插件 / movie） | **直接复用** | 纯 C++，与 UI 无关，这是兼容性的核心 |
| `bridge/engine_api`（C ABI：create/open_game/tick/input/frame/iosurface） | **直接复用** | 接口干净，不依赖 Flutter；`engine_set_render_target_iosurface` 在 `__APPLE__` 下可用，iOS 也走 IOSurface |
| `bridge/flutter_engine_bridge/ios`（Swift 插件） | **借鉴，不直接搬** | 里面已有「CVPixelBuffer + IOSurface + 输入坐标映射」的实现细节，可照它写我们的原生 host；但它绑定 FlutterTexture 和 PlatformChannel |
| `apps/flutter_app` | **不要** | 绘匣是原生 SwiftUI，不引入 Flutter 运行时和双 UI 栈 |
| `platforms/apple/macos`、`platforms/android` | **不要** | 平台特定的窗口/输入，我们只要 iOS |
| `vcpkg/`、`vcpkg.json`、`tools/`（构建期工具） | **构建期使用** | 引擎依赖 vcpkg 拉 freetype/libjpeg/onig 等；不进 App |
| `assets/`、`doc/` | **不要** | 示例资源与截图 |

## 接线方式（原生 host，不经过 Flutter）

```
SwiftUI 绘匣
  └─ KRKR2NextHost（Swift，见 host/EngineHost.swift）
       ├─ engine_create / engine_open_game_async / engine_tick
       ├─ CVPixelBuffer(IOSurface) ── engine_set_render_target_iosurface(id,w,h)
       ├─ MTKView 每帧把 IOSurface 当纹理贴出来（零拷贝）
       └─ 触摸/按键 ── engine_send_input
```

关键点：

1. **主线程驱动**：`engine_tick` 由 `CADisplayLink` 在主线程调用，和 2.x 踩过的坑一致。
2. **纹理桥**：用 `CVPixelBufferCreate` 带 `kCVPixelBufferIOSurfacePropertiesKey` 建 BGRA 缓冲，取 `IOSurfaceGetID` 交给引擎；`MTKView` 用 `CVMetalTextureCache` 把同一个 IOSurface 转成 Metal 纹理显示。
3. **输入**：把 SwiftUI 的 `DragGesture`/`TapGesture` 换算成 `engine_input_event_t`（POINTER_DOWN/MOVE/UP、BACK）。
4. **启动是异步的**：`engine_open_game_async` + `engine_get_startup_state` 轮询，失败时把 `engine_drain_startup_logs` 的错误喂到详情页，而不是黑屏。

## 构建步骤（工具脚本）

```bash
bash 工具/拉取KrKr2Next.sh        # 拉仓库到 Engine3/KrKr2-Next（固定 commit）
bash 工具/构建KrKr2Next引擎.sh    # vcpkg + CMake iOS 预设，产出 libengine_api.a
```

产出：`Engine3/out/libengine_api.a` + `bridge/engine_api/include`。之后把这两样和 `Engine3/host` 加进 Xcode 目标（bridging header 引 `engine_api.h`），打开 `EKI_KRKR2NEXT_ENGINE` 开关。

## 风险与现状（必须知道）

- 上游 iOS 状态是「流程打通，正在优化和修复 OpenGL 渲染」，不是稳定版；渲染在 iOS 上仍可能出问题。
- 依赖 ANGLE + vcpkg，首次构建体积大（ANGLE 源码本身很重），对网络和磁盘要求高。
- `engine_get_host_native_view` / `native_window` 主要面向 macOS；iOS 只能走 IOSurface + 自绘。
- GPL-3.0：只做自用可以；一旦分发，绘匣需要整体开源。

## 当前进度（3.2）

- [x] 滤镜调度器主体落地：注册表、清单加载、选择器（扩展名/优先级/依赖拓扑）、环检测、链执行、失败回退、C 接口。
- [x] 16 项单元测试全部通过（`bash 工具/测试滤镜.sh`）。
- [x] 编成 iOS 静态库并合成 XCFramework：`Engine3/out/EkiFilters.xcframework`（模拟器/真机各 89 KB）。
- [x] 已链接进 version3.2 的 App：启动初始化，设置页显示「滤镜框架 1.0.1 已链接」，运行日志确认。
- [ ] 外部插件加载（静态注册 / 沙箱脚本）与用户插件导入 UI。
- [ ] 挂到 KrKr2-Next 的 `TVPXP3ArchiveExtractionFilter`（等引擎库编出来）。

实现说明见 [filters/README.md](filters/README.md)。

## 里程碑

- **3.1**（本版）：基于 1.5 的干净壳 + 模块分析 + 原生 host 骨架 + 拉取/构建脚本（引擎未编译、未接入）。
- **3.2**：在模拟器编出 `libengine_api.a`，用 `engine_read_frame_rgba`（CPU 回读，慢但简单）先跑通黑屏→首帧。
- **3.3**：切到 IOSurface 零拷贝 + Metal 纹理显示，接通触摸。
- **3.4**：书架里 KRKR 游戏改走新引擎，失败自动回退内置播放器；真机签名与性能调优。
