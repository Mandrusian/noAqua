import Foundation
import Network
import NoAquaCore

public protocol DisplaySessionDelegate: AnyObject {
    func sessionDidConnect(_ session: DisplaySession)
    func sessionDidUpdateMetadata(_ session: DisplaySession)
    func session(_ session: DisplaySession, didReceiveFrame bgra: Data, width: Int, height: Int)
    func sessionDidDisconnect(_ session: DisplaySession)
}

public final class DisplaySession: Identifiable {
    public let id: String = UUID().uuidString
    public private(set) var name: String
    public private(set) var protocolKind: String
    public private(set) var width: Int = 1280
    public private(set) var height: Int = 800
    public private(set) var fps: Double = 0
    public private(set) var latestBGRA: Data?

    private let connection: NWConnection
    private let queue: DispatchQueue
    private weak var delegate: DisplaySessionDelegate?
    private var mode: IncomingProtocol?
    private var initialBuffer = Data()
    private var nadpParser = NADPStreamParser(expectStreamHeader: true)
    private var rfbReceiver: RFBReceiver?

    private var frameCountWindow: Int = 0
    private var lastFPSCheck = Date()
    private var isClosed = false
    private let onFinished: (String) -> Void

    init(connection: NWConnection, queue: DispatchQueue, delegate: DisplaySessionDelegate, onFinished: @escaping (String) -> Void) {
        self.connection = connection
        self.queue = queue
        self.delegate = delegate
        self.onFinished = onFinished
        self.name = "connecting..."
        self.protocolKind = "detecting"
    }

    func start() {
        receiveLoop()
    }

    public func disconnect() {
        queue.async { [weak self] in
            self?.closeConnection()
        }
    }

