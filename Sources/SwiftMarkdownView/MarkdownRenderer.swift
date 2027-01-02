import Foundation
import Highlightr
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

public struct MarkdownRenderedDocument: @unchecked Sendable {
    public let attributedString: NSAttributedString
    public let codeBlocks: [MarkdownCodeBlock]
    public let quoteBlocks: [MarkdownQuoteBlock]
    public let tableBlocks: [MarkdownTableBlock]
    public let imageBlocks: [MarkdownImageBlock]
    public let hasThematicBreaks: Bool
    /// Where each rendered segment's text is, so a view showing an earlier
    /// render of the same growing text replaces only what changed.
    let segments: [MarkdownSegmentSpan]

    public init(
        attributedString: NSAttributedString,
        codeBlocks: [MarkdownCodeBlock],
        quoteBlocks: [MarkdownQuoteBlock],
        tableBlocks: [MarkdownTableBlock],
        imageBlocks: [MarkdownImageBlock] = [],
        hasThematicBreaks: Bool
    ) {
        self.init(
            attributedString: attributedString,
            codeBlocks: codeBlocks,
            quoteBlocks: quoteBlocks,
            tableBlocks: tableBlocks,
            imageBlocks: imageBlocks,
            hasThematicBreaks: hasThematicBreaks,
            segments: []
        )
    }

    init(
        attributedString: NSAttributedString,
        codeBlocks: [MarkdownCodeBlock],
        quoteBlocks: [MarkdownQuoteBlock],
        tableBlocks: [MarkdownTableBlock],
        imageBlocks: [MarkdownImageBlock],
        hasThematicBreaks: Bool,
        segments: [MarkdownSegmentSpan]
    ) {
        self.attributedString = attributedString
        self.codeBlocks = codeBlocks
        self.quoteBlocks = quoteBlocks
        self.tableBlocks = tableBlocks
        self.imageBlocks = imageBlocks
        self.hasThematicBreaks = hasThematicBreaks
        self.segments = segments
    }
}

public struct MarkdownCodeBlock: Sendable {
    public let id: Int
    public let range: NSRange
    public let content: String
    /// Highlighted code drawn by the iOS code block view; `nil` on macOS,
    /// where the code is laid out inline and wraps.
    public let layout: MarkdownCodeLayout?

    public init(id: Int, range: NSRange, content: String, layout: MarkdownCodeLayout? = nil) {
        self.id = id
        self.range = range
        self.content = content
        self.layout = layout
    }
}

/// Highlighted code and its unwrapped size, for a horizontally scrolling block.
public struct MarkdownCodeLayout: @unchecked Sendable {
    /// Inset of the code from the block edges.
    public static let padding = CGSize(width: 12, height: 10)

    public let text: NSAttributedString
    public let textSize: CGSize

    public init(text: NSAttributedString, textSize: CGSize) {
        self.text = text
        self.textSize = textSize
    }

    public var width: CGFloat { textSize.width + Self.padding.width * 2 }
    public var height: CGFloat { textSize.height + Self.padding.height * 2 }

    /// Whether `other` shows the same code at the same size. A block that's
    /// done streaming comes back from the segment cache as the same string,
    /// so this is usually a pointer check.
    func hasSameContent(as other: MarkdownCodeLayout) -> Bool {
        textSize == other.textSize && (text === other.text || text.isEqual(to: other.text))
    }
}

public struct MarkdownQuoteBlock: Sendable {
    public let range: NSRange
    public let depth: Int
    public let identity: Int

    public init(range: NSRange, depth: Int, identity: Int) {
        self.range = range
        self.depth = depth
        self.identity = identity
    }
}

public struct MarkdownTableBlock: Sendable {
    public let id: Int
    public let range: NSRange
    public let content: String
    var mediaCells: [MarkdownTableMedia] = []
    public let headerCharacterCount: Int
    /// Pre-measured cells drawn by the iOS table view; `nil` on macOS, where
    /// the table is laid out inline with `NSTextTable`.
    public let layout: MarkdownTableLayout?
    /// Each column's content width, from its longest word to its widest cell
    /// on one line. Set on macOS, where `NSTextTable` can't size columns to
    /// their content and the text view fits them to its width instead.
    public let columnWidthLimits: [ClosedRange<CGFloat>]

    /// Horizontal padding and borders around each macOS cell's content.
    public static let cellChrome: CGFloat = 17

    public init(
        id: Int,
        range: NSRange,
        content: String,
        headerCharacterCount: Int,
        layout: MarkdownTableLayout? = nil,
        columnWidthLimits: [ClosedRange<CGFloat>] = []
    ) {
        self.id = id
        self.range = range
        self.content = content
        self.headerCharacterCount = headerCharacterCount
        self.layout = layout
        self.columnWidthLimits = columnWidthLimits
    }

    /// Column content widths that fill `width`, the way browsers lay out
    /// automatic tables: every column gets room for its longest word, and the
    /// rest goes to columns in proportion to how much wider they'd like to be.
    public func columnWidths(fitting width: CGFloat) -> [CGFloat] {
        let available = max(width - Self.cellChrome * CGFloat(columnWidthLimits.count), 0)
        let minimums = columnWidthLimits.map(\.lowerBound)
        let maximums = columnWidthLimits.map(\.upperBound)
        let minimumTotal = minimums.reduce(0, +)
        let maximumTotal = maximums.reduce(0, +)

        guard maximumTotal > 0 else {
            return columnWidthLimits.map { _ in available / CGFloat(columnWidthLimits.count) }
        }
        // Too narrow for every word: shrink proportionally and let words break.
        guard available > minimumTotal else {
            return minimums.map { $0 * available / minimumTotal }
        }
        // Every cell fits on one line: widen columns to fill the width.
        guard available < maximumTotal else {
            return maximums.map { $0 * available / maximumTotal }
        }
        let spare = available - minimumTotal
        let growth = maximumTotal - minimumTotal
        return columnWidthLimits.map { $0.lowerBound + spare * ($0.upperBound - $0.lowerBound) / growth }
    }

    public static func parseCells(from line: String) -> [String] {
        var content = line.trimmingCharacters(in: .whitespaces)
        if content.hasPrefix("|") { content = String(content.dropFirst()) }
        if content.hasSuffix("|") { content = String(content.dropLast()) }
        return content.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    public static func isSeparatorLine(_ line: String) -> Bool {
        let cells = parseCells(from: line)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            return !stripped.isEmpty && stripped.allSatisfy({ $0 == "-" })
        }
    }
}

/// Rendered cells and measured geometry for a table. The first row is the header.
public struct MarkdownTableLayout: @unchecked Sendable {
    /// Inset of cell text from the cell edges.
    public static let cellPadding = CGSize(width: 10, height: 6)
    /// Cells wider than this wrap instead of widening their column further.
    public static let maxCellTextWidth: CGFloat = 260

    /// One string per column, its cells as paragraphs spaced so each starts
    /// at the top of its row.
    public let columnTexts: [NSAttributedString]
    public let columnWidths: [CGFloat]
    public let rowHeights: [CGFloat]

    public init(columnTexts: [NSAttributedString], columnWidths: [CGFloat], rowHeights: [CGFloat]) {
        self.columnTexts = columnTexts
        self.columnWidths = columnWidths
        self.rowHeights = rowHeights
    }

    public var width: CGFloat { columnWidths.reduce(0, +) }
    public var height: CGFloat { rowHeights.reduce(0, +) }

    /// Whether `other` shows the same cells in the same geometry. A table
    /// that's done streaming comes back from the segment cache with the same
    /// strings, so this is usually a pointer check.
    func hasSameContent(as other: MarkdownTableLayout) -> Bool {
        columnWidths == other.columnWidths
            && rowHeights == other.rowHeights
            && columnTexts.count == other.columnTexts.count
            && zip(columnTexts, other.columnTexts).allSatisfy { $0 === $1 || $0.isEqual(to: $1) }
    }
}

