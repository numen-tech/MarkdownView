//
//  MarkdownResolvedHighlight.swift
//  MarkdownView (numen-tech fork)
//

import SwiftUI
import Markdown

/// A ``MarkdownHighlightedSpan`` resolved against one parse result: the span as UTF-8 offsets
/// into the text the document was parsed from (the math-preprocessed text, where `$…$` became a
/// placeholder), plus that text's line starts, so a node's `SourceRange` (1-based line, 1-based
/// UTF-8 column) converts to the same offsets.
struct MarkdownResolvedHighlight: Hashable, Sendable {
    /// UTF-8 offsets into `processedText`.
    var range: Range<Int>
    var color: Color
    var processedText: String
    /// The UTF-8 offset where each line of `processedText` starts; index 0 is line 1.
    var lineStarts: [Int]
    /// The formulas the preprocessor replaced, in order: what leads an offset into `processedText`
    /// back to the source (`sourceOffset(ofProcessed:)`).
    var replacements: [Replacement]

    /// One formula: its placeholder in the processed text and the source it stands for (UTF-8).
    struct Replacement: Hashable, Sendable {
        var processed: Range<Int>
        var source: Range<Int>
    }

    init?(_ span: MarkdownHighlightedSpan, parseResult: MarkdownParseResult) {
        let processedText = parseResult.processedSnapshot.text
        let sourceText = parseResult.sourceSnapshot.text
        let (replacements, isComplete) = Self.replacements(
            sourceText: sourceText, processedText: processedText, mathContext: parseResult.mathContext
        )
        guard let range = Self.processedRange(
            for: span.range, sourceCount: sourceText.utf8.count, processedCount: processedText.utf8.count,
            replacements: replacements, isComplete: isComplete
        ), !range.isEmpty else { return nil }
        self.range = range
        self.replacements = replacements
        self.color = span.color
        self.processedText = processedText
        self.lineStarts = Self.lineStarts(of: processedText)
    }

    // MARK: Nodes

    /// The UTF-8 offsets a node's source range covers in `processedText`.
    func byteRange(of sourceRange: SourceRange?) -> Range<Int>? {
        guard let sourceRange,
              let lower = offset(of: sourceRange.lowerBound),
              let upper = offset(of: sourceRange.upperBound),
              lower <= upper
        else { return nil }
        return lower..<upper
    }

    /// Whether the span shares at least one byte with the node.
    func overlaps(_ sourceRange: SourceRange?) -> Bool {
        guard let nodeRange = byteRange(of: sourceRange) else { return false }
        return nodeRange.overlaps(range)
    }

    /// The part of a text node's `plainText` the span covers, or nil when it covers none.
    ///
    /// Exact when the node's reported source range holds its text verbatim (`verbatim`);
    /// otherwise (escapes, entities, a column cmark misreports) the whole node, when its
    /// reported source range overlaps the span.
    func highlightedRange(in plainText: String, nodeRange: SourceRange?) -> Range<String.Index>? {
        guard !plainText.isEmpty, let reported = byteRange(of: nodeRange), reported.overlaps(range)
        else { return nil }
        guard let nodeBytes = verbatim(plainText, in: reported) else {
            guard let stretches = punctuationStretches(in: plainText, reported: reported) else {
                return plainText.startIndex..<plainText.endIndex
            }
            return coveredRange(of: stretches, in: plainText)
        }
        let lower = max(nodeBytes.lowerBound, range.lowerBound)
        let upper = min(nodeBytes.upperBound, range.upperBound)
        guard lower < upper else { return nil }
        let start = Self.characterBoundary(
            in: plainText[...], utf8Offset: lower - nodeBytes.lowerBound, roundingUp: false
        )
        let end = Self.characterBoundary(
            in: plainText[...], utf8Offset: upper - nodeBytes.lowerBound, roundingUp: true
        )
        return start < end ? start..<end : nil
    }

    /// The part of `plainText` the span covers when the node differs from its source only by
    /// cmark's smart punctuation (`punctuationStretches`), so a sentence in a paragraph with an
    /// apostrophe is still exact instead of the whole node. Nil when the span covers only the spaces
    /// behind the text.
    private func coveredRange(of stretches: [Stretch], in plainText: String) -> Range<String.Index>? {
        let covered = stretches.compactMap { stretch -> Range<String.Index>? in
            guard stretch.processed.overlaps(range) else { return nil }
            guard stretch.isVerbatim else { return stretch.text }
            let text = plainText[stretch.text]
            let start = stretch.processed.lowerBound
            return Self.characterBoundary(in: text, utf8Offset: range.lowerBound - start, roundingUp: false)
                ..< Self.characterBoundary(in: text, utf8Offset: range.upperBound - start, roundingUp: true)
        }
        guard let first = covered.first, let last = covered.last, first.lowerBound < last.upperBound else { return nil }
        return first.lowerBound..<last.upperBound
    }

