import Foundation

/// An image a Markdown document embeds with `![alt](source "title")`. Its
/// source may also be a video or a recording.
public struct MarkdownImage: Hashable, Sendable {
    /// The destination as written, without angle brackets or backslash escapes,
    /// e.g. `/tmp/shot.png` or `https://example.com/a.png`.
    public let source: String
    public let altText: String
    public let title: String?

    public init(source: String, altText: String, title: String? = nil) {
        self.source = source
        self.altText = altText
        self.title = title
    }

    /// Text describing the image: its alt text, or the file name from its source.
    public var label: String {
        let alt = altText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard alt.isEmpty else { return alt }
        let url = URL(string: source)
        guard url?.scheme?.lowercased() != "data" else { return String(localized: "Image") }
        let path = url?.path(percentEncoded: false) ?? source
        let name = path.split(separator: "/").last.map(String.init) ?? source
        return name.isEmpty ? source : name
    }
}

/// Images written back to back, or one on its own, shown as a block: each is a
/// single invisible character on a line the layout manager sizes to fit them
/// all, where `MarkdownContainerView` overlays them.
public struct MarkdownImageBlock: Sendable {
    public let id: Int
    /// One character per image.
    public let range: NSRange
    public let images: [MarkdownImage]

    public init(id: Int, range: NSRange, images: [MarkdownImage]) {
        self.id = id
        self.range = range
        self.images = images
    }
}

// MARK: - Syntax

/// Finds lines made only of images, which render as image blocks, whether
/// they start a paragraph or follow its text. Images inside a sentence are
/// left to Foundation, which shows their alt text.
enum MarkdownImageSyntax {
    enum Piece: Equatable {
        case markdown([String])
        case images([MarkdownImage])
    }

    /// Splits lines of Markdown, outside fenced code and tables, into runs of
    /// Markdown and of lines made only of images. Image runs with only blank
    /// lines between them are one piece, shown as a gallery.
    static func split(_ lines: [String]) -> [Piece] {
        var pieces: [Piece] = []
        for piece in runs(lines) {
            if case .images(let images) = piece {
                if case .images(let previous) = pieces.last {
                    pieces[pieces.count - 1] = .images(previous + images)
                    continue
                }
                if pieces.count >= 2, case .markdown(let between) = pieces[pieces.count - 1],
                   between.allSatisfy(isBlank), case .images(let previous) = pieces[pieces.count - 2] {
                    pieces.removeLast()
                    pieces[pieces.count - 1] = .images(previous + images)
                    continue
                }
            }
            pieces.append(piece)
        }
        return pieces
    }

    /// Runs of Markdown and of lines made only of images, as written.
    private static func runs(_ lines: [String]) -> [Piece] {
        var pieces: [Piece] = []
        var markdownLines: [String] = []
        var fence: String?
        var index = 0

        func flushMarkdown() {
            guard !markdownLines.isEmpty else { return }
            pieces.append(.markdown(markdownLines))
            markdownLines.removeAll()
        }

        while index < lines.count {
            let line = lines[index]

            if let openFence = fence {
                if line.containsUTF8(openFence.utf8.first!), line.trimmingCharacters(in: .whitespaces).hasPrefix(openFence) { fence = nil }
                markdownLines.append(line)
                index += 1
                continue
            }
            if let openedFence = fenceMarker(in: line) {
                fence = openedFence
                markdownLines.append(line)
                index += 1
                continue
            }

            // A paragraph starts after a blank line or a single-line block.
            // Only worked out for a line that can hold images.
            func startsParagraph() -> Bool {
                index == 0 || isBlank(lines[index - 1]) || isHeading(lines[index - 1]) || isThematicBreak(lines[index - 1])
            }
            // A line of images right after text, as in a caption with its image
            // on the next line, shows as a block too. Indented, it continues
            // the list item above, so it stays in it.
            if mayHoldImages(line), startsParagraph() || !line.hasPrefix(" "), var images = images(inLine: line) {
                var end = index + 1
                while end < lines.count, let more = self.images(inLine: lines[end]) {
                    images += more
                    end += 1
                }
                // Text on the next line shows below the images, unless it
                // underlines them as a heading.
                if end == lines.count || !isSetextUnderline(lines[end]) {
                    flushMarkdown()
                    pieces.append(.images(images))
                    index = end
                    continue
                }
            }

            markdownLines.append(line)
            index += 1
        }

        flushMarkdown()
        return pieces
    }

