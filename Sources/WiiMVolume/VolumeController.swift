import Foundation

/// Keeps the target speaker's volume / mute state and sends changes to it.
///
/// The WiiM API only takes absolute volumes, so we keep the level locally,
/// apply key presses to it immediately, and send the latest value. While a
/// request is in flight, further presses just update the target; when the
/// request finishes, the newest value is sent. Holding a key therefore never
/// queues up a backlog of requests.
final class VolumeController {
    var speaker: Speaker? {
        didSet {
            guard oldValue?.uuid != speaker?.uuid || oldValue?.host != speaker?.host else { return }
            volume = nil
            pendingDelta = 0
            sync()
        }
    }

    private(set) var volume: Int?
    private(set) var muted = false
    private(set) var playing = false

    /// Called whenever state changes (from the speaker or locally).
    var onUpdate: (() -> Void)?
    /// Called after a key press / slider change has been applied locally.
    var onLocalChange: (() -> Void)?
    /// Called when the speaker stops answering (IP may have changed).
    var onFailure: (() -> Void)?

    private let client = WiiMClient.shared
    private var lastSync = Date.distantPast
    private var lastLocalChange = Date.distantPast
    private var syncing = false
    private var pendingDelta = 0
    private var sending = false
    private var sentVolume: Int?
    private var pollTimer: Timer?

    init() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.backgroundSync()
        }
    }

    // MARK: - Reading

    func sync(completion: (() -> Void)? = nil) {
        guard let host = speaker?.host else { completion?(); return }
        syncing = true
        client.status(host) { [weak self] status in
            guard let self else { return }
            self.syncing = false
            guard self.speaker?.host == host else { completion?(); return }
            if let status {
                self.lastSync = Date()
                // Don't let a poll overwrite a change the user is making right now.
                if !self.sending && Date().timeIntervalSince(self.lastLocalChange) > 1.5 {
                    self.volume = status.volume
                    self.muted = status.muted
                }
                self.playing = status.playing
                self.onUpdate?()
            } else {
                self.onFailure?()
            }
            // Apply presses that arrived while we were reading.
            if self.pendingDelta != 0, self.volume != nil {
                let d = self.pendingDelta
                self.pendingDelta = 0
                self.adjust(by: d)
            }
            completion?()
        }
    }

    private func backgroundSync() {
        guard !syncing, !sending, Date().timeIntervalSince(lastLocalChange) > 2 else { return }
        sync()
    }

    // MARK: - Changing

    func adjust(by delta: Int) {
        guard speaker != nil else { return }
        // Make sure we start from the speaker's real level if we haven't heard
        // from it lately (it may have been changed from the WiiM app).
        if volume == nil || (Date().timeIntervalSince(lastSync) > 10 && !sending) {
            pendingDelta += delta
            if !syncing { sync() }
            return
        }
        guard let v = volume else { return }
        if muted && delta > 0 { setMuted(false) }
        setVolume(v + delta)
    }

    func setVolume(_ newValue: Int) {
        guard speaker != nil else { return }
        volume = max(0, min(100, newValue))
        lastLocalChange = Date()
        onLocalChange?()
        onUpdate?()
        pushVolume()
    }

    func toggleMute() { setMuted(!muted) }

    func setMuted(_ m: Bool) {
        guard let host = speaker?.host else { return }
        muted = m
        lastLocalChange = Date()
        onLocalChange?()
        onUpdate?()
        client.setMute(host, m) { [weak self] ok in
            if !ok { self?.onFailure?() }
        }
    }

    private func pushVolume() {
        guard !sending, let host = speaker?.host, let target = volume, target != sentVolume else { return }
        sending = true
        sentVolume = target
        client.setVolume(host, target) { [weak self] ok in
            guard let self else { return }
            self.sending = false
            if !ok {
                self.sentVolume = nil
                self.onFailure?()
                return
            }
            self.lastSync = Date()
            if self.volume != self.sentVolume { self.pushVolume() }
        }
    }
}
