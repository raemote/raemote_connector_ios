import Darwin
import Foundation
import IrohLib
import NIOCore
import NIOPosix
import NIOSSH

/// Close a descriptor we own but haven't wrapped in an `OwnedFileDescriptor`.
/// Only `init`'s failure path needs this, for the two ends NIO was about to
/// take over; everything else must go through its owner, because releasing a
/// number twice is not harmless (see `OwnedFileDescriptor`).
private func closeFd(_ fd: Int32) {
    _ = Darwin.close(fd)
}

/// A POSIX file descriptor this app owns, releasable exactly once.
///
/// A double `close` is not a harmless EBADF: the kernel hands a released number
/// straight back out, so the second close lands on whatever holds it by then.
/// Build 15 crashed exactly that way — `SSHTransport.close()` released both pipe
/// ends, `deinit` released the same two numbers again, and by then they belonged
/// to the *next* session's SwiftNIO pipe. NIO treats a failed `close()` as a
/// programmer error and traps
/// (`preconditionIsNotUnacceptableErrnoOnClose`, `System.swift:278` inside
/// `Posix.close`), which kills the whole app on the event-loop thread while
/// `BaseSocketChannel.readable0()` is servicing that descriptor.
///
/// Internal, not private, so `RaemoteConnectorTests` can prove the rule.
final class OwnedFileDescriptor: @unchecked Sendable {
    private let lock = NSLock()
    private var descriptor: Int32
    private let closeDescriptor: (Int32) -> Void

    /// - Parameter closeDescriptor: injectable so a test can count releases
    ///   instead of depending on real descriptors.
    init(
        _ descriptor: Int32,
        closeDescriptor: @escaping (Int32) -> Void = { _ = Darwin.close($0) }
    ) {
        self.descriptor = descriptor
        self.closeDescriptor = closeDescriptor
    }

    deinit {
        close()
    }

    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return descriptor >= 0
    }

    /// Release the descriptor at most once; every later call does nothing at all.
    func close() {
        lock.lock()
        let descriptor = self.descriptor
        self.descriptor = -1
        lock.unlock()
        guard descriptor >= 0 else { return }
        closeDescriptor(descriptor)
    }

    /// Duplicate the descriptor for one read/write, under the same lock `close()`
    /// takes, so the number cannot be released and recycled while it is in use.
    /// The caller closes the duplicate. `nil` once this descriptor is released.
    func duplicate() -> Int32? {
        lock.lock(); defer { lock.unlock() }
        guard descriptor >= 0 else { return nil }
        let copy = Darwin.dup(descriptor)
        return copy >= 0 ? copy : nil
    }
}

/// Errors the SSH client can report in the terminal's connection gate.
enum SSHClientError: LocalizedError {
    case authenticationFailed
    case pipe(String)
    case closed(String)

    var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            return String(localized: "sshd rejected the login. Check the username and credentials.")
        case .pipe(let reason):
            return String(format: String(localized: "Couldn't set up the SSH transport: %@"), reason)
        case .closed(let reason):
            return reason.isEmpty ? String(localized: "The SSH session ended.") : reason
        }
    }
}

