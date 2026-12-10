import SwiftUI

/// The key chooser: first-run setup, and the rotation screen later on.
///
/// Two rules drive the whole screen:
/// 1. **Post-quantum first.** `SSHKeyAlgorithm.preferenceOrder` puts
///    ML-DSA-44 + Ed25519 at the top and `SSHKeyAlgorithm.preferred` preselects
///    it the moment this build can create one. Today it cannot (see
///    `SSHKeyAlgorithm`), so the row is shown, recommended and visibly
///    unavailable instead of hidden — the user should know what is coming and
///    why it is not here yet.
/// 2. **A classic key is never created silently.** Every non-post-quantum choice
///    goes through `confirming` → an alert spelling out that a quantum computer
///    could forge it, and, when rotating, that servers trusting the old key stop
///    accepting this device.
struct SSHKeyPickerView: View {
    /// The key this device holds right now; `nil` on first setup.
    let currentKey: SSHKeyInfo?
    let onCreated: (SSHKeyInfo) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: SSHKeyAlgorithm
    @State private var confirming: SSHKeyAlgorithm?
    @State private var isWorking = false
    @State private var errorMessage: String?

    init(currentKey: SSHKeyInfo?, onCreated: @escaping (SSHKeyInfo) -> Void) {
        self.currentKey = currentKey
        self.onCreated = onCreated
        _selection = State(initialValue: currentKey?.algorithm ?? SSHKeyAlgorithm.preferred)
    }

    private var isRotating: Bool { currentKey != nil }

    private var actionTitle: String {
        guard isRotating else { return "Create Key" }
        return selection == currentKey?.algorithm ? "Replace Key" : "Rotate Key"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    introCard

                    VStack(alignment: .leading, spacing: 8) {
                        sectionHeader("Key type")

                        VStack(spacing: 0) {
                            ForEach(Array(SSHKeyAlgorithm.preferenceOrder.enumerated()), id: \.element) { index, algorithm in
                                if index > 0 {
                                    Divider().padding(.leading, 44)
                                }
                                optionRow(algorithm)
                            }
                        }
                        .background(cardBackground)
                    }

                    detailCard

                    if let errorMessage {
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(cardBackground)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(isRotating ? "Change SSH Key" : "Choose SSH Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isWorking)
                }
            }
            .safeAreaInset(edge: .bottom) {
                actionBar
            }
            .alert(
                isRotating ? "Rotate to a classic key?" : "This key is not post-quantum safe",
                isPresented: Binding(
                    get: { confirming != nil },
                    set: { if !$0 { confirming = nil } }
                ),
                presenting: confirming
            ) { algorithm in
                Button("Cancel", role: .cancel) { confirming = nil }
                Button(actionTitle, role: .destructive) {
                    confirming = nil
                    create(algorithm)
                }
            } message: { algorithm in
                Text(confirmationMessage(for: algorithm))
            }
        }
    }

    // MARK: - Sections

    private var introCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(isRotating
                 ? "This device already has a key. Changing it makes a new one — the old public key stops working everywhere it was installed."
                 : "This key identifies this device when it logs in over SSH. Pick the type you want; you can change it later.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)

            if let currentKey {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.caption)
                    Text("Current: \(currentKey.algorithm.title)")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private func optionRow(_ algorithm: SSHKeyAlgorithm) -> some View {
        Button {
            selection = algorithm
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selection == algorithm ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selection == algorithm ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    Text(algorithm.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(algorithm.isCreatable ? .primary : .secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    HStack(spacing: 6) {
                        badge(
                            text: algorithm.isPostQuantum ? "Post-quantum" : "Classic",
                            color: algorithm.isPostQuantum ? .green : .orange
                        )
                        if algorithm.isPostQuantum {
                            badge(text: "Recommended", color: .accentColor)
                        }
                        if currentKey?.algorithm == algorithm {
                            badge(text: "Current", color: .secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    Text(algorithm.openSSHName)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    if let reason = algorithm.unavailableReason {
                        Text("Not available in this build — \(reason)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if let requirement = algorithm.serverRequirement {
                        Text(requirement)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!algorithm.isCreatable)
        .accessibilityElement(children: .combine)
        .accessibilityHint(algorithm.isCreatable
                           ? "Selects \(algorithm.title)"
                           : (algorithm.unavailableReason ?? "Unavailable"))
    }

    private var detailCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionHeader("What you get")

            Text(selection.title)
                .font(.headline)
                .padding(.horizontal, 4)

            bullet(selection.isPostQuantum
                   ? "Signatures stay unforgeable even to a future quantum computer."
                   : "A quantum computer running Shor's algorithm could forge signatures made with this key.")
            bullet(selection.storage.detail)
            if let requirement = selection.serverRequirement {
                bullet(requirement)
            }
            if !selection.isPostQuantum {
                bullet("Raemote asks before creating a classic key — the post-quantum option is preferred, and this screen defaults to it as soon as it can sign.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
    }

    private var actionBar: some View {
        VStack(spacing: 8) {
            if !selection.isPostQuantum {
                Text("You'll be asked to confirm a classic key.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                if selection.isPostQuantum {
                    create(selection)
                } else {
                    confirming = selection
                }
            } label: {
                Group {
                    if isWorking {
                        ProgressView()
                    } else {
                        Text(actionTitle)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isWorking || !selection.isCreatable)
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 6)
        .background(.bar)
    }

    // MARK: - Pieces

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .foregroundStyle(.secondary)
            .padding(.leading, 4)
    }

    private func confirmationMessage(for algorithm: SSHKeyAlgorithm) -> String {
        var parts: [String] = [
            "\(algorithm.title) keys are safe against today's computers, but a future quantum computer running Shor's algorithm could forge them.",
            "Raemote's post-quantum option (ML-DSA-44 + Ed25519) is not available yet — the SSH client library cannot sign with it.",
        ]
        if let currentKey, currentKey.algorithm != algorithm {
            parts.append("The current \(currentKey.algorithm.title) key is deleted, and every server that trusts it stops accepting this device until you install the new public key.")
        } else if currentKey != nil {
            parts.append("The current key is deleted, and every server that trusts it stops accepting this device until you install the new public key.")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: - Action

    private func create(_ algorithm: SSHKeyAlgorithm) {
        guard !isWorking else { return }
        isWorking = true
        errorMessage = nil
        Task {
            do {
                let info = try await SSHKeyStore.shared.create(algorithm)
                onCreated(info)
                isWorking = false
                dismiss()
            } catch {
                isWorking = false
                errorMessage = error.localizedDescription
            }
        }
    }
}

#Preview("First key") {
    SSHKeyPickerView(currentKey: nil) { _ in }
}
