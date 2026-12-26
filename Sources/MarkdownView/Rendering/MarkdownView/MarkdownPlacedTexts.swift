//
//  MarkdownPlacedTexts.swift
//  MarkdownView (numen-tech fork)
//

import Foundation
import Markdown

/// Says whether a node's text came from where cmark reports it, for `markdownHighlightFocus(_:)`.
///
/// cmark reports some places wrongly: behind a backslash hard break, a line break in a link or a link
/// definition, on a lazy or indented line, behind an escaped `|` in a table. An equal text may stand
/// there. So a text its block holds more than once must have as many equals before it, and in all, in
/// the source as in the parsed block.
///
/// Each block is read once, and each of its texts looked for once. All values are equal: one belongs
/// to the text of the ``MarkdownResolvedHighlight`` that holds it.
final class MarkdownPlacedTexts: @unchecked Sendable, Hashable {
    private let lock = NSLock()
    private var blocks: [Range<Int>: Block] = [:]

    static func == (lhs: MarkdownPlacedTexts, rhs: MarkdownPlacedTexts) -> Bool { true }

    func hash(into hasher: inout Hasher) {}

    /// Whether `text`, a node's own, came from `offset` in `processedText`. `blockRange` is where
    /// `block`, the node's, stands there.
    func isPlaced(
        _ text: String, of node: any Markup, at offset: Int,
        in block: any Markup, blockRange: Range<Int>, processedText: String
    ) -> Bool {
        guard blockRange.contains(offset) else { return false }
        // The spaces at a text's ends are not everywhere the source's.
        let spaces = text.utf8.prefix { $0 == UInt8(ascii: " ") }.count
        var trimmed = Array(text.utf8.dropFirst(spaces))
        while trimmed.last == UInt8(ascii: " ") { trimmed.removeLast() }
        let isBlank = trimmed.isEmpty
        let needle = Self.straightened(isBlank ? Array(text.utf8) : trimmed).bytes
        let skipped = isBlank ? 0 : spaces

        lock.lock()
        defer { lock.unlock() }
        var read = blocks.removeValue(forKey: blockRange)
            ?? Block(block, source: Array(processedText.utf8.dropFirst(blockRange.lowerBound).prefix(blockRange.count)))
        defer { blocks[blockRange] = read }
        let equals = read.equals(of: needle)
        guard let start = read.starts[Self.path(to: node)],
              let rank = equals.source[read.sourceOffsets[offset - blockRange.lowerBound] + skipped]
        else { return false }
        return equals.source.count == 1
            || (equals.source.count == equals.parsed.count && equals.parsed[start + skipped] == rank)
    }

    /// The node's index in each parent, up to its block's child.
    private static func path(to node: any Markup) -> [Int] {
        var path: [Int] = []
        var node = node
        while let parent = node.parent {
            path.append(node.indexInParent)
            if parent is any BlockMarkup, parent.range != nil { break }
            node = parent
        }
        return path.reversed()
    }

    /// The block a node stands in.
    static func block(of node: any Markup) -> (any Markup)? {
        var ancestor = node.parent
        while let parent = ancestor, !(parent is any BlockMarkup) || parent.range == nil { ancestor = parent.parent }
        return ancestor
    }

    /// One block's source and its text as its nodes have it. The latter with what the source writes
    /// between them where an equal of a node's text can hide: code's fences, a link's destination and
    /// its title.
    private struct Block {
        /// Where a text starts, and how many equals start before it.
        typealias Ranks = [Int: Int]

        private let source: [UInt8]
        /// Where each byte of the source is in `source`.
        let sourceOffsets: [Int]
        private var parsed: [UInt8] = []
        /// Where each text and code starts in `parsed`, by its path.
        private(set) var starts: [[Int]: Int] = [:]
        private var known: [[UInt8]: (source: Ranks, parsed: Ranks)] = [:]

        init(_ block: any Markup, source: [UInt8]) {
            let straight = straightened(source)
            self.source = straight.bytes
            self.sourceOffsets = straight.offsets
            append(block, path: [], source: String(decoding: source, as: UTF8.self))
        }

        mutating func equals(of needle: [UInt8]) -> (source: Ranks, parsed: Ranks) {
            if let equals = known[needle] { return equals }
            let inSource = ranks(of: needle, in: source)
            let equals = (source: inSource, parsed: inSource.count > 1 ? ranks(of: needle, in: parsed) : [:])
            known[needle] = equals
            return equals
        }

        private mutating func append(_ markup: any Markup, path: [Int], source: String) {
            switch markup {
            case let text as Markdown.Text:
                starts[path] = parsed.count
                append(text.plainText)
            case let code as InlineCode:
                append("`")
                starts[path] = parsed.count
                append(code.code + "`")
            case let html as InlineHTML:
                append(html.rawHTML)
            case is SoftBreak, is LineBreak:
                append("\n")
            default:
                for child in markup.children { append(child, path: path + [child.indexInParent], source: source) }
                let link = markup as? Markdown.Link
                let image = markup as? Markdown.Image
                if let destination = link?.destination ?? image?.source, !destination.isEmpty,
                   source.contains("](" + destination) {
                    append("](" + destination)
                }
                if let title = link?.title ?? image?.title, !title.isEmpty, source.contains(title) {
                    append("\"\(title)\"")
                }
                if !(markup is any InlineMarkup) { append("\n") }
            }
        }

        private mutating func append(_ text: String) {
            parsed += straightened(Array(text.utf8)).bytes
        }

        private func ranks(of needle: [UInt8], in bytes: [UInt8]) -> Ranks {
            guard let first = needle.first, needle.count <= bytes.count else { return [:] }
            var ranks: Ranks = [:]
            for start in 0...(bytes.count - needle.count)
            where bytes[start] == first && bytes[start..<(start + needle.count)].elementsEqual(needle) {
                ranks[start] = ranks.count
            }
            return ranks
        }
    }

    /// `bytes` with the punctuation cmark curls or joins written as in the source, and where each of
    /// them went.
    private static func straightened(_ bytes: [UInt8]) -> (bytes: [UInt8], offsets: [Int]) {
        guard bytes.contains(0xE2) else { return (bytes, Array(0...bytes.count)) }
        var straight: [UInt8] = []
        var offsets: [Int] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == 0xE2, index + 2 < bytes.count, bytes[index + 1] == 0x80,
               let scalar = Unicode.Scalar(0x1F80 + UInt32(bytes[index + 2])),
               let written = MarkdownResolvedHighlight.smartPunctuation[Character(scalar)]?.first {
                offsets += [straight.count, straight.count, straight.count]
                straight += written
                index += 3
            } else {
                offsets.append(straight.count)
                straight.append(bytes[index])
                index += 1
            }
        }
        return (straight, offsets + [straight.count])
    }
}
