import Darwin
import Foundation
import NoAquaCore

struct CLIError: Error, LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func sendRPC(method: String, params: [String: ControlValue]? = nil, socketPath: String = kNoAquaSocketPath) throws -> ControlResponse {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw CLIError(message: "Failed to create Unix socket")
    }
    defer { close(fd) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let utf8 = socketPath.utf8CString
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard utf8.count <= maxLen else {
        throw CLIError(message: "Socket path too long")
    }
    _ = utf8.withUnsafeBufferPointer { buf in
        memcpy(&addr.sun_path, buf.baseAddress, buf.count)
    }

    let connResult = withUnsafePointer(to: &addr) { ptr -> Int32 in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
            Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connResult == 0 else {
        throw CLIError(message: "Cannot connect to noAqua.app at \(socketPath). Is noAqua.app running?")
    }

    let req = ControlRequest(method: method, params: params)
    var payload = try JSONEncoder().encode(req)
    payload.append(0x0A)
    try payload.withUnsafeBytes { ptr in
        guard let base = ptr.baseAddress else { return }
        var sent = 0
        while sent < payload.count {
            let n = send(fd, base.advanced(by: sent), payload.count - sent, 0)
            if n <= 0 {
                throw CLIError(message: "Failed writing to control socket")
            }
            sent += n
        }
    }

    var respData = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while true {
        let n = recv(fd, &buf, buf.count, 0)
        if n <= 0 { break }
        respData.append(buf, count: n)
        if respData.contains(0x0A) { break }
    }

    guard let line = String(data: respData, encoding: .utf8)?
        .split(separator: "\n")
        .first
        .map(String.init),
          let lineData = line.data(using: .utf8) else {
        throw CLIError(message: "Empty response from noAqua.app")
    }

    return try JSONDecoder().decode(ControlResponse.self, from: lineData)
}

func printResponse(_ resp: ControlResponse, asJSON: Bool) throws {
    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(resp)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        if !resp.ok {
            exit(1)
        }
        return
    }
    if !resp.ok {
        fputs("error: \(resp.error ?? "unknown error")\n", stderr)
        exit(1)
    }
    if let res = resp.result {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(res)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    } else {
        print("ok")
    }
}

func printUsage() {
    print("""
    noaqua - control noAqua.app, stream WMs/DEs, and automate embedded macOS apps

    Usage:
      noaqua status [--json]
      noaqua perms [status|request] [--json]
      noaqua listen [--port 7770]
      noaqua unlisten
      noaqua stop
      noaqua immerse [on|off|toggle] [--json]
      noaqua demo [--host 127.0.0.1] [--port 7770]
      noaqua startx [wm] [--display :99] [--geom WxH] [--port 7770] [--ssh user@host] [--docker container]
      noaqua startzui [args...] [--display :99] [--geom WxH] [--port 7770] [--ssh user@host] [--docker container]
      noaqua startwayland [compositor] [--geom WxH] [--port 7770] [--ssh user@host] [--docker container]
      noaqua starthyprland [args...] [--geom WxH] [--port 7770] [--ssh user@host] [--docker container]
      noaqua start <cmd>

      noaqua apps list [--json]
      noaqua apps embed <nameOrWindowId> [--x X --y Y --w W --h H]
      noaqua apps unembed <windowId>
      noaqua apps launch <AppName> [--embed]
      noaqua apps move <windowId> <x> <y> [--w W --h H]

      noaqua click <x> <y> [--button left|right|middle] [--target active|session|app:<id>]
      noaqua move <x> <y>
      noaqua scroll <x> <y> <dx> <dy>
      noaqua type <text> [--target active|session|app:<id>]
      noaqua key <key> [--cmd] [--ctrl] [--alt] [--shift] [--target active|session|app:<id>]
      noaqua screenshot [path] [--target canvas|session|window|app:<id>]
    """)
}

func parseOption(_ args: [String], flag: String) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

