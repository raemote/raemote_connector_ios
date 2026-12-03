import Foundation
import Observation

/// The latest published raemote server release, checked at most once a day.
///
/// The iOS app cannot update a server itself. This drives the per-server update
/// row, the instructions sheet, and the local notification posted by
/// `ServerUpdateNotifier`; the actual install runs on the server (or through its
/// SSH Shell). The check is best effort: offline or rate-limited requests leave
/// the last cached answer in place and retry after an hour instead of on every
/// launch.
@MainActor
@Observable
final class ServerUpdateChecker {
    static let shared = ServerUpdateChecker()

    private enum Keys {
        static let latestVersion = "raemote.update.latestVersion"
        static let checkedAt = "raemote.update.checkedAt"
    }

    private static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let retryInterval: TimeInterval = 60 * 60

    private(set) var latestVersion: String?
    private(set) var isChecking = false

    private let defaults: UserDefaults
    private let session: URLSession

    init(defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.defaults = defaults
        self.session = session
        self.latestVersion = defaults.string(forKey: Keys.latestVersion)
    }

    /// Check at most once per day. `force` is for a future manual refresh.
    func checkIfDue(force: Bool = false, now: Date = .now) async {
        guard !isChecking else { return }
        let last = defaults.object(forKey: Keys.checkedAt) as? Date
        guard force || Self.isDue(lastChecked: last, now: now) else { return }

        isChecking = true
        defer { isChecking = false }

        do {
            let version = try await fetchLatestVersion()
            latestVersion = version
            defaults.set(version, forKey: Keys.latestVersion)
            defaults.set(now, forKey: Keys.checkedAt)
        } catch {
            // Try again in an hour, not on every launch.
            defaults.set(
                now.addingTimeInterval(-(Self.checkInterval - Self.retryInterval)),
                forKey: Keys.checkedAt
            )
        }
    }

    /// Whether a server at `version` is behind the latest known release.
    func updateAvailable(for version: String?) -> Bool {
        guard let latestVersion, let version else { return false }
        return Self.isNewer(latestVersion, than: version)
    }

    nonisolated static func isDue(lastChecked: Date?, now: Date) -> Bool {
        guard let lastChecked else { return true }
        return now.timeIntervalSince(lastChecked) >= checkInterval
    }

    /// Compare numeric release versions, ignoring a leading `v`, a pre-release
    /// suffix (`-rc1`) and a build suffix (`+…`). Unparseable values are never
    /// considered newer.
    nonisolated static func isNewer(_ latest: String, than current: String) -> Bool {
        guard let latest = parse(latest), let current = parse(current) else { return false }
        for (latestPart, currentPart) in zip(latest, current) where latestPart != currentPart {
            return latestPart > currentPart
        }
        return false
    }

    nonisolated static func parse(_ version: String) -> [Int]? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") { text.removeFirst() }
        text = text.split(separator: "-", maxSplits: 1).first.map(String.init) ?? text
        text = text.split(separator: "+", maxSplits: 1).first.map(String.init) ?? text
        let parts = text.split(separator: ".")
        guard (2...3).contains(parts.count) else { return nil }
        var numbers = parts.compactMap { Int($0) }
        guard numbers.count == parts.count else { return nil }
        while numbers.count < 3 { numbers.append(0) }
        return numbers
    }

    private struct Release: Decodable {
        let tagName: String

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
        }
    }

    private static let releaseURLs = [
        URL(string: "https://gitee.com/api/v5/repos/pppkin/raemote_cli/releases/latest")!,
        URL(string: "https://api.github.com/repos/raemote/raemote_cli/releases/latest")!,
    ]

    private func fetchLatestVersion() async throws -> String {
        var lastError: Error?
        for url in Self.releaseURLs {
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 4
                request.setValue("raemote-connector-ios", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode)
                else {
                    throw URLError(.badServerResponse)
                }
                let release = try JSONDecoder().decode(Release.self, from: data)
                var tag = release.tagName.trimmingCharacters(in: .whitespacesAndNewlines)
                if tag.hasPrefix("v") { tag.removeFirst() }
                guard !tag.isEmpty else { throw URLError(.cannotParseResponse) }
                return tag
            } catch {
                lastError = error
            }
        }
        throw lastError ?? URLError(.unknown)
    }
}
