import Foundation
import os

private let log = Logger(subsystem: "io.github.skrulling.wiim-volume", category: "discovery")

struct Speaker: Equatable {
    /// Uppercase hex, no dashes. Matches the `uuid` in `multiroom:getSlaveList`.
    var uuid: String
    var name: String
    var host: String
    /// Names of the speakers that follow this one (stereo pair / multiroom).
    var followers: [String] = []
    var isFollower = false

    var displayName: String {
        followers.isEmpty ? name : "\(name) + \(followers.joined(separator: ", "))"
    }
}

/// Finds WiiM speakers via Bonjour (`_linkplay._tcp`) and works out which ones
/// lead a group. Only group leaders are offered as targets: setting the
/// leader's volume also moves its followers.
final class Discovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var onChange: (([Speaker]) -> Void)?

    private(set) var speakers: [Speaker] = []
    private var browser: NetServiceBrowser?
    private var pending = Set<NetService>()
    private var resolved: [String: Speaker] = [:]   // keyed by service name

    func start() {
        browser?.stop()
        pending.removeAll()
        let b = NetServiceBrowser()
        b.delegate = self
        b.searchForServices(ofType: "_linkplay._tcp.", inDomain: "local.")
        browser = b
    }

    /// Re-resolve everything (e.g. after a request failed because an IP changed).
    func restart() {
        resolved.removeAll()
        start()
    }

    /// Bumped on every refresh so a slow, older refresh can't overwrite a newer one.
    private var generation = 0
    private var retryWork: DispatchWorkItem?

    /// Re-check which speakers lead / follow, without re-browsing.
    func refreshGroups() {
        generation += 1
        let gen = generation
        retryWork?.cancel()

        let all = Array(resolved.values)
        guard !all.isEmpty else { publish([]); return }

        // Two queries per speaker, in parallel:
        // - getStatusEx (documented): exact device ID and group role (group = 1 is a follower).
        // - multiroom:getSlaveList (undocumented): a main speaker's followers, for their
        //   names in the menu, and as a fallback way to spot followers.
        var infos: [String: WiiMClient.DeviceInfo] = [:]       // keyed by host
        var followerLists: [String: [String]] = [:]           // keyed by host
        let query = DispatchGroup()
        for s in all {
            query.enter()
            WiiMClient.shared.deviceInfo(s.host) { info in
                infos[s.host] = info
                query.leave()
            }
            query.enter()
            WiiMClient.shared.group(s.host) { info in
                followerLists[s.host] = info?.slaveUUIDs
                query.leave()
            }
        }

        query.notify(queue: .main) {
            guard gen == self.generation else { return }

            let listedAsFollower = Set(followerLists.values.flatMap { $0 })
            let speakers = all.map { s -> Speaker in
                var s = s
                if let info = infos[s.host] {
                    s.uuid = info.uuid
                    s.isFollower = info.isFollower
                } else {
                    s.isFollower = listedAsFollower.contains(s.uuid)
                }
                return s
            }
            let byUUID = Dictionary(speakers.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })

            var out = speakers.map { s -> Speaker in
                var s = s
                s.followers = s.isFollower ? [] : (followerLists[s.host] ?? []).map { byUUID[$0]?.name ?? "1 more" }
                return s
            }
            out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.publish(out)

            // A speaker didn't answer (e.g. macOS is still asking for Local
            // Network access, or Wi-Fi hiccuped): try again shortly.
            if infos.count < all.count {
                log.error("No device info from \(all.count - infos.count) speaker(s); retrying")
                let work = DispatchWorkItem { [weak self] in self?.refreshGroups() }
                self.retryWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
            }
        }
    }

    private func publish(_ list: [Speaker]) {
        if list != speakers {
            let summary = list.map { "\($0.name) [\($0.uuid) \($0.isFollower ? "follower" : "main")]" }
            log.info("Speakers: \(summary.joined(separator: ", "), privacy: .public)")
        }
        speakers = list
        onChange?(list)
    }

    // MARK: - NetServiceBrowserDelegate

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        pending.insert(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        resolved[service.name] = nil
        if !moreComing { refreshGroups() }
    }

    // MARK: - NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        pending.remove(sender)
        guard let ip = Self.ipv4(from: sender.addresses ?? []) ?? sender.hostName else { return }

        var uuid = sender.name
        if let txt = sender.txtRecordData() {
            let dict = NetService.dictionary(fromTXTRecord: txt)
            if let raw = dict["uuid"], let s = String(data: raw, encoding: .utf8) {
                uuid = s.replacingOccurrences(of: "uuid:", with: "")
                    .replacingOccurrences(of: "-", with: "")
                    .uppercased()
            }
        }
        // Fallback only: refreshGroups() replaces this with the exact ID from
        // getStatusEx. The TXT uuid is 32 hex chars; the device ID is its first 24.
        uuid = String(uuid.prefix(24))

        WiiMClient.shared.trust(host: ip)
        resolved[sender.name] = Speaker(uuid: uuid, name: sender.name, host: ip)
        refreshGroups()
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        pending.remove(sender)
    }

    private static func ipv4(from addresses: [Data]) -> String? {
        for data in addresses {
            let ip: String? = data.withUnsafeBytes { raw in
                guard let sa = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self),
                      sa.pointee.sa_family == sa_family_t(AF_INET) else { return nil }
                var addr = raw.baseAddress!.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
                return String(cString: buf)
            }
            if let ip { return ip }
        }
        return nil
    }
}
