import AppKit
import SwiftUI
import NoAquaCore

final class NoAquaAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSApp.presentationOptions = []
    }
}

@main
struct NoAquaApplication: App {
    @NSApplicationDelegateAdaptor(NoAquaAppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("noAqua") {
            MainWindowView(state: state)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1220, height: 780)
        .commands {
            CommandMenu("Session") {
                Button(state.isListening ? "Stop Listening" : "Start Listening") {
                    state.toggleListening()
                }
                .keyboardShortcut("l", modifiers: [.command])

                Button(state.isDemoRunning ? "Stop Test WM" : "Launch Test WM") {
                    state.toggleDemo()
                }
                .keyboardShortcut("d", modifiers: [.command])

                Button(state.isImmersive ? "Exit Immersive Mode" : "Enter Immersive Mode") {
                    state.toggleImmersive()
                }
                .keyboardShortcut("f", modifiers: [.control, .option, .command])

                Divider()

                Button("Save Screenshot...") {
                    state.saveScreenshotDialog()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
            }

            CommandMenu("Apps") {
                Button("Refresh Available Windows") {
                    Task { await state.embeddedApps.refreshAvailableWindows() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }

            CommandGroup(after: .sidebar) {
                Button(state.showSidebar ? "Hide Sidebar" : "Show Sidebar") {
                    state.showSidebar.toggle()
                }
                .keyboardShortcut("\\", modifiers: [.command])

                Divider()

                Button("Scale to Fit") {
                    state.scaleMode = .fit
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("Actual Size (1:1)") {
                    state.scaleMode = .oneToOne
                }
                .keyboardShortcut("2", modifiers: [.command])
            }
        }

        Settings {
            SettingsView(state: state)
        }
    }
}
