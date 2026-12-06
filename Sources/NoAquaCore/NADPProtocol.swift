import Foundation
import zlib

public enum IncomingProtocol: Equatable, Sendable {
    case nadp
    case rfb
    case httpGet
    case httpHead
    case unknown
}

public enum ProtocolDetector {
    public static func detect(prefix: Data) -> IncomingProtocol? {
        guard prefix.count >= 4 else { return nil }
        let b = [UInt8](prefix.prefix(4))
        if b == [0x4E, 0x41, 0x44, 0x50] { return .nadp } // "NADP"
        if b == [0x52, 0x46, 0x42, 0x20] { return .rfb }  // "RFB "
        if b == [0x47, 0x45, 0x54, 0x20] { return .httpGet } // "GET "
        if b == [0x48, 0x45, 0x41, 0x44] { return .httpHead } // "HEAD"
        return .unknown
    }
}

public enum NADPMessageType: UInt8, Sendable {
    case hello = 0x01
    case frame = 0x02
    case pointer = 0x03
    case key = 0x04
    case resize = 0x05
    case clipboard = 0x06
    case ping = 0x07
    case pong = 0x08
}

public enum NADPFrameEncoding: UInt8, Sendable {
    case rawBGRA = 0
    case zlibBGRA = 1
}

public enum NADPPointerEventKind: UInt8, Sendable {
    case move = 0
    case down = 1
    case up = 2
    case scroll = 3
}

public struct NADPHello: Codable, Equatable, Sendable {
    public var sessionName: String
    public var width: Int
    public var height: Int
    public var kind: String

    public init(sessionName: String, width: Int, height: Int, kind: String = "wm") {
        self.sessionName = sessionName
        self.width = width
        self.height = height
        self.kind = kind
    }
}

public struct NADPFrame: Equatable, Sendable {
    public var x: UInt16
    public var y: UInt16
    public var width: UInt16
    public var height: UInt16
    public var encoding: NADPFrameEncoding
    public var pixelData: Data // Always uncompressed BGRA when decoded

    public init(x: UInt16, y: UInt16, width: UInt16, height: UInt16, encoding: NADPFrameEncoding = .rawBGRA, pixelData: Data) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.encoding = encoding
        self.pixelData = pixelData
    }
}

public struct NADPPointerEvent: Equatable, Sendable {
    public var x: UInt16
    public var y: UInt16
    public var eventKind: NADPPointerEventKind
    public var button: UInt8
    public var scrollX: Int16
    public var scrollY: Int16

    public init(x: UInt16, y: UInt16, eventKind: NADPPointerEventKind, button: UInt8 = 0, scrollX: Int16 = 0, scrollY: Int16 = 0) {
        self.x = x
        self.y = y
        self.eventKind = eventKind
        self.button = button
        self.scrollX = scrollX
        self.scrollY = scrollY
    }
}

public struct NADPKeyEvent: Equatable, Sendable {
    public var keyCode: UInt16
    public var unicodeScalar: UInt32
    public var isDown: Bool
    public var modifiersMask: UInt8

    public init(keyCode: UInt16, unicodeScalar: UInt32, isDown: Bool, modifiersMask: UInt8 = 0) {
        self.keyCode = keyCode
        self.unicodeScalar = unicodeScalar
        self.isDown = isDown
        self.modifiersMask = modifiersMask
    }
}

public struct NADPResize: Equatable, Sendable {
    public var width: UInt16
    public var height: UInt16
    public var scale: UInt8

    public init(width: UInt16, height: UInt16, scale: UInt8 = 1) {
        self.width = width
        self.height = height
        self.scale = scale
    }
}

public enum NADPMessage: Equatable, Sendable {
    case hello(NADPHello)
    case frame(NADPFrame)
    case pointer(NADPPointerEvent)
    case key(NADPKeyEvent)
    case resize(NADPResize)
    case clipboard(String)
    case ping(UInt64)
    case pong(UInt64)
}

public enum NADPError: Error, LocalizedError {
    case invalidMagic
    case unsupportedVersion(UInt8)
    case unknownMessageType(UInt8)
    case malformedPayload(String)
    case compressionFailed
    case decompressionFailed

    public var errorDescription: String? {
        switch self {
        case .invalidMagic: return "Invalid NADP stream magic"
        case .unsupportedVersion(let v): return "Unsupported NADP version: \(v)"
        case .unknownMessageType(let t): return "Unknown NADP message type: \(t)"
        case .malformedPayload(let msg): return "Malformed NADP payload: \(msg)"
        case .compressionFailed: return "zlib compression failed"
        case .decompressionFailed: return "zlib decompression failed"
        }
    }
}

