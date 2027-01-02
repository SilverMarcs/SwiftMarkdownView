import CoreGraphics
import Foundation
import SwiftMediaViewer

/// Places the photos, videos and recordings written back to back in a
/// Markdown document, or one written on its own.
///
/// ```swift
/// /// One above another, each uncropped.
/// struct Stack: MarkdownMediaLayout {
///     func frames(for items: [MarkdownMediaLayoutItem], width: CGFloat) -> [CGRect] {
///         var y: CGFloat = 0
///         return items.map { item in
///             let frame = CGRect(origin: CGPoint(x: 0, y: y), size: item.size(fitting: CGSize(width: width, height: 520)))
///             y = frame.maxY + 8
///             return frame
///         }
///     }
/// }
/// ```
///
/// It's asked again as pictures load and their sizes become known. Equal
/// layouts must give equal frames. It can be called on any thread.
public protocol MarkdownMediaLayout: Hashable, Sendable {
    /// A frame for each item, in order, in a space as wide as `width` that
    /// starts at zero and is as tall as the frames need. Photos and videos fill
    /// theirs, cropped.
    nonisolated func frames(for items: [MarkdownMediaLayoutItem], width: CGFloat) -> [CGRect]
}

/// A photo, video or recording to place.
public struct MarkdownMediaLayoutItem: Hashable, Sendable {
    /// As the document has it.
    public let image: MarkdownImage
    public let kind: SMVMedia.Kind
    /// Its size in points at full resolution. Nil for a recording, until a
    /// picture's size is known, and for what can't be loaded.
    public let naturalSize: CGSize?
    /// Whether it can't be loaded, so its alt text shows.
    public let isUnavailable: Bool
    /// What its alt text takes on one line.
    let labelSize: CGSize

    public init(image: MarkdownImage, kind: SMVMedia.Kind = .image, naturalSize: CGSize? = nil) {
        self.init(image: image, kind: kind, naturalSize: naturalSize, isUnavailable: false, labelSize: .zero)
    }

    init(image: MarkdownImage, kind: SMVMedia.Kind, naturalSize: CGSize?, isUnavailable: Bool, labelSize: CGSize) {
        self.image = image
        self.kind = kind
        self.naturalSize = naturalSize
        self.isUnavailable = isUnavailable
        self.labelSize = labelSize
    }

    /// The size to show it at uncropped: a picture's own, scaled down to fit;
    /// 16:9 at full width until that's known; and what a recording's player
    /// or an unavailable one's alt text needs.
    public func size(fitting size: CGSize) -> CGSize {
        let maxWidth = max(size.width, 1)
        if isUnavailable { return CGSize(width: min(labelSize.width, maxWidth), height: labelSize.height) }
        if kind == .pdf { return CGSize(width: min(SMVDocument.maxWidth, maxWidth), height: SMVDocument.height) }
        if kind == .audio { return CGSize(width: min(SMVAudio.maxWidth, maxWidth), height: SMVAudio.height) }
        guard let naturalSize else {
            return CGSize(width: maxWidth.rounded(.down), height: max(1, min(maxWidth * 9 / 16, size.height).rounded()))
        }
        var width = min(naturalSize.width, maxWidth)
        var height = width * naturalSize.height / naturalSize.width
        if height > size.height {
            height = size.height
            width = height * naturalSize.width / naturalSize.height
        }
        return CGSize(width: max(1, width.rounded()), height: max(1, height.rounded()))
    }
}

/// Square thumbnails, with a recording on a row of its own, and a picture with
/// no others beside it uncropped. Thumbnails don't depend on the size of their
/// pictures, so nothing moves as they load.
public struct MarkdownMediaGrid: MarkdownMediaLayout {
    public var columns: Int?
    public var maxSide: CGFloat
    public var spacing: CGFloat
    public var maxHeight: CGFloat

    /// - Parameters:
    ///   - columns: Thumbnails across. When nil, up to three, and two by two for four.
    ///   - maxSide: The largest a thumbnail gets.
    ///   - maxHeight: The tallest one on its own gets.
    public init(columns: Int? = nil, maxSide: CGFloat = 160, spacing: CGFloat = 4, maxHeight: CGFloat = 520) {
        self.columns = columns
        self.maxSide = maxSide
        self.spacing = spacing
        self.maxHeight = maxHeight
    }

