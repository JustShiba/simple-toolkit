import Foundation

struct GitHubRelease: Decodable, Sendable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool

    static func components(_ tag: String) -> [Int]? {
        let version = tag.hasPrefix("v") ? tag.dropFirst() : tag[...]
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(pieces.count), pieces.allSatisfy({
            !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } && Int($0) != nil
        }) else { return nil }
        return pieces.compactMap { Int($0) } + (pieces.count == 2 ? [0] : [])
    }

    func newerThan(_ installed: String) throws -> String? {
        guard !draft, !prerelease, let remote = Self.components(tag_name),
              let local = Self.components(installed) else { throw URLError(.cannotParseResponse) }
        return local.lexicographicallyPrecedes(remote) ? remote.map(String.init).joined(separator: ".") : nil
    }

    static func latest() async throws -> GitHubRelease {
        let url = URL(string: "https://api.github.com/repos/JustShiba/simple-toolkit/releases/latest")!
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Simple-Toolkit", forHTTPHeaderField: "User-Agent")
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.url?.host == url.host else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

@MainActor
final class UpdateChecker {
    enum Status: Equatable { case idle, checking, current, available(String), failed }
    static let releases = URL(string: "https://github.com/JustShiba/simple-toolkit/releases/latest")!
    private let defaults: UserDefaults
    private let version: String
    private let fetch: @Sendable () async throws -> GitHubRelease
    private var request: Task<Void, Never>?
    private var timer: Timer?
    private var background = false
    private(set) var status = Status.idle { didSet { onChange?() } }
    var onChange: (() -> Void)?

    init(defaults: UserDefaults, version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0",
         fetch: @escaping @Sendable () async throws -> GitHubRelease = GitHubRelease.latest) {
        self.defaults = defaults
        self.version = version
        self.fetch = fetch
        if let latest = defaults.string(forKey: "updates.available"),
           let newer = try? GitHubRelease(tag_name: latest, draft: false, prerelease: false).newerThan(version) {
            status = .available(newer)
        }
    }

    var automatic: Bool {
        get { defaults.bool(forKey: "updates.automatic") }
        set {
            defaults.set(newValue, forKey: "updates.automatic")
            if !newValue && background {
                stop()
                status = .idle
            }
            schedule()
        }
    }

    func schedule() {
        timer?.invalidate()
        timer = nil
        guard automatic, request == nil else { return }
        let previous = defaults.object(forKey: "updates.attempt") as? Date ?? .distantPast
        let delay = previous.addingTimeInterval(86400).timeIntervalSinceNow
        if delay <= 0 || delay > 86400 { check(automatically: true); return }
        timer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        timer?.tolerance = 600
    }

    func check(automatically: Bool = false) {
        guard request == nil, !automatically || automatic else { return }
        timer?.invalidate()
        background = automatically
        defaults.set(Date(), forKey: "updates.attempt")
        status = .checking
        request = Task { [weak self, fetch, version] in
            do {
                let latest = try await fetch().newerThan(version)
                guard !Task.isCancelled, let self else { return }
                self.defaults.set(latest, forKey: "updates.available")
                self.status = latest.map(Status.available) ?? .current
            } catch {
                guard !Task.isCancelled else { return }
                self?.status = .failed
            }
            self?.request = nil
            self?.background = false
            self?.schedule()
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        request?.cancel()
        request = nil
        background = false
    }
}