public enum NADPZlib {
    public static func compress(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }
        let bound = compressBound(uLong(data.count))
        var dest = Data(count: Int(bound))
        var destLen = uLongf(bound)
        let rc = data.withUnsafeBytes { srcPtr in
            dest.withUnsafeMutableBytes { dstPtr in
                compress2(
                    dstPtr.bindMemory(to: Bytef.self).baseAddress,
                    &destLen,
                    srcPtr.bindMemory(to: Bytef.self).baseAddress,
                    uLong(data.count),
                    Z_BEST_SPEED
                )
            }
        }
        guard rc == Z_OK else { throw NADPError.compressionFailed }
        dest.count = Int(destLen)
        return dest
    }

    public static func decompress(_ data: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        var dest = Data(count: expectedSize)
        var destLen = uLongf(expectedSize)
        let rc = data.withUnsafeBytes { srcPtr in
            dest.withUnsafeMutableBytes { dstPtr in
                uncompress(
                    dstPtr.bindMemory(to: Bytef.self).baseAddress,
                    &destLen,
                    srcPtr.bindMemory(to: Bytef.self).baseAddress,
                    uLong(data.count)
                )
            }
        }
        guard rc == Z_OK else { throw NADPError.decompressionFailed }
        dest.count = Int(destLen)
        return dest
    }
}

public enum NADPCodec {
    public static let magic = Data([0x4E, 0x41, 0x44, 0x50]) // "NADP"
    public static let version: UInt8 = 1
    public static let streamHeader = Data([0x4E, 0x41, 0x44, 0x50, 0x01])

    public static func encode(_ message: NADPMessage) throws -> Data {
        let type: NADPMessageType
        var payload = Data()

        switch message {
        case .hello(let hello):
            type = .hello
            payload = try JSONEncoder().encode(hello)

        case .frame(let frame):
            type = .frame
            appendUInt16BE(&payload, frame.x)
            appendUInt16BE(&payload, frame.y)
            appendUInt16BE(&payload, frame.width)
            appendUInt16BE(&payload, frame.height)
            payload.append(frame.encoding.rawValue)
            switch frame.encoding {
            case .rawBGRA:
                payload.append(frame.pixelData)
            case .zlibBGRA:
                let compressed = try NADPZlib.compress(frame.pixelData)
                payload.append(compressed)
            }

        case .pointer(let ptr):
            type = .pointer
            appendUInt16BE(&payload, ptr.x)
            appendUInt16BE(&payload, ptr.y)
            payload.append(ptr.eventKind.rawValue)
            payload.append(ptr.button)
            appendUInt16BE(&payload, UInt16(bitPattern: ptr.scrollX))
            appendUInt16BE(&payload, UInt16(bitPattern: ptr.scrollY))

        case .key(let key):
            type = .key
            appendUInt16BE(&payload, key.keyCode)
            appendUInt32BE(&payload, key.unicodeScalar)
            payload.append(key.isDown ? 1 : 0)
            payload.append(key.modifiersMask)

        case .resize(let resize):
            type = .resize
            appendUInt16BE(&payload, resize.width)
            appendUInt16BE(&payload, resize.height)
            payload.append(resize.scale)

        case .clipboard(let text):
            type = .clipboard
            payload = Data(text.utf8)

        case .ping(let ts):
            type = .ping
            appendUInt64BE(&payload, ts)

        case .pong(let ts):
            type = .pong
            appendUInt64BE(&payload, ts)
        }

        var packet = Data(capacity: 5 + payload.count)
        packet.append(type.rawValue)
        appendUInt32BE(&packet, UInt32(payload.count))
        packet.append(payload)
        return packet
    }

