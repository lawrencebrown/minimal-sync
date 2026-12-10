import CryptoKit
import Foundation
import Testing
@testable import MinimalSyncCore

/// Checks the Swift core against spec/vectors/vectors.json, byte for byte.
/// The vectors were made by an independent implementation (tools/vectors/cases.ts, node:crypto).

struct Vectors: Decodable {
    struct KeySet: Decodable { let signHex: String; let encHex: String; let signWhsec: String }
    struct Expect: Decodable { let accept: Bool; let status: Int? }
    struct Case: Decodable {
        let name: String
        let mode: String
        let headers: [String: String]
        let body: String
        let plaintext: String?
        let nonce: String?
        let expect: Expect
    }
    let now: Int
    let secret: String
    let secretHex: String
    let claimCode: String
    let keys: KeySet
    let cases: [Case]

    static let shared: Vectors = {
        try! JSONDecoder().decode(Vectors.self, from: Data(contentsOf: specFile("vectors.json")))
    }()
}

/// A file from the repo's spec/ folder, bundled with the tests through the Spec/ symlinks.
func specFile(_ name: String) -> URL {
    #if SWIFT_PACKAGE
    let bundle = Bundle.module
    #else
    let bundle = Bundle(for: BundleToken.self)   // the app-hosted test target in app/project.yml
    #endif
    return bundle.url(forResource: name, withExtension: nil)!
}

private final class BundleToken {}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

/// Cases whose signature header was not made by a correct signer over the request as sent.
let forgedSignatureCases: Set<String> = [
    "ping-wrong-signature", "only-v2-signature",
    "body-changed-after-signing", "id-changed-after-signing", "timestamp-changed-after-signing",
    "claim-wrong-signature",
]

@Suite("Contract vectors")
struct VectorTests {
    let v = Vectors.shared

    @Test func secretDecodesAndRoundTrips() throws {
        let secret = try #require(Secret(string: v.secret))
        #expect(secret.bytes.hex == v.secretHex)
        #expect(secret.string == v.secret)
        #expect(secret.string.count == 46)
    }

    @Test func rejectsMalformedSecrets() {
        #expect(Secret(string: "ms_tooshort") == nil)
        #expect(Secret(string: String(v.secret.dropFirst(3))) == nil)          // missing prefix
        #expect(Secret(string: v.secret + "AA") == nil)                         // 33+ bytes
        #expect(Secret(string: "ms_" + Data(count: 32).base64EncodedString()) == nil) // padded base64
    }

