#if ENABLE_MATH_RENDERING
import Testing
@testable import MarkdownView

@Suite("Unreadable math")
struct UnreadableMathTests {
    /// A formula SwiftMath can't read draws nothing, so the view shows its source instead.
    @Test(arguments: [
        ("x^2", true), ("\\frac{1}{2}", true), ("\\begin{matrix}a\\\\b\\end{matrix}", true),
        // The row's end stands in for the missing argument.
        ("\\begin{matrix}\\frac{1}\\\\a\\\\b\\end{matrix}", true),
        ("\\nosuchcommand{x}", false), ("\\frac{1}{2", false), ("{}", true), (" ", true), ("{}^2", true), ("\\quad", true), ("\\displaystyle", true),
        // A sign that has a command is drawn; one left out would change what the formula says.
        ("x≤3", true), ("∞", true), ("x²", true), ("x∈ℝ", true), ("√2", true), ("\\text{你好 世界}", true),
        ("100%", true), ("100% of x", false), ("a#b", false), ("€ 5", true), ("速度", true), ("√ab", false), ("\\begin{matrix}√&1\\end{matrix}", false),
        (String(repeating: "\\frac{1}{", count: 400) + "x" + String(repeating: "}", count: 400), false),
    ])
    @MainActor func readability(latex: String, isRead: Bool) {
        #expect(SwiftMathView.canRead(latex) == isRead)
    }

    /// What isn't drawn shows as written, cut where nobody reads on.
    @Test func source() {
        #expect(SwiftMathView.source("$√ab$") == "$√ab$")
        #expect(SwiftMathView.source(String(repeating: "x", count: 5000)).count == 2001)
    }

    /// Each level doubles the height, and a sparse table is as large as its longest row and column.
    @Test(arguments: [(4, false), (30, true)]) @MainActor
    func nestedDelimiters(levels: Int, isRunaway: Bool) {
        let latex = String(repeating: "\\left(\\frac{1}{", count: levels) + "x" + String(repeating: "}\\right)", count: levels)
        #expect(SwiftMathView.canRead(latex))
        #expect(SwiftMathView.isRunaway(latex, fontSize: 17, labelMode: .display) == isRunaway)
        let table = "\\begin{matrix}" + String(repeating: "&", count: levels * 10) + String(repeating: "\\\\x", count: levels * 10) + "\\end{matrix}"
        #expect(SwiftMathView.isRunaway(table, fontSize: 17, labelMode: .display) == isRunaway)
        let long = "\\begin{matrix}" + String(repeating: "x\\\\", count: levels * 10) + "\\end{matrix}"
        #expect(!SwiftMathView.isRunaway(long, fontSize: 17, labelMode: .display))
    }

    /// A reply arrives in pieces. Until a formula's closing delimiter is there it is plain text, so what a
    /// piece shows as the source of a formula that can't be read stays source when the reply is complete:
    /// it doesn't flash by on the way to a drawn formula. (Dollars inside a display formula's `\text{$x$}`
    /// close an inline formula early, as before; that piece now shows as source, not as a blank space.)
    @Test(arguments: [
        #"So $\frac{1}{2}$ and \(x^{2}\), then $5 and $6 more."#,
        "Then\n\n$$\n\\frac{-b \\pm \\sqrt{b^2 - 4ac}}{2a}\n$$\n\nand $$\\left(\\frac{a}{b}\\right)$$ end",
        "\\[\n\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}\n\\]\nand \\begin{aligned} a &= \\frac{1}{2} \\\\ b &= c \\end{aligned} end",
        "$$\n\\begin{cases} \\frac{x}{2} & \\text{if } x > 0 \\\\ 0 & \\text{else} \\end{cases}\n$$",
        "Bad $\\nosuch{x}$ and good $\\hat{x}$, bad $$\\frac{1}{2$$ end",
    ])
    @MainActor func sourceNeverFlashesWhileAReplyArrives(reply: String) {
        func unreadable(_ text: String) -> [String] {
            MathParser(text: text).mathRepresentations.compactMap { math in
                let source = String(text[math.range])
                let left = math.kind.preservesTerminatorsWhenRendering ? 0 : math.kind.leftTerminator.count
                let right = math.kind.preservesTerminatorsWhenRendering ? 0 : math.kind.rightTerminator.count
                return SwiftMathView.canRead(String(source.dropFirst(left).dropLast(right))) ? nil : source
            }
        }
        let final = Set(unreadable(reply))
        for count in 1...reply.count {
            // The first `$` of a closing `$$` closes the source without its first `$`.
            let early = unreadable(String(reply.prefix(count))).filter { early in !final.contains { $0.contains(early) } }
            #expect(early.isEmpty, "after \(count) characters: \(early)")
        }
    }
}
#endif