func positionalArgs(_ args: [String], valueFlags: Set<String>, boolFlags: Set<String>) -> [String] {
    var out: [String] = []
    var i = 0
    while i < args.count {
        let a = args[i]
        if valueFlags.contains(a) {
            i += 2
            continue
        }
        if boolFlags.contains(a) {
            i += 1
            continue
        }
        out.append(a)
        i += 1
    }
    return out
}

func ensureAppRunning(socketPath: String = kNoAquaSocketPath) throws {
    if access(socketPath, F_OK) == 0 {
        if (try? sendRPC(method: "status", socketPath: socketPath)) != nil {
            return
        }
    }
    let fm = FileManager.default
    let candidates = [
        "/Applications/noAqua.app",
        "/Users/xavi/Downloads/Projects/Antigravity/noAqua/build/noAqua.app"
    ]
    guard let appPath = candidates.first(where: { fm.fileExists(atPath: $0) }) else {
        throw CLIError(message: "noAqua.app is not running and could not be found in /Applications/noAqua.app")
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    proc.arguments = ["-a", appPath]
    try proc.run()
    proc.waitUntilExit()

    for _ in 0..<40 {
        usleep(100_000)
        if (try? sendRPC(method: "status", socketPath: socketPath)) != nil {
            return
        }
    }
    throw CLIError(message: "Launched noAqua.app, but control socket \(socketPath) did not become ready in time")
}

func findExecutable(_ name: String, extraPaths: [String] = []) -> String? {
    let fm = FileManager.default
    if name.contains("/") {
        return fm.isExecutableFile(atPath: name) ? name : nil
    }
    var dirs: [String] = extraPaths
    if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
        dirs.append(contentsOf: pathEnv.split(separator: ":").map(String.init))
    }
    dirs.append(contentsOf: [
        NSHomeDirectory() + "/.local/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "/opt/X11/bin",
        "/Applications/noAqua.app/Contents/Resources",
        "/Users/xavi/Downloads/Projects/Antigravity/noAqua/build"
    ])
    for dir in dirs {
        let candidate = (dir as NSString).appendingPathComponent(name)
        if fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
    }
    return nil
}

private var activeCleanupProcesses: [Process] = []

func runLocalX11Session(wmCommand: String, sessionName: String, display: String, geom: String, port: Int) throws -> Int32 {
    guard let xvfbPath = findExecutable("Xvfb", extraPaths: ["/opt/X11/bin"]) else {
        throw CLIError(message: "Xvfb not found (checked /opt/X11/bin/Xvfb and PATH). Install XQuartz Xvfb libraries or use --ssh / --docker.")
    }
    guard let bridgePath = findExecutable("noaqua-x11-bridge") else {
        throw CLIError(message: "noaqua-x11-bridge not found. Rebuild noAqua via ./scripts/build-app.sh.")
    }

    try ensureAppRunning()
    _ = try sendRPC(method: "listen.start", params: ["port": .int(port)])

    let xvfbLog = FileHandle(forWritingAtPath: "/dev/null") ?? FileHandle.nullDevice
    let xvfbProc = Process()
    xvfbProc.executableURL = URL(fileURLWithPath: xvfbPath)
    xvfbProc.arguments = [display, "-screen", "0", "\(geom)x24", "-ac", "+render", "-noreset"]
    if let logData = FileManager.default.createFile(atPath: "/tmp/noaqua-xvfb.log", contents: nil) ? FileHandle(forWritingAtPath: "/tmp/noaqua-xvfb.log") : nil {
        xvfbProc.standardOutput = logData
        xvfbProc.standardError = logData
    } else {
        xvfbProc.standardOutput = xvfbLog
        xvfbProc.standardError = xvfbLog
    }
    try xvfbProc.run()
    usleep(500_000)

    var wmEnv = ProcessInfo.processInfo.environment
    wmEnv["DISPLAY"] = display
    let wmProc = Process()
    wmProc.executableURL = URL(fileURLWithPath: "/bin/sh")
    wmProc.arguments = ["-c", wmCommand]
    wmProc.environment = wmEnv
    if FileManager.default.createFile(atPath: "/tmp/noaqua-wm.log", contents: nil),
       let wmLog = FileHandle(forWritingAtPath: "/tmp/noaqua-wm.log") {
        wmProc.standardOutput = wmLog
        wmProc.standardError = wmLog
    }
    try wmProc.run()
    usleep(400_000)

    let bridgeProc = Process()
    bridgeProc.executableURL = URL(fileURLWithPath: bridgePath)
    bridgeProc.arguments = ["--display", display, "--host", "127.0.0.1", "--port", String(port), "--name", sessionName]
    bridgeProc.standardInput = FileHandle.standardInput
    bridgeProc.standardOutput = FileHandle.standardOutput
    bridgeProc.standardError = FileHandle.standardError

    activeCleanupProcesses = [bridgeProc, wmProc, xvfbProc]
    signal(SIGINT) { _ in
        for p in activeCleanupProcesses where p.isRunning { p.terminate() }
        exit(130)
    }
    signal(SIGTERM) { _ in
        for p in activeCleanupProcesses where p.isRunning { p.terminate() }
        exit(143)
    }

    defer {
        if wmProc.isRunning { wmProc.terminate() }
        if xvfbProc.isRunning { xvfbProc.terminate() }
    }

    try bridgeProc.run()
    bridgeProc.waitUntilExit()
    return bridgeProc.terminationStatus
}