    /// A stretch of a node's text and the bytes of `processedText` it came from.
    struct Stretch: Hashable, Sendable {
        var text: Range<String.Index>
        var processed: Range<Int>
        /// The bytes are the text; false for a character smart punctuation wrote, which stands for
        /// all of them.
        var isVerbatim: Bool
    }

    /// The stretches of a text node that can be led back to its source, in order: all of a verbatim
    /// node or one that differs by smart punctuation, none of any other (escapes, entities).
    func stretches(of node: Markdown.Text) -> [Stretch] {
        let plainText = node.plainText
        guard !plainText.isEmpty, let reported = byteRange(of: node.range) else { return [] }
        let stretches: [Stretch] = if let bytes = verbatim(plainText, in: reported) {
            [Stretch(text: plainText.startIndex..<plainText.endIndex, processed: bytes, isVerbatim: true)]
        } else {
            punctuationStretches(in: plainText, reported: reported) ?? []
        }
        return !stretches.isEmpty && isPlaced(plainText, of: node, at: reported.lowerBound) ? stretches : []
    }

    /// Whether `text`, a node's own, came from `offset`. cmark reports some places wrongly: behind a
    /// backslash hard break, a line break in a link or a link definition, on a lazy or indented
    /// line, behind an escaped `|` in a table. An equal text that stands there passes `verbatim`,
    /// so a text its block holds more than once must have as many equals before it, and in all, in
    /// the source as in the parsed block.
    private func isPlaced(_ text: String, of node: any Markup, at offset: Int) -> Bool {
        var ancestor = node.parent
        while let inline = ancestor, !(inline is any BlockMarkup) || inline.range == nil { ancestor = inline.parent }
        guard let block = ancestor, let blockRange = byteRange(of: block.range), blockRange.contains(offset)
        else { return false }

        // The spaces at a text's ends are not everywhere the source's.
        let spaces = text.utf8.prefix { $0 == UInt8(ascii: " ") }.count
        var trimmed = Array(text.utf8.dropFirst(spaces))
        while trimmed.last == UInt8(ascii: " ") { trimmed.removeLast() }
        let needle = Self.straightened(trimmed.isEmpty ? Array(text.utf8) : trimmed)
        let start = trimmed.isEmpty ? offset : offset + spaces

        let bytes = processedText.utf8.dropFirst(blockRange.lowerBound).prefix(blockRange.count)
        let source = Self.offsets(of: needle, in: Self.straightened(Array(bytes)))
        guard source.count > 1 else { return source.count == 1 }
        let sourceStart = Self.straightened(Array(bytes.prefix(start - blockRange.lowerBound))).count

        var parsed = ParsedText(node: node, source: String(decoding: bytes, as: UTF8.self))
        parsed.append(block)
        guard let nodeStart = parsed.nodeStart else { return false }
        let equals = Self.offsets(of: needle, in: Self.straightened(parsed.bytes))
        let parsedStart = Self.straightened(Array(parsed.bytes.prefix(nodeStart))).count + (trimmed.isEmpty ? 0 : spaces)
        return equals.count == source.count
            && equals.firstIndex(of: parsedStart) == source.firstIndex(of: sourceStart)
            && source.contains(sourceStart)
    }

    /// A block's text as its nodes have it, with what the source writes between them where an equal
    /// of a node's text can hide: code's fences, a link's destination and its title.
    private struct ParsedText {
        var node: any Markup
        var source: String
        var bytes: [UInt8] = []
        /// Where the text of `node` starts.
        var nodeStart: Int?

