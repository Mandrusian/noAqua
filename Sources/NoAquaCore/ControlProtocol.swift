import Foundation

public let kNoAquaDefaultPort: UInt16 = 7770
public let kNoAquaSocketPath = "/tmp/noaqua.sock"

public struct ControlRequest: Codable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var params: [String: ControlValue]?

    public init(id: String = UUID().uuidString, method: String, params: [String: ControlValue]? = nil) {
        self.id = id
        self.method = method
        self.params = params
    }
}

public struct ControlResponse: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var result: ControlValue?
    public var error: String?

    public init(id: String, ok: Bool, result: ControlValue? = nil, error: String? = nil) {
        self.id = id
        self.ok = ok
        self.result = result
        self.error = error
    }

    public static func success(id: String, result: ControlValue? = nil) -> ControlResponse {
        ControlResponse(id: id, ok: true, result: result, error: nil)
    }

    public static func failure(id: String, error: String) -> ControlResponse {
        ControlResponse(id: id, ok: false, result: nil, error: error)
    }
}

public enum ControlValue: Codable, Equatable, Sendable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)
    case array([ControlValue])
    case object([String: ControlValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let arr = try? container.decode([ControlValue].self) {
            self = .array(arr)
        } else if let obj = try? container.decode([String: ControlValue].self) {
            self = .object(obj)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported ControlValue")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .bool(let b): try container.encode(b)
        case .array(let arr): try container.encode(arr)
        case .object(let obj): try container.encode(obj)
        case .null: try container.encodeNil()
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        if case .int(let i) = self { return i }
        if case .double(let d) = self { return Int(d) }
        return nil
    }

    public var doubleValue: Double? {
        if case .double(let d) = self { return d }
        if case .int(let i) = self { return Double(i) }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var objectValue: [String: ControlValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var arrayValue: [ControlValue]? {
        if case .array(let a) = self { return a }
        return nil
    }
}

public struct SessionInfoDTO: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var protocolKind: String
    public var width: Int
    public var height: Int
    public var fps: Double
    public var isActive: Bool

    public init(id: String, name: String, protocolKind: String, width: Int, height: Int, fps: Double, isActive: Bool) {
        self.id = id
        self.name = name
        self.protocolKind = protocolKind
        self.width = width
        self.height = height
        self.fps = fps
        self.isActive = isActive
    }
}

public struct EmbeddedAppDTO: Codable, Equatable, Sendable {
    public var windowID: UInt32
    public var title: String
    public var appName: String
    public var bundleID: String
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(windowID: UInt32, title: String, appName: String, bundleID: String, x: Double, y: Double, width: Double, height: Double) {
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}