/// Serialises the transport's terminal status changes so one specific failure
/// cannot be overwritten by the generic errors that trail it.
///
/// A rejected login produces a cascade: the authenticator knows exactly what
/// sshd refused, then NIOSSH completes its pending channel promise with
/// `ChannelError.eof` while the connection closes, and the pumps report a clean
/// close. Reporting all of those in order left the user staring at "End of
/// file" — the last, least useful message. The first failure is the specific
/// one, so it wins; everything after it is teardown noise.
final class SSHStatusReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let onStatus: (SSHTransport.Status) -> Void
    private var failureReported = false
    private var closed = false
    private var connected = false

    init(onStatus: @escaping (SSHTransport.Status) -> Void) {
        self.onStatus = onStatus
    }

    func markConnected() {
        lock.lock()
        guard !failureReported, !closed, !connected else {
            lock.unlock()
            return
        }
        connected = true
        lock.unlock()
        onStatus(.connected)
    }

    /// Report a terminal failure. Only the first one is forwarded, so a
    /// specific authentication rejection survives the EOF/channel-close errors
    /// that follow it.
    func failed(_ reason: String) {
        let text = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lock.lock()
        guard !failureReported, !closed else {
            lock.unlock()
            return
        }
        failureReported = true
        lock.unlock()
        onStatus(.failed(text))
    }

    /// The transport tore down. A user-requested close, or a shell that had
    /// already connected, is a clean end; a connection that ends before login
    /// without any reported failure still deserves an explanation.
    func ended(userInitiated: Bool) {
        lock.lock()
        guard !failureReported, !closed else {
            lock.unlock()
            return
        }
        if !userInitiated && !connected {
            failureReported = true
            lock.unlock()
            onStatus(.failed(
                String(localized: "The SSH connection closed before login completed. sshd sent no error detail; check the server's SSH log (for example `log show --last 2m --predicate 'process == \"sshd\"' on macOS).")
            ))
            return
        }
        closed = true
        lock.unlock()
        onStatus(.closed(""))
    }

    func recordBanner(_ message: String) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        lock.lock()
        if banner == nil {
            banner = String(text.prefix(300))
        }
        lock.unlock()
    }

    func currentBanner() -> String? {
        lock.lock(); defer { lock.unlock() }
        return banner
    }

    private var banner: String?
}

/// A shell session carried over an iroh bidirectional stream.
///
/// NIOSSH speaks SSH; the iroh stream is just a byte pipe. Two POSIX pipes
/// bridge them: NIO owns one end of each, we pump the other ends with raw
/// `read`/`write`. This keeps the SSH implementation entirely inside NIOSSH
/// (no hand-written terminal or SSH protocol code) while the transport stays
/// inside the already-authenticated iroh tunnel.
final class SSHTransport: @unchecked Sendable {
    /// SSH sessions are short-lived and low-count; one shared loop thread is
    /// plenty and avoids a thread per session.
    private static let eventLoopGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private static let chunkSize = 64 * 1024

    enum Status {
        case connected
        case failed(String)
        case closed(String)
    }

    private let stream: IrohService.SSHStream
    private let parentChannel: Channel
    /// The ends of the two bridges NIO does *not* own (it holds the other end of
    /// each). Wrapped so they are released exactly once — see
    /// `OwnedFileDescriptor` for what a second release cost.
    private let incomingWrite: OwnedFileDescriptor
    private let outgoingRead: OwnedFileDescriptor
    private let writeQueue = DispatchQueue(label: "raemote.ssh.pipe.write")
    private let readQueue = DispatchQueue(label: "raemote.ssh.pipe.read")
    private let lock = NSLock()
    private var childChannel: Channel?
    private var pumps: [Task<Void, Never>] = []
    private var isClosed = false
    /// The size the PTY currently has: the one sent in the initial PTY
    /// request, then the last one forwarded. Repeating it would cost a
    /// round trip for nothing — a resize that lands on the same grid (a
    /// keyboard dismissing back to the old height, a layout pass that
    /// reports what we already know) is dropped.
    private var lastReportedSize: (columns: Int, rows: Int)
    private let onData: (Data) -> Void
    private let reporter: SSHStatusReporter
    /// A shell command typed into the fresh shell as soon as the channel opens.
    /// tmux control mode uses this to replace the interactive shell with its
    /// control client; plain shells leave it nil.
    private let initialCommand: String?

