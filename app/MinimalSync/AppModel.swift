import SwiftUI
import MinimalSyncCore

/// App state: the setup flow until a receiver passes the check and types are chosen, then the status screen.
/// Setup order: welcome, how it works, prompt, connect, data types. Every request is encrypted.
@MainActor @Observable
final class AppModel {
    enum Step: Hashable { case howItWorks, prompt, connect, types }

    /// Setup navigation. Empty means the welcome screen.
    var path: [Step] = []
    /// What the user picks during setup; the saved settings once paired.
    var types: Set<DataType> = [.bodyMass]
    private(set) var settings: SyncSettings?
    private(set) var status = SyncStatus()
    private(set) var isSyncing = false
    /// A problem outside syncing (Health permission, Keychain), shown at the top.
    var problem: String?
    /// A connect link opened while paired: check that receiver in a sheet.
    var reconnecting = false
    let pairing = PairingModel()

    var isPaired: Bool { settings != nil }

    init() {
        reload()
        pairing.onPaired = { [weak self] in
            self?.reload()
            BackgroundSync.shared.update()
        }
        pairing.onChecked = { [weak self] in self?.path.append(.types) }
        // Background runs record their status elsewhere; show them if this screen is open (073.2).
        // Only the status: reloading the settings here would leave pairing before its last step.
        NotificationCenter.default.addObserver(forName: AppSync.statusChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.status = SyncStatus.load() }
        }
    }

    func reload() {
        settings = SyncSettings.load()
        status = SyncStatus.load()
        if let settings {
            types = settings.types
        }
    }

    // MARK: Setup

    /// After the check passed: asks Health about the chosen types, saves the receiver, then sends the history
    /// from the status screen.
    func finishSetup() async {
        problem = nil
        do {
            try await HealthReader().requestAuthorization(for: types)
            try pairing.saveChecked(types: types)
        } catch {
            problem = "Couldn't save the receiver: \(error.localizedDescription)"
            return
        }
        path = []
        await AppSync.shared.reset()
        await sync(.pairing)
    }

    /// minimalsync://connect?url=… from anywhere in the app.
    func open(_ url: URL) {
        guard ConnectInput.receiverAddress(fromLink: url) != nil else { return }
        if isPaired {
            pairing.prepare(types: types, saveOnPass: true)
            reconnecting = true
        } else {
            pairing.prepare(types: types, saveOnPass: false)
            if path.last != .connect { path = [.prompt, .connect] }
        }
        pairing.open(url)
    }

    func goToConnect() {
        pairing.prepare(types: types, saveOnPass: false)
        path.append(.connect)
    }

    // MARK: Status

    func sync(_ trigger: SyncTrigger) async {
        guard isPaired, !isSyncing else { return }
        isSyncing = true
        await AppSync.shared.syncIfPaired(trigger)
        isSyncing = false
        reload()
    }

    /// Saves new types and asks Health for any it hasn't been asked about. New types start from all history.
    func saveTypes(_ newTypes: Set<DataType>) async {
        guard var settings, newTypes != settings.types, !newTypes.isEmpty else { return }
        problem = nil
        do {
            try await HealthReader().requestAuthorization(for: newTypes)
            settings.types = newTypes
            try settings.save()
            reload()
            BackgroundSync.shared.update()
        } catch {
            problem = "Couldn't save the data types: \(error.localizedDescription)"
        }
    }

    /// A new secret, for a new receiver: setup starts again at the prompt. A receiver already claimed answers
    /// the new secret with 409.
    func rePair() async {
        do {
            _ = try SecretStore().rotate()
        } catch {
            problem = "Couldn't make a new secret: \(error.localizedDescription)"
            return
        }
        await AppSync.shared.reset()
        SyncSettings.clear()
        SyncStatus.clear()
        reload()
        BackgroundSync.shared.update()
        path = [.prompt]
    }

    /// Forgets everything on this phone: secret, receiver, anchors and status.
    func reset() async {
        try? SecretStore().delete()
        await AppSync.shared.reset()
        SyncSettings.clear()
        SyncStatus.clear()
        AnchorStore().reset()
        BackgroundSync.shared.update()
        types = [.bodyMass]
        problem = nil
        reload()
        path = []
    }
}
