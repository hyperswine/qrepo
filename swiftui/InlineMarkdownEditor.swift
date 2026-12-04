import AppKit
import SwiftUI

/// Markdown stays in TextKit's character storage. Only the generated glyphs hide
/// syntax, so selections, undo, clipboard contents and saved bytes use source offsets.
struct InlineMarkdownEditor: NSViewRepresentable {
    let source: String
    let inline: Bool
    let editable: Bool
    let onEdit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let text = scroll.documentView as! NSTextView
        // Accessing layoutManager selects TextKit 1, which supports glyph substitution.
        text.layoutManager?.delegate = context.coordinator
        text.delegate = context.coordinator
        text.isRichText = false
        text.importsGraphics = false
        text.allowsUndo = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.textContainerInset = NSSize(width: 9, height: 8)
        text.setAccessibilityLabel("Markdown source")
        context.coordinator.update(text, with: self)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NSTextView else { return }
        context.coordinator.update(text, with: self)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate, @preconcurrency NSLayoutManagerDelegate {
        private var editor: InlineMarkdownEditor
        private let undo = UndoManager()
        private var hidden = IndexSet()
        private var revealed = NSRange(location: 0, length: 0)
        private var applying = false
        private var styled = false

        init(_ editor: InlineMarkdownEditor) { self.editor = editor }

        func update(_ text: NSTextView, with next: InlineMarkdownEditor) {
            let styleChanged = editor.inline != next.inline
            editor = next
            text.isEditable = next.editable
            guard !text.hasMarkedText() else { return }
            if text.string != next.source {
                let selection = text.selectedRange()
                applying = true
                text.string = next.source
                let end = (next.source as NSString).length
                let start = min(selection.location, end)
                text.setSelectedRange(NSRange(location: start, length: min(selection.length, end - start)))
                undo.removeAllActions()
                applying = false
                restyle(text)
            } else if styleChanged || !styled {
                restyle(text)
            }
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            guard let replacementString else { return true }
            let deleted = (view.string as NSString).substring(with: range)
            return !replacementString.utf8.contains(0)
                && view.string.utf8.count - deleted.utf8.count + replacementString.utf8.count <= 262144
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, !applying, !view.hasMarkedText() else { return }
            restyle(view)
            editor.onEdit(view.string)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView, editor.inline, !applying, !view.hasMarkedText(),
                  let layout = view.layoutManager else { return }
            let next = selectedLines(view)
            guard next != revealed else { return }
            let previous = revealed
            revealed = next
            let length = (view.string as NSString).length
            for range in [previous, next] where range.length > 0 && NSMaxRange(range) <= length {
                layout.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            }
            view.needsDisplay = true
        }

        private func selectedLines(_ text: NSTextView) -> NSRange {
            let source = text.string as NSString
            let selection = text.selectedRange()
            guard selection.location <= source.length, selection.length <= source.length - selection.location else {
                return NSRange(location: 0, length: 0)
            }
            return source.lineRange(for: selection)
        }

        private func restyle(_ text: NSTextView) {
            guard let storage = text.textStorage else { return }
            applying = true
            styled = true
            revealed = selectedLines(text)
            hidden = MarkdownFormatting.apply(to: storage, inline: editor.inline)
            let range = NSRange(location: 0, length: storage.length)
            if range.length > 0 {
                text.layoutManager?.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            }
            text.typingAttributes = MarkdownFormatting.base(inline: editor.inline)
            text.needsDisplay = true
            applying = false
        }

        func layoutManager(
            _ layout: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
            properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
            characterIndexes: UnsafePointer<Int>, font: NSFont, forGlyphRange range: NSRange
        ) -> Int {
            guard editor.inline, !hidden.isEmpty else { return 0 }
            var flags = Array(UnsafeBufferPointer(start: properties, count: range.length))
            var changed = false
            for i in flags.indices {
                let index = characterIndexes[i]
                if hidden.contains(index), !NSLocationInRange(index, revealed) {
                    flags[i].insert(.null)
                    changed = true
                }
            }
            guard changed else { return 0 }
            flags.withUnsafeBufferPointer {
                layout.setGlyphs(glyphs, properties: $0.baseAddress!, characterIndexes: characterIndexes,
                                 font: font, forGlyphRange: range)
            }
            return range.length
        }
    }
}

@MainActor
enum MarkdownFormatting {
    private struct Rule {
        let expression: NSRegularExpression
        let style: Style
    }

    private enum Style {
        case code, link, bold, italic, strike
    }

