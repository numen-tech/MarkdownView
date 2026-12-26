//
//  SwiftMathView.swift
//  MarkdownView
//
//  Created by Yanan Li on 2026/6/21.
//

#if ENABLE_MATH_RENDERING

import SwiftMath
import SwiftUI

struct SwiftMathView: View {
    var latex: String
    var font: any CustomCTFontConvertible
    var labelMode: MTMathUILabelMode
    var textAlignment: MTTextAlignment

    @Environment(\.colorScheme) private var colorScheme

    private var equation: String {
        guard let mathRepresentation = MathParser(text: latex).mathRepresentations.first,
              mathRepresentation.range == latex.startIndex..<latex.endIndex,
              !mathRepresentation.kind.preservesTerminatorsWhenRendering else {
            return latex
        }

        let contentStartIndex = latex.index(
            mathRepresentation.range.lowerBound,
            offsetBy: mathRepresentation.kind.leftTerminator.count
        )
        let contentEndIndex = latex.index(
            mathRepresentation.range.upperBound,
            offsetBy: -mathRepresentation.kind.rightTerminator.count
        )
        return String(latex[contentStartIndex..<contentEndIndex])
    }

    private var textColor: MTColor {
        MTColor(colorScheme == .dark ? Color.white : Color.black)
    }
    
    /// Whether SwiftMath draws anything of `equation`. One it can't read, or one with nothing to draw but
    /// characters it skips (`∞`, `%`), shows as written.
    nonisolated static func canRead(_ equation: String) -> Bool {
        guard let list = MTMathListBuilder.build(fromString: equation) else { return false }
        return draws(list) || equation.allSatisfy { ($0.isASCII && !"%#$".contains($0)) || $0.isWhitespace }
    }

    /// Whether anything in `list` is more than a space, a style or a colour.
    nonisolated private static func draws(_ list: MTMathList?) -> Bool {
        (list?.atoms ?? []).contains { atom in
            switch atom {
            case is MTMathSpace, is MTMathStyle: false
            case let color as MTMathColor: draws(color.innerList)
            case let color as MTMathTextColor: draws(color.innerList)
            case let box as MTMathColorbox: draws(box.innerList)
            case let table as MTMathTable: table.cells.joined().contains { draws($0) }
            case let inner as MTInner:
                draws(inner.innerList) || draws(inner.superScript) || draws(inner.subScript)
                    || !(inner.leftBoundary?.nucleus ?? "").isEmpty || !(inner.rightBoundary?.nucleus ?? "").isEmpty
            // A space in a text, and what scripts with nothing before them hang on.
            case _ where atom.type == .ordinary && atom.nucleus.allSatisfy(\.isWhitespace):
                draws(atom.superScript) || draws(atom.subScript)
            default: true
            }
        }
    }

    /// Whether `equation` is too large for a view, whose picture is kept in memory: 4 million square points
    /// are about 150 MB on an iPhone. A delimiter is as tall as what it is around on both sides of the axis, so
    /// `\left(\frac{1}{…}\right)` doubles with each level and gets there in a dozen.
    @MainActor static func isRunaway(_ equation: String, fontSize: CGFloat, labelMode: MTMathUILabelMode) -> Bool {
        // At a text size nothing this short gets there, and measuring sets the formula once more.
        guard equation.utf8.count > 100 else { return false }
        let label = MTMathUILabel()
        label.fontSize = fontSize
        label.labelMode = labelMode
        label.latex = equation
        #if canImport(UIKit)
        let size = label.intrinsicContentSize
        #else
        let size = label.fittingSize
        #endif
        return size.width * size.height > 4_000_000
    }

    var body: some View {
        let equation = equation
        if Self.canRead(equation), !Self.isRunaway(equation, fontSize: font.asPlatformFont.pointSize, labelMode: labelMode) {
            math(equation)
        } else {
            Text(verbatim: latex)
                .font(.system(size: font.asPlatformFont.pointSize, design: .monospaced))
        }
    }

    private func math(_ equation: String) -> some View {
        SwiftMathPlatformView(
            equation: equation,
            fontSize: font.asPlatformFont.pointSize,
            labelMode: labelMode,
            textAlignment: textAlignment,
            textColor: textColor
        )
        .alignmentGuide(.firstTextBaseline) { dimensions in
            font.asPlatformFont.ascender
        }
        .alignmentGuide(.lastTextBaseline) { dimensions in
            font.asPlatformFont.ascender
        }
    }
}

fileprivate struct SwiftMathPlatformView {
    var equation: String
    var fontSize: CGFloat
    var labelMode: MTMathUILabelMode
    var textAlignment: MTTextAlignment
    var textColor: MTColor
    
    @MainActor
    private func apply(to mathLabel: MTMathUILabel) {
        // Setting it parses it, which `canRead` has already done for this update. By its bytes: `==` takes
        // the Kelvin sign for a K, and SwiftMath draws only the K.
        if !mathLabel.latex.utf8.elementsEqual(equation.utf8) { mathLabel.latex = equation }
        mathLabel.fontSize = fontSize
        mathLabel.labelMode = labelMode
        mathLabel.textAlignment = textAlignment
        mathLabel.textColor = textColor
        mathLabel.displayErrorInline = false
    }
}

#if canImport(UIKit)

extension SwiftMathPlatformView: UIViewRepresentable {
    func makeUIView(context: Context) -> MTMathUILabel {
        let mathLabel = MTMathUILabel()
        mathLabel.setContentHuggingPriority(.required, for: .vertical)
        mathLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        return mathLabel
    }

    func updateUIView(_ mathLabel: MTMathUILabel, context: Context) {
        apply(to: mathLabel)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView mathLabel: MTMathUILabel,
        context: Context
    ) -> CGSize? {
        mathLabel.intrinsicContentSize
    }
}

#elseif canImport(AppKit)

extension SwiftMathPlatformView: NSViewRepresentable {
    func makeNSView(context: Context) -> MTMathUILabel {
        let mathLabel = MTMathUILabel()
        mathLabel.setContentHuggingPriority(.required, for: .vertical)
        mathLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        return mathLabel
    }

    func updateNSView(_ mathLabel: MTMathUILabel, context: Context) {
        apply(to: mathLabel)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView mathLabel: MTMathUILabel,
        context: Context
    ) -> CGSize? {
        mathLabel.fittingSize
    }
}

#endif

#Preview {
    HStack(alignment: .firstTextBaseline) {
        Text("Hello World: ")
        SwiftMathView(
            latex: #"\(\int_{-\infty}^{\infty} e^{-x^2} dx = \sqrt{\pi}\)"#,
            font: PlatformFont.preferredFont(forTextStyle: .body),
            labelMode: .text,
            textAlignment: .left
        )
    }
}

#endif
