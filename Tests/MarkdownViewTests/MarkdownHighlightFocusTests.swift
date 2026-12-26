import Markdown
import SwiftUI
import Testing

@testable import MarkdownView

/// numen fork: `markdownHighlightFocus(_:)` finds a source range inside the highlighted span in the
/// displayed text, exactly or not at all, and draws it without evaluating the text again.
@MainActor
@Suite("Markdown Highlight Focus")
struct MarkdownHighlightFocusTests {
    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var markdown: String
        /// The highlighted span; the whole markdown when nil.
        var sentence: String?
        var word: String
        /// The displayed stretches the word marks.
        var marks: [String]
        var testDescription: String { name }
    }

    nonisolated static let cases: [Case] = [
        Case(name: "plain", markdown: "Il pleut ici.", word: "pleut", marks: ["pleut"]),
        Case(name: "bold", markdown: "Il **pleut** ici.", word: "pleut", marks: ["pleut"]),
        Case(name: "across bold", markdown: "Il **ple**ut ici.", word: "ple**ut", marks: ["pleut"]),
        Case(name: "link label", markdown: "Voir [la doc](https://a.b) ici.", word: "doc", marks: ["doc"]),
        Case(name: "outside the sentence", markdown: "Un. Deux.", sentence: "Un.", word: "Deux", marks: []),
        Case(name: "half in the sentence", markdown: "Un deux.", sentence: "Un de", word: "deux", marks: ["de"]),
        Case(name: "after multibyte text", markdown: "Été 👩🏽‍💻, déjà là.", word: "déjà", marks: ["déjà"]),
        Case(name: "smart apostrophe", markdown: "He said \"don't go\".", word: "don't", marks: ["don\u{2019}t"]),
        Case(name: "after a dash", markdown: "One -- two \"three\".", word: "three", marks: ["three"]),
        Case(name: "inline code", markdown: "Run `git log` now.", word: "log", marks: ["log"]),
        Case(name: "padded inline code", markdown: "Run `` a`b `` now.", word: "a`b", marks: ["a`b"]),
        Case(name: "escape", markdown: "A \\* b word.", word: "word", marks: []),
        Case(name: "entity", markdown: "R&amp;D word.", word: "word", marks: []),
        Case(name: "Chinese", markdown: "今天**天气**很好。", word: "天气", marks: ["天气"]),
        Case(
            name: "right to left, after an isolate", markdown: "הרץ `--all` עכשיו מיד.", word: "עכשיו", marks: ["עכשיו"]),
        Case(
            name: "right to left, inside an isolate", markdown: "הרץ `--all` עכשיו.", word: "--all", marks: ["--all"]),
    ]

    @Test("A word is found exactly or not at all", .tags(.rendering), arguments: cases)
    func placesTheWord(_ row: Case) throws {
        let displayed = try displayedMarks(row)
        #expect(displayed == row.marks)
    }

    @Test("A formula before the word does not move it", .tags(.rendering, .math))
    func afterMath() throws {
        let markdown = "The sum $x^2 + y^2$ is big.\n\nIt $z$ is.\n\nThe next word."
        #expect(try displayedMarks(Case(name: "", markdown: markdown, word: "next", marks: []), block: 2, math: true) == ["next"])
    }

    @Test("A plain text marks any part of itself", .tags(.rendering))
    func plainText() {
        let text = "Été là."
        let origins = MarkdownFocusOrigins(plainText: text)
        #expect(origins.displayedRanges(of: MarkdownHighlightedSpanTests.bytes(of: "là", in: text)) == [4..<6])
        #expect(origins.displayedRanges(of: 90..<95).isEmpty)
        #expect(MarkdownFocusOrigins(plainText: "").isEmpty)
    }

    private func displayedMarks(_ row: Case, block: Int = 0, math: Bool = false) throws -> [String] {
        let result = MarkdownDocumentParser.parse(
            MarkdownParseRequest(
                sourceText: row.markdown, mathContext: math ? MarkdownMathContext() : nil, elementRenderers: []
            )
        )
        var configuration = MarkdownRendererConfiguration()
        configuration.highlightedSpan = MarkdownHighlightedSpan(
            range: MarkdownHighlightedSpanTests.bytes(of: row.sentence ?? row.markdown, in: row.markdown), color: .red
        )
        var renderer = MarkdownViewRenderer(
            configuration: configuration.resolvingHighlight(against: result), mathContext: result.mathContext,
            elementRenderers: []
        )
        let node = try #require(result.document.child(at: block))
        let text = try #require(renderer.visit(node).asAttributedString)
        let displayed = MarkdownBidiIsolation.isolated(text, layoutDirection: .leftToRight)
        let units = Array(String(displayed.characters).utf16)
        return MarkdownFocusOrigins(text: text, displayed: displayed)
            .displayedRanges(of: MarkdownHighlightedSpanTests.bytes(of: row.word, in: row.markdown))
            .map { String(decoding: units[$0], as: UTF16.self) }
    }

    #if os(macOS)
    @MainActor
    private final class Captured {
        var layout: Text.Layout?
        var focused: Range<Int>?
        var asked = 0
    }

    /// The layout's character indices count UTF-16 units from the text's first: the rectangles sit on
    /// the characters asked for, on their line.
    @Test("The mark sits on its characters", .tags(.rendering))
    func rectangles() throws {
        let text = "\u{2066}a\u{2069} 👩🏽‍💻 été\nsecond line here"
        func layout(_ text: String) throws -> Text.Layout {
            let captured = Captured()
            host(
                Text(text).font(.system(size: 20, design: .monospaced)).fixedSize()
                    .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                        Color.clear.onAppear { captured.layout = layouts.first?.layout }
                    }
            )
            return try #require(captured.layout)
        }
        let advance = try #require(layout("m").first).typographicBounds.width
        let whole = try layout(text)
        func rects(_ word: String) throws -> [CGRect] {
            let range = try #require(text.range(of: word))
            let lower = text.utf16.distance(from: text.startIndex, to: range.lowerBound)
            return MarkdownFocusLayout.rects(for: lower..<(lower + word.utf16.count), in: whole)
        }
        let line = try #require(rects("line").first)
        #expect(try rects("line").count == 1)
        #expect(abs(line.minX - 7 * advance) < 1)
        #expect(abs(line.width - 4 * advance) < 1)
        let accented = try #require(rects("été").first)
        #expect(abs(accented.width - 3 * advance) < 1)
        #expect(accented.maxY <= line.minY + 1)
        #expect(abs(accented.maxX - whole[0].typographicBounds.rect.maxX) < 1)
        #expect(try rects("été\nsecond").count == 2)
        #expect(MarkdownFocusLayout.rects(for: 900..<910, in: whole).isEmpty)
    }

    @Observable @MainActor
    private final class Reading {
        var word: Range<Int>?
    }

    /// Moving the focus asks for its range again and evaluates nothing around the `MarkdownView`.
    @Test("A step evaluates the mark alone", .tags(.rendering))
    func stepsAlone() {
        let markdown = "Il pleut **ici** et là."
        let reading = Reading()
        let asked = Captured()
        let bodies = Captured()
        struct Host: View {
            let markdown: String
            let focus: MarkdownHighlightFocus
            let bodies: Captured
            var body: some View {
                bodies.asked += 1
                return MarkdownView(markdown)
                    .markdownHighlightedSpan(MarkdownHighlightedSpan(range: 0..<markdown.utf8.count))
                    .markdownHighlightFocus(focus)
            }
        }
        let focus = MarkdownHighlightFocus(id: 1, color: .orange) {
            asked.asked += 1
            return reading.word
        }
        let step = host(Host(markdown: markdown, focus: focus, bodies: bodies))
        let before = bodies.asked
        #expect(before > 0)
        for word in ["pleut", "ici", "et"] {
            asked.asked = 0
            reading.word = MarkdownHighlightedSpanTests.bytes(of: word, in: markdown)
            step()
            #expect(asked.asked == 1, "\(word)")
        }
        #expect(bodies.asked == before)
    }

    /// Hosts `view` in a window off screen and lays it out; the result lays it out again.
    @discardableResult
    private func host(_ view: some View) -> () -> Void {
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 600, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        let settle = {
            for _ in 0..<3 {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            }
            _ = window
        }
        settle()
        return settle
    }
    #endif
}
