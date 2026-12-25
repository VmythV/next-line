import SwiftUI
import Markdown

private final class ReadingClipView: NSClipView {
    private var anchor: (index: Int, offset: CGFloat)?

    override func setFrameSize(_ size: NSSize) {
        guard frame.width != size.width, bounds.minY > 0,
              let view = documentView as? NSTextView, !view.string.isEmpty,
              let layout = view.layoutManager, let container = view.textContainer else {
            super.setFrameSize(size)
            return
        }
        // Anchor by character. A fixed scroll offset points to a different paragraph after reflow.
        func lineTop(_ index: Int) -> CGFloat {
            let glyph = layout.glyphIndexForCharacter(at: index)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
        }
        // Wider lines can begin before the original anchor. Keep it until the user scrolls.
        let unmoved = anchor.map { $0.index < view.string.utf16.count && abs(lineTop($0.index) - bounds.minY - $0.offset) < 1 }
        if unmoved != true {
            let index = min(view.characterIndexForInsertion(at: NSPoint(x: 1, y: bounds.minY + 9)),
                            view.string.utf16.count - 1)
            anchor = (index, lineTop(index) - bounds.minY)
        }
        super.setFrameSize(size)
        guard let anchor else { return }
        layout.ensureLayout(for: container)
        var next = bounds
        next.origin.y = lineTop(anchor.index) - anchor.offset
        scroll(to: constrainBoundsRect(next).origin)
    }
}

struct WritingArea: NSViewRepresentable {
    @Binding var text: String
    let focusOnOpen: Bool
    var fontSize: CGFloat = 15
    var preview = false
    var focusRequest = 0
    var conflictRange: NSRange?

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSTextStorageDelegate {
        var parent: WritingArea
        let history = UndoManager()
        var highlighted: NSRange?
        init(_ area: WritingArea) { parent = area }
        func undoManager(for view: NSTextView) -> UndoManager? { history }
        func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions,
                         range: NSRange, changeInLength delta: Int) {
            if mask.contains(.editedCharacters), history.isUndoing || history.isRedoing {
                parent.text = storage.string
            }
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !view.hasMarkedText() else { return }
            parent.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 280))
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.frame = scroll.bounds
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.containerSize = NSSize(width: scroll.bounds.width, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        scroll.contentView = ReadingClipView(frame: scroll.contentView.frame)
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autohidesScrollers = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.allowsUndo = true
        textView.font = conflictRange == nil ? .systemFont(ofSize: fontSize) :
            .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textColor = .labelColor
        textView.textContainerInset = NSSize(width: 0, height: 7)
        textView.textContainer?.lineFragmentPadding = 0
        let style = NSMutableParagraphStyle()
        style.lineSpacing = conflictRange == nil ? 5 : 2
        textView.defaultParagraphStyle = style
        textView.string = text
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator
        textView.setAccessibilityLabel(conflictRange == nil ? "Markdown 正文" : "合并结果")
        if focusOnOpen && !preview {
            DispatchQueue.main.async { [weak textView] in
                guard let view = textView, view.isEditable, let window = view.window else { return }
                window.makeFirstResponder(view)
                view.setSelectedRange(NSRange(location: (view.string as NSString).length, length: 0))
            }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let focus = context.coordinator.parent.preview || context.coordinator.parent.focusRequest != focusRequest
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if preview, view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) }
        if view.isEditable == preview {
            view.isEditable = !preview
            view.isSelectable = !preview
        }
        if focus && !preview { view.window?.makeFirstResponder(view) }
        guard !view.hasMarkedText() else { return }
        if view.string != text {
            let range = view.selectedRange()
            if conflictRange != nil {
                context.coordinator.history.removeAllActions()
                context.coordinator.highlighted = nil
            }
            view.string = text
            if NSMaxRange(range) <= view.string.utf16.count { view.setSelectedRange(range) }
        }
        guard let range = conflictRange, let layout = view.layoutManager,
              range != context.coordinator.highlighted, NSMaxRange(range) <= view.string.utf16.count else { return }
        let previous = context.coordinator.highlighted
        context.coordinator.highlighted = range
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: view.string.utf16.count))
        if range.length > 0 {
            layout.addTemporaryAttribute(.backgroundColor, value: NSColor.systemOrange.withAlphaComponent(0.13), forCharacterRange: range)
            if previous?.location != range.location { view.scrollRangeToVisible(range) }
        }
    }
}

struct MarkdownField: View {
    @Binding var text: String
    let preview: Bool
    let focusOnOpen: Bool
    var fontSize: CGFloat = 15
    var focusRequest = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            WritingArea(text: $text, focusOnOpen: focusOnOpen, fontSize: fontSize,
                        preview: preview, focusRequest: focusRequest)
                .opacity(preview ? 0 : 1).allowsHitTesting(!preview)
            if preview {
                MarkdownPreview(source: text) { line in
                    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                    guard lines.indices.contains(line - 1),
                          let range = lines[line - 1].range(of: #"\[[ xX]\]"#, options: .regularExpression) else { return }
                    let checked = text[range] == "[ ]"
                    text.replaceSubrange(range, with: checked ? "[x]" : "[ ]")
                }
            }
        }
    }
}

struct MarkdownPreview: View {
    let source: String
    var toggle: ((Int) -> Void)?
    @ViewState private var blocks: [Block] = []

    private struct Block: Sendable {
        var text: AttributedString
        var level = 0
        var code = false
        var prefix = ""
        var checkbox: Bool?
        var line = 0
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(blocks.indices, id: \.self) { index in
                    let block = blocks[index]
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let checked = block.checkbox {
                            Button { toggle?(block.line) } label: {
                                Image(systemName: checked ? "checkmark.square.fill" : "square")
                            }.buttonStyle(.plain).foregroundStyle(Color.sea)
                        } else if !block.prefix.isEmpty { Text(block.prefix).foregroundStyle(.secondary) }
                        Text(block.text)
                            .font(block.code ? .system(size: 13, design: .monospaced) :
                                   .system(size: block.level == 0 ? 15 : CGFloat(max(16, 25 - block.level * 2)),
                                           weight: block.level == 0 ? .regular : .semibold))
                            .textSelection(.enabled).lineSpacing(4)
                            .padding(block.code ? 10 : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(block.code ? Color.primary.opacity(0.055) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }.padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        }
        .environment(\.openURL, OpenURLAction { url in
            ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
        })
        .task(id: source) {
            let parsed = await Task.detached { Self.parse(source) }.value
            if !Task.isCancelled { blocks = parsed }
        }
    }

    private nonisolated static func parse(_ text: String) -> [Block] {
        var result = [Block]()
        func inline(_ value: String) -> AttributedString {
            (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
        }
        for element in Document(parsing: text).children {
            switch element {
            case let header as Heading:
                result.append(Block(text: inline(header.children.map { $0.format() }.joined()), level: header.level))
            case let code as CodeBlock:
                result.append(Block(text: AttributedString(code.code), code: true))
            case is OrderedList, is UnorderedList:
                for (i, node) in element.children.enumerated() {
                    guard let item = node as? ListItem else { continue }
                    result.append(Block(text: inline(item.children.map { $0.format() }.joined(separator: "\n")),
                                        prefix: element is OrderedList ? "\(i + 1)." : "•",
                                        checkbox: item.checkbox.map { $0 == .checked }, line: item.range?.lowerBound.line ?? 1))
                }
            case let quote as BlockQuote:
                result.append(Block(text: inline(quote.children.map { $0.format() }.joined(separator: "\n")), prefix: "▎"))
            default: result.append(Block(text: inline(element.format())))
            }
        }
        return result
    }
}
