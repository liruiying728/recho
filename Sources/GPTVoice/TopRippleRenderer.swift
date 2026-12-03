import AppKit
import CoreVideo
import MetalKit
import QuartzCore

/// Owns only the latest in-memory screen frame. No image or sample is written to disk.
/// The same pipeline is used by the live transparent window and the synthetic-image checks.
final class TopRippleRenderer: NSObject, MTKViewDelegate {
    private struct Uniforms {
        var viewport: SIMD2<Float>
        var time: Float
        var level: Float
        var hasImage: Float
        var reduceMotion: Float
        var reduceTransparency: Float
        var pointer: SIMD4<Float>
        var pointerTrail0: SIMD4<Float>
        var pointerTrail1: SIMD4<Float>
        var pointerTrail2: SIMD4<Float>
        var pointerGeometry: SIMD4<Float>
    }

    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let emptyTexture: MTLTexture
    private var textureCache: CVMetalTextureCache?
    private let lock = NSLock()
    private var latestFrame: CVPixelBuffer?
    private var previewTexture: MTLTexture?
    private var inputLevel: Float = 0
    private var recording = false
    private var reduceMotion = false
    private var reduceTransparency = false
    private var motion = RippleMotionResponse()
    private var pointer = RipplePointerState()
    private var receivedFrames = 0
    private var submittedDraws = 0
    private var completedDraws = 0
    private var screenDraws = 0
    private var lastGPUError: String?

