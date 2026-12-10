import SwiftUI
import MinimalSyncCore

/// Setup until a receiver passes the check, then the status screen.
struct RootView: View {
    @Bindable var app: AppModel

    var body: some View {
        if app.isPaired {
            NavigationStack { StatusView(app: app) }
        } else {
            NavigationStack(path: $app.path) {
                WelcomeView(app: app)
                    .navigationDestination(for: AppModel.Step.self) { step in
                        switch step {
                        case .howItWorks: HowItWorksView(app: app)
                        case .prompt: PromptView(app: app)
                        case .connect: ConnectView(model: app.pairing)
                        case .types: TypesView(app: app)
                        }
                    }
            }
            // The welcome screen is dark; light status bar there only.
            .preferredColorScheme(app.path.isEmpty ? .dark : .light)
        }
    }
}

struct WelcomeView: View {
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer()
            Text("Minimal Sync")
                .font(.host(44, .largeTitle, .light))
                .tracking(-1.5)
                .foregroundStyle(.white)
                .accessibilityAddTraits(.isHeader)
            Text("Sends the Apple Health data you choose to a receiver your own agent builds. Nothing goes anywhere else.")
                .font(.body16)
                .foregroundStyle(.white.opacity(0.78))
                .frame(maxWidth: 320, alignment: .leading)
            Spacer().frame(height: 32)
            Button("Get started") { app.path = [.howItWorks] }
                .buttonStyle(PrimaryButtonStyle(light: true))
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WelcomeGlow().ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// The warm glow behind Welcome, from the design: four blurred ellipses on near-black, fading to black
/// behind the text. Laid out on the design's 375 × 812 frame and scaled to the screen.
struct WelcomeGlow: View {
    var body: some View {
        GeometryReader { proxy in
            let s = proxy.size.width / 375
            ZStack(alignment: .topLeading) {
                Color(hex: 0x120B08)
                blob(0x7A2A10, x: -120, y: 40, w: 420, h: 520, blur: 40, s)
                blob(0xE38A3A, x: 120, y: 90, w: 300, h: 360, blur: 40, s)
                blob(0xF2D6B8, x: 200, y: 40, w: 160, h: 220, blur: 30, s).opacity(0.85)
                blob(0x3A1408, x: -60, y: 300, w: 260, h: 260, blur: 35, s)
                LinearGradient(stops: [.init(color: Color(hex: 0x120A08).opacity(0), location: 0),
                                       .init(color: Color(hex: 0x0D0805).opacity(0.92), location: 0.55),
                                       .init(color: Color(hex: 0x080505), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: max(proxy.size.height - 292 * s, 0))
                    .offset(y: 292 * s)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
        .accessibilityHidden(true)
    }

    private func blob(_ hex: UInt32, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, blur: CGFloat,
                      _ s: CGFloat) -> some View {
        Ellipse().fill(Color(hex: hex))
            .frame(width: w * s, height: h * s)
            .blur(radius: blur * s)
            .offset(x: x * s, y: y * s)
    }
}

/// How it works, in plain words, before the prompt: what happens, and that the data goes only to the user's
/// own receiver.
struct HowItWorksView: View {
    let app: AppModel

    var body: some View {
        Screen {
            Heading(muted: "How it", strong: "works")
            Card(verticalPadding: 8) {
                step("Your agent builds a receiver",
                     "You give your AI agent a prompt. It builds a small server of your own to store your health data.")
                RowLine()
                step("Your phone connects to it",
                     "You open the link your agent sends. Your phone checks that only it can send to the receiver before it sends anything.")
                RowLine()
                step("You choose what to share",
                     "Only the Apple Health types you turn on are sent, and you can change them at any time.")
            }
            Note(text: "Your data goes straight from your phone to your receiver, encrypted. We run no servers and have no accounts, so we never see it.",
                 color: .ink, font: .body16)
        } bottom: {
            Button("Continue") { app.path.append(.prompt) }
                .buttonStyle(PrimaryButtonStyle())
        }
    }

    private func step(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body16).foregroundStyle(Color.ink)
            Text(detail).font(.footnote13).foregroundStyle(Color.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// "Send this to your agent": the setup prompt (spec/setup-prompt.md), the same for every user.
struct PromptView: View {
    @Bindable var app: AppModel
    @State private var copied = false
    private let prompt = SetupPrompt.render(contractURL: SetupPrompt.contractURL)

    var body: some View {
        Screen {
            if let problem = app.problem { Notice(message: problem) }
            Heading(muted: "Send this to", strong: "your agent")
            Note(text: "Your agent builds a receiver for your data, then gives you a link to connect it.", font: .body16)
            Card(verticalPadding: 20) {
                Text(SetupPrompt.reflowed(prompt))
                    .font(.footnote13)
                    .foregroundStyle(Color.ink)
                    .lineLimit(4)
                    .accessibilityLabel("Setup prompt")
            }
        } bottom: {
            // Copy, not Share: sharing to an agent's app doesn't open the chat the user means.
            Button(copied ? "Copied" : "Copy prompt") {
                UIPasteboard.general.string = prompt
                copied = true
            }
            .buttonStyle(PrimaryButtonStyle())
            Button("I have a connect link") { app.goToConnect() }
                .buttonStyle(QuietButtonStyle())
        }
    }
}

struct TypesView: View {
    @Bindable var app: AppModel
    @State private var asking = false

    var body: some View {
        Screen {
            if let problem = app.problem { Notice(message: problem) }
            Heading(muted: "Choose what", strong: "you share")
            TypeToggles(types: $app.types)
            Note(text: "Apple Health asks only about these.")
        } bottom: {
            Button("Continue") {
                asking = true
                Task {
                    await app.finishSetup()
                    asking = false
                }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(app.types.isEmpty || asking)
        }
        .navigationBarBackButtonHidden(asking)
    }
}
