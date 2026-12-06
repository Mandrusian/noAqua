import Foundation
import zlib

public enum RFBError: Error, LocalizedError {
    case invalidHandshake(String)
    case unsupportedSecurity([UInt8])
    case invalidEncoding(Int32)
    case zlibError(Int32)

    public var errorDescription: String? {
        switch self {
        case .invalidHandshake(let msg): return "RFB handshake failed: \(msg)"
        case .unsupportedSecurity(let types): return "Unsupported RFB security types: \(types)"
        case .invalidEncoding(let enc): return "Unsupported RFB encoding: \(enc)"
        case .zlibError(let code): return "RFB zlib inflate error: \(code)"
        }
    }
}

public protocol RFBReceiverDelegate: AnyObject {
    func rfbSend(_ data: Data)
    func rfbDidInit(name: String, width: Int, height: Int)
    func rfbDidUpdateFramebuffer(bgra: Data, width: Int, height: Int)
    func rfbDidReceiveServerCutText(_ text: String)
}

public final class RFBReceiver {
    public enum State: Equatable {
        case awaitingServerVersion
        case awaitingSecurityTypes
        case awaitingSecurityTypeList(count: Int)
        case awaitingSecurityResult
        case awaitingServerInitHeader
        case awaitingServerInitName(length: Int)
        case running
    }

    public weak var delegate: RFBReceiverDelegate?
    public private(set) var state: State = .awaitingServerVersion
    public private(set) var framebufferWidth: Int = 0
    public private(set) var framebufferHeight: Int = 0
    public private(set) var desktopName: String = "rfb-session"
    public private(set) var framebuffer = Data()

    private var buffer = Data()
    private var buttonMask: UInt8 = 0
    private var zStream = z_stream()
    private var zStreamInitialized = false

    // Running message sub-state
    private var pendingRectanglesRemaining: Int = 0
    private var pendingRectHeader: (x: Int, y: Int, w: Int, h: Int, encoding: Int32)?
    private var awaitingZlibPayloadLength = false
    private var pendingZlibByteCount: Int = 0
    private var pendingCutTextLength: Int?

    public init(delegate: RFBReceiverDelegate? = nil) {
        self.delegate = delegate
    }

    deinit {
        if zStreamInitialized {
            inflateEnd(&zStream)
        }
    }

    public func feed(_ data: Data) throws {
        buffer.append(data)
        try processBuffer()
    }

    public func sendPointerEvent(x: Int, y: Int, button: Int, isDown: Bool?, moveOnly: Bool = false) {
        guard state == .running else { return }
        if !moveOnly, let down = isDown {
            let bit: UInt8
            switch button {
            case 0: bit = 1 << 0
            case 1: bit = 1 << 2
            case 2: bit = 1 << 1
            case 3: bit = 1 << 3 // scroll up
            case 4: bit = 1 << 4 // scroll down
            default: bit = 0
            }
            if down {
                buttonMask |= bit
            } else {
                buttonMask &= ~bit
            }
        }
        var pkt = Data(capacity: 6)
        pkt.append(4) // PointerEvent
        pkt.append(buttonMask)
        let cx = UInt16(max(0, min(65535, x)))
        let cy = UInt16(max(0, min(65535, y)))
        appendUInt16BE(&pkt, cx)
        appendUInt16BE(&pkt, cy)
        delegate?.rfbSend(pkt)
    }

    public func sendScrollEvent(x: Int, y: Int, deltaY: Int) {
        guard state == .running, deltaY != 0 else { return }
        let bit: UInt8 = deltaY > 0 ? (1 << 3) : (1 << 4)
        let cx = UInt16(max(0, min(65535, x)))
        let cy = UInt16(max(0, min(65535, y)))
        var downPkt = Data(capacity: 6)
        downPkt.append(4)
        downPkt.append(buttonMask | bit)
        appendUInt16BE(&downPkt, cx)
        appendUInt16BE(&downPkt, cy)
        delegate?.rfbSend(downPkt)

        var upPkt = Data(capacity: 6)
        upPkt.append(4)
        upPkt.append(buttonMask & ~bit)
        appendUInt16BE(&upPkt, cx)
        appendUInt16BE(&upPkt, cy)
        delegate?.rfbSend(upPkt)
    }

    public func sendKeyEvent(keysym: UInt32, isDown: Bool) {
        guard state == .running else { return }
        var pkt = Data(capacity: 8)
        pkt.append(4 == 0 ? 0 : 3) // KeyEvent = 3
        pkt.append(isDown ? 1 : 0)
        pkt.append(0)
        pkt.append(0)
        appendUInt32BE(&pkt, keysym)
        delegate?.rfbSend(pkt)
    }

