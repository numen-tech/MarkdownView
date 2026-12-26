//
//  SoftBreakModifier.swift
//  MarkdownView (numen-tech fork)
//

import SwiftUI

extension View {
    /// Shows a single line break inside a paragraph as a line break.
    ///
    /// Markdown calls it a soft break and lets a renderer show it as a space, which is the default
    /// here. Chat models end a line on purpose (a poem, one item per line, a bold lead line).
    ///
    /// - Parameter isEnabled: Whether soft breaks are shown as line breaks. Defaults to `true`.
    nonisolated public func markdownPreservesSoftBreaks(_ isEnabled: Bool = true) -> some View {
        transformEnvironment(\.markdownRendererConfiguration) { configuration in
            configuration.preservesSoftBreaks = isEnabled
        }
    }
}
