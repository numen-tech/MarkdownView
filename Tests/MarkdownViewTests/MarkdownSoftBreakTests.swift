import Markdown
import SwiftUI
import Testing

@testable import MarkdownView

/// numen fork (gemma4-qat#3123): `markdownPreservesSoftBreaks(_:)` shows a soft break as a line break.
@MainActor
@Suite("Markdown Soft Breaks")
struct MarkdownSoftBreakTests {
    @Test("A soft break is a line break when preserved, and a space when not", .tags(.rendering))
    func text() throws {
        let rows: [(name: String, markdown: String, preserved: String, joined: String)] = [
            ("one item per line", "January: 31\nFebruary: 28\nMarch: 31", "January: 31\nFebruary: 28\nMarch: 31", "January: 31 February: 28 March: 31"),
            ("bold lead line", "**1. Lead**\nThe rest.", "1. Lead\nThe rest.", "1. Lead The rest."),
            ("inside emphasis and a link", "*one\ntwo* [three\nfour](https://x.org)", "one\ntwo three\nfour", "one two three four"),
            ("a hard break beside a soft one", "one  \ntwo\nthree", "one\ntwo\nthree", "one\ntwo three"),
            ("a tag that ended the line", "one<br>\ntwo", "one<br>two", "one<br> two"),
            ("inline code across two lines", "`a\nb` c", "a b c", "a b c"),
            ("paragraphs stay apart", "one\ntwo\n\nthree", "one\ntwo\n\nthree", "one two\n\nthree"),
        ]
        for row in rows {
            for (preserves, expected) in [(true, row.preserved), (false, row.joined)] {
                let rendered = visit(row.markdown, preserves: preserves).asAttributedString
                #expect(rendered.map { String($0.characters) } == expected, "\(row.name), preserves: \(preserves)")
            }
        }
    }

    @Test("A highlight over a preserved break marks both lines and not the break", .tags(.rendering))
    func highlight() throws {
        let markdown = "First line\nsecond line."
        let parsed = parse(markdown)
        var configuration = MarkdownRendererConfiguration()
        configuration.preservesSoftBreaks = true
        configuration.highlightedSpan = MarkdownHighlightedSpan(range: 6..<17, color: .red)
        let renderer = MarkdownViewRenderer(
            configuration: configuration.resolvingHighlight(against: parsed), mathContext: nil, elementRenderers: [])
        let text = try #require(renderer.visitDocument(parsed.document).asAttributedString)
        let marked = text.runs.filter { $0.backgroundColor == .red }.map { String(text[$0.range].characters) }
        #expect(marked == ["line", "second"])
    }

