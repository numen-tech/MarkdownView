import XCTest
@testable import SwiftMath

/// Inputs that crashed the host process on 1.7.3. Each must come back as a math list or a
/// parse error — never a trap — and must typeset. Reaching the assertion *is* the test: the
/// broken code aborts before it.
final class CrashRegressionTests: XCTestCase {

    // MARK: - buildTable: a row break swallowed as a single-atom argument

    /// `x^\\` consumes the row break as the exponent, advancing `numRows` without ending the
    /// cell; the cell's own `\\` advances it again, so `currentRow` jumped by two while `rows`
    /// grew by one and `rows[currentRow]` went out of range.
    private let rowBreakInsideScript = [
        "\\begin{matrix} a^\\\\ \\\\ b \\end{matrix}",
        "\\begin{matrix} a & b^\\\\ \\\\ c & d \\end{matrix}",
        "\\begin{aligned} a &= b^\\\\ \\\\ c &= d \\end{aligned}",
        "\\begin{matrix} \\overline\\\\ a \\\\ b \\end{matrix}",
        "\\begin{matrix} a^\\cr \\\\ b \\end{matrix}",
    ]

    func testRowBreakInsideAScriptParsesWithoutTrapping() {
        for latex in rowBreakInsideScript {
            var error: NSError?
            let list = MTMathListBuilder.build(fromString: latex, error: &error)
            XCTAssertTrue(list != nil || error != nil, "\(latex) produced neither a list nor an error")
        }
    }

