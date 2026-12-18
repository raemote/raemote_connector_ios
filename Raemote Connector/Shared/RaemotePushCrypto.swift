import CryptoKit
import Foundation
import Security

/// The v1 encrypted notification envelope carried in APNs' `raemote` key.
///
/// This file is compiled into the app and the Notification Service Extension.
/// It deliberately has no UIKit or app-only dependencies, and it never logs
/// plaintext, keys, or ciphertext.
nonisolated struct RaemotePushEnvelope: Equatable, Sendable {
    static let userInfoKey = "raemote"

    let version: Int
    let id: String
    let nodeId: String
    let deviceId: String
    let keyId: String
    let nonce: String
    let ciphertext: String
    let expiresAt: Int64

    init?(userInfo: [AnyHashable: Any]) {
        guard let raw = userInfo[Self.userInfoKey],
              let dictionary = Self.dictionary(raw),
              let version = Self.int(dictionary["v"]), version == 1,
              let id = dictionary["id"] as? String,
              let nodeId = dictionary["node"] as? String,
              let deviceId = dictionary["device_id"] as? String,
              let keyId = dictionary["key_id"] as? String,
              let nonce = dictionary["nonce"] as? String,
              let ciphertext = dictionary["ct"] as? String,
              let expiresAt = Self.int64(dictionary["exp"])
        else { return nil }
        self.version = version
        self.id = id
        self.nodeId = nodeId.lowercased()
        self.deviceId = deviceId
        self.keyId = keyId
        self.nonce = nonce
        self.ciphertext = ciphertext
        self.expiresAt = expiresAt
    }

    /// The exact AAD defined by `raemote-envelope-v1` in the protocol. Newlines
    /// are real `0x0A` bytes and there is no trailing newline.
    var authenticatedData: Data {
        let fields = [
            "raemote-envelope-v1",
            id,
            nodeId,
            deviceId,
            keyId,
            nonce,
            String(expiresAt),
        ]
        return Data(fields.joined(separator: "\n").utf8)
    }

    private static func dictionary(_ raw: Any) -> [String: Any]? {
        if let value = raw as? [String: Any] { return value }
        if let value = raw as? [AnyHashable: Any] {
            return Dictionary(uniqueKeysWithValues: value.compactMap { key, value in
                guard let key = key as? String else { return nil }
                return (key, value)
            })
        }
        return nil
    }

    private static func int(_ raw: Any?) -> Int? {
        switch raw {
        case let value as Int: return value
        case let value as Int64: return Int(exactly: value)
        case let value as NSNumber: return value.intValue
        case let value as String: return Int(value)
        default: return nil
        }
    }

    private static func int64(_ raw: Any?) -> Int64? {
        switch raw {
        case let value as Int64: return value
        case let value as Int: return Int64(value)
        case let value as NSNumber: return value.int64Value
        case let value as String: return Int64(value)
        default: return nil
        }
    }
}

/// The tap destination before the server node id is attached.
nonisolated enum RaemotePushTarget: Equatable, Sendable {
    case server
    case app(name: String, path: String)
    case ssh(user: String?)

    init?(dictionary raw: Any) {
        guard let dictionary = Self.dictionary(raw),
              let kind = dictionary["kind"] as? String
        else { return nil }
        switch kind {
        case "server":
            self = .server
        case "app":
            guard let name = dictionary["name"] as? String,
                  let path = dictionary["path"] as? String,
                  Self.isValidAppName(name),
                  Self.isValidPath(path)
            else { return nil }
            self = .app(name: name, path: path)
        case "ssh":
            let user = dictionary["user"] as? String
            if let user, !Self.isValidUsername(user) { return nil }
            self = .ssh(user: user)
        default:
            return nil
        }
    }

    var plistValue: [String: Any] {
        switch self {
        case .server:
            return ["kind": "server"]
        case .app(let name, let path):
            return ["kind": "app", "name": name, "path": path]
        case .ssh(let user):
            var value: [String: Any] = ["kind": "ssh"]
            if let user { value["user"] = user }
            return value
        }
    }

    static func isValidPath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count <= 2_048 else { return false }
        guard !path.contains(".."), !path.contains("//") else { return false }
        guard !path.contains("://") else { return false }
        return !path.unicodeScalars.contains { scalar in
            CharacterSet.controlCharacters.contains(scalar) || scalar.value == 0x5c
        }
    }

    static func isValidAppName(_ name: String) -> Bool {
        guard !name.isEmpty, name.utf8.count <= 255 else { return false }
        guard !name.contains("/"), !name.contains("\\") else { return false }
        return !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static func isValidUsername(_ user: String) -> Bool {
        guard !user.isEmpty, user.utf8.count <= 64 else { return false }
        return user.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "_" || scalar == "-" || scalar == "."
        }
    }

    private static func dictionary(_ raw: Any) -> [String: Any]? {
        if let value = raw as? [String: Any] { return value }
        if let value = raw as? [AnyHashable: Any] {
            return Dictionary(uniqueKeysWithValues: value.compactMap { key, value in
                guard let key = key as? String else { return nil }
                return (key, value)
            })
        }
        return nil
    }
}

