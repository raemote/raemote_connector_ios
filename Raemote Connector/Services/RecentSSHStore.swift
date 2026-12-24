import Foundation

/// The Recent tab's SSH history: *destinations*, not live sessions.
///
/// A session belongs to one app launch (its iroh connection dies with the
/// process), so what is worth remembering is "I connected as alice to this
/// server". Tapping a row resumes a live hidden session for that destination
/// when one exists, otherwise it starts a fresh login with the same username —
/// nothing secret is written to disk.
@MainActor
@Observable
final class RecentSSHStore {
    static let shared = RecentSSHStore()

    struct Entry: Codable, Identifiable, Hashable, Sendable {
        let nodeId: String
        let username: String
        let lastUsed: Date
        /// Last kind of session opened for this destination, so the login
        /// sheet remembers a tmux preference. Older entries have no field and
        /// read as a plain shell.
        var kind: String? = nil
        /// Last tmux session name used, restored by the login sheet.
        var tmuxSession: String? = nil

        var id: String { "\(nodeId)/\(username)" }
    }

    private(set) var entries: [Entry] = []

    private let defaults: UserDefaults
    private let storageKey = "recentSSH"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = decoded.sorted { $0.lastUsed > $1.lastUsed }
        }
    }

    func username(for nodeId: String) -> String? {
        entries.first { $0.nodeId == nodeId }?.username
    }

    /// Every username this server has been logged in as, most recently used
    /// first, without duplicates — the list the login sheet offers after the
    /// first account has been used. Scoped to one node id, so two servers that
    /// share a username never see each other's history.
    func usernames(for nodeId: String) -> [String] {
        var seen = Set<String>()
        return entries
            .filter { $0.nodeId == nodeId }
            .map(\.username)
            .filter { seen.insert($0).inserted }
    }

    func record(
        nodeId: String,
        username: String,
        kind: SSHSessionKind = .shell,
        tmuxSession: String? = nil
    ) {
        let entry = Entry(
            nodeId: nodeId,
            username: username,
            lastUsed: .now,
            kind: kind.rawValue,
            tmuxSession: tmuxSession
        )
        entries.removeAll { $0.id == entry.id }
        entries.insert(entry, at: 0)
        save()
    }

    /// The most recent destination for a (server, username) pair.
    func entry(nodeId: String, username: String) -> Entry? {
        entries.first { $0.nodeId == nodeId && $0.username == username }
    }

    func remove(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    func removeAll(nodeId: String) {
        entries.removeAll { $0.nodeId == nodeId }
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