    private static let heading = try! NSRegularExpression(pattern: #"^ {0,3}(#{1,6})[ \t]+"#)
    private static let quote = try! NSRegularExpression(pattern: #"^ {0,3}>[ \t]?"#)
    private static let list = try! NSRegularExpression(pattern: #"^[ \t]*(?:[-+*]|[0-9]+[.)])[ \t]+"#)
    private static let rules: [Rule] = [
        Rule(expression: try! NSRegularExpression(pattern: #"(?<!\\)\x60([^\x60]+)\x60"#), style: .code),
        Rule(expression: try! NSRegularExpression(pattern: #"(?<![\\!])\[([^\[\]]+)\]\([^()\s]+\)"#), style: .link),
        Rule(expression: try! NSRegularExpression(pattern: #"(?<![\\*])\*\*(?=\S)([^*]+?)(?<=\S)\*\*(?!\*)|(?<![\\\w])__(?=\S)([^_]+?)(?<=\S)__(?!\w)"#), style: .bold),
        Rule(expression: try! NSRegularExpression(pattern: #"(?<![\\*])\*(?=\S)([^*]+?)(?<=\S)\*(?!\*)|(?<![\\\w])_(?=\S)([^_]+?)(?<=\S)_(?!\w)"#), style: .italic),
        Rule(expression: try! NSRegularExpression(pattern: #"(?<![\\~])~~(?=\S)([^~]+?)(?<=\S)~~(?!~)"#), style: .strike)
    ]

    static func base(inline: Bool) -> [NSAttributedString.Key: Any] {
        [.font: inline ? NSFont.systemFont(ofSize: 15) : NSFont.monospacedSystemFont(ofSize: 14, weight: .regular),
         .foregroundColor: NSColor.textColor]
    }

    static func apply(to storage: NSTextStorage, inline: Bool) -> IndexSet {
        var hidden = IndexSet()
        let source = storage.string
        let value = source as NSString
        let whole = NSRange(location: 0, length: value.length)
        guard whole.length > 0 else { return hidden }

        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base(inline: inline), range: whole)
        guard inline else { return hidden }

        let mono = NSFont.monospacedSystemFont(ofSize: 14, weight: .regular)
        var fence: (marker: Character, length: Int)?
        var start = 0
        while start < value.length {
            var next = 0
            var end = 0
            value.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
            let line = NSRange(location: start, length: end - start)
            start = next
            guard line.length > 0 else { continue }

            let leading = value.substring(with: line).drop(while: { $0 == " " })
            if let marker = leading.first, marker == "\u{60}" || marker == "~" {
                let length = leading.prefix(while: { $0 == marker }).count
                if length >= 3 {
                    if fence == nil {
                        fence = (marker, length)
                    } else if let current = fence, current.marker == marker, length >= current.length,
                              leading.dropFirst(length).allSatisfy(\.isWhitespace) {
                        fence = nil
                    }
                    storage.addAttributes([.font: mono, .foregroundColor: NSColor.secondaryLabelColor], range: line)
                    continue
                }
            }
            if fence != nil {
                storage.addAttribute(.font, value: mono, range: line)
                continue
            }

            var font = NSFont.systemFont(ofSize: 15)
            if let mark = heading.firstMatch(in: source, range: line) {
                font = NSFont.systemFont(ofSize: CGFloat(max(16, 29 - 3 * mark.range(at: 1).length)), weight: .semibold)
                storage.addAttribute(.font, value: font, range: line)
                hide(mark.range, in: storage, hidden: &hidden)
            } else if let mark = quote.firstMatch(in: source, range: line) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: line)
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: mark.range)
            } else if let mark = list.firstMatch(in: source, range: line) {
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: mark.range)
            }

            var used = IndexSet()
            for rule in rules {
                for match in rule.expression.matches(in: source, range: line) {
                    let span = match.range.location..<NSMaxRange(match.range)
                    guard !used.intersects(integersIn: span),
                          let body = (1..<match.numberOfRanges).map({ match.range(at: $0) }).first(where: { $0.location != NSNotFound })
                    else { continue }
                    used.insert(integersIn: span)
                    hide(NSRange(location: match.range.location, length: body.location - match.range.location),
                         in: storage, hidden: &hidden)
                    hide(NSRange(location: NSMaxRange(body), length: NSMaxRange(match.range) - NSMaxRange(body)),
                         in: storage, hidden: &hidden)
                    switch rule.style {
                    case .code:
                        storage.addAttributes([.font: mono, .foregroundColor: NSColor.systemPurple], range: body)
                    case .link:
                        storage.addAttributes([.foregroundColor: NSColor.linkColor,
                                               .underlineStyle: NSUnderlineStyle.single.rawValue], range: body)
                    case .bold:
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: body)
                    case .italic:
                        storage.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: body)
                    case .strike:
                        storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: body)
                    }
                }
            }
        }
        return hidden
    }

    private static func hide(_ range: NSRange, in storage: NSTextStorage, hidden: inout IndexSet) {
        hidden.insert(integersIn: range.location..<NSMaxRange(range))
        storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: range)
    }
}
