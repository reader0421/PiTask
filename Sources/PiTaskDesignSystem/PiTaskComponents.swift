import AppKit
import SwiftUI

// MARK: - Module Icon Tile

public struct PiTaskModuleIconBadge: View {
    private let icon: String
    private let color: Color
    private let size: CGFloat

    public init(_ module: PiTaskModuleAccent, size: CGFloat = 24) {
        self.icon = module.icon
        self.color = module.color
        self.size = size
    }

    public init(icon: String, color: Color, size: CGFloat = 24) {
        self.icon = icon
        self.color = color
        self.size = size
    }

    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color.opacity(0.26), color.opacity(0.12)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .stroke(color.opacity(0.32), lineWidth: 1)
            Image(systemName: icon)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Unified 42pt Full-Bleed Window Header (Hidden TitleBar Compatible)

public struct PiTaskWindowHeader<Center: View, Trailing: View>: View {
    private let title: String
    private let subtitle: String?
    private let module: PiTaskModuleAccent
    private let reserveTrafficLights: Bool
    private let center: Center
    private let trailing: Trailing

    public init(
        title: String,
        subtitle: String? = nil,
        module: PiTaskModuleAccent,
        reserveTrafficLights: Bool = true,
        @ViewBuilder center: () -> Center,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.module = module
        self.reserveTrafficLights = reserveTrafficLights
        self.center = center()
        self.trailing = trailing()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    PiTaskModuleIconBadge(module, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Spacer(minLength: 10)
                center
                Spacer(minLength: 10)
                trailing
            }
            .padding(.leading, reserveTrafficLights ? 78 : 14)
            .padding(.trailing, 14)
            .frame(height: 40)
            .background(PiTaskTheme.headerBackground)

            Rectangle()
                .fill(PiTaskTheme.subtleBorder)
                .frame(height: 1)
        }
        .background(PiTaskWindowDoubleClickZoomBridge())
    }
}

public extension PiTaskWindowHeader where Center == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        module: PiTaskModuleAccent,
        reserveTrafficLights: Bool = true,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            module: module,
            reserveTrafficLights: reserveTrafficLights,
            center: { EmptyView() },
            trailing: trailing
        )
    }
}

// MARK: - Resizable Split Divider (Replaces SwiftUI HSplitView height-collapse quirks)

public struct PiTaskSplitDivider: View {
    private let leadingBackground: Color
    private let trailingBackground: Color
    private let hitWidth: CGFloat
    private let onDragBegan: () -> Void
    private let onDragChanged: (CGFloat) -> Void
    private let onDragEnded: () -> Void

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var cursorPushed = false

    public init(
        leadingBackground: Color = PiTaskTheme.sidebarBackground,
        trailingBackground: Color = PiTaskTheme.canvasBackground,
        hitWidth: CGFloat = 6,
        onDragBegan: @escaping () -> Void = {},
        onDragChanged: @escaping (CGFloat) -> Void,
        onDragEnded: @escaping () -> Void = {}
    ) {
        self.leadingBackground = leadingBackground
        self.trailingBackground = trailingBackground
        self.hitWidth = hitWidth
        self.onDragBegan = onDragBegan
        self.onDragChanged = onDragChanged
        self.onDragEnded = onDragEnded
    }

    private var isActive: Bool { isHovering || isDragging }

    public var body: some View {
        ZStack {
            HStack(spacing: 0) {
                leadingBackground
                trailingBackground
            }

            Rectangle()
                .fill(isActive ? PiTaskTheme.accent.opacity(0.85) : PiTaskTheme.subtleBorder)
                .frame(width: isActive ? 2 : 1)

            if isActive {
                Capsule()
                    .fill(PiTaskTheme.accent)
                    .frame(width: 4, height: 28)
            }
        }
        .frame(width: hitWidth)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .zIndex(20)
        .onHover { hovering in
            isHovering = hovering
            updateCursor()
        }
        .highPriorityGesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if !isDragging {
                        isDragging = true
                        updateCursor()
                        onDragBegan()
                    }
                    onDragChanged(value.translation.width)
                }
                .onEnded { _ in
                    isDragging = false
                    updateCursor()
                    onDragEnded()
                }
        )
        .onDisappear {
            if cursorPushed {
                NSCursor.pop()
                cursorPushed = false
            }
        }
        .animation(.easeOut(duration: 0.12), value: isActive)
    }

    private func updateCursor() {
        let shouldPush = isHovering || isDragging
        if shouldPush && !cursorPushed {
            NSCursor.resizeLeftRight.push()
            cursorPushed = true
        } else if !shouldPush && cursorPushed {
            NSCursor.pop()
            cursorPushed = false
        }
    }
}

