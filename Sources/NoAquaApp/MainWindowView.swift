import AppKit
import SwiftUI
import NoAquaCore

public struct MainWindowView: View {
    @ObservedObject var state: AppState
    @ObservedObject var embeddedApps: EmbeddedAppManager

    @State private var showEmbedPopover = false
    @State private var copiedCommand = false
    @State private var customAppName = ""
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hoveringTopExit = false

    public init(state: AppState) {
        self.state = state
        self.embeddedApps = state.embeddedApps
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 240, ideal: 268, max: 320)
        } detail: {
            detailCanvas
        }
        .navigationTitle(state.activeSession?.name ?? "noAqua")
        .navigationSubtitle(state.statusMessage)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: { state.toggleListening() }) {
                    Label(
                        state.isListening ? "Stop Listening" : "Start Listening",
                        systemImage: state.isListening ? "antenna.radiowaves.left.and.right.slash" : "antenna.radiowaves.left.and.right"
                    )
                }
                .tint(state.isListening ? .green : .accentColor)

                Button(action: { state.toggleDemo() }) {
                    Label(
                        state.isDemoRunning ? "Stop Test WM" : "Test WM",
                        systemImage: state.isDemoRunning ? "stop.circle" : "play.desktopcomputer"
                    )
                }

                Button(action: {
                    Task { await embeddedApps.refreshAvailableWindows() }
                    showEmbedPopover.toggle()
                }) {
                    Label("Embed macOS App", systemImage: "macwindow.badge.plus")
                }
                .popover(isPresented: $showEmbedPopover, arrowEdge: .bottom) {
                    embedPopoverContent
                }

                Picker("Scale", selection: $state.scaleMode) {
                    ForEach(DisplayScaleMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 96)

                Button(action: { state.toggleImmersive() }) {
                    Label(state.isImmersive ? "Exit Immersive" : "Immersive", systemImage: "rectangle.inset.filled")
                }
                .help("Take over entire screen as your WM (⌃⌥⌘F)")
            }
        }
        .toolbar(state.isImmersive ? .hidden : .visible, for: .windowToolbar)
        .onChange(of: state.showSidebar) { _, visible in
            columnVisibility = (visible && !state.isImmersive) ? .all : .detailOnly
        }
        .onChange(of: state.isImmersive) { _, immersive in
            columnVisibility = (state.showSidebar && !immersive) ? .all : .detailOnly
        }
    }

    private var sidebarContent: some View {
        List {
            Section("Listener") {
                HStack {
                    Circle()
                        .fill(state.isListening ? Color.green : Color.secondary.opacity(0.5))
                        .frame(width: 8, height: 8)
                    Text(state.isListening ? "Listening on :\(String(state.listenPort))" : "Not listening")
                        .font(.callout)
                    Spacer()
                    Button(state.isListening ? "Stop" : "Start") {
                        state.toggleListening()
                    }
                    .controlSize(.small)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Remote / Container Connect")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("noaqua startx")
                        .font(.system(.caption, design: .monospaced))
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                    Button(copiedCommand ? "Copied Install Command" : "Copy Install Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(state.quickInstallCommand, forType: .string)
                        copiedCommand = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            copiedCommand = false
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.vertical, 2)
            }

            Section("WM / DE Sessions") {
                if state.sessions.isEmpty {
                    Text("No active displays connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.sessions) { session in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.name)
                                    .font(.callout.weight(session.id == state.activeSession?.id ? .semibold : .regular))
                                Text("\(session.protocolKind) • \(session.width)×\(session.height) • \(Int(session.fps.rounded())) fps")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(action: { state.disconnectSession(session.id) }) {
                                Image(systemName: "xmark")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                            .help("Disconnect session")
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            state.selectSession(session.id)
                        }
                    }
                }
            }

            Section("Embedded macOS Apps") {
                if embeddedApps.embeddedWindows.isEmpty {
                    Text("No embedded windows")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(embeddedApps.embeddedWindows) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.appName)
                                    .font(.callout)
                                Text(item.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(action: { embeddedApps.unembedWindow(item.windowID) }) {
                                Image(systemName: "xmark")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            embeddedApps.focusWindow(item.windowID)
                        }
                    }
                }
            }

            Section("Permissions") {
                HStack {
                    Image(systemName: embeddedApps.hasScreenRecordingPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(embeddedApps.hasScreenRecordingPermission ? .green : .orange)
                    Text("Screen Recording")
                        .font(.caption)
                    Spacer()
                    if !embeddedApps.hasScreenRecordingPermission {
                        Button("Grant") {
                            embeddedApps.requestScreenRecordingPermission()
                            embeddedApps.openSystemSettings(pane: "screen")
                        }
                        .controlSize(.mini)
                    }
                }
                HStack {
                    Image(systemName: embeddedApps.hasAccessibilityPermission ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(embeddedApps.hasAccessibilityPermission ? .green : .orange)
                    Text("Accessibility")
                        .font(.caption)
                    Spacer()
                    if !embeddedApps.hasAccessibilityPermission {
                        Button("Grant") {
                            embeddedApps.requestAccessibilityPermission()
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var detailCanvas: some View {
        ZStack {
            MetalDisplayView(controller: state.metalController, scaleMode: state.scaleMode)

            if state.activeSession == nil && embeddedApps.embeddedWindows.isEmpty {
                emptyStateOverlay
            }

            EmbeddedWindowLayer(manager: embeddedApps)

            if state.isImmersive && state.showImmersiveHint {
                VStack {
                    Text("Immersive Mode — ⌃⌥⌘F or ⌃⌥⌘Esc to exit")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .padding(.top, 16)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }

            if state.isImmersive {
                VStack {
                    HStack {
                        Spacer()
                        Button("Exit Immersive (⌃⌥⌘F)") {
                            state.setImmersive(false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .opacity(hoveringTopExit ? 0.92 : 0.08)
                        .padding(10)
                        .onHover { inside in
                            hoveringTopExit = inside
                        }
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: NSColor(red: 0.075, green: 0.080, blue: 0.095, alpha: 1.0)))
        .ignoresSafeArea(edges: state.isImmersive ? .all : [])
    }

    private var emptyStateOverlay: some View {
        VStack(spacing: 14) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(.secondary)

            Text("noAqua Display Host")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)

            Text("Start listening on port \(String(state.listenPort)), connect any Linux/container/VM via noaqua startx, or launch the built-in test WM.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)

            HStack(spacing: 10) {
                Button(state.isListening ? "Listening on :\(String(state.listenPort))" : "Start Listening") {
                    if !state.isListening { state.startListening() }
                }
                .buttonStyle(.borderedProminent)

                Button("Launch Test WM") {
                    state.startDemo()
                }
                .buttonStyle(.bordered)

                Button("Copy Install Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(state.quickInstallCommand, forType: .string)
                    copiedCommand = true
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(28)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
        )
    }

    private var embedPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Embed macOS .app Window")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    Task { await embeddedApps.refreshAvailableWindows() }
                }
                .controlSize(.small)
            }

            HStack {
                TextField("Launch & embed app (e.g. Calculator)", text: $customAppName)
                    .textFieldStyle(.roundedBorder)
                Button("Launch") {
                    let name = customAppName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    Task {
                        _ = try? await embeddedApps.launchApp(named: name, embedAfter: true)
                        showEmbedPopover = false
                    }
                }
                .disabled(customAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if !embeddedApps.hasScreenRecordingPermission {
                Text("Screen Recording permission is required to list and capture macOS windows.")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button("Open Privacy Settings") {
                    embeddedApps.requestScreenRecordingPermission()
                    embeddedApps.openSystemSettings(pane: "screen")
                }
                .controlSize(.small)
            } else if embeddedApps.availableWindows.isEmpty {
                Text("No captureable windows found.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(embeddedApps.availableWindows) { win in
                            Button(action: {
                                Task {
                                    _ = try? await embeddedApps.embedWindow(windowID: win.windowID)
                                    showEmbedPopover = false
                                }
                            }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(win.appName)
                                            .font(.callout.weight(.medium))
                                        Text(win.title)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(Int(win.width))×\(Int(win.height))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 4)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

public struct SettingsView: View {
    @ObservedObject var state: AppState
    @State private var portText: String = ""

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        Form {
            Section("Display Listener") {
                HStack {
                    Text("TCP Port")
                    Spacer()
                    TextField("7770", text: $portText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 90)
                        .onAppear { portText = String(state.listenPort) }
                    Button("Apply") {
                        if let p = UInt16(portText), p > 0 {
                            state.listenPort = p
                            if state.isListening {
                                state.startListening(port: p)
                            }
                        }
                    }
                }
                Text("Control socket: \(kNoAquaSocketPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Permissions") {
                HStack {
                    Text("Screen Recording")
                    Spacer()
                    Text(state.embeddedApps.hasScreenRecordingPermission ? "Granted" : "Not Granted")
                        .foregroundStyle(state.embeddedApps.hasScreenRecordingPermission ? .green : .orange)
                    Button("Settings") {
                        state.embeddedApps.openSystemSettings(pane: "screen")
                    }
                }
                HStack {
                    Text("Accessibility")
                    Spacer()
                    Text(state.embeddedApps.hasAccessibilityPermission ? "Granted" : "Not Granted")
                        .foregroundStyle(state.embeddedApps.hasAccessibilityPermission ? .green : .orange)
                    Button("Settings") {
                        state.embeddedApps.openSystemSettings(pane: "accessibility")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 240)
    }
}
