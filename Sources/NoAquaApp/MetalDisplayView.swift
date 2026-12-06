import AppKit
import Metal
import MetalKit
import SwiftUI
import NoAquaCore

public enum DisplayScaleMode: String, CaseIterable, Identifiable {
    case fit = "Fit"
    case oneToOne = "1:1"
    public var id: String { rawValue }
}

private let kMetalShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VertexOut {
    float4 position [[position]];
    float2 texCoord;
};

struct Uniforms {
    float2 scale;
    float2 offset;
};

vertex VertexOut vertex_main(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
    const float2 pos[4] = {
        float2(-1.0, -1.0),
        float2( 1.0, -1.0),
        float2(-1.0,  1.0),
        float2( 1.0,  1.0)
    };
    const float2 uv[4] = {
        float2(0.0, 1.0),
        float2(1.0, 1.0),
        float2(0.0, 0.0),
        float2(1.0, 0.0)
    };
    VertexOut out;
    float2 p = pos[vid] * u.scale + u.offset;
    out.position = float4(p, 0.0, 1.0);
    out.texCoord = uv[vid];
    return out;
}

fragment float4 fragment_main(VertexOut in [[stage_in]],
                              texture2d<float> tex [[texture(0)]],
                              sampler samp [[sampler(0)]]) {
    float4 c = tex.sample(samp, in.texCoord);
    return float4(c.rgb, 1.0);
}
"""

private struct QuadUniforms {
    var scale: SIMD2<Float>
    var offset: SIMD2<Float>
}

public final class MetalDisplayController: ObservableObject {
    public weak var mtkView: NoAquaMTKView?
    private let frameLock = NSLock()
    private var texture: MTLTexture?
    private var texWidth: Int = 0
    private var texHeight: Int = 0
    private var latestBGRA: Data?
    private var device: MTLDevice?

    public var onPointerEvent: ((Int, Int, NADPPointerEventKind, UInt8, Int16, Int16) -> Void)?
    public var onKeyEvent: ((UInt16, UInt32, Bool, UInt8) -> Void)?
    public var onResizeEvent: ((Int, Int) -> Void)?

    public init() {}

    func attachDevice(_ device: MTLDevice) {
        self.device = device
    }

    public func updateFrame(bgra: Data, width: Int, height: Int) {
        guard width > 0, height > 0 else { return }
        let expectedBytes = width * height * 4
        guard bgra.count >= expectedBytes else { return }

        frameLock.lock()
        defer { frameLock.unlock() }

        latestBGRA = bgra
        if let dev = device {
            if texture == nil || texWidth != width || texHeight != height {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                desc.storageMode = .shared
                texture = dev.makeTexture(descriptor: desc)
                texWidth = width
                texHeight = height
            }
            if let tex = texture {
                bgra.withUnsafeBytes { ptr in
                    if let base = ptr.baseAddress {
                        tex.replace(
                            region: MTLRegionMake2D(0, 0, width, height),
                            mipmapLevel: 0,
                            withBytes: base,
                            bytesPerRow: width * 4
                        )
                    }
                }
            }
        }
    }

    public func clearFrame() {
        frameLock.lock()
        texture = nil
        texWidth = 0
        texHeight = 0
        latestBGRA = nil
        frameLock.unlock()
    }

    func currentTexture() -> (MTLTexture?, Int, Int) {
        frameLock.lock()
        defer { frameLock.unlock() }
        return (texture, texWidth, texHeight)
    }

    public func capturePNG(to path: String) -> Bool {
        frameLock.lock()
        let dataCopy = latestBGRA
        let w = texWidth
        let h = texHeight
        frameLock.unlock()

        guard let bgra = dataCopy, w > 0, h > 0 else { return false }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: bgra as CFData),
              let cgImage = CGImage(
                width: w,
                height: h,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else {
            return false
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try pngData.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }
}

public final class NoAquaMTKView: MTKView, MTKViewDelegate {
    let controller: MetalDisplayController
    var scaleMode: DisplayScaleMode = .fit

    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var samplerState: MTLSamplerState?
    private var trackingArea: NSTrackingArea?
    private var resizeDebounceWorkItem: DispatchWorkItem?

    init(controller: MetalDisplayController) {
        self.controller = controller
        let dev = MTLCreateSystemDefaultDevice()
        super.init(frame: .zero, device: dev)
        self.delegate = self
        self.colorPixelFormat = .bgra8Unorm
        self.clearColor = MTLClearColor(red: 0.075, green: 0.080, blue: 0.095, alpha: 1.0)
        self.enableSetNeedsDisplay = false
        self.isPaused = false
        self.preferredFramesPerSecond = 60

        if let dev {
            controller.attachDevice(dev)
            setupMetal(device: dev)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var acceptsFirstResponder: Bool { true }

    private func setupMetal(device: MTLDevice) {
        commandQueue = device.makeCommandQueue()
        guard let library = try? device.makeLibrary(source: kMetalShaderSource, options: nil),
              let vfn = library.makeFunction(name: "vertex_main"),
              let ffn = library.makeFunction(name: "fragment_main") else {
            return
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = colorPixelFormat
        pipelineState = try? device.makeRenderPipelineState(descriptor: desc)

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.sAddressMode = .clampToEdge
        sampDesc.tAddressMode = .clampToEdge
        samplerState = device.makeSamplerState(descriptor: sampDesc)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        resizeDebounceWorkItem?.cancel()
        let w = Int(newSize.width)
        let h = Int(newSize.height)
        guard w >= 320, h >= 240 else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.controller.onResizeEvent?(w, h)
        }
        resizeDebounceWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    public func draw(in view: MTKView) {
        guard let drawable = currentDrawable,
              let rpd = currentRenderPassDescriptor,
              let queue = commandQueue,
              let cmdBuf = queue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        let (tex, tw, th) = controller.currentTexture()
        if let tex, tw > 0, th > 0, let pso = pipelineState, let samp = samplerState {
            let vw = max(1.0, Float(drawableSize.width))
            let vh = max(1.0, Float(drawableSize.height))
            let scale = computeQuadScale(viewW: vw, viewH: vh, texW: Float(tw), texH: Float(th))
            var uniforms = QuadUniforms(scale: scale, offset: SIMD2<Float>(0, 0))

            encoder.setRenderPipelineState(pso)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            encoder.setFragmentTexture(tex, index: 0)
            encoder.setFragmentSamplerState(samp, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    private func computeQuadScale(viewW: Float, viewH: Float, texW: Float, texH: Float) -> SIMD2<Float> {
        switch scaleMode {
        case .fit:
            let viewAspect = viewW / viewH
            let texAspect = texW / texH
            if texAspect > viewAspect {
                return SIMD2<Float>(1.0, viewAspect / texAspect)
            } else {
                return SIMD2<Float>(texAspect / viewAspect, 1.0)
            }
        case .oneToOne:
            let backing = Float(window?.backingScaleFactor ?? 1.0)
            return SIMD2<Float>((texW * backing) / viewW, (texH * backing) / viewH)
        }
    }

    private func sessionCoordinates(for event: NSEvent) -> (Int, Int)? {
        let (_, tw, th) = controller.currentTexture()
        guard tw > 0, th > 0, bounds.width > 0, bounds.height > 0 else { return nil }
        let loc = convert(event.locationInWindow, from: nil)
        let normX = Float(loc.x / bounds.width) * 2.0 - 1.0
        let normY = Float(loc.y / bounds.height) * 2.0 - 1.0

        let scale = computeQuadScale(
            viewW: Float(drawableSize.width),
            viewH: Float(drawableSize.height),
            texW: Float(tw),
            texH: Float(th)
        )
        let u = (normX / scale.x + 1.0) * 0.5
        let v = 1.0 - (normY / scale.y + 1.0) * 0.5
        let sx = max(0, min(tw - 1, Int(u * Float(tw))))
        let sy = max(0, min(th - 1, Int(v * Float(th))))
        return (sx, sy)
    }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .down, 0, 0, 0)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .up, 0, 0, 0)
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .down, 1, 0, 0)
        }
    }

    public override func rightMouseUp(with event: NSEvent) {
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .up, 1, 0, 0)
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .move, 0, 0, 0)
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        if let (x, y) = sessionCoordinates(for: event) {
            controller.onPointerEvent?(x, y, .move, 0, 0, 0)
        }
    }

    public override func scrollWheel(with event: NSEvent) {
        if let (x, y) = sessionCoordinates(for: event) {
            let sx = Int16(max(-120, min(120, Int(event.scrollingDeltaX))))
            let sy = Int16(max(-120, min(120, Int(event.scrollingDeltaY))))
            controller.onPointerEvent?(x, y, .scroll, 0, sx, sy)
        }
    }

    public override func keyDown(with event: NSEvent) {
        let scalar = event.characters?.unicodeScalars.first?.value ?? 0
        controller.onKeyEvent?(event.keyCode, scalar, true, modifiersMask(from: event.modifierFlags))
    }

    public override func keyUp(with event: NSEvent) {
        let scalar = event.characters?.unicodeScalars.first?.value ?? 0
        controller.onKeyEvent?(event.keyCode, scalar, false, modifiersMask(from: event.modifierFlags))
    }

    private func modifiersMask(from flags: NSEvent.ModifierFlags) -> UInt8 {
        var mask: UInt8 = 0
        if flags.contains(.shift) { mask |= 1 << 0 }
        if flags.contains(.control) { mask |= 1 << 1 }
        if flags.contains(.option) { mask |= 1 << 2 }
        if flags.contains(.command) { mask |= 1 << 3 }
        return mask
    }
}

public struct MetalDisplayView: NSViewRepresentable {
    @ObservedObject var controller: MetalDisplayController
    var scaleMode: DisplayScaleMode

    public init(controller: MetalDisplayController, scaleMode: DisplayScaleMode) {
        self.controller = controller
        self.scaleMode = scaleMode
    }

    public func makeNSView(context: Context) -> NoAquaMTKView {
        let view = NoAquaMTKView(controller: controller)
        view.scaleMode = scaleMode
        controller.mtkView = view
        return view
    }

    public func updateNSView(_ nsView: NoAquaMTKView, context: Context) {
        nsView.scaleMode = scaleMode
    }
}