public extension MarkdownRenderedDocument {
    static func placeholder(text: String, fontSize: CGFloat) -> MarkdownRenderedDocument {
        return MarkdownRenderedDocument(
            attributedString: plainTextFragment(text, fontSize: fontSize),
            codeBlocks: [],
            quoteBlocks: [],
            tableBlocks: [],
            hasThematicBreaks: false
        )
    }

    nonisolated(unsafe) private static let plainTextParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        return style.copy() as! NSParagraphStyle
    }()

    static func plainTextFragment(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        return NSAttributedString(
            string: text,
            attributes: [
                .font: PlatformFont.systemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: PlatformColor.markdownLabel,
                .paragraphStyle: plainTextParagraphStyle
            ]
        )
    }
}

struct MarkdownHighlightedCode: @unchecked Sendable {
    let attributedString: NSAttributedString
}

actor MarkdownHighlighterPool {
    static let shared = MarkdownHighlighterPool()

    private var highlightersByTheme: [String: Highlightr] = [:]

    func highlightedCode(
        _ content: String,
        language: String?,
        themeName: String
    ) -> MarkdownHighlightedCode? {
        // Skip Highlightr when we don't know the language. Highlightr's default
        // path with a nil/unknown hint runs auto-detection, scoring every grammar
        // against the source — O(grammars × length) and brutal on large blocks.
        guard let hint = language?.lowercased(),
              let resolvedLanguage = Self.languageName(forHint: hint) else {
            return nil
        }

        let highlighter = highlighter(for: themeName)
        guard let highlighted = highlighter?.highlight(content, as: resolvedLanguage, fastRender: true) else {
            return nil
        }

        return MarkdownHighlightedCode(attributedString: highlighted)
    }

    private func highlighter(for themeName: String) -> Highlightr? {
        if let cachedHighlighter = highlightersByTheme[themeName] {
            return cachedHighlighter
        }

        let highlighter = Highlightr()
        highlighter?.setTheme(to: themeName)

        if let highlighter {
            highlightersByTheme[themeName] = highlighter
        }

        return highlighter
    }

    /// Maps a lowercased fence hint or file extension to a highlight.js language name.
    /// Returning nil signals the caller to fall back to plain monospace styling.
    private static func languageName(forHint hint: String) -> String? {
        switch hint {
        case "swift":                                          return "swift"
        case "js", "javascript", "jsx", "mjs", "node":         return "javascript"
        case "ts", "typescript", "tsx":                        return "typescript"
        case "py", "python", "python3":                        return "python"
        case "rb", "ruby":                                     return "ruby"
        case "rs", "rust":                                     return "rust"
        case "go", "golang":                                   return "go"
        case "c", "h":                                         return "c"
        case "cpp", "c++", "cxx", "cc", "hpp":                 return "cpp"
        case "objc", "objectivec", "objective-c", "m", "mm":   return "objectivec"
        case "java":                                           return "java"
        case "kt", "kotlin", "kts":                            return "kotlin"
        case "cs", "csharp", "c#":                             return "csharp"
        case "php":                                            return "php"
        case "sh", "bash", "shell", "shellscript", "zsh", "console": return "bash"
        case "html", "htm":                                    return "xml"
        case "xml", "svg", "plist":                            return "xml"
        case "css":                                            return "css"
        case "scss", "sass":                                   return "scss"
        case "less":                                           return "less"
        case "json":                                           return "json"
        case "yml", "yaml":                                    return "yaml"
        case "toml", "ini":                                    return "ini"
        case "md", "markdown":                                 return "markdown"
        case "sql":                                            return "sql"
        case "r":                                              return "r"
        case "lua":                                            return "lua"
        case "pl", "perl", "pm":                               return "perl"
        case "dart":                                           return "dart"
        case "ex", "elixir", "exs":                            return "elixir"
        case "erl", "erlang", "hrl":                           return "erlang"
        case "hs", "haskell":                                  return "haskell"
        case "scala":                                          return "scala"
        case "tf", "terraform", "hcl":                         return "hcl"
        case "dockerfile", "docker":                           return "dockerfile"
        case "makefile", "make", "mk":                         return "makefile"
        case "cmake":                                          return "cmake"
        case "groovy", "gradle":                               return "groovy"
        case "vim", "viml":                                    return "vim"
        case "proto", "protobuf":                              return "protobuf"
        case "graphql", "gql":                                 return "graphql"
        case "diff", "patch":                                  return "diff"
        default:                                               return nil
        }
    }
}

public struct MarkdownRenderer: Sendable {
    private enum Segment {
        case markdown(String)
        case codeBlock(String, language: String?)
        case table(headers: [String], rows: [[String]], rawContent: String)
        case images([MarkdownImage])
    }

    private struct RenderedTextUnit {
        let attributedString: NSAttributedString
        let context: BlockContext
    }

    private struct BlockContext: Equatable {
        enum Kind: Equatable {
            case paragraph
            case heading(Int)
            case listItem(ListContext)
            case thematicBreak
        }

        struct ListContext: Equatable {
            enum Marker: Equatable {
                case bullet
                case ordered(Int)
            }

            let marker: Marker
            let level: Int
            let groupIdentity: Int
            /// The list item this text belongs to. An item with several
            /// paragraphs shows its marker only on the first.
            let itemIdentity: Int
        }

        let kind: Kind
        let quoteDepth: Int
        let quoteIdentity: Int?
        let blockIdentity: Int
    }

    private enum ListMarker {
        case bullet
        case ordered(Int)
    }

    private struct MarkdownListContext {
        let marker: ListMarker
        let level: Int
        let groupIdentity: Int
        let itemIdentity: Int
    }

    private struct MarkdownPresentationContext {
        enum Kind {
            case paragraph
            case heading(Int)
            case thematicBreak
        }

        let kind: Kind
        let quoteDepth: Int
        let quoteIdentity: Int?
        let blockIdentity: Int
        let listContext: MarkdownListContext?
    }

    private let bodyFontSize: CGFloat
    private let codeFontSize: CGFloat
    private let themeName: String
    nonisolated(unsafe) let codeBlockBackground: PlatformColor
    private let segmentStyle: MarkdownSegmentCache.Style
    private nonisolated(unsafe) let cachedDefaultParagraphStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedCodeBlockParagraphStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedCodeBlockSpacerStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedUnwrappedCodeParagraphStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedTableSpacerStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedImageStyle: NSParagraphStyle
    private nonisolated(unsafe) let cachedBulletMarkerWidth: CGFloat

    public nonisolated init(fontSize: CGFloat, themeName: String, codeBlockBackground: Color = Color(PlatformColor.quaternarySystemFill)) {
        bodyFontSize = fontSize
        codeFontSize = fontSize - 1
        self.themeName = themeName
        self.codeBlockBackground = PlatformColor(codeBlockBackground)
        segmentStyle = MarkdownSegmentCache.Style(fontSize: fontSize, themeName: themeName, codeBlockBackground: codeBlockBackground)

        let defaultStyle = NSMutableParagraphStyle()
        defaultStyle.lineSpacing = 4
        defaultStyle.paragraphSpacing = 0
        cachedDefaultParagraphStyle = defaultStyle.copy() as! NSParagraphStyle

        let codeStyle = NSMutableParagraphStyle()
        codeStyle.lineSpacing = 3
        codeStyle.firstLineHeadIndent = 10
        codeStyle.headIndent = 10
        codeStyle.tailIndent = -10
        codeStyle.lineBreakMode = .byCharWrapping
        cachedCodeBlockParagraphStyle = codeStyle.copy() as! NSParagraphStyle

        // Clipping keeps each code line on a single line instead of wrapping.
        let unwrappedCodeStyle = NSMutableParagraphStyle()
        unwrappedCodeStyle.lineSpacing = 3
        unwrappedCodeStyle.lineBreakMode = .byClipping
        cachedUnwrappedCodeParagraphStyle = unwrappedCodeStyle.copy() as! NSParagraphStyle

        cachedCodeBlockSpacerStyle = Self.makeSpacerStyle(height: 8)
        cachedTableSpacerStyle = Self.makeSpacerStyle(height: 1)
        cachedImageStyle = NSParagraphStyle()

        let bodyFont = PlatformFont.systemFont(ofSize: bodyFontSize, weight: .regular)
        cachedBulletMarkerWidth = ("•" as NSString).size(withAttributes: [.font: bodyFont]).width
    }

