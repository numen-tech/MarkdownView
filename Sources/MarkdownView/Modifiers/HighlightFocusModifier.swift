//
//  HighlightFocusModifier.swift
//  MarkdownView (numen-tech fork)
//

import SwiftUI

/// A mark inside the highlighted span, on the word being read, say, that moves without the document
/// or its text being laid out again.
///
/// `range` answers with UTF-8 byte offsets into the markdown source, as ``MarkdownHighlightedSpan``
/// counts them. Only the view that draws the mark calls it, so what it reads from an `@Observable`
/// object moves the mark alone: no text, block or ``MarkdownView`` body is evaluated. The mark is
/// drawn behind the text, from the layout the text already has, and so behind the span's own
/// ``MarkdownHighlightedSpan/color`` too: it shows through a translucent one, such as the default,
/// and is hidden by an opaque one.
///
/// The mark covers only text inside the ``MarkdownHighlightedSpan``, and only text it can place
/// exactly: a text node with backslash escapes or entities, converted HTML and formulas are never
/// marked. It is never animated and is hidden from accessibility.
public struct MarkdownHighlightFocus: Equatable {
    /// Tells two values apart: `range` is not compared, so a value with another one needs another id.
    public var id: AnyHashable
    /// The mark drawn behind the focused text.
    public var color: Color
    /// A line under the focused text, for a mark that does not rest on its colour; nil draws none.
    public var underlineColor: Color?
    /// UTF-8 byte offsets into the markdown source; nil draws nothing.
    public var range: @MainActor () -> Range<Int>?

    public init(
        id: some Hashable, color: Color, underlineColor: Color? = nil, range: @escaping @MainActor () -> Range<Int>?
    ) {
        self.id = AnyHashable(id)
        self.color = color
        self.underlineColor = underlineColor
        self.range = range
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.color == rhs.color && lhs.underlineColor == rhs.underlineColor
    }
}

extension EnvironmentValues {
    @Entry var markdownHighlightFocus: MarkdownHighlightFocus? = nil
}

extension View {
    /// Marks the text that renders `focus.range()` inside the highlighted span; `nil` draws none.
    ///
    /// Setting or clearing it lays the text out once: keep it set while the span moves.
    nonisolated public func markdownHighlightFocus(_ focus: MarkdownHighlightFocus?) -> some View {
        environment(\.markdownHighlightFocus, focus)
    }

    /// The same mark on a plain `Text` that shows `text`: `focus.range()` counts its UTF-8 bytes, and
    /// any part of it can be marked.
    public func highlightFocus(_ focus: MarkdownHighlightFocus?, in text: String) -> some View {
        modifier(MarkdownFocusMark(focus: focus) { MarkdownFocusOrigins(plainText: text) })
    }
}
