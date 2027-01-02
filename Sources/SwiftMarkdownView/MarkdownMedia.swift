import SwiftMediaViewer
import SwiftUI

/// Finds the photo, video or recording each image in a document stands for.
struct MarkdownMediaSource: Equatable, @unchecked Sendable {
    /// Hashable and Sendable, from `markdownMedia(id:targetSize:_:)`.
    let id: AnyHashable
    let targetSize: Int
    let resolve: @MainActor (MarkdownImage) -> SMVMedia?

    /// Sources with the same ID are interchangeable, so setting a new closure
    /// on every update of an ancestor doesn't update every Markdown view below.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.targetSize == rhs.targetSize
    }

    private struct DefaultID: Hashable {}

    /// http, https and data URLs; anything else shows its alt text.
    static let `default` = MarkdownMediaSource(id: DefaultID(), targetSize: 2560) { image in
        guard let url = URL(string: image.source), ["http", "https", "data"].contains(url.scheme?.lowercased()) else { return nil }
        return SMVMedia(url, title: image.label)
    }
}

extension EnvironmentValues {
    @Entry var markdownMediaSource: MarkdownMediaSource = .default
    @Entry var markdownMediaLayout = AnyMarkdownMediaLayout(.grid)
}

public extension View {
    /// Says what the images a Markdown document embeds are. Return a photo,
    /// video or recording for an image's source as written, such as
    /// "/tmp/shot.png", or nil to show its alt text instead.
    ///
    /// ```swift
    /// SwiftMarkdownView(reply)
    ///     .markdownMedia { image in
    ///         SMVMedia(folder.appending(path: image.source), title: image.label)
    ///     }
    /// ```
    ///
    /// Embeds in a table cell of their own use the same resolver. PDFs
    /// open in Quick Look and can supply a cover through `posterURL`.
    /// Photos and videos open in SwiftMediaViewer's viewer and page together
    /// with the others in the document, or in the whole `SMVGallery` it's in.
    /// Recordings play in place. For files only your app can read, use URLs in
    /// a scheme of your own, registered with `SMVImageSources` and
    /// `SMVStreamSources`.
    ///
    /// A lone `![alt](source)` is a block of its own, and ones written back to
    /// back show together, arranged by ``markdownMediaLayout(_:)``.
    ///
    /// Without this, http, https and data URLs show, and other sources show
    /// their alt text.
    ///
    /// - Parameters:
    ///   - id: What the closure's answers depend on. Views ask again when it changes.
    ///   - targetSize: The largest size pictures are loaded at, in pixels. The
    ///     viewer loads its own.
    func markdownMedia(
        id: some Hashable & Sendable = 0,
        targetSize: Int = 2560,
        _ resolve: @escaping @MainActor (MarkdownImage) -> SMVMedia?
    ) -> some View {
        environment(\.markdownMediaSource, MarkdownMediaSource(id: id, targetSize: targetSize, resolve: resolve))
    }

    /// Arranges the photos, videos and recordings written back to back in a
    /// Markdown document: `.grid`, the default, or a ``MarkdownMediaLayout`` of
    /// your own.
    func markdownMediaLayout(_ layout: some MarkdownMediaLayout) -> some View {
        environment(\.markdownMediaLayout, AnyMarkdownMediaLayout(layout))
    }
}