/// A fully resolved tap destination: the node id always travels with it, so a
/// notification can never open an app or shell on the wrong server.
nonisolated enum RaemoteNotificationTarget: Equatable, Sendable {
    case server(nodeId: String)
    case app(nodeId: String, appName: String, path: String)
    case ssh(nodeId: String, username: String?)

    var nodeId: String {
        switch self {
        case .server(let nodeId), .app(let nodeId, _, _), .ssh(let nodeId, _):
            return nodeId
        }
    }

    init(pushTarget: RaemotePushTarget, nodeId: String) {
        switch pushTarget {
        case .server:
            self = .server(nodeId: nodeId)
        case .app(let name, let path):
            self = .app(nodeId: nodeId, appName: name, path: path)
        case .ssh(let user):
            self = .ssh(nodeId: nodeId, username: user)
        }
    }

    init?(userInfo: [AnyHashable: Any]) {
        let envelope = RaemotePushEnvelope(userInfo: userInfo)
        let rawTarget = userInfo["raemote.target"] ?? userInfo["raemoteTarget"]
        let rawNode = userInfo["raemote.node"] ?? userInfo["node"]
        guard let rawTarget,
              let target = RaemotePushTarget(dictionary: rawTarget),
              let targetDictionary = Self.dictionary(rawTarget),
              let nodeId = targetDictionary["node"] as? String
                ?? rawNode as? String
                ?? envelope?.nodeId,
              !nodeId.isEmpty
        else { return nil }
        self.init(pushTarget: target, nodeId: nodeId.lowercased())
    }

    var userInfoValue: [String: Any] {
        var value = pushTarget.plistValue
        value["node"] = nodeId
        return value
    }

    private var pushTarget: RaemotePushTarget {
        switch self {
        case .server:
            return .server
        case .app(_, let appName, let path):
            return .app(name: appName, path: path)
        case .ssh(_, let username):
            return .ssh(user: username)
        }
    }

    private static func dictionary(_ raw: Any) -> [String: Any]? {
        if let value = raw as? [String: Any] { return value }
        if let value = raw as? [AnyHashable: Any] {
            return Dictionary(uniqueKeysWithValues: value.compactMap { key, value in
                guard let key = key as? String else { return nil }
                return (key, value)
            })
        }
        return nil
    }
}

/// Decrypted plaintext, matching the server's `Plaintext` JSON.
nonisolated struct RaemotePushPlaintext: Decodable, Equatable, Sendable {
    let v: Int
    let title: String
    let content: String
    let createdAt: Int64?
    let isPrivate: Bool
    let target: RaemotePushTarget?

    private enum CodingKeys: String, CodingKey {
        case v, title, content, target
        case createdAt = "created_at"
        case isPrivate = "private"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        v = try container.decode(Int.self, forKey: .v)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        createdAt = try container.decodeIfPresent(Int64.self, forKey: .createdAt)
        isPrivate = try container.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
        if let rawTarget = try container.decodeIfPresent([String: AnyDecodable].self, forKey: .target) {
            target = RaemotePushTarget(
                dictionary: rawTarget.mapValues(\.value)
            )
        } else {
            target = nil
        }
    }
}

/// A small `Decodable` wrapper that lets the target dictionary keep its JSON
/// shape without teaching the whole model about every value type.
nonisolated private struct AnyDecodable: Decodable, @unchecked Sendable {
    let value: Any

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self.value = value
        } else if let value = try? container.decode(Bool.self) {
            self.value = value
        } else if let value = try? container.decode(Int64.self) {
            self.value = value
        } else if let value = try? container.decode(Double.self) {
            self.value = value
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "unsupported target value"
            )
        }
    }
}

