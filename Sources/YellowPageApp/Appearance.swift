import SwiftUI

enum Palette {
    static let ink = Color(red: 45 / 255, green: 49 / 255, blue: 66 / 255)
    static let slate = Color(red: 88 / 255, green: 89 / 255, blue: 103 / 255)
    static let coral = Color(red: 239 / 255, green: 131 / 255, blue: 84 / 255)
    static let peach = Color(red: 252 / 255, green: 230 / 255, blue: 221 / 255)
    static let paper = Color(red: 242 / 255, green: 241 / 255, blue: 246 / 255)

    static func title(in scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.93) : ink }
    static func secondary(in scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.69) : slate }
    static func highlight(in scheme: ColorScheme) -> Color { scheme == .dark ? coral.opacity(0.16) : peach }
}

struct WorkspaceHeading: View {
    @Environment(\.colorScheme) private var scheme
    let title: String
    let subtitle: String
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(scheme == .dark ? Palette.coral : Palette.ink)
                .frame(width: 45, height: 45)
                .background(Palette.highlight(in: scheme), in: RoundedRectangle(cornerRadius: 13))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 28, weight: .bold))
                    .foregroundStyle(Palette.title(in: scheme)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.callout).foregroundStyle(Palette.secondary(in: scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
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
        let fill = enabled && prominent ? Palette.coral : Color.primary.opacity(scheme == .dark ? 0.10 : 0.055)
        let text = enabled && prominent ? Palette.ink : Palette.title(in: scheme)
        let shape = RoundedRectangle(cornerRadius: prominent ? 12 : 9, style: .continuous)
        return configuration.label
            .font((compact ? Font.caption : .callout).weight(.semibold))
            .foregroundStyle(text)
            .opacity(enabled ? 1 : 0.52)
            .padding(.horizontal, prominent ? 15 : 10)
            .frame(minHeight: prominent ? 37 : compact ? 26 : 33)
            .fixedSize(horizontal: true, vertical: false)
            .background(fill, in: shape)
            .overlay {
                if configuration.isPressed {
                    shape.fill((prominent ? Color.white : Color.primary).opacity(0.13)).allowsHitTesting(false)
                }
                if contrast == .increased || !prominent {
                    shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.32 : 0.09))
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
    }
}

struct WorkspaceSearch: View {
    @Environment(\.colorScheme) private var scheme
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary(in: scheme)).accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain).font(.callout)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }.padding(.horizontal, 10).frame(minHeight: 33)
            .background(Color.primary.opacity(scheme == .dark ? 0.08 : 0.045), in: RoundedRectangle(cornerRadius: 9))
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
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(scheme == .dark ? Palette.peach : Palette.ink)
                    .frame(width: 32, height: 32)
                    .background(Palette.coral.opacity(scheme == .dark ? 0.19 : 0.26), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                Text(title).font(.headline).foregroundStyle(Palette.title(in: scheme)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if ready {
                    Label("就绪", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Palette.secondary(in: scheme))
                }
            }
            content.buttonStyle(WorkspaceButtonStyle())
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).panelSurface(radius: 16)
    }
}

private struct PanelSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let radius: CGFloat
    let accent: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        let background = scheme == .dark ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .textBackgroundColor)
        content.background {
            ZStack {
                shape.fill(background)
                if accent { shape.fill(Palette.highlight(in: scheme)) }
            }
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.075)).allowsHitTesting(false))
    }
}

extension View {
    func workspaceColumn() -> some View {
        frame(maxWidth: 1000)
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity)
    }

    func panelSurface(radius: CGFloat, accent: Bool = false) -> some View {
        modifier(PanelSurface(radius: radius, accent: accent))
    }

    @ViewBuilder
    func actionSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            glassEffect(.regular, in: shape)
        } else {
            background(.regularMaterial, in: shape)
        }
        #else
        background(.regularMaterial, in: shape)
        #endif
    }
}
