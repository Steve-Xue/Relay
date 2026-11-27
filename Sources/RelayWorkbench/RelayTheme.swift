import SwiftUI
import AppKit
import RelayCore

enum RelayTheme {
    static let accent = Color(red: 110.0 / 255, green: 86.0 / 255, blue: 207.0 / 255)
    static let canvas = adaptive(0xFFFFFF, 0x191919)
    static let sidebar = adaptive(0xF4F4F5, 0x212121)
    static let surface = adaptive(0xF8F8F9, 0x232323)
    static let field = adaptive(0xEBEBED, 0x2C2C2C)
    static let selection = adaptive(0xE6E6E8, 0x333333)
    static let hover = adaptive(0xEDEDEF, 0x2A2A2A)
    static let ink = adaptive(0x222222, 0xECECEC)
    static let muted = adaptive(0x656569, 0xAAAAAA)
    static let line = adaptive(0xE8EAEF, 0x333333)
    static let focusLine = adaptive(0xA3A3AA, 0x666666)
    static let terminal = adaptive(0xFFFFFF, 0x191919)

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }

    static func terminalColors(for scheme: ColorScheme) -> (background: NSColor, foreground: NSColor) {
        scheme == .dark ? (rgb(0x191919), rgb(0xECECEC)) : (rgb(0xFFFFFF), rgb(0x222222))
    }

    private static func rgb(_ value: UInt32) -> NSColor {
        NSColor(
            srgbRed: Double((value >> 16) & 255) / 255,
            green: Double((value >> 8) & 255) / 255,
            blue: Double(value & 255) / 255,
            alpha: 1
        )
    }
}

struct RelayButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var controlSize
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12, weight: .medium))
            .padding(.horizontal, controlSize == .small ? 9 : 12)
            .padding(.vertical, controlSize == .small ? 5 : 8)
            .foregroundStyle(prominent ? Color.white : RelayTheme.ink)
            .background(prominent ? RelayTheme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(prominent ? Color.clear : RelayTheme.line))
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.4)
    }
}

struct RelaySheetHeading: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).font(.callout).foregroundStyle(RelayTheme.muted) }
        }
    }
}

extension View {
    func relaySheet(width: CGFloat, height: CGFloat) -> some View {
        padding(24)
            .frame(width: width, height: height)
            .foregroundStyle(RelayTheme.ink)
            .tint(RelayTheme.ink)
            .background(RelayTheme.canvas)
    }

    func relayEditor(height: CGFloat) -> some View {
        scrollContentBackground(.hidden)
            .frame(height: height)
            .padding(6)
            .background(RelayTheme.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(RelayTheme.line).allowsHitTesting(false))
    }
}

enum AgentPresence {
    case working, complete, failed, idle

    init(session: Session, recovery: SessionRecovery?) {
        switch recovery?.kind {
        case .running: self = .working
        case .failedExit, .missing: self = .failed
        default: self = session.taskProgress == .done ? .complete : .idle
        }
    }

    static func label(_ state: String?) -> String {
        switch state {
        case nil, "状态未知", "未运行": return "未开始"
        case let state?: return state
        }
    }

    var color: Color {
        switch self {
        case .working: return RelayTheme.accent
        case .complete: return Color(red: 0.20, green: 0.54, blue: 0.36)
        case .failed: return Color(red: 0.74, green: 0.24, blue: 0.27)
        case .idle: return Color(white: 0.57)
        }
    }
}

struct AgentAvatar: View {
    let agent: Agent
    var presence: AgentPresence? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var identity: Color {
        switch agent {
        case .codex: return Color(red: 35.0 / 255, green: 39.0 / 255, blue: 47.0 / 255)
        case .deepseek: return Color(red: 15.0 / 255, green: 111.0 / 255, blue: 222.0 / 255)
        case .shell: return Color(white: 0.40)
        }
    }

    var body: some View {
        Text(String(agent.rawValue.prefix(1)))
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(identity, in: RoundedRectangle(cornerRadius: 4))
            .overlay {
                if scheme == .dark {
                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.18))
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let presence {
                    Circle()
                        .fill(scheme == .dark ? RelayTheme.sidebar : RelayTheme.canvas)
                        .frame(width: 9, height: 9)
                        .overlay {
                            if presence == .working && !reduceMotion {
                                TimelineView(.animation(minimumInterval: 1.0 / 24)) { context in
                                    let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8
                                    dot(presence.color).opacity(0.75 + 0.25 * cos(phase * 2 * .pi))
                                }
                            } else {
                                dot(presence.color)
                            }
                        }
                        .offset(x: 1, y: 1)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel(agent.rawValue)
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 6, height: 6)
    }
}

struct SidebarRow<Content: View>: View {
    var selected: Bool
    var action: () -> Void
    @ViewBuilder var content: Content
    @State private var hovered = false
    var body: some View {
        Button(action: action) { content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 5).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .foregroundStyle(RelayTheme.ink)
            .background(selected ? RelayTheme.selection : hovered ? RelayTheme.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
            .onHover { hovered = $0 }
    }
}

struct WorkspaceTabs: View {
    @Binding var selection: Int
    private let items = ["任务概览", "并排工作", "整合与测试"]
    var body: some View {
        HStack(spacing: 22) {
            ForEach(items.indices, id: \.self) { index in
                Button { selection = index } label: {
                    Text(items[index])
                        .font(.system(size: 12, weight: selection == index ? .semibold : .regular))
                        .foregroundStyle(selection == index ? RelayTheme.ink : .secondary)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { Rectangle().fill(selection == index ? RelayTheme.accent : .clear).frame(height: 2) }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(selection == index ? .isSelected : [])
            }
        }
    }
}
