import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let discovery = Discovery()
    private let controller = VolumeController()
    private let keys = MediaKeyTap()
    private let hud = HUD()
    private let hotKeys = HotKeyCenter()
    private lazy var shortcutsWindow = ShortcutsWindowController(hotKeys: hotKeys)
    private var repeatTimer: Timer?
    private var trustTimer: Timer?
    private var lastRediscover = Date.distantPast

    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 100, target: nil, action: nil)

    // MARK: - Settings

    private let defaults = UserDefaults.standard
    private enum Key {
        static let speaker = "selectedSpeakerUUID"
        static let capture = "captureKeys"
        static let onlyPlaying = "onlyWhilePlaying"
        static let step = "volumeStep"
    }

    private var captureKeys: Bool {
        get { defaults.object(forKey: Key.capture) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.capture) }
    }
    private var onlyWhilePlaying: Bool {
        get { defaults.object(forKey: Key.onlyPlaying) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.onlyPlaying) }
    }
    private var step: Int {
        get { defaults.object(forKey: Key.step) as? Int ?? 2 }
        set { defaults.set(newValue, forKey: Key.step) }
    }
    private var selectedUUID: String? {
        get { defaults.string(forKey: Key.speaker) }
        set { defaults.set(newValue, forKey: Key.speaker) }
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "hifispeaker.2.fill",
                                           accessibilityDescription: "WiiM Volume")
        menu.delegate = self
        statusItem.menu = menu

        slider.target = self
        slider.action = #selector(sliderChanged(_:))
        slider.isContinuous = true

        discovery.onChange = { [weak self] _ in self?.speakersChanged() }
        discovery.start()

        controller.onUpdate = { [weak self] in self?.stateChanged() }
        controller.onLocalChange = { [weak self] in self?.showHUD() }
        controller.onFailure = { [weak self] in self?.rediscover() }

        keys.handler = { [weak self] key, isRepeat, fine in
            self?.handleKey(key, isRepeat: isRepeat, fine: fine) ?? false
        }
        startKeyTap(prompt: true)

        hotKeys.onPress = { [weak self] action in self?.shortcutPressed(action) }
        hotKeys.onRelease = { [weak self] _ in self?.stopRepeat() }
        hotKeys.registerAllSaved()

        updateIcon()
    }

    // MARK: - Custom shortcuts

    /// Custom shortcuts always go to the WiiM (they were set up for it), so
    /// "Use Volume Keys" and "Only While WiiM Is Playing" don't apply.
    private func shortcutPressed(_ action: HotKeyCenter.Action) {
        guard controller.speaker != nil else { NSSound.beep(); return }
        stopRepeat()
        switch action {
        case .mute:
            controller.toggleMute()
        case .volumeUp, .volumeDown:
            let delta = action == .volumeUp ? step : -step
            controller.adjust(by: delta)
            // Carbon hotkeys don't auto-repeat: repeat ourselves while held.
            repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
                self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in
                    self?.controller.adjust(by: delta)
                }
            }
        }
    }

    private func stopRepeat() {
        repeatTimer?.invalidate()
        repeatTimer = nil
    }

    // MARK: - Keys

    private func startKeyTap(prompt: Bool) {
        guard captureKeys else { keys.stop(); return }
        if MediaKeyTap.isTrusted(prompt: prompt), keys.start() {
            trustTimer?.invalidate()
            trustTimer = nil
            return
        }
        // Wait for the user to grant Accessibility access, then start.
        guard trustTimer == nil else { return }
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self, MediaKeyTap.isTrusted(prompt: false) else { return }
            self.startKeyTap(prompt: false)
        }
    }

    private func handleKey(_ key: MediaKeyTap.Key, isRepeat: Bool, fine: Bool) -> Bool {
        guard captureKeys, controller.speaker != nil else { return false }
        if onlyWhilePlaying && !controller.playing { return false }
        let amount = fine ? 1 : step
        switch key {
        case .volumeUp: controller.adjust(by: amount)
        case .volumeDown: controller.adjust(by: -amount)
        case .mute: if !isRepeat { controller.toggleMute() }
        }
        return true
    }

    private func showHUD() {
        guard let s = controller.speaker, let v = controller.volume else { return }
        hud.show(name: s.name, volume: v, muted: controller.muted)
    }

    // MARK: - Speakers

    private func speakersChanged() {
        let leaders = discovery.speakers.filter { !$0.isFollower }
        let remembered = discovery.speakers.first { $0.uuid == selectedUUID }
        let chosen = leaders.first { $0.uuid == selectedUUID }
            // The remembered speaker now follows another one: use its leader.
            ?? leaders.first { l in remembered.map { l.followers.contains($0.name) } ?? false }
            ?? leaders.first
        if controller.speaker != chosen { controller.speaker = chosen }
        updateIcon()
    }

    private func rediscover() {
        // Throttle: the speaker may just be briefly unreachable.
        guard Date().timeIntervalSince(lastRediscover) > 10 else { return }
        lastRediscover = Date()
        discovery.restart()
    }

    private func stateChanged() {
        if let v = controller.volume { slider.integerValue = v }
        updateIcon()
    }

    private func updateIcon() {
        let symbol: String
        if controller.speaker == nil { symbol = "hifispeaker.2" }
        else if controller.muted { symbol = "speaker.slash.fill" }
        else { symbol = "hifispeaker.2.fill" }
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "WiiM Volume")
        statusItem.button?.appearsDisabled = !(captureKeys && keys.isRunning)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Refresh in the background so the next open is current too.
        discovery.refreshGroups()
        controller.sync()
        rebuildMenu()
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        if let s = controller.speaker {
            let header = NSMenuItem(title: s.displayName, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)

            slider.integerValue = controller.volume ?? 0
            slider.isEnabled = controller.volume != nil
            let row = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
            slider.frame = NSRect(x: 18, y: 4, width: 204, height: 20)
            row.addSubview(slider)
            let sliderItem = NSMenuItem()
            sliderItem.view = row
            menu.addItem(sliderItem)

            let mute = NSMenuItem(title: "Mute", action: #selector(toggleMute), keyEquivalent: "")
            mute.target = self
            mute.state = controller.muted ? .on : .off
            menu.addItem(mute)
        } else {
            let none = NSMenuItem(title: "Looking for WiiM speakers…", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }

        menu.addItem(.separator())

        let leaders = discovery.speakers.filter { !$0.isFollower }
        if leaders.count > 1 {
            let header = NSMenuItem(title: "Speaker", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for s in leaders {
                let item = NSMenuItem(title: s.displayName, action: #selector(selectSpeaker(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = s.uuid
                item.state = s.uuid == controller.speaker?.uuid ? .on : .off
                item.indentationLevel = 1
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let capture = NSMenuItem(title: "Use Volume Keys", action: #selector(toggleCapture), keyEquivalent: "")
        capture.target = self
        capture.state = captureKeys ? .on : .off
        menu.addItem(capture)

        let playing = NSMenuItem(title: "Only While WiiM Is Playing", action: #selector(toggleOnlyPlaying), keyEquivalent: "")
        playing.target = self
        playing.state = onlyWhilePlaying ? .on : .off
        playing.isEnabled = captureKeys
        menu.addItem(playing)

        let stepMenu = NSMenu()
        for n in [1, 2, 3, 5] {
            let item = NSMenuItem(title: "\(n)", action: #selector(selectStep(_:)), keyEquivalent: "")
            item.target = self
            item.tag = n
            item.state = n == step ? .on : .off
            stepMenu.addItem(item)
        }
        let stepItem = NSMenuItem(title: "Volume Step", action: nil, keyEquivalent: "")
        stepItem.submenu = stepMenu
        menu.addItem(stepItem)

        let shortcuts = NSMenuItem(title: "Keyboard Shortcuts…", action: #selector(openShortcuts), keyEquivalent: "")
        shortcuts.target = self
        menu.addItem(shortcuts)

        if captureKeys && !MediaKeyTap.isTrusted(prompt: false) {
            let grant = NSMenuItem(title: "Allow Accessibility Access…", action: #selector(openAccessibility), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }

        menu.addItem(.separator())

        let login = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let quit = NSMenuItem(title: "Quit WiiM Volume", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    // MARK: - Actions

    @objc private func sliderChanged(_ sender: NSSlider) {
        controller.setVolume(sender.integerValue)
    }

    @objc private func toggleMute() { controller.toggleMute() }

    @objc private func selectSpeaker(_ sender: NSMenuItem) {
        guard let uuid = sender.representedObject as? String else { return }
        selectedUUID = uuid
        speakersChanged()
    }

    @objc private func toggleCapture() {
        captureKeys.toggle()
        if captureKeys { startKeyTap(prompt: true) } else { keys.stop() }
        updateIcon()
    }

    @objc private func toggleOnlyPlaying() { onlyWhilePlaying.toggle() }

    @objc private func selectStep(_ sender: NSMenuItem) { step = sender.tag }

    @objc private func openShortcuts() { shortcutsWindow.show() }

    @objc private func openAccessibility() {
        _ = MediaKeyTap.isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }
}
