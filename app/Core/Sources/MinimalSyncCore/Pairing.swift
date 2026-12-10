#if canImport(HealthKit)
import Foundation
import Network

/// Connecting a receiver: reading what the user gives us (link, QR code or pasted URL),
/// checking the URL, the claim and the two-ping check (spec/RECEIVER.md section 5).

public enum ReceiverURLProblem: Error, Equatable, Sendable {
    case notAURL
    case unsupportedScheme(String)
    case plainHTTPNotLocal(host: String)
    case containsCredentials
    case containsFragment

    public var message: String {
        switch self {
        case .notAURL: "That isn't a web address."
        case .unsupportedScheme(let scheme): "Use an https address, not \(scheme)."
        case .plainHTTPNotLocal(let host): "\(host) isn't on your own network, so it needs https."
        case .containsCredentials: "Remove the user name and password from the address."
        case .containsFragment: "Remove the part after # from the address."
        }
    }
}

public struct ReceiverURL: Equatable, Sendable {
    public let url: URL
    /// Plain http to a local address: allowed, with a warning.
    public let isLocalHTTP: Bool

    public static let localHTTPWarning = "This address uses plain http. Use it only on your own network."

    /// Checks a receiver address. https anywhere; http only for localhost, *.local and private IPs.
    public static func validate(_ text: String) -> Result<ReceiverURL, ReceiverURLProblem> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let comps = URLComponents(string: trimmed), let scheme = comps.scheme?.lowercased(),
              let host = comps.host, !host.isEmpty, let url = comps.url else { return .failure(.notAURL) }
        guard comps.user == nil, comps.password == nil else { return .failure(.containsCredentials) }
        guard comps.fragment == nil else { return .failure(.containsFragment) }
        switch scheme {
        case "https": return .success(ReceiverURL(url: url, isLocalHTTP: false))
        case "http":
            guard isLocal(host: host) else { return .failure(.plainHTTPNotLocal(host: host)) }
            return .success(ReceiverURL(url: url, isLocalHTTP: true))
        default: return .failure(.unsupportedScheme(scheme))
        }
    }

    /// localhost, *.local, loopback, and private ranges: 10/8, 172.16/12, 192.168/16, fe80::/10, fc00::/7.
    static func isLocal(host rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return true }
        if let v4 = IPv4Address(host) {
            let b = [UInt8](v4.rawValue)
            return b[0] == 10 || b[0] == 127 || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168)
        }
        if let v6 = IPv6Address(host) {
            let b = [UInt8](v6.rawValue)
            return v6 == .loopback || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80) || (b[0] & 0xfe) == 0xfc
        }
        return false
    }
}

/// A receiver's one-time claim code: `mc_` + base64url of 16 bytes.
public struct ClaimCode: Equatable, Sendable {
    public let string: String
    public init?(_ string: String) {
        guard string.wholeMatch(of: /mc_[A-Za-z0-9_-]{22}/) != nil else { return nil }
        self.string = string
    }
}

/// What a link, QR code or pasted text points at: the receiver address, and its claim code if the link has one.
public struct ConnectTarget: Equatable, Sendable {
    public let address: String
    public let code: ClaimCode?
    /// The link had a `code` that isn't a claim code: say so rather than connect without claiming.
    public let codeIsMalformed: Bool
}

public enum ConnectInput {
    /// The receiver address and claim code in a `minimalsync://connect?url=…&code=…` link, or nil if it isn't one.
    public static func target(fromLink url: URL) -> ConnectTarget? {
        guard url.scheme?.lowercased() == "minimalsync", url.host()?.lowercased() == "connect",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let address = comps.queryItems?.first(where: { $0.name == "url" })?.value else { return nil }
        let rawCode = comps.queryItems?.first { $0.name == "code" }?.value
        let code = rawCode.flatMap(ClaimCode.init)
        return ConnectTarget(address: address, code: code, codeIsMalformed: rawCode != nil && code == nil)
    }

    /// What the user pasted or scanned: a connect link or the receiver address itself.
    public static func target(fromText text: String) -> ConnectTarget {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let target = target(fromLink: url) { return target }
        // A whole chat message copied with the link in it: take the link.
        if let start = trimmed.range(of: "minimalsync://connect") {
            var link = String(trimmed[start.lowerBound...].prefix { !$0.isWhitespace && !"<>\"'()[]".contains($0) })
            while let last = link.last, ".,;:!?".contains(last) { link.removeLast() }   // end of the sentence
            if let url = URL(string: link), let target = target(fromLink: url) { return target }
        }
        return ConnectTarget(address: trimmed, code: nil, codeIsMalformed: false)
    }

    /// The receiver address in a `minimalsync://connect?url=…` link, or nil if it isn't one.
    public static func receiverAddress(fromLink url: URL) -> String? { target(fromLink: url)?.address }

    /// What the user pasted or scanned: a connect link or the receiver address itself.
    public static func receiverAddress(fromText text: String) -> String { target(fromText: text).address }
}

/// One step of the pairing check, with a result the app shows as it is.
public struct PairingStep: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case passed, failed(String), notRun }
    public let title: String
    public var status: Status
}

public struct PairingResult: Equatable, Sendable {
    /// Only when the link had a claim code.
    public var takesSecret: PairingStep?
    public var rejectsWrongSignature = PairingStep(title: "Rejects a wrong signature", status: .notRun)
    public var answersSignedPing = PairingStep(title: "Answers a signed ping", status: .notRun)
    public var steps: [PairingStep] { (takesSecret.map { [$0] } ?? []) + [rejectsWrongSignature, answersSignedPing] }
    public var passed: Bool { steps.allSatisfy { $0.status == .passed } }

