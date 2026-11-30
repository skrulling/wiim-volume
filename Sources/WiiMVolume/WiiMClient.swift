import Foundation

/// Talks to WiiM / LinkPlay speakers over their local HTTPS API
/// (`https://<ip>/httpapi.asp?command=...`).
///
/// The speakers use a self-signed certificate, so the delegate accepts the
/// server certificate, but only for hosts we found ourselves via Bonjour.
final class WiiMClient: NSObject, URLSessionDelegate {
    static let shared = WiiMClient()

    struct PlayerStatus {
        var volume: Int
        var muted: Bool
        var playing: Bool
    }

    struct GroupInfo {
        /// UUIDs (uppercase, no dashes) of speakers following this one.
        var slaveUUIDs: [String]
    }

    private let lock = NSLock()
    private var trustedHosts = Set<String>()

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 5
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func trust(host: String) {
        lock.lock(); trustedHosts.insert(host); lock.unlock()
    }

    private func isTrusted(_ host: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return trustedHosts.contains(host)
    }

    // MARK: - Commands

    /// Runs a raw API command. Completion is called on the main queue.
    func command(_ host: String, _ cmd: String, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let url = URL(string: "https://\(host)/httpapi.asp?command=\(cmd)") else {
            completion(.failure(URLError(.badURL)))
            return
        }
        session.dataTask(with: url) { data, response, error in
            let result: Result<Data, Error>
            if let error {
                result = .failure(error)
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(URLError(.badServerResponse))
            } else {
                result = .success(data ?? Data())
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    func setVolume(_ host: String, _ volume: Int, completion: @escaping (Bool) -> Void) {
        let v = max(0, min(100, volume))
        command(host, "setPlayerCmd:vol:\(v)") { completion((try? $0.get()) != nil) }
    }

    func setMute(_ host: String, _ muted: Bool, completion: @escaping (Bool) -> Void) {
        command(host, "setPlayerCmd:mute:\(muted ? 1 : 0)") { completion((try? $0.get()) != nil) }
    }

    func status(_ host: String, completion: @escaping (PlayerStatus?) -> Void) {
        command(host, "getPlayerStatus") { result in
            guard let data = try? result.get(),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                completion(nil); return
            }
            let vol = Int(json["vol"] as? String ?? "") ?? 0
            let mute = (json["mute"] as? String) == "1"
            // Documented states: stop, play, loading, pause. "loading" is the
            // gap between tracks or while buffering, so it counts as playing.
            let state = json["status"] as? String
            let playing = state == "play" || state == "loading"
            completion(PlayerStatus(volume: vol, muted: mute, playing: playing))
        }
    }

    struct DeviceInfo {
        /// 24-character device ID, the same one `multiroom:getSlaveList` uses.
        var uuid: String
        var name: String?
        /// `group` is "1" for a speaker following another one in a group.
        var isFollower: Bool
    }

    /// Documented `getStatusEx` device information.
    func deviceInfo(_ host: String, completion: @escaping (DeviceInfo?) -> Void) {
        command(host, "getStatusEx") { result in
            guard let data = try? result.get(),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let uuid = json["uuid"] as? String, !uuid.isEmpty else {
                completion(nil); return
            }
            completion(DeviceInfo(uuid: uuid.uppercased(),
                                  name: json["DeviceName"] as? String,
                                  isFollower: (json["group"] as? String) == "1"))
        }
    }

    /// Undocumented `multiroom:getSlaveList`; used only to name a group's followers.
    func group(_ host: String, completion: @escaping (GroupInfo?) -> Void) {
        command(host, "multiroom:getSlaveList") { result in
            guard let data = try? result.get(),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                completion(nil); return
            }
            let slaves = (json["slave_list"] as? [[String: Any]]) ?? []
            let uuids = slaves.compactMap { ($0["uuid"] as? String)?.uppercased() }
            completion(GroupInfo(slaveUUIDs: uuids))
        }
    }

    // MARK: - URLSessionDelegate

    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = space.serverTrust,
           isTrusted(space.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
