import SwiftUI

/// Shared layout and components for every screen.
///
/// One grid: 16 pt horizontal padding, 12 pt between rows, 16 pt cards, and
/// 32 pt tinted circular icons as the leading anchor of list rows. Action
/// buttons are 44 pt tall with centered labels so they meet the minimum touch
/// target without looking oversized. Explanations stay to one or two lines at
/// footnote size (13 pt); the full version lives behind a 44 pt question-mark
/// button (`RaemoteHelpButton`).
enum RaemoteMetrics {
    static let spacing: CGFloat = 12
    static let sectionSpacing: CGFloat = 16
    static let cardPadding: CGFloat = 16
    static let iconSize: CGFloat = 32
    static let iconSizeLarge: CGFloat = 44
    static let cornerRadius: CGFloat = 16
    static let buttonHeight: CGFloat = 44
    static let touchTarget: CGFloat = 44
}

/// The one leading shape every list uses: a tinted circular icon.
struct RaemoteIcon: View {
    let systemName: String
    var color: Color = .blue
    var size: CGFloat = RaemoteMetrics.iconSize

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.14), in: .circle)
    }
}

/// A question mark that opens the detailed explanation behind an alert.
/// The glyph is compact but the hit target is the full 44 pt minimum.
struct RaemoteHelpButton: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .frame(width: RaemoteMetrics.touchTarget, height: RaemoteMetrics.touchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(title)")
        .alert(title, isPresented: $showing) {
            Button("Done") {}
        } message: {
            Text(message)
        }
    }
}

/// A one- or two-line caption; pass a help title/message to expose the full
/// explanation behind a "?" instead of writing a paragraph on the screen.
struct RaemoteNote: View {
    let text: LocalizedStringKey
    let helpTitle: LocalizedStringKey?
    let helpMessage: LocalizedStringKey?

    init(_ text: LocalizedStringKey, helpTitle: LocalizedStringKey? = nil, helpMessage: LocalizedStringKey? = nil) {
        self.text = text
        self.helpTitle = helpTitle
        self.helpMessage = helpMessage
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let helpTitle, let helpMessage {
                RaemoteHelpButton(title: helpTitle, message: helpMessage)
            }
        }
    }
}

/// One custom capsule button style for both primary and secondary actions, so
/// every action has the same 44 pt height and centered label. Disabled state
/// and the pressed highlight are handled here instead of by varying control
/// sizes per screen.
private struct RaemoteActionButtonStyle: ButtonStyle {
    enum Kind {
        case primary
        case secondary
    }

    let kind: Kind
    let role: ButtonRole?

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(foregroundColor)
            .background(backgroundColor, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }

    private var foregroundColor: Color {
        switch kind {
        case .primary:
            return .white
        case .secondary:
            return role == .destructive ? .red : .accentColor
        }
    }

    private var backgroundColor: Color {
        switch kind {
        case .primary:
            return role == .destructive ? .red : .accentColor
        case .secondary:
            return Color(uiColor: .tertiarySystemFill)
        }
    }
}

/// Full-width primary action with a centered label.
struct RaemotePrimaryButton: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let role: ButtonRole?
    let isLoading: Bool
    let minHeight: CGFloat
    let action: () -> Void

    init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        role: ButtonRole? = nil,
        isLoading: Bool = false,
        minHeight: CGFloat = RaemoteMetrics.buttonHeight,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.isLoading = isLoading
        self.minHeight = minHeight
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .font(.body.weight(.semibold))
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: minHeight)
            .multilineTextAlignment(.center)
            .contentShape(Rectangle())
        }
        .buttonStyle(RaemoteActionButtonStyle(kind: .primary, role: role))
    }
}

/// Full-width secondary action with a centered label.
struct RaemoteSecondaryButton: View {
    let title: LocalizedStringKey
    let systemImage: String?
    let role: ButtonRole?
    let isLoading: Bool
    let action: () -> Void

    init(
        _ title: LocalizedStringKey,
        systemImage: String? = nil,
        role: ButtonRole? = nil,
        isLoading: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.isLoading = isLoading
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 8) {
                if isLoading {
                    ProgressView()
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .font(.body.weight(.medium))
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, minHeight: RaemoteMetrics.buttonHeight)
            .multilineTextAlignment(.center)
            .contentShape(Rectangle())
        }
        .buttonStyle(RaemoteActionButtonStyle(kind: .secondary, role: role))
    }
}

/// A selectable plan tile: centered name, price, and one-line detail.
struct RaemotePlanButton: View {
    let title: String
    let price: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(price)
                    .font(.body.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 68)
            .multilineTextAlignment(.center)
            .contentShape(Rectangle())
        }
        .buttonStyle(RaemotePlanButtonStyle())
    }
}

private struct RaemotePlanButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.78 : 1) : 0.4)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Centered card for the few screens that aren't a plain grouped list.
struct RaemoteCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(RaemoteMetrics.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: RaemoteMetrics.cornerRadius, style: .continuous)
            )
    }
}

extension View {
    /// Grouped-list screens share one rhythm between sections.
    func raemoteListStyle() -> some View {
        listStyle(.insetGrouped)
            .listSectionSpacing(RaemoteMetrics.sectionSpacing)
    }
}
