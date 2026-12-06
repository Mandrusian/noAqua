import AppKit
import ApplicationServices
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit
import NoAquaCore

public struct AvailableWindowInfo: Identifiable, Codable, Equatable {
    public var windowID: UInt32
    public var title: String
    public var appName: String
    public var bundleID: String
    public var pid: Int32
    public var width: Double
    public var height: Double

    public var id: UInt32 { windowID }
}

public final class EmbeddedWindowItem: ObservableObject, Identifiable {
    public let id: UInt32
    public let windowID: UInt32
    public let title: String
    public let appName: String
    public let bundleID: String
    public let pid: Int32

    @Published public var frame: CGRect
    @Published public var latestImage: CGImage?
    @Published public var statusNote: String?

    fileprivate var stream: SCStream?
    fileprivate var streamOutput: EmbeddedStreamOutput?

    public init(windowID: UInt32, title: String, appName: String, bundleID: String, pid: Int32, frame: CGRect) {
        self.id = windowID
        self.windowID = windowID
        self.title = title
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.frame = frame
    }
}

private final class EmbeddedStreamOutput: NSObject, SCStreamOutput {
    private let ciContext = CIContext(options: nil)
    private let onImage: (CGImage) -> Void

    init(onImage: @escaping (CGImage) -> Void) {
        self.onImage = onImage
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        guard let imageBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvImageBuffer: imageBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0,
              let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }
        DispatchQueue.main.async {
            self.onImage(cgImage)
        }
    }
}

@MainActor
public final class EmbeddedAppManager: ObservableObject {
    @Published public private(set) var embeddedWindows: [EmbeddedWindowItem] = []
    @Published public private(set) var availableWindows: [AvailableWindowInfo] = []
    @Published public private(set) var focusedWindowID: UInt32?
    @Published public private(set) var hasScreenRecordingPermission: Bool = false
    @Published public private(set) var hasAccessibilityPermission: Bool = false
    @Published public private(set) var lastError: String?

    private let captureQueue = DispatchQueue(label: "dev.noaqua.sck-capture", qos: .userInteractive)

    public init() {
        refreshPermissions()
    }

    public func refreshPermissions() {
        hasScreenRecordingPermission = CGPreflightScreenCaptureAccess()
        hasAccessibilityPermission = AXIsProcessTrusted()
    }

    public func requestScreenRecordingPermission() {
        _ = CGRequestScreenCaptureAccess()
        refreshPermissions()
    }

