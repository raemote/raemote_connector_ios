import Foundation
import Observation
import SwiftUI

/// Which half of a `TerminalTheme` a surface should currently render.
nonisolated enum TerminalScheme: String, CaseIterable, Identifiable, Sendable {
    case light
    case dark

    var id: String { rawValue }
}

/// The user's terminal appearance choice. `system` follows the device; the
/// two explicit choices also drive the app's color scheme so the terminal and
/// the navigation chrome around it never disagree.
nonisolated enum TerminalAppearanceMode: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }
}

/// Stores the appearance choice, shared by every terminal screen.
@MainActor
@Observable
final class TerminalAppearanceStore {
    static let shared = TerminalAppearanceStore()
    static let defaultsKey = "terminalAppearance"

    var mode: TerminalAppearanceMode {
        didSet {
            guard mode != oldValue else { return }
            defaults.set(mode.rawValue, forKey: Self.defaultsKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        mode = Self.load(from: defaults)
    }

    static func load(from defaults: UserDefaults) -> TerminalAppearanceMode {
        guard let raw = defaults.string(forKey: defaultsKey),
              let mode = TerminalAppearanceMode(rawValue: raw) else {
            return .system
        }
        return mode
    }

    /// The terminal scheme for the current device appearance. Called from the
    /// view layer whenever the environment's color scheme changes.
    func resolve(system: TerminalScheme) -> TerminalScheme {
        switch mode {
        case .system: system
        case .light: .light
        case .dark: .dark
        }
    }
}

extension TerminalAppearanceMode {
    nonisolated var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