    init(
        stream: IrohService.SSHStream,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        columns: Int,
        rows: Int,
        initialCommand: String? = nil,
        onData: @escaping (Data) -> Void,
        onStatus: @escaping (Status) -> Void
    ) async throws {
        self.stream = stream
        self.onData = onData
        self.initialCommand = initialCommand
        let reporter = SSHStatusReporter(onStatus: onStatus)
        self.reporter = reporter
        lastReportedSize = (columns, rows)

        var inFds = [Int32](repeating: 0, count: 2)
        var outFds = [Int32](repeating: 0, count: 2)
        guard pipe(&inFds) == 0 else { throw SSHClientError.pipe(String(localized: "pipe() failed")) }
        guard pipe(&outFds) == 0 else {
            closeFd(inFds[0]); closeFd(inFds[1])
            throw SSHClientError.pipe(String(localized: "pipe() failed"))
        }
        // A closed SSH channel must not kill the app with SIGPIPE.
        _ = fcntl(inFds[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(outFds[1], F_SETNOSIGPIPE, 1)
        // Ownership splits here: `inFds[0]`/`outFds[1]` are handed to NIO below
        // and become NIO's to close (NIO's docs: after a successful
        // `takingOwnershipOfDescriptors` you must not close them yourself),
        // while these two ends stay ours.
        incomingWrite = OwnedFileDescriptor(inFds[1])
        outgoingRead = OwnedFileDescriptor(outFds[0])

        let auth = SSHUserAuthenticator(
            username: username,
            password: password,
            privateKey: privateKey,
            banner: { reporter.currentBanner() }
        ) { message in
            reporter.failed(message)
        }
        let sshHandler = NIOSSHHandler(
            role: .client(.init(
                userAuthDelegate: auth,
                // The server's identity is already pinned by the iroh NodeId
                // of the paired server: only that node can carry `raemote/ssh/0`,
                // and an unpaired device is rejected with 401 before sshd is
                // ever contacted. NIOSSHPublicKey has no stable public
                // fingerprint to store, so trust is anchored there instead.
                serverAuthDelegate: TrustPairedServerHostKey()
            )),
            allocator: ByteBufferAllocator(),
            inboundChildChannelInitializer: nil
        )

        let bootstrap = NIOPipeBootstrap(group: Self.eventLoopGroup)
            .channelInitializer { channel in
                channel.pipeline.addHandlers([
                    sshHandler,
                    TransportErrorHandler(
                        onError: { reason in
                            reporter.failed(reason)
                        },
                        onBanner: { banner in
                            reporter.recordBanner(banner)
                        }
                    ),
                ])
            }

        do {
            parentChannel = try await bootstrap.takingOwnershipOfDescriptors(
                input: inFds[0],
                output: outFds[1]
            ).get()
        } catch {
            // A failed bootstrap leaves every descriptor with us (NIO only takes
            // them on success). Ours go through their owners, because Swift still
            // runs `deinit` on a throwing initializer that had finished
            // initializing its stored properties — a raw second close here would
            // be the same recycled-number bug this class exists to avoid.
            closeFd(inFds[0])
            closeFd(outFds[1])
            incomingWrite.close()
            outgoingRead.close()
            throw error
        }

        // Open the one session channel. `createChannel` must run on the
        // parent's loop; NIOSSH buffers it until user auth succeeds.
        let loop = parentChannel.eventLoop
        loop.execute {
            let promise = loop.makePromise(of: Channel.self)
            sshHandler.createChannel(promise, channelType: .session) { child, _ in
                let handler = SessionChannelHandler(onData: onData) { reason in
                    reporter.failed(reason)
                }
                return child.pipeline.addHandler(handler).map {
                    child.triggerUserOutboundEvent(
                        SSHChannelRequestEvent.PseudoTerminalRequest(
                            wantReply: true,
                            term: "xterm-256color",
                            terminalCharacterWidth: columns,
                            terminalRowHeight: rows,
                            terminalPixelWidth: 0,
                            terminalPixelHeight: 0,
                            terminalModes: SSHTerminalModes([:])
                        ),
                        promise: nil
                    )
                    child.triggerUserOutboundEvent(
                        SSHChannelRequestEvent.ShellRequest(wantReply: true),
                        promise: nil
                    )
                }
            }
            promise.futureResult.whenSuccess { [weak self] child in
                self?.childChannel = child
                reporter.markConnected()
                if let command = self?.initialCommand, !command.isEmpty {
                    self?.send(Data((command + "\n").utf8))
                }
            }
            promise.futureResult.whenFailure { error in
                reporter.failed(sshErrorDescription(error))
            }
        }

        startPumps()
    }

    // MARK: - Terminal -> sshd

    func send(_ data: Data) {
        guard let child = childChannel, !data.isEmpty else { return }
        var buffer = ByteBufferAllocator().buffer(capacity: data.count)
        buffer.writeBytes(data)
        child.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
    }

    func resize(columns: Int, rows: Int) {
        lock.lock()
        guard let child = childChannel else {
            lock.unlock()
            return
        }
        guard lastReportedSize != (columns, rows) else {
            lock.unlock()
            return
        }
        lastReportedSize = (columns, rows)
        lock.unlock()
        child.eventLoop.execute {
            child.triggerUserOutboundEvent(
                SSHChannelRequestEvent.WindowChangeRequest(
                    terminalCharacterWidth: columns,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0
                ),
                promise: nil
            )
        }
    }

    /// Close every resource: NIO channel, both pipes, pumps and the iroh
    /// connection. Idempotent — the terminal gate and the user can both ask.
    func close() {
        finish(userInitiated: true)
    }

    deinit {
        // `close()` has almost always run by now; every step below is idempotent
        // so that a late deallocation can never release a number twice.
        pumps.forEach { $0.cancel() }
        parentChannel.close(promise: nil)
        incomingWrite.close()
        outgoingRead.close()
    }

    /// Tear down once. Called from the terminal gate, from a pump's thread and
    /// from `deinit`, so the once-only guard lives under the lock and the
    /// descriptors are released through their owners.
    private func finish(userInitiated: Bool = false) {
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        isClosed = true
        let pumps = self.pumps
        self.pumps = []
        lock.unlock()

        pumps.forEach { $0.cancel() }
        // NIO owns `inFds[0]` and `outFds[1]` and closes both when the channel goes
        // inactive; that also pushes EOF to the pumps' ends, which is what lets a
        // blocked `read` below return instead of sitting on a released number.
        parentChannel.close(promise: nil)
        incomingWrite.close()
        outgoingRead.close()
        stream.close()
        reporter.ended(userInitiated: userInitiated)
    }

    // MARK: - Byte pumps

    private func startPumps() {
        // sshd -> libghostty: read the iroh stream, then hand bytes to NIO's
        // input pipe. The serial queue keeps NIO's view of the byte stream
        // ordered even when a burst of reads finishes out of order.
        let stream = self.stream
        let chunkSize = Self.chunkSize
        pumps.append(Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let data = try await stream.recv.read(sizeLimit: UInt32(chunkSize))
                    guard !data.isEmpty else { break }
                    writeQueue.async {
                        self.writeToNio(data)
                    }
                } catch {
                    break
                }
            }
            self.reportClosedIfNeeded()
        })

