import XCTest
@testable import SwiftMath

/// An accent on an accent: with an exponent or index the character under them was lost, and without one
/// the outer accent was centred on the inner mark instead of on what it covers.
final class NestedAccentTests: XCTestCase {

    func testAnAccentOnAnAccentKeepsItsCharacterAndIsCentred() throws {
        let font = try XCTUnwrap(MTFontManager.fontManager.defaultFont)
        for base in ["\\hat{\\vec{x}}", "\\vec{\\hat{x}}", "\\bar{\\hat{x}}", "\\hat{\\bar{ab}}", "\\hat{\\vec{\\bar{x}}}"] {
            for script in ["", "^2", "_1", "_1^2"] {
                let latex = base + script
                let list = try XCTUnwrap(MTMathListBuilder.build(fromString: latex), latex)
                let line = try XCTUnwrap(MTTypesetter.createLineForMathList(list, font: font, style: .display), latex)
                XCTAssertEqual(line.subDisplays.count, script.isEmpty ? 1 : script.count == 2 ? 2 : 3, latex)

                let outer = try XCTUnwrap(line.subDisplays.first as? MTAccentDisplay, latex)
                let accentee = try XCTUnwrap(outer.accentee, latex)
                let mark = try XCTUnwrap(outer.accent, latex)
                let adjustment = try XCTUnwrap(font.mathTable).getTopAccentAdjustment(try XCTUnwrap(mark.glyph))
                XCTAssertEqual(mark.position.x + adjustment, accentee.width / 2, accuracy: 0.01, latex)

                var inner = accentee
                var accents = 1
                while let next = inner.subDisplays.first as? MTAccentDisplay {
                    accents += 1
                    inner = try XCTUnwrap(next.accentee, latex)
                }
                XCTAssertEqual(accents, base.filter { $0 == "\\" }.count, latex)
                XCTAssertTrue(inner.subDisplays.first is MTCTLineDisplay, latex)
                XCTAssertGreaterThan(inner.width, 0, latex)
            }
        }
    }
}
