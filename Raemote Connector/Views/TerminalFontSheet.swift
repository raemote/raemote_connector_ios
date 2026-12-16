import SwiftUI

/// The terminal font picker: family, size, and a live preview.
///
/// Every change is reported immediately through `onChange`, which is what makes
/// the preview honest — the sheet is a window onto the real terminal, not a
/// form that only takes effect when it closes. The change is a *config* change,
/// so the session survives it: same grid, same scrollback, same shell.
struct TerminalFontSheet: View {
    /// Called with each new choice, as it is made.
    let onChange: (TerminalFontSettings) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var settings: TerminalFontSettings
    @State private var families: [String] = []

    init(settings: TerminalFontSettings, onChange: @escaping (TerminalFontSettings) -> Void) {
        _settings = State(initialValue: settings)
        self.onChange = onChange
    }

    var body: some View {
        NavigationStack {
            Form {
                previewSection
                sizeSection
                familySection
                resetSection
            }
            .raemoteListStyle()
            .navigationTitle("Terminal Font")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                // Enumerating CoreText is cheap but not free, and it must not
                // happen on every keystroke of a redraw — once per presentation.
                if families.isEmpty {
                    families = TerminalFontCatalog.families()
                }
            }
        }
    }

    // MARK: - Sections

    private var previewSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                previewLine("user@server ~ % git status")
                    .foregroundStyle(.green)
                previewLine("On branch main, up to date.")
                previewLine("0123456789 iIlL|1 ~ {}[]() <>=+-*/")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } header: {
            Text("Preview")
        } footer: {
            RaemoteNote(
                "Changes apply live to every session.",
                helpTitle: "Terminal font size",
                helpMessage: "Pinching the terminal changes the size of that session for as long as it stays open; a size chosen here applies to every session and replaces it."
            )
        }
    }

    private var sizeSection: some View {
        Section {
            Stepper(value: sizeBinding, in: TerminalFontSettings.sizeRange, step: TerminalFontSettings.sizeStep) {
                HStack {
                    Text("Size")
                    Spacer()
                    Text(settings.size.map { "\(Int($0)) pt" } ?? "Default")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            Slider(value: sizeBinding, in: TerminalFontSettings.sizeRange, step: TerminalFontSettings.sizeStep) {
                Text("Size")
            } minimumValueLabel: {
                Text("A").font(.system(size: 11, weight: .semibold))
            } maximumValueLabel: {
                Text("A").font(.system(size: 20, weight: .semibold))
            }
            RaemoteSecondaryButton("Use Default Size") {
                update(settings.settingSize(nil))
            }
            .disabled(settings.size == nil)
        } header: {
            Text("Size")
        }
    }

    private var familySection: some View {
        Section {
            familyRow(title: "Default", family: nil)
            ForEach(families, id: \.self) { family in
                familyRow(title: family, family: family)
            }
        } header: {
            Text("Font")
        } footer: {
            RaemoteNote(
                families.isEmpty
                    ? "No extra monospaced fonts on this device."
                    : "Monospaced fonts only.",
                helpTitle: "Terminal fonts",
                helpMessage: families.isEmpty
                    ? "This device reports no extra monospaced fonts, so the terminal keeps its own."
                    : "Default leaves the choice to the terminal emulator. Only monospaced fonts this device can render are listed — anything else would break the grid."
            )
        }
    }

    @ViewBuilder
    private var resetSection: some View {
        Section {
            RaemoteSecondaryButton("Reset to Default", role: .destructive) {
                update(.default)
            }
            .disabled(settings.isDefault)
        }
    }

    // MARK: - Rows

    private func previewLine(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.init(TerminalFontCatalog.font(family: settings.family, size: CGFloat(settings.effectiveSize))))
            .lineLimit(1)
            .minimumScaleFactor(0.5)
    }

    private func familyRow(title: String, family: String?) -> some View {
        Button {
            update(settings.settingFamily(family))
        } label: {
            HStack(spacing: 12) {
                // Drawn in the font it names, so the list previews itself.
                Text(verbatim: title)
                    .font(.init(TerminalFontCatalog.font(family: family, size: 17)))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                if settings.family == family {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(settings.family == family ? [.isSelected] : [])
    }

    // MARK: - State

    /// The stepper and the slider share one value, and it is always a size —
    /// touching either one is what turns "Default" into a stored number.
    private var sizeBinding: Binding<Float> {
        Binding(
            get: { settings.effectiveSize },
            set: { update(settings.settingSize($0)) }
        )
    }

    private func update(_ newValue: TerminalFontSettings) {
        guard newValue != settings else { return }
        settings = newValue
        onChange(newValue)
    }
}
