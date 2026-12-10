import SwiftUI
import MinimalSyncCore

/// Connecting a receiver: paste, scan or open a link, then the two-ping check.
/// In setup it comes after the prompt hand-off, and data types come after it.
/// A link opened while paired shows it in a sheet, which saves the new receiver with the saved types.
@MainActor @Observable
final class PairingModel {
    /// Typing a different address forgets the claim code that came with a link.
    var address = "" { didSet { if address != oldValue { claimCode = nil } } }
    /// From a `minimalsync://connect?url=…&code=…` link.
    private var claimCode: ClaimCode?
    var problem: String?
    var isChecking = false
    var result: PairingResult?
    /// The receiver being checked, shown under the heading.
    private(set) var checkingHost: String?
    /// The steps while the check runs, then their results.
    private(set) var steps: [PairingStep] = []
    var syncLine: String?
    /// The check passed and the receiver is saved.
    var paired = false
    /// In setup: the check passed; the receiver is saved once data types are chosen.
    private(set) var checked: (url: URL, device: String)?
    /// Save as soon as the check passes (the sheet), or wait for the data types (setup).
    private var saveOnPass = true
    /// The saved types, for a link opened while paired.
    private var types: Set<DataType> = [.bodyMass]
    var onPaired: (() -> Void)?
    /// In setup, after the check passes: go on to the data types.
    var onChecked: (() -> Void)?

    func prepare(types: Set<DataType>, saveOnPass: Bool) {
        self.types = types
        self.saveOnPass = saveOnPass
        if !isChecking { reset() }
    }

    func reset() {
        problem = nil
        result = nil
        steps = []
        syncLine = nil
        paired = false
        checked = nil
    }

    /// Setup's last step: saves the checked receiver with the chosen types and forgets the anchors,
    /// so the whole history goes.
    func saveChecked(types: Set<DataType>) throws {
        guard let checked else { return }
        try SyncSettings(url: checked.url, types: types, device: checked.device).save()
        AnchorStore().reset()
        SyncStatus.clear()
        reset()
        address = ""
        onPaired?()
    }

    /// Leaves the connect screen for the status screen.
    func finish() {
        reset()
        address = ""
        onPaired?()
    }

    var localHTTPWarning: Bool {
        if case .success(let r) = ReceiverURL.validate(address) { return r.isLocalHTTP }
        return false
    }

    /// The first failure, shown at the top of the screen.
    var failure: String? {
        if let problem { return problem }
        for step in result?.steps ?? [] { if case .failed(let message) = step.status { return message } }
        return nil
    }

    func open(_ url: URL) {
        guard let target = ConnectInput.target(fromLink: url) else { return }
        if use(target) { Task { await connect() } }
    }

    func useScanned(_ text: String) {
        if use(ConnectInput.target(fromText: text)) { Task { await connect() } }
    }

    /// A pasted connect link with a claim code connects at once, like an opened link: copy on a Mac, paste on the
    /// phone through Universal Clipboard. A pasted address only fills the field.
    func usePasted(_ text: String) {
        let target = ConnectInput.target(fromText: text)
        if use(target), target.code != nil { Task { await connect() } }
    }

    /// Takes the address and claim code. False when the link's code is damaged.
    private func use(_ target: ConnectTarget) -> Bool {
        address = target.address
        claimCode = target.code
        if target.codeIsMalformed {
            reset()
            problem = "The link's claim code looks cut off. Copy the whole link from your agent again."
            return false
        }
        return true
    }

    func connect() async {
        guard !isChecking else { return }
        reset()
        let receiver: ReceiverURL
        // A whole link typed or pasted straight into the field still brings its code.
        let typed = ConnectInput.target(fromText: address)
        let code = typed.code ?? claimCode
        switch ReceiverURL.validate(typed.address) {
        case .failure(let p): problem = p.message; return
        case .success(let r): receiver = r
        }
        checkingHost = receiver.url.host() ?? receiver.url.absoluteString
        steps = PairingResult(claiming: code != nil).steps
        isChecking = true
        defer { isChecking = false }

        let device = SyncSettings.load()?.device ?? Payload.newDeviceID()
        do {
            let secret = try SecretStore().loadOrCreate()
            let check = await PairingCheck.run(url: receiver.url, secret: secret, claim: code, device: device,
                                               transport: URLSessionTransport(), appVersion: AppInfo.version)
            result = check
            steps = check.steps
            guard check.passed else { return }
            guard saveOnPass else {
                checked = (receiver.url, device)
                return
            }
            // A new receiver gets the whole history.
            try SyncSettings(url: receiver.url, types: types, device: device).save()
            AnchorStore().reset()
            SyncStatus.clear()
            paired = true
            await AppSync.shared.reset()
            syncLine = "Sending your data…"
            let report = await AppSync.shared.syncIfPaired(.pairing)
            syncLine = report.map(Self.describe) ?? nil
        } catch {
            problem = "Couldn't read this phone's secret: \(error.localizedDescription)"
        }
    }

