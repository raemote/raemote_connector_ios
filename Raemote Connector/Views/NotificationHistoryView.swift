import SwiftUI

/// The **Notifications** tab: recent notification history, newest first, with
/// today's quota at the top. The subscription entry is only shown when
/// `RaemoteFeatures.proEnabled` is on.
///
/// Rows arrive live: the Notification Service Extension posts a Darwin
/// notification after appending, and the store reloads when the app returns to
/// the foreground.
struct NotificationHistoryView: View {
    let servers: [Server]
    let onOpen: (RaemoteNotificationTarget) -> Void

    @State private var history = NotificationHistoryStore.shared
    @State private var store = RaemoteStoreKitManager.shared
    @State private var pushManager = PushRegistrationManager.shared
    @State private var usage: PushUsage?
    @State private var usageError: String?
    @State private var isLoadingUsage = false
    @State private var showPro = false
    @State private var showClearConfirmation = false

    var body: some View {
        List {
            Section("Quota") {
                quotaRow
            }

            if RaemoteFeatures.proEnabled {
                Section("Subscription") {
                    VStack(spacing: 8) {
                        RaemotePrimaryButton(
                            planLabel == "Pro" ? "Manage Raemote Pro" : "Upgrade to Raemote Pro",
                            systemImage: "sparkles"
                        ) {
                            showPro = true
                        }
                        RaemoteNote("Current plan: \(planLabel)")
                    }
                }
            }

            if history.entries.isEmpty {
                Section {
                    ContentUnavailableView(
                        "No Notifications",
                        systemImage: "bell",
                        description: Text("Notifications from your servers appear here.")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("History") {
                    ForEach(history.entries) { entry in
                        row(entry)
                    }
                    .onDelete(perform: delete)
                }
                Section {
                    RaemoteSecondaryButton("Clear History", role: .destructive) {
                        showClearConfirmation = true
                    }
                }
            }
        }
        .raemoteListStyle()
        .onAppear {
            history.start()
            history.reload()
        }
        .task(id: history.entries.first?.id) {
            await loadUsage()
        }
        .onChange(of: pushManager.enabledNodeIds) { _, _ in
            Task { await loadUsage() }
        }
        .sheet(isPresented: $showPro) {
            if RaemoteFeatures.proEnabled {
                ProSubscriptionView()
            }
        }
        .confirmationDialog(
            "Clear notification history?",
            isPresented: $showClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear History", role: .destructive) {
                history.clear()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears this list only.")
        }
    }

    @ViewBuilder
    private var quotaRow: some View {
        if let usage {
            VStack(alignment: .leading, spacing: RaemoteMetrics.spacing) {
                HStack {
                    Text("Today")
                    Spacer()
                    Text("\(usage.used) / \(usage.limit)")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: Double(usage.used), total: Double(max(usage.limit, 1)))
                HStack {
                    Text("\(usage.remaining) left")
                    Spacer()
                    Text("Resets \(usage.resetDate, format: .dateTime.hour().minute())")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 2)
        } else if isLoadingUsage {
            HStack(spacing: RaemoteMetrics.spacing) {
                ProgressView()
                Text("Checking quota…")
                    .foregroundStyle(.secondary)
            }
        } else if let usageError {
            VStack(alignment: .leading, spacing: RaemoteMetrics.spacing) {
                Text(usageError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                RaemoteSecondaryButton("Try Again", systemImage: "arrow.clockwise") {
                    Task { await loadUsage() }
                }
            }
        }
    }

    private var planLabel: String {
        if store.entitlement?.isPro == true || usage?.plan == "pro" {
            return String(localized: "Pro")
        }
        return String(localized: "Free")
    }

    private func loadUsage() async {
        guard !isLoadingUsage else { return }
        guard let server = pushManager.firstPushEnabledServer() else {
            usage = nil
            usageError = String(localized: "Turn on notifications for a server to see quota.")
            return
        }
        isLoadingUsage = true
        defer { isLoadingUsage = false }
        do {
            usage = try await pushManager.fetchUsage(for: server)
            usageError = nil
        } catch {
            if usage == nil {
                usageError = error.localizedDescription
            }
        }
    }

    private func delete(_ offsets: IndexSet) {
        let ids = offsets.map { history.entries[$0].id }
        for id in ids {
            history.remove(id: id)
        }
    }

    @ViewBuilder
    private func row(_ entry: RaemoteNotificationHistoryEntry) -> some View {
        if let target = entry.target {
            Button {
                onOpen(target)
            } label: {
                rowContent(entry)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Delete", systemImage: "trash", role: .destructive) {
                    history.remove(id: entry.id)
                }
            }
        } else {
            rowContent(entry)
                .contextMenu {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        history.remove(id: entry.id)
                    }
                }
        }
    }

    private func rowContent(_ entry: RaemoteNotificationHistoryEntry) -> some View {
        HStack(alignment: .top, spacing: RaemoteMetrics.spacing) {
            RaemoteIcon(systemName: icon(for: entry.target))
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Text(entry.receivedAt, style: .relative)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(entry.body)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Text(destinationLabel(for: entry))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func icon(for target: RaemoteNotificationTarget?) -> String {
        switch target {
        case .app:
            return "square.grid.2x2.fill"
        case .ssh:
            return "terminal.fill"
        case .server, .none:
            return "server.rack"
        }
    }

    private func destinationLabel(for entry: RaemoteNotificationHistoryEntry) -> String {
        let serverName = entry.nodeId.flatMap { nodeId in
            servers.first { $0.nodeId == nodeId }?.displayName
        }
        var parts: [String] = []
        if let serverName {
            parts.append(serverName)
        }
        switch entry.target {
        case .app(_, let appName, _):
            parts.append(appName)
        case .ssh(_, let username):
            parts.append(username.map { "SSH · \($0)" } ?? "SSH")
        case .server, .none:
            break
        }
        return parts.joined(separator: " · ")
    }
}
