import SwiftUI
import MinimalSyncCore

/// Colours, type and components from app/DESIGN.md (the Figma design, "Route A"). Light appearance only.
extension Color {
    static let page = Color(hex: 0xF3F1ED)          // screen background
    static let surface = Color.white                 // cards
    static let ink = Color(hex: 0x161513)            // primary text, 16.6:1 on page
    static let inkSecondary = Color(hex: 0x6B665F)   // secondary text, 5.0:1 on page
    static let inkMuted = Color(hex: 0x8F8A83)       // first line of a heading only (large text, 3:1)
    static let line = Color(hex: 0xE4DFD8)           // separators and the notice border
    static let controlOff = Color(hex: 0xDCD7CF)     // disabled button, empty check circle
    static let amber = Color(hex: 0xD9772B)          // failures only: the notice dot and a failed check

    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Host Grotesk (bundled, SIL OFL), scaled with Dynamic Type. Light for headings, medium for buttons,
/// regular for everything else.
extension Font {
    static let display = host(34, .largeTitle, .light)     // two-line screen headings
    static let title = host(24, .title2, .light)           // sheet titles
    static let body16 = host(16, .body)
    static let label = host(15, .subheadline, .medium)     // small buttons in a card
    static let button = host(16, .body, .medium)
    static let footnote13 = host(13, .footnote)

    static func host(_ size: CGFloat, _ style: Font.TextStyle, _ weight: Font.Weight = .regular) -> Font {
        .custom("Host Grotesk", size: size, relativeTo: style).weight(weight)
    }
}

// MARK: Layout

/// A setup or status screen: page background, content in one column with 16 pt margins,
/// and the one primary button pinned at the bottom.
struct Screen<Content: View, Bottom: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var bottom: Bottom

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.page)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) { bottom }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 8)
                .background(Color.page)
        }
        .toolbarTitleDisplayMode(.inline)
        .tint(Color.ink)
    }
}

extension Screen where Bottom == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
        self.bottom = EmptyView()
    }
}

/// Two-tone heading: the context in muted grey, the point in ink.
struct Heading: View {
    let muted: String
    let strong: String

    var body: some View {
        VStack(alignment: .leading, spacing: -6) {   // 38 pt lines, as in the design
            Text(muted).foregroundStyle(Color.inkMuted)
            Text(strong).foregroundStyle(Color.ink)
        }
        .font(.display)
        .tracking(-1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .padding(.horizontal, 8)
    }
}

/// Text under or between cards, lined up with the heading.
struct Note: View {
    let text: String
    var color: Color = .inkSecondary
    var font: Font = .footnote13

    var body: some View {
        Text(text).font(font).foregroundStyle(color).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A white card. Rows inside it are separated by thin lines.
struct Card<Content: View>: View {
    var verticalPadding: CGFloat = 4
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.horizontal, 20)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 24))
    }
}

/// The separator between two rows of a card.
struct RowLine: View {
    var body: some View { Rectangle().fill(Color.line).frame(height: 1) }
}

/// Label on the left, value on the right; at large text sizes the value goes under the label.
struct ValueRow: View {
    let label: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(label).foregroundStyle(Color.inkSecondary).fixedSize()
                Spacer(minLength: 0)
                Text(value).foregroundStyle(Color.ink).monospacedDigit().fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label).foregroundStyle(Color.inkSecondary)
                Text(value).foregroundStyle(Color.ink).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.body16)
        .padding(.vertical, 14)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

/// A plain action row inside a card.
struct ActionRow: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(.body16).foregroundStyle(Color.ink)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A problem at the top of the screen: ink text with a small amber dot (DESIGN.md, What stands out).
struct Notice: View {
    let message: String
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle().fill(Color.amber).frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(.body16).foregroundStyle(Color.ink)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle, let action {
                    Button(actionTitle, action: action)
                        .font(.label).foregroundStyle(Color.ink)
                        .frame(minHeight: 44, alignment: .leading)
                        .padding(.bottom, -12)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 16)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.line))
    }
}

// MARK: Buttons

/// The one primary button per screen: ink pill, 54 pt tall. `light` is the white one on the dark welcome.
struct PrimaryButtonStyle: ButtonStyle {
    var light = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.button)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(isEnabled ? (light ? Color.ink : Color.white) : Color.inkSecondary)
            .background(isEnabled ? (light ? Color.white : Color.ink) : Color.controlOff, in: Capsule())
            .opacity(configuration.isPressed ? 0.75 : 1)
            .contentShape(Capsule())
    }
}

/// The plain button: ink text, no fill. Used under the primary button.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.button)
            .foregroundStyle(Color.ink)
            .frame(maxWidth: .infinity, minHeight: 54)
            .opacity(configuration.isPressed ? 0.5 : 1)
            .contentShape(Rectangle())
    }
}

/// A small button inside a card (Scan QR code): page-coloured pill, 44 pt tall.
struct SoftButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.label)
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 16)
            .frame(minHeight: 44)
            .background(Color.page, in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

// MARK: Pairing check

/// One step of the pairing check: a filled check, an amber cross, or an empty circle.
struct CheckStepRow: View {
    let step: PairingStep
    /// True while the check runs: steps not run yet show no result.
    var running = false

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            icon.frame(width: 22, height: 22).padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.title).font(.body16).foregroundStyle(done ? Color.ink : Color.inkSecondary)
                if !running {
                    Text(detail).font(.footnote13).foregroundStyle(Color.inkSecondary)
                }
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var done: Bool { step.status != .notRun }

    @ViewBuilder private var icon: some View {
        switch step.status {
        case .passed:
            Image(systemName: "checkmark.circle.fill").resizable().foregroundStyle(Color.ink)
        case .failed:
            Image(systemName: "xmark.circle.fill").resizable().foregroundStyle(.white, Color.amber)
        case .notRun:
            Circle().strokeBorder(Color.controlOff, lineWidth: 2)
        }
    }

    private var detail: String {
        switch step.status {
        case .passed: "Passed"
        case .failed: "Failed"
        case .notRun: "Not run"
        }
    }
}

/// The toggles for the data types the app can read. Workouts stay hidden until they can be read.
struct TypeToggles: View {
    @Binding var types: Set<DataType>

    var body: some View {
        Card {
            let shown = DataType.allCases.filter(DataType.readable.contains)
            ForEach(Array(shown.enumerated()), id: \.element) { index, type in
                if index > 0 { RowLine() }
                Toggle(isOn: Binding(
                    get: { types.contains(type) },
                    set: { on in if on { types.insert(type) } else { types.remove(type) } }
                )) {
                    Text(type.displayName).font(.body16).foregroundStyle(Color.ink)
                }
                .tint(Color.ink)
                .padding(.vertical, 12)
                .frame(minHeight: 52)
            }
        }
    }
}