    private static func makeSpacerStyle(height: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        return style.copy() as! NSParagraphStyle
    }

    public nonisolated func render(_ markdown: String) async -> MarkdownRenderedDocument {
        let output = NSMutableAttributedString()
        var codeBlocks: [MarkdownCodeBlock] = []
        var quoteBlocks: [MarkdownQuoteBlock] = []
        var tableBlocks: [MarkdownTableBlock] = []
        var imageBlocks: [MarkdownImageBlock] = []
        var spans: [MarkdownSegmentSpan] = []
        var hasThematicBreaks = false
        var nextCodeBlockID = 0
        var nextTableBlockID = 0

        for segment in parseSegments(markdown) {
            let segmentKey = key(for: segment, codeBlockID: nextCodeBlockID, tableBlockID: nextTableBlockID, imageBlockID: imageBlocks.count)
            let cacheKey = MarkdownSegmentCache.Key(segment: segmentKey, style: segmentStyle)
            let rendered: MarkdownRenderedSegment?
            if let cached = MarkdownSegmentCache.shared.segment(for: cacheKey) {
                rendered = cached
            } else {
                rendered = await render(segment, codeBlockID: nextCodeBlockID, tableBlockID: nextTableBlockID, imageBlockID: imageBlocks.count)
                if let rendered { MarkdownSegmentCache.shared.store(rendered, for: cacheKey) }
            }

            switch segment {
            case .codeBlock: nextCodeBlockID += 1
            case .table: nextTableBlockID += 1
            default: break
            }

            guard let rendered, rendered.attributedString.length > 0 else { continue }

            if output.length > 0 {
                output.append(NSAttributedString(string: "\n\n"))
            }

            let range = NSRange(location: output.length, length: rendered.attributedString.length)
            output.append(rendered.attributedString)

            if case .codeBlock(let content, _) = segment {
                codeBlocks.append(
                    MarkdownCodeBlock(
                        id: nextCodeBlockID - 1,
                        range: range,
                        content: content,
                        layout: rendered.codeLayout
                    )
                )
            }

            if case .table(_, _, let rawContent) = segment {
                tableBlocks.append(
                    MarkdownTableBlock(
                        id: nextTableBlockID - 1,
                        range: range,
                        content: rawContent,
                        headerCharacterCount: rendered.tableHeaderCharacterCount,
                        layout: rendered.tableLayout,
                        columnWidthLimits: rendered.tableColumnWidthLimits
                    )
                )
                tableBlocks[tableBlocks.count - 1].mediaCells = rendered.tableMedia
            }

            imageBlocks += rendered.imageBlocks.map { block in
                MarkdownImageBlock(
                    id: block.id,
                    range: NSRange(location: block.range.location + range.location, length: block.range.length),
                    images: block.images
                )
            }

            if rendered.hasThematicBreaks { hasThematicBreaks = true }
            if !rendered.quoteBlocks.isEmpty {
                let offsetBlocks = rendered.quoteBlocks.map { block in
                    MarkdownQuoteBlock(
                        range: NSRange(location: block.range.location + range.location, length: block.range.length),
                        depth: block.depth,
                        identity: block.identity
                    )
                }
                mergeQuoteBlocks(&quoteBlocks, with: offsetBlocks)
            }

            switch segment {
            case .codeBlock:
                // The overlaid iOS block includes its own padding, so it needs no overhang.
                if rendered.codeLayout == nil {
                    appendBlockOverhangSpacer(to: output, style: cachedCodeBlockSpacerStyle)
                }
            case .table:
                appendBlockOverhangSpacer(to: output, style: cachedTableSpacerStyle)
            default:
                break
            }

            spans.append(MarkdownSegmentSpan(key: cacheKey, range: NSRange(location: range.location, length: output.length - range.location)))
        }

        return MarkdownRenderedDocument(
            attributedString: output,
            codeBlocks: codeBlocks,
            quoteBlocks: quoteBlocks,
            tableBlocks: tableBlocks,
            imageBlocks: imageBlocks,
            hasThematicBreaks: hasThematicBreaks,
            segments: spans
        )
    }

    private nonisolated func key(for segment: Segment, codeBlockID: Int, tableBlockID: Int, imageBlockID: Int) -> MarkdownSegmentKey {
        switch segment {
        case .markdown(let markdown):
            MarkdownSegmentKey(kind: .markdown, source: markdown, firstBlockID: 0)
        case .codeBlock(let code, let language):
            MarkdownSegmentKey(kind: .codeBlock(language: language), source: code, firstBlockID: codeBlockID)
        case .table(_, _, let rawContent):
            MarkdownSegmentKey(kind: .table, source: rawContent, firstBlockID: tableBlockID)
        case .images(let images):
            MarkdownSegmentKey(
                kind: .images,
                source: images.map { [$0.altText, $0.source, $0.title ?? ""].joined(separator: "\u{1}") }.joined(separator: "\u{2}"),
                firstBlockID: imageBlockID
            )
        }
    }

    /// One segment's text with block ranges relative to its start; `nil` when it renders to nothing.
    private nonisolated func render(_ segment: Segment, codeBlockID: Int, tableBlockID: Int, imageBlockID: Int) async -> MarkdownRenderedSegment? {
        switch segment {
        case .markdown(let markdown):
            guard let result = renderedMarkdownSegment(from: markdown) else { return nil }
            return MarkdownRenderedSegment(
                attributedString: result.attributedString,
                quoteBlocks: result.quoteBlocks,
                hasThematicBreaks: result.hasThematicBreaks
            )
        case .codeBlock(let code, let language):
            let codeResult = await renderedCodeBlock(content: code, language: language, blockID: codeBlockID)
            return MarkdownRenderedSegment(attributedString: codeResult.attributedString, codeLayout: codeResult.layout)
        case .table(let headers, let rows, _):
            let tableResult = renderedTableResult(headers: headers, rows: rows, blockID: tableBlockID)
            return MarkdownRenderedSegment(
                attributedString: tableResult.attributedString,
                tableHeaderCharacterCount: tableResult.headerCharacterCount,
                tableMedia: tableResult.mediaCells,
                tableLayout: tableResult.layout,
                tableColumnWidthLimits: tableResult.columnWidthLimits
            )
        case .images(let images):
            let imageResult = renderedImages(images, blockID: imageBlockID)
            return MarkdownRenderedSegment(attributedString: imageResult.attributedString, imageBlocks: [imageResult.block])
        }
    }

    private nonisolated func appendBlockOverhangSpacer(to output: NSMutableAttributedString, style: NSParagraphStyle) {
        output.append(NSAttributedString(
            string: "\n\u{200B}",
            attributes: [
                .font: PlatformFont.systemFont(ofSize: 0.1),
                .foregroundColor: PlatformColor.clear,
                .paragraphStyle: style
            ]
        ))
    }

    private struct RenderedMarkdownResult {
        let attributedString: NSAttributedString
        let quoteBlocks: [MarkdownQuoteBlock]
        let hasThematicBreaks: Bool
    }

    private nonisolated func renderedMarkdownSegment(from markdown: String) -> RenderedMarkdownResult? {
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let result = styledMarkdown(markdown)
        guard result.attributedString.length > 0 else { return nil }
        return result
    }

