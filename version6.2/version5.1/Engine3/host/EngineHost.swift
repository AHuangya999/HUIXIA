// KrKr2-Next 原生 host 参考实现（3.x）。
// 这份代码不参与当前编译：等 Engine3/out/libengine_api.a 构建出来后，把它加进 Xcode 目标，
// bridging header 引入 engine_api.h，并打开 EKI_KRKR2NEXT_ENGINE。
//
// 与 2.x 的经验一致：所有 UIKit/Metal 操作都在主线程，用 CADisplayLink 驱动 engine_tick，
// 绝不在后台线程跑阻塞循环。
#if EKI_KRKR2NEXT_ENGINE
import Foundation
import UIKit
import MetalKit
import CoreVideo
import QuartzCore

final class KRKR2NextHost: NSObject, MTKViewDelegate {
    private var engine: OpaquePointer? // engine_handle_t
    private var view: MTKView?
    private var displayLink: CADisplayLink?
    private var pixelBuffer: CVPixelBuffer?
    private var metalTextureCache: CVMetalTextureCache?
    private var currentTexture: MTLTexture?
    private var lastTick = CACurrentMediaTime()
    private var startupTimer: Timer?
    private var isRunning = false

    // MARK: - 生命周期

    /// 在宿主 View 里启动引擎并返回负责显示的画面视图。
    func start(gameDirectory: URL, writable: URL, cache: URL, onError: @escaping (String) -> Void) -> UIView {
        var desc = engine_create_desc_t()
        desc.struct_size = UInt32(MemoryLayout<engine_create_desc_t>.size)
        desc.api_version = ENGINE_API_VERSION
        desc.writable_path_utf8 = strdup(writable.path)
        desc.cache_path_utf8 = strdup(cache.path)
        defer {
            free(UnsafeMutablePointer(mutating: desc.writable_path_utf8))
            free(UnsafeMutablePointer(mutating: desc.cache_path_utf8))
        }

        var handle: OpaquePointer?
        guard engine_create(&desc, &handle) == ENGINE_RESULT_OK, let handle else {
            onError("engine_create 失败")
            return UIView()
        }
        engine = handle

        // 异步打开游戏，避免大包卡主线程；失败原因从 startup logs 里取。
        let status = gameDirectory.path.withCString { path in
            engine_open_game_async(handle, path, nil)
        }
        guard status == ENGINE_RESULT_OK else {
            onError("engine_open_game 失败（\(status.rawValue)）")
            return UIView()
        }
        pollStartup(onError: onError)

        let metalView = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        metalView.delegate = self
        metalView.framebufferOnly = false
        metalView.isOpaque = true
        metalView.enableSetNeedsDisplay = false
        metalView.preferredFramesPerSecond = 60
        view = metalView
        CVMetalTextureCacheCreate(nil, nil, metalView.device!, nil, &metalTextureCache)

        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        return metalView
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        startupTimer?.invalidate()
        startupTimer = nil
        if let engine {
            engine_set_render_target_iosurface(engine, 0, 0, 0)
            engine_destroy(engine)
        }
        engine = nil
        pixelBuffer = nil
        currentTexture = nil
    }

    // MARK: - 启动轮询与日志

    private func pollStartup(onError: @escaping (String) -> Void) {
        startupTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            guard let self, let engine else { timer.invalidate(); return }
            var state: UInt32 = 0
            guard engine_get_startup_state(engine, &state) == ENGINE_RESULT_OK else { return }
            switch state {
            case UInt32(ENGINE_STARTUP_STATE_SUCCEEDED.rawValue):
                timer.invalidate()
                self.isRunning = true
                self.attachRenderSurface()
            case UInt32(ENGINE_STARTUP_STATE_FAILED.rawValue):
                timer.invalidate()
                onError(self.drainLogs())
            default:
                break
            }
        }
    }

    private func drainLogs() -> String {
        guard let engine else { return "启动失败" }
        var buffer = [CChar](repeating: 0, count: 8192)
        var written: UInt32 = 0
        let result = engine_drain_startup_logs(engine, &buffer, UInt32(buffer.count), &written)
        guard result == ENGINE_RESULT_OK, written > 0 else { return "启动失败（无日志）" }
        return String(cString: buffer)
    }

    // MARK: - 渲染：IOSurface 零拷贝

    private func attachRenderSurface() {
        guard let engine, let view else { return }
        let scale = view.contentScaleFactor
        let width = UInt32(max(1, view.bounds.width * scale))
        let height = UInt32(max(1, view.bounds.height * scale))
        engine_set_surface_size(engine, width, height)

        // BGRA + IOSurface：Metal、Flutter、CoreVideo 都能直接共享。
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferCGImageCompatibilityKey as String: true
        ]
        CVPixelBufferCreate(nil, Int(width), Int(height), kCVPixelFormatType_32BGRA,
                            attributes as CFDictionary, &buffer)
        guard let buffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return }
        pixelBuffer = buffer
        let surfaceID = IOSurfaceGetID(surface)
        _ = engine_set_render_target_iosurface(engine, surfaceID, width, height)
    }

    // MARK: - 每帧驱动

    @objc private func tick() {
        guard let engine, isRunning else { return }
        let now = CACurrentMediaTime()
        let deltaMs = UInt32(max(0, min(100, (now - lastTick) * 1000)))
        lastTick = now
        if engine_tick(engine, deltaMs) != ENGINE_RESULT_OK { return }
        var rendered: UInt32 = 0
        if engine_get_frame_rendered_flag(engine, &rendered) == ENGINE_RESULT_OK, rendered != 0 {
            updateTexture()
            view?.draw()
        }
    }

    private func updateTexture() {
        guard let cache = metalTextureCache, let buffer = pixelBuffer else { return }
        var texture: CVMetalTexture?
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        CVMetalTextureCacheCreateTextureFromImage(nil, cache, buffer, nil,
                                                  .bgra8Unorm, width, height, 0, &texture)
        if let texture { currentTexture = CVMetalTextureGetTexture(texture) }
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        guard let engine else { return }
        let scale = view.contentScaleFactor
        engine_set_surface_size(engine, UInt32(size.width), UInt32(size.height))
        attachRenderSurface()
        lastTick = CACurrentMediaTime()
        _ = scale
    }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable, let texture = currentTexture else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].storeAction = .store
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let queue = view.device?.makeCommandQueue(), let buffer = queue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor) else { return }
        // 用一个全屏三角形把 IOSurface 纹理贴出来（着色器略；实际实现见项目里的 Shaders.metal）。
        encoder.setFragmentTexture(texture, index: 0)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.commit()
    }
}

// MARK: - 输入转发

extension KRKR2NextHost {
    func sendPointer(_ type: engine_input_event_type_t, at point: CGPoint, in view: UIView) {
        guard let engine else { return }
        var event = engine_input_event_t()
        event.struct_size = UInt32(MemoryLayout<engine_input_event_t>.size)
        event.type = UInt32(type.rawValue)
        event.timestamp_micros = UInt64(Date().timeIntervalSince1970 * 1_000_000)
        event.x = Double(point.x)
        event.y = Double(point.y)
        event.pointer_id = 0
        _ = engine_send_input(engine, &event)
    }
}
#endif