        // libghostty -> sshd: NIO's output pipe is read on a serial queue, and
        // each chunk waits for its iroh write before the next read. That
        // semaphore is the ordering guarantee (QUIC writes are async).
        readQueue.async { [weak self] in
            guard let self else { return }
            let buffer = UnsafeMutableRawBufferPointer.allocate(
                byteCount: chunkSize,
                alignment: 1
            )
            defer { buffer.deallocate() }
            while true {
                // One duplicate per chunk: it is ours alone, so a concurrent
                // close may release the original at any moment without the
                // number being recycled underneath a blocking read.
                guard let fd = self.outgoingRead.duplicate() else { break }
                let count = read(fd, buffer.baseAddress, chunkSize)
                _ = Darwin.close(fd)
                if count <= 0 { break }
                let data = Data(bytes: buffer.baseAddress!, count: count)
                let written = DispatchSemaphore(value: 0)
                Task {
                    try? await stream.send.writeAll(buf: data)
                    written.signal()
                }
                written.wait()
            }
            self.reportClosedIfNeeded()
        }
    }

    private func reportClosedIfNeeded() {
        finish()
    }

    /// Hand terminal bytes to NIO's input pipe. The descriptor is duplicated for
    /// the duration of the write so a concurrent `close()` cannot have the
    /// number recycled mid-write (a stale write would corrupt a stranger's fd).
    private func writeToNio(_ data: Data) {
        guard let fd = incomingWrite.duplicate() else { return }
        defer { _ = Darwin.close(fd) }
        // A duplicate does inherit `F_SETNOSIGPIPE` here (measured: the write
        // returns EPIPE instead of killing the process), but sshd going away must
        // never be able to raise SIGPIPE, so set it again on the copy.
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)
        writeAll(fd: fd, data: data)
    }

    private func writeAll(fd: Int32, data: Data) {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let written = Darwin.write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0 && errno == EINTR {
                    continue
                } else {
                    return
                }
            }
        }
    }
}

// MARK: - NIOSSH delegates and handlers

