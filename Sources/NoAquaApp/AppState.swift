import AppKit
import Combine
import Foundation
import NoAquaCore

@MainActor
public final class AppState: ObservableObject {
    @Published public var isListening: Bool = false
    @Published public var listenPort: UInt16 = kNoAquaDefaultPort
    @Published public var listenerError: String?
    @Published public var sessions: [DisplaySession] = []
    @Published public var activeSessionID: String?
    @Published public var scaleMode: DisplayScaleMode = .fit
    @Published public var isDemoRunning: Bool = false
    @Published public var statusMessage: String = "Ready"
    @Published public var showSidebar: Bool = true
    @Published public var showSettingsPopover: Bool = false
    @Published public var isImmersive: Bool = false
    @Published public var showImmersiveHint: Bool = false

    public let metalController = MetalDisplayController()
    public let embeddedApps = EmbeddedAppManager()

    private var listener: DisplayListener?
    private var controlServer: ControlSocketServer?
    private var demoClient: DemoClient?

    private var savedFrame: NSRect?
    private var savedLevel: NSWindow.Level?
    private var savedSidebarVisible: Bool = true
    private var savedTitleVisibility: NSWindow.TitleVisibility?
    private var savedTitlebarTransparent: Bool = false
    private var savedCollectionBehavior: NSWindow.CollectionBehavior?
    private var localKeyMonitor: Any?
    private var hintWorkItem: DispatchWorkItem?

    public init() {
        listener = DisplayListener(delegate: self) { [weak self] active, err in
            DispatchQueue.main.async {
                self?.isListening = active
                self?.listenerError = err
                self?.statusMessage = active ? "Listening on port \(self?.listenPort ?? kNoAquaDefaultPort)" : (err ?? "Idle")
            }
        }

        metalController.onPointerEvent = { [weak self] x, y, kind, btn, sx, sy in
            Task { @MainActor in
                self?.activeSession?.sendPointer(x: x, y: y, eventKind: kind, button: btn, scrollX: sx, scrollY: sy)
            }
        }
        metalController.onKeyEvent = { [weak self] keyCode, scalar, isDown, mods in
            Task { @MainActor in
                self?.activeSession?.sendKey(keyCode: keyCode, unicodeScalar: scalar, isDown: isDown, modifiersMask: mods)
            }
        }
        metalController.onResizeEvent = { [weak self] w, h in
            Task { @MainActor in
                self?.activeSession?.sendResize(width: w, height: h, scale: 1)
            }
        }

        controlServer = ControlSocketServer { [weak self] req in
            guard let self else {
                return .failure(id: req.id, error: "App shutting down")
            }
            return await self.handleControlRequest(req)
        }
        controlServer?.start()
    }

    public var activeSession: DisplaySession? {
        guard let id = activeSessionID else { return sessions.first }
        return sessions.first(where: { $0.id == id }) ?? sessions.first
    }

    public var quickInstallCommand: String {
        "curl -fsSL http://host.docker.internal:\(listenPort)/install.sh | sh && noaqua startx"
    }

    public func toggleListening() {
        if isListening {
            stopListening()
        } else {
            startListening(port: listenPort)
        }
    }

    public func startListening(port: UInt16? = nil) {
        let p = port ?? listenPort
        listenPort = p
        listener?.start(port: p)
    }

    public func stopListening() {
        listener?.stop()
        if isDemoRunning {
            stopDemo()
        }
    }

    public func selectSession(_ id: String) {
        activeSessionID = id
        if let s = sessions.first(where: { $0.id == id }), let bgra = s.latestBGRA {
            metalController.updateFrame(bgra: bgra, width: s.width, height: s.height)
        }
    }

    public func disconnectSession(_ id: String) {
        sessions.first(where: { $0.id == id })?.disconnect()
    }

    public func toggleDemo() {
        if isDemoRunning {
            stopDemo()
        } else {
            startDemo()
        }
    }

