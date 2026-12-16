import AppKit

/// AppKit-only HUD. SwiftUI NSHostingView in a borderless panel crashes
/// AppKit on Start (`_postWindowNeedsUpdateConstraints` → SIGTRAP).
@MainActor
final class OverlayHUD {
    private var panel: NSPanel?
    private var label: NSTextField?

    func show() {
        if panel == nil { build() }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    func update(fps: Int, limiting: Bool, detail: String) {
        let text = limiting ? "\(fps) FPS  ·  \(detail)" : detail
        label?.stringValue = text
        if limiting {
            show()
        }
    }

    private func build() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 36),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.72)
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.isMovable = false

        let field = NSTextField(labelWithString: "30 FPS  ·  Fn releases")
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        field.textColor = .white
        field.alignment = .center
        field.drawsBackground = false
        field.isBezeled = false
        field.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        content.wantsLayer = true
        content.layer?.cornerRadius = 18
        content.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        content.addSubview(field)
        NSLayoutConstraint.activate([
            field.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            field.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            field.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14)
        ])
        panel.contentView = content
        position(panel)
        self.panel = panel
        self.label = field
    }

    private func position(_ panel: NSPanel) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 18, y: visible.maxY - size.height - 12))
    }
}