func runInteractiveProcess(_ executable: String, _ arguments: [String]) throws -> Int32 {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    proc.standardInput = FileHandle.standardInput
    proc.standardOutput = FileHandle.standardOutput
    proc.standardError = FileHandle.standardError
    try proc.run()
    proc.waitUntilExit()
    return proc.terminationStatus
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard let cmd = args.first else {
        printUsage()
        return
    }
    let rest = Array(args.dropFirst())
    let asJSON = rest.contains("--json")

    switch cmd {
    case "-h", "--help", "help":
        printUsage()

    case "status":
        let resp = try sendRPC(method: "status")
        try printResponse(resp, asJSON: asJSON)

    case "perms":
        let pos = positionalArgs(rest, valueFlags: [], boolFlags: ["--json"])
        let sub = pos.first ?? "status"
        switch sub {
        case "status":
            let resp = try sendRPC(method: "perms.status")
            try printResponse(resp, asJSON: asJSON)
        case "request":
            let resp = try sendRPC(method: "perms.request")
            try printResponse(resp, asJSON: asJSON)
        default:
            throw CLIError(message: "Usage: noaqua perms [status|request] [--json]")
        }

    case "listen":
        try ensureAppRunning()
        var params: [String: ControlValue] = [:]
        if let pStr = parseOption(rest, flag: "--port"), let p = Int(pStr) {
            params["port"] = .int(p)
        }
        let resp = try sendRPC(method: "listen.start", params: params)
        try printResponse(resp, asJSON: asJSON)

    case "stop", "unlisten":
        let resp = try sendRPC(method: "listen.stop")
        try printResponse(resp, asJSON: asJSON)

    case "immerse":
        try ensureAppRunning()
        let pos = positionalArgs(rest, valueFlags: [], boolFlags: ["--json"])
        let mode = pos.first ?? "toggle"
        let resp = try sendRPC(method: "window.immerse", params: ["mode": .string(mode)])
        try printResponse(resp, asJSON: asJSON)

    case "demo":
        let host = parseOption(rest, flag: "--host") ?? "127.0.0.1"
        let port = UInt16(parseOption(rest, flag: "--port") ?? "7770") ?? kNoAquaDefaultPort
        let client = DemoClient(host: host, port: port)
        let sem = DispatchSemaphore(value: 0)
        try client.start {
            sem.signal()
        }
        print("Streaming demo-wm to \(host):\(port) (Ctrl+C to stop)...")
        sem.wait()

    case "startwayland", "starthyprland":
        let port = Int(parseOption(rest, flag: "--port") ?? "7770") ?? Int(kNoAquaDefaultPort)
        let sshTarget = parseOption(rest, flag: "--ssh")
        let dockerTarget = parseOption(rest, flag: "--docker")
        let geom = parseOption(rest, flag: "--geom") ?? "1280x800"

        try ensureAppRunning()
        _ = try sendRPC(method: "listen.start", params: ["port": .int(port)])

        let pos = positionalArgs(rest, valueFlags: ["--port", "--ssh", "--docker", "--geom"], boolFlags: ["--json"])
        let argsStr = pos.joined(separator: " ")
        var remoteCmd = "noaqua \(cmd)"
        if !argsStr.isEmpty { remoteCmd += " \(argsStr)" }
        remoteCmd += " --host 127.0.0.1 --port \(port) --geom \(geom)"

        if let sshTarget {
            let innerCmd = dockerTarget.map { "docker exec -it \($0) \(remoteCmd)" } ?? remoteCmd
            let code = try runInteractiveProcess("/usr/bin/ssh", ["-t", "-R", "\(port):127.0.0.1:\(port)", sshTarget, innerCmd])
            exit(code)
        } else if let dockerTarget {
            var localDockerCmd = "noaqua \(cmd)"
            if !argsStr.isEmpty { localDockerCmd += " \(argsStr)" }
            localDockerCmd += " --host host.docker.internal --port \(port) --geom \(geom)"
            let code = try runInteractiveProcess("/usr/bin/env", ["docker", "exec", "-it", dockerTarget, "sh", "-lc", localDockerCmd])
            exit(code)
        }

        print("""
        noAqua.app is running and listening on port \(port) for Wayland/Hyprland streams.

        From macOS via SSH or Docker:
          noaqua \(cmd) --ssh user@host [--docker container]
          noaqua \(cmd) --docker <alpine-container>

        Or inside an Alpine/Linux container:
          curl -fsSL https://random.mandrusia.tech/install.sh | sh
          noaqua install-deps --hyprland
          noaqua \(cmd)\(argsStr.isEmpty ? "" : " \(argsStr)")
        """)

    case "startx", "startzui", "start":
        let port = Int(parseOption(rest, flag: "--port") ?? "7770") ?? Int(kNoAquaDefaultPort)
        let sshTarget = parseOption(rest, flag: "--ssh")
        let dockerTarget = parseOption(rest, flag: "--docker")
        let geom = parseOption(rest, flag: "--geom") ?? "1280x800"
        let display = parseOption(rest, flag: "--display") ?? ":99"

        try ensureAppRunning()
        _ = try sendRPC(method: "listen.start", params: ["port": .int(port)])

        let pos = positionalArgs(rest, valueFlags: ["--port", "--ssh", "--docker", "--geom", "--display"], boolFlags: ["--json"])
        let wm = pos.joined(separator: " ")
        let sub = cmd == "startzui" ? "startzui" : "startx"

        if let sshTarget {
            var remoteCmd = "noaqua \(sub)"
            if !wm.isEmpty { remoteCmd += " \(wm)" }
            remoteCmd += " --host 127.0.0.1 --port \(port) --geom \(geom)"
            let innerCmd = dockerTarget.map { "docker exec -it \($0) \(remoteCmd)" } ?? remoteCmd
            let code = try runInteractiveProcess("/usr/bin/ssh", ["-t", "-R", "\(port):127.0.0.1:\(port)", sshTarget, innerCmd])
            exit(code)
        } else if let dockerTarget {
            var localDockerCmd = "noaqua \(sub)"
            if !wm.isEmpty { localDockerCmd += " \(wm)" }
            localDockerCmd += " --host host.docker.internal --port \(port) --geom \(geom)"
            let code = try runInteractiveProcess("/usr/bin/env", ["docker", "exec", "-it", dockerTarget, "sh", "-lc", localDockerCmd])
            exit(code)
        }

        if cmd == "startzui" {
            if let zuiPath = findExecutable("zuiwm") ?? findExecutable("startzui") ?? findExecutable("zui") {
                let fullCmd = wm.isEmpty ? zuiPath : "\(zuiPath) \(wm)"
                let code = try runLocalX11Session(wmCommand: fullCmd, sessionName: "zuiwm", display: display, geom: geom, port: port)
                exit(code)
            }
            print("""
            noAqua.app is running and listening on port \(port).
            No local zuiwm/startzui/zui binary was found in PATH on macOS.

            Run locally once zuiwm is installed, or stream from a remote host / container:
              noaqua startzui --ssh user@host [--docker container]
              noaqua demo   # built-in local test WM
            """)
            return
        }

        if !wm.isEmpty {
            let sessionName = (wm.split(separator: " ").first.map(String.init) as NSString?)?.lastPathComponent ?? "x11-wm"
            let code = try runLocalX11Session(wmCommand: wm, sessionName: sessionName, display: display, geom: geom, port: port)
            exit(code)
        }

        print("""
        noAqua.app is running and listening on port \(port).

        Run a local WM/app on macOS without XQuartz GUI:
          noaqua startx /opt/X11/bin/xterm
          noaqua startx <path-to-wm>

        Or connect a remote host / container:
          noaqua startx --ssh user@host [--docker container]

        Or launch the built-in test WM:
          noaqua demo
        """)

    case "apps":
        guard let sub = rest.first else {
            throw CLIError(message: "Usage: noaqua apps <list|embed|unembed|launch|move>")
        }
        let subArgs = Array(rest.dropFirst())
        switch sub {
        case "list":
            let resp = try sendRPC(method: "apps.available")
            try printResponse(resp, asJSON: asJSON)

        case "embed":
            let pos = positionalArgs(subArgs, valueFlags: ["--x", "--y", "--w", "--h"], boolFlags: ["--json"])
            guard let target = pos.first else {
                throw CLIError(message: "Usage: noaqua apps embed <nameOrWindowId>")
            }
            var params: [String: ControlValue] = ["target": .string(target)]
            if let x = Double(parseOption(subArgs, flag: "--x") ?? ""),
               let y = Double(parseOption(subArgs, flag: "--y") ?? ""),
               let w = Double(parseOption(subArgs, flag: "--w") ?? ""),
               let h = Double(parseOption(subArgs, flag: "--h") ?? "") {
                params["x"] = .double(x)
                params["y"] = .double(y)
                params["w"] = .double(w)
                params["h"] = .double(h)
            }
            let resp = try sendRPC(method: "apps.embed", params: params)
            try printResponse(resp, asJSON: asJSON)

        case "unembed":
            guard let widStr = subArgs.first, let wid = Int(widStr) else {
                throw CLIError(message: "Usage: noaqua apps unembed <windowId>")
            }
            let resp = try sendRPC(method: "apps.unembed", params: ["windowID": .int(wid)])
            try printResponse(resp, asJSON: asJSON)

        case "launch":
            let pos = positionalArgs(subArgs, valueFlags: [], boolFlags: ["--embed", "--json"])
            guard let name = pos.first else {
                throw CLIError(message: "Usage: noaqua apps launch <AppName> [--embed]")
            }
            let embed = subArgs.contains("--embed")
            let resp = try sendRPC(method: "apps.launch", params: ["name": .string(name), "embed": .bool(embed)])
            try printResponse(resp, asJSON: asJSON)

        case "move":
            let pos = positionalArgs(subArgs, valueFlags: ["--w", "--h"], boolFlags: ["--json"])
            guard pos.count >= 3, let wid = Int(pos[0]), let x = Double(pos[1]), let y = Double(pos[2]) else {
                throw CLIError(message: "Usage: noaqua apps move <windowId> <x> <y> [--w W --h H]")
            }
            var params: [String: ControlValue] = [
                "windowID": .int(wid),
                "x": .double(x),
                "y": .double(y)
            ]
            if let w = Double(parseOption(subArgs, flag: "--w") ?? "") { params["w"] = .double(w) }
            if let h = Double(parseOption(subArgs, flag: "--h") ?? "") { params["h"] = .double(h) }
            let resp = try sendRPC(method: "apps.move", params: params)
            try printResponse(resp, asJSON: asJSON)

        default:
            throw CLIError(message: "Unknown apps subcommand '\(sub)'")
        }

    case "click":
        let pos = positionalArgs(rest, valueFlags: ["--button", "--target"], boolFlags: ["--json"])
        guard pos.count >= 2, let x = Int(pos[0]), let y = Int(pos[1]) else {
            throw CLIError(message: "Usage: noaqua click <x> <y>")
        }
        let button = parseOption(rest, flag: "--button") ?? "left"
        let target = parseOption(rest, flag: "--target") ?? "active"
        let resp = try sendRPC(method: "input.click", params: [
            "x": .int(x), "y": .int(y), "button": .string(button), "target": .string(target)
        ])
        try printResponse(resp, asJSON: asJSON)

    case "move":
        let pos = positionalArgs(rest, valueFlags: [], boolFlags: ["--json"])
        guard pos.count >= 2, let x = Int(pos[0]), let y = Int(pos[1]) else {
            throw CLIError(message: "Usage: noaqua move <x> <y>")
        }
        let resp = try sendRPC(method: "input.move", params: ["x": .int(x), "y": .int(y)])
        try printResponse(resp, asJSON: asJSON)

    case "scroll":
        let pos = positionalArgs(rest, valueFlags: [], boolFlags: ["--json"])
        guard pos.count >= 4, let x = Int(pos[0]), let y = Int(pos[1]), let dx = Int(pos[2]), let dy = Int(pos[3]) else {
            throw CLIError(message: "Usage: noaqua scroll <x> <y> <dx> <dy>")
        }
        let resp = try sendRPC(method: "input.scroll", params: [
            "x": .int(x), "y": .int(y), "dx": .int(dx), "dy": .int(dy)
        ])
        try printResponse(resp, asJSON: asJSON)

    case "type":
        let pos = positionalArgs(rest, valueFlags: ["--target"], boolFlags: ["--json"])
        guard !pos.isEmpty else {
            throw CLIError(message: "Usage: noaqua type <text>")
        }
        let text = pos.joined(separator: " ")
        let target = parseOption(rest, flag: "--target") ?? "active"
        let resp = try sendRPC(method: "input.type", params: ["text": .string(text), "target": .string(target)])
        try printResponse(resp, asJSON: asJSON)

    case "key":
        let pos = positionalArgs(rest, valueFlags: ["--target"], boolFlags: ["--cmd", "--ctrl", "--alt", "--shift", "--json"])
        guard let key = pos.first else {
            throw CLIError(message: "Usage: noaqua key <key>")
        }
        var mods = 0
        if rest.contains("--shift") { mods |= 1 << 0 }
        if rest.contains("--ctrl") { mods |= 1 << 1 }
        if rest.contains("--alt") { mods |= 1 << 2 }
        if rest.contains("--cmd") { mods |= 1 << 3 }
        let target = parseOption(rest, flag: "--target") ?? "active"
        let resp = try sendRPC(method: "input.key", params: [
            "key": .string(key), "modifiers": .int(mods), "target": .string(target)
        ])
        try printResponse(resp, asJSON: asJSON)

    case "screenshot":
        let pos = positionalArgs(rest, valueFlags: ["--target"], boolFlags: ["--json"])
        let path = pos.first ?? "/tmp/noaqua-screenshot.png"
        let target = parseOption(rest, flag: "--target") ?? "canvas"
        let resp = try sendRPC(method: "screenshot", params: ["path": .string(path), "target": .string(target)])
        try printResponse(resp, asJSON: asJSON)

    default:
        throw CLIError(message: "Unknown command '\(cmd)'")
    }
}

do {
    try run()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