    public func sendClientCutText(_ text: String) {
        guard state == .running else { return }
        let utf8 = Data(text.utf8)
        var pkt = Data(capacity: 8 + utf8.count)
        pkt.append(6)
        pkt.append(contentsOf: [0, 0, 0])
        appendUInt32BE(&pkt, UInt32(utf8.count))
        pkt.append(utf8)
        delegate?.rfbSend(pkt)
    }

    public func requestFramebufferUpdate(incremental: Bool) {
        guard state == .running, framebufferWidth > 0, framebufferHeight > 0 else { return }
        var pkt = Data(capacity: 10)
        pkt.append(3) // FramebufferUpdateRequest
        pkt.append(incremental ? 1 : 0)
        appendUInt16BE(&pkt, 0)
        appendUInt16BE(&pkt, 0)
        appendUInt16BE(&pkt, UInt16(framebufferWidth))
        appendUInt16BE(&pkt, UInt16(framebufferHeight))
        delegate?.rfbSend(pkt)
    }

    private func processBuffer() throws {
        var keepGoing = true
        while keepGoing {
            keepGoing = false
            switch state {
            case .awaitingServerVersion:
                guard buffer.count >= 12 else { return }
                let verData = buffer.prefix(12)
                buffer.removeFirst(12)
                let verStr = String(data: verData, encoding: .ascii) ?? ""
                guard verStr.hasPrefix("RFB ") else {
                    throw RFBError.invalidHandshake("Expected RFB version, got \(verStr)")
                }
                // Reply with RFB 003.008\n
                delegate?.rfbSend(Data("RFB 003.008\n".utf8))
                state = .awaitingSecurityTypes
                keepGoing = true

            case .awaitingSecurityTypes:
                guard buffer.count >= 1 else { return }
                let count = Int(buffer[buffer.startIndex])
                buffer.removeFirst(1)
                if count == 0 {
                    throw RFBError.invalidHandshake("Server refused connection (0 security types)")
                }
                state = .awaitingSecurityTypeList(count: count)
                keepGoing = true

            case .awaitingSecurityTypeList(let count):
                guard buffer.count >= count else { return }
                let types = [UInt8](buffer.prefix(count))
                buffer.removeFirst(count)
                guard types.contains(1) else {
                    throw RFBError.unsupportedSecurity(types)
                }
                // Select SecurityType None (1)
                delegate?.rfbSend(Data([1]))
                state = .awaitingSecurityResult
                keepGoing = true

            case .awaitingSecurityResult:
                guard buffer.count >= 4 else { return }
                let result = readUInt32BE(buffer, at: 0)
                buffer.removeFirst(4)
                guard result == 0 else {
                    throw RFBError.invalidHandshake("Security result failed: \(result)")
                }
                // ClientInit: shared = 1
                delegate?.rfbSend(Data([1]))
                state = .awaitingServerInitHeader
                keepGoing = true

            case .awaitingServerInitHeader:
                guard buffer.count >= 24 else { return }
                let w = Int(readUInt16BE(buffer, at: 0))
                let h = Int(readUInt16BE(buffer, at: 2))
                let nameLen = Int(readUInt32BE(buffer, at: 20))
                buffer.removeFirst(24)
                framebufferWidth = max(1, w)
                framebufferHeight = max(1, h)
                framebuffer = Data(count: framebufferWidth * framebufferHeight * 4)
                state = .awaitingServerInitName(length: nameLen)
                keepGoing = true

            case .awaitingServerInitName(let length):
                guard buffer.count >= length else { return }
                let nameData = buffer.prefix(length)
                buffer.removeFirst(length)
                let parsed = String(data: nameData, encoding: .utf8) ?? "rfb-session"
                desktopName = parsed.isEmpty ? "rfb-session" : parsed
                state = .running
                sendSetPixelFormatBGRA()
                sendSetEncodings()
                delegate?.rfbDidInit(name: desktopName, width: framebufferWidth, height: framebufferHeight)
                requestFramebufferUpdate(incremental: false)
                keepGoing = true

            case .running:
                keepGoing = try processRunningMessage()
            }
        }
    }

    private func sendSetPixelFormatBGRA() {
        // SetPixelFormat (msg 0): 32bpp, depth 24, little-endian (0), true-colour (1),
        // RGB max 255, R shift 16, G shift 8, B shift 0 -> BGRA in memory on little-endian
        var pkt = Data(count: 20)
        pkt[0] = 0
        pkt[4] = 32  // bits-per-pixel
        pkt[5] = 24  // depth
        pkt[6] = 0   // big-endian-flag = 0 (little-endian)
        pkt[7] = 1   // true-colour-flag = 1
        pkt[8] = 0; pkt[9] = 255   // red-max
        pkt[10] = 0; pkt[11] = 255 // green-max
        pkt[12] = 0; pkt[13] = 255 // blue-max
        pkt[14] = 16 // red-shift
        pkt[15] = 8  // green-shift
        pkt[16] = 0  // blue-shift
        delegate?.rfbSend(pkt)
    }