    public func toggleImmersive() {
        setImmersive(!isImmersive)
    }

    public func setImmersive(_ enabled: Bool) {
        guard enabled != isImmersive else { return }
        guard let window = NSApp.windows.first(where: { $0.isVisible }) ?? NSApp.windows.first else {
            return
        }

        if enabled {
            savedFrame = window.frame
            savedLevel = window.level
            savedSidebarVisible = showSidebar
            savedTitleVisibility = window.titleVisibility
            savedTitlebarTransparent = window.titlebarAppearsTransparent
            savedCollectionBehavior = window.collectionBehavior

            isImmersive = true
            showSidebar = false
            window.toolbar?.isVisible = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true

            NSApp.presentationOptions = [.hideDock, .hideMenuBar]
            let targetScreen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.mainMenuWindow)) + 1)
            window.collectionBehavior.insert([.canJoinAllSpaces, .stationary])
            if let screen = targetScreen {
                window.setFrame(screen.frame, display: true, animate: false)
                let scale = UInt8(max(1, Int(screen.backingScaleFactor)))
                activeSession?.sendResize(width: Int(screen.frame.width), height: Int(screen.frame.height), scale: scale)
            }

            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async { [weak self, weak window] in
                if let mtk = self?.metalController.mtkView {
                    window?.makeFirstResponder(mtk)
                }
            }

            if localKeyMonitor == nil {
                localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let mods = event.modifierFlags.intersection([.control, .option, .command])
                    if mods == [.control, .option, .command] && (event.keyCode == 3 || event.keyCode == 53) {
                        Task { @MainActor in
                            self?.setImmersive(false)
                        }
                        return nil
                    }
                    return event
                }
            }

            hintWorkItem?.cancel()
            showImmersiveHint = true
            let work = DispatchWorkItem { [weak self] in
                self?.showImmersiveHint = false
            }
            hintWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
        } else {
            hintWorkItem?.cancel()
            hintWorkItem = nil
            showImmersiveHint = false
            if let monitor = localKeyMonitor {
                NSEvent.removeMonitor(monitor)
                localKeyMonitor = nil
            }

            NSApp.presentationOptions = []
            window.level = savedLevel ?? .normal
            if let behavior = savedCollectionBehavior {
                window.collectionBehavior = behavior
            }
            window.titleVisibility = savedTitleVisibility ?? .visible
            window.titlebarAppearsTransparent = savedTitlebarTransparent
            window.standardWindowButton(.closeButton)?.isHidden = false
            window.standardWindowButton(.miniaturizeButton)?.isHidden = false
            window.standardWindowButton(.zoomButton)?.isHidden = false
            window.toolbar?.isVisible = true
            if let frame = savedFrame {
                window.setFrame(frame, display: true, animate: false)
            }
            showSidebar = savedSidebarVisible
            isImmersive = false
        }
    }

    public func startDemo() {
        if !isListening {
            startListening(port: listenPort)
        }
        stopDemo()
        let client = DemoClient(host: "127.0.0.1", port: listenPort)
        do {
            try client.start { [weak self] in
                DispatchQueue.main.async {
                    self?.isDemoRunning = false
                }
            }
            demoClient = client
            isDemoRunning = true
            statusMessage = "Demo WM running"
        } catch {
            statusMessage = "Demo failed: \(error.localizedDescription)"
        }
    }

    public func stopDemo() {
        demoClient?.stop()
        demoClient = nil
        isDemoRunning = false
    }

    public func saveScreenshotDialog() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "noaqua-screenshot.png"
        panel.begin { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            _ = self?.captureCanvasPNG(to: url.path)
        }
    }

    public func captureCanvasPNG(to path: String) -> Bool {
        if metalController.capturePNG(to: path) {
            return true
        }
        return captureMainWindowPNG(to: path)
    }

    public func captureMainWindowPNG(to path: String) -> Bool {
        guard let window = NSApp.windows.first(where: { $0.isVisible }),
              let contentView = window.contentView else {
            return false
        }
        let bounds = contentView.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            return false
        }
        contentView.cacheDisplay(in: bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }

    // MARK: - Control RPC

    private func handleControlRequest(_ req: ControlRequest) async -> ControlResponse {
        let params = req.params ?? [:]
        switch req.method {
        case "status":
            let sessList: [ControlValue] = sessions.map { s in
                .object([
                    "id": .string(s.id),
                    "name": .string(s.name),
                    "protocol": .string(s.protocolKind),
                    "width": .int(s.width),
                    "height": .int(s.height),
                    "fps": .double(s.fps),
                    "active": .bool(s.id == activeSession?.id)
                ])
            }
            let appList: [ControlValue] = embeddedApps.embeddedWindows.map { w in
                .object([
                    "windowID": .int(Int(w.windowID)),
                    "title": .string(w.title),
                    "appName": .string(w.appName),
                    "bundleID": .string(w.bundleID),
                    "x": .double(w.frame.origin.x),
                    "y": .double(w.frame.origin.y),
                    "width": .double(w.frame.width),
                    "height": .double(w.frame.height)
                ])
            }
            return .success(id: req.id, result: .object([
                "listening": .bool(isListening),
                "port": .int(Int(listenPort)),
                "demoRunning": .bool(isDemoRunning),
                "immersive": .bool(isImmersive),
                "activeSessionID": activeSession.map { .string($0.id) } ?? .null,
                "sessions": .array(sessList),
                "embeddedApps": .array(appList),
                "permissions": .object([
                    "screenRecording": .bool(embeddedApps.hasScreenRecordingPermission),
                    "accessibility": .bool(embeddedApps.hasAccessibilityPermission)
                ])
            ]))

        case "perms.status":
            embeddedApps.refreshPermissions()
            return .success(id: req.id, result: .object([
                "screenRecording": .bool(embeddedApps.hasScreenRecordingPermission),
                "accessibility": .bool(embeddedApps.hasAccessibilityPermission)
            ]))

        case "perms.request":
            embeddedApps.requestScreenRecordingPermission()
            embeddedApps.requestAccessibilityPermission()
            if !embeddedApps.hasScreenRecordingPermission {
                embeddedApps.openSystemSettings(pane: "screen")
            } else if !embeddedApps.hasAccessibilityPermission {
                embeddedApps.openSystemSettings(pane: "accessibility")
            }
            embeddedApps.refreshPermissions()
            return .success(id: req.id, result: .object([
                "screenRecording": .bool(embeddedApps.hasScreenRecordingPermission),
                "accessibility": .bool(embeddedApps.hasAccessibilityPermission),
                "prompted": .bool(true),
                "note": .string("macOS TCC requires approving permissions in System Settings")
            ]))

        case "window.immerse":
            let mode = (params["mode"]?.stringValue ?? "toggle").lowercased()
            switch mode {
            case "on", "true", "1":
                setImmersive(true)
            case "off", "false", "0":
                setImmersive(false)
            default:
                toggleImmersive()
            }
            return .success(id: req.id, result: .object(["immersive": .bool(isImmersive)]))

        case "listen.start":
            let port = params["port"]?.intValue.map { UInt16(max(1, min(65535, $0))) } ?? listenPort
            startListening(port: port)
            try? await Task.sleep(nanoseconds: 100_000_000)
            return .success(id: req.id, result: .object([
                "listening": .bool(isListening),
                "port": .int(Int(listenPort))
            ]))

        case "listen.stop":
            stopListening()
            return .success(id: req.id, result: .object(["listening": .bool(false)]))

        case "demo.start":
            startDemo()
            return .success(id: req.id, result: .object(["demoRunning": .bool(isDemoRunning)]))

        case "demo.stop":
            stopDemo()
            return .success(id: req.id, result: .object(["demoRunning": .bool(false)]))

        case "session.list":
            let arr: [ControlValue] = sessions.map { s in
                .object([
                    "id": .string(s.id),
                    "name": .string(s.name),
                    "protocol": .string(s.protocolKind),
                    "width": .int(s.width),
                    "height": .int(s.height),
                    "fps": .double(s.fps),
                    "active": .bool(s.id == activeSession?.id)
                ])
            }
            return .success(id: req.id, result: .array(arr))

        case "session.select":
            guard let id = params["id"]?.stringValue else {
                return .failure(id: req.id, error: "Missing 'id'")
            }
            selectSession(id)
            return .success(id: req.id, result: .object(["activeSessionID": .string(activeSession?.id ?? "")]))

        case "session.disconnect":
            let id = params["id"]?.stringValue ?? activeSession?.id
            guard let id else {
                return .failure(id: req.id, error: "No active session")
            }
            disconnectSession(id)
            return .success(id: req.id, result: .object(["disconnected": .string(id)]))

        case "apps.available":
            let list = await embeddedApps.refreshAvailableWindows()
            let arr: [ControlValue] = list.map { w in
                .object([
                    "windowID": .int(Int(w.windowID)),
                    "title": .string(w.title),
                    "appName": .string(w.appName),
                    "bundleID": .string(w.bundleID),
                    "width": .double(w.width),
                    "height": .double(w.height)
                ])
            }
            return .success(id: req.id, result: .object([
                "screenRecording": .bool(embeddedApps.hasScreenRecordingPermission),
                "accessibility": .bool(embeddedApps.hasAccessibilityPermission),
                "error": embeddedApps.lastError.map { .string($0) } ?? .null,
                "windows": .array(arr)
            ]))

        case "apps.embed":
            guard let target = params["target"]?.stringValue else {
                return .failure(id: req.id, error: "Missing 'target'")
            }
            var rect: CGRect? = nil
            if let x = params["x"]?.doubleValue,
               let y = params["y"]?.doubleValue,
               let w = params["w"]?.doubleValue,
               let h = params["h"]?.doubleValue {
                rect = CGRect(x: x, y: y, width: w, height: h)
            }
            do {
                let item = try await embeddedApps.embedWindow(matching: target, frame: rect)
                return .success(id: req.id, result: .object([
                    "windowID": .int(Int(item.windowID)),
                    "title": .string(item.title),
                    "appName": .string(item.appName)
                ]))
            } catch {
                return .failure(id: req.id, error: error.localizedDescription)
            }

        case "apps.unembed":
            guard let wid = params["windowID"]?.intValue else {
                return .failure(id: req.id, error: "Missing 'windowID'")
            }
            embeddedApps.unembedWindow(UInt32(wid))
            return .success(id: req.id, result: .object(["windowID": .int(wid)]))

        case "apps.move":
            guard let wid = params["windowID"]?.intValue,
                  let x = params["x"]?.doubleValue,
                  let y = params["y"]?.doubleValue else {
                return .failure(id: req.id, error: "Missing windowID/x/y")
            }
            let existing = embeddedApps.embeddedWindows.first(where: { $0.windowID == UInt32(wid) })?.frame
            let w = params["w"]?.doubleValue ?? existing?.width ?? 640
            let h = params["h"]?.doubleValue ?? existing?.height ?? 480
            embeddedApps.moveWindow(UInt32(wid), to: CGRect(x: x, y: y, width: w, height: h))
            return .success(id: req.id, result: .object(["windowID": .int(wid)]))

        case "apps.launch":
            guard let name = params["name"]?.stringValue else {
                return .failure(id: req.id, error: "Missing 'name'")
            }
            let embed = params["embed"]?.boolValue ?? false
            do {
                let launched = try await embeddedApps.launchApp(named: name, embedAfter: embed)
                return .success(id: req.id, result: .object(["launched": .string(launched)]))
            } catch {
                return .failure(id: req.id, error: error.localizedDescription)
            }

        case "input.click":
            let x = params["x"]?.intValue ?? 0
            let y = params["y"]?.intValue ?? 0
            let btnStr = params["button"]?.stringValue ?? "left"
            let btn: UInt8 = btnStr == "right" ? 1 : (btnStr == "middle" ? 2 : 0)
            let target = params["target"]?.stringValue ?? "active"
            if target.hasPrefix("app:"), let wid = UInt32(target.dropFirst(4)) {
                embeddedApps.forwardPointer(windowID: wid, localX: CGFloat(x), localY: CGFloat(y), kind: .down, button: btn)
                embeddedApps.forwardPointer(windowID: wid, localX: CGFloat(x), localY: CGFloat(y), kind: .up, button: btn)
                return .success(id: req.id, result: .object(["target": .string(target)]))
            }
            if target == "active", let wid = embeddedApps.focusedWindowID, activeSession == nil {
                embeddedApps.forwardPointer(windowID: wid, localX: CGFloat(x), localY: CGFloat(y), kind: .down, button: btn)
                embeddedApps.forwardPointer(windowID: wid, localX: CGFloat(x), localY: CGFloat(y), kind: .up, button: btn)
                return .success(id: req.id, result: .object(["target": .string("app:\(wid)")]))
            }
            guard let session = activeSession else {
                return .failure(id: req.id, error: "No active session")
            }
            session.sendPointer(x: x, y: y, eventKind: .down, button: btn)
            session.sendPointer(x: x, y: y, eventKind: .up, button: btn)
            return .success(id: req.id, result: .object(["x": .int(x), "y": .int(y)]))

        case "input.move":
            let x = params["x"]?.intValue ?? 0
            let y = params["y"]?.intValue ?? 0
            guard let session = activeSession else {
                return .failure(id: req.id, error: "No active session")
            }
            session.sendPointer(x: x, y: y, eventKind: .move)
            return .success(id: req.id, result: .object(["x": .int(x), "y": .int(y)]))

        case "input.scroll":
            let x = params["x"]?.intValue ?? 0
            let y = params["y"]?.intValue ?? 0
            let dx = Int16(params["dx"]?.intValue ?? 0)
            let dy = Int16(params["dy"]?.intValue ?? 0)
            guard let session = activeSession else {
                return .failure(id: req.id, error: "No active session")
            }
            session.sendPointer(x: x, y: y, eventKind: .scroll, scrollX: dx, scrollY: dy)
            return .success(id: req.id, result: .object(["dx": .int(Int(dx)), "dy": .int(Int(dy))]))

        case "input.type":
            let text = params["text"]?.stringValue ?? ""
            let target = params["target"]?.stringValue ?? "active"
            if target.hasPrefix("app:"), let wid = UInt32(target.dropFirst(4)) {
                embeddedApps.forwardText(windowID: wid, text: text)
                return .success(id: req.id, result: .object(["typed": .int(text.count)]))
            }
            guard let session = activeSession else {
                return .failure(id: req.id, error: "No active session")
            }
            for scalar in text.unicodeScalars {
                let kc = Self.virtualKeyCode(for: scalar)
                session.sendKey(keyCode: kc, unicodeScalar: scalar.value, isDown: true, modifiersMask: 0)
                session.sendKey(keyCode: kc, unicodeScalar: scalar.value, isDown: false, modifiersMask: 0)
            }
            return .success(id: req.id, result: .object(["typed": .int(text.count)]))

        case "input.key":
            let keyName = params["key"]?.stringValue ?? ""
            let mods = UInt8(params["modifiers"]?.intValue ?? 0)
            let (kc, scalar) = Self.resolveKey(named: keyName)
            let target = params["target"]?.stringValue ?? "active"
            if target.hasPrefix("app:"), let wid = UInt32(target.dropFirst(4)) {
                embeddedApps.forwardKey(windowID: wid, keyCode: kc, isDown: true)
                embeddedApps.forwardKey(windowID: wid, keyCode: kc, isDown: false)
                return .success(id: req.id, result: .object(["key": .string(keyName)]))
            }
            guard let session = activeSession else {
                return .failure(id: req.id, error: "No active session")
            }
            session.sendKey(keyCode: kc, unicodeScalar: scalar, isDown: true, modifiersMask: mods)
            session.sendKey(keyCode: kc, unicodeScalar: scalar, isDown: false, modifiersMask: mods)
            return .success(id: req.id, result: .object(["key": .string(keyName)]))

        case "screenshot":
            let path = params["path"]?.stringValue ?? "/tmp/noaqua-screenshot.png"
            let target = params["target"]?.stringValue ?? "canvas"
            let ok: Bool
            if target == "window" {
                ok = captureMainWindowPNG(to: path)
            } else if target.hasPrefix("app:"), let wid = UInt32(target.dropFirst(4)) {
                ok = embeddedApps.capturePNG(windowID: wid, to: path)
            } else if target == "session" {
                ok = metalController.capturePNG(to: path)
            } else {
                ok = captureCanvasPNG(to: path)
            }
            if ok {
                return .success(id: req.id, result: .object(["path": .string(path)]))
            } else {
                return .failure(id: req.id, error: "Failed to capture screenshot for target '\(target)'")
            }

        default:
            return .failure(id: req.id, error: "Unknown method '\(req.method)'")
        }
    }

    private static func virtualKeyCode(for scalar: UnicodeScalar) -> UInt16 {
        switch scalar.value {
        case 10, 13: return 36 // Return
        case 9: return 48      // Tab
        case 32: return 49     // Space
        case 8, 127: return 51 // BackSpace
        case 27: return 53     // Escape
        default: return 0
        }
    }

    private static func resolveKey(named name: String) -> (UInt16, UInt32) {
        switch name.lowercased() {
        case "return", "enter": return (36, 13)
        case "tab": return (48, 9)
        case "space": return (49, 32)
        case "backspace", "delete": return (51, 8)
        case "escape", "esc": return (53, 27)
        case "left": return (123, 0)
        case "right": return (124, 0)
        case "down": return (125, 0)
        case "up": return (126, 0)
        default:
            let scalar = name.unicodeScalars.first?.value ?? 0
            return (0, scalar)
        }
    }
}

