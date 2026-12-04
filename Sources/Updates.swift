import Foundation

/// Asks GitHub whether there is a newer Sprawl: automatically at most once a day (unless turned off), or when asked.
/// This is the only network code in Sprawl. It sends nothing about the user or their drawings: one plain request
/// for the latest release, without cookies, cache or a detailed User-Agent.
final class Updates {
    /// Sprawl's repository by its number, which GitHub never changes or gives to anyone else: renaming the account
    /// or the repository can't break the check, and nobody who later takes the old name can pose as Sprawl.
    private static let latestRelease = URL(string: "https://api.github.com/repositories/1482665208/releases/latest")!
    static let interval: TimeInterval = 24 * 60 * 60

    /// A newer version and the page to download it from, as GitHub names it today.
    struct Release: Equatable {
        var version: String
        var page: URL
    }

    enum Result: Equatable { case newer(Release), upToDate, failed }

    let current: String
    private let defaults: UserDefaults
    /// Gets the latest release from GitHub, or nil. Replaced in tests, so they never go online.
    var fetch: (@escaping (Data?) -> Void) -> Void = Updates.download

    init(current: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0",
         defaults: UserDefaults = .standard) {
        self.current = current
        self.defaults = defaults
    }

    /// On unless turned off in the Sprawl menu.
    var isAutomatic: Bool {
        get { defaults.object(forKey: "checksForUpdates") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "checksForUpdates") }
    }

    private var lastCheck: Date? {
        get { defaults.object(forKey: "lastUpdateCheck") as? Date }
        set { defaults.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// The newest version already told about, so an automatic check mentions each version only once.
    private var announced: String? {
        get { defaults.string(forKey: "announcedVersion") }
        set { defaults.set(newValue, forKey: "announcedVersion") }
    }

    /// Checks if automatic checks are on and the last one was long enough ago. `found` gets a newer version
    /// that was not mentioned before, on the main thread.
    func checkIfDue(now: Date = Date(), found: @escaping (Release) -> Void) {
        guard isAutomatic else { return }
        if let last = lastCheck, last <= now, now.timeIntervalSince(last) < Updates.interval { return }
        check { [weak self] result in
            guard let self, result != .failed else { return }      // offline: tried again on the next occasion
            lastCheck = now
            guard case .newer(let release) = result, release.version != announced else { return }
            announced = release.version
            found(release)
        }
    }

    /// Asks right away. `done` runs on the main thread.
    func check(done: @escaping (Result) -> Void) {
        let current = current
        fetch { data in
            let result: Result
            if let data, let latest = Updates.release(from: data) {
                result = Updates.isNewer(latest.version, than: current) ? .newer(latest) : .upToDate
            } else {
                result = .failed
            }
            DispatchQueue.main.async { done(result) }
        }
    }

    /// Reads GitHub's answer: "v0.2.1" becomes "0.2.1", and the release page must be a plain page on github.com.
    /// Nil for drafts and anything that is not a plain version number.
    static func release(from data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["draft"] as? Bool != true, json["prerelease"] as? Bool != true,
              let tag = json["tag_name"] as? String, let link = json["html_url"] as? String,
              let page = URL(string: link), page.scheme == "https", page.host == "github.com", page.user == nil, page.port == nil,
              page.query == nil, page.fragment == nil,
              page.pathComponents.count == 6, Array(page.pathComponents[3...]) == ["releases", "tag", tag] else { return nil }
        let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isASCII) && Int($0) != nil }) else { return nil }
        return Release(version: version, page: page)
    }

    /// 0.10 is newer than 0.9, and 0.2.1 is newer than 0.2.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private static func download(_ done: @escaping (Data?) -> Void) {
        // The automated checks never go online.
        guard ProcessInfo.processInfo.environment["SPRAWL_NO_NETWORK"] == nil else { done(nil); return }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        var request = URLRequest(url: latestRelease)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Sprawl", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { data, response, _ in
            done((response as? HTTPURLResponse)?.statusCode == 200 ? data : nil)
            session.finishTasksAndInvalidate()
        }.resume()
    }
}
