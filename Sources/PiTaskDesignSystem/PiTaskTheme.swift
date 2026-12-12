import AppKit
import SwiftUI

public enum PiTaskAppearanceMode: String, Codable, Sendable, CaseIterable, Hashable {
    case system
    case light
    case dark
}

public enum PiTaskAppearance {
    private static let defaultsKey = "pitask.ui.appearance"

    public static var current: PiTaskAppearanceMode {
        get {
            guard let raw = UserDefaults.standard.string(forKey: defaultsKey),
                  let parsed = PiTaskAppearanceMode(rawValue: raw)
            else {
                return .system
            }
            return parsed
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
        }
    }

    @MainActor
    public static func apply(_ mode: PiTaskAppearanceMode) {
        current = mode
        let target: NSAppearance? = {
            switch mode {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }()
        NSApp?.appearance = target
        for window in NSApp?.windows ?? [] {
            window.appearance = nil
        }
    }
}

/// Dynamic Light/Dark adaptive color palette inspired by Workbench, VS Code Dark Modern, and Claude Desktop.
public enum PiTaskTheme {
    public static let cardCornerRadius: CGFloat = 10
    public static let badgeCornerRadius: CGFloat = 6
    public static let spacingXS: CGFloat = 4
    public static let spacingS: CGFloat = 8
    public static let spacingM: CGFloat = 14
    public static let spacingL: CGFloat = 20

    // Layered surfaces (Obsidian/Zinc in Dark, Cool Porcelain in Light)
    public static let canvasBackground = dynamicColor(lightHex: 0xF7F8FA, darkHex: 0x141518)
    public static let sidebarBackground = dynamicColor(lightHex: 0xF0F2F5, darkHex: 0x181A1F)
    public static let headerBackground = dynamicColor(lightHex: 0xF4F5F8, darkHex: 0x16181D)
    public static let cardBackground = dynamicColor(lightHex: 0xFFFFFF, darkHex: 0x1C1F26)
    public static let surfaceElevated = dynamicColor(lightHex: 0xE8EBF0, darkHex: 0x252933)
    public static let inputBackground = dynamicColor(lightHex: 0xEEF0F4, darkHex: 0x0F1115)

    // Crisp 1px borders
    public static let subtleBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.08)
            : NSColor(white: 0.0, alpha: 0.08)
    })

    public static let strongBorder = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.16)
            : NSColor(white: 0.0, alpha: 0.16)
    })

    public static let accent = Color(red: 0.31, green: 0.49, blue: 0.95)       // #4F7DF3
    public static let okColor = Color(red: 0.06, green: 0.73, blue: 0.51)      // #10B981
    public static let warnColor = Color(red: 0.96, green: 0.62, blue: 0.04)    // #F59E0B
    public static let errorColor = Color(red: 0.94, green: 0.27, blue: 0.27)   // #EF4444
    public static let infoColor = Color(red: 0.22, green: 0.74, blue: 0.97)    // #38BDF8

    private static func dynamicColor(lightHex: UInt32, darkHex: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkHex : lightHex
            let r = CGFloat((hex >> 16) & 0xFF) / 255.0
            let g = CGFloat((hex >> 8) & 0xFF) / 255.0
            let b = CGFloat(hex & 0xFF) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        })
    }
}

public enum PiTaskModuleAccent: String, Sendable {
    case task
    case code
    case project
    case secret
    case scheduler

    public var color: Color {
        switch self {
        case .task: Color(red: 0.39, green: 0.40, blue: 0.95)      // Indigo
        case .code: Color(red: 0.06, green: 0.73, blue: 0.51)      // Emerald
        case .project: Color(red: 0.25, green: 0.58, blue: 0.96)   // Sky Blue
        case .secret: Color(red: 0.66, green: 0.33, blue: 0.97)    // Purple
        case .scheduler: Color(red: 0.96, green: 0.62, blue: 0.04) // Amber
        }
    }

    public var icon: String {
        switch self {
        case .task: "checklist"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .project: "folder.badge.gearshape"
        case .secret: "lock.shield"
        case .scheduler: "clock.arrow.2.circlepath"
        }
    }
}

public enum PiTaskBadgeTone: Equatable, Sendable {
    case neutral
    case ok
    case warn
    case error
    case info
    case tinted(Color)

    var color: Color {
        switch self {
        case .neutral: .secondary
        case .ok: PiTaskTheme.okColor
        case .warn: PiTaskTheme.warnColor
        case .error: PiTaskTheme.errorColor
        case .info: PiTaskTheme.infoColor
        case let .tinted(color): color
        }
    }
}

public struct PiTaskStatusBadge: View {
    private let title: String
    private let tone: PiTaskBadgeTone
    private let showDot: Bool

    public init(_ title: String, tone: PiTaskBadgeTone = .neutral, showDot: Bool = false) {
        self.title = title
        self.tone = tone
        self.showDot = showDot
    }

    public var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(tone.color)
                    .frame(width: 6, height: 6)
            }
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(tone == .neutral ? Color.secondary : tone.color)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: PiTaskTheme.badgeCornerRadius, style: .continuous)
                .fill(tone == .neutral ? PiTaskTheme.surfaceElevated.opacity(0.65) : tone.color.opacity(0.14))
        )
        .overlay(
            RoundedRectangle(cornerRadius: PiTaskTheme.badgeCornerRadius, style: .continuous)
                .stroke(tone == .neutral ? PiTaskTheme.subtleBorder : tone.color.opacity(0.24), lineWidth: 1)
        )
    }
}
