import CoreText
import GhosttyTerminal
import SwiftUI
import Testing
import UIKit
@testable import Raemote_Connector

/// Proves the number in the picker is the size the terminal actually draws —
/// with no SSH session anywhere: an in-memory surface (its own terminal host,
/// fed by `receive`) is a complete ghostty surface, and its cell metrics are
/// what the glyph size resolves to.
///
/// The picker and the terminal must agree on what "16 pt" means, and they only
/// do by construction here: the preview is drawn by UIKit with
/// `TerminalFontCatalog.font(family:size:)`, so CoreText's advance of `M` (the
/// cell width of a monospaced face) and its line height (the cell height) are
/// exactly what the preview shows. If the emulator's cell box matches those
/// numbers, the preview is honest; if it is 4/3 of them, the emulator is
/// reading the number as a CSS point and every size in the sheet is a third
/// too big — which is the bug this suite exists for.
///
/// One surface, reconfigured in place (the way `SSHSession.applyFontSettings`
/// does it, and because two `ghostty_app_new` calls at once abort the process).
@Suite(.serialized)
@MainActor
struct TerminalFontRenderingTests {
    /// A cell may only miss CoreText by sub-point pixel rounding (cells are
    /// whole pixels, so at 3x the honest error is up to 1/3 pt).
    private static let cellTolerance: Double = 0.5

    @Test func theTerminalDrawsTheSizeThePreviewShows() async throws {
        let terminal = InMemoryTerminalSession { _ in } resize: { _ in }
        let state = TerminalViewState()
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
        let scale = Double(window.screen.scale)

        func measure(_ settings: TerminalFontSettings, label: String) async throws -> TerminalGridMetrics {
            state.setTerminalConfiguration(settings.configuration())
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()

            let previous = state.surfaceSize
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(3)
            while clock.now < deadline {
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
                if let size = state.surfaceSize, size.columns > 0, size != previous || previous == nil {
                    print(
                        "font[\(label)] cells=\(size.columns)x\(size.rows) "
                            + "cell=\(size.cellWidthPixels)x\(size.cellHeightPixels)px"
                    )
                    return size
                }
                try await Task.sleep(for: .milliseconds(30))
            }
            if let size = state.surfaceSize { return size }
            throw TestFailure.noMetrics(label)
        }

        enum TestFailure: Error { case noMetrics(String) }

        // MARK: - The size a chosen family is drawn at

        // Three families, two sizes, so a wrong constant cannot hide in one
        // measurement: a per-size fudge would pass one row and fail the other.
        let chosen: [(family: String, size: Float)] = [
            ("Menlo", 13),
            ("Menlo", 26),
            ("Courier New", 16),
        ]

        for (family, size) in chosen {
            let metrics = try await measure(
                TerminalFontSettings(family: family, size: size),
                label: "\(family), \(size)pt"
            )
            let preview = TerminalFontCatalog.font(family: family, size: CGFloat(size))
            let expectedWidth = advanceOfM(preview)
            let expectedHeight = lineHeight(preview)
            let actualWidth = Double(metrics.cellWidthPixels) / scale
            let actualHeight = Double(metrics.cellHeightPixels) / scale

            print(
                "size check[\(family) \(size)pt] cell=\(actualWidth)x\(actualHeight)pt "
                    + "preview=\(expectedWidth)x\(expectedHeight)pt"
            )
            #expect(
                abs(actualWidth - expectedWidth) <= Self.cellTolerance,
                """
                \(family) at \(size) pt draws \(actualWidth) pt wide cells, but the \
                preview font's own advance is \(expectedWidth) pt — the terminal and \
                the sheet disagree on what \(size) means (ratio \(actualWidth / expectedWidth)).
                """
            )
            #expect(
                abs(actualHeight - expectedHeight) <= Self.cellTolerance,
                """
                \(family) at \(size) pt draws \(actualHeight) pt tall cells, but the \
                preview font's own line height is \(expectedHeight) pt (ratio \(actualHeight / expectedHeight)).
                """
            )
        }

        // MARK: - A different family must move the cell box

        // A family the emulator cannot load is ignored with a warning, which
        // looks exactly like `font-family` being a no-op, so the choice is
        // measured rather than assumed. The baseline is at the *same* size as
        // the families below it — comparing against another size would confound
        // family with size.
        let anchor = TerminalFontSettings.fallbackSize
        let baseline = try await measure(
            TerminalFontSettings(family: nil, size: anchor),
            label: "default family, \(anchor)pt"
        )

        let offered = TerminalFontCatalog.families().prefix(4)
        var distinctFromDefault: [String] = []
        for family in offered {
            let metrics = try await measure(
                TerminalFontSettings(family: family, size: anchor),
                label: "\(family), \(anchor)pt"
            )
            if metrics.cellWidthPixels != baseline.cellWidthPixels
                || metrics.cellHeightPixels != baseline.cellHeightPixels
            {
                distinctFromDefault.append(family)
            }
        }
        print("fonts distinct from the emulator default: \(distinctFromDefault) of \(Array(offered))")
        #expect(
            !distinctFromDefault.isEmpty,
            """
            None of \(Array(offered)) changed the cell box, so the emulator drew \
            every one of them at its own default size — `font-size` may be \
            honoured while `font-family` is not.
            """
        )

        // `SSHSession.applyFontSettings` follows every config change with this
        // binding, because a pinch (or ⌘+/⌘−) pins the *surface's* font size,
        // which the emulator prefers over the config — without the reset the
        // sheet's number would be a silent no-op. A build that does not know
        // the action name answers `false` here instead of failing later.
        #expect(
            state.performBindingAction("reset_font_size"),
            "this build of the emulator does not know `reset_font_size`, so a pinched size would keep overriding the picker"
        )
    }

    // MARK: - CoreText truth

    /// The advance of a glyph in a monospaced face is the cell width ghostty
    /// has to lay out.
    private func advanceOfM(_ font: UIFont) -> Double {
        let ctFont = font as CTFont
        var glyph = CTFontGetGlyphWithName(ctFont, "M" as CFString)
        if glyph == 0 {
            var character: UniChar = 0x4D
            CTFontGetGlyphsForCharacters(ctFont, &character, &glyph, 1)
        }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, &glyph, &advance, 1)
        return Double(advance.width)
    }

    /// The vertical cell: ascent, descent and leading.
    private func lineHeight(_ font: UIFont) -> Double {
        Double(font.ascender - font.descender + font.leading)
    }
}
