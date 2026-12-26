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
    /// Where a line of `processedText` ends with a backslash: the offset of its newline.
    private var backslashLineEnds: [Int]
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
        var previous: UInt8?
        self.backslashLineEnds = processedText.utf8.enumerated().compactMap { offset, byte in
            defer { previous = byte }
            return previous == UInt8(ascii: "\\") && (byte == 0x0A || byte == 0x0D) ? offset : nil
        }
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
        guard !plainText.isEmpty, let reported = placedRange(of: node) else { return [] }
        if let bytes = verbatim(plainText, in: reported) {
            return [Stretch(text: plainText.startIndex..<plainText.endIndex, processed: bytes, isVerbatim: true)]
        }
        return punctuationStretches(in: plainText, reported: reported) ?? []
    }

    /// The bytes a node covers, nil where cmark's position can't be relied on: `verbatim` alone would
    /// take an equal text elsewhere. A paragraph's lines are reported as if each began in its first
    /// line's column, and neither a backslash hard break nor a link definition in front of the text
    /// is counted as a line.
    private func placedRange(of node: any Markup) -> Range<Int>? {
        guard let nodeRange = node.range, let reported = byteRange(of: nodeRange) else { return nil }
        var ancestor = node.parent
        while let inline = ancestor, !(inline is any BlockMarkup) || inline.range == nil { ancestor = inline.parent }
        guard let block = ancestor, let start = block.range?.lowerBound, let blockRange = byteRange(of: block.range)
        else { return nil }

        for line in Set([nodeRange.lowerBound.line, nodeRange.upperBound.line]) where line > start.line {
            let content = processedText.utf8.dropFirst(lineStarts[line - 1])
            let prefix = content.prefix(start.column - 1)
            guard prefix.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") || $0 == UInt8(ascii: ">") }),
                  let first = content.dropFirst(start.column - 1).first, first != UInt8(ascii: " "), first != UInt8(ascii: "\t")
            else { return nil }
        }
        let firstLine = processedText.utf8.dropFirst(blockRange.lowerBound).prefix { $0 != 0x0A && $0 != 0x0D }
        if firstLine.first == UInt8(ascii: "["), String(decoding: firstLine, as: UTF8.self).contains("]:"),
           (block.child(at: 0) as? Markdown.Text)?.plainText.hasPrefix("[") != true {
            return nil
        }
        if backslashLineEnds.contains(where: { blockRange.contains($0) }) {
            let lower = start.line + Self.lineBreaks(before: node)
            guard nodeRange.lowerBound.line == lower,
                  nodeRange.upperBound.line == lower + Self.lineBreaks(in: node)
            else { return nil }
        }
        return reported
    }

    /// The line breaks of a block's text in front of a node.
    private static func lineBreaks(before node: any Markup) -> Int {
        var count = 0
        var node = node
        while !(node is any BlockMarkup), let parent = node.parent {
            count += parent.children.prefix(node.indexInParent).reduce(0) { $0 + lineBreaks(in: $1) }
            node = parent
        }
        return count
    }

    private static func lineBreaks(in node: any Markup) -> Int {
        if node is SoftBreak || node is LineBreak { return 1 }
        return node.children.reduce(0) { $0 + lineBreaks(in: $1) }
    }

    /// The source of a soft break shown as a line break, when the span covers it: the newline behind
    /// the text before it, past the spaces a line may end with. swift-markdown gives a break no range.
    func sourceRun(of softBreak: SoftBreak) -> MarkdownSourceRun? {
        guard softBreak.indexInParent > 0,
              let previous = softBreak.parent?.child(at: softBreak.indexInParent - 1),
              let reported = byteRange(of: previous.range), reported.upperBound < range.upperBound,
              let before = placedRange(of: previous)
        else { return nil }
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
        guard !code.isEmpty, let reported = placedRange(of: node) else { return [] }
        let utf8 = processedText.utf8
        let bytes = Array(utf8.dropFirst(reported.lowerBound).prefix(reported.count))
        let fence = bytes.prefix { $0 == UInt8(ascii: "`") }.count
        for start in [fence, fence + 1] where bytes.dropFirst(start).starts(with: code.utf8) {
            let rest = bytes.dropFirst(start + code.utf8.count)
            guard rest.allSatisfy({ $0 == UInt8(ascii: "`") || $0 == UInt8(ascii: " ") }) else { continue }
            let lower = reported.lowerBound + start
            let first = Self.characterBoundary(in: code[...], utf8Offset: range.lowerBound - lower, roundingUp: false)
            let last = Self.characterBoundary(in: code[...], utf8Offset: range.upperBound - lower, roundingUp: true)
            guard first < last else { return [] }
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