    public nonisolated func frames(for items: [MarkdownMediaLayoutItem], width: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var y: CGFloat = 0
        while frames.count < items.count {
            let rest = items[frames.count...]
            let pictures = rest.prefix { $0.kind.isVisual }.count
            let section = pictures > 1
                ? thumbnails(pictures, width: width)
                : [CGRect(origin: .zero, size: rest.first!.size(fitting: CGSize(width: width, height: maxHeight)))]
            frames += section.map { $0.offsetBy(dx: 0, dy: y) }
            y = frames.last!.maxY + 8
        }
        return frames
    }

    private nonisolated func thumbnails(_ count: Int, width: CGFloat) -> [CGRect] {
        let columns = max(1, self.columns ?? (count == 4 ? 2 : min(count, 3)))
        let fitted = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let side = max(1, min(fitted, maxSide).rounded(.down))
        return (0..<count).map { index in
            CGRect(x: CGFloat(index % columns) * (side + spacing), y: CGFloat(index / columns) * (side + spacing), width: side, height: side)
        }
    }
}

public extension MarkdownMediaLayout where Self == MarkdownMediaGrid {
    static var grid: Self { Self() }
    static func grid(columns: Int? = nil, maxSide: CGFloat = 160, spacing: CGFloat = 4, maxHeight: CGFloat = 520) -> Self {
        Self(columns: columns, maxSide: maxSide, spacing: spacing, maxHeight: maxHeight)
    }
}

// MARK: - Arrangements

struct AnyMarkdownMediaLayout: Hashable, Sendable {
    let base: any MarkdownMediaLayout

    init(_ base: any MarkdownMediaLayout) {
        self.base = base
    }

    static func == (lhs: Self, rhs: Self) -> Bool { AnyHashable(lhs.base) == AnyHashable(rhs.base) }
    func hash(into hasher: inout Hasher) { base.hash(into: &hasher) }
}

/// Where a block's media goes at one width.
struct MarkdownMediaArrangement: Sendable {
    let items: [MarkdownMediaLayoutItem]
    let width: CGFloat
    let frames: [CGRect]
    let size: CGSize

    nonisolated init(items: [MarkdownMediaLayoutItem], layout: AnyMarkdownMediaLayout, width: CGFloat) {
        self.items = items
        self.width = width
        var frames = layout.base.frames(for: items, width: width)
        if frames.count != items.count {
            assertionFailure("\(layout.base) gave \(frames.count) frames for \(items.count) items")
            frames = MarkdownMediaGrid().frames(for: items, width: width)
        }
        self.frames = frames
        size = CGSize(width: min(frames.map(\.maxX).max() ?? 0, width), height: max(frames.map(\.maxY).max() ?? 0, 1))
    }

    /// Whether the frames depend on the size of a picture that hasn't loaded.
    nonisolated static func needsSizes(of items: [MarkdownMediaLayoutItem], layout: AnyMarkdownMediaLayout, width: CGFloat) -> Bool {
        func frames(assuming size: CGSize) -> [CGRect] {
            layout.base.frames(for: items.map { item in
                item.hasUnknownSize ? MarkdownMediaLayoutItem(image: item.image, kind: item.kind, naturalSize: size) : item
            }, width: width)
        }
        guard items.contains(where: \.hasUnknownSize) else { return false }
        return frames(assuming: CGSize(width: 60, height: 90)) != frames(assuming: CGSize(width: 90, height: 60))
    }
}

extension MarkdownMediaLayoutItem {
    var hasUnknownSize: Bool { kind.isVisual && naturalSize == nil && !isUnavailable }

    /// An image with what's known now about the media it stands for, or nil
    /// when it stands for none.
    @MainActor
    init(_ image: MarkdownImage, media: SMVMedia?, displayScale: CGFloat, fontSize: CGFloat) {
        let size = media.map(SMVPictures.shared.size(of:)) ?? .unavailable
        var naturalSize: CGSize?
        if case .known(let pixels) = size, media?.kind.isVisual != false {
            let scale = max(displayScale, 1)
            naturalSize = CGSize(width: pixels.width / scale, height: pixels.height / scale)
        }
        let isUnavailable = media?.kind.isVisual != false && size == .unavailable
        self.init(
            image: image, kind: media?.kind ?? .image, naturalSize: naturalSize, isUnavailable: isUnavailable,
            labelSize: isUnavailable
                ? SMVMediaTileView.unavailableSize(label: image.label, font: Self.labelFont(fontSize: fontSize), maxWidth: .greatestFiniteMagnitude)
                : .zero
        )
    }

    static func labelFont(fontSize: CGFloat) -> PlatformFont {
        .systemFont(ofSize: fontSize - 1)
    }
}
