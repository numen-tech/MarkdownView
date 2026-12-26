//
//  UnicodeSignTests.swift
//  Signs written as characters instead of commands.
//

import XCTest
@testable import SwiftMath

final class UnicodeSignTests: XCTestCase {

    private func description(_ latex: String) throws -> String {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        XCTAssertNil(error, latex)
        return MTMathListBuilder.mathListToString(try XCTUnwrap(list, latex))
    }

    /// A character left out changes what a formula says: `x≤3` was drawn as `x3`.
    func testASignIsReadAsItsCommand() throws {
        let rows = [
            ("x≤3", #"x\leq 3"#), ("x≥3", #"x\geq 3"#), ("x≠3", #"x\neq 3"#), ("x≈3", #"x\approx 3"#), ("a±b", #"a\pm b"#),
            ("a×b", #"a\times b"#), ("a÷b", #"a\div b"#), ("a·b", #"a\cdot b"#), ("a−b", "a-b"), ("a→b⇒c", #"a\rightarrow b\Rightarrow c"#),
            ("∞", #"\infty "#), ("x∈A", #"x\in A"#), ("∑_{i}^{n}x", #"\sum_{i}^{n}x"#), ("∫_0^1", #"\int_0^1"#), ("∂f", #"\partial f"#),
            ("αβγΔΣΩ", #"\alpha\beta\gamma\Delta\Sigma\Omega "#), ("ϵϕ", #"\epsilon\phi "#), ("x∈ℝ", #"x\in\mathbb{R}"#),
            ("x²", "x^{2}"), ("x⁻¹", "x^{-1}"), ("x₁₂²", "x_{12}^{2}"), ("√2+√{ab}", #"\sqrt{2}+\sqrt{ab}"#), ("√x", #"\sqrt{x}"#), ("½√π", #"½\sqrt{\pi}"#), ("³√x", #"\sqrt[3]{x}"#), ("a+³√x", #"a+\sqrt[3]{x}"#), ("x²√y", #"x^{2}\sqrt{y}"#), ("∑ᵢⁿ√x", #"\sum_{i}^{n}\sqrt{x}"#), ("x^−", "x^-"), ("∑ᵢ₌₁ⁿ⁻ᵏx", #"\sum_{i=1}^{n-k}x"#), ("10^{−3}", "10^{-3}"), ("x=100%", #"x=100\%"#), (#"\frac{50%}{2}"#, #"\frac{50\%}{2}"#), ("5 # ", ##"5\#"##),
            ("√(x+1)", #"\sqrt{(x+1)}"#), ("2√(a(b+c))·y", #"2\sqrt{(a(b+c))}\cdot y"#), ("³√(8)", #"\sqrt[3]{(8)}"#), (#"√(\frac{a}{b}√(x²))"#, #"\sqrt{(\frac{a}{b}\sqrt{(x^2)})}"#),
            ("\\frac{%\na+b}{c}", #"\frac{a+b}{c}"#), ("a+ % \nb", "a+b"),
        ]
        for (sign, command) in rows {
            XCTAssertEqual(try description(sign), try description(command), sign)
        }
    }

    /// Each character is in the font, or in one the system draws it with.
    func testEverySignIsDrawn() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for sign in Array(MTMathAtomFactory.signs.keys) + Array(MTMathAtomFactory.numberSets.keys) {
            let list = try XCTUnwrap(MTMathListBuilder.build(fromString: String(sign)), String(sign))
            let line = try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .display), String(sign))
            XCTAssertGreaterThan(line.width, 0, String(sign))
        }
    }

    func testAnyScriptIsDrawn() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for text in ["速度", "سرعة", "€", "½", "★", "1–2", "\\text{速度}", "\\text{سرعة}", "\\text{50%}", "\\text{a → b}", "\\text{👩‍👩‍👧}", "\\text{e\u{301}}", "\\text{don’t}", "\\mathbf{é速x}", "\\hat{速}"] {
            let list = try XCTUnwrap(MTMathListBuilder.build(fromString: text), text)
            XCTAssertGreaterThan(try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .text)).width, 0, text)
        }
    }

    func testAnUnknownCharacterIsAnError() {
        for latex in ["x\u{E000}y", "a\u{FFFD}b", "100% of x", "x%", "a#b", "√", "√ab", "√πr", "√π²", "√x²", "√2x", "√x ²", "√x ^2", "2\u{2062}3", "\\frac{100%\n}{2}", #"\frac²3"#, "10^−3", "∫_−∞^∞", #"√10\,000"#, "√0{,}25", "2³√x", "√0,25", "√1 000", "2\u{2062} 3",
                      "√(x+1", "√(x+1)²", "√(x+1) ^2", "√(x)!", "√(x′)′", "10^− 3", "10^±3", "10^−.5", "x\u{2064}y", "2\u{2062}{3}", "√1~000", "√x\u{200B}²", "2%\n+3"] {
            var error: NSError?
            XCTAssertNil(MTMathListBuilder.build(fromString: latex, error: &error), latex)
            XCTAssertEqual(error?.code, MTParseErrors.invalidCharacter.rawValue, latex)
        }
        XCTAssertNil(MTMathListBuilder.build(fromString: #"\text{a $b}"#))
        // Nothing to see, nothing lost.
        for latex in ["a\u{200B}b", "a~b", "2\u{2062}x", "a\u{A0}b", "a\nb"] { XCTAssertNotNil(MTMathListBuilder.build(fromString: latex), latex) }
    }

    func testAScriptTakesTheFontOfItsLetter() throws {
        for (sign, command) in [(#"\mathbf{xᵢ}"#, #"\mathbf{x_i}"#), (#"\mathbf{√x}"#, #"\mathbf{\sqrt{x}}"#)] {
            func style(_ latex: String) throws -> MTFontStyle? {
                let atom = try XCTUnwrap(MTMathListBuilder.build(fromString: latex)?.atoms.first)
                return (atom.subScript ?? (atom as? MTRadical)?.radicand)?.atoms.first?.fontStyle
            }
            XCTAssertEqual(try style(sign), .bold, sign)
            XCTAssertEqual(try style(command), .bold, command)
        }
    }

    func testMathsInsideText() throws {
        let list = try XCTUnwrap(MTMathListBuilder.build(fromString: #"\text{all $x≤3$ or}"#))
        XCTAssertEqual(list.atoms.map(\.nucleus).joined(), "all x\u{2264}3 or")
        XCTAssertEqual(list.atoms.first { $0.nucleus == "x" }?.fontStyle, .defaultStyle)
        XCTAssertEqual(list.atoms.last?.fontStyle, .roman)
        XCTAssertNotNil(MTMathListBuilder.build(fromString: #"\textbf{Case $n=1$}"#))
    }

    func testVarsigmaIsNotRho() {
        XCTAssertEqual(MTMathAtomFactory.atom(forLatexSymbol: "varsigma")?.nucleus, "ς")
    }

    /// Every level measures all of what is in it, so length counts with the square of the depth.
    func testLongAndDeepIsRefused() {
        func nested(_ levels: Int, _ length: Int) -> String {
            String(repeating: "\\left(", count: levels) + String(repeating: "x+", count: length) + String(repeating: "\\right)", count: levels)
        }
        XCTAssertNil(MTMathListBuilder.build(fromString: nested(90, 2500)))
        XCTAssertNotNil(MTMathListBuilder.build(fromString: nested(60, 1)))
        XCTAssertNotNil(MTMathListBuilder.build(fromString: nested(5, 2500)))
    }
}
