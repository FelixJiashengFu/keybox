import KeyBoxCore
import SwiftUI

extension Color {
    init(hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

let monoFont = Font.system(.body, design: .monospaced)

/// Capsule buttons for macOS 13-15 and for reduced transparency. The system's bordered styles ignore
/// `buttonBorderShape(.capsule)` there and draw rounded rectangles. They also drop the accent colour in
/// inactive windows, which would hide which filter is on.
struct CapsuleButtonStyle: ButtonStyle {
    var prominent: Bool
    /// Icon-only buttons are circles, not short ovals.
    var round = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, prominent: prominent, round: round)
    }

    private struct Face: View {
        let configuration: Configuration
        let prominent: Bool
        let round: Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.controlSize) private var size
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        private var small: Bool { size == .small || size == .mini }
        private var font: Font { (small ? Font.caption : Font.body).weight(prominent ? .semibold : .regular) }
        private var height: CGFloat { small ? 24 : size == .regular ? 30 : 36 }

        var body: some View {
            let shape = Capsule()
            configuration.label
                .font(font)
                .lineLimit(1)
                .padding(.horizontal, round ? 0 : height / 2)
                .frame(width: round ? height : nil)
                .frame(height: height)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background {
                    if prominent {
                        shape.fill(Color.accentColor)
                            .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.24), .clear], startPoint: .top, endPoint: .center)))
                            .shadow(color: Color.accentColor.opacity(enabled ? 0.32 : 0), radius: 5, y: 2)
                    } else {
                        shape.fill(Color(nsColor: .controlColor))
                            .shadow(color: .black.opacity(enabled ? 0.08 : 0), radius: 3, y: 1)
                    }
                }
                .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.08 : 0)))
                .overlay(shape.strokeBorder(prominent ? Color.white.opacity(0.28) : Color(nsColor: .separatorColor), lineWidth: 1))
                .contentShape(shape)
                .contentShape(.focusEffect, shape)
                .opacity(enabled ? 1 : 0.45)
                // Gives a little when pressed and springs back.
                .scaleEffect(configuration.isPressed && !reduceMotion ? (round ? 0.9 : 0.96) : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.5), value: configuration.isPressed)
        }
    }
}

/// Keep glass on actions and floating feedback. Key values stay on a solid, readable surface.
struct VaultAction: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var prominent: Bool = true
    /// For icon-only buttons.
    var round = false

    @ViewBuilder func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *), !opaque {
            if prominent {
                content.buttonStyle(.glassProminent).buttonBorderShape(round ? .circle : .capsule)
            } else {
                content.buttonStyle(.glass).buttonBorderShape(round ? .circle : .capsule)
            }
        } else {
            content.buttonStyle(CapsuleButtonStyle(prominent: prominent, round: round))
        }
        #else
        content.buttonStyle(CapsuleButtonStyle(prominent: prominent, round: round))
        #endif
    }
}

/// The tinted surface behind inline notices (errors, recovered drafts, rotation hints).
struct NoticeSurface: ViewModifier {
    let color: Color

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(shape.fill(color.opacity(0.10)))
            .overlay(shape.strokeBorder(color.opacity(0.28)))
    }
}

struct ErrorNotice: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.red)
        .modifier(NoticeSurface(color: .red))
        .accessibilityElement(children: .combine)
    }
}

struct FlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
        return CGSize(width: min(maxWidth, usedWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}

struct VaultSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var radius: CGFloat = 24
    var floating = false

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if opaque {
            content.background(Color(nsColor: .controlBackgroundColor), in: shape)
                .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
        } else {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *), floating {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.32)))
            }
            #else
            content.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.32)))
            #endif
        }
    }
}

struct VaultBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !opaque {
                RadialGradient(colors: [.cyan.opacity(scheme == .dark ? 0.23 : 0.30), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 700)
                RadialGradient(colors: [.indigo.opacity(0.24), .clear],
                               center: .bottomTrailing, startRadius: 0, endRadius: 760)
                RadialGradient(colors: [.mint.opacity(0.12), .clear],
                               center: .bottomLeading, startRadius: 0, endRadius: 480)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct Avatar: View {
    let entry: ApiEntry
    var size: CGFloat = 30

    var body: some View {
        Circle()
            .fill(Color(hex: entry.color).gradient)
            .overlay(Text(entry.initial).font(.system(size: size * 0.44, weight: .semibold)).foregroundStyle(.white))
            .frame(width: size, height: size)
    }
}

/// A rounded box with a small caption, like the cards in the Windows version.
struct Card<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.55)))
    }
}