/// Offers the device key first, then a password if one was supplied. Either
/// credential is offered at most once, so a rejection ends the attempt instead
/// of looping through the same offer.
///
/// Every callback after the first means sshd sent USERAUTH_FAILURE for the
/// credential just offered. SSH deliberately puts no reason in that message
/// (an unknown user and a missing key look identical), so the most specific
/// explanation possible is which credential was refused, which methods sshd
/// still allows, and what the user can check next. That explanation is handed
/// to the transport immediately, before NIOSSH tears the channel down with a
/// generic error that would otherwise replace it.
private final class SSHUserAuthenticator: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let password: String?
    private let privateKey: NIOSSHPrivateKey?
    private let banner: () -> String?
    private let onFailure: (String) -> Void
    private var didOfferKey = false
    private var didOfferPassword = false
    private var keyRejected = false
    private var passwordRejected = false

    init(
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        banner: @escaping () -> String?,
        onFailure: @escaping (String) -> Void
    ) {
        self.username = username
        self.password = password
        self.privateKey = privateKey
        self.banner = banner
        self.onFailure = onFailure
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        // A second callback after an offer is sshd saying "not that one".
        if didOfferKey { keyRejected = true }
        if didOfferPassword { passwordRejected = true }

        if let privateKey, availableMethods.contains(.publicKey), !didOfferKey {
            didOfferKey = true
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "ssh-connection",
                    offer: .privateKey(.init(privateKey: privateKey))
                )
            )
            return
        }

        if let password, !password.isEmpty, availableMethods.contains(.password), !didOfferPassword {
            didOfferPassword = true
            nextChallengePromise.succeed(
                NIOSSHUserAuthenticationOffer(
                    username: username,
                    serviceName: "ssh-connection",
                    offer: .password(.init(password: password))
                )
            )
            return
        }

        onFailure(failureMessage(availableMethods: availableMethods))
        nextChallengePromise.fail(SSHClientError.authenticationFailed)
    }

    private func failureMessage(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods
    ) -> String {
        var sentences: [String] = []
        let user = String(format: String(localized: "username '%@'"), username)
        let triedSomething = didOfferKey || didOfferPassword

        if keyRejected && passwordRejected {
            sentences.append(String(format: String(localized: "sshd rejected this device's SSH key and the password for %@."), user))
        } else if keyRejected {
            sentences.append(String(format: String(localized: "sshd rejected this device's SSH key for %@."), user))
        } else if passwordRejected {
            sentences.append(String(format: String(localized: "sshd rejected the password for %@."), user))
        } else if didOfferKey || didOfferPassword {
            // The credential was offered but the server ended the exchange
            // without a second challenge; describe it as a rejection too.
            sentences.append(String(format: String(localized: "sshd did not accept the login for %@."), user))
        } else {
            sentences.append(String(format: String(localized: "No SSH key or password was provided for %@."), user))
            return sentences.joined(separator: " ")
        }

        if keyRejected && passwordRejected {
            sentences.append(String(localized: "Check the username and password, and make sure this device's public key (SSH Key screen) is in that account's ~/.ssh/authorized_keys."))
        } else if keyRejected {
            sentences.append(String(localized: "Make sure this device's public key (SSH Key screen) is in that account's ~/.ssh/authorized_keys, and that ~/.ssh is mode 700 and authorized_keys is mode 600."))
        } else if passwordRejected {
            sentences.append(String(localized: "Check the username and password."))
        }
        if keyRejected || passwordRejected {
            sentences.append(String(localized: "sshd deliberately does not say whether the account exists, so a wrong username and a refused credential produce this same message."))
        }

        if keyRejected && !didOfferPassword && availableMethods.contains(.password) {
            sentences.append(String(localized: "The server also accepts password login — try Password mode instead of SSH Key."))
        } else if passwordRejected && !didOfferKey && availableMethods.contains(.publicKey) {
            sentences.append(String(localized: "The server also accepts public-key login — try SSH Key mode instead of Password."))
        }

        let offered = Self.describe(availableMethods)
        if triedSomething {
            sentences.append(String(format: String(localized: "Login methods sshd still offers: %@."), offered))
        }
        if let text = Self.bannerSnippet(banner()) {
            sentences.append(String(format: String(localized: "Server banner: %@"), text))
        }
        return sentences.joined(separator: " ")
    }

    private static func bannerSnippet(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= 240 ? collapsed : String(collapsed.prefix(237)) + "…"
    }

    /// NIOSSH ignores methods it doesn't implement (e.g. keyboard-interactive),
    /// so an empty set is a real possibility: say what that means instead of
    /// printing a raw bitmask.
    private static func describe(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> String {
        var names: [String] = []
        if methods.contains(.publicKey) { names.append("publickey") }
        if methods.contains(.password) { names.append("password") }
        if methods.contains(.hostBased) { names.append("hostbased") }
        if names.isEmpty {
            return String(
                format: String(localized: "none this app supports (it may require keyboard-interactive, which Raemote does not support; raw=%lld)"),
                Int64(methods.rawValue)
            )
        }
        return names.joined(separator: ", ")
    }
}