public struct PiTaskSplitLayout<Sidebar: View, Detail: View>: View {
    private let minSidebarWidth: CGFloat
    private let maxSidebarWidth: CGFloat
    private let sidebar: Sidebar
    private let detail: Detail

    @State private var currentSidebarWidth: CGFloat
    @State private var dragStartWidth: CGFloat?

    public init(
        sidebarWidth: CGFloat = 270,
        minSidebarWidth: CGFloat = 220,
        maxSidebarWidth: CGFloat = 420,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder detail: () -> Detail
    ) {
        self.minSidebarWidth = minSidebarWidth
        self.maxSidebarWidth = maxSidebarWidth
        self.sidebar = sidebar()
        self.detail = detail()
        self._currentSidebarWidth = State(initialValue: sidebarWidth)
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: currentSidebarWidth)
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .background(PiTaskTheme.sidebarBackground)

            PiTaskSplitDivider(
                leadingBackground: PiTaskTheme.sidebarBackground,
                trailingBackground: PiTaskTheme.canvasBackground,
                onDragBegan: { dragStartWidth = currentSidebarWidth },
                onDragChanged: { delta in
                    let base = dragStartWidth ?? currentSidebarWidth
                    currentSidebarWidth = min(max(base + delta, minSidebarWidth), maxSidebarWidth)
                },
                onDragEnded: { dragStartWidth = nil }
            )

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(PiTaskTheme.canvasBackground)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Recessed Segmented Bar

public struct PiTaskSegmentedItem<Value: Hashable>: Identifiable {
    public let id: Value
    public let title: String
    public let badge: String?

    public init(_ id: Value, title: String, badge: String? = nil) {
        self.id = id
        self.title = title
        self.badge = badge
    }
}

public struct PiTaskSegmentedBar<Value: Hashable>: View {
    private let items: [PiTaskSegmentedItem<Value>]
    @Binding private var selection: Value
    private let compact: Bool

    public init(
        selection: Binding<Value>,
        items: [PiTaskSegmentedItem<Value>],
        compact: Bool = false
    ) {
        self._selection = selection
        self.items = items
        self.compact = compact
    }

    public var body: some View {
        HStack(spacing: compact ? 1 : 2) {
            ForEach(items) { item in
                let isSelected = selection == item.id
                Button {
                    selection = item.id
                } label: {
                    HStack(spacing: compact ? 3 : 5) {
                        Text(item.title)
                            .font(.system(size: compact ? 11 : 12, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if let badge = item.badge, !badge.isEmpty {
                            Text(badge)
                                .font(.system(size: compact ? 9.5 : 10, weight: .semibold).monospacedDigit())
                                .padding(.horizontal, compact ? 4 : 5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule()
                                        .fill(isSelected ? PiTaskTheme.accent.opacity(0.22) : PiTaskTheme.subtleBorder)
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .padding(.horizontal, compact ? 6.5 : 11)
                    .padding(.vertical, compact ? 4 : 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isSelected ? PiTaskTheme.surfaceElevated : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(isSelected ? PiTaskTheme.strongBorder : Color.clear, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }
}

// MARK: - Section Label, Empty State & Card / Sidebar Row Modifiers

public struct PiTaskSectionLabel: View {
    private let title: String

    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .tracking(0.3)
    }
}

public struct PiTaskEmptyState: View {
    private let icon: String
    private let title: String
    private let subtitle: String
    private let accent: Color

    public init(
        icon: String,
        title: String,
        subtitle: String = "",
        accent: Color = PiTaskTheme.accent
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.accent = accent
    }

    public var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(PiTaskTheme.surfaceElevated)
                    .frame(width: 48, height: 48)
                Circle()
                    .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
                    .frame(width: 48, height: 48)
                Image(systemName: icon)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(accent.opacity(0.85))
            }
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct PiTaskCardModifier: ViewModifier {
    let padding: CGFloat
    let highlighted: Bool
    let accent: Color

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: PiTaskTheme.cardCornerRadius, style: .continuous)
                    .fill(PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: PiTaskTheme.cardCornerRadius, style: .continuous)
                    .stroke(highlighted ? accent.opacity(0.50) : PiTaskTheme.subtleBorder, lineWidth: 1)
            )
    }
}

private struct PiTaskSidebarRowModifier: ViewModifier {
    let isSelected: Bool
    let accent: Color
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 10)
            .padding(.trailing, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? accent.opacity(0.14) : (isHovered ? PiTaskTheme.surfaceElevated.opacity(0.75) : Color.clear))
            )
            .overlay(alignment: .leading) {
                if isSelected {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 5)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSelected ? accent.opacity(0.28) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }
}

public extension View {
    func pitaskCard(
        padding: CGFloat = PiTaskTheme.spacingM,
        highlighted: Bool = false,
        accent: Color = PiTaskTheme.accent
    ) -> some View {
        modifier(PiTaskCardModifier(padding: padding, highlighted: highlighted, accent: accent))
    }

    func pitaskSidebarRow(
        isSelected: Bool,
        accent: Color = PiTaskTheme.accent
    ) -> some View {
        modifier(PiTaskSidebarRowModifier(isSelected: isSelected, accent: accent))
    }

    func pitaskPickerChrome(compact: Bool = false) -> some View {
        self
            .labelsHidden()
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 3 : 4)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )
    }
}

// MARK: - Ghost & Primary Toolbar Button Styles

public struct PiTaskGhostButtonStyle: ButtonStyle {
    private let iconOnly: Bool

    public init(iconOnly: Bool = false) {
        self.iconOnly = iconOnly
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, iconOnly ? 0 : 10)
            .frame(width: iconOnly ? 26 : nil, height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? PiTaskTheme.surfaceElevated : PiTaskTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
    }
}

public struct PiTaskPrimaryButtonStyle: ButtonStyle {
    private let accent: Color

    public init(accent: Color = PiTaskTheme.accent) {
        self.accent = accent
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(Color.white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(accent.opacity(configuration.isPressed ? 0.80 : 0.95))
            )
            .contentShape(Rectangle())
    }
}

public struct PiTaskProgressBar: View {
    private let value: Double
    private let tint: Color
    private let height: CGFloat

    public init(value: Double, tint: Color = PiTaskTheme.okColor, height: CGFloat = 5) {
        self.value = value
        self.tint = tint
        self.height = height
    }

    public var body: some View {
        let clamped = min(max(value, 0), 100) / 100.0
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(PiTaskTheme.subtleBorder)
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.82), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: clamped > 0 ? max(height, geo.size.width * clamped) : 0)
            }
        }
        .frame(height: height)
    }
}

