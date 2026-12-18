import Foundation
import Network
import Security

/// A tiny loopback HTTPS/1.1 proxy.
///
/// SFSafariViewController is pointed at
/// `https://<slug>-<node8>.r.pulsealkaid.com:<port>/` (see `OriginDomain`);
/// every connection it makes is handled by a `ProxyTunnel`, which rewrites the
/// path to `/app/<name><path>` and streams bytes both ways over iroh. The TLS
/// listener presents the publicly trusted loopback wildcard certificate
/// (`OriginIdentity`), so Safari sees a secure origin with no warning.
///
/// This is what makes web apps reachable on a physical device: the loopback
/// host inside Safari means this proxy, not the developer's machine.
///
/// Because iOS shares loopback across apps, the tunnel is gated: a request
/// must present this launch's secret (`ProxyAuth`) or it is refused with a
/// 403 before any iroh stream opens.
nonisolated final class LocalProxyServer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.raemote.LocalProxyServer")
    private let appName: String
    /// The server whose `/app/{name}` route this proxy relays to. Streams are
    /// opened on that server's connection; tunnels must never ride another
    /// server's connection.
    private let nodeId: String
    private let service: IrohService
    private let preferredPort: UInt16?
    /// TLS identity (with its intermediate chain) for the loopback listener;
    /// `nil` keeps a plain listener (tests only — the app always supplies the
    /// loopback certificate).
    private let tlsIdentity: TLSIdentity?
    private var listener: NWListener?
    /// Accepted connections still being relayed, tracked so `stop()` can end
    /// every tunnel deterministically (an abandoned pump would keep its NWConnection
    /// and its iroh stream alive with no owner after the session is closed).
    /// All access is on `queue`.
    private var tunnels: [ObjectIdentifier: NWConnection] = [:]

    init(
        nodeId: String,
        appName: String,
        service: IrohService,
        preferredPort: UInt16? = nil,
        tlsIdentity: TLSIdentity? = nil
    ) {
        self.nodeId = nodeId
        self.appName = appName
        self.service = service
        self.preferredPort = preferredPort
        self.tlsIdentity = tlsIdentity
    }

    /// Starts listening and resolves once the port is known.
    ///
    /// Tries `preferredPort` first so the page keeps a **stable origin** across
    /// launches — site data (cookies, localStorage, IndexedDB, service workers)
    /// is scoped to the origin (scheme, host and port). Falls back to an
    /// ephemeral port if the preferred one is unavailable.
    func start() async throws -> UInt16 {
        if let preferredPort {
            if let port = try? await listen(on: preferredPort) {
                return port
            }
        }
        return try await listen(on: nil)
    }

    private func listen(on port: UInt16?) async throws -> UInt16 {
        let params: NWParameters
        if let identity = tlsIdentity,
           let secIdentity = identity.makeSecIdentity() {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
            sec_protocol_options_add_tls_application_protocol(
                tls.securityProtocolOptions,
                "http/1.1"
            )
            params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            params = NWParameters.tcp
        }
        params.allowLocalEndpointReuse = true
        let endpointPort: NWEndpoint.Port = port.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: endpointPort)
        let listener = try NWListener(using: params)
        // Publish on `queue`, which owns `listener`: `stop()` can tear the
        // listener down there while this start is still in flight. Assigning
        // here (off-queue) was the same class of race as `tunnels`.
        queue.sync { self.listener = listener }

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UInt16, Error>) in
            // The state handler is a Sendable closure that Network.framework may
            // invoke off the main actor, so resume through a lock-protected gate
            // instead of a captured `var`.
            let gate = ContinuationGate<UInt16>()
            gate.store(continuation)

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.resume(.success(listener.port?.rawValue ?? 0))
                case .failed(let error):
                    gate.resume(.failure(error))
                case .cancelled:
                    gate.resume(.failure(IrohError.connectionFailed(String(localized: "proxy cancelled"))))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.handle(connection)
            }
            listener.start(queue: self.queue)
        }
    }

    func stop() {
        // Queue-serialized fence: end the listener AND every live tunnel, so
        // no pump outlives its owner. Pumps observe the cancellation as a
        // receive/send error and exit.
        queue.async(execute: teardownListenerAndTunnels)
    }

    /// Runs on `queue`.
    private func teardownListenerAndTunnels() {
        listener?.cancel()
        listener = nil
        for connection in tunnels.values {
            connection.cancel()
        }
        tunnels.removeAll()
    }

    // MARK: - Connection handling

    private func handle(_ connection: NWConnection) {
        // Track the tunnel so stop() can end it deterministically.
        track(connection)
        connection.start(queue: queue)
        let tunnel = ProxyTunnel(connection: connection, appName: appName, service: service, nodeId: nodeId)
        Task.detached { [weak self] in
            await tunnel.start()
            // The pump finished (stream end, error, or listener teardown):
            // drop the tracked entry.
            self?.untrack(connection)
        }
    }

    /// Adds to the tunnel registry. Callable from **any** thread — the hop to
    /// `queue` lives here, so no call site can mutate `tunnels` off-queue.
    private func track(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        queue.async { self.tunnels[key] = connection }
    }

    /// Drops a tunnel from the registry. Callable from **any** thread: a pump
    /// ends on a Swift cooperative thread, and mutating `tunnels` from there
    /// raced the listener/teardown path on `queue` — a real SIGSEGV inside
    /// `Dictionary.removeValue` (TestFlight build 8, iPad, 2026-10-11).
    private func untrack(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        queue.async { self.tunnels.removeValue(forKey: key) }
    }

    /// Live tunnels currently tracked. Test hook: also asserts the registry
    /// drains to zero once every pump has ended.
    var trackedTunnelCount: Int {
        queue.sync { tunnels.count }
    }
}

/// Resumes a continuation at most once from any thread.
nonisolated private final class ContinuationGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var finished = false

    func store(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let continuation else { return }
        finished = true
        self.continuation = nil
        continuation.resume(with: result)
    }
}
