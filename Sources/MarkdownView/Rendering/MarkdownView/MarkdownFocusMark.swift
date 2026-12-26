//
//  MarkdownFocusMark.swift
//  MarkdownView (numen-tech fork)
//

import SwiftUI

/// Where a highlighted run of rendered text came from.
struct MarkdownSourceRun: Hashable, Sendable {
    /// UTF-8 offsets into the markdown source.
    var range: Range<Int>
    /// The run's bytes are the source's; false for a character that stands for all of `range`
    /// (smart punctuation).
    var isVerbatim: Bool
}

/// Draws the ``MarkdownHighlightFocus`` behind one text. Without a focus in the environment the text
/// is left alone: reading its layout has a cost.
struct MarkdownFocusMark: ViewModifier {
    var focus: MarkdownHighlightFocus?
    /// Asked for only with a focus.
    var origins: () -> MarkdownFocusOrigins

    func body(content: Content) -> some View {
        if let focus {
            let origins = origins()
            content.backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                if !origins.isEmpty, let layout = layouts.first {
                    MarkdownFocusMarkView(focus: focus, origins: origins, layout: layout)
                }
            }
        } else {
            content
        }
    }
}

/// The mark: the one view that asks for the focused range.
private struct MarkdownFocusMarkView: View {
    var focus: MarkdownHighlightFocus
    var origins: MarkdownFocusOrigins
    var layout: Text.LayoutKey.AnchoredLayout

    var body: some View {
        let ranges = focus.range().map(origins.displayedRanges(of:)) ?? []
        GeometryReader { proxy in
            let rects = ranges.flatMap { MarkdownFocusLayout.rects(for: $0, in: layout.layout) }
            let origin = proxy[layout.origin]
            Path { path in
                for rect in rects {
                    path.addRoundedRect(
                        in: rect.insetBy(dx: -1, dy: 0).offsetBy(dx: origin.x, dy: origin.y),
                        cornerSize: CGSize(width: 3, height: 3)
                    )
                }
            }
            .fill(focus.color)
            if let underline = focus.underlineColor {
                Path { path in
                    for rect in rects {
                        path.addRect(
                            CGRect(x: rect.minX, y: rect.maxY - 2, width: rect.width, height: 2)
                                .offsetBy(dx: origin.x, dy: origin.y)
                        )
                    }
                }
                .fill(underline)
            }
        }
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The runs of one text that can be led back to the source, and where they are displayed.
struct MarkdownFocusOrigins {
    private struct Piece {
        var text: Substring
        var run: MarkdownSourceRun
        /// The piece's first UTF-16 unit in the text, before isolation.
        var start: Int
    }

    private var pieces: [Piece] = []
    /// Where the isolates stand that the displayed text has on top of the text, as UTF-16 offsets
    /// into the text, ascending.
    private var isolates: [Int] = []

    var isEmpty: Bool { pieces.isEmpty }

    init(text: AttributedString, displayed: AttributedString) {
        var start = 0
        for (run, range) in text.runs[AttributeScopes.MarkdownViewAttributeScope.SourceRunAttribute.self] {
            let characters = String(text.characters[range])
            if let run { pieces.append(Piece(text: characters[...], run: run, start: start)) }
            start += characters.utf16.count
        }
        if !pieces.isEmpty {
            isolates = Self.isolates(in: String(displayed.characters), over: String(text.characters))
        }
    }

    /// A text shown as it is.
    init(plainText text: String) {
        guard !text.isEmpty else { return }
        pieces = [Piece(text: text[...], run: MarkdownSourceRun(range: 0..<text.utf8.count, isVerbatim: true), start: 0)]
    }

    /// The displayed text's UTF-16 ranges that render `source`: one per stretch, touching ones joined.
    func displayedRanges(of source: Range<Int>) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for piece in pieces where piece.run.range.overlaps(source) {
            var part = piece.text
            if piece.run.isVerbatim {
                let offset = piece.run.range.lowerBound
                part = piece.text[
                    MarkdownResolvedHighlight.characterBoundary(
                        in: piece.text, utf8Offset: source.lowerBound - offset, roundingUp: false
                    )..<MarkdownResolvedHighlight.characterBoundary(
                        in: piece.text, utf8Offset: source.upperBound - offset, roundingUp: true
                    )
                ]
            }
            guard !part.isEmpty else { continue }
            let lower = piece.start + piece.text.utf16.distance(from: piece.text.startIndex, to: part.startIndex)
            let upper = lower + part.utf16.count
            // Isolates before the first unit push it on; one that closes after the last does not
            // belong to the range.
            let range = (lower + isolateCount(upTo: lower))..<(upper + isolateCount(upTo: upper - 1))
            if let last = ranges.last, last.upperBound == range.lowerBound {
                ranges[ranges.count - 1] = last.lowerBound..<range.upperBound
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }

    /// The isolates that stand before the text's unit at `offset`.
    private func isolateCount(upTo offset: Int) -> Int {
        isolates.prefix { $0 <= offset }.count
    }

    /// `displayed` is `text` with isolates put in and spaces swapped for no-break ones: every unit of
    /// it is the text's next one or an isolate.
    private static func isolates(in displayed: String, over text: String) -> [Int] {
        guard displayed.utf16.count > text.utf16.count else { return [] }
        let added: Set<UInt16> = [0x2066, 0x2069]
        let units = Array(text.utf16)
        var isolates: [Int] = []
        var next = 0
        for unit in displayed.utf16 {
            if added.contains(unit), next >= units.count || units[next] != unit {
                isolates.append(next)
            } else {
                next += 1
            }
        }
        return isolates
    }
}

/// Finds a text range in a laid-out text.
enum MarkdownFocusLayout {
    /// The rectangles that hold `range` (UTF-16 offsets into the text), one per line and unbroken
    /// stretch, in the layout's own space.
    static func rects(for range: Range<Int>, in layout: Text.Layout) -> [CGRect] {
        guard let first = layout.first.flatMap(bounds(of:))?.lowerBound else { return [] }
        let target = first.advanced(by: range.lowerBound)..<first.advanced(by: range.upperBound)
        // Lines ascend: the first one that does not end before the range.
        var low = layout.startIndex
        var high = layout.endIndex
        while low < high {
            let mid = (low + high) / 2
            if let bounds = bounds(of: layout[mid]), bounds.upperBound < target.lowerBound {
                low = mid + 1
            } else {
                high = mid
            }
        }
        var rects: [CGRect] = []
        for line in layout[low...] {
            guard let bounds = bounds(of: line) else { continue }
            if bounds.lowerBound >= target.upperBound { break }
            rects += self.rects(for: target, in: line)
        }
        return rects
    }

    private static func rects(for target: Range<Text.Layout.CharacterIndex>, in line: Text.Layout.Line) -> [CGRect] {
        var rects: [CGRect] = []
        for run in line {
            for glyph in run where glyph.characterIndices.contains(where: target.contains) {
                let rect = glyph.typographicBounds.rect
                if let last = rects.last, abs(rect.minX - last.maxX) < 1 || abs(rect.maxX - last.minX) < 1 {
                    rects[rects.count - 1] = last.union(rect)
                } else {
                    rects.append(rect)
                }
            }
        }
        return rects
    }

    /// The first and last character of a line, whichever way its runs read.
    private static func bounds(of line: Text.Layout.Line) -> ClosedRange<Text.Layout.CharacterIndex>? {
        let ends = line.flatMap { run in
            let indices = run.characterIndices
            return [indices.min(), indices.max()].compactMap(\.self)
        }
        guard let lower = ends.min(), let upper = ends.max() else { return nil }
        return lower...upper
    }
}
