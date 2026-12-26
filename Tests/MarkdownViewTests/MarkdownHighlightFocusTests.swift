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
        Case(name: "inline code partly in the sentence", markdown: "Run `make test` now.", sentence: "test` now.", word: "make", marks: []),
        Case(name: "inline code cut by the sentence", markdown: "Run `make test` now.", sentence: "test` now.", word: "make test", marks: ["test"]),
        Case(name: "before a backslash break", markdown: "A go\\\ngo\ngo", word: "A go", marks: ["A go"]),
        Case(name: "behind two literal backslashes", markdown: "A\\\\\nnext", word: "next", marks: ["next"]),
        Case(name: "behind a hard break of spaces", markdown: "A  \ngo **on**", word: "go **on**", marks: ["go on"]),
        Case(name: "on a quote's lazy line", markdown: "> A\n`x`x`y`", word: "x`y", marks: []),
        Case(name: "a link and its definition", markdown: "[Docs][d]: read this\n\n[d]: https://a.b", word: "read", marks: ["read"]),
        Case(name: "a label its link repeats", markdown: "See [a.b](https://a.b) or `a.b`.", word: "a.b", marks: ["a.b"]),
        Case(name: "a label its link's title repeats", markdown: "[Docs](https://a.b \"Docs\") here", word: "Docs", marks: ["Docs"]),
        Case(name: "equal texts", markdown: "**It's** \"so\", **it's** **it's** *so*.", word: "it's", marks: ["it\u{2019}s"]),
        Case(name: "only the spaces behind it in the sentence", markdown: "It's  \nnext", sentence: "  \nnext", word: "It's", marks: []),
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

    /// Where cmark reports an equal text's place for another one, the mark is on the right one or nowhere.
    @Test("An equal text elsewhere never takes the mark", .tags(.rendering), arguments: [
        "A\\\ngo\ngo",
        "A\\\nto\n*go*\n*go*",
        "A\n    go\\\ngo",
        "`a\nb`\\\ngo\ngo",
        "[a]: b\n[note]\ngo\ngo",
        "[a](\nb)\ngo\ngo",
        ">   A\n    *go* go",
        "> A\n*go* go *go*",
        "Il **go** *go* `go` go.",
    ])
    func equalTexts(_ markdown: String) throws {
        let (displayed, origins) = try focused(Case(name: "", markdown: markdown, word: "go", marks: []))
        let equals = displayed.ranges(of: "go")
        var source = markdown.startIndex..<markdown.endIndex
        for equal in equals {
            let word = try #require(markdown.range(of: "go", range: source))
            source = word.upperBound..<markdown.endIndex
            let bytes = markdown.utf8.distance(from: markdown.startIndex, to: word.lowerBound)
            let lower = displayed.utf16.distance(from: displayed.startIndex, to: equal.lowerBound)
            let marks = origins.displayedRanges(of: bytes..<(bytes + 2))
            #expect(marks.isEmpty || marks == [lower..<(lower + 2)], "\(bytes)")
        }
    }

    @Test("Each of many equal words keeps its place", .tags(.rendering))
    func longParagraph() throws {
        let count = 1_000
        let markdown = String(repeating: "**go** ", count: count)
        let (displayed, origins) = try focused(Case(name: "", markdown: markdown, word: "go", marks: []))
        #expect(displayed.utf16.count == count * 3 - 1)
        for word in [0, 1, count / 2, count - 1] {
            #expect(origins.displayedRanges(of: (word * 7 + 2)..<(word * 7 + 4)) == [(word * 3)..<(word * 3 + 2)])
        }
    }

    @Test("Without a focus nothing is led back to the source", .tags(.rendering))
    func withoutFocus() throws {
        let markdown = "Il **pleut** `ici`."
        let result = MarkdownDocumentParser.parse(
            MarkdownParseRequest(sourceText: markdown, mathContext: nil, elementRenderers: []))
        var configuration = MarkdownRendererConfiguration()
        configuration.highlightedSpan = MarkdownHighlightedSpan(range: 0..<markdown.utf8.count, color: .red)
        var renderer = MarkdownViewRenderer(
            configuration: configuration.resolvingHighlight(against: result, tracksSource: false), mathContext: nil,
            elementRenderers: [])
        let node = try #require(result.document.child(at: 0))
        let text = try #require(renderer.visit(node).asAttributedString)
        #expect(text.runs.contains { $0.backgroundColor == Color.red })
        #expect(MarkdownFocusOrigins(text: text, displayed: text).isEmpty)
    }

    @Test("A formula before the word does not move it", .tags(.rendering, .math))
    func afterMath() throws {
        let markdown = "The sum $x^2 + y^2$ is big.\n\nIt $z$ is.\n\nThe next word."
        #expect(try displayedMarks(Case(name: "", markdown: markdown, word: "next", marks: []), block: 2, math: true) == ["next"])
    }

    @Test("A literal copy of a formula's placeholder leaves the text before the formula", .tags(.rendering, .math))
    func literalPlaceholder() throws {
        let math = "First one. Then $x$."
        let result = MarkdownDocumentParser.parse(
            MarkdownParseRequest(sourceText: math, mathContext: MarkdownMathContext(), elementRenderers: []))
        let placeholder = try #require(MarkdownMathPreprocessor.placeholderSegments(in: result.processedSnapshot.text).first)
        let markdown = math + " " + result.processedSnapshot.text[placeholder.range]
        let highlight = MarkdownHighlightedSpanTests().resolved(
            markdown, span: MarkdownHighlightedSpanTests.bytes(of: "First one.", in: markdown), math: true)
        #expect(highlight?.range == 0..<10)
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
        let (displayed, origins) = try focused(row, block: block, math: math)
        let units = Array(displayed.utf16)
        return origins.displayedRanges(of: MarkdownHighlightedSpanTests.bytes(of: row.word, in: row.markdown))
            .map { String(decoding: units[$0], as: UTF16.self) }
    }

    /// The text a block displays, and where it came from.
    private func focused(_ row: Case, block: Int = 0, math: Bool = false) throws -> (String, MarkdownFocusOrigins) {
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
        var node = try #require(result.document.child(at: block))
        if node is BlockQuote { node = try #require(node.child(at: 0)) }
        let text = try #require(renderer.visit(node).asAttributedString)
        let displayed = MarkdownBidiIsolation.isolated(text, layoutDirection: .leftToRight)
        return (String(displayed.characters), MarkdownFocusOrigins(text: text, displayed: displayed))
    }

    // MARK: - Layout

    @MainActor
    private final class Captured {
        var layout: SwiftUI.Text.Layout?
        var asked = 0
        var measured = 0
    }

    /// Counts how often its content is measured: a text laid out again asks its parents to.
    private struct Measured: Layout {
        let captured: Captured

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            MainActor.assumeIsolated { captured.measured += 1 }
            return subviews.first?.sizeThatFits(proposal) ?? .zero
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: proposal)
        }
    }

    struct Placed: Sendable, CustomTestStringConvertible {
        var name: String
        var text: String
        /// Words in order, each with the line it stands on.
        var words: [(String, Int)]
        var isRightToLeft = false
        var width: CGFloat?
        var testDescription: String { name }
    }

    nonisolated static let placed: [Placed] = [
        Placed(name: "plain", text: "Il pleut ici.", words: [("Il", 0), ("pleut", 0), ("ici", 0)]),
        Placed(name: "after emoji", text: "👩🏽‍💻👍🏿 un ☕️ deux", words: [("un", 0), ("☕️", 0), ("deux", 0)]),
        Placed(name: "combining marks", text: "e\u{301}te\u{301} la\u{300} bas", words: [("e\u{301}te\u{301}", 0), ("la\u{300}", 0), ("bas", 0)]),
        Placed(name: "joined paragraphs", text: "Un deux.\n\nTrois quatre.\n\nCinq six.", words: [("deux", 0), ("Trois", 2), ("quatre", 2), ("six", 4)]),
        Placed(name: "wrapped paragraphs", text: "Un deux trois quatre.\r\n\u{2029}Cinq six sept huit.\n", words: [("Un", 0), ("quatre", 1), ("Cinq", 3), ("huit", 4)], width: 140),
        Placed(name: "line breaks in a paragraph", text: "un\u{2028}\u{2028}deux\ntrois", words: [("un", 0), ("deux", 2), ("trois", 3)]),
        Placed(name: "a paragraph that starts with a break", text: "Un.\n\u{2028}Deux.", words: [("Un", 0), ("Deux", 2)]),
        Placed(name: "a paragraph of a break alone", text: "Un.\n\u{2028}\nDeux.", words: [("Un", 0), ("Deux", 3)]),
        Placed(name: "Arabic", text: "\u{645}\u{631}\u{62D}\u{628}\u{627} \u{628}\u{643} \u{647}\u{646}\u{627}", words: [("\u{645}\u{631}\u{62D}\u{628}\u{627}", 0), ("\u{628}\u{643}", 0), ("\u{647}\u{646}\u{627}", 0)], isRightToLeft: true),
        Placed(name: "behind an isolate", text: "\u{2066}git\u{2069} \u{645}\u{631}\u{62D}\u{628}\u{627} \u{647}\u{646}\u{627}", words: [("\u{645}\u{631}\u{62D}\u{628}\u{627}", 0), ("\u{647}\u{646}\u{627}", 0)], isRightToLeft: true),
        Placed(name: "Korean and Chinese", text: "서울은 맑다 今天天气很好", words: [("서울은", 0), ("맑다", 0), ("天气", 0)]),
    ]

    /// `Text.Layout.CharacterIndex` counts UTF-16 units from its paragraph's first: each word's
    /// rectangle is as wide as the word alone, on its line, past the word before it. The same with a
    /// text that can be selected.
    @Test("The mark sits on its characters", .tags(.rendering), arguments: placed, [false, true])
    func rectangles(_ row: Placed, isSelectable: Bool) async throws {
        let whole = try await layout(row.text, isSelectable: isSelectable, width: row.width)
        let lines = MarkdownFocusLayout(whole, paragraphs: MarkdownFocusLayout.paragraphs(of: row.text))
        var last: CGRect?
        var from = row.text.startIndex
        for (word, line) in row.words {
            let range = try #require(row.text.range(of: word, options: .literal, range: from..<row.text.endIndex))
            from = range.upperBound
            let lower = row.text.utf16.distance(from: row.text.startIndex, to: range.lowerBound)
            let rects = lines.rects(for: lower..<(lower + word.utf16.count))
            let rect = try #require(rects.first, "\(word)")
            #expect(rects.count == 1, "\(word)")
            let wordAlone = try await layout(word, isSelectable: false)
            let alone = try #require(wordAlone.first).typographicBounds.width
            #expect(abs(rect.width - alone) < 1.5, "\(word)")
            // A font of its own (an emoji, Korean) is taller than its line's first.
            #expect(whole[min(line, whole.count - 1)].typographicBounds.rect.insetBy(dx: -2, dy: -12).contains(CGPoint(x: rect.midX, y: rect.midY)), "\(word)")
            if let last, abs(last.midY - rect.midY) < 10 {
                #expect(row.isRightToLeft ? rect.maxX <= last.minX + 1 : rect.minX >= last.maxX - 1, "\(word)")
            }
            last = rect
        }
        #expect(lines.rects(for: 900..<910).isEmpty)
        // Lines that are not this text's: no mark, not one on another word.
        #expect(MarkdownFocusLayout(whole, paragraphs: [0..<1, 2..<3, 4..<5, 6..<7]).rects(for: 0..<1).isEmpty)
    }

    /// A text cut short marks nothing: the layout doesn't say what became of the word at the cut.
    @Test("A text cut short has no place for a word", .tags(.rendering), arguments: [SwiftUI.Text.TruncationMode.head, .middle, .tail])
    func truncated(_ mode: SwiftUI.Text.TruncationMode) async throws {
        let text = "Un deux trois quatre cinq six."
        let whole = try await layout(text, isSelectable: false, width: 140, limit: 1, truncation: mode)
        #expect(whole.isTruncated)
        let lines = MarkdownFocusLayout(whole, paragraphs: MarkdownFocusLayout.paragraphs(of: text))
        #expect(lines.rects(for: 0..<text.utf16.count).isEmpty)
    }

    private func layout(
        _ text: String, isSelectable: Bool, width: CGFloat? = nil, limit: Int? = nil,
        truncation: SwiftUI.Text.TruncationMode = .tail
    ) async throws -> SwiftUI.Text.Layout {
        let captured = Captured()
        let content = SwiftUI.Text(text).font(.system(size: 20)).lineLimit(limit).truncationMode(truncation)
            .frame(width: width, alignment: .leading).fixedSize(horizontal: width == nil, vertical: true)
            .backgroundPreferenceValue(SwiftUI.Text.LayoutKey.self) { layouts in
                Color.clear.onAppear { captured.layout = layouts.first?.layout }
            }
        let hosted = await HostedView(isSelectable ? AnyView(content.textSelection(.enabled)) : AnyView(content))
        defer { hosted.close() }
        return try #require(captured.layout)
    }

    @Observable @MainActor
    final class Reading {
        var word: Range<Int>?
    }

    private struct Host: View {
        let markdown: String
        let focus: MarkdownHighlightFocus
        let bodies: Captured
        var body: some View {
            bodies.asked += 1
            return Measured(captured: bodies) { MarkdownView(markdown) }
                .markdownHighlightedSpan(MarkdownHighlightedSpan(range: 0..<markdown.utf8.count))
                .markdownHighlightFocus(focus)
                .textSelection(.enabled)
                .padding(8)
                .frame(width: 300, alignment: .leading)
                .background(.white)
                .environment(\.colorScheme, .light)
        }
    }

    /// Moving the focus asks for its range again, evaluates nothing around the `MarkdownView` and lays
    /// nothing out again, and
    /// the mark is drawn behind a text that can be selected. `MARKDOWN_FOCUS_PNG_DIR` keeps a picture
    /// of each step.
    @Test("A step evaluates the mark alone and draws it", .tags(.rendering))
    func stepsAlone() async throws {
        let markdown = "Il pleut **ici** et là, 👍🏿 bien.\n\nUn autre *paragraphe* suit."
        let reading = Reading()
        let asked = Captured()
        let bodies = Captured()
        let focus = MarkdownHighlightFocus(id: 1, color: Color(red: 0, green: 0, blue: 1), underlineColor: .black) {
            asked.asked += 1
            return reading.word
        }
        let hosted = await HostedView(Host(markdown: markdown, focus: focus, bodies: bodies))
        defer { hosted.close() }
        let before = bodies.asked
        #expect(before > 0)
        #expect(bodies.measured > 0)
        var last = CGRect.zero
        #expect(hosted.markedPixels(name: "none") == nil)
        for word in ["pleut", "ici", "là", "bien", "paragraphe"] {
            asked.asked = 0
            bodies.measured = 0
            reading.word = MarkdownHighlightedSpanTests.bytes(of: word, in: markdown)
            await hosted.settle()
            #expect(asked.asked == 1, "\(word)")
            #expect(bodies.measured == 0, "\(word) laid the text out again")
            let marked = try #require(hosted.markedPixels(name: word), "\(word) is drawn")
            #expect(marked.minY > last.maxY || marked.minX >= last.maxX - 3, "\(word): \(marked) after \(last)")
            last = marked
        }
        #expect(bodies.asked == before)
        reading.word = nil
        await hosted.settle()
        #expect(hosted.markedPixels(name: "cleared") == nil)
    }
}