    private func sendSetEncodings() {
        let encodings: [Int32] = [6, 1, 0, -223] // Zlib, CopyRect, Raw, DesktopSize
        var pkt = Data(capacity: 4 + encodings.count * 4)
        pkt.append(2) // SetEncodings
        pkt.append(0)
        appendUInt16BE(&pkt, UInt16(encodings.count))
        for enc in encodings {
            appendUInt32BE(&pkt, UInt32(bitPattern: enc))
        }
        delegate?.rfbSend(pkt)
    }

    private func processRunningMessage() throws -> Bool {
        if let cutLen = pendingCutTextLength {
            guard buffer.count >= cutLen else { return false }
            let textData = buffer.prefix(cutLen)
            buffer.removeFirst(cutLen)
            pendingCutTextLength = nil
            let text = String(data: textData, encoding: .utf8) ?? String(data: textData, encoding: .isoLatin1) ?? ""
            delegate?.rfbDidReceiveServerCutText(text)
            return !buffer.isEmpty
        }

        if pendingRectanglesRemaining > 0 {
            if let rect = pendingRectHeader {
                switch rect.encoding {
                case 0: // Raw
                    let byteCount = rect.w * rect.h * 4
                    guard buffer.count >= byteCount else { return false }
                    let raw = buffer.prefix(byteCount)
                    buffer.removeFirst(byteCount)
                    blitBGRA(raw, x: rect.x, y: rect.y, w: rect.w, h: rect.h)
                    pendingRectHeader = nil
                    pendingRectanglesRemaining -= 1

                case 1: // CopyRect
                    guard buffer.count >= 4 else { return false }
                    let srcX = Int(readUInt16BE(buffer, at: 0))
                    let srcY = Int(readUInt16BE(buffer, at: 2))
                    buffer.removeFirst(4)
                    copyRect(srcX: srcX, srcY: srcY, dstX: rect.x, dstY: rect.y, w: rect.w, h: rect.h)
                    pendingRectHeader = nil
                    pendingRectanglesRemaining -= 1

                case 6: // Zlib
                    if awaitingZlibPayloadLength {
                        guard buffer.count >= 4 else { return false }
                        pendingZlibByteCount = Int(readUInt32BE(buffer, at: 0))
                        buffer.removeFirst(4)
                        awaitingZlibPayloadLength = false
                    }
                    guard buffer.count >= pendingZlibByteCount else { return false }
                    let compressed = buffer.prefix(pendingZlibByteCount)
                    buffer.removeFirst(pendingZlibByteCount)
                    let decompressed = try inflateZlibStream(compressed, expectedSize: rect.w * rect.h * 4)
                    blitBGRA(decompressed, x: rect.x, y: rect.y, w: rect.w, h: rect.h)
                    pendingRectHeader = nil
                    pendingRectanglesRemaining -= 1

                case -223: // DesktopSize pseudo-encoding
                    framebufferWidth = max(1, rect.w)
                    framebufferHeight = max(1, rect.h)
                    framebuffer = Data(count: framebufferWidth * framebufferHeight * 4)
                    pendingRectHeader = nil
                    pendingRectanglesRemaining -= 1
                    delegate?.rfbDidInit(name: desktopName, width: framebufferWidth, height: framebufferHeight)

                default:
                    throw RFBError.invalidEncoding(rect.encoding)
                }

                if pendingRectanglesRemaining == 0 {
                    delegate?.rfbDidUpdateFramebuffer(bgra: framebuffer, width: framebufferWidth, height: framebufferHeight)
                    requestFramebufferUpdate(incremental: true)
                }
                return !buffer.isEmpty
            } else {
                guard buffer.count >= 12 else { return false }
                let rx = Int(readUInt16BE(buffer, at: 0))
                let ry = Int(readUInt16BE(buffer, at: 2))
                let rw = Int(readUInt16BE(buffer, at: 4))
                let rh = Int(readUInt16BE(buffer, at: 6))
                let enc = Int32(bitPattern: readUInt32BE(buffer, at: 8))
                buffer.removeFirst(12)
                pendingRectHeader = (rx, ry, rw, rh, enc)
                if enc == 6 {
                    awaitingZlibPayloadLength = true
                }
                return true
            }
        }

        guard buffer.count >= 1 else { return false }
        let msgType = buffer[buffer.startIndex]
        switch msgType {
        case 0: // FramebufferUpdate
            guard buffer.count >= 4 else { return false }
            let count = Int(readUInt16BE(buffer, at: 2))
            buffer.removeFirst(4)
            pendingRectanglesRemaining = count
            if count == 0 {
                requestFramebufferUpdate(incremental: true)
            }
            return !buffer.isEmpty

        case 1: // SetColourMapEntries
            guard buffer.count >= 6 else { return false }
            let numColors = Int(readUInt16BE(buffer, at: 4))
            let total = 6 + numColors * 6
            guard buffer.count >= total else { return false }
            buffer.removeFirst(total)
            return !buffer.isEmpty

        case 2: // Bell
            buffer.removeFirst(1)
            return !buffer.isEmpty

        case 3: // ServerCutText
            guard buffer.count >= 8 else { return false }
            let len = Int(readUInt32BE(buffer, at: 4))
            buffer.removeFirst(8)
            pendingCutTextLength = len
            return !buffer.isEmpty

        default:
            // Unknown server message; drop 1 byte to recover
            buffer.removeFirst(1)
            return !buffer.isEmpty
        }
    }