public struct PiTaskSearchField: View {
    private let placeholder: String
    @Binding private var text: String

    public init(_ placeholder: String, text: Binding<String>) {
        self.placeholder = placeholder
        self._text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(PiTaskTheme.subtleBorder, lineWidth: 1)
        )
    }
}

public struct PiTaskChipButton: View {
    private let title: String
    private let isSelected: Bool
    private let accent: Color
    private let action: () -> Void

    public init(
        _ title: String,
        isSelected: Bool,
        accent: Color = PiTaskTheme.accent,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isSelected = isSelected
        self.accent = accent
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? accent : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? accent.opacity(0.16) : PiTaskTheme.inputBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(isSelected ? accent.opacity(0.45) : PiTaskTheme.subtleBorder, lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

public struct PiTaskTextField: View {
    private let placeholder: String
    @Binding private var text: String
    private let monospaced: Bool
    @FocusState private var isFocused: Bool

    public init(_ placeholder: String, text: Binding<String>, monospaced: Bool = false) {
        self.placeholder = placeholder
        self._text = text
        self.monospaced = monospaced
    }

    public var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .focused($isFocused)
            .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isFocused ? PiTaskTheme.accent.opacity(0.65) : PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture { isFocused = true }
    }
}

public struct PiTaskTextArea: View {
    private let placeholder: String
    @Binding private var text: String
    private let minHeight: CGFloat
    private let monospaced: Bool

    public init(
        _ placeholder: String,
        text: Binding<String>,
        minHeight: CGFloat = 92,
        monospaced: Bool = false
    ) {
        self.placeholder = placeholder
        self._text = text
        self.minHeight = minHeight
        self.monospaced = monospaced
    }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
                    .foregroundStyle(.secondary.opacity(0.65))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $text)
                .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .frame(minHeight: minHeight)
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(PiTaskTheme.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
        )
    }
}

public struct PiTaskSecureField: View {
    private let placeholder: String
    @Binding private var text: String
    private let monospaced: Bool

    public init(_ placeholder: String, text: Binding<String>, monospaced: Bool = false) {
        self.placeholder = placeholder
        self._text = text
        self.monospaced = monospaced
    }

    public var body: some View {
        SecureField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(PiTaskTheme.strongBorder, lineWidth: 1)
            )
    }
}

public struct PiTaskSelectOption<Value: Hashable>: Identifiable {
    public let id: Value
    public let title: String
    public let subtitle: String?

    public init(_ value: Value, title: String, subtitle: String? = nil) {
        self.id = value
        self.title = title
        self.subtitle = subtitle
    }
}

