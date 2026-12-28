import Foundation
import GhosttyTerminal
import SwiftUI
import Testing
import UIKit
@testable import Raemote_Connector

/// Collects terminal-to-remote bytes from libghostty's callback thread.
private final class TerminalByteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ data: Data) {
        lock.lock()
        bytes.append(data)
        lock.unlock()
    }

    func snapshot() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return bytes
    }
}

/// The terminal theme layer: palette values, what reaches Ghostty's config, and
/// how the appearance preference is stored. Serialized because the live-surface
/// test creates another libghostty app.
@Suite(.serialized)
struct TerminalThemeTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "TerminalThemeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func luminance(_ color: TerminalRGB) -> Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(color.red)
            + 0.7152 * linear(color.green)
            + 0.0722 * linear(color.blue)
    }

    private func contrast(_ a: TerminalRGB, _ b: TerminalRGB) -> Double {
        let la = luminance(a)
        let lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    @Test func configColorFormat() {
        let olive = TerminalRGB(0x1F2328)
        #expect(olive.configHex == "1f2328")
    }

    @Test func paletteWritesEveryColorIntoGhosttyConfiguration() {
        let dark = TerminalPalette.raemoteDark.configuration.rendered
        #expect(dark.contains("background = 282c34"))
        #expect(dark.contains("foreground = e6e9ef"))
        #expect(dark.contains("cursor-color = 61afef"))
        #expect(dark.contains("cursor-text = 282c34"))
        #expect(dark.contains("selection-background = 3e4451"))
        #expect(dark.contains("selection-foreground = ffffff"))
        #expect(dark.contains("palette = 0=21252b"))
        #expect(dark.contains("palette = 1=e06c75"))
        #expect(dark.contains("palette = 15=ffffff"))
        #expect(dark.split(separator: "\n").count == 6 + 16)

        let light = TerminalPalette.raemoteLight.configuration.rendered
        #expect(light.contains("background = fafafa"))
        #expect(light.contains("foreground = 1f2328"))
        #expect(light.contains("palette = 15=7d8792"))

        #expect(TerminalPalette.raemote(for: .light) == .raemoteLight)
        #expect(TerminalPalette.raemote(for: .dark) == .raemoteDark)
        #expect(TerminalPalette.raemoteLight.isDark == false)
        #expect(TerminalPalette.raemoteDark.isDark == true)
    }

    @Test func palettesKeepTextAndChromaticANSILegible() {
        for palette in [TerminalPalette.raemoteLight, .raemoteDark] {
            #expect(contrast(palette.foreground, palette.background) >= 7)
            #expect(contrast(palette.selectionForeground, palette.selectionBackground) >= 4.5)
            #expect(contrast(palette.cursorText, palette.cursor) >= 4.5)
            let chromatic = [
                palette.red, palette.green, palette.yellow,
                palette.blue, palette.magenta, palette.cyan, palette.white,
                palette.brightRed, palette.brightGreen, palette.brightYellow,
                palette.brightBlue, palette.brightMagenta, palette.brightCyan,
                palette.brightWhite,
            ]
            for color in chromatic {
                #expect(contrast(color, palette.background) >= 3)
            }
        }
    }

    @Test @MainActor func appearanceModeDefaultsToSystemAndPersistsChoices() {
        let defaults = freshDefaults()
        let store = TerminalAppearanceStore(defaults: defaults)
        #expect(store.mode == .system)
        #expect(store.resolve(system: .light) == .light)
        #expect(store.resolve(system: .dark) == .dark)

        store.mode = .light
        #expect(store.resolve(system: .dark) == .light)
        #expect(TerminalAppearanceStore.load(from: defaults) == .light)
        #expect(TerminalAppearanceStore(defaults: defaults).mode == .light)

        store.mode = .dark
        #expect(store.resolve(system: .light) == .dark)
        #expect(TerminalAppearanceStore.load(from: defaults) == .dark)

        defaults.set("sepia", forKey: TerminalAppearanceStore.defaultsKey)
        #expect(TerminalAppearanceStore.load(from: defaults) == .system)
        #expect(TerminalAppearanceMode.system.preferredColorScheme == nil)
        #expect(TerminalAppearanceMode.light.preferredColorScheme == .light)
        #expect(TerminalAppearanceMode.dark.preferredColorScheme == .dark)
    }

    @Test func terminalSchemeBridgesSwiftUIColorScheme() {
        #expect(TerminalScheme(.light) == .light)
        #expect(TerminalScheme(.dark) == .dark)
        #expect(TerminalScheme.light.colorScheme == .light)
        #expect(TerminalScheme.dark.colorScheme == .dark)
    }

    @Test @MainActor func terminalAnswersBackgroundQueryWithTheActivePalette() async throws {
        let box = TerminalByteBox()
        let terminal = InMemoryTerminalSession { data in
            box.append(data)
        } resize: { _ in }
        let state = TerminalViewState(theme: .raemote)
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(terminal))

        let controller = UIHostingController(rootView: TerminalSurfaceView(context: state))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 640))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        controller.view.frame = window.bounds
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(100))
        // The controller's initial scheme follows the host trait; pin dark first
        // so this test checks the palette switch, not the simulator's appearance.
        state.adopt(colorScheme: .dark)

        func queryBackground() async throws -> String {
            let before = box.snapshot().count
            terminal.receive(Data("\u{1B}]11;?\u{07}".utf8))
            for _ in 0 ..< 50 {
                let all = box.snapshot()
                if all.count > before {
                    return String(decoding: all.dropFirst(before), as: UTF8.self)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            return ""
        }

        let darkReply = try await queryBackground()
        #expect(darkReply.contains("rgb:2828/2c2c/3434"))

        state.adopt(colorScheme: .light)
        #expect(state.backgroundColor.red == 0xFA)
        #expect(state.renderedConfig.contains("background = fafafa"))
        let lightReply = try await queryBackground()
        #expect(lightReply.contains("rgb:fafa/fafa/fafa"))

        state.adopt(colorScheme: .dark)
        #expect(state.backgroundColor.red == 0x28)
        let darkAgain = try await queryBackground()
        #expect(darkAgain.contains("rgb:2828/2c2c/3434"))
    }
}