nonisolated enum RaemotePushCryptoError: LocalizedError, Equatable {
    case malformedEnvelope
    case unsupportedVersion(Int)
    case expired
    case malformedBase64URL
    case keyNotFound
    case decryptionFailed
    case malformedPlaintext
    case invalidTarget

    var errorDescription: String? {
        switch self {
        case .malformedEnvelope: return String(localized: "The notification envelope is malformed.")
        case .unsupportedVersion(let version): return String(format: String(localized: "Unsupported notification version %lld."), Int64(version))
        case .expired: return String(localized: "The notification has expired.")
        case .malformedBase64URL: return String(localized: "The notification contains invalid base64url.")
        case .keyNotFound: return String(localized: "No matching notification key is available.")
        case .decryptionFailed: return String(localized: "The notification could not be authenticated.")
        case .malformedPlaintext: return String(localized: "The notification plaintext is malformed.")
        case .invalidTarget: return String(localized: "The notification target is invalid.")
        }
    }
}

nonisolated protocol RaemotePushKeyProviding: Sendable {
    func key(nodeId: String, keyId: String) -> Data?
}

nonisolated enum RaemotePushCrypto {
    static func decrypt(
        userInfo: [AnyHashable: Any],
        keys: any RaemotePushKeyProviding,
        now: Date = .now
    ) throws -> (envelope: RaemotePushEnvelope, plaintext: RaemotePushPlaintext) {
        guard let envelope = RaemotePushEnvelope(userInfo: userInfo) else {
            throw RaemotePushCryptoError.malformedEnvelope
        }
        guard envelope.version == 1 else {
            throw RaemotePushCryptoError.unsupportedVersion(envelope.version)
        }
        let nowSeconds = Int64(now.timeIntervalSince1970)
        guard envelope.expiresAt > nowSeconds else {
            throw RaemotePushCryptoError.expired
        }
        guard let key = keys.key(nodeId: envelope.nodeId, keyId: envelope.keyId) else {
            throw RaemotePushCryptoError.keyNotFound
        }
        return (envelope, try decrypt(envelope: envelope, key: key))
    }

    static func decrypt(
        envelope: RaemotePushEnvelope,
        key: Data
    ) throws -> RaemotePushPlaintext {
        guard key.count == 32 else { throw RaemotePushCryptoError.keyNotFound }
        guard let nonceData = decodeBase64URL(envelope.nonce), nonceData.count == 12 else {
            throw RaemotePushCryptoError.malformedBase64URL
        }
        guard let sealed = decodeBase64URL(envelope.ciphertext), sealed.count >= 17 else {
            throw RaemotePushCryptoError.malformedBase64URL
        }
        let ciphertext = sealed.dropLast(16)
        let tag = sealed.suffix(16)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonceData),
                ciphertext: Data(ciphertext),
                tag: Data(tag)
            )
            let opened = try AES.GCM.open(
                box,
                using: SymmetricKey(data: key),
                authenticating: envelope.authenticatedData
            )
            let plaintext = try JSONDecoder().decode(RaemotePushPlaintext.self, from: opened)
            guard plaintext.v == 1 else { throw RaemotePushCryptoError.unsupportedVersion(plaintext.v) }
            return plaintext
        } catch let error as RaemotePushCryptoError {
            throw error
        } catch is CryptoKitError {
            throw RaemotePushCryptoError.decryptionFailed
        } catch is DecodingError {
            throw RaemotePushCryptoError.malformedPlaintext
        } catch {
            throw RaemotePushCryptoError.decryptionFailed
        }
    }

    static func decodeBase64URL(_ value: String) -> Data? {
        guard !value.isEmpty, !value.contains("=") else { return nil }
        guard value.utf8.allSatisfy({ byte in
            (byte >= 0x41 && byte <= 0x5a)
                || (byte >= 0x61 && byte <= 0x7a)
                || (byte >= 0x30 && byte <= 0x39)
                || byte == 0x2d || byte == 0x5f
        }) else { return nil }
        guard value.count % 4 != 1 else { return nil }
        let standard = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        var padded = standard
        while padded.count % 4 != 0 { padded.append("=") }
        guard let decoded = Data(base64Encoded: padded),
              encodeBase64URL(decoded) == value
        else { return nil }
        return decoded
    }

    static func encodeBase64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func randomBase64URL(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return encodeBase64URL(Data(bytes))
    }

    static func randomHex(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
