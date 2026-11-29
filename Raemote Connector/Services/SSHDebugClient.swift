import Foundation
import NIOCore
import NIOPosix
import NIOSSH

/// A temporary diagnostic client: NIOSSH straight over TCP, with no iroh
/// tunnel and no POSIX pipe bridge. It exists to answer one question — does
/// password login work when the only variable left is sshd's auth policy?
///
/// Remove with `Views/SSHDebugView.swift` once SSH login is settled.
final class SSHDebugClient: @unchecked Sendable {
    private static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    private let host: String
    private let port: Int
    private let username: String
    private let password: String
    private let onData: @Sendable (Data) -> Void
    private let onStatus: @Sendable (String) -> Void

    private let lock = NSLock()
    private var parentChannel: Channel?
    private var childChannel: Channel?
    private var isClosed = false

    init(
        host: String,
        port: Int,
        username: String,
        password: String,
        onData: @escaping @Sendable (Data) -> Void,
        onStatus: @escaping @Sendable (String) -> Void
    ) {
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.onData = onData
        self.onStatus = onStatus
    }

    func start() {
        onStatus("Connecting to \(host):\(port)…")

        let auth = DebugPasswordAuthenticator(
            username: username,
            password: password,
            onLog: onStatus
        )
        let sshHandler = NIOSSHHandler(
            role: .client(.init(
                userAuthDelegate: auth,
                serverAuthDelegate: DebugAcceptAnyHostKey()
            )),
            allocator: ByteBufferAllocator(),
            inboundChildChannelInitializer: nil
        )
        let errorHandler = DebugChannelErrorHandler { [onStatus] reason in
            onStatus("Channel error: \(reason)")
        }

        let bootstrap = ClientBootstrap(group: Self.group)
            .channelInitializer { channel in
                channel.pipeline.addHandlers([sshHandler, errorHandler])
            }

        bootstrap.connect(host: host, port: port).whenComplete { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                self.onStatus("TCP connect failed: \(sshErrorDescription(error))")
            case .success(let channel):
                self.lock.lock()
                self.parentChannel = channel
                let alreadyClosed = self.isClosed
                self.lock.unlock()
                guard !alreadyClosed else {
                    channel.close(promise: nil)
                    return
                }
                self.onStatus("TCP connected — starting SSH handshake")
                self.openShell(on: channel, sshHandler: sshHandler)
            }
        }
    }

    private func openShell(on channel: Channel, sshHandler: NIOSSHHandler) {
        let loop = channel.eventLoop
        loop.execute {
            let promise = loop.makePromise(of: Channel.self)
            sshHandler.createChannel(promise, channelType: .session) { child, _ in
                let handler = DebugSessionHandler(onData: self.onData) { reason in
                    self.onStatus("Session error: \(reason)")
                }
                return child.pipeline.addHandler(handler).map {
                    child.triggerUserOutboundEvent(
                        SSHChannelRequestEvent.PseudoTerminalRequest(
                            wantReply: true,
                            term: "xterm-256color",
                            terminalCharacterWidth: 100,
                            terminalRowHeight: 40,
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
                guard let self else { return }
                self.lock.lock()
                self.childChannel = child
                self.lock.unlock()
                self.onStatus("Shell open — type a command below")
            }
            promise.futureResult.whenFailure { [onStatus = self.onStatus] error in
                onStatus("Shell setup failed: \(sshErrorDescription(error))")
            }
        }
    }

    func sendLine(_ line: String) {
        lock.lock()
        let child = childChannel
        lock.unlock()
        guard let child else {
            onStatus("Not connected — the shell is not open")
            return
        }
        var buffer = ByteBufferAllocator().buffer(capacity: line.utf8.count + 1)
        buffer.writeString(line + "\n")
        child.writeAndFlush(
            SSHChannelData(type: .channel, data: .byteBuffer(buffer)),
            promise: nil
        )
    }

    func close() {
        lock.lock()
        guard !isClosed else { lock.unlock(); return }
        isClosed = true
        let child = childChannel
        let parent = parentChannel
        childChannel = nil
        parentChannel = nil
        lock.unlock()

        child?.close(promise: nil)
        parent?.close(promise: nil)
        onStatus("Disconnected")
    }
}

private final class DebugPasswordAuthenticator: NIOSSHClientUserAuthenticationDelegate {
    private let username: String
    private let password: String
    private let onLog: @Sendable (String) -> Void
    private var didOffer = false

    init(username: String, password: String, onLog: @escaping @Sendable (String) -> Void) {
        self.username = username
        self.password = password
        self.onLog = onLog
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        let offered = Self.describe(availableMethods)
        guard !didOffer, availableMethods.contains(.password) else {
            let message = didOffer
                ? "sshd rejected the password (methods still offered: \(offered))"
                : "sshd did not offer password authentication (offered: \(offered))"
            onLog(message)
            nextChallengePromise.fail(SSHClientError.authenticationFailed)
            return
        }

        didOffer = true
        onLog("Offering password for “\(username)” (server methods: \(offered))")
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "ssh-connection",
                offer: .password(.init(password: password))
            )
        )
    }

    private static func describe(_ methods: NIOSSHAvailableUserAuthenticationMethods) -> String {
        var names: [String] = []
        if methods.contains(.password) { names.append("password") }
        if methods.contains(.publicKey) { names.append("publickey") }
        if methods.contains(.hostBased) { names.append("hostbased") }
        if names.isEmpty { return "none (raw=\(methods.rawValue))" }
        return names.joined(separator: ", ")
    }
}

private final class DebugAcceptAnyHostKey: NIOSSHClientServerAuthenticationDelegate {
    func validateHostKey(
        hostKey: NIOSSHPublicKey,
        validationCompletePromise: EventLoopPromise<Void>
    ) {
        // Diagnostic only: this screen is not a pairing surface and trusts no
        // server beyond the test. The real client anchors trust in the pinned
        // iroh NodeId instead.
        validationCompletePromise.succeed()
    }
}

private final class DebugChannelErrorHandler: ChannelInboundHandler {
    typealias InboundIn = Any
    private let onError: @Sendable (String) -> Void

    init(onError: @escaping @Sendable (String) -> Void) {
        self.onError = onError
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        onError(sshErrorDescription(error))
        context.close(promise: nil)
    }
}

private final class DebugSessionHandler: ChannelInboundHandler {
    typealias InboundIn = SSHChannelData
    private let onData: @Sendable (Data) -> Void
    private let onError: @Sendable (String) -> Void

    init(
        onData: @escaping @Sendable (Data) -> Void,
        onError: @escaping @Sendable (String) -> Void
    ) {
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