    private func blitBGRA(_ src: Data, x: Int, y: Int, w: Int, h: Int) {
        guard w > 0, h > 0, framebufferWidth > 0, framebufferHeight > 0 else { return }
        let fbWidth = framebufferWidth
        let fbHeight = framebufferHeight
        let fbCount = framebuffer.count
        let srcCount = src.count
        let fbStride = fbWidth * 4
        let srcStride = w * 4
        framebuffer.withUnsafeMutableBytes { fbPtr in
            src.withUnsafeBytes { sPtr in
                guard let fbBase = fbPtr.baseAddress, let sBase = sPtr.baseAddress else { return }
                for row in 0..<h {
                    let dy = y + row
                    if dy < 0 || dy >= fbHeight { continue }
                    let copyX = max(0, x)
                    let copyEnd = min(fbWidth, x + w)
                    let copyW = copyEnd - copyX
                    if copyW <= 0 { continue }
                    let srcOff = row * srcStride + (copyX - x) * 4
                    let dstOff = dy * fbStride + copyX * 4
                    if srcOff + copyW * 4 <= srcCount && dstOff + copyW * 4 <= fbCount {
                        memcpy(fbBase.advanced(by: dstOff), sBase.advanced(by: srcOff), copyW * 4)
                    }
                    // Ensure opaque alpha = 0xFF
                    let dstBytes = fbBase.assumingMemoryBound(to: UInt8.self)
                    for col in 0..<copyW {
                        dstBytes[dstOff + col * 4 + 3] = 0xFF
                    }
                }
            }
        }
    }

    private func copyRect(srcX: Int, srcY: Int, dstX: Int, dstY: Int, w: Int, h: Int) {
        guard w > 0, h > 0 else { return }
        let snapshot = framebuffer
        let stride = framebufferWidth * 4
        framebuffer.withUnsafeMutableBytes { fbPtr in
            snapshot.withUnsafeBytes { sPtr in
                guard let fbBase = fbPtr.baseAddress, let sBase = sPtr.baseAddress else { return }
                for row in 0..<h {
                    let sy = srcY + row
                    let dy = dstY + row
                    if sy < 0 || sy >= framebufferHeight || dy < 0 || dy >= framebufferHeight { continue }
                    let copyW = min(w, framebufferWidth - max(srcX, dstX))
                    if copyW <= 0 || srcX < 0 || dstX < 0 { continue }
                    memcpy(
                        fbBase.advanced(by: dy * stride + dstX * 4),
                        sBase.advanced(by: sy * stride + srcX * 4),
                        copyW * 4
                    )
                }
            }
        }
    }

    private func inflateZlibStream(_ compressed: Data, expectedSize: Int) throws -> Data {
        if !zStreamInitialized {
            let rc = inflateInit_(&zStream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            guard rc == Z_OK else { throw RFBError.zlibError(rc) }
            zStreamInitialized = true
        }
        var out = Data(count: max(1, expectedSize))
        var err: Int32 = Z_OK
        compressed.withUnsafeBytes { inPtr in
            out.withUnsafeMutableBytes { outPtr in
                zStream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
                zStream.avail_in = uInt(compressed.count)
                zStream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                zStream.avail_out = uInt(expectedSize)
                err = inflate(&zStream, Z_SYNC_FLUSH)
            }
        }
        guard err == Z_OK || err == Z_STREAM_END || err == Z_BUF_ERROR else {
            throw RFBError.zlibError(err)
        }
        return out
    }

    private func appendUInt16BE(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }
}