    @Test func derivesTheSameKeys() throws {
        let keys = Keys(secret: try #require(Secret(string: v.secret)))
        #expect(keys.sign.data.hex == v.keys.signHex)
        #expect(keys.encrypt.data.hex == v.keys.encHex)
        #expect(keys.whsec == v.keys.signWhsec)
    }

    @Test(arguments: Vectors.shared.cases.map(\.name))
    func signature(caseName: String) throws {
        let c = try #require(v.cases.first { $0.name == caseName })
        guard let header = c.headers["webhook-signature"],
              let id = c.headers["webhook-id"],
              let ts = c.headers["webhook-timestamp"].flatMap(Int.init) else { return } // missing-signature
        // A claim is signed with keys from the secret it carries (RECEIVER.md section 5).
        var secret = v.secret
        if c.mode == "claim",
           let body = try JSONSerialization.jsonObject(with: Data(c.body.utf8)) as? [String: Any],
           let carried = body["secret"] as? String, Secret(string: carried) != nil {
            secret = carried
        }
        let keys = Keys(secret: try #require(Secret(string: secret)))
        let ours = Webhook.signature(key: keys.sign, id: id, timestamp: ts, body: Data(c.body.utf8))
        let listed = header.split(separator: " ").map(String.init)
        if forgedSignatureCases.contains(c.name) {
            #expect(!listed.contains(ours), "a correct signer must not reproduce a forged signature")
        } else {
            #expect(listed.contains(ours))
        }
    }

    /// The app's claim reproduces the accepted claim vectors byte for byte: body, headers and signature.
    @Test(arguments: ["claim", "claim-again"])
    func claimRequest(caseName: String) throws {
        let c = try #require(v.cases.first { $0.name == caseName })
        let id = try #require(c.headers["webhook-id"])
        let ts = try #require(c.headers["webhook-timestamp"].flatMap(Int.init))
        let request = RequestBuilder.claim(code: try #require(ClaimCode(v.claimCode)), secret: try #require(Secret(string: v.secret)),
                                           appVersion: "0.1", now: Date(timeIntervalSince1970: TimeInterval(ts)), webhookID: id)
        #expect(String(decoding: request.body, as: UTF8.self) == c.body)
        #expect(request.headers["webhook-signature"] == c.headers["webhook-signature"])
        #expect(request.headers["webhook-timestamp"] == String(ts))
    }

    @Test func claimCodeShape() throws {
        #expect(ClaimCode(v.claimCode) != nil)
        #expect(ClaimCode("mc_short") == nil)
        #expect(ClaimCode(v.claimCode + "A") == nil)
        #expect(ClaimCode(v.secret) == nil)
    }

    @Test(arguments: Vectors.shared.cases.filter { $0.mode == "encrypted" && $0.expect.accept }.map(\.name))
    func encryptedBodyIsByteExact(caseName: String) throws {
        let c = try #require(v.cases.first { $0.name == caseName })
        let keys = Keys(secret: try #require(Secret(string: v.secret)))
        let id = try #require(c.headers["webhook-id"])
        let nonceB64 = try #require(c.nonce)
        let nonceData = try #require(Data(base64Encoded: nonceB64))
        let nonce = try AES.GCM.Nonce(data: nonceData)
        let plaintext = Data(try #require(c.plaintext).utf8)
        let body = try Envelope.seal(plaintext, key: keys.encrypt, webhookID: id, nonce: nonce)
        #expect(String(decoding: body, as: UTF8.self) == c.body)
        #expect(try Envelope.open(Data(c.body.utf8), key: keys.encrypt, webhookID: id) == plaintext)
    }

    @Test(arguments: ["ciphertext-tampered", "wrong-aad", "encrypted-with-signing-key"])
    func badEnvelopesDoNotOpen(caseName: String) throws {
        let c = try #require(v.cases.first { $0.name == caseName })
        let keys = Keys(secret: try #require(Secret(string: v.secret)))
        #expect(throws: (any Error).self) {
            try Envelope.open(Data(c.body.utf8), key: keys.encrypt, webhookID: c.headers["webhook-id"]!)
        }
    }

    @Test(arguments: ["encrypted-samples", "encrypted-ping", "unknown-fields-and-type", "upsert-then-delete", "plain-samples", "plain-ping"])
    func payloadRoundTrips(caseName: String) throws {
        let c = try #require(v.cases.first { $0.name == caseName })
        let json = c.plaintext ?? c.body
        let payload = try PayloadCoder.decode(Data(json.utf8))
        let again = try PayloadCoder.decode(try PayloadCoder.encode(payload))
        #expect(again == payload)

        // Every timestamp survives encoding exactly as written.
        let original = try #require(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let encoded = try #require(JSONSerialization.jsonObject(with: try PayloadCoder.encode(payload)) as? [String: Any])
        #expect(encoded["sentAt"] as? String == original["sentAt"] as? String)
        let os = try #require(original["samples"] as? [[String: Any]])
        let es = try #require(encoded["samples"] as? [[String: Any]])
        for (o, e) in zip(os, es) {
            #expect(e["start"] as? String == o["start"] as? String)
            #expect(e["end"] as? String == o["end"] as? String)
        }
    }
}

@Suite("Core behaviour")
struct CoreTests {
    @Test func generatedSecretsAreValidAndDistinct() throws {
        let a = Secret.generate(), b = Secret.generate()
        #expect(a != b)
        #expect(Secret(string: a.string) == a)
        #expect(a.string.count == 46)
    }

    @Test func idsHaveTheRightShape() {
        #expect(Webhook.newID().wholeMatch(of: /msg_[A-Za-z0-9_-]{22}/) != nil)
        #expect(Payload.newDeviceID().wholeMatch(of: /d_[A-Za-z0-9_-]{22}/) != nil)
        #expect(Webhook.newID() != Webhook.newID())
    }

    @Test(arguments: [0.0, 0.001, 0.123, 0.25, 0.5, 0.999, 1796932800.123, 1796932800.9996, 1796932800.0004])
    func timestampsHaveThreeDecimals(seconds: Double) throws {
        let s = PayloadCoder.timestamp(Date(timeIntervalSince1970: seconds))
        #expect(s.wholeMatch(of: /\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z/) != nil)
        let back = try #require(PayloadCoder.date(s))
        #expect(abs(back.timeIntervalSince1970 - seconds) <= 0.0005 + 1e-6)
        #expect(PayloadCoder.timestamp(back) == s)
    }

    @Test func knownTimestamps() {
        #expect(PayloadCoder.timestamp(Date(timeIntervalSince1970: 1796932800)) == "2026-12-10T20:00:00.000Z")
        #expect(PayloadCoder.timestamp(Date(timeIntervalSince1970: 1796932800.9996)) == "2026-12-10T20:00:01.000Z")
        #expect(PayloadCoder.date("2026-12-10T20:00:02Z") == nil)
        #expect(PayloadCoder.date("2026-12-10T20:00:02.000+01:00") == nil)
    }

    @Test func builtRequestsVerifyAndDecode() throws {
        let keys = Keys(secret: Secret.generate())
        let now = Date(timeIntervalSince1970: 1796932800)
        let sample = Sample(id: "6F1C2A9E-3B4D-4E5F-8A9B-0C1D2E3F4A5B", type: "bodyMass", value: 66.7, unit: "kg",
                            start: now, end: now, source: "eufy Life", sourceId: "com.eufylife.smarthome")
        let payload = Payload(kind: .samples, sentAt: now, device: Payload.newDeviceID(), tz: "Europe/London",
                              samples: [sample], deleted: ["3B0D7C1E-5F6A-4B8C-9D0E-1F2A3B4C5D6E"])
        let request = try RequestBuilder.build(payload, keys: keys, appVersion: "0.1", now: now)

        #expect(request.headers["webhook-timestamp"] == "1796932800")
        #expect(request.headers["user-agent"] == "MinimalSync/0.1")
        #expect(request.headers["webhook-signature"] ==
                Webhook.signature(key: keys.sign, id: request.webhookID, timestamp: 1796932800, body: request.body))
        let plaintext = try Envelope.open(request.body, key: keys.encrypt, webhookID: request.webhookID)
        #expect(try PayloadCoder.decode(plaintext) == payload)
        #expect(!String(decoding: plaintext, as: UTF8.self).contains("\\/"))
        #expect(!String(decoding: plaintext, as: UTF8.self).contains("challenge"))

        let url = URL(string: "http://localhost:7333/")!
        let urlRequest = request.urlRequest(to: url)
        #expect(urlRequest.httpMethod == "POST")
        #expect(urlRequest.timeoutInterval == 30)
    }

    @Test func pingCarriesAChallenge() throws {
        let ping = Payload.ping(device: "d_x", tz: "UTC")
        #expect(ping.kind == .ping)
        #expect(ping.samples.isEmpty && ping.deleted.isEmpty)
        #expect(try #require(ping.challenge).hasPrefix("chal_"))
    }
}
