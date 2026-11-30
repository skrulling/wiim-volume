import Foundation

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

    /// Re-check which speakers lead / follow, without re-browsing.
    func refreshGroups() {
        let all = Array(resolved.values)
        guard !all.isEmpty else { publish([]); return }

        var followersByLeader: [String: [String]] = [:]
        let byUUID = Dictionary(all.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        let groupQuery = DispatchGroup()

        for s in all {
            groupQuery.enter()
            WiiMClient.shared.group(s.host) { info in
                if let info {
                    followersByLeader[s.uuid] = info.slaveUUIDs
                }
                groupQuery.leave()
            }
        }

        groupQuery.notify(queue: .main) {
            let followerUUIDs = Set(followersByLeader.values.flatMap { $0 })
            var out: [Speaker] = []
            for var s in all {
                s.isFollower = followerUUIDs.contains(s.uuid)
                s.followers = (followersByLeader[s.uuid] ?? []).map { byUUID[$0]?.name ?? "1 more" }
                out.append(s)
            }
            out.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            self.publish(out)
        }
    }

    private func publish(_ list: [Speaker]) {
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
        // The TXT uuid is 32 hex chars; getSlaveList reports only the first 24.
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