/// Trust is established by the pinned iroh NodeId and the SSH ALPN's 401
/// gate, not by a separate host-key store (see the comment at the call site).
private final class TrustPairedServerHostKey: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        validationCompletePromise.succeed()
    }
}

private final class TransportErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any
    private let onError: (String) -> Void
    private let onBanner: (String) -> Void

    init(
        onError: @escaping (String) -> Void,
        onBanner: @escaping (String) -> Void
    ) {
        self.onError = onError
        self.onBanner = onBanner
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(sshErrorDescription(error))
        context.close(promise: nil)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let banner = event as? NIOUserAuthBannerEvent {
            onBanner(banner.message)
        }
        context.fireUserInboundEventTriggered(event)
    }
}

private final class SessionChannelHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let onData: (Data) -> Void
    private let onError: (String) -> Void

    init(onData: @escaping (Data) -> Void, onError: @escaping (String) -> Void) {
        self.onData = onData
        self.onError = onError
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(var buffer) = message.data,
              let bytes = buffer.readBytes(length: buffer.readableBytes)
        else { return }
        onData(Data(bytes))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(sshErrorDescription(error))
        context.close(promise: nil)
    }
}

/// Turns the errors that reach the transport into something a person can act
/// on. `localizedDescription` erases NIOSSH errors to "(NIOSSH.NIOSSHError
/// error 1.)"; `description` keeps the type and diagnostics, and the common
/// failures get a sentence of context plus the raw detail in parentheses.
func sshErrorDescription(_ error: Error) -> String {
    if let clientError = error as? SSHClientError {
        return clientError.errorDescription ?? String(describing: error)
    }
    if let channelError = error as? ChannelError {
        switch channelError {
        case .eof, .ioOnClosedChannel, .alreadyClosed, .outputClosed, .inputClosed:
            return String(localized: "sshd closed the SSH connection before a shell started (End of file). If this followed a login attempt, sshd likely refused authentication without sending a reason; check the server's SSH log for the refusal.")
        default:
            break
        }
    }
    let description = String(describing: error)
    if let sshError = error as? NIOSSHError {
        switch sshError.type {
        case .keyExchangeNegotiationFailure:
            return String(format: String(localized: "%@ — sshd and this app share no SSH algorithm. On the server check `sshd -T | grep -iE 'kexalgorithms|macs|hostkeyalgorithms'` and include `curve25519-sha256`, `ssh-ed25519` and `hmac-sha2-256` (this app supports ed25519/ECDSA host keys, curve25519/ecdh key exchange and AES-GCM ciphers, not RSA or sntrup761-only servers)."), description)
        case .unsupportedVersion:
            return String(format: String(localized: "The server does not speak SSH 2: %@"), description)
        case .channelSetupRejected:
            return String(format: String(localized: "sshd refused to open a shell session for this account: %@. The account may have no shell, a ForceCommand/restricted shell, or be excluded by AllowUsers/AllowGroups."), description)
        case .invalidUserAuthSignature:
            return String(format: String(localized: "The server rejected this device's SSH key signature: %@. Check that sshd accepts the key's algorithm (for ECDSA/Ed25519, PubkeyAcceptedAlgorithms)."), description)
        case .protocolViolation:
            return String(format: String(localized: "The SSH server violated the protocol: %@"), description)
        case .tcpShutdown:
            return String(format: String(localized: "The SSH connection was closed abruptly before login completed: %@"), description)
        case .unknownPublicKey, .unknownSignature:
            return String(format: String(localized: "The server uses an SSH algorithm this app does not support: %@"), description)
        default:
            break
        }
    }
    return description
}
