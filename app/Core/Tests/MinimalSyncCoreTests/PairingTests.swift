#if canImport(HealthKit)
import Foundation
import Testing
@testable import MinimalSyncCore

/// A receiver in Swift that follows spec/RECEIVER.md, with switches for the mistakes pairing must catch.
final class FakeReceiver: HTTPTransport, @unchecked Sendable {
    /// Nil until claimed, when it was made with a claim code.
    private(set) var secret: Secret?
    var keys: Keys { Keys(secret: secret!) }
    let claimCode: ClaimCode?
    var checksSignature = true
    var echoesChallenge = true
    var decrypts = true
    var fixedStatus: Int?
    var error: Error?
    private(set) var requests = 0

    init(secret: Secret) { self.secret = secret; claimCode = nil }
    /// Unclaimed, waiting for `code` (spec/RECEIVER.md section 5).
    init(claimCode: ClaimCode) { secret = nil; self.claimCode = claimCode }

    func send(_ request: URLRequest) async throws -> HTTPResult {
        requests += 1
        if let error { throw error }
        if let fixedStatus { return HTTPResult(status: fixedStatus) }
        let body = request.httpBody!
        let id = request.value(forHTTPHeaderField: "webhook-id")!
        let ts = Int(request.value(forHTTPHeaderField: "webhook-timestamp")!)!
        let listed = request.value(forHTTPHeaderField: "webhook-signature")!.split(separator: " ").map(String.init)
        if let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any], json["kind"] as? String == "claim" {
            guard let claimCode, json["code"] as? String == claimCode.string else { return HTTPResult(status: 403) }
            guard let carried = (json["secret"] as? String).flatMap({ Secret(string: $0) }) else { return HTTPResult(status: 400) }
            guard listed.contains(Webhook.signature(key: Keys(secret: carried).sign, id: id, timestamp: ts, body: body)) else { return HTTPResult(status: 401) }
            if let secret, secret != carried { return HTTPResult(status: 409) }
            secret = carried
            return HTTPResult(status: 200)
        }
        guard secret != nil else { return HTTPResult(status: 401) }
        if checksSignature && !listed.contains(Webhook.signature(key: keys.sign, id: id, timestamp: ts, body: body)) {
            return HTTPResult(status: 401)
        }
        // Every body except a claim is encrypted; a plain one gets 400.
        guard decrypts, let plaintext = try? Envelope.open(body, key: keys.encrypt, webhookID: id) else { return HTTPResult(status: 400) }
        let payload = try PayloadCoder.decode(plaintext)
        guard payload.kind == .ping else { return HTTPResult(status: 204) }
        let echo = echoesChallenge ? payload.challenge! : "chal_wrong"
        return HTTPResult(status: 200, body: Data(#"{"challenge":"\#(echo)"}"#.utf8))
    }
}

@Suite("Pairing check")
struct PairingCheckTests {
    let secret = Secret.generate()
    let code = ClaimCode("mc_" + Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: ""))!
    let url = URL(string: "https://example.com/hook")!

    func run(_ receiver: FakeReceiver, claim: ClaimCode? = nil) async -> PairingResult {
        await PairingCheck.run(url: url, secret: secret, claim: claim, device: "d_test",
                               transport: receiver, appVersion: "0.1", tz: "UTC")
    }

    func failure(_ step: PairingStep) -> String? {
        if case .failed(let message) = step.status { return message }
        return nil
    }

    @Test func correctReceiverPasses() async {
        let receiver = FakeReceiver(secret: secret)
        let result = await run(receiver)
        #expect(result.passed)
        #expect(receiver.requests == 2)
    }

    @Test func receiverThatSkipsVerificationFailsTheFirstCheck() async throws {
        let receiver = FakeReceiver(secret: secret)
        receiver.checksSignature = false
        let result = await run(receiver)
        #expect(!result.passed)
        #expect(try #require(failure(result.rejectsWrongSignature)).contains("wrong signature"))
        #expect(result.answersSignedPing.status == .notRun)
        #expect(receiver.requests == 1)
    }

    @Test func receiverWithAnotherSecretFailsTheSecondCheck() async throws {
        let receiver = FakeReceiver(secret: Secret.generate())
        let result = await run(receiver)
        #expect(result.rejectsWrongSignature.status == .passed)
        let message = try #require(failure(result.answersSignedPing))
        #expect(message.contains("Has your agent finished setting it up?"))   // J5
        #expect(message.contains("secret from this phone"))
    }

