import SwiftUI

/// The terminal's settings sheet: appearance, font family, size, and a live
/// preview of all three.
///
/// Every change is reported immediately, which is what makes the preview
/// honest — the sheet is a window onto the real terminal, not a form that only
/// takes effect when it closes. Both changes are configuration updates, so the
/// session survives them: same grid, same scrollback, same shell.
struct TerminalSettingsSheet: View {
    /// Called with each new font choice, as it is made.
    let onFontChange: (TerminalFontSettings) -> Void
    /// Called with each new appearance choice, as it is made.
    let onAppearanceChange: (TerminalAppearanceMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var settings: TerminalFontSettings
    @State private var appearanceMode: TerminalAppearanceMode
    @State private var families: [String] = []

    init(
        settings: TerminalFontSettings,
        appearanceMode: TerminalAppearanceMode,
        onFontChange: @escaping (TerminalFontSettings) -> Void,
        onAppearanceChange: @escaping (TerminalAppearanceMode) -> Void
    ) {
        _settings = State(initialValue: settings)
        _appearanceMode = State(initialValue: appearanceMode)
        self.onFontChange = onFontChange
        self.onAppearanceChange = onAppearanceChange
    }

    var body: some View {
        NavigationStack {
            Form {
                previewSection
                appearanceSection
                sizeSection
                familySection
                resetSection
            }
            .raemoteListStyle()
            .navigationTitle("Terminal Settings")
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
                    .foregroundStyle(previewPalette.green.color)
                previewLine("On branch main, up to date.")
                    .foregroundStyle(previewPalette.foreground.color)
                previewLine("0123456789 iIlL|1 ~ {}[]() <>=+-*/")
                    .foregroundStyle(previewPalette.foreground.color)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(previewPalette.background.color, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.separator)
            }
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

    private var appearanceSection: some View {
        Section {
            Picker("Appearance", selection: appearanceBinding) {
                ForEach(TerminalAppearanceMode.allCases) { mode in
                    Text(appearanceTitle(mode)).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        } header: {
            Text("Appearance")
        } footer: {
            Text("System follows the device. Light and Dark apply to the whole app and every terminal.")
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

    private var previewPalette: TerminalPalette {
        TerminalPalette.raemote(for: TerminalScheme(colorScheme))
    }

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

    private var appearanceBinding: Binding<TerminalAppearanceMode> {
        Binding(
            get: { appearanceMode },
            set: { newValue in
                guard newValue != appearanceMode else { return }
                appearanceMode = newValue
                onAppearanceChange(newValue)
            }
        )
    }

    private func appearanceTitle(_ mode: TerminalAppearanceMode) -> String {
        switch mode {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    private func update(_ newValue: TerminalFontSettings) {
        guard newValue != settings else { return }
        settings = newValue
        onFontChange(newValue)
    }
}