/// Custom dark-surface dropdown select matching `PiTaskTextField` pixel-for-pixel (no native macOS blue-pill chrome).
public struct PiTaskSelect<Value: Hashable>: View {
    @Binding private var selection: Value
    private let options: [PiTaskSelectOption<Value>]
    private let placeholder: String
    private let icon: String?
    private let compact: Bool
    @State private var isHovered = false
    @State private var isPopoverOpen = false
    @State private var hoveredOptionId: Value?

    public init(
        selection: Binding<Value>,
        options: [PiTaskSelectOption<Value>],
        placeholder: String = L10n.t("请选择", "Select"),
        icon: String? = nil,
        compact: Bool = false
    ) {
        self._selection = selection
        self.options = options
        self.placeholder = placeholder
        self.icon = icon
        self.compact = compact
    }

    private var selectedTitle: String {
        options.first(where: { $0.id == selection })?.title ?? placeholder
    }

    public var body: some View {
        Button {
            isPopoverOpen.toggle()
        } label: {
            HStack(spacing: 6) {
                if let icon, !icon.isEmpty {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(.secondary)
                }
                Text(selectedTitle)
                    .font(.system(size: compact ? 12 : 12.5, weight: .medium))
                    .foregroundStyle(options.contains(where: { $0.id == selection }) ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(isHovered || isPopoverOpen ? .secondary : .tertiary)
            }
            .padding(.horizontal, compact ? 9 : 10)
            .padding(.vertical, compact ? 5.5 : 6.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovered || isPopoverOpen ? PiTaskTheme.surfaceElevated : PiTaskTheme.inputBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isHovered || isPopoverOpen ? PiTaskTheme.accent.opacity(0.50) : PiTaskTheme.strongBorder, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPopoverOpen, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(options) { option in
                        let isSelected = option.id == selection
                        let isOptionHovered = hoveredOptionId == option.id
                        Button {
                            selection = option.id
                            isPopoverOpen = false
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(isSelected ? PiTaskTheme.accent : .clear)
                                    .frame(width: 12)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.title)
                                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let sub = option.subtitle, !sub.isEmpty {
                                        Text(sub)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isSelected ? PiTaskTheme.accent.opacity(0.16) : (isOptionHovered ? PiTaskTheme.surfaceElevated : Color.clear))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            if hovering {
                                hoveredOptionId = option.id
                            } else if hoveredOptionId == option.id {
                                hoveredOptionId = nil
                            }
                        }
                    }
                }
                .padding(6)
            }
            .frame(minWidth: 170, maxWidth: 320, maxHeight: 280)
            .background(PiTaskTheme.cardBackground)
        }
    }
}

public struct PiTaskFormField<Content: View>: View {
    private let label: String
    private let hint: String?
    private let content: Content

    public init(_ label: String, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.label = label
        self.hint = hint
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Enables native full-size content view & double-click-to-zoom on hidden-titlebar windows.
private struct PiTaskWindowDoubleClickZoomBridge: NSViewRepresentable {
    final class Coordinator {
        weak var window: NSWindow?
        var monitor: Any?

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        @MainActor
        func attach(to window: NSWindow?) {
            guard let window else { return }
            window.styleMask.insert(.fullSizeContentView)
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = NSColor(PiTaskTheme.canvasBackground)

            guard self.window !== window else { return }
            self.window = window

            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }

            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak window] event in
                guard let window,
                      event.window === window,
                      event.clickCount == 2 else {
                    return event
                }

                let windowHeight = window.frame.height
                let clickY = event.locationInWindow.y
                guard clickY >= (windowHeight - 42) else {
                    return event
                }

                if let hitView = window.contentView?.superview?.hitTest(event.locationInWindow) {
                    var current: NSView? = hitView
                    while let v = current {
                        if v is NSControl {
                            return event
                        }
                        current = v.superview
                    }
                }

                window.performZoom(nil)
                return event
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            context.coordinator.attach(to: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            context.coordinator.attach(to: nsView.window)
        }
    }
}

public extension View {
    /// Extends content cleanly into macOS hidden-titlebar top safe area for unified single-bar window chrome.
    func pitaskWindowChrome() -> some View {
        self.ignoresSafeArea(.container, edges: .top)
    }
}

/// Lightweight wrapping flow layout so filter chips and compact tags wrap naturally instead of clipping horizontally.
public struct PiTaskFlowLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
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
        return CGSize(width: maxWidth.isFinite ? maxWidth : usedWidth, height: y + rowHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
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
            // Place with the same intrinsic proposal used for measurement. Re-proposing
            // the measured width can cause nested labels to truncate at fractional widths.
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
            rowHeight = max(rowHeight, size.height)
            x += size.width + horizontalSpacing
        }
    }
}
