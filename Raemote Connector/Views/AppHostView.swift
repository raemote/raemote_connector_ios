import SafariServices
import SwiftUI

/// One app, one screen, one Safari view.
///
/// The app on screen is the navigation route (`AppKey`) — there is no session
/// manager and no warm tab: leaving the screen tears everything down, and
/// opening the app again starts a fresh `SFSafariViewController` over a fresh
/// loopback proxy. That is the whole point of the simple version: nothing
/// outlives the screen, so nothing can go stale behind it.
///
/// What the screen still owns is everything Safari can't do:
/// * wait for a live iroh connection to this app's server,
/// * start the loopback proxy and hand Safari a URL that can actually load,
/// * treat Safari's **Done** as "leave the app".
///
/// Safari is only mounted once its page can load. Before that — and whenever
/// the connection drops under it — the connection gate owns the screen, so
/// there is never a blank browser parked on a dead tunnel. The gate narrates
/// the wait (see `ConnectionCopy`) and always offers a way out.
struct AppHostView: View {
    let key: AppKey
    let irohService: IrohService
    let monitor: IrohConnectionMonitor

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    /// The proxy serving this screen, alive exactly as long as it is.
    @State private var proxy: LocalProxyServer?
    /// The URL Safari shows. `nil` while the gate owns the screen.
    @State private var proxyURL: URL?
    /// Why the proxy could not start, when it could not.
    @State private var proxyError: String?

    /// Bumped to build a **new** Safari controller for the same origin — used
    /// when the connection was replaced under a live page, whose page is then
    /// stale (its tunnels rode the old connection, and Safari's own reload
    /// button cannot repair that).
    @State private var pageGeneration = 0

    var body: some View {
        ZStack {
            if let proxyURL, isConnected {
                SafariView(url: proxyURL, onFinish: { dismiss() })
                    .id(pageGeneration)
            } else {
                gate
            }
        }
        // Our navigation chrome would only compete with Safari's own bar.
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        // SwiftUI sizes content to stay inside the safe area by default, so
        // without this Safari only ever gets safe-area-reduced bounds and the
        // window's background shows through as white borders (home indicator in
        // portrait, notch insets in landscape). SFVC still respects safe areas
        // internally because UIKit propagates them down the containment chain.
        .ignoresSafeArea()
        .task {
            proxyError = nil
            await connectThenStart()
        }
        .onChange(of: scenePhase) { _, phase in
            // Returning to the foreground is when a suspended app's connection
            // turns out to be gone.
            guard phase == .active else { return }
            Task { await revalidate() }
        }
        .onChange(of: connectionState) { _, state in
            // A page that outlived a connection drop is dead weight: rebuild it
            // over the proxy (same origin, same cookies/site data) instead of
            // leaving a screen that can neither refresh nor navigate.
            guard case .connected = state else { return }
            if proxyURL != nil {
                pageGeneration += 1
            } else {
                Task { await startProxy() }
            }
        }
        .onDisappear {
            // Nothing survives the screen: end the listener and every live
            // tunnel with it.
            proxy?.stop()
            proxy = nil
            proxyURL = nil
        }
    }

    // MARK: - Gate

