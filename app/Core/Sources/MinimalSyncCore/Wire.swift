import CryptoKit
import Foundation

/// Standard Webhooks v1 signing. See spec/RECEIVER.md section 3.
public enum Webhook {
    /// `msg_` + base64url of 16 random bytes. Use a fresh one for every HTTP attempt.
    public static func newID() -> String { "msg_" + Data.random(count: 16).base64URLEncodedString() }

    /// `v1,` + standard base64 of HMAC-SHA256(key, "{id}.{timestamp}." + body).
    public static func signature(key: SymmetricKey, id: String, timestamp: Int, body: Data) -> String {
        var content = Data("\(id).\(timestamp).".utf8)
        content.append(body)
        return "v1," + Data(HMAC<SHA256>.authenticationCode(for: content, using: key)).base64EncodedString()
    }
}

/// Every body except a claim: `{"v":1,"alg":"A256GCM","nonce":"…","ct":"…"}`.
/// See spec/RECEIVER.md section 3.
public enum Envelope {
    public enum Failure: Error { case malformed, unsupported }

    /// Encrypts `plaintext` with AES-256-GCM, AAD = the UTF-8 bytes of `webhookID`.
    /// The body's bytes are fixed: keys in this order, no spaces, standard base64.
    public static func seal(_ plaintext: Data, key: SymmetricKey, webhookID: String,
                            nonce: AES.GCM.Nonce = AES.GCM.Nonce()) throws -> Data {
        let box = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: Data(webhookID.utf8))
        let nonceB64 = nonce.withUnsafeBytes { Data($0) }.base64EncodedString()
        let ctB64 = (box.ciphertext + box.tag).base64EncodedString()
        return Data(#"{"v":1,"alg":"A256GCM","nonce":"\#(nonceB64)","ct":"\#(ctB64)"}"#.utf8)
    }

    /// Decrypts an envelope body. The app never needs this; tests and debugging do.
    public static func open(_ body: Data, key: SymmetricKey, webhookID: String) throws -> Data {
        struct Body: Decodable { let v: Int; let alg: String; let nonce: String; let ct: String }
        let env = try JSONDecoder().decode(Body.self, from: body)
        guard env.v == 1, env.alg == "A256GCM" else { throw Failure.unsupported }
        guard let nonceData = Data(base64Encoded: env.nonce), let ct = Data(base64Encoded: env.ct), ct.count >= 16
        else { throw Failure.malformed }
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonceData),
                                        ciphertext: ct.dropLast(16), tag: ct.suffix(16))
        return try AES.GCM.open(box, using: key, authenticating: Data(webhookID.utf8))
    }
}

/// A request ready to send: exact body bytes and headers.
public struct SignedRequest: Sendable {
    public let webhookID: String
    public let body: Data
    public let headers: [String: String]

    /// A URLRequest for `url`: POST, 30-second timeout.
    public func urlRequest(to url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}

public enum RequestBuilder {
    /// The claim (spec/RECEIVER.md section 5): plain JSON in a fixed field order, never encrypted,
    /// signed with keys derived from the secret it carries. Both values are base64url, so nothing needs escaping.
    public static func claim(code: ClaimCode, secret: Secret, appVersion: String,
                             now: Date = Date(), webhookID: String = Webhook.newID()) -> SignedRequest {
        let body = Data(#"{"schema":1,"kind":"claim","code":"\#(code.string)","secret":"\#(secret.string)"}"#.utf8)
        let timestamp = Int(now.timeIntervalSince1970)
        return SignedRequest(webhookID: webhookID, body: body, headers: [
            "content-type": "application/json",
            "user-agent": "MinimalSync/\(appVersion)",
            "webhook-id": webhookID,
            "webhook-timestamp": String(timestamp),
            "webhook-signature": Webhook.signature(key: Keys(secret: secret).sign, id: webhookID, timestamp: timestamp, body: body),
        ])
    }

    /// Encodes, encrypts and signs `payload`. Every request except a claim is encrypted.
    public static func build(_ payload: Payload, keys: Keys, appVersion: String,
                             now: Date = Date(), webhookID: String = Webhook.newID()) throws -> SignedRequest {
        let body = try Envelope.seal(try PayloadCoder.encode(payload), key: keys.encrypt, webhookID: webhookID)
        let timestamp = Int(now.timeIntervalSince1970)
        return SignedRequest(webhookID: webhookID, body: body, headers: [
            "content-type": "application/json",
            "user-agent": "MinimalSync/\(appVersion)",
            "webhook-id": webhookID,
            "webhook-timestamp": String(timestamp),
            "webhook-signature": Webhook.signature(key: keys.sign, id: webhookID, timestamp: timestamp, body: body),
        ])
    }
}
