import Darwin
import Foundation
import NoAquaCore

public final class ControlSocketServer {
    private let socketPath: String
    private var listenFD: Int32 = -1
    private let queue = DispatchQueue(label: "dev.noaqua.control-socket", attributes: .concurrent)
    private var isRunning = false
    private let handler: (ControlRequest) async -> ControlResponse

    public init(socketPath: String = kNoAquaSocketPath, handler: @escaping (ControlRequest) async -> ControlResponse) {
        self.socketPath = socketPath
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() {
        guard !isRunning else { return }
        unlink(socketPath)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
        let utf8 = socketPath.utf8CString
        guard utf8.count <= maxLen else {
            close(fd)
            return
        }
        _ = utf8.withUnsafeBufferPointer { buf in
            memcpy(&addr.sun_path, buf.baseAddress, buf.count)
        }

        let bindResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 16) == 0 else {
            close(fd)
            return
        }

        self.listenFD = fd
        self.isRunning = true

        queue.async { [weak self] in
            self?.acceptLoop()
        }
    }

    public func stop() {
        isRunning = false
        if listenFD >= 0 {
            close(listenFD)
            listenFD = -1
        }
        unlink(socketPath)
    }

    private func acceptLoop() {
        while isRunning && listenFD >= 0 {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EINTR { continue }
                break
            }
            queue.async { [weak self] in
                self?.handleClient(clientFD)
            }
        }
    }

    private func handleClient(_ fd: Int32) {
        defer { close(fd) }
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { break }
            data.append(buf, count: n)
            if data.contains(0x0A) { break }
        }

        guard let line = String(data: data, encoding: .utf8)?
            .split(separator: "\n")
            .first
            .map(String.init),
              let reqData = line.data(using: .utf8) else {
            return
        }

        let response: ControlResponse
        if let req = try? JSONDecoder().decode(ControlRequest.self, from: reqData) {
            let sem = DispatchSemaphore(value: 0)
            var result: ControlResponse = .failure(id: req.id, error: "Unhandled")
            Task {
                result = await self.handler(req)
                sem.signal()
            }
            sem.wait()
            response = result
        } else {
            response = .failure(id: "unknown", error: "Invalid JSON request")
        }

        if var respData = try? JSONEncoder().encode(response) {
            respData.append(0x0A)
            respData.withUnsafeBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                var sent = 0
                while sent < respData.count {
                    let w = send(fd, base.advanced(by: sent), respData.count - sent, 0)
                    if w <= 0 { break }
                    sent += w
                }
            }
        }
    }
}
