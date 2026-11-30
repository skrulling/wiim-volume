import AppKit
import Carbon.HIToolbox

/// "Keyboard Shortcuts" window: one recorder per action.
final class ShortcutsWindowController: NSWindowController, NSWindowDelegate {
    private let hotKeys: HotKeyCenter
    private var recorders: [HotKeyCenter.Action: ShortcutRecorder] = [:]

    init(hotKeys: HotKeyCenter) {
        self.hotKeys = hotKeys
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 200),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.title = "Keyboard Shortcuts"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        buildContent()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        for (action, r) in recorders { r.shortcut = hotKeys.saved(action) }
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        recorders.values.forEach { $0.cancelRecording() }
    }

    private func buildContent() {
        let intro = NSTextField(wrappingLabelWithString:
            "Set your own shortcuts for the WiiM speaker. They work in any app, alongside or instead of the volume keys. Hold a volume shortcut to keep changing the volume.")
        intro.font = .systemFont(ofSize: 12)
        intro.textColor = .secondaryLabelColor

        var rows: [[NSView]] = []
        for action in HotKeyCenter.Action.allCases {
            let label = NSTextField(labelWithString: action.title + ":")
            label.alignment = .right
            let recorder = ShortcutRecorder()
            recorder.shortcut = hotKeys.saved(action)
            recorder.onRecordingChanged = { [weak self] recording in
                // Don't let existing shortcuts fire while typing a new one.
                if recording { self?.hotKeys.unregisterAll() } else { self?.hotKeys.registerAllSaved() }
            }
            recorder.onChange = { [weak self, weak recorder] new in
                self?.apply(new, to: action, recorder: recorder)
            }
            recorders[action] = recorder
            rows.append([label, recorder])
        }

        let grid = NSGridView(views: rows)
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).width = 200

        let stack = NSStackView(views: [intro, grid])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            intro.widthAnchor.constraint(equalToConstant: 340),
        ])
        window?.contentView = content
    }

    private func apply(_ new: Shortcut?, to action: HotKeyCenter.Action, recorder: ShortcutRecorder?) {
        guard let recorder else { return }
        if let new {
            if let other = HotKeyCenter.Action.allCases.first(where: { $0 != action && hotKeys.saved($0) == new }) {
                recorder.shortcut = hotKeys.saved(action)
                recorder.flash("Already used for \(other.title)")
                return
            }
            if !hotKeys.set(new, for: action) {
                recorder.shortcut = hotKeys.saved(action)
                recorder.flash("In use by another app")
                return
            }
        } else {
            hotKeys.set(nil, for: action)
        }
        recorder.shortcut = hotKeys.saved(action)
    }
}

/// A click-to-record shortcut field with a clear button.
final class ShortcutRecorder: NSView {
    var shortcut: Shortcut? { didSet { refresh() } }
    /// Called with the new shortcut, or nil when cleared.
    var onChange: ((Shortcut?) -> Void)?
    var onRecordingChanged: ((Bool) -> Void)?

    private let button = NSButton(title: "", target: nil, action: nil)
    private let clear = NSButton()
    private var monitor: Any?
    private var message: String?
    private var messageWork: DispatchWorkItem?

    private var recording = false {
        didSet {
            guard recording != oldValue else { return }
            onRecordingChanged?(recording)
            refresh()
        }
    }

    init() {
        super.init(frame: .zero)
        button.bezelStyle = .rounded
        button.setButtonType(.momentaryPushIn)
        button.target = self
        button.action = #selector(toggleRecording)
        button.translatesAutoresizingMaskIntoConstraints = false

        clear.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Clear shortcut")
        clear.isBordered = false
        clear.contentTintColor = .tertiaryLabelColor
        clear.target = self
        clear.action = #selector(clearShortcut)
        clear.translatesAutoresizingMaskIntoConstraints = false

        addSubview(button)
        addSubview(clear)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.widthAnchor.constraint(equalToConstant: 170),
            clear.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 6),
            clear.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            clear.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    func flash(_ text: String) {
        message = text
        refresh()
        messageWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.message = nil
            self?.refresh()
        }
        messageWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func cancelRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }

    private func refresh() {
        if let message {
            button.title = message
        } else if recording {
            button.title = "Type shortcut…"
        } else {
            button.title = shortcut?.displayString ?? "Record Shortcut"
        }
        clear.isHidden = shortcut == nil || recording
    }

    @objc private func toggleRecording() {
        if recording { cancelRecording(); return }
        message = nil
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
            return nil   // swallow while recording
        }
    }

    @objc private func clearShortcut() {
        cancelRecording()
        onChange?(nil)
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.control, .option, .shift, .command])
        if Int(event.keyCode) == kVK_Escape && flags.isEmpty {
            cancelRecording()
            return
        }
        if (Int(event.keyCode) == kVK_Delete || Int(event.keyCode) == kVK_ForwardDelete) && flags.isEmpty {
            cancelRecording()
            onChange?(nil)
            return
        }
        let candidate = Shortcut(event: event)
        guard candidate.isValid else {
            NSSound.beep()
            flash("Add ⌃, ⌥ or ⌘")
            return
        }
        cancelRecording()
        onChange?(candidate)
    }
}
