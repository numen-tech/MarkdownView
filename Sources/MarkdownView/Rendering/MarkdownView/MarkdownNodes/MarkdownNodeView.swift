import SwiftUI

struct MarkdownNodeView: View {
    private var storage: Either<AttributedString, AnyView>
    /// numen fork (gemma4-qat#1765): the reading direction of a block's content
    /// (`MarkdownContentDirection`), nil for inline nodes and for blocks with no strong character,
    /// which take their container's. A block with one lays out in it.
    var direction: LayoutDirection?
    
    enum ContentType: String {
        case text, view
    }
    var contentType: ContentType {
        switch storage {
        case .left(_): .text
        case .right(_): .view
        }
    }
    
    init(_ text: AttributedString) {
        self.storage = .left(text)
    }
    
    init(_ text: AttributedSubstring) {
        self.storage = .left(AttributedString(text))
    }
    
    init(_ text: String) {
        self.storage = .left(AttributedString(text))
    }
    
    init<Content: View>(@ViewBuilder _ content: () -> Content) {
        let content = content()
        if let markdownNode = content as? MarkdownNodeView {
            storage = markdownNode.storage
            direction = markdownNode.direction
        } else {
            storage = .right(AnyView(content))
        }
    }
    
    var body: some View {
        Group {
            if case .left(let attributedString) = storage {
                _MarkdownText(attributedString)
            } else if case .right(let view) = storage {
                view
            }
        }
        .lineLimit(nil)
        .fixedSize(horizontal: false, vertical: true)
        // Not `.environment` over an `@Environment` read: `body` is also called directly, outside
        // the view graph (`FlowLayout`'s children, a single composed node), where a read gives
        // the default direction.
        .transformEnvironment(\.layoutDirection) { layoutDirection in
            if let direction { layoutDirection = direction }
        }
    }

    /// This node with its content's reading direction (nil keeps the container's).
    func withDirection(_ direction: LayoutDirection?) -> MarkdownNodeView {
        var node = self
        node.direction = direction
        return node
    }
    
    /// numen fork (gemma4-qat#1765): text nodes joined into one text, as one `Text` lays them out.
    /// Blocks that all share one direction (or all have none) are joined exactly as before, and the
    /// result takes that direction. Otherwise each block with a direction keeps it as paragraph
    /// attributes (writing direction and the physical alignment it reads from), so the spacing
    /// stays the blank line it was, and the result takes none: a block with no strong character
    /// follows the container, as it would on its own.
    static func mergedText(_ nodes: [MarkdownNodeView], separator: String) -> MarkdownNodeView? {
        let directions = nodes.map(\.direction)
        let mixed = Set(directions).count > 1
        var merged = AttributedString()
        for node in nodes {
            guard var text = node.asAttributedString else { continue }
            if !merged.characters.isEmpty { merged += AttributedString(separator) }
            if mixed, let direction = node.direction {
                text.writingDirection = direction == .rightToLeft ? .rightToLeft : .leftToRight
                text.alignment = direction == .rightToLeft ? .right : .left
            }
            merged += text
        }
        guard !merged.characters.isEmpty else { return nil }
        return MarkdownNodeView(merged).withDirection(mixed ? nil : directions.first ?? nil)
    }

    /// numen fork (gemma4-qat#3123): the pieces of a paragraph that text and views share (inline
    /// math, images), cut at the text's line breaks, and the pieces that start a new row. A text
    /// that holds a break is a block several lines tall, so a formula after it would sit beside the
    /// block's middle, and the lines after a formula would start under its right edge. Lines without
    /// a view stay together in one text, with its line spacing and selection. An empty line is a row too,
    /// as high as a line of text, wherever it lies: `Text` draws a line for each break it holds, also at
    /// its end.
    static func rows(of contents: [MarkdownNodeView]) -> (contents: [MarkdownNodeView], starts: Set<Int>) {
        var pieces: [MarkdownNodeView] = []
        var starts: Set<Int> = []
        for (position, content) in contents.enumerated() {
            guard let text = content.asAttributedString else {
                pieces.append(content)
                continue
            }
            let characters = text.characters
            // Raw HTML is one run until it is converted: a line break tag is a break, its newlines are not.
            let breaks = text.runs.flatMap { run -> [Range<AttributedString.Index>] in
                if run.isHTML == true {
                    return MarkdownContentDirection.isLineBreakTag(String(characters[run.range])) ? [run.range] : []
                }
                return characters[run.range].indices.filter { characters[$0] == "\n" }.map { $0..<characters.index(after: $0) }
            }
            guard let first = breaks.first, let last = breaks.last else {
                pieces.append(content)
                continue
            }
            func append(_ range: Range<AttributedString.Index>) {
                guard !range.isEmpty else { return }
                pieces.append(MarkdownNodeView(text[range]).withDirection(content.direction))
            }
            // Lines with no view beside them. An empty text would be lower than a line.
            func appendRow(_ range: Range<AttributedString.Index>) {
                if range.isEmpty { pieces.append(MarkdownNodeView(" ")) } else { append(range) }
            }
            // The first line belongs to the row of the view before it, the last to the one after.
            var start = text.startIndex
            if position > 0 {
                append(start..<first.lowerBound)
                starts.insert(pieces.count)
                start = first.upperBound
            }
            if position == contents.count - 1 {
                appendRow(start..<text.endIndex)
            } else {
                // Past the last break when that was the first one too: both lines have a view.
                if start <= last.lowerBound { appendRow(start..<last.lowerBound) }
                starts.insert(pieces.count)
                append(last.upperBound..<text.endIndex)
            }
        }
        return (pieces, starts)
    }

    var asAttributedString: AttributedString? {
        if case let .left(attributedString) = storage {
            return attributedString
        }
        return nil
    }
}

extension MarkdownNodeView {
    enum LayoutPolicy {
        case adaptive
        case linebreak
    }
    
    /// Combine adjacent views of the same type.
    /// - Parameter contents: A set of contents to combine together.
    /// - Parameter alignment: The alignment in relation to these contents.
    init(
        _ contents: [MarkdownNodeView],
        alignment: HorizontalAlignment = .leading,
        layoutPolicy: LayoutPolicy = .adaptive
    ) {
        var composedContents = [MarkdownNodeView]()
        // Adjacent text nodes, merged into one text when a view or the end interrupts them.
        var pendingText: [MarkdownNodeView] = []
        func flushText() {
            guard !pendingText.isEmpty else { return }
            if let merged = Self.mergedText(pendingText, separator: layoutPolicy == .linebreak ? "\n\n" : "") {
                composedContents.append(merged)
            }
            pendingText = []
        }
        for content in contents {
            if content.asAttributedString != nil {
                pendingText.append(content)
            } else {
                flushText()
                composedContents.append(content)
            }
        }
        flushText()
        
        if composedContents.count == 1 {
            if let attributedString = composedContents[0].asAttributedString {
                storage = .left(attributedString)
            } else {
                storage = .right(AnyView(composedContents[0].body))
            }
            direction = composedContents[0].direction
        } else {
            if layoutPolicy == .adaptive {
                let rows = Self.rows(of: composedContents)
                let composedView = FlowLayout(verticleSpacing: 8, rowStarts: rows.starts) {
                    ForEach(rows.contents.indices, id: \.self) {
                        rows.contents[$0].body
                    }
                }
                storage = .right(AnyView(composedView))
            } else {
                // numen fork (gemma4-qat#1765): each block in its own direction.
                storage = .right(AnyView(MarkdownBlockStack(blocks: composedContents, spacing: 8)))
            }
        }
    }
}