    public func sendPointer(x: Int, y: Int, eventKind: NADPPointerEventKind, button: UInt8 = 0, scrollX: Int16 = 0, scrollY: Int16 = 0) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            switch self.mode {
            case .nadp:
                let evt = NADPPointerEvent(
                    x: UInt16(max(0, min(65535, x))),
                    y: UInt16(max(0, min(65535, y))),
                    eventKind: eventKind,
                    button: button,
                    scrollX: scrollX,
                    scrollY: scrollY
                )
                if let pkt = try? NADPCodec.encode(.pointer(evt)) {
                    self.sendRaw(pkt)
                }
            case .rfb:
                switch eventKind {
                case .move:
                    self.rfbReceiver?.sendPointerEvent(x: x, y: y, button: Int(button), isDown: nil, moveOnly: true)
                case .down:
                    self.rfbReceiver?.sendPointerEvent(x: x, y: y, button: Int(button), isDown: true, moveOnly: false)
                case .up:
                    self.rfbReceiver?.sendPointerEvent(x: x, y: y, button: Int(button), isDown: false, moveOnly: false)
                case .scroll:
                    self.rfbReceiver?.sendScrollEvent(x: x, y: y, deltaY: Int(scrollY))
                }
            default:
                break
            }
        }
    }

    public func sendKey(keyCode: UInt16, unicodeScalar: UInt32, isDown: Bool, modifiersMask: UInt8) {
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            switch self.mode {
            case .nadp:
                let evt = NADPKeyEvent(keyCode: keyCode, unicodeScalar: unicodeScalar, isDown: isDown, modifiersMask: modifiersMask)
                if let pkt = try? NADPCodec.encode(.key(evt)) {
                    self.sendRaw(pkt)
                }
            case .rfb:
                let keysym = Self.mapToX11Keysym(keyCode: keyCode, unicodeScalar: unicodeScalar)
                if keysym != 0 {
                    self.rfbReceiver?.sendKeyEvent(keysym: keysym, isDown: isDown)
                }
            default:
                break
            }
        }
    }

    public func sendResize(width: Int, height: Int, scale: UInt8 = 1) {
        queue.async { [weak self] in
            guard let self, !self.isClosed, self.mode == .nadp else { return }
            let msg = NADPResize(
                width: UInt16(max(320, min(3840, width))),
                height: UInt16(max(240, min(2160, height))),
                scale: scale
            )
            if let pkt = try? NADPCodec.encode(.resize(msg)) {
                self.sendRaw(pkt)
            }
        }
    }

    private func sendRaw(_ data: Data) {
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262144) { [weak self] data, _, isComplete, error in
            guard let self, !self.isClosed else { return }
            if let data, !data.isEmpty {
                self.handleIncomingBytes(data)
            }
            if isComplete || error != nil {
                self.closeConnection()
                return
            }
            self.receiveLoop()
        }
    }

    private func handleIncomingBytes(_ data: Data) {
        if mode == nil {
            initialBuffer.append(data)
            guard let detected = ProtocolDetector.detect(prefix: initialBuffer) else { return }
            mode = detected
            let buffered = initialBuffer
            initialBuffer.removeAll()

            switch detected {
            case .nadp:
                protocolKind = "NADP"
                name = "nadp-session"
                delegate?.sessionDidConnect(self)
                processNADP(buffered)
            case .rfb:
                protocolKind = "RFB"
                name = "vnc-session"
                let receiver = RFBReceiver(delegate: self)
                self.rfbReceiver = receiver
                delegate?.sessionDidConnect(self)
                processRFB(buffered)
            case .httpGet, .httpHead:
                handleHTTP(buffered, headOnly: detected == .httpHead)
                return
            case .unknown:
                closeConnection()
                return
            }
            return
        }

        switch mode {
        case .nadp:
            processNADP(data)
        case .rfb:
            processRFB(data)
        default:
            break
        }
    }

    private func processNADP(_ data: Data) {
        do {
            let messages = try nadpParser.feed(data)
            for msg in messages {
                switch msg {
                case .hello(let hello):
                    name = hello.sessionName
                    width = max(1, hello.width)
                    height = max(1, hello.height)
                    latestBGRA = Data(count: width * height * 4)
                    delegate?.sessionDidUpdateMetadata(self)
                case .frame(let frame):
                    applyNADPFrame(frame)
                case .ping(let ts):
                    if let pong = try? NADPCodec.encode(.pong(ts)) {
                        sendRaw(pong)
                    }
                default:
                    break
                }
            }
        } catch {
            closeConnection()
        }
    }

    private func applyNADPFrame(_ frame: NADPFrame) {
        let fw = Int(frame.width)
        let fh = Int(frame.height)
        let fx = Int(frame.x)
        let fy = Int(frame.y)
        guard fw > 0, fh > 0 else { return }

        if fx == 0 && fy == 0 && (fw != width || fh != height || latestBGRA == nil) {
            width = fw
            height = fh
            latestBGRA = frame.pixelData
            delegate?.sessionDidUpdateMetadata(self)
        } else if fx == 0 && fy == 0 && fw == width && fh == height {
            latestBGRA = frame.pixelData
        } else {
            if latestBGRA == nil || latestBGRA?.count != width * height * 4 {
                latestBGRA = Data(count: width * height * 4)
            }
            let fbStride = width * 4
            let srcStride = fw * 4
            latestBGRA?.withUnsafeMutableBytes { dstPtr in
                frame.pixelData.withUnsafeBytes { srcPtr in
                    guard let dBase = dstPtr.baseAddress, let sBase = srcPtr.baseAddress else { return }
                    for row in 0..<fh {
                        let dy = fy + row
                        if dy < 0 || dy >= height { continue }
                        let copyW = min(fw, width - fx)
                        if copyW <= 0 || fx < 0 { continue }
                        memcpy(dBase.advanced(by: dy * fbStride + fx * 4), sBase.advanced(by: row * srcStride), copyW * 4)
                    }
                }
            }
        }

        recordFrameRate()
        if let buf = latestBGRA {
            delegate?.session(self, didReceiveFrame: buf, width: width, height: height)
        }
    }

    private func processRFB(_ data: Data) {
        do {
            try rfbReceiver?.feed(data)
        } catch {
            closeConnection()
        }
    }

    private func handleHTTP(_ data: Data, headOnly: Bool = false) {
        let reqText = String(data: data, encoding: .utf8) ?? ""
        let firstLine = reqText.split(separator: "\r\n").first ?? reqText.split(separator: "\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"

        let body: String
        let contentType: String
        let status: String

        switch path {
        case "/install.sh":
            status = "200 OK"
            contentType = "text/x-shellscript; charset=utf-8"
            body = LinuxAssets.installScript
        case "/noaqua":
            status = "200 OK"
            contentType = "text/x-shellscript; charset=utf-8"
            body = LinuxAssets.noaquaScript
        case "/noaqua-x11-bridge.c":
            status = "200 OK"
            contentType = "text/plain; charset=utf-8"
            body = LinuxAssets.x11BridgeC
        case "/noaqua-wayland-bridge.c":
            status = "200 OK"
            contentType = "text/plain; charset=utf-8"
            body = LinuxAssets.waylandBridgeC
        case "/health":
            status = "200 OK"
            contentType = "application/json"
            body = "{\"ok\":true,\"service\":\"noAqua\"}\n"
        default:
            status = "200 OK"
            contentType = "text/plain; charset=utf-8"
            body = "noAqua Display Listener\nEndpoints: /install.sh /noaqua /noaqua-x11-bridge.c /noaqua-wayland-bridge.c /health\n"
        }

        let bodyData = Data(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nConnection: close\r\n\r\n"
        var response = Data(header.utf8)
        if !headOnly {
            response.append(bodyData)
        }

        connection.send(content: response, completion: .contentProcessed { [weak self] _ in
            self?.closeConnection()
        })
    }

    private func recordFrameRate() {
        frameCountWindow += 1
        let now = Date()
        let dt = now.timeIntervalSince(lastFPSCheck)
        if dt >= 0.5 {
            fps = Double(frameCountWindow) / dt
            frameCountWindow = 0
            lastFPSCheck = now
            delegate?.sessionDidUpdateMetadata(self)
        }
    }

    private func closeConnection() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        if mode == .nadp || mode == .rfb {
            delegate?.sessionDidDisconnect(self)
        }
        onFinished(id)
    }

    private static func mapToX11Keysym(keyCode: UInt16, unicodeScalar: UInt32) -> UInt32 {
        switch keyCode {
        case 36: return 0xFF0D // Return
        case 48: return 0xFF09 // Tab
        case 49: return 0x0020 // space
        case 51: return 0xFF08 // BackSpace
        case 53: return 0xFF1B // Escape
        case 117: return 0xFFFF // Delete
        case 123: return 0xFF51 // Left
        case 124: return 0xFF53 // Right
        case 125: return 0xFF54 // Down
        case 126: return 0xFF52 // Up
        default: break
        }
        if unicodeScalar >= 0x20 && unicodeScalar <= 0x7E {
            return unicodeScalar
        }
        if unicodeScalar == 13 || unicodeScalar == 10 { return 0xFF0D }
        if unicodeScalar == 9 { return 0xFF09 }
        return 0
    }
}

