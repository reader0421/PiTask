import AppKit
import SwiftUI

/// Native AppKit `NSTextView` composer modeled after Claude Desktop / ChatGPT / Codex:
/// - `Return` submits immediately (respecting CJK IME `hasMarkedText()` so pinyin confirmation never accidentally submits!)
/// - `Shift+Return` inserts a newline
/// - Dynamically grows from 1 line up to `maxHeight`, then scrolls smoothly
public struct BigThreeComposerTextView: NSViewRepresentable {
    @Binding public var text: String
    public let placeholder: String
    public let autofocus: Bool
    public let minHeight: CGFloat
    public let maxHeight: CGFloat
    public let onSubmit: () -> Void
    private let onCursor: ((NSTextView) -> Void)?
    private let onSuggestionKey: ((UInt16) -> Bool)?
    public let onPasteImage: ((NSImage) -> Void)?
    public let onPasteFileURLs: (([URL]) -> Void)?

    @Binding public var measuredHeight: CGFloat
    @Binding public var isComposing: Bool

    public init(
        text: Binding<String>,
        measuredHeight: Binding<CGFloat>,
        isComposing: Binding<Bool> = .constant(false),
        autofocus: Bool = false,
        placeholder: String,
        minHeight: CGFloat = 34,
        maxHeight: CGFloat = 180,
        onPasteImage: ((NSImage) -> Void)? = nil,
        onPasteFileURLs: (([URL]) -> Void)? = nil,
        onCursor: ((NSTextView) -> Void)? = nil,
        onSuggestionKey: ((UInt16) -> Bool)? = nil,
        onSubmit: @escaping () -> Void
    ) {
        self._text = text
        self._measuredHeight = measuredHeight
        self._isComposing = isComposing
        self.autofocus = autofocus
        self.placeholder = placeholder
        self.minHeight = minHeight
        self.maxHeight = maxHeight
        self.onPasteImage = onPasteImage
        self.onPasteFileURLs = onPasteFileURLs
        self.onSubmit = onSubmit
        self.onCursor = onCursor
        self.onSuggestionKey = onSuggestionKey
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = ComposerNSTextView()
        textView.autofocus = autofocus
        textView.onSuggestionKey = { [weak coordinator = context.coordinator] code in
            coordinator?.parent.onSuggestionKey?(code) ?? false
        }
        textView.delegate = context.coordinator
        textView.onSubmit = { [weak coordinator = context.coordinator] in
            coordinator?.parent.onSubmit()
        }
        textView.onPasteImage = { [weak coordinator = context.coordinator] image in
            coordinator?.parent.onPasteImage?(image)
        }
        textView.onPasteFileURLs = { [weak coordinator = context.coordinator] urls in
            coordinator?.parent.onPasteFileURLs?(urls)
        }
        textView.onMarkedTextChanged = { [weak coordinator = context.coordinator] composing in
            guard let coordinator else { return }
            if coordinator.parent.isComposing != composing {
                DispatchQueue.main.async {
                    coordinator.parent.isComposing = composing
                }
            }
        }
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 13.5)
        textView.textColor = NSColor.labelColor
        textView.insertionPointColor = NSColor.labelColor
        textView.textContainerInset = NSSize(width: 2, height: 6)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.lineFragmentPadding = 2
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13.5),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]
        textView.defaultParagraphStyle = paragraph
        textView.baseTypingAttributes = baseAttributes
        textView.typingAttributes = baseAttributes

        scrollView.documentView = textView
        context.coordinator.textView = textView
        textView.setSerializedText(text, moveCursorToEnd: false)
        context.coordinator.recalculateHeight()
        return scrollView
    }

    public func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = context.coordinator.textView else { return }
        // Guard against re-entrant SwiftUI updates fired from a nested RunLoop inside
        // NSTextView.insertText / IMK activation while NSTextStorage is mid-edit.
        guard !textView.isMutatingText,
              !textView.hasMarkedText(),
              textView.textStorage?.editedMask.isEmpty ?? true else {
            return
        }
        if textView.serializedPlainText() != text {
            textView.setSerializedText(text, moveCursorToEnd: true)
            context.coordinator.recalculateHeight()
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: BigThreeComposerTextView
        weak var textView: ComposerNSTextView?
        nonisolated(unsafe) private var mouseDownMonitor: Any?

        init(_ parent: BigThreeComposerTextView) {
            self.parent = parent
            super.init()
            self.mouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self,
                      let tv = self.textView,
                      let win = tv.window,
                      event.window === win,
                      win.firstResponder === tv
                else {
                    return event
                }
                let hitView = tv.enclosingScrollView ?? tv
                let pointInComposer = hitView.convert(event.locationInWindow, from: nil)
                if !hitView.bounds.contains(pointInComposer) {
                    // Release NSTextView firstResponder BEFORE the click reaches SwiftUI TextSelection
                    // so drag-selecting text in the stream content works on the very first drag.
                    win.makeFirstResponder(nil)
                }
                return event
            }
        }

        deinit {
            if let monitor = mouseDownMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let tv = textView, parent.onCursor != nil else { return }
            DispatchQueue.main.async { [weak self, weak tv] in
                guard let tv, tv.window?.firstResponder === tv else { return }
                self?.parent.onCursor?(tv)
            }
        }

        public func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            let composing = tv.hasMarkedText()
            if parent.isComposing != composing {
                DispatchQueue.main.async {
                    self.parent.isComposing = composing
                }
            }
            if !composing {
                tv.replaceMentionTokensWithAttachments()
                let serialized = tv.serializedPlainText()
                if parent.text != serialized {
                    parent.text = serialized
                }
            }
            parent.onCursor?(tv)
            recalculateHeight()
        }

        func recalculateHeight() {
            guard let tv = textView,
                  tv.textStorage?.editedMask.isEmpty ?? true,
                  let layoutManager = tv.layoutManager,
                  let container = tv.textContainer
            else { return }
            layoutManager.ensureLayout(for: container)
            let usedRect = layoutManager.usedRect(for: container)
            let target = min(max(usedRect.height + 14, parent.minHeight), parent.maxHeight)
            if abs(parent.measuredHeight - target) > 0.5 {
                DispatchQueue.main.async {
                    self.parent.measuredHeight = target
                }
            }
        }
    }
}

