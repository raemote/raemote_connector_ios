import SwiftUI

/// The key chooser: first-run setup, and rotation later on. Post-quantum is
/// listed first and recommended even when this build cannot create it yet; a
/// classic key always goes through a confirmation alert.
struct SSHKeyPickerView: View {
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

    private var actionTitle: LocalizedStringKey {
        guard isRotating else { return "Create Key" }
        return selection == currentKey?.algorithm ? "Replace Key" : "Rotate Key"
    }

    private var currentKeyDescription: LocalizedStringKey {
        guard let currentKey else { return "You can change it later." }
        return "Current: \(currentKey.algorithm.title)"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(systemName: "key.fill", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isRotating ? "Replace this device's key" : "Pick a key type")
                                .font(.body.weight(.medium))
                            Text(currentKeyDescription)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        RaemoteHelpButton(
                            title: isRotating ? "Change SSH key" : "SSH key",
                            message: isRotating
                                ? "This device already has a key. Changing it makes a new one — the old public key stops working everywhere it was installed."
                                : "This key identifies this device when it logs in over SSH. Pick the type you want; you can change it later."
                        )
                    }
                    .padding(.vertical, 2)
                }

                Section("Key Type") {
                    ForEach(SSHKeyAlgorithm.preferenceOrder) { algorithm in
                        optionRow(algorithm)
                    }
                }

                Section("Details") {
                    HStack(alignment: .center, spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(
                            systemName: selection.isPostQuantum ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                            color: selection.isPostQuantum ? .green : .orange
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(selection.title)
                                .font(.body.weight(.medium))
                            Text(selection.isPostQuantum
                                 ? "Quantum-resistant signatures."
                                 : "Not quantum-resistant; you'll confirm first.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        RaemoteHelpButton(
                            title: LocalizedStringKey(selection.title),
                            message: LocalizedStringKey(detailMessage(for: selection))
                        )
                    }
                    .padding(.vertical, 2)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .lineLimit(3)
                    }
                }
            }
            .raemoteListStyle()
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

    // MARK: - Rows

    private func optionRow(_ algorithm: SSHKeyAlgorithm) -> some View {
        Button {
            selection = algorithm
        } label: {
            HStack(alignment: .top, spacing: RaemoteMetrics.spacing) {
                Image(systemName: selection == algorithm ? "largecircle.fill.circle" : "circle")
                    .font(.title3)
                    .foregroundStyle(selection == algorithm ? Color.accentColor : Color.secondary)
                    .frame(width: 24, alignment: .center)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 4) {
                    Text(LocalizedStringKey(algorithm.title))
                        .font(.body.weight(.medium))
                        .foregroundStyle(algorithm.isCreatable ? .primary : .secondary)
                        .lineLimit(1)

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
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if !algorithm.isCreatable {
                        Text("Not available in this build yet")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if let requirement = algorithm.serverRequirement {
                        Text(LocalizedStringKey(requirement))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!algorithm.isCreatable)
        .accessibilityElement(children: .combine)
        .accessibilityHint(algorithm.isCreatable
                           ? String(format: String(localized: "Selects %@"), algorithm.title)
                           : (algorithm.unavailableReason ?? String(localized: "Unavailable")))
    }

    private var actionBar: some View {
        RaemotePrimaryButton(actionTitle, isLoading: isWorking) {
            if selection.isPostQuantum {
                create(selection)
            } else {
                confirming = selection
            }
        }
        .disabled(isWorking || !selection.isCreatable)
        .padding(.horizontal, RaemoteMetrics.cardPadding)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.bar)
    }

    // MARK: - Copy

    private func detailMessage(for algorithm: SSHKeyAlgorithm) -> String {
        var lines: [String] = []
        lines.append(algorithm.isPostQuantum
            ? String(localized: "Signatures stay unforgeable even to a future quantum computer.")
            : String(localized: "A quantum computer running Shor's algorithm could forge signatures made with this key."))
        lines.append(algorithm.storage.detail)
        if let requirement = algorithm.serverRequirement {
            lines.append(requirement)
        }
        if let reason = algorithm.unavailableReason {
            lines.append(String(format: String(localized: "Not available in this build — %@"), reason))
        }
        if !algorithm.isPostQuantum {
            lines.append(String(localized: "Raemote asks before creating a classic key — the post-quantum option is preferred, and this screen defaults to it as soon as it can sign."))
        }
        return lines.joined(separator: "\n\n")
    }

    private func badge(text: LocalizedStringKey, color: Color) -> some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func confirmationMessage(for algorithm: SSHKeyAlgorithm) -> String {
        var message = String(format: String(localized: "%@ is not quantum-resistant; a future quantum computer could forge it."), algorithm.title)
        if currentKey != nil {
            message += "\n\n" + String(localized: "The current key is deleted, and servers trusting it will reject this device until you install the new public key.")
        }
        return message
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