    @Test("A word is found on either side of a preserved break, and the break leads to its newline", .tags(.rendering))
    func focus() throws {
        let rows: [(name: String, markdown: String, sentence: String, marks: [(word: String, shown: [String])])] = [
            ("a sentence over two lines", "Deep blue\nwaves roll. More.", "Deep blue\nwaves roll.",
             [("blue", ["blue"]), ("waves", ["waves"]), ("blue\nwaves", ["blue\nwaves"]), ("More", [])]),
            ("behind a bold lead line and a space", "Été.\n\n**Lead:** \nThe rest.", "**Lead:** \nThe rest.",
             [("Lead", ["Lead"]), ("rest", ["rest"]), ("\n", ["\n"])]),
            ("in a quote", "> one\n> two", "one\n> two", [("one\n> two", ["one\ntwo"])]),
            ("behind a backslash break in emphasis", "*A\\\nxx\ny*\nz", "*A\\\nxx\ny*\nz", [("A", ["A"]), ("xx\ny", ["xx\n"]), ("z", [])]),
            ("past the sentence's end", "One.\nTwo.", "One.", [("One", ["One"]), ("\n", [])]),
        ]
        for row in rows {
            let parsed = parse(row.markdown)
            var configuration = MarkdownRendererConfiguration()
            configuration.preservesSoftBreaks = true
            configuration.highlightedSpan = MarkdownHighlightedSpan(
                range: MarkdownHighlightedSpanTests.bytes(of: row.sentence, in: row.markdown), color: .red)
            var renderer = MarkdownViewRenderer(
                configuration: configuration.resolvingHighlight(against: parsed), mathContext: nil, elementRenderers: [])
            var block = try #require(parsed.document.child(at: parsed.document.childCount - 1))
            if block is BlockQuote { block = try #require(block.child(at: 0)) }
            let text = try #require(renderer.visit(block).asAttributedString)
            let units = Array(String(text.characters).utf16)
            let origins = MarkdownFocusOrigins(text: text, displayed: text)
            let start = try #require(row.markdown.range(of: row.sentence)).lowerBound
            for (word, shown) in row.marks {
                let range = try #require(row.markdown.range(of: word, range: start..<row.markdown.endIndex))
                let lower = row.markdown.utf8.distance(from: row.markdown.startIndex, to: range.lowerBound)
                let marks = origins.displayedRanges(of: lower..<(lower + word.utf8.count))
                    .map { String(decoding: units[$0], as: UTF16.self) }
                #expect(marks == shown, "\(row.name): \(word.debugDescription)")
            }
        }
    }

    @Test("An isolate left open ends at a preserved soft break", .tags(.rendering))
    func direction() {
        let markdown = "\u{2067}**abc**\nمرحبا"
        #expect(visit(markdown, preserves: true).direction == .rightToLeft)
        #expect(visit(markdown, preserves: false).direction == nil)
    }

    @Test("Beside a view, each line of text starts a row of its own", .tags(.rendering, .math))
    func rows() {
        // A formula stands as "$"; "|" marks the start of a row.
        let view = MarkdownNodeView { Color.red }
        let table: [(name: String, contents: [String], expected: String)] = [
            ("no break", ["Take ", "$", " now"], "Take $ now"),
            ("a lead line, then a formula", ["Result:\n", "$", "."], "Result:|$."),
            ("lines before stay one text", ["one\ntwo\nthree ", "$"], "one\ntwo|three $"),
            ("lines after stay one text", ["$", " one\ntwo\nthree"], "$ one|two\nthree"),
            ("a formula on every line", ["a ", "$", "\nb ", "$", "\nc ", "$"], "a $|b $|c $"),
            ("only a break between two", ["$", "\n", "$"], "$|$"),
            ("a line break tag", ["$", "<br>", "$"], "$|$"),
            ("text between two breaks", ["$", "\nwhere\n", "$"], "$|where|$"),
        ]
        for row in table {
            let tag = MarkdownNodeView(AttributedString("<br>", attributes: AttributeContainer().isHTML(true)))
            let result = MarkdownNodeView.rows(of: row.contents.map { $0 == "$" ? view : $0 == "<br>" ? tag : MarkdownNodeView($0) })
            let shown = result.contents.enumerated().map { index, node in
                (result.starts.contains(index) ? "|" : "") + (node.asAttributedString.map { String($0.characters) } ?? "$")
            }
            #expect(shown.joined() == row.expected, "\(row.name)")
        }
    }

    @Test("Beside a view, an empty line is as high as a line of text", .tags(.rendering))
    func emptyRows() {
        func height(_ content: some View) -> CGFloat {
            let renderer = ImageRenderer(content: content)
            renderer.proposedSize = ProposedViewSize(width: 300, height: nil)
            var height = CGFloat.zero
            renderer.render { size, _ in height = size.height }
            return height
        }
        // The rows from top to bottom: "$" holds a box and is 40 points high, "." is a line of text.
        // Dots side by side are the lines of one text; rows are 8 points apart.
        let table: [(name: String, markdown: String, preserved: String, joined: String)] = [
            ("one break", "$\\\n$", "$|$", "$|$"),
            ("two breaks", "$\\\n\\\n$", "$|.|$", "$|.|$"),
            ("three breaks", "$\\\n\\\n\\\n$", "$|..|$", "$|..|$"),
            ("two breaks as spaces and a tag", "$  \n<br>$", "$|.|$", "$|.|$"),
            ("a break at the start", "\\\n$", ".|$", ".|$"),
            ("two breaks at the start", "\\\n\\\n$", "..|$", "..|$"),
            ("a break at the end", "$<br>", "$|.", "$|."),
            ("an empty line under a line", "one\\\n\\\n$", "..|$", "..|$"),
            ("a line under an empty line", "$\\\n\\\none", "$|..", "$|.."),
            ("a soft break, then a hard one", "$\n\\\n$", "$|.|$", "$|$"),
            ("both around a line", "$\\\n\\\none\n\\\n$", "$|...|$", "$|..|$"),
            ("right to left", "$ مرحبا\\\n\\\nمرحبا $", "$|.|$", "$|.|$"),
        ]
        // Measured, as a text of several lines isn't a multiple of one line on every platform.
        func text(lines: Int) -> CGFloat { height(Text(Array(repeating: "x", count: lines).joined(separator: "\n"))) }
        for row in table {
            for (preserves, rows) in [(true, row.preserved), (false, row.joined)] {
                let expected = rows.split(separator: "|").map { $0 == "$" ? 40 : text(lines: $0.count) }
                let view = MarkdownView(row.markdown.replacing("$", with: "![](box:a)"))
                    .markdownPreservesSoftBreaks(preserves)
                    .markdownElementRenderer(.image(BoxRenderer(), urlScheme: "box"))
                let spacing = CGFloat(expected.count - 1) * 8
                #expect(
                    abs(height(view) - expected.reduce(spacing, +)) < 1,
                    "\(row.name), preserves: \(preserves): \(height(view)), not \(rows)")
            }
        }
    }

    @Test("A forced row lies under the one before it, and the widest row is the width", .tags(.rendering))
    func forcedRowLayout() {
        let flow = FlowLayout(verticleSpacing: 8, rowStarts: [2]) {
            Color.red.frame(width: 30, height: 10)
            Color.red.frame(width: 20, height: 10)
            Color.red.frame(width: 40, height: 10)
        }
        let renderer = ImageRenderer(content: flow)
        renderer.proposedSize = ProposedViewSize(width: 200, height: nil)
        var size = CGSize.zero
        renderer.render { rendered, _ in size = rendered }
        #expect(size == CGSize(width: 50, height: 28))
    }

    private func parse(_ markdown: String) -> MarkdownParseResult {
        MarkdownDocumentParser.parse(MarkdownParseRequest(sourceText: markdown, mathContext: nil, elementRenderers: []))
    }

    private func visit(_ markdown: String, preserves: Bool) -> MarkdownNodeView {
        var configuration = MarkdownRendererConfiguration()
        configuration.preservesSoftBreaks = preserves
        return MarkdownViewRenderer(configuration: configuration, mathContext: nil, elementRenderers: [])
            .visitDocument(parse(markdown).document)
    }
}

private struct BoxRenderer: MarkdownImageRenderer {
    func makeBody(configuration: Configuration) -> some View {
        Color.red.frame(width: 30, height: 40)
    }
}
