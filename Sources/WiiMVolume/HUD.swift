import AppKit

/// A small on-screen volume indicator, shown near the bottom of the screen
/// whenever the volume keys change the speaker.
final class HUD {
    private let panel: NSPanel
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let bar = LevelBar()
    private var hideWork: DispatchWorkItem?

    init() {
        let size = NSSize(width: 260, height: 74)
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let fx = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        fx.material = .hudWindow
        fx.blendingMode = .behindWindow
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 16
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        icon.symbolConfiguration = .init(pointSize: 22, weight: .medium)
        icon.contentTintColor = .labelColor
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail

        for v in [icon, title, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            fx.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: fx.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 34),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -16),
            title.topAnchor.constraint(equalTo: fx.topAnchor, constant: 16),
            bar.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: title.trailingAnchor),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            bar.heightAnchor.constraint(equalToConstant: 6),
        ])
    }

    func show(name: String, volume: Int, muted: Bool) {
        let symbol: String
        if muted || volume == 0 { symbol = "speaker.slash.fill" }
        else if volume < 34 { symbol = "speaker.wave.1.fill" }
        else if volume < 67 { symbol = "speaker.wave.2.fill" }
        else { symbol = "speaker.wave.3.fill" }
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        title.stringValue = muted ? "\(name) · muted" : "\(name) · \(volume)"
        bar.level = muted ? 0 : Double(volume) / 100
        bar.dimmed = muted

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            let size = panel.frame.size
            panel.setFrameOrigin(NSPoint(x: f.midX - size.width / 2, y: f.minY + 120))
        }
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.3
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self, self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
}

private final class LevelBar: NSView {
    var level: Double = 0 { didSet { needsDisplay = true } }
    var dimmed = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds
        let track = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
        NSColor.labelColor.withAlphaComponent(0.15).setFill()
        track.fill()
        let w = max(0, min(1, level)) * r.width
        guard w > 0 else { return }
        let fill = NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: max(w, r.height), height: r.height),
                                xRadius: r.height / 2, yRadius: r.height / 2)
        (dimmed ? NSColor.secondaryLabelColor : NSColor.labelColor).setFill()
        fill.fill()
    }
}