    /// The screen while Safari cannot be shown: either nothing is up yet, or
    /// the connection went away under the page.
    private var gate: some View {
        VStack(spacing: 12) {
            if let proxyError {
                VStack(spacing: 8) {
                    Text("This app couldn’t start")
                        .font(.headline)
                    Text(proxyError)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 40)
                }
            } else {
                waitingContent
            }
            // The gate is the screen's way out even if a gesture is ever
            // swallowed — waiting is the moment the user most wants to leave.
            HStack(spacing: RaemoteMetrics.spacing) {
                RaemoteSecondaryButton("Back") { dismiss() }
                if proxyError != nil {
                    RaemotePrimaryButton("Try Again") {
                        proxyError = nil
                        Task { await connectThenStart() }
                    }
                }
            }
            .frame(maxWidth: 320)
            .padding(.top, 4)
        }
    }

    /// A gate that only says "Connecting to server…" for half a minute is
    /// indistinguishable from a hang, and this screen exists precisely for
    /// seconds when nothing can be shown yet. So the wait narrates itself: the
    /// phrase keeps changing, the clock keeps counting, and after a while it
    /// says what is most likely taking so long. `TimelineView` drives it — the
    /// copy is a pure function of `(stage, elapsed)` (`ConnectionCopy`), so no
    /// timer has to be owned here.
    private var waitingContent: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let progress = monitor.progress(for: key.nodeId)
            let elapsed = progress?.elapsed(now: timeline.date) ?? 0
            let line = ConnectionCopy.line(for: progress?.stage ?? .knocking, elapsed: elapsed)
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.large)
                Text(line)
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    // Reserve the same two lines for every phrase and let the
                    // view own the full width, so switching from a long line to
                    // a short one crossfades in place instead of reflowing.
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.22), value: line)
                Text(ConnectionCopy.elapsedText(elapsed))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                if case .disconnected(let reason) = connectionState,
                   let reason, !reason.isEmpty {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 40)
                } else if let hint = ConnectionCopy.hint(elapsed: elapsed) {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .padding(.horizontal, 40)
                }
            }
        }
    }

    // MARK: - Connection

    /// This app's server connection state. Keyed by node id, so the screen never
    /// acts on (or shows) another server's connection state.
    private var connectionState: IrohConnectionState {
        monitor.state(for: key.nodeId)
    }

    private var isConnected: Bool {
        if case .connected = connectionState { return true }
        return false
    }

    /// Wait for a live connection, then bring up the loopback proxy. The first
    /// validation runs even when the monitor already says `connected`: that
    /// cached connection may have crossed the idle window while the user was
    /// reading the app list, and this is the last moment to check it before
    /// Safari is mounted on it. A healthy idle connection answers the probe and
    /// stays put; only a truly dead one reconnects. Retries until connected, so
    /// the screen keeps trying for as long as the user is willing to wait.
    private func connectThenStart() async {
        while !Task.isCancelled {
            await irohService.validateConnection(nodeId: key.nodeId)
            if isConnected { break }
            try? await Task.sleep(for: .seconds(2))
        }
        guard !Task.isCancelled else { return }
        await startProxy()
    }

    /// Reconnect on returning to the foreground. A reconnect flips the
    /// connection state, which the `onChange` above turns into a fresh page.
    private func revalidate() async {
        await irohService.validateConnection(nodeId: key.nodeId)
    }

    private func startProxy() async {
        guard proxyURL == nil, isConnected else { return }
        do {
            // Every app opens under a stable, publicly trusted HTTPS origin:
            // `https://<slug>-<node8>.r.pulsealkaid.com:<port>/`.
            let host = ProxySlugStore.host(nodeId: key.nodeId, app: key.app)
            let identity = try await OriginIdentity.shared.identity()
            let server = LocalProxyServer(
                nodeId: key.nodeId,
                appName: key.app,
                service: irohService,
                preferredPort: ProxyPortStore.preferredPort(nodeId: key.nodeId, app: key.app),
                tlsIdentity: identity
            )
            let port = try await server.start()
            // Remember the port so the origin (and Safari's site data for it)
            // survives relaunches.
            ProxyPortStore.remember(port, nodeId: key.nodeId, app: key.app)
            // A stored launch path (e.g. `/?token=…`) applies every time, since
            // there is no warm session to reuse.
            let path = AppLaunchStore.path(nodeId: key.nodeId, app: key.app) ?? "/"
            guard let base = URL(string: "https://\(host):\(port)\(path)") else {
                throw IrohError.connectionFailed(String(format: String(localized: "bad proxy URL for %@"), key.app))
            }
            proxy = server
            proxyError = nil
            proxyURL = ProxyAuth.authorizedURL(base)
        } catch {
            proxy?.stop()
            proxy = nil
            proxyError = error.localizedDescription
        }
    }
}