    /// The images on a line made only of images and whitespace, or nil.
    static func images(inLine line: String) -> [MarkdownImage]? {
        guard mayHoldImages(line) else { return nil }
        let characters = Array(line)
        var index = 0
        while index < characters.count, characters[index] == " " { index += 1 }
        // Four spaces or a tab start indented code.
        guard index < 4, index < characters.count, characters[index] != "\t" else { return nil }

        var images: [MarkdownImage] = []
        while true {
            while index < characters.count, characters[index].isMarkdownSpace { index += 1 }
            guard index < characters.count else { break }
            guard let image = image(in: characters, at: &index) else { return nil }
            images.append(image)
        }
        return images.isEmpty ? nil : images
    }

    /// Parses `![alt](destination "title")` starting at `index`.
    private static func image(in characters: [Character], at index: inout Int) -> MarkdownImage? {
        var i = index
        guard startsImage(characters, at: i) else { return nil }
        i += 2

        // Alt text: up to the matching bracket.
        let altStart = i
        var depth = 1
        while i < characters.count {
            switch characters[i] {
            case "\\": i += 1
            case "[": depth += 1
            case "]": depth -= 1
            default: break
            }
            if depth == 0 { break }
            i += 1
        }
        guard i < characters.count, depth == 0 else { return nil }
        let alt = unescaped(characters[altStart..<i])
        i += 1

        guard i < characters.count, characters[i] == "(" else { return nil }
        i += 1
        skipSpaces(characters, &i)

        guard let (source, title) = target(in: characters, at: &i) ?? spacedPath(in: characters, at: &i).map({ ($0, nil) }) else { return nil }
        index = i
        return MarkdownImage(source: source, altText: alt, title: title)
    }

    /// The destination and title of `(destination "title")`, from after its
    /// opening parenthesis to after its closing one.
    private static func target(in characters: [Character], at index: inout Int) -> (String, String?)? {
        var i = index
        guard let source = destination(in: characters, at: &i), !source.isEmpty else { return nil }

        var title: String?
        let beforeTitle = i
        skipSpaces(characters, &i)
        if i > beforeTitle, i < characters.count, let closer = titleCloser(for: characters[i]) {
            i += 1
            let titleStart = i
            while i < characters.count, characters[i] != closer {
                if characters[i] == "\\" { i += 1 }
                i += 1
            }
            guard i < characters.count else { return nil }
            title = unescaped(characters[titleStart..<i])
            i += 1
            skipSpaces(characters, &i)
        }

        guard i < characters.count, characters[i] == ")" else { return nil }
        index = i + 1
        return (source, title)
    }

    /// A path with spaces written without angle brackets, as agents often do,
    /// such as `(/Users/me/Screen Shots/a (2).png)`: everything up to the `)`
    /// that ends the line or comes before the next image. CommonMark ends a
    /// destination at its first space, which would leave no image at all.
    /// A title can't follow it: it would read as part of the path.
    private static func spacedPath(in characters: [Character], at index: inout Int) -> String? {
        guard index < characters.count, characters[index] != "<" else { return nil }
        var i = index
        while i < characters.count {
            if characters[i] == ")" {
                var next = i + 1
                skipSpaces(characters, &next)
                if next == characters.count || startsImage(characters, at: next) {
                    let source = String(characters[index..<i]).trimmingCharacters(in: .whitespaces)
                    guard !source.isEmpty else { return nil }
                    index = i + 1
                    return source
                }
            }
            i += 1
        }
        return nil
    }