final class ComposerNSTextView: NSTextView {
    var autofocus = false
    var isMutatingText = false
    var baseTypingAttributes: [NSAttributedString.Key: Any] = [:]

    private static let mentionTokenRegex = try? NSRegularExpression(
        pattern: #"@(project|task|file)\[([^\]\n]*)\]\(([^\n]*?)\)"#
    )

    override func insertText(_ string: Any, replacementRange: NSRange) {
        isMutatingText = true
        defer { isMutatingText = false }
        super.insertText(string, replacementRange: replacementRange)
    }

    func serializedPlainText(in range: NSRange? = nil) -> String {
        guard let storage = textStorage else { return string }
        let target = range ?? NSRange(location: 0, length: storage.length)
        guard target.location >= 0, NSMaxRange(target) <= storage.length else { return string }
        var output = ""
        let nsString = storage.string as NSString
        storage.enumerateAttribute(.attachment, in: target, options: []) { value, subrange, _ in
            if let mention = value as? MentionTextAttachment {
                output += mention.rawToken
            } else {
                output += nsString.substring(with: subrange)
            }
        }
        return output
    }

    func setSerializedText(_ raw: String, moveCursorToEnd: Bool) {
        guard let storage = textStorage else {
            string = raw
            return
        }
        let attributed = Self.buildAttributedString(from: raw, baseAttributes: baseTypingAttributes)
        isMutatingText = true
        storage.beginEditing()
        storage.setAttributedString(attributed)
        storage.endEditing()
        isMutatingText = false
        typingAttributes = baseTypingAttributes
        if moveCursorToEnd {
            setSelectedRange(NSRange(location: storage.length, length: 0))
        }
    }