    @Test func notFoundAsksWhetherTheAgentHasDeployed() {
        #expect(PairingCheck.claimStatus(404) == .failed(PairingCheck.notFoundMessage))
        #expect(PairingCheck.check(HTTPResult(status: 404), challenge: "chal_x") == .failed(PairingCheck.notFoundMessage))
        #expect(PairingCheck.notFoundMessage.contains("Has your agent finished deploying"))
    }

    @Test func receiverThatCannotDecrypt() async throws {
        let receiver = FakeReceiver(secret: secret)
        receiver.decrypts = false
        let result = await run(receiver)
        #expect(try #require(failure(result.answersSignedPing)).contains("decrypts"))
    }

    @Test func receiverThatDoesNotEchoTheChallenge() async throws {
        let receiver = FakeReceiver(secret: secret)
        receiver.echoesChallenge = false
        let result = await run(receiver)
        #expect(try #require(failure(result.answersSignedPing)).contains("different challenge"))
    }

    @Test func receiverThatAnswersWithoutJSON() async throws {
        // 2xx to everything signed, but an empty body: like a samples endpoint that ignores pings.
        let receiver = FakeReceiver(secret: secret)
        let result = await PairingCheck.run(url: url, secret: secret, device: "d", transport: EmptyOK(inner: receiver),
                                            appVersion: "0.1", tz: "UTC")
        #expect(try #require(failure(result.answersSignedPing)).contains("challenge"))
    }

    @Test(arguments: [301, 308])
    func redirectFails(status: Int) async throws {
        let receiver = FakeReceiver(secret: secret)
        receiver.fixedStatus = status
        let result = await run(receiver)
        #expect(try #require(failure(result.rejectsWrongSignature)).contains("redirect"))
    }

    // ---- the claim ----

    @Test func claimThenBothPings() async {
        let receiver = FakeReceiver(claimCode: code)
        let result = await run(receiver, claim: code)
        #expect(result.passed)
        #expect(result.steps.map(\.title) == ["Takes this phone's secret", "Rejects a wrong signature", "Answers a signed ping"])
        #expect(receiver.secret == secret)
        #expect(receiver.requests == 3)
    }

    @Test func claimingAgainWithTheSameSecretPasses() async {
        let receiver = FakeReceiver(claimCode: code)
        #expect(await run(receiver, claim: code).passed)
        #expect(await run(receiver, claim: code).passed)    // reconnecting from the same link
    }

    @Test func receiverClaimedByAnotherPhone() async throws {
        let receiver = FakeReceiver(claimCode: code)
        _ = await PairingCheck.run(url: url, secret: Secret.generate(), claim: code, device: "d",
                                   transport: receiver, appVersion: "0.1", tz: "UTC")
        let result = await run(receiver, claim: code)
        let step = try #require(result.takesSecret)
        #expect(try #require(failure(step)).contains("409"))
        #expect(result.rejectsWrongSignature.status == .notRun)
        #expect(!result.passed)
    }

    @Test func wrongClaimCode() async throws {
        let receiver = FakeReceiver(claimCode: code)
        let other = ClaimCode("mc_AAAAAAAAAAAAAAAAAAAAAA")!
        let result = await run(receiver, claim: other)
        let step = try #require(result.takesSecret)
        #expect(try #require(failure(step)).contains("claim code"))
        #expect(receiver.requests == 1)
    }

    @Test func unclaimedReceiverWithoutACodeFailsTheSecondPing() async throws {
        // A link without a code to a receiver that waits for a claim: the old flow can't work.
        let receiver = FakeReceiver(claimCode: code)
        let result = await run(receiver)
        #expect(result.takesSecret == nil)
        #expect(result.rejectsWrongSignature.status == .passed)
        #expect(failure(result.answersSignedPing) != nil)
    }

    @Test func unreachableReceiver() async throws {
        let receiver = FakeReceiver(secret: secret)
        receiver.error = URLError(.cannotConnectToHost)
        let result = await run(receiver)
        #expect(try #require(failure(result.rejectsWrongSignature)).hasPrefix("Couldn't reach the receiver"))
    }
}

/// Passes the signature check through, then drops the body of a 2xx answer.
struct EmptyOK: HTTPTransport {
    let inner: FakeReceiver
    func send(_ request: URLRequest) async throws -> HTTPResult {
        let answer = try await inner.send(request)
        return (200..<300).contains(answer.status) ? HTTPResult(status: 204) : answer
    }
}

@Suite("Receiver addresses")
struct ReceiverURLTests {
    @Test(arguments: [
        "https://example.com/hook", "https://abc.workers.dev/", "  https://example.com/x?key=1  ",
    ])
    func httpsIsAllowedAnywhere(text: String) throws {
        let r = try ReceiverURL.validate(text).get()
        #expect(!r.isLocalHTTP)
    }

