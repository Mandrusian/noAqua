import AppKit
import SwiftUI
import NoAquaCore

public struct EmbeddedWindowLayer: View {
    @ObservedObject var manager: EmbeddedAppManager

    public init(manager: EmbeddedAppManager) {
        self.manager = manager
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(manager.embeddedWindows) { item in
                EmbeddedWindowCard(
                    item: item,
                    isFocused: manager.focusedWindowID == item.windowID,
                    onFocus: { manager.focusWindow(item.windowID) },
                    onClose: { manager.unembedWindow(item.windowID) },
                    onForwardPointer: { localX, localY, kind, button, sx, sy in
                        manager.forwardPointer(
                            windowID: item.windowID,
                            localX: localX,
                            localY: localY,
                            kind: kind,
                            button: button,
                            scrollX: sx,
                            scrollY: sy
                        )
                    },
                    onForwardKey: { keyCode, isDown, flags in
                        manager.forwardKey(windowID: item.windowID, keyCode: keyCode, isDown: isDown, flags: flags)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(!manager.embeddedWindows.isEmpty)
    }
}

private struct EmbeddedWindowCard: View {
    @ObservedObject var item: EmbeddedWindowItem
    let isFocused: Bool
    let onFocus: () -> Void
    let onClose: () -> Void
    let onForwardPointer: (CGFloat, CGFloat, NADPPointerEventKind, UInt8, Int16, Int16) -> Void
    let onForwardKey: (UInt16, Bool, CGEventFlags) -> Void

    @State private var dragStartOrigin: CGPoint?
    @State private var resizeStartSize: CGSize?

    private let titleBarHeight: CGFloat = 28

    var body: some View {
        VStack(spacing: 0) {
            // Compact native titlebar for dragging/closing inside the WM canvas
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Detach embedded macOS window")

                Text("\(item.appName) — \(item.title)")
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)

                Spacer()

                Text("macOS App")
                    .font(.system(size: 10, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: titleBarHeight)
            .background(Color(nsColor: .windowBackgroundColor))
            .gesture(
                DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        onFocus()
                        if dragStartOrigin == nil {
                            dragStartOrigin = item.frame.origin
                        }
                        if let start = dragStartOrigin {
                            item.frame.origin = CGPoint(
                                x: max(0, start.x + value.translation.width),
                                y: max(0, start.y + value.translation.height)
                            )
                        }
                    }
                    .onEnded { _ in
                        dragStartOrigin = nil
                    }
            )

            Divider()

            ZStack(alignment: .bottomTrailing) {
                EmbeddedContentSurface(
                    image: item.latestImage,
                    onFocus: onFocus,
                    onPointer: onForwardPointer,
                    onKey: onForwardKey
                )

                // Resize handle
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .padding(5)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
                    .padding(4)
                    .gesture(
                        DragGesture(coordinateSpace: .global)
                            .onChanged { value in
                                onFocus()
                                if resizeStartSize == nil {
                                    resizeStartSize = item.frame.size
                                }
                                if let start = resizeStartSize {
                                    item.frame.size = CGSize(
                                        width: max(240, start.width + value.translation.width),
                                        height: max(180, start.height + value.translation.height)
                                    )
                                }
                            }
                            .onEnded { _ in
                                resizeStartSize = nil
                            }
                    )
            }
        }
        .frame(width: item.frame.width, height: item.frame.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isFocused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isFocused ? 1.5 : 1)
        )
        .shadow(color: .black.opacity(0.35), radius: 12, x: 0, y: 6)
        .offset(x: item.frame.origin.x, y: item.frame.origin.y)
        .onTapGesture {
            onFocus()
        }
    }
}

private struct EmbeddedContentSurface: NSViewRepresentable {
    let image: CGImage?
    let onFocus: () -> Void
    let onPointer: (CGFloat, CGFloat, NADPPointerEventKind, UInt8, Int16, Int16) -> Void
    let onKey: (UInt16, Bool, CGEventFlags) -> Void

    func makeNSView(context: Context) -> EmbeddedSurfaceNSView {
        let view = EmbeddedSurfaceNSView()
        view.onFocus = onFocus
        view.onPointer = onPointer
        view.onKey = onKey
        view.image = image
        return view
    }

    func updateNSView(_ nsView: EmbeddedSurfaceNSView, context: Context) {
        nsView.onFocus = onFocus
        nsView.onPointer = onPointer
        nsView.onKey = onKey
        nsView.image = image
        nsView.needsDisplay = true
    }
}

private final class EmbeddedSurfaceNSView: NSView {
    var image: CGImage?
    var onFocus: (() -> Void)?
    var onPointer: ((CGFloat, CGFloat, NADPPointerEventKind, UInt8, Int16, Int16) -> Void)?
    var onKey: ((UInt16, Bool, CGEventFlags) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        dirtyRect.fill()
        guard let image, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: bounds)
        ctx.restoreGState()
    }

    private func localPoint(_ event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onFocus?()
        let p = localPoint(event)
        onPointer?(p.x, p.y, .down, 0, 0, 0)
    }

    override func mouseUp(with event: NSEvent) {
        let p = localPoint(event)
        onPointer?(p.x, p.y, .up, 0, 0, 0)
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onFocus?()
        let p = localPoint(event)
        onPointer?(p.x, p.y, .down, 1, 0, 0)
    }

    override func rightMouseUp(with event: NSEvent) {
        let p = localPoint(event)
        onPointer?(p.x, p.y, .up, 1, 0, 0)
    }

    override func scrollWheel(with event: NSEvent) {
        let p = localPoint(event)
        onPointer?(p.x, p.y, .scroll, 0, Int16(event.scrollingDeltaX), Int16(event.scrollingDeltaY))
    }

    override func keyDown(with event: NSEvent) {
        onKey?(event.keyCode, true, CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
    }

    override func keyUp(with event: NSEvent) {
        onKey?(event.keyCode, false, CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue)))
    }
}
