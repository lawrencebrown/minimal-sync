import SwiftUI
import MinimalSyncCore

/// The one screen after setup: last send, counts per type, last error, Sync now, settings.
struct StatusView: View {
    @Bindable var app: AppModel
    @State private var showingSettings = false

    var body: some View {
        Screen {
            if let failure = app.status.lastFailure {
                if app.status.needsRePairing {
                    Notice(message: failure.message, actionTitle: "Re-pair receiver") { showingSettings = true }
                } else {
                    Notice(message: failure.message)
                }
            }
            if let problem = app.problem { Notice(message: problem) }

            TimelineView(.periodic(from: .now, by: 60)) { _ in heading }

            VStack(alignment: .leading, spacing: 8) {
                if let settings = app.settings {
                    Card { ValueRow(label: "Receiver", value: settings.url.host() ?? settings.url.absoluteString) }
                }
                // A locked phone is not an error, so say plainly when data goes.
                Note(text: "Data is sent soon after it's added, once your iPhone is unlocked.")
            }

            VStack(alignment: .leading, spacing: 8) {
                Note(text: "Sent since connecting")
                    .accessibilityAddTraits(.isHeader)
                Card {
                    let shown = DataType.allCases.filter { app.types.contains($0) && DataType.readable.contains($0) }
                    ForEach(Array(shown.enumerated()), id: \.element) { index, type in
                        if index > 0 { RowLine() }
                        ValueRow(label: type.displayName, value: count(for: type))
                    }
                }
            }
        } bottom: {
            Button(app.isSyncing ? "Syncing…" : "Sync now") { Task { await app.sync(.syncNow) } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(app.isSyncing)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Settings")
            }
        }
        .refreshable { await app.sync(.syncNow) }
        .sheet(isPresented: $showingSettings) { SettingsView(app: app) }
        .sheet(isPresented: $app.reconnecting) {
            NavigationStack { ConnectView(model: app.pairing, inSheet: true) }
        }
    }

    @ViewBuilder private var heading: some View {
        if let date = app.status.lastSuccess {
            Heading(muted: "Last synced", strong: Date().timeIntervalSince(date) < 60
                    ? "just now" : date.formatted(.relative(presentation: .named)))
        } else if app.isSyncing {
            Heading(muted: "Sending", strong: "your data…")
        } else {
            Heading(muted: "Last synced", strong: "never")
        }
    }

    private func count(for type: DataType) -> String {
        let sent = app.status.sent[type] ?? 0
        return sent == 0 ? "Not sent yet" : sent.formatted()
    }
}

struct SettingsView: View {
    @Bindable var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var types: Set<DataType> = []
    @State private var confirmRePair = false
    @State private var confirmReset = false

    var body: some View {
        NavigationStack {
            Screen {
                Text("Settings").font(.title).foregroundStyle(Color.ink).padding(.horizontal, 8)
                    .accessibilityAddTraits(.isHeader)
                if let problem = app.problem { Notice(message: problem) }

                VStack(alignment: .leading, spacing: 8) {
                    Note(text: "Data types").accessibilityAddTraits(.isHeader)
                    TypeToggles(types: $types)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Card { ActionRow(title: "Re-pair receiver") { confirmRePair = true } }
                        .confirmationDialog("Make a new secret?", isPresented: $confirmRePair, titleVisibility: .visible) {
                            Button("Re-pair", role: .destructive) {
                                dismiss()
                                Task { await app.rePair() }
                            }
                        } message: {
                            Text("Syncing stops until you connect a new receiver.")
                        }
                    Note(text: "Makes a new secret, to connect a new receiver. This receiver stops accepting data.")
                }

                VStack(alignment: .leading, spacing: 8) {
                    Card { ActionRow(title: "Reset") { confirmReset = true } }
                        .confirmationDialog("Reset Minimal Sync?", isPresented: $confirmReset, titleVisibility: .visible) {
                            Button("Reset", role: .destructive) {
                                dismiss()
                                Task { await app.reset() }
                            }
                        } message: {
                            Text("This can't be undone. Data already sent stays on your receiver.")
                        }
                    Note(text: "Removes the secret, the receiver address and the sync history from this phone. Data already sent stays on your receiver.")
                }
            } bottom: {
                Button("Done") {
                    Task {
                        await app.saveTypes(types)
                        if app.problem == nil { dismiss() }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(types.isEmpty)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Close")
                }
            }
        }
        .onAppear { types = app.types }
    }
}