    func testRowBreakInsideAScriptTypesets() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for latex in rowBreakInsideScript {
            var error: NSError?
            guard let list = MTMathListBuilder.build(fromString: latex, error: &error) else { continue }
            let display = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            XCTAssertNotNil(display, latex)
        }
    }

    // MARK: - textcolor: a coloured group that does not open with a text run

    /// The spacing before a coloured group is read off its first atom, which only exists when
    /// the group starts with a text run. A group opening with a fraction, radical or table has
    /// no `MTCTLineDisplay` to read (a failed unconditional cast aborted the process), and an
    /// empty group has no sub-display at all (an index trap).
    private let colouredGroupWithoutLeadingText = [
        "x = \\textcolor{red}{\\frac{1}{2}}",
        "x = \\textcolor{red}{\\sqrt{2}}",
        "x = \\textcolor{red}{\\begin{matrix} a \\\\ b \\end{matrix}}",
        "x = \\textcolor{red}{}",
        // Digits fused into one number keep their own type in the line's atoms.
        "x = \\textcolor{red}{12}",
    ]

    func testColouredGroupWithoutLeadingTextTypesets() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for latex in colouredGroupWithoutLeadingText {
            var error: NSError?
            let list = try XCTUnwrap(MTMathListBuilder.build(fromString: latex, error: &error), latex)
            let display = try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .display), latex)
            XCTAssertGreaterThan(display.width, 0, latex)
        }
    }

    /// The common, already-working form keeps its spacing: a coloured text run after a relation
    /// is still laid out with a thick space, so the fallback above did not flatten the normal case.
    func testColouredTextRunStillGetsRelationSpacing() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        func width(_ latex: String) throws -> CGFloat {
            var error: NSError?
            let list = try XCTUnwrap(MTMathListBuilder.build(fromString: latex, error: &error), latex)
            return try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .display)).width
        }
        XCTAssertEqual(try width("x=\\textcolor{red}{3}"), try width("x=3"), accuracy: 0.01)
    }

    // MARK: - Typesetting the same list twice

    /// An accent over a single element with a script typesets its content twice. A table there was an
    /// MTInner the second time.
    func testATableIsStillATableTheSecondTime() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        let list = try XCTUnwrap(MTMathListBuilder.build(fromString: "\\begin{pmatrix} x \\\\ y \\end{pmatrix}"))
        let first = try XCTUnwrap(MTTypesetter.createLineForMathList(list.finalized, font: font, style: .display, cramped: false))
        let inner = try XCTUnwrap(list.finalized.atoms.compactMap { $0 as? MTInner }.first?.innerList)
        _ = MTTypesetter.createLineForMathList(inner, font: font, style: .display, cramped: false)
        XCTAssertEqual(inner.atoms.compactMap { $0 as? MTMathTable }.map(\.type), [.table])
        let again = MTTypesetter.createLineForMathList(inner, font: font, style: .display, cramped: false)
        XCTAssertNotNil(again)
        XCTAssertGreaterThan(first.width, 0)
    }

    // MARK: - Scripts of an overline

    /// They are not finalized, so an atom in them that has a script itself has no range.
    func testAScriptInAnOverlinesScriptTypesets() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for latex in ["\\overline{x}_{i_j}", "\\overline{x}^{-\\sin y_1}", "\\overline{x}^{n^2}", "\\overline{\\frac{a}{b}}^{2^}", "\\overline^{-x^2}"] {
            let list = try XCTUnwrap(MTMathListBuilder.build(fromString: latex), latex)
            XCTAssertNotNil(MTTypesetter.createLineForMathList(list, font: font, style: .display), latex)
        }
    }

    // MARK: - Delimiters around delimiters

    /// Each level doubles the height, so without a limit the delimiters took all the memory. With it each adds at most its own height.
    func testNestedDelimitersStopGrowing() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        var latex = "x"
        for _ in 0..<30 { latex = "\\left(\\frac{1}{\(latex)}\\right)" }
        let list = try XCTUnwrap(MTMathListBuilder.build(fromString: latex))
        let display = try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .display))
        XCTAssertLessThan(display.ascent + display.descent, 30 * 16384)
    }

    // MARK: - Drawing

    /// Setting a formula leaves the display list to the next layout.
    @MainActor
    func testALabelDrawnBeforeItsLayoutDrawsNothing() throws {
        let label = MTMathUILabel(frame: CGRect(x: 0, y: 0, width: 40, height: 40))
        label.latex = "x"
        #if os(macOS)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 40, bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        defer { NSGraphicsContext.current = nil }
        label.draw(label.bounds)
        #else
        UIGraphicsBeginImageContext(label.bounds.size)
        defer { UIGraphicsEndImageContext() }
        label.draw(label.bounds)
        #endif
        XCTAssertNil(label.displayList)
    }

    // MARK: - Optional arguments and depth

    func testAClosingBraceInAnOptionalArgumentIsAnError() {
        var error: NSError?
        XCTAssertNil(MTMathListBuilder.build(fromString: "\\sqrt[}", error: &error))
        XCTAssertEqual(error?.code, MTParseErrors.characterNotFound.rawValue)
    }

    /// Far deeper than any formula a person writes still parses; a runaway one is an error, not a stack
    /// overflow.
    func testRunawayNestingIsAnError() {
        let groups = [
            ("\\frac{1}{", "}"), ("\\sqrt{", "}"), ("x^{", "}"), ("\\hat{", "}"), ("{", "}"),
            ("\\left(", "\\right)"), ("\\begin{matrix}", "\\end{matrix}"), ("\\textcolor{#F00}{", "}"),
        ]
        for (open, close) in groups {
            func nested(_ n: Int) -> String { String(repeating: open, count: n) + "x" + String(repeating: close, count: n) }
            var error: NSError?
            XCTAssertNotNil(MTMathListBuilder.build(fromString: nested(25), error: &error), open)
            XCTAssertNil(error, open)
            XCTAssertNil(MTMathListBuilder.build(fromString: nested(5_000), error: &error), open)
            XCTAssertNotNil(error, open)
        }
    }

    // MARK: - A character of thousands of scalars

    func testACharacterOfThousandsOfScalarsDoesNotOverflow() {
        for scalar in ["\u{E0100}", "\u{0301}"] {
            let latex = "x" + String(repeating: scalar, count: 5_000) + " + y"
            XCTAssertNotNil(MTMathListBuilder.build(fromString: latex))
        }
    }
}