extension AppState: DisplaySessionDelegate {
    nonisolated public func sessionDidConnect(_ session: DisplaySession) {
        Task { @MainActor in
            if !sessions.contains(where: { $0.id == session.id }) {
                sessions.append(session)
            }
            if activeSessionID == nil {
                activeSessionID = session.id
            }
            statusMessage = "Connected: \(session.name)"
        }
    }

    nonisolated public func sessionDidUpdateMetadata(_ session: DisplaySession) {
        Task { @MainActor in
            objectWillChange.send()
            if activeSession?.id == session.id {
                statusMessage = "\(session.name) (\(session.protocolKind)) • \(session.width)×\(session.height)"
            }
        }
    }

    nonisolated public func session(_ session: DisplaySession, didReceiveFrame bgra: Data, width: Int, height: Int) {
        Task { @MainActor in
            if activeSession?.id == session.id {
                metalController.updateFrame(bgra: bgra, width: width, height: height)
            }
        }
    }

    nonisolated public func sessionDidDisconnect(_ session: DisplaySession) {
        Task { @MainActor in
            sessions.removeAll(where: { $0.id == session.id })
            if activeSessionID == session.id {
                activeSessionID = sessions.first?.id
                if let next = activeSession, let bgra = next.latestBGRA {
                    metalController.updateFrame(bgra: bgra, width: next.width, height: next.height)
                } else {
                    metalController.clearFrame()
                    statusMessage = isListening ? "Listening on port \(listenPort)" : "Idle"
                }
            }
        }
    }
}