    func replaceMentionTokensWithAttachments() {
        guard let storage = textStorage, let regex = Self.mentionTokenRegex else { return }
        let fullText = storage.string
        guard fullText.contains("@") else { return }
        let fullRange = NSRange(location: 0, length: storage.length)
        let matches = regex.matches(in: fullText, range: fullRange)
        guard !matches.isEmpty else { return }

        let nsText = fullText as NSString
        var cursor = selectedRange().location

        isMutatingText = true
        storage.beginEditing()
        for match in matches.reversed() {
            let rawToken = nsText.substring(with: match.range)
            let kind = nsText.substring(with: match.range(at: 1))
            let label = nsText.substring(with: match.range(at: 2))
            let pill = Self.makeAttachmentString(rawToken: rawToken, kind: kind, label: label, baseAttributes: baseTypingAttributes)
            storage.replaceCharacters(in: match.range, with: pill)
            if match.range.location < cursor {
                let delta = min(match.range.length, cursor - match.range.location) - 1
                cursor -= delta
            }
        }
        storage.endEditing()
        isMutatingText = false

        typingAttributes = baseTypingAttributes
        let clamped = max(0, min(cursor, storage.length))
        setSelectedRange(NSRange(location: clamped, length: 0))
    }

    private static func makeAttachmentString(
        rawToken: String,
        kind: String,
        label: String,
        baseAttributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let attachment = MentionTextAttachment(rawToken: rawToken, kind: kind, label: label)
        let attr = NSMutableAttributedString(attachment: attachment)
        if !baseAttributes.isEmpty {
            attr.addAttributes(baseAttributes, range: NSRange(location: 0, length: attr.length))
        }
        return attr
    }