        mutating func append(_ markup: any Markup) {
            let isNode = markup.isIdentical(to: node)
            switch markup {
            case let text as Markdown.Text:
                if isNode { nodeStart = bytes.count }
                bytes += text.plainText.utf8
            case let code as InlineCode:
                bytes.append(UInt8(ascii: "`"))
                if isNode { nodeStart = bytes.count }
                bytes += Array(code.code.utf8) + [UInt8(ascii: "`")]
            case let html as InlineHTML:
                bytes += html.rawHTML.utf8
            case is SoftBreak, is LineBreak:
                bytes.append(UInt8(ascii: "\n"))
            default:
                for child in markup.children { append(child) }
                let destination = (markup as? Markdown.Link)?.destination ?? (markup as? Markdown.Image)?.source
                if let destination, !destination.isEmpty, source.contains("](" + destination) {
                    bytes += Array(("](" + destination).utf8)
                }
                let title = (markup as? Markdown.Link)?.title ?? (markup as? Markdown.Image)?.title
                if let title, !title.isEmpty, source.contains(title) {
                    bytes += Array("\"\(title)\"".utf8)
                }
                if !(markup is any InlineMarkup) { bytes.append(UInt8(ascii: "\n")) }
            }
        }
    }

    /// `bytes` with the punctuation cmark curls or joins written as in the source.
    private static func straightened(_ bytes: [UInt8]) -> [UInt8] {
        guard bytes.contains(0xE2) else { return bytes }
        var straight: [UInt8] = []
        straight.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0xE2, index + 2 < bytes.count, bytes[index + 1] == 0x80,
               let written = smartPunctuation[Character(Unicode.Scalar(0x2000 + UInt32(bytes[index + 2]) - 0x80)!)]?.first {
                straight += written
                index += 3
            } else {
                straight.append(bytes[index])
                index += 1
            }
        }
        return straight
    }

    private static func offsets(of needle: [UInt8], in bytes: [UInt8]) -> [Int] {
        guard let first = needle.first, needle.count <= bytes.count else { return [] }
        return (0...(bytes.count - needle.count)).filter {
            bytes[$0] == first && bytes[$0..<($0 + needle.count)].elementsEqual(needle)
        }
    }

    /// The source of a soft break shown as a line break, when the span covers it: the newline behind
    /// the text before it, past the spaces a line may end with, when that text's own place is known.
    /// swift-markdown gives a break no range.
    func sourceRun(of softBreak: SoftBreak) -> MarkdownSourceRun? {
        guard softBreak.indexInParent > 0,
              let previous = softBreak.parent?.child(at: softBreak.indexInParent - 1),
              let before = byteRange(of: previous.range),
              range.lowerBound <= before.upperBound, before.upperBound < range.upperBound
        else { return nil }
        var leaf = previous
        // cmark keeps an empty text where a line ends with a space behind another node.
        while (leaf as? Markdown.Text)?.plainText.isEmpty == true, leaf.indexInParent > 0,
              let earlier = leaf.parent?.child(at: leaf.indexInParent - 1) { leaf = earlier }
        while leaf.childCount > 0, let last = leaf.child(at: leaf.childCount - 1) { leaf = last }
        let stretches = (leaf as? Markdown.Text).map { self.stretches(of: $0) }
            ?? (leaf as? InlineCode).map { self.stretches(of: $0) } ?? []
        guard !stretches.isEmpty else { return nil }
        let rest = processedText.utf8.dropFirst(before.upperBound)
        let spaces = rest.prefix { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }.count
        let newline = before.upperBound + spaces
        let ending = rest.dropFirst(spaces).prefix(2)
        let length = ending.elementsEqual([0x0D, 0x0A]) ? 2 : [0x0A, 0x0D].contains(ending.first) ? 1 : 0
        guard length > 0, range.lowerBound <= newline, newline + length <= range.upperBound else { return nil }
        let start = sourceOffset(ofProcessed: newline)
        return MarkdownSourceRun(range: start..<(start + length), isVerbatim: ending.first == 0x0A)
    }

    /// The stretch of an inline code span: the part of the code between its backticks (and the one
    /// space they may hold) that the span covers, none when the source writes it otherwise (a line
    /// break in it).
    func stretches(of node: InlineCode) -> [Stretch] {
        let code = node.code
        guard !code.isEmpty, let reported = byteRange(of: node.range) else { return [] }
        let utf8 = processedText.utf8
        let bytes = Array(utf8.dropFirst(reported.lowerBound).prefix(reported.count))
        let fence = bytes.prefix { $0 == UInt8(ascii: "`") }.count
        for start in [fence, fence + 1] where bytes.dropFirst(start).starts(with: code.utf8) {
            let rest = bytes.dropFirst(start + code.utf8.count)
            guard rest.allSatisfy({ $0 == UInt8(ascii: "`") || $0 == UInt8(ascii: " ") }) else { continue }
            let lower = reported.lowerBound + start
            let first = Self.characterBoundary(in: code[...], utf8Offset: range.lowerBound - lower, roundingUp: false)
            let last = Self.characterBoundary(in: code[...], utf8Offset: range.upperBound - lower, roundingUp: true)
            guard first < last, isPlaced(code, of: node, at: lower) else { return [] }
            let offset = lower + code.utf8.distance(from: code.startIndex, to: first)
            return [Stretch(
                text: first..<last, processed: offset..<(offset + code[first..<last].utf8.count), isVerbatim: true
            )]
        }
        return []
    }

    /// The stretches of a node that differs from its source only by cmark's smart punctuation (`'`
    /// and `"` curled, `--` and `---` as dashes, `...` as an ellipsis), which is on in
    /// `MarkdownView`'s parse: each character is matched to the source bytes it came from. Nil when
    /// the node differs in any other way (escapes, entities, a column cmark misreports).
    private func punctuationStretches(in plainText: String, reported: Range<Int>) -> [Stretch]? {
        let utf8 = processedText.utf8
        guard reported.upperBound <= utf8.count else { return nil }
        let source = Array(utf8[utf8.index(utf8.startIndex, offsetBy: reported.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: reported.upperBound)])
        var cursor = 0
        var stretches: [Stretch] = []
        for index in plainText.indices {
            let character = plainText[index]
            let literal = Array(String(character).utf8)
            var matched: Int?
            var isVerbatim = false
            if source.count - cursor >= literal.count, source[cursor..<(cursor + literal.count)].elementsEqual(literal) {
                matched = literal.count
                isVerbatim = true
            } else if let candidates = Self.smartPunctuation[character] {
                matched = candidates.first { candidate in
                    source.count - cursor >= candidate.count
                        && source[cursor..<(cursor + candidate.count)].elementsEqual(candidate)
                }?.count
            }
            guard let matched else { return nil }
            let end = plainText.index(after: index)
            let processed = (reported.lowerBound + cursor)..<(reported.lowerBound + cursor + matched)
            cursor += matched
            if isVerbatim, let last = stretches.last, last.isVerbatim {
                stretches[stretches.count - 1].text = last.text.lowerBound..<end
                stretches[stretches.count - 1].processed = last.processed.lowerBound..<processed.upperBound
            } else {
                stretches.append(Stretch(text: index..<end, processed: processed, isVerbatim: isVerbatim))
            }
        }
        // Only a hard break's trailing spaces may follow the text.
        guard source[cursor...].allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }) else { return nil }
        return stretches
    }

    /// What cmark's smart punctuation writes for the ASCII it replaces.
    private static let smartPunctuation: [Character: [[UInt8]]] = [
        "\u{2018}": [Array("'".utf8)],
        "\u{2019}": [Array("'".utf8)],
        "\u{201C}": [Array("\"".utf8)],
        "\u{201D}": [Array("\"".utf8)],
        "\u{2013}": [Array("--".utf8)],
        "\u{2014}": [Array("---".utf8)],
        "\u{2026}": [Array("...".utf8)],
    ]

    /// The bytes of `reported` that hold `plainText`: all of them when they are the text, or
    /// their start when only spaces and tabs follow it (cmark's range of the text before a hard
    /// break covers the break's trailing spaces). Nil otherwise: escapes and entities, whose
    /// source is longer than their text, and a column cmark misreports (a lazy continuation
    /// line, `> a\nb`; the line after a backslash hard break), which this does not search for.
    func verbatim(_ plainText: String, in reported: Range<Int>) -> Range<Int>? {
        let needle = plainText.utf8
        let count = needle.count
        guard count <= reported.count else { return nil }
        let utf8 = processedText.utf8
        let lower = utf8.index(utf8.startIndex, offsetBy: reported.lowerBound)
        let textEnd = utf8.index(lower, offsetBy: count)
        let upper = utf8.index(lower, offsetBy: reported.count)
        guard utf8[lower..<textEnd].elementsEqual(needle),
              utf8[textEnd..<upper].allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") })
        else { return nil }
        return reported.lowerBound..<(reported.lowerBound + count)
    }

    /// `text` with ``color`` as the background of `highlightedRange` clamped to `bounds`, and each of
    /// `stretches` inside it tagged with the source it came from (`MarkdownSourceRun`), which
    /// `markdownHighlightFocus(_:)` finds a word by.
    func attributed(
        _ text: String,
        bounds: Range<String.Index>? = nil,
        highlightedRange: Range<String.Index>?,
        stretches: [Stretch] = []
    ) -> AttributedString {
        let bounds = bounds ?? text.startIndex..<text.endIndex
        var attributed = AttributedString(text[bounds])
        guard let highlighted = highlightedRange?.clamped(to: bounds), !highlighted.isEmpty else { return attributed }
        func attributedRange(_ range: Range<String.Index>) -> Range<AttributedString.Index> {
            let characters = attributed.characters
            let start = characters.index(characters.startIndex, offsetBy: text[bounds.lowerBound..<range.lowerBound].count)
            return start..<characters.index(start, offsetBy: text[range].count)
        }
        attributed[attributedRange(highlighted)].backgroundColor = color
        for stretch in stretches {
            let piece = stretch.text.clamped(to: highlighted)
            guard !piece.isEmpty else { continue }
            var processed = stretch.processed
            if stretch.isVerbatim {
                let lower = processed.lowerBound + text.utf8.distance(from: stretch.text.lowerBound, to: piece.lowerBound)
                processed = lower..<(lower + text[piece].utf8.count)
            }
            let start = sourceOffset(ofProcessed: processed.lowerBound)
            attributed[attributedRange(piece)][AttributeScopes.MarkdownViewAttributeScope.SourceRunAttribute.self] =
                MarkdownSourceRun(range: start..<(start + processed.count), isVerbatim: stretch.isVerbatim)
        }
        return attributed
    }

    // MARK: Coordinates

    /// A 1-based line and 1-based UTF-8 column as an offset into `processedText`.
    func offset(of location: SourceLocation) -> Int? {
        guard location.line >= 1, location.column >= 1,
              location.line <= lineStarts.count
        else { return nil }
        let offset = lineStarts[location.line - 1] + location.column - 1
        return offset <= processedText.utf8.count ? offset : nil
    }

    /// Line starts as cmark counts lines: after `\n`, `\r\n` or a lone `\r`.
    static func lineStarts(of text: String) -> [Int] {
        var starts = [0]
        var previousWasCR = false
        var offset = 0
        for byte in text.utf8 {
            offset += 1
            if byte == UInt8(ascii: "\n") {
                if previousWasCR { starts[starts.count - 1] = offset } else { starts.append(offset) }
                previousWasCR = false
            } else if byte == UInt8(ascii: "\r") {
                starts.append(offset)
                previousWasCR = true
            } else {
                previousWasCR = false
            }
        }
        return starts
    }

    /// Where an offset into `processedText` that lies in no placeholder is in the source text.
    func sourceOffset(ofProcessed offset: Int) -> Int {
        guard let before = replacements.last(where: { $0.processed.upperBound <= offset }) else { return offset }
        return before.source.upperBound + (offset - before.processed.upperBound)
    }

    /// The formulas `processedText` holds placeholders for, in order. Not complete when one does not
    /// line up with the source (a literal copy of a formula's placeholder): the ones before it stand.
    static func replacements(
        sourceText: String,
        processedText: String,
        mathContext: MarkdownMathContext?
    ) -> (replacements: [Replacement], isComplete: Bool) {
        let sourceUTF8 = sourceText.utf8
        let processedUTF8 = processedText.utf8
        guard !sourceUTF8.elementsEqual(processedUTF8), let mathContext else { return ([], true) }

        var replacements: [Replacement] = []
        var cursor = (source: 0, processed: 0)
        for segment in MarkdownMathPreprocessor.placeholderSegments(in: processedText) {
            let match = segment.match
            let storage = match.kind == .inline
                ? mathContext.inlineMathStorage
                : mathContext.displayMathStorage
            // Text that merely looks like a placeholder was in the source verbatim.
            guard let matchedText = storage[match.identifier] else { continue }

            let placeholderStart = processedUTF8.distance(
                from: processedUTF8.startIndex, to: segment.range.lowerBound
            )
            let placeholderEnd = processedUTF8.distance(
                from: processedUTF8.startIndex, to: segment.range.upperBound
            )
            let mathStart = cursor.source + (placeholderStart - cursor.processed)
            let mathEnd = mathStart + matchedText.utf8.count
            guard placeholderStart >= cursor.processed, mathEnd <= sourceUTF8.count else {
                return (replacements, false)
            }
            let mathStartIndex = sourceUTF8.index(sourceUTF8.startIndex, offsetBy: mathStart)
            let mathEndIndex = sourceUTF8.index(sourceUTF8.startIndex, offsetBy: mathEnd)
            guard sourceUTF8[mathStartIndex..<mathEndIndex].elementsEqual(matchedText.utf8) else {
                return (replacements, false)
            }
            replacements.append(
                Replacement(processed: placeholderStart..<placeholderEnd, source: mathStart..<mathEnd)
            )
            cursor = (mathEnd, placeholderEnd)
        }
        return (replacements, true)
    }

    /// Maps UTF-8 offsets into the source text onto the processed text. Unchanged stretches map
    /// 1:1; a bound inside a math replacement snaps outward to its placeholder. Nil for a range that
    /// ends after the last formula that lines up when a later one does not.
    static func processedRange(
        for sourceRange: Range<Int>,
        sourceCount: Int,
        processedCount: Int,
        replacements: [Replacement],
        isComplete: Bool
    ) -> Range<Int>? {
        let lowerBound = min(max(sourceRange.lowerBound, 0), sourceCount)
        let upperBound = min(max(sourceRange.upperBound, lowerBound), sourceCount)
        // An empty span stays empty: snapping bounds out to a formula would grow it.
        guard lowerBound < upperBound else { return lowerBound..<lowerBound }

        // The first formula that ends after (for the upper bound: at or after) the bound decides:
        // before it the text maps 1:1, inside it the bound takes the placeholder's edge.
        let atLower = replacements.first { lowerBound < $0.source.upperBound }
        let atUpper = replacements.first { upperBound <= $0.source.upperBound }
        guard isComplete || atUpper != nil else { return nil }
        let last = replacements.last
        func mapped(_ bound: Int, at formula: Replacement?, inside: KeyPath<Range<Int>, Int>) -> Int {
            guard let formula else {
                return bound - (last?.source.upperBound ?? 0) + (last?.processed.upperBound ?? 0)
            }
            guard bound > formula.source.lowerBound else {
                return formula.processed.lowerBound - (formula.source.lowerBound - bound)
            }
            return formula.processed[keyPath: inside]
        }
        let lower = mapped(lowerBound, at: atLower, inside: \.lowerBound)
        let upper = mapped(upperBound, at: atUpper, inside: \.upperBound)
        guard lower <= upper, upper <= processedCount else { return nil }
        return lower..<upper
    }

    /// The `Character` boundary at or before (or, rounding up, at or after) a UTF-8 offset.
    static func characterBoundary(
        in text: Substring,
        utf8Offset: Int,
        roundingUp: Bool
    ) -> String.Index {
        let utf8 = text.utf8
        guard utf8Offset < utf8.count else { return text.endIndex }
        let target = utf8.index(utf8.startIndex, offsetBy: max(utf8Offset, 0))
        var boundary = text.startIndex
        while boundary < text.endIndex {
            let next = text.index(after: boundary)
            if next > target { break }
            boundary = next
        }
        if boundary == target || !roundingUp { return boundary }
        return text.index(after: boundary)
    }
}

extension View {
    /// Hands the resolved highlight to nested renderers (lists, headings), which read the
    /// configuration from the environment. Only the highlight fields change, so styling a custom
    /// style set inside the content survives; the source span is cleared so a `MarkdownView`
    /// nested in the content does not apply it to its own, different source.
    func markdownResolvedHighlight(_ highlight: MarkdownResolvedHighlight?) -> some View {
        transformEnvironment(\.markdownRendererConfiguration) { configuration in
            configuration.resolvedHighlight = highlight
            configuration.highlightedSpan = nil
        }
    }
}

extension MarkdownRendererConfiguration {
    /// The configuration a `MarkdownView` renders `parseResult` with: its highlighted span
    /// resolved against that document, and the source span cleared so a `MarkdownView` nested in
    /// the content (inside a custom renderer) does not apply it to its own, different source.
    func resolvingHighlight(against parseResult: MarkdownParseResult) -> Self {
        var configuration = self
        configuration.resolvedHighlight = highlightedSpan.flatMap {
            MarkdownResolvedHighlight($0, parseResult: parseResult)
        }
        configuration.highlightedSpan = nil
        return configuration
    }
}
