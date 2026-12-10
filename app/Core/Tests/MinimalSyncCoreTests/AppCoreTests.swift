import Foundation
import Security
import Testing
@testable import MinimalSyncCore

/// The ```text blocks of spec/setup-prompt.md: [template, filled-in example].
private let promptBlocks: [String] = {
    let doc = try! String(contentsOf: specFile("setup-prompt.md"), encoding: .utf8)
    return doc.components(separatedBy: "```text\n").dropFirst().map { $0.components(separatedBy: "\n```")[0] }
}()

@Suite("Setup prompt")
struct SetupPromptTests {
    @Test func templateMatchesTheSpec() {
        #expect(promptBlocks.count == 2)
        #expect(SetupPrompt.template == promptBlocks[0])
    }

    @Test func rendersTheSpecExample() throws {
        let text = SetupPrompt.render(contractURL: "https://example.com/minimal-sync/spec/RECEIVER.md")
        #expect(text == promptBlocks[1])
        #expect(!text.contains("{{"))
        #expect(!text.contains("ms_"), "the prompt never carries a secret (decisions J1)")
        #expect(!text.contains("Mode:"), "no mode in the prompt (decisions J3)")
    }
}

@Suite("Data types")
struct DataTypeTests {
    @Test func tableOrderAndUnits() {
        #expect(DataType.allCases.map(\.rawValue) == ["bodyMass", "bodyFatPercentage", "leanBodyMass", "steps",
                                                      "restingHeartRate", "heartRateVariability", "sleep", "workout"])
        #expect(DataType.allCases.map(\.unit) == ["kg", "%", "kg", "count", "bpm", "ms", "s", "s"])
    }
}

/// False where the test process has no keychain entitlement (errSecMissingEntitlement), such as the
/// bare xctest runner in app/scripts/test-core-ios.sh. The app itself is signed with one.
private let keychainAvailable: Bool = {
    let probe = SecretStore(service: "com.example.minimalsync.tests", account: "probe")
    defer { try? probe.delete() }
    do { try probe.save(Secret.generate()); return true }
    catch SecretStore.Failure.keychain(errSecMissingEntitlement) { return false }
    catch { return true }   // any other failure: run the test and let it report
}()

@Suite("Keychain", .serialized, .enabled(if: keychainAvailable, "this test runner has no keychain entitlement"))
struct SecretStoreTests {
    let store = SecretStore(service: "com.example.minimalsync.tests", account: UUID().uuidString)

    @Test func storesLoadsRotatesAndDeletes() throws {
        defer { try? store.delete() }
        #expect(try store.load() == nil)
        let first = try store.loadOrCreate()
        #expect(try store.load() == first)
        #expect(try store.loadOrCreate() == first)          // second launch keeps it
        let second = try store.rotate()
        #expect(second != first)
        #expect(try store.load() == second)
        try store.delete()
        #expect(try store.load() == nil)
        try store.delete()                                  // deleting nothing is fine
    }
}

@Suite("Setup prompt on screen")
struct PromptReflowTests {
    @Test func joinsWrappedLinesButKeepsStandaloneLines() throws {
        let text = SetupPrompt.reflowed(SetupPrompt.render(contractURL: "https://example.com/RECEIVER.md"))
        let lines = text.components(separatedBy: "\n")
        #expect(lines.contains(#"Please build and deploy a small HTTPS endpoint (a "receiver") that follows the Minimal Sync receiver contract:"#))
        #expect(lines.contains("https://example.com/RECEIVER.md"))
        #expect(lines.contains("I'll choose which data types to send on my phone after I connect, and I may turn on more later, so store every type in the contract."))
        #expect(lines.contains("minimalsync://connect?url=<receiver URL>&code=<claim code>"))
        #expect(lines.contains(#"If you can show images, put a QR code of the same link under it, with the line "On a computer? Scan this with your iPhone camera.""#))
        #expect(lines.contains("When I tell you I've connected, check the receiver and tell me how many samples it has stored for each type. Never show me the readings."))
        #expect(lines.contains("When I open the link, my phone claims the receiver with the code, then checks it: first a ping with a wrong signature, which must be rejected, then a real ping whose challenge must be echoed back. Only then does it send my data."))
        // Same words, only the line breaks differ.
        let words = { (s: String) in s.split(whereSeparator: \.isWhitespace) }
        #expect(words(text) == words(SetupPrompt.render(contractURL: "https://example.com/RECEIVER.md")))
    }
}