    private nonisolated func renderedCodeBlock(
        content: String,
        language: String?,
        blockID: Int
    ) async -> (attributedString: NSAttributedString, layout: MarkdownCodeLayout?) {
        let codeFont = PlatformFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
        let output: NSMutableAttributedString

        if let highlighted = await MarkdownHighlighterPool.shared.highlightedCode(
            content,
            language: language,
            themeName: themeName
        )?.attributedString {
            output = NSMutableAttributedString(attributedString: highlighted)
        } else {
            output = NSMutableAttributedString(
                string: content,
                attributes: [.foregroundColor: PlatformColor.markdownLabel]
            )
        }

        #if os(macOS)
        output.addAttributes([
            .font: codeFont,
            .paragraphStyle: codeBlockParagraphStyle(),
            .markdownCodeBlockID: blockID
        ], range: output.fullRange)

        return (output, nil)
        #else
        // iOS: code never wraps. The text reserves a blank line as tall as the
        // block and MarkdownContainerView overlays a horizontally scrolling
        // MarkdownCodeBlockView there.
        output.addAttributes([
            .font: codeFont,
            .paragraphStyle: cachedUnwrappedCodeParagraphStyle
        ], range: output.fullRange)

        let textLayout = MarkdownTextLayout(output, width: MarkdownTextLayout.unlimitedWidth)
        let layout = MarkdownCodeLayout(
            text: output,
            textSize: CGSize(width: ceil(textLayout.usedSize.width), height: ceil(textLayout.usedSize.height))
        )
        return (placeholderLine(height: layout.height, attribute: .markdownCodeBlockID, blockID: blockID), layout)
        #endif
    }

    private nonisolated func parseSegments(_ markdown: String) -> [Segment] {
        let lines = Self.lines(of: markdown)
        var segments: [Segment] = []
        var markdownLines: [String] = []
        var index = 0

        func flushMarkdownLines() {
            for piece in MarkdownImageSyntax.split(markdownLines) {
                switch piece {
                case .markdown(let lines):
                    for block in MarkdownBlockSplitter.blocks(MarkdownBlockSplitter.separatingNumberedLists(lines)) {
                        let chunk = block.joined(separator: "\n")
                        if !chunk.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) {
                            segments.append(.markdown(chunk))
                        }
                    }
                case .images(let images):
                    segments.append(.images(images))
                }
            }
            markdownLines.removeAll(keepingCapacity: true)
        }

        while index < lines.count {
            let line = lines[index]
            // Only a line with a backtick or a pipe can start a code block or a table.
            guard line.containsUTF8(UInt8(ascii: "`"), or: UInt8(ascii: "|")) else {
                markdownLines.append(line)
                index += 1
                continue
            }
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix("```") {
                flushMarkdownLines()

                let language = parseCodeBlockLanguage(from: trimmed)
                var codeLines: [String] = []
                index += 1

                while index < lines.count, !Self.closesCodeBlock(lines[index]) {
                    codeLines.append(lines[index])
                    index += 1
                }

                if index < lines.count {
                    index += 1
                }

                segments.append(.codeBlock(codeLines.joined(separator: "\n"), language: language))
                continue
            }

            if isTableRow(trimmed),
               index + 1 < lines.count,
               isTableSeparator(lines[index + 1]) {
                flushMarkdownLines()

                let headers = parseTableCells(trimmed)
                let separatorLine = lines[index + 1]
                var tableLines = [line, separatorLine]
                index += 2

                var rows: [[String]] = []
                while index < lines.count, isTableRow(lines[index]) {
                    rows.append(parseTableCells(lines[index]))
                    tableLines.append(lines[index])
                    index += 1
                }

                segments.append(.table(
                    headers: headers,
                    rows: rows,
                    rawContent: tableLines.joined(separator: "\n")
                ))
                continue
            }

            markdownLines.append(line)
            index += 1
        }