    static func describe(_ report: SyncReport) -> String {
        let sent = report.sent.values.reduce(0, +)
        switch report.failure {
        case nil: return sent == 1 ? "Sent 1 sample." : "Sent \(sent) samples."
        case .some(let failure): return "Sent \(sent) samples, then stopped: \(failure)."
        }
    }
}

struct ConnectView: View {
    @Bindable var model: PairingModel
    @State private var scanning = false
    /// True in the sheet opened from the status screen.
    var inSheet = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Screen {
            if model.steps.isEmpty { entry } else { check }
        } bottom: {
            bottomButton
        }
        .navigationBarBackButtonHidden(model.isChecking)
        .toolbar {
            if inSheet {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
        }
        .sheet(isPresented: $scanning) {
            ScanSheet { text in
                scanning = false
                model.useScanned(text)
            }
        }
    }

    /// Before a check: the address field, Paste and Scan QR code.
    @ViewBuilder private var entry: some View {
        if let problem = model.problem { Notice(message: problem) }
        Heading(muted: "Connect", strong: "your receiver")
        Note(text: "Open the link your agent sent, or paste it here.", font: .body16)
        Card(verticalPadding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                TextField("https://…", text: $model.address)
                    .font(.body16)
                    .foregroundStyle(Color.ink)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .onSubmit { Task { await model.connect() } }
                    .padding(.horizontal, 16)
                    .frame(minHeight: 54)
                    .background(Color.page, in: RoundedRectangle(cornerRadius: 16))
                    .accessibilityLabel("Receiver address")
                HStack(spacing: 8) {
                    PasteButton(payloadType: String.self) { strings in
                        if let text = strings.first { model.usePasted(text) }
                    }
                    .labelStyle(.titleOnly)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(Color.ink)   // iOS greys out a paste button whose colours don't contrast
                    if QRScannerView.isAvailable {
                        Button("Scan QR code") { scanning = true }
                            .buttonStyle(SoftButtonStyle())
                    }
                }
            }
        }
        if model.localHTTPWarning {
            Note(text: ReceiverURL.localHTTPWarning, color: .ink)
        }
    }

    /// During and after a check: the steps and their results. A failure replaces the heading.
    @ViewBuilder private var check: some View {
        if let failure = model.failure {
            Notice(message: failure)
        } else {
            Heading(muted: model.isChecking ? "Checking" : "Receiver",
                    strong: model.isChecking ? "the receiver" : "connected")
            if let host = model.checkingHost { Note(text: host, font: .body16) }
        }
        Card(verticalPadding: 8) {
            ForEach(model.steps, id: \.title) { step in
                CheckStepRow(step: step, running: model.isChecking)
            }
        }
        if let line = model.syncLine {
            Note(text: line, color: .ink, font: .body16)
        }
    }

    @ViewBuilder private var bottomButton: some View {
        Group {
            if model.paired {
                Button("Done") {
                    model.finish()
                    if inSheet { dismiss() }
                }
            } else if model.checked != nil {
                Button("Continue") { model.onChecked?() }
            } else if model.result != nil {
                Button("Try again") { Task { await model.connect() } }
            } else {
                Button(model.isChecking ? "Checking…" : "Connect") {
                    Task { await model.connect() }
                }
                .disabled(model.isChecking || model.address.isEmpty)
            }
        }
        .buttonStyle(PrimaryButtonStyle())
    }
}

/// The QR scanner in a sheet, with a close button and one line on what to scan.
struct ScanSheet: View {
    let onScan: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            QRScannerView(onScan: onScan).ignoresSafeArea()
            VStack {
                HStack {
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.system(size: 17)).foregroundStyle(Color.ink)
                            .frame(width: 44, height: 44)
                            .background(Color.white, in: Circle())
                    }
                    .accessibilityLabel("Close")
                }
                Spacer()
                Text("Scan the code your agent shows on your computer.")
                    .font(.body16).foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(.horizontal, 48).padding(.bottom, 48)
            }
            .padding(16)
        }
        .background(Color.black)
    }
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
}