    /// The steps a check will run, none run yet: shown while it runs.
    public init(claiming: Bool = false) {
        if claiming { takesSecret = PairingStep(title: Self.claimTitle, status: .notRun) }
    }
    static let claimTitle = "Takes this phone's secret"
}

public enum PairingCheck {
    /// With a claim code, first claims the receiver with `secret`; then runs both ping checks.
    /// Each step only runs if the one before passed.
    public static func run(url: URL, secret: Secret, claim code: ClaimCode? = nil, device: String,
                           transport: HTTPTransport, appVersion: String, tz: String = TimeZone.current.identifier,
                           now: @Sendable () -> Date = { Date() }) async -> PairingResult {
        var result = PairingResult()
        let keys = Keys(secret: secret)

        // 0. The claim: give the receiver this phone's secret.
        if let code {
            var step = PairingStep(title: PairingResult.claimTitle, status: .notRun)
            do {
                let request = RequestBuilder.claim(code: code, secret: secret, appVersion: appVersion, now: now())
                step.status = claimStatus(try await transport.send(request.urlRequest(to: url)).status)
            } catch {
                step.status = .failed(unreachableMessage(error))
            }
            result.takesSecret = step
            guard step.status == .passed else { return result }
        }

        // 1. A ping signed with a random key. Any 2xx means the receiver does not check signatures.
        do {
            let ping = Payload.ping(device: device, tz: tz, now: now())
            let signed = try RequestBuilder.build(ping, keys: keys, appVersion: appVersion, now: now())
            var request = signed.urlRequest(to: url)
            let wrongKey = Keys(secret: Secret.generate()).sign
            let ts = Int(signed.headers["webhook-timestamp"]!)!
            request.setValue(Webhook.signature(key: wrongKey, id: signed.webhookID, timestamp: ts, body: signed.body),
                             forHTTPHeaderField: "webhook-signature")
            let answer = try await transport.send(request)
            switch answer.status {
            case 200..<300:
                result.rejectsWrongSignature.status = .failed(
                    "The receiver accepted a request with a wrong signature. It must check the signature of every request, pings included, before doing anything else.")
                return result
            case 300..<400:
                result.rejectsWrongSignature.status = .failed(redirectMessage(answer.status))
                return result
            default:
                result.rejectsWrongSignature.status = .passed
            }
        } catch {
            result.rejectsWrongSignature.status = .failed(unreachableMessage(error))
            return result
        }

        // 2. A correct ping. The receiver must answer 2xx and echo the challenge.
        do {
            let ping = Payload.ping(device: device, tz: tz, now: now())
            let request = try RequestBuilder.build(ping, keys: keys, appVersion: appVersion, now: now())
            let answer = try await transport.send(request.urlRequest(to: url))
            result.answersSignedPing.status = check(answer, challenge: ping.challenge!, claimed: code != nil)
        } catch {
            result.answersSignedPing.status = .failed(unreachableMessage(error))
        }
        return result
    }

    /// Failures say what to ask the agent, since the fix happens there.
    static func check(_ answer: HTTPResult, challenge: String, claimed: Bool = false) -> PairingStep.Status {
        switch answer.status {
        case 200..<300:
            struct Echo: Decodable { let challenge: String }
            guard let echo = try? JSONDecoder().decode(Echo.self, from: answer.body) else {
                return .failed(#"The receiver answered, but not with {"challenge": "…"}. It must send back the ping's challenge as JSON."#)
            }
            return echo.challenge == challenge ? .passed
                : .failed("The receiver sent back a different challenge from the one in the ping.")
        case 401, 403:
            return .failed("The receiver didn't accept this phone's signature (\(answer.status)). Has your agent finished setting it up? "
                + (claimed ? "If it has, ask it to check the receiver uses the secret this phone just sent."
                           : "If it has, ask it to check the receiver uses the secret from this phone."))
        case 404:
            return .failed(notFoundMessage)
        case 400:
            return .failed("The receiver couldn't read the ping (400). Check that it decrypts the body.")
        case 300..<400:
            return .failed(redirectMessage(answer.status))
        default:
            return .failed("The receiver answered \(answer.status) to the ping.")
        }
    }

    static func claimStatus(_ status: Int) -> PairingStep.Status {
        switch status {
        case 200..<300: .passed
        case 403: .failed("The receiver didn't accept the claim code (403). Ask your agent for a new connect link.")
        case 409: .failed("This receiver already has a secret from another phone, or one set by hand (409). Ask your agent to reset its claim and send a new link.")
        case 401: .failed("The receiver rejected the claim's signature (401). Ask your agent to check a claim with the secret inside it, as the contract describes.")
        case 400: .failed("The receiver couldn't read the claim (400).")
        case 404: .failed(notFoundMessage)
        case 300..<400: .failed(redirectMessage(status))
        default: .failed("The receiver answered \(status) to the claim.")
        }
    }

    static let notFoundMessage = "Nothing answered at this address (404). Has your agent finished deploying the receiver?"

    static func redirectMessage(_ status: Int) -> String {
        "The receiver answered with a redirect (\(status)). Use the exact address it answers on; check the trailing slash."
    }

    static func unreachableMessage(_ error: Error) -> String {
        "Couldn't reach the receiver: \(error.localizedDescription)"
    }
}
#endif