    public func requestAccessibilityPermission() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        refreshPermissions()
    }

    public func openSystemSettings(pane: String) {
        let urlStr: String
        if pane == "accessibility" {
            urlStr = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        } else {
            urlStr = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        }
        if let url = URL(string: urlStr) {
            NSWorkspace.shared.open(url)
        }
    }

    public func refreshAvailableWindows() async -> [AvailableWindowInfo] {
        refreshPermissions()
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            let myPID = ProcessInfo.processInfo.processIdentifier
            let list: [AvailableWindowInfo] = content.windows.compactMap { win in
                guard let app = win.owningApplication else { return nil }
                if app.processID == myPID { return nil }
                guard win.frame.width >= 80, win.frame.height >= 60 else { return nil }
                let title = (win.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let appName = app.applicationName.isEmpty ? app.bundleIdentifier : app.applicationName
                if title.isEmpty && appName.isEmpty { return nil }
                return AvailableWindowInfo(
                    windowID: win.windowID,
                    title: title.isEmpty ? appName : title,
                    appName: appName,
                    bundleID: app.bundleIdentifier,
                    pid: app.processID,
                    width: win.frame.width,
                    height: win.frame.height
                )
            }
            availableWindows = list
            lastError = nil
            return list
        } catch {
            lastError = error.localizedDescription
            availableWindows = []
            return []
        }
    }

    public func embedWindow(matching query: String, frame: CGRect? = nil) async throws -> EmbeddedWindowItem {
        let list = await refreshAvailableWindows()
        let match: AvailableWindowInfo?
        if let numID = UInt32(query) {
            match = list.first(where: { $0.windowID == numID })
        } else {
            let q = query.lowercased()
            match = list.first(where: {
                $0.appName.lowercased().contains(q) ||
                $0.title.lowercased().contains(q) ||
                $0.bundleID.lowercased().contains(q)
            })
        }
        guard let target = match else {
            throw NSError(domain: "dev.noaqua", code: 404, userInfo: [
                NSLocalizedDescriptionKey: hasScreenRecordingPermission
                    ? "No on-screen window matching '\(query)' found"
                    : "Screen Recording permission required to enumerate and embed macOS windows"
            ])
        }
        return try await embedWindow(windowID: target.windowID, frame: frame)
    }

    public func embedWindow(windowID: UInt32, frame: CGRect? = nil) async throws -> EmbeddedWindowItem {
        if let existing = embeddedWindows.first(where: { $0.windowID == windowID }) {
            focusedWindowID = existing.windowID
            return existing
        }

        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            throw NSError(domain: "dev.noaqua", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Window \(windowID) not found"
            ])
        }

        let defaultW = min(max(360.0, scWindow.frame.width * 0.7), 900.0)
        let defaultH = min(max(240.0, scWindow.frame.height * 0.7), 680.0)
        let offset = CGFloat(embeddedWindows.count * 28)
        let targetFrame = frame ?? CGRect(x: 64 + offset, y: 56 + offset, width: defaultW, height: defaultH)

        let appName = scWindow.owningApplication?.applicationName ?? "macOS App"
        let bundleID = scWindow.owningApplication?.bundleIdentifier ?? ""
        let pid = scWindow.owningApplication?.processID ?? 0
        let title = (scWindow.title?.isEmpty == false ? scWindow.title! : appName)

        let item = EmbeddedWindowItem(
            windowID: windowID,
            title: title,
            appName: appName,
            bundleID: bundleID,
            pid: pid,
            frame: targetFrame
        )

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = max(160, Int(scWindow.frame.width * 2))
        config.height = max(120, Int(scWindow.frame.height * 2))
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.queueDepth = 4

        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        let output = EmbeddedStreamOutput { [weak item] cgImage in
            item?.latestImage = cgImage
        }
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: captureQueue)
        try await stream.startCapture()

        item.stream = stream
        item.streamOutput = output
        embeddedWindows.append(item)
        focusedWindowID = item.windowID
        return item
    }

    public func unembedWindow(_ windowID: UInt32) {
        guard let idx = embeddedWindows.firstIndex(where: { $0.windowID == windowID }) else { return }
        let item = embeddedWindows.remove(at: idx)
        Task {
            try? await item.stream?.stopCapture()
        }
        if focusedWindowID == windowID {
            focusedWindowID = embeddedWindows.last?.windowID
        }
    }

    public func moveWindow(_ windowID: UInt32, to rect: CGRect) {
        guard let item = embeddedWindows.first(where: { $0.windowID == windowID }) else { return }
        item.frame = rect
    }

    public func focusWindow(_ windowID: UInt32) {
        guard let idx = embeddedWindows.firstIndex(where: { $0.windowID == windowID }) else { return }
        let item = embeddedWindows.remove(at: idx)
        embeddedWindows.append(item)
        focusedWindowID = windowID
    }

    public func launchApp(named name: String, embedAfter: Bool) async throws -> String {
        let fm = FileManager.default
        let candidates = [
            "/Applications/\(name).app",
            "/System/Applications/\(name).app",
            "/System/Applications/Utilities/\(name).app",
            NSHomeDirectory() + "/Applications/\(name).app"
        ]

        var appURL: URL?
        for path in candidates where fm.fileExists(atPath: path) {
            appURL = URL(fileURLWithPath: path)
            break
        }
        if appURL == nil {
            let workspace = NSWorkspace.shared
            if let url = workspace.urlForApplication(withBundleIdentifier: name) {
                appURL = url
            }
        }
        guard let resolvedURL = appURL else {
            throw NSError(domain: "dev.noaqua", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Application '\(name)' not found"
            ])
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        let running = try await NSWorkspace.shared.openApplication(at: resolvedURL, configuration: config)
        if embedAfter {
            try await Task.sleep(nanoseconds: 700_000_000)
            let windows = await refreshAvailableWindows()
            if let win = windows.first(where: { $0.pid == running.processIdentifier }) {
                _ = try await embedWindow(windowID: win.windowID)
            }
        }
        return running.localizedName ?? name
    }

    public func forwardPointer(windowID: UInt32, localX: CGFloat, localY: CGFloat, kind: NADPPointerEventKind, button: UInt8, scrollX: Int16 = 0, scrollY: Int16 = 0) {
        guard let item = embeddedWindows.first(where: { $0.windowID == windowID }) else { return }
        guard let targetBounds = liveScreenBounds(for: windowID) else { return }

        let u = max(0, min(1, localX / max(1, item.frame.width)))
        let v = max(0, min(1, localY / max(1, item.frame.height)))
        let screenPoint = CGPoint(
            x: targetBounds.origin.x + u * targetBounds.width,
            y: targetBounds.origin.y + v * targetBounds.height
        )

        if kind == .down {
            NSRunningApplication(processIdentifier: item.pid)?.activate(options: [])
        }

        let mouseType: CGEventType
        let cgButton: CGMouseButton
        switch (kind, button) {
        case (.move, _):
            mouseType = .mouseMoved
            cgButton = .left
        case (.down, 1):
            mouseType = .rightMouseDown
            cgButton = .right
        case (.up, 1):
            mouseType = .rightMouseUp
            cgButton = .right
        case (.down, _):
            mouseType = .leftMouseDown
            cgButton = .left
        case (.up, _):
            mouseType = .leftMouseUp
            cgButton = .left
        case (.scroll, _):
            if let scrollEvent = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(scrollY), wheel2: Int32(scrollX), wheel3: 0) {
                scrollEvent.location = screenPoint
                scrollEvent.post(tap: .cghidEventTap)
            }
            return
        }

        if let evt = CGEvent(mouseEventSource: nil, mouseType: mouseType, mouseCursorPosition: screenPoint, mouseButton: cgButton) {
            evt.post(tap: .cghidEventTap)
        }
    }

    public func forwardKey(windowID: UInt32, keyCode: UInt16, isDown: Bool, flags: CGEventFlags = []) {
        guard let item = embeddedWindows.first(where: { $0.windowID == windowID }) else { return }
        NSRunningApplication(processIdentifier: item.pid)?.activate(options: [])
        if let evt = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: isDown) {
            evt.flags = flags
            evt.post(tap: .cghidEventTap)
        }
    }

    public func forwardText(windowID: UInt32, text: String) {
        guard let item = embeddedWindows.first(where: { $0.windowID == windowID }) else { return }
        NSRunningApplication(processIdentifier: item.pid)?.activate(options: [])
        for utf16Unit in text.utf16 {
            var codeUnit = utf16Unit
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &codeUnit)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    public func capturePNG(windowID: UInt32, to path: String) -> Bool {
        guard let item = embeddedWindows.first(where: { $0.windowID == windowID }),
              let cgImage = item.latestImage else { return false }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return true
        } catch {
            return false
        }
    }

    private func liveScreenBounds(for windowID: UInt32) -> CGRect? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(windowID)) as? [[String: Any]],
              let first = infoList.first,
              let boundsDict = first[kCGWindowBounds as String] as? NSDictionary else {
            return nil
        }
        return CGRect(dictionaryRepresentation: boundsDict)
    }
}
