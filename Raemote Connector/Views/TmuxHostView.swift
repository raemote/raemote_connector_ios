import GhosttyTerminal
import Observation
import SwiftUI
import UIKit

/// The tmux control-mode screen: native window tabs on top, native pane grid
/// below, and the same terminal font/shortcut controls as the SSH screen.
struct TmuxHostView: View {
    let key: SSHSessionKey
    let store: SSHSessionStore

    @Environment(\.dismiss) private var dismiss
    @State private var showingFontSheet = false
    @State private var showingShortcuts = true
    @State private var confirmingCloseWindow: String?

    private var session: TmuxSession? { store.tmuxSessions[key] }

    var body: some View {
        ZStack {
            if let session {
                switch session.state {
                case .connected:
                    TmuxConnectedView(session: session, showingShortcuts: showingShortcuts)
                case .connecting:
                    VStack(spacing: RaemoteMetrics.spacing) {
                        ProgressView()
                            .controlSize(.large)
                        Text("Starting tmux session…")
                            .font(.headline)
                        Text(session.tmuxSessionName)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                case .failed(let reason):
                    ScrollView {
                        VStack(spacing: RaemoteMetrics.spacing) {
                            RaemoteIcon(
                                systemName: "terminal",
                                color: .orange,
                                size: RaemoteMetrics.iconSizeLarge
                            )
                            Text(session.hasConnected ? "tmux session failed" : "tmux login failed")
                                .font(.headline)
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 24)
                            RaemotePrimaryButton("Close") { close() }
                                .frame(maxWidth: 200)
                        }
                        .frame(maxWidth: .infinity)
                        .padding()
                    }
                case .closed(let reason):
                    VStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteIcon(
                            systemName: "terminal",
                            color: .orange,
                            size: RaemoteMetrics.iconSizeLarge
                        )
                        Text("tmux session ended")
                            .font(.headline)
                        Text(reason.isEmpty ? String(localized: "The tmux session closed.") : reason)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 32)
                        Text("The tmux session keeps running on the server. Reconnect to return to it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        RaemotePrimaryButton("Close") { close() }
                            .frame(maxWidth: 200)
                    }
                    .padding()
                }
            } else {
                VStack(spacing: RaemoteMetrics.spacing) {
                    RaemoteIcon(
                        systemName: "terminal",
                        color: .orange,
                        size: RaemoteMetrics.iconSizeLarge
                    )
                    Text("tmux session closed")
                        .foregroundStyle(.secondary)
                    RaemoteSecondaryButton("Done") { dismiss() }
                        .frame(maxWidth: 200)
                }
            }
        }
        // Like the SSH screen, tmux shifts its canvas behind the keyboard
        // instead of resizing the grid: keep the whole destination at its
        // resting height so the navigation stack cannot shrink the tmux
        // viewport and rescale/resize every pane when the keyboard appears.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .navigationTitle(session?.displayName ?? "tmux")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let session, case .connected = session.state {
                    Menu {
                        Button("New Window", systemImage: "plus.square") {
                            session.newWindow()
                        }
                        Button("Split Right", systemImage: "rectangle.split.2x1") {
                            session.splitPane(horizontal: true)
                        }
                        Button("Split Down", systemImage: "rectangle.split.1x2") {
                            session.splitPane(horizontal: false)
                        }
                        Divider()
                        Button("Close Pane", systemImage: "xmark.square", role: .destructive) {
                            session.closePane()
                        }
                        Button(
                            session.isZoomed ? "Unzoom Pane" : "Zoom Pane",
                            systemImage: session.isZoomed
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right"
                        ) {
                            session.toggleZoom()
                        }
                        if let active = session.activeWindowId {
                            Button("Close Window", systemImage: "trash", role: .destructive) {
                                confirmingCloseWindow = active
                            }
                        }
                    } label: {
                        Image(systemName: "plus.rectangle.on.rectangle")
                    }
                    .accessibilityLabel("tmux Actions")
                }

                Button {
                    showingFontSheet = true
                } label: {
                    Image(systemName: "textformat.size")
                }
                .accessibilityLabel("Terminal Font")

                Button {
                    showingShortcuts.toggle()
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(showingShortcuts ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel(
                    showingShortcuts
                        ? String(localized: "Hide shortcut bar")
                        : String(localized: "Show shortcut bar")
                )
            }
        }
        .sheet(isPresented: $showingFontSheet) {
            TerminalFontSheet(settings: TerminalFontStore.settings) { settings in
                TerminalFontStore.settings = settings
                store.applyFontSettings(settings)
            }
        }
        .confirmationDialog(
            "Close this window?",
            isPresented: Binding(
                get: { confirmingCloseWindow != nil },
                set: { if !$0 { confirmingCloseWindow = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = confirmingCloseWindow {
                Button("Close Window", role: .destructive) {
                    session?.closeWindow(target)
                    confirmingCloseWindow = nil
                }
            }
            Button("Cancel", role: .cancel) { confirmingCloseWindow = nil }
        } message: {
            Text("Programs running in this tmux window will be terminated.")
        }
    }

    private func close() {
        store.close(key)
        dismiss()
    }
}

/// The connected tmux screen: window tab bar plus the active window's native
/// pane grid.
struct TmuxConnectedView: View {
    let session: TmuxSession
    let showingShortcuts: Bool

    @Environment(\.displayScale) private var displayScale
    @State private var keyboardTop: CGFloat = .infinity
    @State private var caretBottom: CGFloat?
    @State private var workspaceFrame: CGRect = .zero
    @State private var workspaceSize: CGSize = .zero
    /// Two-finger pan position override for the active window; nil follows
    /// the focused pane's caret.
    @State private var pan = TerminalPanController()

    private var displayedWindow: TmuxWindow? {
        if let id = session.displayedWindowId ?? session.activeWindowId,
           let window = session.windows.first(where: { $0.id == id }) {
            return window
        }
        // A stale id (a window that vanished before its event arrived) still
        // has to show something: an unmatched id used to hide every canvas
        // and leave the screen black.
        return session.windows.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // Keep the tab strip above the shifted terminal canvas in hit
            // testing: the canvas slides up behind the keyboard and its
            // offset can overlap the bar even though the workspace clips it.
            TmuxWindowBar(session: session)
                .zIndex(1)
            GeometryReader { proxy in
                let frame = proxy.frame(in: .global)
                let autoLift = TerminalLift.amount(
                    frame: frame,
                    keyboardTop: keyboardTop,
                    caretBottom: caretBottom,
                    unknownLift: false
                )
                let maxLift = TerminalLift.maximum(frame: frame, keyboardTop: keyboardTop)
                let lift = pan.state.lift(autoLift: autoLift)
                let metrics = TerminalPanMetrics(autoLift: autoLift, maxLift: maxLift)
                ZStack(alignment: .topLeading) {
                    TmuxCanvasBackground(session: session)
                    // Every window stays mounted, including the hidden ones:
                    // a surface owns the emulator's grid and scrollback, so
                    // removing a window's view and rebuilding it on return
                    // would leave the pane blank with its history gone.
                    ForEach(session.windows) { window in
                        let isActive = window.id == session.activeWindowId
                        let isDisplayed = window.id == displayedWindow?.id
                        if let layout = window.displayLayout {
                            TmuxCanvas(
                                session: session,
                                layout: layout,
                                storedLayout: window.layout ?? layout,
                                available: proxy.size,
                                scale: displayScale,
                                pan: pan,
                                keyboardIsUp: keyboardTop != .infinity
                            )
                            .offset(y: isDisplayed ? -lift : 0)
                            .opacity(isDisplayed ? 1 : 0)
                            .allowsHitTesting(isDisplayed)
                            .accessibilityHidden(!isDisplayed)
                        } else if isActive {
                            ProgressView()
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    if showingShortcuts,
                       let focused = session.focusedPaneId,
                       let pane = session.panes[focused] {
                        TerminalShortcutBar(surface: pane.state)
                            .id(focused)
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .transition(.opacity)
                    }
                }
                .clipped()
                .onAppear {
                    workspaceFrame = frame
                    workspaceSize = proxy.size
                    session.updateViewport(size: proxy.size, scale: displayScale)
                    session.refreshSurfaceVisibility()
                    updateCaretBinary()
                    pan.update(autoLift: metrics.autoLift, maxLift: metrics.maxLift)
                }
                .onChange(of: metrics) { _, new in
                    pan.update(autoLift: new.autoLift, maxLift: new.maxLift)
                }
                .onChange(of: proxy.size) { _, size in
                    workspaceFrame = frame
                    workspaceSize = size
                    session.updateViewport(size: size, scale: displayScale)
                    updateCaretBinary()
                }
                .onChange(of: displayScale) { _, scale in
                    session.updateViewport(size: workspaceSize, scale: scale)
                }
                .onChange(of: session.cellWidthPixels) { _, _ in updateCaretBinary() }
                .onChange(of: session.cellHeightPixels) { _, _ in updateCaretBinary() }
            }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .animation(.easeInOut(duration: 0.18), value: showingShortcuts)
        .onChange(of: keyboardTop) { _, new in
            if new == .infinity {
                caretBottom = nil
                // A manual pan lasts only for this keyboard presentation.
                pan.reset()
            }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
        ) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            else { return }
            guard Self.isSoftwareKeyboard(frame) else {
                withAnimation(Self.animation(from: note.userInfo)) {
                    keyboardTop = .infinity
                    caretBottom = nil
                }
                return
            }
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = frame.minY
            }
            updateCaretBinary()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)
        ) { note in
            withAnimation(Self.animation(from: note.userInfo)) {
                keyboardTop = .infinity
                caretBottom = nil
            }
        }
        .task(id: keyboardTop != .infinity) {
            guard keyboardTop != .infinity else { return }
            while !Task.isCancelled {
                updateCaretBinary()
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        .onChange(of: session.focusedPaneId) { _, _ in
            updateCaretBinary()
        }
        .onChange(of: session.activeWindowId) { _, _ in
            updateCaretBinary()
        }
        .onChange(of: session.displayedWindowId) { _, _ in
            updateCaretBinary()
        }
    }

    private func updateCaretBinary() {
        caretBottom = focusedCaretBottom()
    }

    /// Where the focused pane's cursor cell sits, relative to the workspace
    /// frame's top edge — the same coordinate `TerminalLift` expects.
    private func focusedCaretBottom() -> CGFloat? {
        guard let focused = session.focusedPaneId,
              let pane = session.panes[focused],
              let window = displayedWindow,
              let layout = window.displayLayout,
              let rect = layout.panes.first(where: { $0.paneId == focused }),
              let view = pane.state.attachedPlatformView,
              let cellWidth = session.cellWidthPixels,
              let cellHeight = session.cellHeightPixels,
              cellWidth > 0, cellHeight > 0, displayScale > 0,
              workspaceSize.width > 0, workspaceSize.height > 0
        else { return nil }
        let caret = view.caretRect(for: view.endOfDocument)
        guard caret.height > 0 else { return nil }
        let contentWidth = (CGFloat(layout.width * cellWidth) + 0.5) / displayScale
        let contentHeight = (CGFloat(layout.height * cellHeight) + 0.5) / displayScale
        guard contentWidth > 0, contentHeight > 0 else { return nil }
        let fit = min(
            1,
            workspaceSize.width / contentWidth,
            workspaceSize.height / contentHeight
        )
        let caretPixels = CGFloat(rect.y * cellHeight) + caret.maxY * displayScale
        return caretPixels / displayScale * fit
    }

    private static func isSoftwareKeyboard(_ frame: CGRect) -> Bool {
        let screenBounds = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds
        if let screenBounds {
            return TerminalKeyboard.isVisible(frame: frame, screenBounds: screenBounds)
        }
        return TerminalKeyboard.isVisible(height: frame.height)
    }

    private static func animation(from info: [AnyHashable: Any]?) -> Animation? {
        guard let info,
              let duration = info[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
              duration > 0
        else { return nil }
        let rawCurve = (info[UIResponder.keyboardAnimationCurveUserInfoKey] as? Int) ?? 7
        switch UIView.AnimationCurve(rawValue: rawCurve) {
        case .easeIn: return .easeIn(duration: duration)
        case .easeOut: return .easeOut(duration: duration)
        case .linear: return .linear(duration: duration)
        case .easeInOut, .none: return .easeInOut(duration: duration)
        @unknown default: return .easeInOut(duration: duration)
        }
    }
}

/// Native tab strip for tmux windows.
struct TmuxWindowBar: View {
    let session: TmuxSession

    var body: some View {
        let activeId = session.windows.contains { $0.id == session.activeWindowId }
            ? session.activeWindowId
            : session.windows.first?.id
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(session.windows) { window in
                    let active = activeId == window.id
                    Button {
                        session.selectWindow(window.id)
                    } label: {
                        HStack(spacing: 4) {
                            Text("\(window.index)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(active ? Color.white.opacity(0.8) : Color.secondary)
                            Text(window.name.isEmpty ? String(localized: "Window") : window.name)
                                .font(.footnote)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            active ? Color.accentColor : Color.secondary.opacity(0.15),
                            in: Capsule()
                        )
                        .foregroundStyle(active ? Color.white : Color.primary)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Close Window", role: .destructive) {
                            session.closeWindow(window.id)
                        }
                    }
                }
                Button {
                    session.newWindow()
                } label: {
                    Image(systemName: "plus")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.15), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New Window")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }
}

/// Paints the workspace behind the pane grid with the focused terminal's
/// background colour so the unused strip matches the terminal.
struct TmuxCanvasBackground: View {
    let session: TmuxSession

    var body: some View {
        let color = session.panes[session.focusedPaneId ?? ""]?.state.backgroundColor
            ?? session.panes.values.first?.state.backgroundColor
        Color(
            red: Double(color?.red ?? 0) / 255,
            green: Double(color?.green ?? 0) / 255,
            blue: Double(color?.blue ?? 0) / 255
        )
        .ignoresSafeArea()
    }
}

/// Lays the active window's panes out at their exact tmux cell geometry. The
/// tmux window has been sized (via `refresh-client -C`) to the screen's grid,
/// so this fills the screen; when another client forces a larger layout, the
/// canvas scales down uniformly instead of clipping panes.
///
/// The fallback before the first cell metrics arrive and the real layout use
/// the same `ForEach` keyed by pane id. Switching from the fallback to the
/// layout must keep the already-mounted pane view alive: it owns the only
/// surface that has parsed the pane's buffered bytes, and replacing it would
/// leave the pane blank until tmux sends fresh output.
struct TmuxCanvas: View {
    let session: TmuxSession
    /// What to display: while a window is zoomed this is the visible layout.
    let layout: TmuxLayout
    /// The window's stored layout, including panes hidden by zoom. Their
    /// surfaces stay mounted (invisible) so unzooming never rebuilds them.
    let storedLayout: TmuxLayout
    let available: CGSize
    let scale: CGFloat
    let pan: TerminalPanController
    let keyboardIsUp: Bool

    private struct Placement: Identifiable {
        let id: String
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat
        let hidden: Bool
    }

    private struct Spec {
        let placements: [Placement]
        let contentSize: CGSize
        let fit: CGFloat
        let cellWidthPoints: CGFloat
        let cellHeightPoints: CGFloat
        let dividers: [TmuxDivider]
    }

    private var spec: Spec {
        if let cellWidth = session.cellWidthPixels,
           let cellHeight = session.cellHeightPixels,
           cellWidth > 0, cellHeight > 0, scale > 0,
           layout.width > 0, layout.height > 0 {
            let cellPointsW = CGFloat(cellWidth) / scale
            let cellPointsH = CGFloat(cellHeight) / scale
            // The half-pixel slack keeps Ghostty's floor(points × scale) on
            // the exact pane columns/rows instead of one short from rounding.
            let contentSize = CGSize(
                width: (CGFloat(layout.width * cellWidth) + 0.5) / scale,
                height: (CGFloat(layout.height * cellHeight) + 0.5) / scale
            )
            let fit = min(
                1,
                available.width / max(contentSize.width, 1),
                available.height / max(contentSize.height, 1)
            )
            let visible = layout.panes.map { rect in
                Placement(
                    id: rect.paneId,
                    x: CGFloat(rect.x) * cellPointsW,
                    y: CGFloat(rect.y) * cellPointsH,
                    width: (CGFloat(rect.width * cellWidth) + 0.5) / scale,
                    height: (CGFloat(rect.height * cellHeight) + 0.5) / scale,
                    hidden: false
                )
            }
            let hidden = layout.hiddenPaneRects(comparedTo: storedLayout).map { rect in
                Placement(
                    id: rect.paneId,
                    x: CGFloat(rect.x) * cellPointsW,
                    y: CGFloat(rect.y) * cellPointsH,
                    width: (CGFloat(rect.width * cellWidth) + 0.5) / scale,
                    height: (CGFloat(rect.height * cellHeight) + 0.5) / scale,
                    hidden: true
                )
            }
            let placements = (visible + hidden).filter { session.panes[$0.id] != nil }
            return Spec(
                placements: placements,
                contentSize: contentSize,
                fit: fit,
                cellWidthPoints: cellPointsW,
                cellHeightPoints: cellPointsH,
                dividers: layout.dividers
            )
        }
        // Before the first surface reports cell metrics, show one pane from
        // this window's own layout at the available size so it can measure
        // the font for us.
        if let first = layout.panes.first, session.panes[first.paneId] != nil {
            return Spec(
                placements: [Placement(
                    id: first.paneId,
                    x: 0,
                    y: 0,
                    width: available.width,
                    height: available.height,
                    hidden: false
                )],
                contentSize: available,
                fit: 1,
                cellWidthPoints: 0,
                cellHeightPoints: 0,
                dividers: []
            )
        }
        return Spec(
            placements: [],
            contentSize: .zero,
            fit: 1,
            cellWidthPoints: 0,
            cellHeightPoints: 0,
            dividers: []
        )
    }

    var body: some View {
        let spec = spec
        if spec.placements.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack(alignment: .topLeading) {
                ForEach(spec.placements) { placement in
                    if let pane = session.panes[placement.id] {
                        TmuxPaneView(
                            session: session,
                            pane: pane,
                            focused: session.focusedPaneId == placement.id,
                            pan: pan,
                            keyboardIsUp: keyboardIsUp
                        )
                        .frame(width: placement.width, height: placement.height)
                        .offset(x: placement.x, y: placement.y)
                        .opacity(placement.hidden ? 0 : 1)
                        .allowsHitTesting(!placement.hidden)
                        .accessibilityHidden(placement.hidden)
                    }
                }
            }
            .frame(
                width: spec.contentSize.width,
                height: spec.contentSize.height,
                alignment: .topLeading
            )
            .scaleEffect(spec.fit, anchor: .topLeading)
            .frame(
                width: spec.contentSize.width * spec.fit,
                height: spec.contentSize.height * spec.fit,
                alignment: .topLeading
            )
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(spec.dividers) { divider in
                        TmuxDividerHandle(
                            session: session,
                            divider: divider,
                            cellWidthPoints: spec.cellWidthPoints,
                            cellHeightPoints: spec.cellHeightPoints,
                            fit: spec.fit
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .onAppear {
                session.noteCanvasFit(
                    windowId: session.activeWindowId,
                    fit: spec.fit,
                    content: spec.contentSize,
                    available: available
                )
            }
            .onChange(of: spec.fit) { _, fit in
                session.noteCanvasFit(
                    windowId: session.activeWindowId,
                    fit: fit,
                    content: spec.contentSize,
                    available: available
                )
            }
            .onChange(of: spec.contentSize) { _, size in
                session.noteCanvasFit(
                    windowId: session.activeWindowId,
                    fit: spec.fit,
                    content: size,
                    available: available
                )
            }
        }
    }
}

/// A draggable border between two adjacent panes. tmux owns the layout, so
/// dragging only sends `resize-pane` steps and waits for `%layout-change` to
/// move the panes and this handle.
private struct TmuxDividerHandle: View {
    let session: TmuxSession
    let divider: TmuxDivider
    let cellWidthPoints: CGFloat
    let cellHeightPoints: CGFloat
    let fit: CGFloat

    @State private var drag: TmuxDividerDrag?

    private var isVertical: Bool { divider.orientation == .vertical }

    private var cellPoints: CGFloat {
        max((isVertical ? cellWidthPoints : cellHeightPoints) * fit, 1)
    }

    private var length: CGFloat {
        max(CGFloat(divider.length) * (isVertical ? cellHeightPoints : cellWidthPoints) * fit, 1)
    }

    private var centerX: CGFloat {
        if isVertical {
            return CGFloat(divider.position) * cellWidthPoints * fit
        }
        return CGFloat(divider.start + divider.length / 2) * cellWidthPoints * fit
    }

    private var centerY: CGFloat {
        if isVertical {
            return CGFloat(divider.start + divider.length / 2) * cellHeightPoints * fit
        }
        return CGFloat(divider.position) * cellHeightPoints * fit
    }

    var body: some View {
        let active = drag != nil
        let hitThickness: CGFloat = 22
        let lineThickness: CGFloat = 3
        let lineLength = max(length - 2, 8)
        ZStack {
            Color.clear
            Capsule()
                .fill(Color.accentColor.opacity(active ? 0.9 : 0.35))
                .frame(
                    width: isVertical ? lineThickness : lineLength,
                    height: isVertical ? lineLength : lineThickness
                )
        }
        .frame(
            width: isVertical ? hitThickness : max(length, hitThickness),
            height: isVertical ? max(length, hitThickness) : hitThickness
        )
        .contentShape(Rectangle())
        .gesture(dragGesture)
        .position(x: centerX, y: centerY)
        .accessibilityLabel(String(localized: "Resize panes"))
        .accessibilityHint(String(localized: "Drag to resize adjacent panes"))
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                var tracker = drag ?? TmuxDividerDrag(cellPoints: cellPoints)
                let translation = isVertical
                    ? value.translation.width
                    : value.translation.height
                let cells = tracker.update(translation: translation)
                drag = tracker
                if cells != 0 {
                    session.resizePane(divider, by: cells)
                }
            }
            .onEnded { _ in
                drag?.finish()
                drag = nil
            }
    }
}

/// One pane's terminal surface, wired to report cell metrics, route focus
/// taps, and outline the focused pane.
struct TmuxPaneView: View {
    let session: TmuxSession
    let pane: TmuxPane
    let focused: Bool
    let pan: TerminalPanController
    let keyboardIsUp: Bool

    /// Observed here, not only inside `TerminalSurfaceView`: the parent uses
    /// `surfaceSize` to learn the font's cell metrics, and a child's
    /// `@ObservedObject` update does not re-evaluate this view or its
    /// `onChange` while the initial size is still nil.
    @ObservedObject private var state: TerminalViewState

    init(
        session: TmuxSession,
        pane: TmuxPane,
        focused: Bool,
        pan: TerminalPanController,
        keyboardIsUp: Bool
    ) {
        self.session = session
        self.pane = pane
        self.focused = focused
        self.pan = pan
        self.keyboardIsUp = keyboardIsUp
        _state = ObservedObject(wrappedValue: pane.state)
    }

    var body: some View {
        TerminalSurfaceView(context: state)
            .overlay {
                if focused {
                    Rectangle()
                        .strokeBorder(Color.accentColor.opacity(0.75), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(
                TapGesture().onEnded {
                    session.focusPane(pane.id)
                }
            )
            .onAppear {
                report(state.surfaceSize)
                attachTwoFingerPan()
                session.paneSurfaceDidMount(pane.id)
            }
            .onChange(of: state.surfaceSize) { _, size in
                report(size)
                attachTwoFingerPan()
                session.paneSurfaceDidMount(pane.id)
            }
            .onChange(of: keyboardIsUp) { _, up in
                if up { attachTwoFingerPan() }
            }
    }

    private func attachTwoFingerPan() {
        guard let terminal = state.attachedPlatformView else { return }
        pan.attach(to: terminal)
    }

    private func report(_ metrics: TerminalGridMetrics?) {
        guard let metrics, metrics.cellWidthPixels > 0, metrics.cellHeightPixels > 0 else {
            return
        }
        session.reportCellMetrics(
            paneId: pane.id,
            widthPixels: Int(metrics.cellWidthPixels),
            heightPixels: Int(metrics.cellHeightPixels)
        )
    }
}