/// A caption above a form control.
struct Field<Content: View>: View {
    let label: String
    let content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            content
        }
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum ToastSeverity: Equatable {
    case success
    case info
    case error
}

struct ToastMessage: Equatable {
    let text: String
    let severity: ToastSeverity
}

struct ToastView: View {
    let toast: ToastMessage

    private var iconName: String {
        switch toast.severity {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .error: return "xmark.circle.fill"
        }
    }

    private var iconColor: Color {
        switch toast.severity {
        case .success: return .green
        case .info: return .accentColor
        case .error: return .red
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: iconName).foregroundStyle(iconColor)
            Text(toast.text)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .modifier(VaultSurface(radius: 22, floating: true))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
}

extension View {
    @ViewBuilder
    func onChangeCompat<V: Equatable>(of value: V, perform action: @escaping (V) -> Void) -> some View {
        if #available(macOS 14, *) {
            onChange(of: value) { _, newValue in action(newValue) }
        } else {
            onChange(of: value, perform: action)
        }
    }
}

struct ClipboardBannerState: Equatable {
    let label: String
    var remainingSeconds: Int
}

struct ClipboardBannerView: View {
    let banner: ClipboardBannerState
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.on.clipboard")
                .foregroundStyle(Color.accentColor)
            Text("剪贴板中的\(banner.label)将在 \(banner.remainingSeconds) 秒后自动清除")
                .font(.callout)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button("立即清除", action: onClear)
                .modifier(VaultAction(prominent: false))
                .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color(nsColor: .separatorColor).opacity(0.6)))
    }
}

/// A text field with a menu of the preset providers (SwiftUI on macOS has no editable combo box).
struct ProviderField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 4) {
            TextField("", text: $text).textFieldStyle(.roundedBorder)
            Menu {
                ForEach(Providers.all, id: \.name) { p in
                    Button(p.name) { text = p.name }
                }
                Divider()
                Button("自定义（清空）") { text = "" }
            } label: {
                Image(systemName: "chevron.down")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("选一个常用服务商")
        }
    }
}

/// Reusable masked/plain password input with an eye reveal toggle, privacy protection, and localized accessibility labels.
struct RevealablePasswordField<Focus: Hashable>: View {
    @Binding var text: String
    @Binding var revealed: Bool
    let accessibilityLabel: String
    var controlSize: ControlSize = .regular
    var disabled: Bool = false
    var focus: FocusState<Focus>.Binding
    var focusValue: Focus
    var onSubmit: () -> Void = {}

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if revealed {
                    TextField("", text: $text)
                } else {
                    SecureField("", text: $text)
                }
            }
            .accessibilityLabel(accessibilityLabel)
            .textFieldStyle(.roundedBorder)
            .controlSize(controlSize)
            .privacySensitive()
            .focused(focus, equals: focusValue)
            .disabled(disabled)
            .onSubmit(onSubmit)

            Button { revealed.toggle() } label: {
                Image(systemName: revealed ? "eye.slash" : "eye")
            }
            .controlSize(controlSize)
            .modifier(VaultAction(prominent: false, round: true))
            .disabled(disabled)
            .help(revealed ? "隐藏" : "显示")
            .accessibilityLabel(revealed ? "隐藏\(accessibilityLabel)" : "显示\(accessibilityLabel)")
        }
    }
}

/// Live 8-character minimum and confirmation-match cues shared by master password creation and change forms.
struct PasswordValidationCues: View {
    let password: String
    let confirm: String

    private var lengthOK: Bool { password.count >= 8 }
    private var matchOK: Bool { !confirm.isEmpty && password == confirm }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(
                lengthOK
                    ? "已满足至少 8 位（\(password.count) 位）"
                    : (password.isEmpty ? "至少 8 位字符" : "至少 8 位字符（还差 \(8 - password.count) 位）"),
                systemImage: lengthOK ? "checkmark.circle.fill" : "circle"
            )
            .font(.caption)
            .foregroundStyle(lengthOK ? .green : Color.secondary)

            Label(
                confirm.isEmpty ? "两次输入一致" : (matchOK ? "两次输入一致" : "两次输入不一致"),
                systemImage: confirm.isEmpty ? "circle" : (matchOK ? "checkmark.circle.fill" : "xmark.circle.fill")
            )
            .font(.caption)
            .foregroundStyle(confirm.isEmpty ? Color.secondary : (matchOK ? .green : .red))
        }
    }
}
