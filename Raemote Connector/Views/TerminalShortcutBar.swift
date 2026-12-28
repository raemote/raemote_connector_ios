import GhosttyTerminal
import Observation
import SwiftUI
import UIKit

/// Drives the terminal shortcut bar through the public Ghostty input API.
/// Sticky modifiers stay in the terminal view, so hardware keys and the bar
/// agree; keys go through the key path and paste through the text path, the
/// same split the library's own accessory bar uses.
@MainActor
@Observable
final class TerminalShortcutModel {
    private(set) var ctrl: TerminalPublicStickyActivation = .inactive
    private(set) var alt: TerminalPublicStickyActivation = .inactive
    private(set) var command: TerminalPublicStickyActivation = .inactive

    @ObservationIgnored private weak var terminalView: UITerminalView?
    @ObservationIgnored private let surface: TerminalViewState

    init(surface: TerminalViewState) {
        self.surface = surface
    }

    func attachIfNeeded() {
        guard let view = surface.attachedPlatformView else { return }
        guard terminalView !== view else { return }
        terminalView = view
        view.setStickyModifierChangeHandler { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    func activation(for item: TerminalInputAccessoryItem) -> TerminalPublicStickyActivation {
        switch item {
        case .ctrl: ctrl
        case .alt: alt
        case .command: command
        default: .inactive
        }
    }

    func perform(_ item: TerminalInputAccessoryItem) {
        attachIfNeeded()
        guard let view = terminalView else { return }
        switch item {
        case .ctrl: view.toggleStickyModifier(.ctrl)
        case .alt: view.toggleStickyModifier(.alt)
        case .command: view.toggleStickyModifier(.command)
        case .esc: _ = view.sendKey(.escape)
        case .tab: _ = view.sendKey(.tab)
        case .arrowLeft: _ = view.sendKey(.arrowLeft)
        case .arrowUp: _ = view.sendKey(.arrowUp)
        case .arrowDown: _ = view.sendKey(.arrowDown)
        case .arrowRight: _ = view.sendKey(.arrowRight)
        case let .symbol(symbol):
            guard let character = symbol.first,
                  let press = TerminalKeyPress(typing: character)
            else { return }
            _ = view.sendKey(press)
        case .paste:
            if let text = UIPasteboard.general.string, !text.isEmpty {
                _ = view.paste(text: text)
            }
        case .divider: break
        }
        refresh()
    }

    /// Dismisses the software keyboard. The bar lives above the terminal, not
    /// in UIKit's keyboard accessory, so this must clear focus on the window
    /// as well as the terminal view — resigning the accessory's owner alone
    /// used to leave the keyboard on screen.
    func dismissKeyboard() {
        attachIfNeeded()
        guard let view = terminalView else { return }
        view.endEditing(true)
        if view.isFirstResponder {
            _ = view.resignFirstResponder()
        }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    private func refresh() {
        guard let view = terminalView else { return }
        ctrl = view.stickyActivation(for: .ctrl)
        alt = view.stickyActivation(for: .alt)
        command = view.stickyActivation(for: .command)
    }
}

/// The floating shortcut bar: the terminal's function keys, sticky modifiers,
/// common symbols, paste, and a keyboard-dismiss chevron. It overlays the
/// terminal rather than resizing or sliding it, and its visibility is owned by
/// the screen's top bar so it never collapses with the keyboard; dismissing
/// the keyboard from this bar hides the bar too.
struct TerminalShortcutBar: View {
    static let defaultItems: [TerminalInputAccessoryItem] = [
        .esc, .tab, .ctrl, .alt,
        .divider,
        .arrowLeft, .arrowUp, .arrowDown, .arrowRight,
        .divider,
        .symbol("|"), .symbol("/"), .symbol("~"),
        .paste,
    ]

    let items: [TerminalInputAccessoryItem]
    let onDismissKeyboard: (() -> Void)?
    @State private var model: TerminalShortcutModel

    init(
        surface: TerminalViewState,
        items: [TerminalInputAccessoryItem] = TerminalShortcutBar.defaultItems,
        onDismissKeyboard: (() -> Void)? = nil
    ) {
        self.items = items
        self.onDismissKeyboard = onDismissKeyboard
        _model = State(initialValue: TerminalShortcutModel(surface: surface))
    }

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items.indices, id: \.self) { index in
                        itemView(items[index])
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 52)
            }
            Divider()
                .frame(height: 24)
            chevronButton
                .padding(.trailing, 8)
        }
        .frame(height: 52)
        .frame(maxWidth: .infinity)
        // Mask the scrolling icons to the capsule before the glass/material
        // chrome is added: the scroll view's rectangular bounds otherwise let
        // icons spill past the rounded ends while the content is dragged.
        .clipShape(Capsule())
        .shortcutBarChrome()
        .onAppear { model.attachIfNeeded() }
    }

    @ViewBuilder
    private func itemView(_ item: TerminalInputAccessoryItem) -> some View {
        if item == .divider {
            Circle()
                .fill(.secondary.opacity(0.4))
                .frame(width: 6, height: 6)
        } else {
            let activation = model.activation(for: item)
            let isActive = activation != .inactive
            Button {
                model.perform(item)
            } label: {
                itemLabel(item)
                    .frame(width: 36, height: 36)
                    .foregroundStyle(isActive ? Color.white : Color.primary)
                    .background(
                        isActive
                            ? Color.accentColor
                            : Color(.systemGray5).opacity(0.92),
                        in: Circle()
                    )
                    .overlay(alignment: .bottom) {
                        if activation == .locked {
                            Capsule()
                                .fill(.white)
                                .frame(width: 14, height: 3)
                                .padding(.bottom, 3)
                        }
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title ?? "")
        }
    }

    @ViewBuilder
    private func itemLabel(_ item: TerminalInputAccessoryItem) -> some View {
        if let systemImage = item.systemImage {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .medium))
        } else if let title = item.title {
            Text(title)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
        }
    }

    private var chevronButton: some View {
        Button {
            model.dismissKeyboard()
            onDismissKeyboard?()
        } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 36, height: 36)
                .foregroundStyle(.primary)
                .background(Color(.systemGray5).opacity(0.92), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Hide keyboard"))
    }
}

private struct ShortcutBarChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.08)))
        }
    }
}

private extension View {
    func shortcutBarChrome() -> some View {
        modifier(ShortcutBarChrome())
    }
}
