import AppKit

/// Small brightness overlay like the system HUD, shown on every screen.
final class BrightnessHUD {
    private var panels: [NSPanel] = []
    private var hideWork: DispatchWorkItem?

    func show(value: Int, auto: Bool) {
        if panels.count != NSScreen.screens.count { rebuild() }
        for (panel, screen) in zip(panels, NSScreen.screens) {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + 90))
            (panel.contentView as? HUDView)?.update(value: value, auto: auto)
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.4
                self?.panels.forEach { $0.animator().alphaValue = 0 }
            }, completionHandler: { self?.panels.forEach { $0.orderOut(nil) } })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }

    private func rebuild() {
        panels.forEach { $0.close() }
        panels = NSScreen.screens.map { _ in
            let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 64),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .statusBar
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            p.contentView = HUDView(frame: p.contentRect(forFrameRect: p.frame))
            return p
        }
    }
}

private final class HUDView: NSVisualEffectView {
    private let icon = NSImageView()
    private let bar = NSProgressIndicator()
    private let label = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true

        icon.image = NSImage(systemSymbolName: "sun.max.fill", accessibilityDescription: nil)
        icon.contentTintColor = .labelColor
        icon.frame = NSRect(x: 16, y: 20, width: 24, height: 24)
        bar.isIndeterminate = false
        bar.minValue = 0; bar.maxValue = 100
        bar.style = .bar
        bar.frame = NSRect(x: 52, y: 26, width: 150, height: 12)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.frame = NSRect(x: 52, y: 6, width: 150, height: 16)
        [icon, bar, label].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: Int, auto: Bool) {
        bar.doubleValue = Double(value)
        label.stringValue = auto ? "\(value) %  ·  Automatisch" : "\(value) %"
    }
}