    @Test(arguments: [
        "http://localhost:7333/", "http://127.0.0.1:7333/", "http://macbook.local:7333/",
        "http://10.0.0.5/", "http://172.16.0.1/", "http://172.31.255.255/", "http://192.168.1.118:7333/",
        "http://[::1]:7333/", "http://[fe80::1]/", "http://[fd12:3456::1]/",
    ])
    func httpIsAllowedOnLocalAddresses(text: String) throws {
        let r = try ReceiverURL.validate(text).get()
        #expect(r.isLocalHTTP)
    }

    @Test(arguments: [
        ("http://example.com/", ReceiverURLProblem.plainHTTPNotLocal(host: "example.com")),
        ("http://172.32.0.1/", .plainHTTPNotLocal(host: "172.32.0.1")),
        ("http://8.8.8.8/", .plainHTTPNotLocal(host: "8.8.8.8")),
        ("http://192.169.1.1/", .plainHTTPNotLocal(host: "192.169.1.1")),
        ("http://[2001:db8::1]/", .plainHTTPNotLocal(host: "[2001:db8::1]")),
        ("http://example.local.evil.com/", .plainHTTPNotLocal(host: "example.local.evil.com")),
        ("ftp://example.com/", .unsupportedScheme("ftp")),
        ("https://user:pw@example.com/", .containsCredentials),
        ("https://example.com/#x", .containsFragment),
        ("example.com", .notAURL),
        ("", .notAURL),
    ])
    func rejected(text: String, problem: ReceiverURLProblem) {
        #expect(ReceiverURL.validate(text) == .failure(problem))
    }

    @Test func connectLinks() {
        let link = URL(string: "minimalsync://connect?url=http%3A%2F%2F192.168.1.118%3A7333%2F")!
        #expect(ConnectInput.receiverAddress(fromLink: link) == "http://192.168.1.118:7333/")
        #expect(ConnectInput.receiverAddress(fromLink: URL(string: "minimalsync://other?url=x")!) == nil)
        #expect(ConnectInput.receiverAddress(fromLink: URL(string: "https://example.com/?url=x")!) == nil)
        #expect(ConnectInput.receiverAddress(fromText: " minimalsync://connect?url=https%3A%2F%2Fa.b%2Fhook%3Fk%3D1 ")
                == "https://a.b/hook?k=1")
        #expect(ConnectInput.receiverAddress(fromText: "https://a.b/hook\n") == "https://a.b/hook")
    }
}
#endif

@Suite("Connect links")
struct ConnectLinkTests {
    @Test func linkWithClaimCode() throws {
        let link = URL(string: "minimalsync://connect?url=https%3A%2F%2Fexample.com%2Fhook&code=mc_AAECAwQFBgcICQoLDA0ODw")!
        let target = try #require(ConnectInput.target(fromLink: link))
        #expect(target.address == "https://example.com/hook")
        #expect(target.code?.string == "mc_AAECAwQFBgcICQoLDA0ODw")
        #expect(!target.codeIsMalformed)
        #expect(ConnectInput.target(fromText: "  " + link.absoluteString + "\n") == target)
    }

    @Test func linkWithoutCodeKeepsTheOldFlow() throws {
        let target = try #require(ConnectInput.target(fromLink: URL(string: "minimalsync://connect?url=http%3A%2F%2F192.168.1.20%3A7333%2F")!))
        #expect(target.address == "http://192.168.1.20:7333/" && target.code == nil && !target.codeIsMalformed)
    }

    @Test func damagedCodeIsFlagged() throws {
        let target = try #require(ConnectInput.target(fromLink: URL(string: "minimalsync://connect?url=https%3A%2F%2Fx.dev%2F&code=mc_cut")!))
        #expect(target.code == nil && target.codeIsMalformed)
    }

    @Test func linkInsideACopiedMessage() throws {
        let link = "minimalsync://connect?url=https%3A%2F%2Fexample.com%2Fhook&code=mc_AAECAwQFBgcICQoLDA0ODw"
        let expected = try #require(ConnectInput.target(fromLink: URL(string: link)!))
        for message in ["Open this on your iPhone: \(link)\nKeep it private.",
                        "Connect your iPhone (\(link)).",
                        "<\(link)>",
                        "Link: \(link). Or scan the QR code."] {
            let target = ConnectInput.target(fromText: message)
            #expect(target.address == expected.address, "\(message)")
            #expect(target.code == expected.code, "\(message)")
        }
    }

    @Test func plainAddress() {
        let target = ConnectInput.target(fromText: "https://example.com/hook")
        #expect(target.address == "https://example.com/hook" && target.code == nil)
    }
}
