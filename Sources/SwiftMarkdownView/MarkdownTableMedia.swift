#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftMediaViewer

/// A cell made entirely of embeds. Keep a stable slot even while a poster loads,
/// so neither later rows nor the document below the table need to move.
struct MarkdownTableMedia: Sendable {
    let row: Int
    let column: Int
    let images: [MarkdownImage]
    let heights: [CGFloat]
    /// Character offset within the Mac table. On iOS the column text views
    /// are separate, so use the premeasured cell origin instead.
    var offset = 0
    var origin = CGPoint.zero

    // Two columns, including padding, fit in a typical phone reply.
    static let width: CGFloat = 146
    static let spacing: CGFloat = 6
    var height: CGFloat { heights.reduce(0, +) + CGFloat(images.count - 1) * Self.spacing }

    init?(_ text: String, row: Int, column: Int) {
        guard let images = MarkdownImageSyntax.images(inLine: text) else { return nil }
        self.row = row
        self.column = column
        self.images = images
        heights = images.map { image in
            let kind = URL(string: image.source).map(SMVMedia.Kind.init(url:))
            switch kind {
            case .audio: return SMVAudio.height
            case .pdf: return SMVDocument.height
            case .video: return 110
            default: return 196
            }
        }
    }

    /// Keep a meaningful selection and copy representation beneath the overlay.
    var placeholder: NSMutableAttributedString {
        NSMutableAttributedString(string: images.map(\.label).joined(separator: " "), attributes: [
            .font: PlatformFont.systemFont(ofSize: 0.1), .foregroundColor: PlatformColor.clear
        ])
    }
}
