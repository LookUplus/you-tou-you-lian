import AppKit
import SwiftUI

enum Palette {
    static let ink = Color(red: 45 / 255, green: 49 / 255, blue: 66 / 255)
    static let slate = Color(red: 88 / 255, green: 89 / 255, blue: 103 / 255)
    static let coral = Color(red: 239 / 255, green: 131 / 255, blue: 84 / 255)
    static let peach = Color(red: 252 / 255, green: 230 / 255, blue: 221 / 255)
    static let paper = Color(red: 242 / 255, green: 241 / 255, blue: 246 / 255)

    static func canvas(in scheme: ColorScheme) -> Color {
        scheme == .dark ? color(0x1F2230) : color(0xF2F1F6)
    }

    static func sidebar(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0x252837) : color(0xF8F7FB) }
    static func title(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0xF2F1F6) : ink }
    static func secondary(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0xC6C8D8) : slate }
    static func highlight(in scheme: ColorScheme) -> Color { scheme == .dark ? coral.opacity(0.16) : color(0xFCE6DD) }

    static func accentText(in scheme: ColorScheme) -> Color {
        scheme == .dark ? color(0xFFB496) : color(0x864128)
    }

    static func success(in scheme: ColorScheme) -> Color {
        scheme == .dark ? color(0x8DDBC2) : color(0x256B58)
    }

    static func surface(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0x2D3142) : color(0xFFFFFF) }
    static func selectionSurface(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0x503A3B) : color(0xFCE6DD) }
    static func segmentTrack(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0x232635) : color(0xECE9F2) }
    static func stroke(in scheme: ColorScheme) -> Color { scheme == .dark ? color(0x44485B) : color(0xE2DFE9) }

    private static func color(_ hex: Int) -> Color {
        Color(nsColor: NSColor(srgbRed: Double((hex >> 16) & 255) / 255,
                               green: Double((hex >> 8) & 255) / 255,
                               blue: Double(hex & 255) / 255, alpha: 1))
    }
}

struct WorkspaceHeading: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(Palette.title(in: scheme))
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            WorkspaceIcon(symbol: symbol, size: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WorkspaceIcon: View {
    @Environment(\.colorScheme) private var scheme
    let symbol: String
    var size: CGFloat = 36
    var accent = true

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.44, weight: .semibold))
            .foregroundStyle(accent ? Palette.accentText(in: scheme) : Palette.secondary(in: scheme))
            .frame(width: size, height: size)
            .background(accent ? Palette.highlight(in: scheme) : Color.primary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct BrandArtwork: View {
    @Environment(\.colorScheme) private var scheme
    let size: CGFloat

    var body: some View {
        if let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua),
           let icon = AppIconAppearance.image(for: appearance) {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            WorkspaceIcon(symbol: "person.text.rectangle", size: size)
        }
    }
}

struct WorkspacePill: View {
    enum Tone { case neutral, accent, success }
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    var tone: Tone = .neutral

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.caption.weight(.semibold))
            .lineLimit(2)
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var foreground: Color {
        switch tone {
        case .neutral: return Palette.secondary(in: scheme)
        case .accent: return Palette.accentText(in: scheme)
        case .success: return Palette.success(in: scheme)
        }
    }

    private var background: Color {
        switch tone {
        case .neutral: return Color.primary.opacity(0.065)
        case .accent: return Palette.highlight(in: scheme)
        case .success: return Palette.success(in: scheme).opacity(0.11)
        }
    }
}

struct WorkspaceSegments<Option: Hashable>: View {
    let label: String
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    @Environment(\.colorScheme) private var scheme

