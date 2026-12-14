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
        textView.isRichText = false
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
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = [
            .font: NSFont.systemFont(ofSize: 13.5),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ]

        scrollView.documentView = textView
        context.coordinator.textView = textView
        textView.string = text
        context.coordinator.highlightReferences()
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
        if textView.string != text {
            textView.string = text
            let end = (text as NSString).length
            textView.setSelectedRange(NSRange(location: end, length: 0))
            context.coordinator.highlightReferences()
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
            if !composing, parent.text != tv.string {
                parent.text = tv.string
            }
            if !composing { highlightReferences() }
            parent.onCursor?(tv)
            recalculateHeight()
        }

        private static let referencePattern = try? NSRegularExpression(pattern: #"@(?:project|task|file)\[[^\]\n]*\]\([^\n]*?\)(?=\s|$)"#)

        func highlightReferences() {
            guard parent.onCursor != nil, let tv = textView, let layout = tv.layoutManager else { return }
            let range = NSRange(location: 0, length: tv.string.utf16.count)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: range)
            guard tv.string.contains("@") else { return }
            for match in Self.referencePattern?.matches(in: tv.string, range: range) ?? [] {
                layout.addTemporaryAttribute(.backgroundColor, value: NSColor.controlAccentColor.withAlphaComponent(0.16), forCharacterRange: match.range)
            }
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

    override func insertText(_ string: Any, replacementRange: NSRange) {
        isMutatingText = true
        defer { isMutatingText = false }
        super.insertText(string, replacementRange: replacementRange)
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
        super.paste(sender)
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