    private static func startsImage(_ characters: [Character], at index: Int) -> Bool {
        index + 1 < characters.count && characters[index] == "!" && characters[index + 1] == "["
    }

    /// A link destination: `<…>` with escapes, or text without spaces whose
    /// parentheses balance.
    private static func destination(in characters: [Character], at index: inout Int) -> String? {
        var i = index
        guard i < characters.count else { return nil }

        if characters[i] == "<" {
            i += 1
            let start = i
            while i < characters.count, characters[i] != ">" {
                if characters[i] == "<" { return nil }
                if characters[i] == "\\" { i += 1 }
                i += 1
            }
            guard i < characters.count else { return nil }
            let destination = unescaped(characters[start..<i])
            index = i + 1
            return destination
        }

        let start = i
        var depth = 0
        while i < characters.count {
            let character = characters[i]
            if character == "\\" {
                i += 2
                continue
            }
            if character.isMarkdownSpace { break }
            if character == "(" { depth += 1 }
            if character == ")" {
                if depth == 0 { break }
                depth -= 1
            }
            i += 1
        }
        guard depth == 0 else { return nil }
        i = min(i, characters.count)
        index = i
        return unescaped(characters[start..<i])
    }

    private static func titleCloser(for opener: Character) -> Character? {
        switch opener {
        case "\"": "\""
        case "'": "'"
        case "(": ")"
        default: nil
        }
    }

    private static func skipSpaces(_ characters: [Character], _ index: inout Int) {
        while index < characters.count, characters[index].isMarkdownSpace { index += 1 }
    }

    /// Drops the backslash from escaped ASCII punctuation.
    private static func unescaped(_ characters: ArraySlice<Character>) -> String {
        var result = ""
        var i = characters.startIndex
        while i < characters.endIndex {
            let character = characters[i]
            if character == "\\", i + 1 < characters.endIndex,
               let next = characters[i + 1].asciiValue, next.isASCIIPunctuation {
                result.append(characters[i + 1])
                i += 2
            } else {
                result.append(character)
                i += 1
            }
        }
        return result
    }

    /// Whether a line starts like one made only of images.
    private static func mayHoldImages(_ line: String) -> Bool {
        line.drop(while: { $0 == " " }).hasPrefix("![")
    }

    private static func fenceMarker(in line: String) -> String? {
        guard line.containsUTF8(UInt8(ascii: "`"), or: UInt8(ascii: "~")) else { return nil }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        for marker in ["```", "~~~"] where trimmed.hasPrefix(marker) {
            return marker
        }
        return nil
    }

    private static func isBlank(_ line: String) -> Bool {
        line.isBlankLine
    }

    private static func isHeading(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard line.prefix(while: { $0 == " " }).count < 4 else { return false }
        let hashes = trimmed.prefix { $0 == "#" }
        guard (1...6).contains(hashes.count) else { return false }
        let rest = trimmed.dropFirst(hashes.count)
        return rest.first.map(\.isMarkdownSpace) ?? true
    }

    /// A line of `=` or `-` that would make the paragraph above it a heading.
    private static func isSetextUnderline(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard let marker = trimmed.first, "=-".contains(marker), line.prefix(while: { $0 == " " }).count < 4 else { return false }
        let run = trimmed.prefix { $0 == marker }
        return trimmed.dropFirst(run.count).allSatisfy(\.isMarkdownSpace)
    }

    private static func isThematicBreak(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        guard let marker = trimmed.first, "-*_".contains(marker), line.prefix(while: { $0 == " " }).count < 4 else { return false }
        let characters = trimmed.filter { !$0.isMarkdownSpace }
        return characters.count >= 3 && characters.allSatisfy { $0 == marker }
    }
}

private extension Character {
    var isMarkdownSpace: Bool { self == " " || self == "\t" }
}

private extension UInt8 {
    var isASCIIPunctuation: Bool {
        (33...47).contains(self) || (58...64).contains(self) || (91...96).contains(self) || (123...126).contains(self)
    }
}

// MARK: - Metrics