    init(label: String, options: [Option], selection: Binding<Option>, title: @escaping (Option) -> String) {
        self.label = label
        self.options = options
        self._selection = selection
        self.title = title
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button { selection = option } label: {
                    Text(title(option))
                        .font(.system(size: 12.5, weight: selected ? .semibold : .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .foregroundStyle(selected ? Palette.accentText(in: scheme) : Palette.secondary(in: scheme))
                        .background(selected ? Palette.selectionSurface(in: scheme) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Palette.segmentTrack(in: scheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.stroke(in: scheme), lineWidth: 1).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct WorkspaceButtonStyle: ButtonStyle {
    enum Kind { case prominent, regular, compact }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast
    var kind: Kind = .regular

    func makeBody(configuration: Configuration) -> some View {
        let prominent = kind == .prominent
        let compact = kind == .compact
        let activeAccent = enabled && prominent
        let fill = activeAccent ? Palette.coral : Palette.surface(in: scheme)
        let text = activeAccent ? Palette.ink : Palette.title(in: scheme)
        let shape = RoundedRectangle(cornerRadius: compact ? 8 : 10, style: .continuous)

        configuration.label
            .font((compact ? Font.caption : .callout).weight(.semibold))
            .foregroundStyle(text)
            .opacity(enabled ? 1 : 0.58)
            .padding(.horizontal, prominent ? 16 : 11)
            .frame(minHeight: prominent ? 39 : compact ? 27 : 34)
            .fixedSize(horizontal: true, vertical: false)
            .background(fill, in: shape)
            .overlay {
                if configuration.isPressed {
                    shape.fill((activeAccent ? Color.white : Color.primary).opacity(0.14))
                        .allowsHitTesting(false)
                }
                if contrast == .increased || !activeAccent {
                    shape.strokeBorder(contrast == .increased ? Color.primary.opacity(0.34) : Palette.stroke(in: scheme))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
    }
}

struct WorkspaceSearch: View {
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    let prompt: String
    @Binding var text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(spacing: 8) {
            Button { focused = true } label: {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Palette.secondary(in: scheme))
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel("查找")
            .help("查找（⌘F）")
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($focused)
                .accessibilityLabel(prompt)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if !text.isEmpty {
                Button {
                    text = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 11)
        .frame(minHeight: 34)
        .background(Palette.surface(in: scheme), in: shape)
        .overlay {
            shape.strokeBorder(focused ? Palette.coral.opacity(0.80) : Palette.stroke(in: scheme))
                .allowsHitTesting(false)
        }
    }
}

struct SetupCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let symbol: String
    let ready: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                WorkspaceIcon(symbol: symbol)
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.title(in: scheme))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 3)
                WorkspacePill(title: ready ? "就绪" : "待设置",
                              symbol: ready ? "checkmark.circle.fill" : "circle.dotted",
                              tone: ready ? .success : .neutral)
                    .fixedSize(horizontal: true, vertical: false)
            }
            content.buttonStyle(WorkspaceButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .panelSurface(radius: 16)
    }
}

struct WorkspaceChoice: View {
    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false
    let title: String
    let count: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                WorkspaceIcon(symbol: symbol, accent: selected)
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(selected ? Palette.accentText(in: scheme) : Palette.title(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 2)
                Text(count)
                    .font(.system(size: 23, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Palette.title(in: scheme))
                    .fixedSize()
            }
            .padding(.horizontal, 13)
            .frame(minHeight: 65)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hovering && !selected ? Color.primary.opacity(0.035) : .clear,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .panelSurface(radius: 16, accent: selected)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(count)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WorkspaceEmptyState: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        VStack(spacing: 9) {
            WorkspaceIcon(symbol: symbol, size: 46)
            Text(title)
                .font(.headline)
                .foregroundStyle(Palette.title(in: scheme))
            if !detail.isEmpty {
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(Palette.secondary(in: scheme))
            }
        }
        .multilineTextAlignment(.center)
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 148)
    }
}

struct WorkspaceRows<Content: View>: View {
    let count: Int
    @ViewBuilder let content: Content

    var body: some View {
        if count <= 4 {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 0) { content }
                    .fixedSize(horizontal: false, vertical: true)
                scrollable
            }
        } else {
            scrollable
        }
    }

    private var scrollable: some View {
        ScrollView {
            LazyVStack(spacing: 0) { content }
        }
    }
}

private struct PanelSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let radius: CGFloat
    let accent: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let surface = Palette.surface(in: scheme)
        content
            .background {
                ZStack {
                    shape.fill(surface)
                    if accent {
                        shape.fill(scheme == .dark ? Palette.coral.opacity(0.11) : Palette.highlight(in: scheme))
                    }
                }
            }
            .overlay {
                shape.strokeBorder(accent ? Palette.coral.opacity(0.68)
                                          : (contrast == .increased ? Color.primary.opacity(0.32) : Palette.stroke(in: scheme)))
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func workspaceColumn() -> some View {
        frame(maxWidth: 1020, alignment: .leading)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
    }

    func panelSurface(radius: CGFloat = 16, accent: Bool = false) -> some View {
        modifier(PanelSurface(radius: radius, accent: accent))
    }

    func workspaceSelection(_ selected: Bool) -> some View {
        modifier(WorkspaceSelection(selected: selected))
    }

    @ViewBuilder
    func actionSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            self
                .background(Color.primary.opacity(0.035), in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.11)).allowsHitTesting(false))
        }
        #else
        self.background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.11)).allowsHitTesting(false))
        #endif
    }
}

private struct WorkspaceSelection: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let selected: Bool

    func body(content: Content) -> some View {
        let wash = scheme == .dark ? Palette.coral.opacity(0.085) : Palette.peach.opacity(0.61)
        content
            .background(selected ? wash : .clear)
            .overlay(alignment: .leading) {
                if selected {
                    Rectangle()
                        .fill(Palette.coral)
                        .frame(width: 3)
                        .allowsHitTesting(false)
                }
            }
    }
}