        flushMarkdownLines()
        return segments
    }

    /// One invisible character per image, so selecting part of them copies
    /// just those, all on one line that the layout manager sizes to fit them.
    private nonisolated func renderedImages(
        _ images: [MarkdownImage],
        blockID: Int
    ) -> (attributedString: NSAttributedString, block: MarkdownImageBlock) {
        let string = NSAttributedString(
            string: String(repeating: "\u{200B}", count: images.count),
            attributes: [
                .font: PlatformFont.systemFont(ofSize: 0.1),
                .foregroundColor: PlatformColor.clear,
                .paragraphStyle: cachedImageStyle,
                .markdownImageBlockID: blockID
            ]
        )
        return (string, MarkdownImageBlock(id: blockID, range: NSRange(location: 0, length: images.count), images: images))
    }

    /// The lines of a text, split at every newline character as
    /// `components(separatedBy: .newlines)` splits them: U+000A to U+000D,
    /// U+0085, U+2028 and U+2029, each on its own, so CRLF leaves an empty line.
    nonisolated static func lines(of text: String) -> [String] {
        let fast = text.utf8.withContiguousStorageIfAvailable { bytes -> [String] in
            var lines: [String] = []
            var start = 0
            var index = 0
            let count = bytes.count
            while index < count {
                let byte = bytes[index]
                var width = 0
                if byte >= 0x0A && byte <= 0x0D {
                    width = 1
                } else if byte == 0xC2, index + 1 < count, bytes[index + 1] == 0x85 {
                    width = 2 // U+0085
                } else if byte == 0xE2, index + 2 < count, bytes[index + 1] == 0x80, bytes[index + 2] == 0xA8 || bytes[index + 2] == 0xA9 {
                    width = 3 // U+2028, U+2029
                }
                if width > 0 {
                    lines.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self))
                    index += width
                    start = index
                } else {
                    index += 1
                }
            }
            lines.append(String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<count]), as: UTF8.self))
            return lines
        }
        if let fast { return fast }
        var lines: [String] = []
        let scalars = text.unicodeScalars
        var start = scalars.startIndex
        var index = start
        while index < scalars.endIndex {
            let value = scalars[index].value
            let next = scalars.index(after: index)
            if (0x0A...0x0D).contains(value) || value == 0x85 || value == 0x2028 || value == 0x2029 {
                lines.append(String(scalars[start..<index]))
                start = next
            }
            index = next
        }
        lines.append(String(scalars[start...]))
        return lines
    }

    /// Whether a line is a closing fence: three backticks and whitespace.
    private nonisolated static func closesCodeBlock(_ line: String) -> Bool {
        line.containsUTF8(UInt8(ascii: "`")) && line.trimmingCharacters(in: .whitespaces) == "```"
    }

    private nonisolated func parseCodeBlockLanguage(from trimmedFenceLine: String) -> String? {
        let languageHint = trimmedFenceLine
            .dropFirst(3)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !languageHint.isEmpty else {
            return nil
        }

        return languageHint
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init)
    }

    private nonisolated func isTableRow(_ line: String) -> Bool {
        guard line.containsUTF8(UInt8(ascii: "|")) else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("|") && !trimmed.hasPrefix("```")
    }

    private nonisolated func isTableSeparator(_ line: String) -> Bool {
        MarkdownTableBlock.isSeparatorLine(line)
    }

    private nonisolated func parseTableCells(_ line: String) -> [String] {
        MarkdownTableBlock.parseCells(from: line)
    }

    /// A table cell's inline Markdown with its fonts resolved, before any
    /// paragraph style is applied.
    private nonisolated func styledTableCell(_ text: String, font: PlatformFont, isHeader: Bool) -> NSMutableAttributedString {
        let cellContent: NSMutableAttributedString
        if let parsed = try? NSAttributedString(
            markdown: text,
            options: .init(
                allowsExtendedAttributes: true,
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible
            ),
            baseURL: nil
        ) {
            cellContent = NSMutableAttributedString(attributedString: parsed)
            normalizeFonts(in: cellContent)
            applyInlineCodeStyling(to: cellContent)
        } else {
            cellContent = NSMutableAttributedString(string: text)
        }

        let fullRange = cellContent.fullRange
        cellContent.enumerateAttributes(in: fullRange) { attributes, range, _ in
            let existing = attributes[.font] as? PlatformFont ?? font
            let traits = existing.fontDescriptor.symbolicTraits
            let intent = Self.inlinePresentationIntent(from: attributes[.markdownInlinePresentationIntent])
            let isBold = isHeader || traits.contains(.markdownBold) || intent.contains(.stronglyEmphasized)

            var resolved: PlatformFont
            if traits.contains(.markdownMonoSpace) {
                resolved = isBold ? .monospacedSystemFont(ofSize: existing.pointSize, weight: .semibold) : existing
            } else {
                resolved = .systemFont(ofSize: font.pointSize, weight: isBold ? .semibold : .regular)
            }
            if intent.contains(.emphasized) {
                resolved = resolved.markdownItalic
            }
            cellContent.addAttribute(.font, value: resolved, range: range)

            // Text views turn bold and italic intents into fonts when the text
            // is set, which would draw cells wider than they were measured.
            let remainingIntent = intent.subtracting([.stronglyEmphasized, .emphasized])
            if remainingIntent != intent {
                if remainingIntent.isEmpty {
                    cellContent.removeAttribute(.markdownInlinePresentationIntent, range: range)
                } else {
                    cellContent.addAttribute(.markdownInlinePresentationIntent, value: NSNumber(value: remainingIntent.rawValue), range: range)
                }
            }
        }
        cellContent.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                cellContent.addAttribute(.foregroundColor, value: PlatformColor.markdownLabel, range: range)
            }
        }
        return cellContent
    }

    /// The narrowest width that fits a cell's longest word, capped so long
    /// tokens like paths wrap, through the width of the cell on one line.
    private nonisolated func tableCellWidthLimits(of cell: NSAttributedString) -> ClosedRange<CGFloat> {
        let widest = ceil(cell.size().width)
        let string = cell.string
        let longestWord = string.split(whereSeparator: \.isWhitespace)
            .map { ceil(cell.attributedSubstring(from: NSRange($0.startIndex..<$0.endIndex, in: string)).size().width) }
            .max() ?? 0
        return min(longestWord, 200, widest)...widest
    }

    private struct RenderedTableResult {
        let attributedString: NSAttributedString
        let headerCharacterCount: Int
        var layout: MarkdownTableLayout?
        var columnWidthLimits: [ClosedRange<CGFloat>] = []
        var mediaCells: [MarkdownTableMedia] = []
    }

    private nonisolated func renderedTableResult(
        headers: [String],
        rows: [[String]],
        blockID: Int
    ) -> RenderedTableResult {
        let columnCount = max(headers.count, rows.map(\.count).max() ?? 0)
        guard columnCount > 0 else {
            return RenderedTableResult(
                attributedString: NSAttributedString(),
                headerCharacterCount: 0
            )
        }

        let headerFont = PlatformFont.systemFont(ofSize: bodyFontSize, weight: .semibold)
        let cellFont = bodyFont()
        var mediaCells: [MarkdownTableMedia] = []
        let cells = ([headers] + rows).enumerated().map { row, values in
            (0..<columnCount).map { column in
                let text = column < values.count ? values[column] : ""
                if let media = MarkdownTableMedia(text, row: row, column: column) {
                    mediaCells.append(media)
                    return media.placeholder
                }
                let font = row == 0 ? headerFont : cellFont
                let content = styledTableCell(text, font: font, isHeader: row == 0)
                #if !os(macOS)
                // The column text view needs a paragraph to space even an empty cell.
                if content.length == 0 {
                    content.append(NSAttributedString(string: " ", attributes: [.font: font]))
                }
                #endif
                return content
            }
        }

        #if os(macOS)
        return renderedTableResultMac(rows: cells, mediaCells: mediaCells, blockID: blockID)
        #else
        return renderedTableResultScrollable(rows: cells, mediaCells: mediaCells, blockID: blockID)
        #endif
    }

    #if os(macOS)
    private nonisolated func renderedTableResultMac(
        rows: [[NSMutableAttributedString]],
        mediaCells: [MarkdownTableMedia],
        blockID: Int
    ) -> RenderedTableResult {
        var mediaCells = mediaCells
        let table = NSTextTable()
        table.numberOfColumns = rows[0].count
        table.setContentWidth(100, type: .percentageValueType)
        table.hidesEmptyCells = false
        table.collapsesBorders = true

        // Columns get absolute widths when MarkdownPlainTextView fits the table
        // to its width; until then they share it evenly.
        var columnWidthLimits = rows[0].map(tableCellWidthLimits)
        for row in rows.dropFirst() {
            for (col, cell) in row.enumerated() {
                let limits = tableCellWidthLimits(of: cell)
                columnWidthLimits[col] = max(columnWidthLimits[col].lowerBound, limits.lowerBound)...max(columnWidthLimits[col].upperBound, limits.upperBound)
            }
        }

        for cell in mediaCells {
            let limits = columnWidthLimits[cell.column]
            columnWidthLimits[cell.column] = max(96, limits.lowerBound)...max(220, limits.upperBound)
        }
        var nextMedia = 0
        let alternateRowColor = codeBlockBackground
        let output = NSMutableAttributedString()

        func makeCellString(row: Int, col: Int, content: NSMutableAttributedString, font: PlatformFont) -> NSAttributedString {
            let block = NSTextTableBlock(
                table: table,
                startingRow: row,
                rowSpan: 1,
                startingColumn: col,
                columnSpan: 1
            )

            block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
            block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .minX)
            block.setWidth(8, type: .absoluteValueType, for: .padding, edge: .maxX)

            block.setWidth(0.5, type: .absoluteValueType, for: .border)
            block.setBorderColor(.markdownSeparator)

            // The header and every other body row are shaded.
            block.backgroundColor = row % 2 == 0 ? alternateRowColor : .clear

            let style = NSMutableParagraphStyle()
            style.textBlocks = [block]
            style.lineSpacing = 2
            style.lineBreakMode = .byWordWrapping
            if nextMedia < mediaCells.count, mediaCells[nextMedia].row == row, mediaCells[nextMedia].column == col {
                mediaCells[nextMedia].offset = output.length
                style.minimumLineHeight = mediaCells[nextMedia].height
                style.lineBreakMode = .byClipping
                nextMedia += 1
            }

            content.addAttributes([
                .paragraphStyle: style,
                .markdownTableBlockID: blockID
            ], range: content.fullRange)

            content.append(NSAttributedString(
                string: "\n",
                attributes: [
                    .font: font,
                    .foregroundColor: PlatformColor.markdownLabel,
                    .paragraphStyle: style,
                    .markdownTableBlockID: blockID
                ]
            ))

            return content
        }

        let headerFont = PlatformFont.systemFont(ofSize: bodyFontSize, weight: .semibold)
        let cellFont = bodyFont()
        for col in rows[0].indices {
            output.append(makeCellString(row: 0, col: col, content: rows[0][col], font: headerFont))
        }
        let headerCharCount = output.length

        for (rowIdx, row) in rows.enumerated().dropFirst() {
            for (col, cell) in row.enumerated() {
                output.append(makeCellString(row: rowIdx, col: col, content: cell, font: cellFont))
            }
        }

        return RenderedTableResult(
            attributedString: output,
            headerCharacterCount: headerCharCount,
            columnWidthLimits: columnWidthLimits,
            mediaCells: mediaCells
        )
    }
    #endif

    #if !os(macOS)
    // iOS: NSTextTable / NSTextTableBlock are AppKit-only and not rendered by
    // UITextView's TextKit. Instead the text reserves a blank line as tall as the
    // table, and MarkdownContainerView overlays a horizontally scrolling
    // MarkdownTableView there that draws the pre-measured cells.
    private nonisolated func renderedTableResultScrollable(
        rows: [[NSMutableAttributedString]],
        mediaCells: [MarkdownTableMedia],
        blockID: Int
    ) -> RenderedTableResult {
        var mediaCells = mediaCells
        let columnCount = rows[0].count
        let cellStyle = NSMutableParagraphStyle()
        cellStyle.lineSpacing = 2
        cellStyle.lineBreakMode = .byWordWrapping

        // Columns grow to fit their widest cell up to a cap, past which cells
        // wrap; the table scrolls horizontally when columns exceed the width.
        let padding = MarkdownTableLayout.cellPadding
        var columnWidths = [CGFloat](repeating: 0, count: columnCount)
        for row in rows {
            for (col, cell) in row.enumerated() {
                cell.addAttribute(.paragraphStyle, value: cellStyle, range: cell.fullRange)
                let width = min(ceil(cell.size().width), MarkdownTableLayout.maxCellTextWidth)
                columnWidths[col] = max(columnWidths[col], width + padding.width * 2)
            }
        }

        for cell in mediaCells {
            columnWidths[cell.column] = max(columnWidths[cell.column], MarkdownTableMedia.width + padding.width * 2)
        }

        // Each column is one text view: its cells are paragraphs. Lay each
        // column out once to measure its cells in place, then pad every
        // paragraph so the next cell starts at the top of its row.
        var columnTexts: [NSMutableAttributedString] = []
        var cellHeights = [[CGFloat]](repeating: [], count: columnCount)
        var paragraphRanges = [[NSRange]](repeating: [], count: columnCount)
        for col in 0..<columnCount {
            let text = NSMutableAttributedString()
            for (rowIndex, row) in rows.enumerated() {
                let start = text.length
                text.append(row[col])
                if rowIndex < rows.count - 1 {
                    text.append(NSAttributedString(string: "\n", attributes: row[col].attributes(at: row[col].length - 1, effectiveRange: nil)))
                }
                paragraphRanges[col].append(NSRange(location: start, length: text.length - start))
            }
            let textLayout = MarkdownTextLayout(text, width: columnWidths[col] - padding.width * 2)
            cellHeights[col] = paragraphRanges[col].map { textLayout.height(ofCharacterRange: $0) }
            columnTexts.append(text)
        }

        var rowHeights: [CGFloat] = rows.indices.map { rowIndex in
            ceil(cellHeights.map { $0[rowIndex] }.max() ?? 0) + padding.height * 2
        }

        if !mediaCells.isEmpty {
            for cell in mediaCells {
                rowHeights[cell.row] = max(rowHeights[cell.row], cell.height + padding.height * 2)
            }
            let x = columnWidths.reduce(into: [padding.width]) { $0.append($0.last! + $1) }
            let y = rowHeights.reduce(into: [padding.height]) { $0.append($0.last! + $1) }
            for index in mediaCells.indices {
                let cell = mediaCells[index]
                mediaCells[index].origin = CGPoint(x: x[cell.column], y: y[cell.row])
            }
        }

        for col in 0..<columnCount {
            for (rowIndex, range) in paragraphRanges[col].enumerated() {
                let style = cellStyle.mutableCopy() as! NSMutableParagraphStyle
                style.paragraphSpacing = rowHeights[rowIndex] - cellHeights[col][rowIndex]
                columnTexts[col].addAttribute(.paragraphStyle, value: style, range: range)
            }
        }

        let layout = MarkdownTableLayout(columnTexts: columnTexts, columnWidths: columnWidths, rowHeights: rowHeights)

        return RenderedTableResult(
            attributedString: placeholderLine(height: layout.height, attribute: .markdownTableBlockID, blockID: blockID),
            headerCharacterCount: 0,
            layout: layout,
            mediaCells: mediaCells
        )
    }

    /// An invisible line of a fixed height that reserves room for an overlaid view.
    private nonisolated func placeholderLine(height: CGFloat, attribute: NSAttributedString.Key, blockID: Int) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height

        return NSAttributedString(
            string: "\u{200B}",
            attributes: [
                .font: PlatformFont.systemFont(ofSize: 0.1),
                .foregroundColor: PlatformColor.clear,
                .paragraphStyle: style,
                attribute: blockID
            ]
        )
    }
    #endif

    private nonisolated func styledMarkdown(_ markdown: String) -> RenderedMarkdownResult {
        let parsed: NSMutableAttributedString

        if let attributed = try? NSAttributedString(
            markdown: markdown,
            options: .init(
                allowsExtendedAttributes: true,
                interpretedSyntax: .full,
                failurePolicy: .returnPartiallyParsedIfPossible
            ),
            baseURL: nil
        ) {
            parsed = NSMutableAttributedString(attributedString: attributed)
        } else {
            parsed = NSMutableAttributedString(string: markdown)
        }

        let units = renderedTextUnits(from: parsed)
        let output = NSMutableAttributedString()
        var quoteBlocks: [MarkdownQuoteBlock] = []
        var hasThematicBreaks = false
        var index = 0
        let layout = listLayout(for: units)
        var renderedLists = Set<Int>()
        var renderedListItems = Set<Int>()

        while index < units.count {
            let unit = units[index]

            switch unit.context.kind {
            case .listItem:
                if output.length > 0 {
                    output.append(NSAttributedString(string: "\n\n"))
                }

                // A run of list text, nested lists included, is one block: its
                // lines follow each other with list spacing, not blank lines.
                let blockStart = output.length
                var previous: BlockContext.ListContext?
                while index < units.count,
                      case .listItem(let listContext) = units[index].context.kind,
                      units[index].context.quoteDepth == unit.context.quoteDepth,
                      units[index].context.quoteIdentity == unit.context.quoteIdentity {
                    let continuesItem = !renderedListItems.insert(listContext.itemIdentity).inserted
                    let isLoose = layout.looseLists.contains(listContext.groupIdentity)

                    var spacingBefore: CGFloat = 0
                    if let previous {
                        output.append(NSAttributedString(string: "\n"))
                        if continuesItem {
                            spacingBefore = Self.looseListSpacing
                        } else if renderedLists.contains(listContext.groupIdentity) {
                            spacingBefore = isLoose ? Self.looseListSpacing : 0
                        } else if listContext.level <= previous.level {
                            // A separate list right after this one.
                            spacingBefore = Self.looseListSpacing
                        }
                    }

                    output.append(styledListItem(
                        units[index],
                        showsMarker: !continuesItem,
                        markerWidth: layout.markerWidths[listContext.groupIdentity],
                        spacingBefore: spacingBefore
                    ))
                    renderedLists.insert(listContext.groupIdentity)
                    previous = listContext
                    index += 1
                }

                if unit.context.quoteDepth > 0 {
                    let length = output.length - blockStart
                    if length > 0 {
                        quoteBlocks.append(MarkdownQuoteBlock(
                            range: NSRange(location: blockStart, length: length),
                            depth: unit.context.quoteDepth,
                            identity: unit.context.quoteIdentity ?? unit.context.blockIdentity
                        ))
                    }
                }

            default:
                if output.length > 0 {
                    output.append(NSAttributedString(string: "\n\n"))
                }

                if case .thematicBreak = unit.context.kind {
                    hasThematicBreaks = true
                }

                let blockStart = output.length
                output.append(styledBlock(unit))

                if unit.context.quoteDepth > 0 {
                    let length = output.length - blockStart
                    if length > 0 {
                        quoteBlocks.append(MarkdownQuoteBlock(
                            range: NSRange(location: blockStart, length: length),
                            depth: unit.context.quoteDepth,
                            identity: unit.context.quoteIdentity ?? unit.context.blockIdentity
                        ))
                    }
                }

                index += 1
            }
        }

        return RenderedMarkdownResult(attributedString: output, quoteBlocks: quoteBlocks, hasThematicBreaks: hasThematicBreaks)
    }

    private nonisolated func renderedTextUnits(from attributedString: NSAttributedString) -> [RenderedTextUnit] {
        let fullRange = attributedString.fullRange
        guard fullRange.length > 0 else { return [] }

        var units: [RenderedTextUnit] = []
        var currentContext: BlockContext?
        var currentString = NSMutableAttributedString()

        func flushCurrentUnit() {
            guard let currentContext, currentString.length > 0 else { return }
            units.append(
                RenderedTextUnit(
                    attributedString: NSAttributedString(attributedString: currentString),
                    context: currentContext
                )
            )
            currentString = NSMutableAttributedString()
        }

        attributedString.enumerateAttributes(in: fullRange) { attributes, range, _ in
            let context = blockContext(for: attributes[.markdownPresentationIntent] as? PresentationIntent)
            let substring = NSMutableAttributedString(
                attributedString: attributedString.attributedSubstring(from: range)
            )
            substring.removeAttribute(.markdownPresentationIntent, range: substring.fullRange)
            substring.removeAttribute(.markdownListItemDelimiter, range: substring.fullRange)

            if currentContext == context {
                currentString.append(substring)
            } else {
                flushCurrentUnit()
                currentContext = context
                currentString = substring
            }
        }

        flushCurrentUnit()
        return units
    }

    private nonisolated func blockContext(for presentationIntent: PresentationIntent?) -> BlockContext {
        let context = presentationContext(for: presentationIntent)

        if let listContext = context.listContext {
            return BlockContext(
                kind: .listItem(
                    .init(
                        marker: listMarker(for: listContext.marker),
                        level: listContext.level,
                        groupIdentity: listContext.groupIdentity,
                        itemIdentity: listContext.itemIdentity
                    )
                ),
                quoteDepth: context.quoteDepth,
                quoteIdentity: context.quoteIdentity,
                blockIdentity: context.blockIdentity
            )
        }

        let kind: BlockContext.Kind
        switch context.kind {
        case .paragraph:
            kind = .paragraph
        case .heading(let level):
            kind = .heading(level)
        case .thematicBreak:
            kind = .thematicBreak
        }

        return BlockContext(
            kind: kind,
            quoteDepth: context.quoteDepth,
            quoteIdentity: context.quoteIdentity,
            blockIdentity: context.blockIdentity
        )
    }

    private nonisolated func presentationContext(for presentationIntent: PresentationIntent?) -> MarkdownPresentationContext {
        let components = presentationIntent?.components ?? []
        let quoteIdentity = components.first { component in
            if case .blockQuote = component.kind {
                true
            } else {
                false
            }
        }?.identity
        let quoteDepth = components.reduce(into: 0) { count, component in
            if case .blockQuote = component.kind {
                count += 1
            }
        }

        if let thematicBreak = components.first(where: isThematicBreak) {
            return MarkdownPresentationContext(
                kind: .thematicBreak,
                quoteDepth: quoteDepth,
                quoteIdentity: quoteIdentity,
                blockIdentity: thematicBreak.identity,
                listContext: nil
            )
        }

        if let header = components.first(where: isHeader) {
            guard case let .header(level) = header.kind else {
                return MarkdownPresentationContext(
                    kind: .paragraph,
                    quoteDepth: quoteDepth,
                    quoteIdentity: quoteIdentity,
                    blockIdentity: header.identity,
                    listContext: nil
                )
            }

            return MarkdownPresentationContext(
                kind: .heading(level),
                quoteDepth: quoteDepth,
                quoteIdentity: quoteIdentity,
                blockIdentity: header.identity,
                listContext: nil
            )
        }

        let paragraph = components.first(where: isParagraph)
        let listItem = components.first(where: isListItem)
        let list = components.first(where: isList)

        let listContext: MarkdownListContext?
        if let listItem, let list {
            let marker: ListMarker
            switch (list.kind, listItem.kind) {
            case (.orderedList, .listItem(let ordinal)):
                marker = .ordered(ordinal)
            default:
                marker = .bullet
            }

            // Only lists nest a list's markers; a block quote around it is
            // indented by the quote itself.
            listContext = MarkdownListContext(
                marker: marker,
                level: max(components.count(where: isList), 1),
                groupIdentity: list.identity,
                itemIdentity: listItem.identity
            )
        } else {
            listContext = nil
        }

        return MarkdownPresentationContext(
            kind: .paragraph,
            quoteDepth: quoteDepth,
            quoteIdentity: quoteIdentity,
            blockIdentity: paragraph?.identity ?? components.first?.identity ?? 0,
            listContext: listContext
        )
    }

    private nonisolated func isParagraph(_ component: PresentationIntent.IntentType) -> Bool {
        if case .paragraph = component.kind { true } else { false }
    }

    private nonisolated func isHeader(_ component: PresentationIntent.IntentType) -> Bool {
        if case .header = component.kind { true } else { false }
    }

    private nonisolated func isList(_ component: PresentationIntent.IntentType) -> Bool {
        switch component.kind {
        case .orderedList, .unorderedList: true
        default: false
        }
    }

    private nonisolated func isListItem(_ component: PresentationIntent.IntentType) -> Bool {
        if case .listItem = component.kind { true } else { false }
    }

    private nonisolated func isThematicBreak(_ component: PresentationIntent.IntentType) -> Bool {
        if case .thematicBreak = component.kind { true } else { false }
    }

    private nonisolated func styledBlock(_ unit: RenderedTextUnit) -> NSAttributedString {
        switch unit.context.kind {
        case .listItem:
            return styledListItem(unit)
        case .thematicBreak:
            return thematicBreakAttributedString(quoteDepth: unit.context.quoteDepth)
        case .paragraph, .heading:
            let output = NSMutableAttributedString(attributedString: unit.attributedString)
            normalizeFonts(in: output)

            let paragraphStyle = paragraphStyle(
                paragraphStyle(),
                adjustedForQuoteDepth: unit.context.quoteDepth
            )
            let foregroundColor = unit.context.quoteDepth > 0 ? quoteTextColor() : PlatformColor.markdownLabel

            output.addAttribute(.paragraphStyle, value: paragraphStyle, range: output.fullRange)
            output.addAttribute(.foregroundColor, value: foregroundColor, range: output.fullRange)

            if case .heading(let level) = unit.context.kind {
                output.addAttribute(.font, value: headingFont(for: level), range: output.fullRange)
            }

            applyInlineCodeStyling(to: output)
            return output
        }
    }

    /// Space above a list paragraph that follows a blank line in the source:
    /// an item's later paragraphs, and every item of a list that has them.
    private nonisolated static let looseListSpacing: CGFloat = 8

    private struct ListLayout {
        /// The widest marker of each list, so all its items' text lines up.
        var markerWidths: [Int: CGFloat] = [:]
        /// Lists with an item of several paragraphs.
        var looseLists: Set<Int> = []
    }

    private nonisolated func listLayout(for units: [RenderedTextUnit]) -> ListLayout {
        var layout = ListLayout()
        var paragraphsPerItem: [Int: Int] = [:]
        for unit in units {
            guard case .listItem(let listContext) = unit.context.kind else { continue }
            let width = markerWidth(for: markerText(for: listContext.marker))
            layout.markerWidths[listContext.groupIdentity] = max(layout.markerWidths[listContext.groupIdentity] ?? 0, width)
            paragraphsPerItem[listContext.itemIdentity, default: 0] += 1
            if paragraphsPerItem[listContext.itemIdentity, default: 0] > 1 {
                layout.looseLists.insert(listContext.groupIdentity)
            }
        }
        return layout
    }

    private nonisolated func styledListItem(
        _ unit: RenderedTextUnit,
        showsMarker: Bool = true,
        markerWidth: CGFloat? = nil,
        spacingBefore: CGFloat = 0
    ) -> NSAttributedString {
        guard case .listItem(let listContext) = unit.context.kind else {
            return styledBlock(unit)
        }

        let marker = markerText(for: listContext.marker)
        let markerIndent = CGFloat(max(0, listContext.level - 1)) * 20
        let style = paragraphStyle(
            listParagraphStyle(markerIndent: markerIndent, markerWidth: markerWidth ?? self.markerWidth(for: marker)),
            adjustedForQuoteDepth: unit.context.quoteDepth
        )
        let foregroundColor = unit.context.quoteDepth > 0 ? quoteTextColor() : PlatformColor.markdownLabel

        let output = NSMutableAttributedString()
        if showsMarker {
            output.append(NSAttributedString(
                string: "\(marker)\t",
                attributes: [
                    .font: bodyFont(),
                    .foregroundColor: foregroundColor
                ]
            ))
        }

        let content = NSMutableAttributedString(attributedString: unit.attributedString)
        normalizeFonts(in: content)
        content.addAttribute(.foregroundColor, value: foregroundColor, range: content.fullRange)
        applyInlineCodeStyling(to: content)
        output.append(content)

        // A hard line break leaves a newline in the item's text. Each line after
        // the marker's starts at the item's text, not back at the marker.
        let string = output.string as NSString
        var location = 0
        while location < string.length {
            let lineRange = string.paragraphRange(for: NSRange(location: location, length: 0))
            let lineStyle = style.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            if location > 0 || !showsMarker {
                lineStyle.firstLineHeadIndent = lineStyle.headIndent
            }
            if location > 0 {
                lineStyle.paragraphSpacingBefore = 0
            } else {
                lineStyle.paragraphSpacingBefore = max(lineStyle.paragraphSpacingBefore, spacingBefore)
            }
            if NSMaxRange(lineRange) < string.length {
                lineStyle.paragraphSpacing = 0
            }
            output.addAttribute(.paragraphStyle, value: lineStyle, range: lineRange)
            location = NSMaxRange(lineRange)
        }

        return output
    }

    private nonisolated func thematicBreakAttributedString(quoteDepth: Int) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = 16
        style.maximumLineHeight = 16
        let adjustedStyle = paragraphStyle(style, adjustedForQuoteDepth: quoteDepth)

        return NSAttributedString(
            string: "\u{200B}",
            attributes: [
                .font: PlatformFont.systemFont(ofSize: 1),
                .foregroundColor: PlatformColor.clear,
                .paragraphStyle: adjustedStyle,
                .markdownThematicBreak: true
            ]
        )
    }

    private nonisolated func listMarker(for marker: ListMarker) -> BlockContext.ListContext.Marker {
        switch marker {
        case .bullet:
            return .bullet
        case .ordered(let value):
            return .ordered(value)
        }
    }

    private nonisolated func normalizeFonts(in attributedString: NSMutableAttributedString) {
        let fullRange = attributedString.fullRange

        if fullRange.length == 0 {
            return
        }

        attributedString.enumerateAttribute(.font, in: fullRange) { value, range, _ in
            guard let font = value as? PlatformFont else {
                attributedString.addAttribute(.font, value: bodyFont(), range: range)
                return
            }

            let traits = font.fontDescriptor.symbolicTraits

            guard !traits.contains(.markdownMonoSpace) else { return }

            let weight: PlatformFont.Weight = traits.contains(.markdownBold) ? .semibold : .regular
            attributedString.addAttribute(.font, value: PlatformFont.systemFont(ofSize: bodyFontSize, weight: weight), range: range)
        }
    }

    private nonisolated func applyInlineCodeStyling(to attributedString: NSMutableAttributedString) {
        let fullRange = attributedString.fullRange
        guard fullRange.length > 0 else { return }

        attributedString.enumerateAttribute(.markdownInlinePresentationIntent, in: fullRange) { value, range, _ in
            guard Self.inlinePresentationIntent(from: value).contains(.code) else {
                return
            }

            let weight: PlatformFont.Weight
            if let existingFont = attributedString.attribute(.font, at: range.location, effectiveRange: nil) as? PlatformFont,
               existingFont.fontDescriptor.symbolicTraits.contains(.markdownBold) {
                weight = .semibold
            } else {
                weight = .regular
            }

            attributedString.addAttributes([
                .font: PlatformFont.monospacedSystemFont(ofSize: codeFontSize, weight: weight),
                .foregroundColor: PlatformColor.markdownAccent
            ], range: range)
        }
    }

    private nonisolated static func inlinePresentationIntent(from value: Any?) -> InlinePresentationIntent {
        if let intent = value as? InlinePresentationIntent {
            return intent
        }
        return InlinePresentationIntent(rawValue: (value as? NSNumber)?.uintValue ?? 0)
    }

    private nonisolated func codeBlockParagraphStyle() -> NSParagraphStyle {
        cachedCodeBlockParagraphStyle
    }

    private nonisolated func mergeQuoteBlocks(_ quoteBlocks: inout [MarkdownQuoteBlock], with newBlocks: [MarkdownQuoteBlock]) {
        for block in newBlocks {
            guard let lastBlock = quoteBlocks.last else {
                quoteBlocks.append(block)
                continue
            }

            let lastBlockEnd = lastBlock.range.location + lastBlock.range.length
            let gapLength = block.range.location - lastBlockEnd

            if lastBlock.identity == block.identity,
               lastBlock.depth == block.depth,
               gapLength >= 0,
               gapLength <= 2 {
                quoteBlocks[quoteBlocks.count - 1] = MarkdownQuoteBlock(
                    range: NSRange(
                        location: lastBlock.range.location,
                        length: (block.range.location + block.range.length) - lastBlock.range.location
                    ),
                    depth: block.depth,
                    identity: block.identity
                )
            } else {
                quoteBlocks.append(block)
            }
        }
    }

    private nonisolated func markerText(for marker: BlockContext.ListContext.Marker) -> String {
        switch marker {
        case .bullet: "•"
        case .ordered(let value): "\(value)."
        }
    }

    private nonisolated func paragraphStyle() -> NSParagraphStyle {
        cachedDefaultParagraphStyle
    }

    private nonisolated func quoteTextColor() -> PlatformColor {
        PlatformColor.markdownSecondaryLabel
    }

    private nonisolated func markerWidth(for marker: String) -> CGFloat {
        if marker == "•" {
            cachedBulletMarkerWidth
        } else {
            (marker as NSString).size(withAttributes: [.font: bodyFont()]).width
        }
    }

    private nonisolated func listParagraphStyle(markerIndent: CGFloat, markerWidth: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        let contentIndent = markerIndent + markerWidth + 10
        style.firstLineHeadIndent = markerIndent
        style.headIndent = contentIndent
        style.tabStops = [NSTextTab(textAlignment: .left, location: contentIndent)]
        style.defaultTabInterval = contentIndent
        style.paragraphSpacing = 5
        return style
    }

    private nonisolated func paragraphStyle(
        _ baseStyle: NSParagraphStyle,
        adjustedForQuoteDepth quoteDepth: Int
    ) -> NSParagraphStyle {
        guard quoteDepth > 0 else { return baseStyle }

        let style = baseStyle.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        let quoteIndent = CGFloat(quoteDepth) * 16
        style.headIndent += quoteIndent
        style.firstLineHeadIndent += quoteIndent
        style.tabStops = style.tabStops.map {
            NSTextTab(textAlignment: $0.alignment, location: $0.location + quoteIndent, options: $0.options)
        }
        if style.defaultTabInterval > 0 {
            style.defaultTabInterval += quoteIndent
        }
        style.paragraphSpacing = max(style.paragraphSpacing, 4)
        style.paragraphSpacingBefore = max(style.paragraphSpacingBefore, 2)
        return style
    }

    private nonisolated func headingFont(for level: Int) -> PlatformFont {
        switch level {
        case 1: return .systemFont(ofSize: bodyFontSize + 11, weight: .bold)
        case 2: return .systemFont(ofSize: bodyFontSize + 6, weight: .bold)
        case 3: return .systemFont(ofSize: bodyFontSize + 3, weight: .semibold)
        case 4: return .systemFont(ofSize: bodyFontSize, weight: .semibold)
        default: return .systemFont(ofSize: bodyFontSize, weight: .regular)
        }
    }

    private nonisolated func bodyFont() -> PlatformFont {
        .systemFont(ofSize: bodyFontSize, weight: .regular)
    }
}

public extension NSAttributedString.Key {
    fileprivate nonisolated static let markdownInlinePresentationIntent = Self("NSInlinePresentationIntent")
    fileprivate nonisolated static let markdownListItemDelimiter = Self("NSListItemDelimiter")
    fileprivate nonisolated static let markdownPresentationIntent = Self("NSPresentationIntent")
    nonisolated static let markdownCodeBlockID = Self("SwiftMarkdownViewCodeBlockID")
    nonisolated static let markdownTableBlockID = Self("SwiftMarkdownViewTableBlockID")
    nonisolated static let markdownThematicBreak = Self("SwiftMarkdownViewThematicBreak")
    nonisolated static let markdownImageBlockID = Self("SwiftMarkdownViewImageBlockID")
}
