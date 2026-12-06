import Foundation
import Network
import CoreGraphics
import CoreText

public final class DemoClient {
    private let host: String
    private let port: UInt16
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "dev.noaqua.demo-client")
    private var timer: DispatchSourceTimer?
    private var parser = NADPStreamParser(expectStreamHeader: false)
    private var isStopped = false

    private var width: Int = 1280
    private var height: Int = 800
    private var cursorX: Int = 640
    private var cursorY: Int = 400
    private var clickCount: Int = 0
    private var lastClickPos: (Int, Int)?
    private var typedBuffer: String = "try clicking or typing here..."
    private var accentIndex: Int = 0
    private var frameNumber: Int = 0
    private var startTime = Date()
    private var onDisconnect: (() -> Void)?

    public init(host: String = "127.0.0.1", port: UInt16 = kNoAquaDefaultPort) {
        self.host = host
        self.port = port
    }

    public func start(onDisconnect: (() -> Void)? = nil) throws {
        self.onDisconnect = onDisconnect
        isStopped = false
        let nwPort = NWEndpoint.Port(rawValue: port) ?? 7770
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.sendInitialHandshake()
                self.receiveLoop()
                self.startRenderLoop()
            case .failed, .cancelled:
                self.stop()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self, !self.isStopped else { return }
            self.isStopped = true
            self.timer?.cancel()
            self.timer = nil
            self.connection?.cancel()
            self.connection = nil
            self.onDisconnect?()
            self.onDisconnect = nil
        }
    }

    private func sendInitialHandshake() {
        sendRaw(NADPCodec.streamHeader)
        let hello = NADPHello(sessionName: "demo-wm", width: width, height: height, kind: "demo")
        if let pkt = try? NADPCodec.encode(.hello(hello)) {
            sendRaw(pkt)
        }
    }

    private func sendRaw(_ data: Data) {
        connection?.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self, !self.isStopped else { return }
            if let data, !data.isEmpty {
                if let msgs = try? self.parser.feed(data) {
                    for msg in msgs {
                        self.handle(msg)
                    }
                }
            }
            if isComplete || error != nil {
                self.stop()
                return
            }
            self.receiveLoop()
        }
    }

    private func handle(_ msg: NADPMessage) {
        switch msg {
        case .pointer(let ptr):
            cursorX = Int(ptr.x)
            cursorY = Int(ptr.y)
            if ptr.eventKind == .down {
                clickCount += 1
                lastClickPos = (cursorX, cursorY)
                // Theme button rect: x: 46..216, y: 146..182 (top-left coordinates)
                if cursorX >= 46 && cursorX <= 216 && cursorY >= 146 && cursorY <= 182 {
                    accentIndex = (accentIndex + 1) % 3
                }
                // Clear button rect: x: 228..348, y: 146..182
                if cursorX >= 228 && cursorX <= 348 && cursorY >= 146 && cursorY <= 182 {
                    typedBuffer = ""
                }
            }
        case .key(let key):
            if key.isDown {
                if key.keyCode == 51 { // BackSpace
                    if !typedBuffer.isEmpty { typedBuffer.removeLast() }
                } else if key.keyCode == 36 || key.unicodeScalar == 13 || key.unicodeScalar == 10 {
                    typedBuffer.append(" ↵ ")
                } else if key.unicodeScalar >= 32 && key.unicodeScalar < 0x110000,
                          let scalar = UnicodeScalar(key.unicodeScalar) {
                    typedBuffer.append(Character(scalar))
                    if typedBuffer.count > 96 {
                        typedBuffer = String(typedBuffer.suffix(96))
                    }
                }
            }
        case .resize(let r):
            let nw = max(320, min(3840, Int(r.width)))
            let nh = max(240, min(2160, Int(r.height)))
            if nw != width || nh != height {
                width = nw
                height = nh
            }
        case .ping(let ts):
            if let pong = try? NADPCodec.encode(.pong(ts)) {
                sendRaw(pong)
            }
        default:
            break
        }
    }

    private func startRenderLoop() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(33)) // ~30fps crisp demo stream
        t.setEventHandler { [weak self] in
            self?.renderAndSendFrame()
        }
        t.resume()
        self.timer = t
    }

    private func renderAndSendFrame() {
        guard !isStopped, width > 0, height > 0 else { return }
        frameNumber += 1

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        var bgra = Data(count: width * height * 4)

        bgra.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else { return }

            // Flip to top-left origin for crisp layout
            ctx.translateBy(x: 0, y: CGFloat(height))
            ctx.scaleBy(x: 1, y: -1)

            // Background
            ctx.setFillColor(red: 0.085, green: 0.095, blue: 0.115, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let accents: [(CGFloat, CGFloat, CGFloat)] = [
                (0.24, 0.56, 0.96),
                (0.22, 0.75, 0.52),
                (0.92, 0.48, 0.24)
            ]
            let accent = accents[accentIndex]

            // Top WM bar
            ctx.setFillColor(red: 0.115, green: 0.128, blue: 0.155, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: 32))
            ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1.0)
            ctx.fill(CGRect(x: 12, y: 8, width: 8, height: 16))

            let elapsed = Date().timeIntervalSince(startTime)
            let fps = elapsed > 0.2 ? Double(frameNumber) / elapsed : 30.0
            drawText(ctx, "noAqua Demo WM (i3-style tiling)   •   \(width)x\(height)   •   \(String(format: "%.1f", fps)) fps",
                     x: 28, y: 9, size: 12, color: (0.90, 0.92, 0.96))

            // Left tiled pane
            let leftW = max(300, width / 2 - 24)
            let paneH = max(200, height - 60)
            drawPane(ctx, rect: CGRect(x: 16, y: 46, width: leftW, height: paneH), title: "workspace 1 — control & input", accent: accent)

            drawText(ctx, "Live NADP Stream Active", x: 36, y: 92, size: 16, color: (0.95, 0.97, 1.0))
            drawText(ctx, "Streaming uncompressed/zlib BGRA frames directly to Metal.", x: 36, y: 116, size: 12, color: (0.68, 0.72, 0.80))

            // Interactive buttons
            drawButton(ctx, rect: CGRect(x: 46, y: 146, width: 170, height: 36), label: "Switch Accent Color", fill: accent)
            drawButton(ctx, rect: CGRect(x: 228, y: 146, width: 120, height: 36), label: "Clear Text", fill: (0.24, 0.27, 0.33))

            drawText(ctx, "Clicks received: \(clickCount)   Cursor: (\(cursorX), \(cursorY))", x: 36, y: 206, size: 12, color: (0.78, 0.82, 0.88))
            if let last = lastClickPos {
                drawText(ctx, "Last click at: (\(last.0), \(last.1))", x: 36, y: 226, size: 12, color: (accent.0, accent.1, accent.2))
            }

            // Input echo box
            ctx.setFillColor(red: 0.07, green: 0.08, blue: 0.10, alpha: 1.0)
            ctx.fill(CGRect(x: 36, y: 260, width: leftW - 40, height: 84))
            ctx.setStrokeColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.65)
            ctx.setLineWidth(1.5)
            ctx.stroke(CGRect(x: 36, y: 260, width: leftW - 40, height: 84))
            drawText(ctx, "KEY INPUT BUFFER:", x: 48, y: 274, size: 10, color: (0.58, 0.63, 0.72))
            drawText(ctx, typedBuffer.isEmpty ? "(empty)" : typedBuffer, x: 48, y: 298, size: 14, color: (0.96, 0.98, 1.0))

            // Right tiled pane
            let rightX = 16 + leftW + 16
            let rightW = max(240, width - rightX - 16)
            drawPane(ctx, rect: CGRect(x: rightX, y: 46, width: rightW, height: paneH), title: "workspace 2 — remote / container bridge", accent: (0.30, 0.34, 0.42))

            let lines = [
                "$ curl -fsSL http://host.docker.internal:\(port)/install.sh | sh",
                "$ noaqua install-deps",
                "$ noaqua startx",
                "",
                "Or for custom DE/ZUI:",
                "$ noaqua startzui",
                "",
                "Frame #\(frameNumber)   Time: \(String(format: "%.1fs", elapsed))"
            ]
            for (idx, line) in lines.enumerated() {
                drawText(ctx, line, x: CGFloat(rightX + 20), y: CGFloat(92 + idx * 24), size: 12,
                         color: idx < 3 || idx == 5 ? (0.56, 0.88, 0.66) : (0.72, 0.76, 0.83))
            }

            // Animated heartbeat bar
            let barW = CGFloat(rightW - 40)
            let phase = (sin(elapsed * 2.5) + 1.0) * 0.5
            ctx.setFillColor(red: 0.16, green: 0.18, blue: 0.22, alpha: 1.0)
            ctx.fill(CGRect(x: CGFloat(rightX + 20), y: CGFloat(height - 54), width: barW, height: 8))
            ctx.setFillColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 1.0)
            ctx.fill(CGRect(x: CGFloat(rightX + 20), y: CGFloat(height - 54), width: max(16, barW * phase), height: 8))

            // Draw virtual cursor
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95)
            ctx.fillEllipse(in: CGRect(x: cursorX - 5, y: cursorY - 5, width: 10, height: 10))
            ctx.setStrokeColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1.0)
            ctx.setLineWidth(1.5)
            ctx.strokeEllipse(in: CGRect(x: cursorX - 5, y: cursorY - 5, width: 10, height: 10))
        }

        let frame = NADPFrame(x: 0, y: 0, width: UInt16(width), height: UInt16(height), encoding: .zlibBGRA, pixelData: bgra)
        if let pkt = try? NADPCodec.encode(.frame(frame)) {
            sendRaw(pkt)
        }
    }

    private func drawPane(_ ctx: CGContext, rect: CGRect, title: String, accent: (CGFloat, CGFloat, CGFloat)) {
        ctx.setFillColor(red: 0.105, green: 0.118, blue: 0.145, alpha: 1.0)
        ctx.fill(rect)
        ctx.setStrokeColor(red: accent.0, green: accent.1, blue: accent.2, alpha: 0.9)
        ctx.setLineWidth(2.0)
        ctx.stroke(rect)
        ctx.setFillColor(red: 0.14, green: 0.155, blue: 0.19, alpha: 1.0)
        ctx.fill(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 28))
        drawText(ctx, title, x: rect.minX + 12, y: rect.minY + 7, size: 11, color: (0.86, 0.89, 0.95))
    }

    private func drawButton(_ ctx: CGContext, rect: CGRect, label: String, fill: (CGFloat, CGFloat, CGFloat)) {
        ctx.setFillColor(red: fill.0, green: fill.1, blue: fill.2, alpha: 1.0)
        let path = CGPath(roundedRect: rect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.addPath(path)
        ctx.fillPath()
        drawText(ctx, label, x: rect.minX + 14, y: rect.minY + 11, size: 12, color: (0.98, 0.99, 1.0))
    }

    private func drawText(_ ctx: CGContext, _ string: String, x: CGFloat, y: CGFloat, size: CGFloat, color: (CGFloat, CGFloat, CGFloat)) {
        let font = CTFontCreateWithName("Menlo" as CFString, size, nil)
        let cgColor = CGColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor
        ]
        let attrStr = NSAttributedString(string: string, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.saveGState()
        // Un-flip locally for CoreText baseline drawing
        ctx.translateBy(x: x, y: y + size)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
