import CryptoKit
import Foundation

/// The one secret the user handles: 32 random bytes, shown as `ms_` + base64url without padding.
/// See spec/RECEIVER.md section 1.
public struct Secret: Sendable, Equatable {
    public let bytes: Data

    public init?(bytes: Data) {
        guard bytes.count == 32 else { return nil }
        self.bytes = bytes
    }

    /// Parses an `ms_` secret. Returns nil unless it decodes to exactly 32 bytes.
    public init?(string: String) {
        guard string.hasPrefix("ms_"),
              let bytes = Data(base64URLEncoded: String(string.dropFirst(3))) else { return nil }
        self.init(bytes: bytes)
    }

    /// A fresh secret from the system's secure random source.
    public static func generate() -> Secret {
        Secret(bytes: SymmetricKey(size: .bits256).data)!
    }

    /// The `ms_…` form, 46 characters.
    public var string: String { "ms_" + bytes.base64URLEncodedString() }
}

/// The two keys derived from the secret with HKDF-SHA256 (empty salt).
public struct Keys: @unchecked Sendable {
    public let sign: SymmetricKey
    public let encrypt: SymmetricKey

    public init(secret: Secret) {
        let ikm = SymmetricKey(data: secret.bytes)
        sign = Self.derive(ikm, "minimal-sync sign v1")
        encrypt = Self.derive(ikm, "minimal-sync enc v1")
    }

    /// The signing key in the form the Standard Webhooks libraries take as their secret.
    public var whsec: String { "whsec_" + sign.data.base64EncodedString() }

    private static func derive(_ ikm: SymmetricKey, _ info: String) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: Data(), info: Data(info.utf8), outputByteCount: 32)
    }
}

extension SymmetricKey {
    var data: Data { withUnsafeBytes { Data($0) } }
}

extension Data {
    public func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public init?(base64URLEncoded string: String) {
        guard !string.contains("="), !string.contains("+"), !string.contains("/") else { return nil }
        var s = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s)
    }

    static func random(count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).data
    }
}
