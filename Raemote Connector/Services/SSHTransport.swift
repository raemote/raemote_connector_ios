import Darwin
import Foundation
import IrohLib
import NIOCore
import NIOPosix
import NIOSSH

/// Close a pipe end. A free function so it can be used in `init` cleanup
/// before all stored properties have been initialized.
private func closeFd(_ fd: Int32) {
    _ = Darwin.close(fd)
}

/// Errors the SSH client can report in the terminal's connection gate.
enum SSHClientError: LocalizedError {
    case authenticationFailed
    case pipe(String)
    case closed(String)

    var errorDescription: String? {
        switch self {
        case .authenticationFailed:
            return "sshd rejected the login (check the username and credentials)"
        case .pipe(let reason):
            return "Couldn't set up the SSH transport: \(reason)"
        case .closed(let reason):
            return reason.isEmpty ? "The SSH session ended." : reason
        }
    }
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
    private let incomingWriteFd: Int32
    private let outgoingReadFd: Int32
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
    private let onStatus: (Status) -> Void

    init(
        stream: IrohService.SSHStream,
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        columns: Int,
        rows: Int,
        onData: @escaping (Data) -> Void,
        onStatus: @escaping (Status) -> Void
    ) async throws {
        self.stream = stream
        self.onData = onData
        self.onStatus = onStatus
        lastReportedSize = (columns, rows)

        var inFds = [Int32](repeating: 0, count: 2)
        var outFds = [Int32](repeating: 0, count: 2)
        guard pipe(&inFds) == 0 else { throw SSHClientError.pipe("pipe() failed") }
        guard pipe(&outFds) == 0 else {
            closeFd(inFds[0]); closeFd(inFds[1])
            throw SSHClientError.pipe("pipe() failed")
        }
        // A closed SSH channel must not kill the app with SIGPIPE.
        _ = fcntl(inFds[1], F_SETNOSIGPIPE, 1)
        _ = fcntl(outFds[1], F_SETNOSIGPIPE, 1)
        incomingWriteFd = inFds[1]
        outgoingReadFd = outFds[0]

        let auth = SSHUserAuthenticator(
            username: username,
            password: password,
            privateKey: privateKey
        ) { message in
            onStatus(.failed(message))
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
                    TransportErrorHandler { reason in
                        onStatus(.failed(reason))
                    },
                ])
            }

        do {
            parentChannel = try await bootstrap.takingOwnershipOfDescriptors(
                input: inFds[0],
                output: outFds[1]
            ).get()
        } catch {
            closeFd(inFds[0]); closeFd(inFds[1])
            closeFd(outFds[0]); closeFd(outFds[1])
            throw error
        }

        // Open the one session channel. `createChannel` must run on the
        // parent's loop; NIOSSH buffers it until user auth succeeds.
        let loop = parentChannel.eventLoop
        loop.execute {
            let promise = loop.makePromise(of: Channel.self)
            sshHandler.createChannel(promise, channelType: .session) { child, _ in
                let handler = SessionChannelHandler(onData: onData) { reason in
                    onStatus(.failed(reason))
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
                onStatus(.connected)
            }
            promise.futureResult.whenFailure { error in
                onStatus(.failed(sshErrorDescription(error)))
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
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        isClosed = true
        let pumps = self.pumps
        self.pumps = []
        lock.unlock()

        pumps.forEach { $0.cancel() }
        parentChannel.close(promise: nil)
        closeFd(incomingWriteFd)
        closeFd(outgoingReadFd)
        stream.close()
        onStatus(.closed(""))
    }

    deinit {
        closeFd(incomingWriteFd)
        closeFd(outgoingReadFd)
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
                    let fd = self.incomingWriteFd
                    writeQueue.async {
                        self.writeAll(fd: fd, data: data)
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
            let fd = self.outgoingReadFd
            let buffer = UnsafeMutableRawBufferPointer.allocate(
                byteCount: chunkSize,
                alignment: 1
            )
            defer { buffer.deallocate() }
            while true {
                let count = read(fd, buffer.baseAddress, chunkSize)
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
        lock.lock()
        let first = !isClosed
        if first { isClosed = true }
        let pumps = self.pumps
        self.pumps = []
        lock.unlock()
        guard first else { return }
        pumps.forEach { $0.cancel() }
        closeFd(incomingWriteFd)
        closeFd(outgoingReadFd)
        parentChannel.close(promise: nil)
        stream.close()
        onStatus(.closed(""))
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
private final class SSHUserAuthenticator: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let password: String?
    private let privateKey: NIOSSHPrivateKey?
    private let onFailure: (String) -> Void
    private var didOfferKey = false
    private var didOfferPassword = false

    init(
        username: String,
        password: String?,
        privateKey: NIOSSHPrivateKey?,
        onFailure: @escaping (String) -> Void
    ) {
        self.username = username
        self.password = password
        self.privateKey = privateKey
        self.onFailure = onFailure
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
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

        let offered = Self.describe(availableMethods)
        let message: String
        if didOfferKey {
            message = "sshd rejected this device's SSH key (methods still offered: \(offered)). Add the public key from Raemote's SSH Key screen to the account's ~/.ssh/authorized_keys."
        } else if availableMethods.contains(.publicKey) {
            message = "sshd requires public key authentication. Open Raemote's SSH Key screen and add this device's key to ~/.ssh/authorized_keys."
        } else if didOfferPassword {
            message = "sshd rejected the password (methods still offered: \(offered))."
        } else if availableMethods.contains(.password) {
            message = "sshd requires a password, but none was provided."
        } else {
            message = "sshd did not offer a supported authentication method (offered: \(offered))."
        }
        onFailure(message)
        nextChallengePromise.fail(SSHClientError.authenticationFailed)
    }

    /// NIOSSH ignores methods it doesn't implement (e.g. keyboard-interactive),
    /// so include the raw bits in diagnostics instead of guessing.
    private static func describe(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> String {
        var names: [String] = []
        if methods.contains(.password) { names.append("password") }
        if methods.contains(.publicKey) { names.append("publickey") }
        if methods.contains(.hostBased) { names.append("hostbased") }
        if names.isEmpty { return "none (raw=\(methods.rawValue))" }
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

    init(onError: @escaping (String) -> Void) {
        self.onError = onError
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(sshErrorDescription(error))
        context.close(promise: nil)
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

/// `localizedDescription` erases a Swift error to "(NIOSSH.NIOSSHError error 1.)".
/// NIOSSHError conforms to CustomStringConvertible and includes its type and
/// diagnostics in `description`, which is what actually explains the failure.
func sshErrorDescription(_ error: Error) -> String {
    let description = String(describing: error)
    if description.contains("keyExchangeNegotiationFailure") {
        return "\(description) — sshd and this app share no SSH algorithm. On the server check "
            + "`sshd -T | grep -iE 'kexalgorithms|macs|hostkeyalgorithms'` and include "
            + "`curve25519-sha256`, `ssh-ed25519` and `hmac-sha2-256` "
            + "(this app supports ed25519/ECDSA host keys, curve25519/ecdh key exchange and "
            + "AES-GCM ciphers, not RSA or sntrup761-only servers)."
    }
    return description
}
