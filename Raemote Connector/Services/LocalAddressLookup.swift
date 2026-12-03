import Foundation

/// Discovers paired servers' direct addresses with the system Bonjour stack.
///
/// `raemoted` enables iroh's `iroh-mdns-address-lookup`, which advertises the
/// endpoint under `_irohv1._udp` (the iroh local-discovery service). The iOS
/// binding does not expose iroh's address-lookup builder yet, so this class
/// consumes the same DNS-SD records through `NetServiceBrowser` and feeds the
/// resulting `ip:port` strings into `EndpointAddr`. A dial then has a LAN path
/// from the start instead of waiting for relay/DNS discovery — and keeps
/// working when the public discovery service is unreachable.
///
/// The instance name is the iroh endpoint id in base32, so discovered entries
/// are keyed by the hex node id callers already store; they only use the
/// address for the server they are dialing.
nonisolated final class LocalAddressLookup: NSObject, NetServiceBrowserDelegate,
    NetServiceDelegate, @unchecked Sendable
{
    /// The mDNS service iroh's default local address lookup advertises.
    private static let serviceType = "_irohv1._udp."
    private static let serviceDomain = "local."

    /// The Bonjour browser and resolved services are only touched on the main
    /// thread. `addressesByNode` is read from `IrohService`'s executor, so it
    /// is guarded by `lock`.
    private let lock = NSLock()
    private var addressesByNode: [String: [String]] = [:]
    private var servicesByNode: [String: NetService] = [:]
    private var browser: NetServiceBrowser?
    private var refreshTimer: Timer?

    /// Direct addresses (`ip:port`, IPv6 bracketed) for `nodeId`, newest first
    /// discovery wins. Empty means nothing was found — the caller should keep
    /// the normal relay/DNS path.
    func directAddresses(for nodeId: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return addressesByNode[nodeId.lowercased()] ?? []
    }

    /// Start browsing. Safe to call repeatedly; the browser is created once.
    func start() {
        DispatchQueue.main.async { [weak self] in
            self?.startOnMain()
        }
    }

    /// Stop browsing and drop cached addresses (endpoint teardown).
    func stop() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshTimer?.invalidate()
            self.refreshTimer = nil
            self.browser?.stop()
            self.browser = nil
            self.servicesByNode.removeAll()
            self.lock.lock()
            self.addressesByNode.removeAll()
            self.lock.unlock()
        }
    }

    private func startOnMain() {
        guard browser == nil else { return }

        let browser = NetServiceBrowser()
        browser.delegate = self
        browser.searchForServices(ofType: Self.serviceType, inDomain: Self.serviceDomain)
        self.browser = browser

        // A server's endpoint can be rebuilt by its watchdog (new UDP port).
        // Re-resolving existing services picks up a changed SRV record without
        // requiring users to re-pair or restart the app.
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshServices()
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func refreshServices() {
        for service in servicesByNode.values {
            service.resolve(withTimeout: 5)
        }
    }

    // MARK: - NetServiceBrowserDelegate

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didFind service: NetService,
        moreComing: Bool
    ) {
        guard browser === self.browser else { return }
        guard let nodeId = Self.nodeId(fromServiceName: service.name) else { return }

        servicesByNode[nodeId] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(
        _ browser: NetServiceBrowser,
        didRemove service: NetService,
        moreComing: Bool
    ) {
        guard browser === self.browser else { return }
        guard let nodeId = Self.nodeId(fromServiceName: service.name) else { return }
        guard servicesByNode[nodeId] === service else { return }
        servicesByNode.removeValue(forKey: nodeId)
        lock.lock()
        addressesByNode.removeValue(forKey: nodeId)
        lock.unlock()
    }

    // MARK: - NetServiceDelegate

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let nodeId = Self.nodeId(fromServiceName: sender.name) else { return }
        guard servicesByNode[nodeId] === sender, sender.port > 0 else { return }

        var addresses: [String] = []
        for data in sender.addresses ?? [] {
            if let address = Self.format(data: data, port: sender.port) {
                addresses.append(address)
            }
        }
        guard !addresses.isEmpty else { return }

        let unique = Array(Set(addresses)).sorted()
        lock.lock()
        addressesByNode[nodeId] = unique
        lock.unlock()
    }

    /// iroh advertises its endpoint id as lowercase base32 without padding
    /// (52 characters for 32 bytes). The app stores node ids as hex, so map
    /// the DNS-SD instance name back to that form.
    private static func nodeId(fromServiceName name: String) -> String? {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        let name = name.lowercased()
        guard name.count == 52 else { return nil }

        var buffer: UInt32 = 0
        var bits = 0
        var bytes: [UInt8] = []
        for character in name {
            guard let value = alphabet.firstIndex(of: character) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        guard bytes.count == 32 else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Parse one `NetService.addresses` sockaddr into the `ip:port` form
    /// iroh's `EndpointAddr` accepts. Loopback, wildcard, link-local and
    /// APIPA addresses are not useful over a tunnel and are dropped.
    private static func format(data: Data, port: Int) -> String? {
        guard port > 0, port <= Int(UInt16.max) else { return nil }
        return data.withUnsafeBytes { raw -> String? in
            guard let base = raw.baseAddress else { return nil }
            let sa = base.assumingMemoryBound(to: sockaddr.self)
            guard data.count >= MemoryLayout<sockaddr>.size else { return nil }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let result = getnameinfo(
                sa,
                socklen_t(data.count),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard result == 0 else { return nil }

            let ip = String(cString: host)
            guard !ip.isEmpty,
                  ip != "0.0.0.0",
                  ip != "::",
                  ip != "::1",
                  !ip.hasPrefix("127."),
                  !ip.hasPrefix("169.254."),
                  !ip.lowercased().hasPrefix("fe80:")
            else { return nil }

            return sa.pointee.sa_family == sa_family_t(AF_INET6)
                ? "[\(ip)]:\(port)"
                : "\(ip):\(port)"
        }
    }
}