extension DisplaySession: RFBReceiverDelegate {
    public func rfbSend(_ data: Data) {
        sendRaw(data)
    }

    public func rfbDidInit(name: String, width: Int, height: Int) {
        self.name = name
        self.width = width
        self.height = height
        delegate?.sessionDidUpdateMetadata(self)
    }

    public func rfbDidUpdateFramebuffer(bgra: Data, width: Int, height: Int) {
        self.width = width
        self.height = height
        self.latestBGRA = bgra
        recordFrameRate()
        delegate?.session(self, didReceiveFrame: bgra, width: width, height: height)
    }

    public func rfbDidReceiveServerCutText(_ text: String) {
        // Clipboard sync handled on demand if needed
    }
}

public final class DisplayListener {
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "dev.noaqua.display-listener")
    private var sessionsByID: [String: DisplaySession] = [:]
    public private(set) var port: UInt16 = kNoAquaDefaultPort
    public private(set) var isListening: Bool = false

    private weak var delegate: DisplaySessionDelegate?
    private var onStateChange: ((Bool, String?) -> Void)?

    public init(delegate: DisplaySessionDelegate, onStateChange: @escaping (Bool, String?) -> Void) {
        self.delegate = delegate
        self.onStateChange = onStateChange
    }

    public func start(port: UInt16 = kNoAquaDefaultPort) {
        if isListening && self.port == port && listener != nil {
            onStateChange?(true, nil)
            return
        }
        stop()
        self.port = port
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            onStateChange?(false, "Invalid port \(port)")
            return
        }
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let listener = try NWListener(using: params, on: nwPort)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isListening = true
                    self.onStateChange?(true, nil)
                case .failed(let err):
                    self.isListening = false
                    self.onStateChange?(false, err.localizedDescription)
                case .cancelled:
                    self.isListening = false
                    self.onStateChange?(false, nil)
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in
                guard let self, let delegate = self.delegate else {
                    conn.cancel()
                    return
                }
                let sessionQueue = DispatchQueue(label: "dev.noaqua.session.\(UUID().uuidString.prefix(8))")
                let session = DisplaySession(connection: conn, queue: sessionQueue, delegate: delegate) { [weak self] finishedID in
                    self?.queue.async {
                        self?.sessionsByID.removeValue(forKey: finishedID)
                    }
                }
                self.sessionsByID[session.id] = session
                conn.start(queue: sessionQueue)
                session.start()
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            isListening = false
            onStateChange?(false, error.localizedDescription)
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [weak self] in
            guard let self else { return }
            let active = Array(self.sessionsByID.values)
            self.sessionsByID.removeAll()
            for session in active {
                session.disconnect()
            }
        }
        isListening = false
        onStateChange?(false, nil)
    }
}