    private static func buildAttributedString(
        from raw: String,
        baseAttributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let result = NSMutableAttributedString(string: raw, attributes: baseAttributes)
        guard raw.contains("@"), let regex = mentionTokenRegex else { return result }
        let nsText = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: nsText.length))
        for match in matches.reversed() {
            let rawToken = nsText.substring(with: match.range)
            let kind = nsText.substring(with: match.range(at: 1))
            let label = nsText.substring(with: match.range(at: 2))
            let pill = makeAttachmentString(rawToken: rawToken, kind: kind, label: label, baseAttributes: baseAttributes)
            result.replaceCharacters(in: match.range, with: pill)
        }
        return result
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard autofocus, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }

    var onSubmit: (() -> Void)?
    var onSuggestionKey: ((UInt16) -> Bool)?
    var onMarkedTextChanged: ((Bool) -> Void)?
    var onPasteImage: ((NSImage) -> Void)?
    var onPasteFileURLs: (([URL]) -> Void)?

    private func pasteboardFileURLs(_ pb: NSPasteboard) -> [URL] {
        (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    private func pasteboardImage(_ pb: NSPasteboard) -> NSImage? {
        if let data = pb.data(forType: .png), let img = NSImage(data: data) {
            return img
        }
        if let data = pb.data(forType: .tiff), let img = NSImage(data: data) {
            return img
        }
        if let imgs = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
           let first = imgs.first
        {
            return first
        }
        return NSImage(pasteboard: pb)
    }

    private func hasPasteableMedia(in pb: NSPasteboard) -> Bool {
        if onPasteFileURLs != nil, !pasteboardFileURLs(pb).isEmpty {
            return true
        }
        if onPasteImage != nil {
            if pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil {
                return true
            }
            if pb.canReadObject(forClasses: [NSImage.self], options: nil) {
                return true
            }
        }
        return false
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)), hasPasteableMedia(in: .general) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func copy(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length > 0 else { return }
        let plain = serializedPlainText(in: sel)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(plain, forType: .string)
    }

    override func cut(_ sender: Any?) {
        let sel = selectedRange()
        guard sel.length > 0 else { return }
        copy(sender)
        deleteBackward(nil)
    }

    override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if let onPasteFileURLs {
            let urls = pasteboardFileURLs(pb)
            if !urls.isEmpty {
                onPasteFileURLs(urls)
                return
            }
        }
        if let onPasteImage, let image = pasteboardImage(pb) {
            onPasteImage(image)
            return
        }
        if let plain = pb.string(forType: .string) {
            insertText(plain, replacementRange: selectedRange())
            return
        }
        pasteAsPlainText(sender)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        onMarkedTextChanged?(hasMarkedText())
    }

    override func unmarkText() {
        super.unmarkText()
        onMarkedTextChanged?(false)
    }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.intersection([.shift, .option, .control, .command]).isEmpty,
           onSuggestionKey?(event.keyCode) == true { return }
        // Return / Numpad Enter
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn {
            // Never intercept Return while Chinese/Japanese IME composition is active!
            if hasMarkedText() {
                super.keyDown(with: event)
                return
            }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                insertNewline(nil)
                return
            }
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class MentionTextAttachment: NSTextAttachment {
    let rawToken: String
    let kind: String
    let label: String

    init(rawToken: String, kind: String, label: String) {
        self.rawToken = rawToken
        self.kind = kind
        self.label = label
        super.init(data: nil, ofType: nil)
        self.attachmentCell = MentionAttachmentCell(kind: kind, label: label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class MentionAttachmentCell: NSTextAttachmentCell {
    private let kind: String
    private let label: String
    nonisolated private static let fontSize: CGFloat = 12
    nonisolated private static let pillHeight: CGFloat = 20
    nonisolated private static let hPad: CGFloat = 6
    nonisolated private static let iconWidth: CGFloat = 12
    nonisolated private static let iconGap: CGFloat = 4
    nonisolated private static let maxLabelWidth: CGFloat = 220

    init(kind: String, label: String) {
        self.kind = kind
        self.label = label
        super.init(textCell: label)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private var iconName: String {
        switch kind {
        case "project": return "folder.fill"
        case "task": return "checklist"
        default: return "doc.text.fill"
        }
    }

    private var tintColor: NSColor {
        switch kind {
        case "project": return .systemPurple
        case "file": return .systemTeal
        default: return .controlAccentColor
        }
    }

    private var labelParagraphStyle: NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        return p
    }

    nonisolated override func cellSize() -> NSSize {
        let font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        let measured = (label as NSString).size(withAttributes: [.font: font]).width
        let textWidth = min(ceil(measured), Self.maxLabelWidth)
        let width = Self.hPad + Self.iconWidth + Self.iconGap + textWidth + Self.hPad
        return NSSize(width: width, height: Self.pillHeight)
    }

    nonisolated override func cellBaselineOffset() -> NSPoint {
        NSPoint(x: 0, y: -4.5)
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        let pillRect = cellFrame.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: pillRect, xRadius: 5.5, yRadius: 5.5)
        let tint = tintColor
        tint.withAlphaComponent(0.13).setFill()
        path.fill()
        tint.withAlphaComponent(0.30).setStroke()
        path.lineWidth = 0.75
        path.stroke()

        let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .medium)
            .applying(.init(hierarchicalColor: tint))
        if let icon = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)?
            .withSymbolConfiguration(symbolConfig)
        {
            let iconRect = NSRect(
                x: cellFrame.minX + Self.hPad,
                y: cellFrame.midY - Self.iconWidth / 2,
                width: Self.iconWidth,
                height: Self.iconWidth
            )
            icon.draw(in: iconRect)
        }

        let font = NSFont.systemFont(ofSize: Self.fontSize, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: labelParagraphStyle,
        ]
        let textHeight = ceil(font.ascender - font.descender)
        let textX = cellFrame.minX + Self.hPad + Self.iconWidth + Self.iconGap
        let textWidth = max(0, cellFrame.maxX - Self.hPad - textX)
        let textRect = NSRect(
            x: textX,
            y: cellFrame.midY - textHeight / 2 - 0.5,
            width: textWidth,
            height: textHeight
        )
        (label as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    }
}