    /// Counters only. Never exposes captured pixels or another application's content.
    func diagnosticSnapshot() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        var result: [String: Any] = ["receivedFrames": receivedFrames, "submittedDraws": submittedDraws,
                                   "completedDraws": completedDraws, "screenDraws": screenDraws,
                                   "hasScreenFrame": latestFrame != nil]
        if let lastGPUError { result["gpuError"] = lastGPUError }
        return result
    }

    init(device: MTLDevice) throws {
        self.device = device
        guard let queue = device.makeCommandQueue() else { throw RenderError.unavailable }
        commandQueue = queue
        let library = try device.makeLibrary(source: Self.shader, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "rippleVertex")
        descriptor.fragmentFunction = library.makeFunction(name: "rippleFragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                        width: 1, height: 1, mipmapped: false)
        textureDescriptor.storageMode = .shared
        textureDescriptor.usage = .shaderRead
        guard let empty = device.makeTexture(descriptor: textureDescriptor) else { throw RenderError.unavailable }
        var zero: UInt32 = 0
        empty.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 4)
        emptyTexture = empty
        super.init()
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache) == kCVReturnSuccess else {
            throw RenderError.unavailable
        }
    }

    func setFrame(_ frame: CVPixelBuffer?) {
        lock.lock()
        latestFrame = frame
        if frame != nil { receivedFrames += 1 }
        lock.unlock()
    }

    func setLevel(_ level: Float) {
        lock.lock()
        inputLevel = level.isFinite ? min(1, max(0, level)) : 0
        lock.unlock()
    }

    func setPointer(position: CGPoint?, at time: CFTimeInterval) {
        lock.lock()
        pointer.update(position: position, at: time)
        lock.unlock()
    }

    func pointerSnapshot(at time: CFTimeInterval) -> RipplePointerSnapshot {
        lock.lock(); defer { lock.unlock() }
        return pointer.snapshot(at: time)
    }

    func configure(recording: Bool, reduceMotion: Bool, reduceTransparency: Bool) {
        lock.lock()
        if recording != self.recording {
            motion = RippleMotionResponse()
            pointer.reset()
        }
        self.recording = recording
        self.reduceMotion = reduceMotion
        self.reduceTransparency = reduceTransparency
        if reduceMotion || reduceTransparency { latestFrame = nil; pointer.reset() }
        lock.unlock()
    }

    func setPreviewImage(_ image: CGImage?) throws {
        let texture = try image.map {
            // AppKit may return extended-range or grayscale CGImages that MTKTextureLoader
            // cannot decode. Normalize the synthetic fixture to the live stream's BGRA format.
            let width = $0.width, height = $0.height
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: width, height: height, mipmapped: false)
            descriptor.storageMode = .shared
            descriptor.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: descriptor),
                  let context = CGContext(data: nil, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { throw RenderError.unavailable }
            context.draw($0, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let pixels = context.data else { throw RenderError.unavailable }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: pixels, bytesPerRow: width * 4)
            return texture
        }
        lock.lock()
        previewTexture = texture
        latestFrame = nil
        lock.unlock()
    }

    func clear() {
        lock.lock()
        latestFrame = nil
        pointer.reset()
        lock.unlock()
        if let textureCache { CVMetalTextureCacheFlush(textureCache, 0) }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let pass = view.currentRenderPassDescriptor,
              let command = commandQueue.makeCommandBuffer() else { return }
        lock.lock()
        let frame = latestFrame
        let preview = previewTexture
        let now = CACurrentMediaTime()
        motion.advance(inputLevel: recording ? inputLevel : 0, at: now)
        let level = motion.level
        let phase = motion.phase
        let reduced = reduceMotion
        let opaque = reduceTransparency
        let pointerSnapshot = pointer.snapshot(at: now)
        lock.unlock()
        var frameReference: CVMetalTexture?
        var frameTexture: MTLTexture?
        if !reduced && !opaque, let frame, let textureCache {
            let result = CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, frame,
                nil, .bgra8Unorm, CVPixelBufferGetWidth(frame), CVPixelBufferGetHeight(frame), 0, &frameReference)
            if result == kCVReturnSuccess, let frameReference {
                frameTexture = CVMetalTextureGetTexture(frameReference)
            }
        }
        let texture = (reduced || opaque) ? nil : (preview ?? frameTexture)
        lock.lock()
        submittedDraws += 1
        if frameTexture != nil && !reduced && !opaque { screenDraws += 1 }
        lock.unlock()
        encode(command: command, pass: pass, texture: texture,
               size: view.bounds.size, time: phase, level: level,
               reduceMotion: reduced, reduceTransparency: opaque, pointer: pointerSnapshot)
        // Keep the IOSurface and its Metal wrapper alive until this command has finished using them.
        command.addCompletedHandler { [weak self] completed in
            if let self {
                self.lock.lock()
                if completed.status == .completed { self.completedDraws += 1 }
                if let error = completed.error as NSError? { self.lastGPUError = "\(error.domain):\(error.code)" }
                self.lock.unlock()
            }
            withExtendedLifetime(frame) {}
            withExtendedLifetime(frameReference) {}
        }
        command.present(drawable)
        command.commit()
    }

    private func encode(command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, texture: MTLTexture?,
                        size: CGSize, time: Float, level: Float,
                        reduceMotion: Bool, reduceTransparency: Bool,
                        pointer: RipplePointerSnapshot = .inactive) {
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        func packed(_ spot: RipplePointerSpot?) -> SIMD4<Float> {
            guard let spot, spot.position.x.isFinite, spot.position.y.isFinite, spot.strength.isFinite else { return .zero }
            let x = Float(spot.position.x), y = Float(spot.position.y)
            guard x.isFinite, y.isFinite else { return .zero }
            return SIMD4(x, y, min(1, max(0, spot.strength)), 0)
        }
        let trails = Array(pointer.trails.prefix(3))
        var uniforms = Uniforms(viewport: SIMD2(Float(size.width), Float(size.height)),
                                time: (reduceMotion || reduceTransparency) ? 0 : time,
                                level: min(1, max(0, level)), hasImage: texture == nil ? 0 : 1,
                                reduceMotion: reduceMotion ? 1 : 0,
                                reduceTransparency: reduceTransparency ? 1 : 0,
                                pointer: packed(pointer.current),
                                pointerTrail0: packed(trails.indices.contains(0) ? trails[0] : nil),
                                pointerTrail1: packed(trails.indices.contains(1) ? trails[1] : nil),
                                pointerTrail2: packed(trails.indices.contains(2) ? trails[2] : nil),
                                pointerGeometry: SIMD4(Float(RipplePointerState.coreRadius),
                                                       Float(RipplePointerState.featherRadius), 104, 1.2))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setFragmentTexture(texture ?? emptyTexture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Uses an explicitly supplied synthetic image only; never starts screen capture or opens a window.
    static func renderPreview(background: CGImage?, size: CGSize, time: Float, level: Float,
                              reduceMotion: Bool = false, reduceTransparency: Bool = false,
                              pointer: RipplePointerSnapshot = .inactive) throws -> CGImage {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderError.unavailable }
        let renderer = try TopRippleRenderer(device: device)
        try renderer.setPreviewImage(background)
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.renderTarget, .shaderRead]
        guard let target = device.makeTexture(descriptor: descriptor),
              let command = renderer.commandQueue.makeCommandBuffer() else { throw RenderError.unavailable }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        renderer.encode(command: command, pass: pass,
                        texture: (reduceMotion || reduceTransparency) ? nil : renderer.previewTexture,
                        size: size, time: time, level: RippleMotionResponse.target(for: level),
                        reduceMotion: reduceMotion, reduceTransparency: reduceTransparency, pointer: pointer)
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { throw RenderError.unavailable }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        target.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
                                      .union(.byteOrder32Little),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw RenderError.unavailable }
        return image
    }

    enum RenderError: Error { case unavailable }

    private static let shader = #"""
    #include <metal_stdlib>
    using namespace metal;
    struct RippleVertex { float4 position [[position]]; float2 uv; };
    struct RippleUniforms {
        float2 viewport;
        float time;
        float level;
        float hasImage;
        float reduceMotion;
        float reduceTransparency;
        float4 pointer;
        float4 pointerTrail0;
        float4 pointerTrail1;
        float4 pointerTrail2;
        float4 pointerGeometry;
    };
    float pointerHole(float2 point, float4 spot, float4 geometry) {
        return spot.z * (1.0 - smoothstep(geometry.x, geometry.y, distance(point, spot.xy)));
    }
    float2 pointerDisturbance(float2 point, float4 spot, float4 geometry, float time) {
        float2 delta = point - spot.xy;
        float radius = length(delta);
        float edge = smoothstep(geometry.x, geometry.x + 12.0, radius)
                   * (1.0 - smoothstep(geometry.y, geometry.z, radius)) * spot.z;
        return delta / max(1.0, radius) * sin(radius * 0.15 - time * 2.0) * geometry.w * edge;
    }
    vertex RippleVertex rippleVertex(uint id [[vertex_id]]) {
        float2 positions[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
        RippleVertex out;
        out.position = float4(positions[id], 0, 1);
        out.uv = float2((positions[id].x + 1) * 0.5, (1 - positions[id].y) * 0.5);
        return out;
    }
    fragment float4 rippleFragment(RippleVertex in [[stage_in]],
                                   constant RippleUniforms &u [[buffer(0)]],
                                   texture2d<float> screen [[texture(0)]]) {
        constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        float x = in.uv.x * u.viewport.x;
        float y = in.uv.y * u.viewport.y;
        float t = u.time;
        bool simplified = u.reduceMotion > 0.5 || u.reduceTransparency > 0.5;
        // The captured background is the entire effect: no colored ridge, halo,
        // startup light crest, or replacement white line.
        if (u.hasImage < 0.5 || simplified) { return float4(0.0); }
        float2 point = float2(x, y);
        float protection = max(max(pointerHole(point, u.pointer, u.pointerGeometry),
                                   pointerHole(point, u.pointerTrail0, u.pointerGeometry)),
                               max(pointerHole(point, u.pointerTrail1, u.pointerGeometry),
                                   pointerHole(point, u.pointerTrail2, u.pointerGeometry)));
        // Return transparent pixels, not an undisplaced screen copy: hit-tested
        // native UI under the actual pointer must be the pixels the user sees.
        if (protection >= 0.999999) { return float4(0.0); }
        // Keep the settled surface unchanged, while speaking can reach 1.5x
        // horizontal and 2x vertical displacement at full response.
        float2 power = float2(0.008 + u.level * 1.492,
                              0.008 + u.level * 1.992);
        float slow = sin(x * 0.008 + t * 1.4);
        float crossing = sin(x * 0.014 - t * 1.9 + 1.1);
        float ripplePhase = y * 0.125 - t * 3.6 + sin(x * 0.009 + t * 0.7) * 1.7;
        float envelope = exp(-y / 48.0) * (1.0 - smoothstep(u.viewport.y * 0.55, u.viewport.y * 0.92, y));
        float2 displacement = float2(cos(ripplePhase) * 3.5 + crossing * 1.6,
                                     sin(ripplePhase) * 11.0 + slow * 3.0) * power * envelope;
        float2 disturbance = pointerDisturbance(point, u.pointer, u.pointerGeometry, t)
                           + pointerDisturbance(point, u.pointerTrail0, u.pointerGeometry, t)
                           + pointerDisturbance(point, u.pointerTrail1, u.pointerGeometry, t)
                           + pointerDisturbance(point, u.pointerTrail2, u.pointerGeometry, t);
        disturbance *= u.pointerGeometry.w / max(u.pointerGeometry.w, length(disturbance));
        displacement += disturbance * envelope;
        // Ease each axis to rest before its sampling boundary. Larger waves
        // must not repeatedly sample the first/last row and make edge streaks.
        displacement.x *= smoothstep(0.0, 12.0, x) * smoothstep(0.0, 12.0, u.viewport.x - x);
        displacement.y *= smoothstep(0.0, 24.0, y) * smoothstep(0.0, 24.0, u.viewport.y - y);
        float2 uv = clamp(in.uv + displacement / max(u.viewport, float2(1.0)), float2(0.0), float2(1.0));
        float3 color = screen.sample(linearSampler, uv).rgb;
        float alpha = 1.0 - smoothstep(u.viewport.y * 0.48, u.viewport.y * 0.94, y);
        alpha *= 1.0 - protection;
        return float4(color * alpha, alpha);
    }
    """#
}


/// A visual response only: the microphone and the stored audio are unchanged.
/// Integrating phase avoids sudden jumps when the speaking volume changes.
struct RippleMotionResponse {
    private(set) var level: Float = 0
    private(set) var phase: Float = 0
    private var previousTime: CFTimeInterval?

    static func target(for input: Float) -> Float {
        guard input.isFinite else { return 0 }
        // Normal speech reaches the full visual range near -18 dB average
        // input instead of the previous -11 dB. This never changes audio gain.
        let value = min(1, max(0, (input - 0.12) / 0.52))
        return value * value * (3 - 2 * value)
    }

    mutating func advance(inputLevel: Float, at time: CFTimeInterval) {
        let elapsed = previousTime.map { min(0.1, max(0, time - $0)) } ?? 1.0 / 30.0
        previousTime = time
        let wanted = Self.target(for: inputLevel)
        let response: Float = wanted > level ? 0.08 : 0.32
        level += (wanted - level) * (1 - exp(-Float(elapsed) / response))
        phase += Float(elapsed) * (0.10 + 0.90 * level)
    }
}