    public static func decodePacket(typeByte: UInt8, payload: Data) throws -> NADPMessage {
        guard let type = NADPMessageType(rawValue: typeByte) else {
            throw NADPError.unknownMessageType(typeByte)
        }

        switch type {
        case .hello:
            let hello = try JSONDecoder().decode(NADPHello.self, from: payload)
            return .hello(hello)

        case .frame:
            guard payload.count >= 9 else {
                throw NADPError.malformedPayload("FRAME too short")
            }
            let x = readUInt16BE(payload, at: 0)
            let y = readUInt16BE(payload, at: 2)
            let w = readUInt16BE(payload, at: 4)
            let h = readUInt16BE(payload, at: 6)
            let encByte = payload[payload.startIndex + 8]
            guard let encoding = NADPFrameEncoding(rawValue: encByte) else {
                throw NADPError.malformedPayload("Unknown frame encoding \(encByte)")
            }
            let rawOrComp = payload.subdata(in: (payload.startIndex + 9)..<payload.endIndex)
            let expectedBytes = Int(w) * Int(h) * 4
            let bgra: Data
            switch encoding {
            case .rawBGRA:
                guard rawOrComp.count == expectedBytes else {
                    throw NADPError.malformedPayload("RAW frame size \(rawOrComp.count) != \(expectedBytes)")
                }
                bgra = rawOrComp
            case .zlibBGRA:
                bgra = try NADPZlib.decompress(rawOrComp, expectedSize: expectedBytes)
            }
            return .frame(NADPFrame(x: x, y: y, width: w, height: h, encoding: encoding, pixelData: bgra))

        case .pointer:
            guard payload.count == 10 else {
                throw NADPError.malformedPayload("POINTER size \(payload.count) != 10")
            }
            let x = readUInt16BE(payload, at: 0)
            let y = readUInt16BE(payload, at: 2)
            guard let kind = NADPPointerEventKind(rawValue: payload[payload.startIndex + 4]) else {
                throw NADPError.malformedPayload("Invalid pointer kind")
            }
            let button = payload[payload.startIndex + 5]
            let sx = Int16(bitPattern: readUInt16BE(payload, at: 6))
            let sy = Int16(bitPattern: readUInt16BE(payload, at: 8))
            return .pointer(NADPPointerEvent(x: x, y: y, eventKind: kind, button: button, scrollX: sx, scrollY: sy))

        case .key:
            guard payload.count == 8 else {
                throw NADPError.malformedPayload("KEY size \(payload.count) != 8")
            }
            let keyCode = readUInt16BE(payload, at: 0)
            let scalar = readUInt32BE(payload, at: 2)
            let isDown = payload[payload.startIndex + 6] != 0
            let mods = payload[payload.startIndex + 7]
            return .key(NADPKeyEvent(keyCode: keyCode, unicodeScalar: scalar, isDown: isDown, modifiersMask: mods))

        case .resize:
            guard payload.count == 5 else {
                throw NADPError.malformedPayload("RESIZE size \(payload.count) != 5")
            }
            let w = readUInt16BE(payload, at: 0)
            let h = readUInt16BE(payload, at: 2)
            let scale = payload[payload.startIndex + 4]
            return .resize(NADPResize(width: w, height: h, scale: scale))

        case .clipboard:
            let text = String(data: payload, encoding: .utf8) ?? ""
            return .clipboard(text)

        case .ping:
            guard payload.count == 8 else {
                throw NADPError.malformedPayload("PING size \(payload.count) != 8")
            }
            return .ping(readUInt64BE(payload, at: 0))

        case .pong:
            guard payload.count == 8 else {
                throw NADPError.malformedPayload("PONG size \(payload.count) != 8")
            }
            return .pong(readUInt64BE(payload, at: 0))
        }
    }

    private static func appendUInt16BE(_ data: inout Data, _ value: UInt16) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func appendUInt64BE(_ data: inout Data, _ value: UInt64) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let i = data.startIndex + offset
        var val: UInt64 = 0
        for j in 0..<8 {
            val = (val << 8) | UInt64(data[i + j])
        }
        return val
    }
}

public final class NADPStreamParser {
    private var buffer = Data()
    private var headerVerified = false
    private let expectStreamHeader: Bool

    public init(expectStreamHeader: Bool = true) {
        self.expectStreamHeader = expectStreamHeader
        if !expectStreamHeader {
            self.headerVerified = true
        }
    }

    public func feed(_ chunk: Data) throws -> [NADPMessage] {
        buffer.append(chunk)
        var messages: [NADPMessage] = []

        if !headerVerified {
            guard buffer.count >= 5 else { return [] }
            let magic = buffer.prefix(4)
            guard magic == NADPCodec.magic else {
                throw NADPError.invalidMagic
            }
            let version = buffer[buffer.startIndex + 4]
            guard version == NADPCodec.version else {
                throw NADPError.unsupportedVersion(version)
            }
            buffer.removeFirst(5)
            headerVerified = true
        }

        while buffer.count >= 5 {
            let typeByte = buffer[buffer.startIndex]
            let len = (Int(buffer[buffer.startIndex + 1]) << 24)
                | (Int(buffer[buffer.startIndex + 2]) << 16)
                | (Int(buffer[buffer.startIndex + 3]) << 8)
                | Int(buffer[buffer.startIndex + 4])

            guard len >= 0 && len <= 64 * 1024 * 1024 else {
                throw NADPError.malformedPayload("Packet length out of range: \(len)")
            }

            if buffer.count < 5 + len {
                break
            }

            let payloadStart = buffer.startIndex + 5
            let payload = buffer.subdata(in: payloadStart..<(payloadStart + len))
            buffer.removeFirst(5 + len)
            let msg = try NADPCodec.decodePacket(typeByte: typeByte, payload: payload)
            messages.append(msg)
        }

        return messages
    }
}
