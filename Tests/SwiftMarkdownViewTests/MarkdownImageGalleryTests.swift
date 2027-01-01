import Foundation
import Testing
@testable import SwiftMarkdownView

struct MarkdownImageGalleryTests {
    private static func image(_ name: String) -> MarkdownImage {
        MarkdownImage(source: "/tmp/\(name).png", altText: name)
    }

    @Test
    func imageParagraphsWithOnlyBlankLinesBetweenAreOneGallery() {
        let lines = [
            "Screenshots:",
            "",
            "![a](/tmp/a.png)",
            "",
            "![b](/tmp/b.png)",
            "![c](/tmp/c.png)",
            "",
            "Then text.",
            "",
            "![d](/tmp/d.png)"
        ]
        #expect(MarkdownImageSyntax.split(lines) == [
            .markdown(["Screenshots:", ""]),
            .images([Self.image("a"), Self.image("b"), Self.image("c")]),
            .markdown(["", "Then text.", ""]),
            .images([Self.image("d")])
        ])
    }

    @Test
    func imageLinesRightAfterTextAreBlocks() {
        let lines = [
            "**1. Repo:** unchanged.",
            "![a](/tmp/a.png)",
            "",
            "**2. Menu:** each folder.",
            "![b](/tmp/b.png)",
            "Caption below."
        ]
        #expect(MarkdownImageSyntax.split(lines) == [
            .markdown(["**1. Repo:** unchanged."]),
            .images([Self.image("a")]),
            .markdown(["", "**2. Menu:** each folder."]),
            .images([Self.image("b")]),
            .markdown(["Caption below."])
        ])
    }

    @Test
    func unindentedImageLinesEndAListOrQuote() {
        #expect(MarkdownImageSyntax.split(["1. A", "![a](/tmp/a.png)", "2. B"]) == [
            .markdown(["1. A"]), .images([Self.image("a")]), .markdown(["2. B"])
        ])
        #expect(MarkdownImageSyntax.split(["> Quote", "![a](/tmp/a.png)"]) == [
            .markdown(["> Quote"]), .images([Self.image("a")])
        ])
    }

    @Test
    func pathsWithSpacesNeedNoAngleBrackets() {
        let line = "![a](/Users/me/Screen Shots/a (2).png) ![b](/tmp/b c.png)  "
        #expect(MarkdownImageSyntax.images(inLine: line) == [
            MarkdownImage(source: "/Users/me/Screen Shots/a (2).png", altText: "a"),
            MarkdownImage(source: "/tmp/b c.png", altText: "b")
        ])
        #expect(MarkdownImageSyntax.images(inLine: "![a](/tmp/a.png \"Title\")")
            == [MarkdownImage(source: "/tmp/a.png", altText: "a", title: "Title")])
        #expect(MarkdownImageSyntax.images(inLine: "![a](/tmp/a b.png) and text") == nil)
    }

    @Test
    func imagesInSentencesListsAndHeadingsStayMarkdown() {
        let lines = [
            "See ![a](/tmp/a.png) here.",
            "",
            "- Item",
            "  ![b](/tmp/b.png)",
            "",
            "![c](/tmp/c.png)",
            "---"
        ]
        #expect(MarkdownImageSyntax.split(lines) == [.markdown(lines)])
    }

    @Test
    func imagesWrittenBackToBackAreOneBlock() async {
        let markdown = "![a](/tmp/a.png)\n\n![b](/tmp/b.png)\n\n![c](/tmp/c.png)\n\n---\n\n![d](/tmp/d.png)"
        let document = await MarkdownRenderer(fontSize: 13, themeName: "xcode").render(markdown)

        #expect(document.imageBlocks.map(\.images) == [[Self.image("a"), Self.image("b"), Self.image("c")], [Self.image("d")]])
        #expect(document.imageBlocks.map(\.id) == [0, 1])
        // A character each, so part of them can be selected.
        #expect(document.imageBlocks.map(\.range.length) == [3, 1])
        let text = (document.attributedString.string as NSString).substring(with: document.imageBlocks[0].range)
        #expect(!text.contains("\n"))
    }
}

struct MarkdownMediaLayoutTests {
    /// A client's own layout: one above another, each uncropped.
    private struct Stack: MarkdownMediaLayout {
        func frames(for items: [MarkdownMediaLayoutItem], width: CGFloat) -> [CGRect] {
            var y: CGFloat = 0
            return items.map { item in
                let frame = CGRect(origin: CGPoint(x: 0, y: y), size: item.size(fitting: CGSize(width: width, height: 520)))
                y = frame.maxY + 8
                return frame
            }
        }
    }

    private func picture(_ width: CGFloat? = nil, _ height: CGFloat = 100) -> MarkdownMediaLayoutItem {
        MarkdownMediaLayoutItem(image: MarkdownImage(source: "a.png", altText: ""), naturalSize: width.map { CGSize(width: $0, height: height) })
    }
    private let recording = MarkdownMediaLayoutItem(image: MarkdownImage(source: "a.m4a", altText: ""), kind: .audio)

    @Test func gridFitsItsColumnsUpToAMaximumSide() {
        func size(_ count: Int, _ width: CGFloat) -> CGSize {
            MarkdownMediaArrangement(items: Array(repeating: picture(), count: count), layout: AnyMarkdownMediaLayout(.grid), width: width).size
        }
        #expect(size(3, 1000) == CGSize(width: 160 * 3 + 8, height: 160))
        #expect(size(4, 1000) == CGSize(width: 160 * 2 + 4, height: 160 * 2 + 4))
        // Narrow: three columns share the width.
        #expect(size(5, 308) == CGSize(width: 308, height: 204))
    }

    @Test func pictureOnItsOwnKeepsItsShape() {
        func frame(_ item: MarkdownMediaLayoutItem, _ width: CGFloat) -> CGRect {
            MarkdownMediaGrid().frames(for: [item], width: width)[0]
        }
        #expect(frame(picture(200, 100), 600).size == CGSize(width: 200, height: 100))
        #expect(frame(picture(1200, 600), 600).size == CGSize(width: 600, height: 300))
        #expect(frame(picture(600, 6000), 600).height == 520)
        #expect(frame(picture(), 320).size == CGSize(width: 320, height: 180))
    }

    @Test func recordingsHaveARowOfTheirOwn() {
        let frames = MarkdownMediaGrid().frames(
            for: [picture(300, 200), picture(300, 200), recording, picture(100, 50)], width: 400
        )
        #expect(frames[0].minY == frames[1].minY)
        #expect(frames[2].origin == CGPoint(x: 0, y: frames[0].maxY + 8))
        #expect(frames[2].width == 360)
        #expect(frames[3] == CGRect(x: 0, y: frames[2].maxY + 8, width: 100, height: 50))
    }

    @Test func onlyLayoutsThatUseSizesWaitForThem() {
        func needsSizes(_ items: [MarkdownMediaLayoutItem], _ layout: some MarkdownMediaLayout) -> Bool {
            MarkdownMediaArrangement.needsSizes(of: items, layout: AnyMarkdownMediaLayout(layout), width: 400)
        }
        #expect(!needsSizes([picture(), picture()], .grid))
        #expect(needsSizes([picture()], .grid))
        #expect(needsSizes([picture(), picture()], Stack()))
        #expect(!needsSizes([picture(100), recording], Stack()))
    }
}

#if os(macOS)
import AppKit
import SwiftMediaViewer

@MainActor
struct MarkdownMediaTileTests {
    @Test
    func galleryTilesLayOutInAGrid() async throws {
        let markdown = "Shots:\n\n![a](/tmp/a.png)\n![b](/tmp/b.png)\n![c](/tmp/c.png)\n![d](/tmp/d.png)\n\nAfter."
        let width: CGFloat = 308
        let request = MarkdownRenderRequest(text: markdown, fontSize: 13, themeName: "xcode", codeBlockBackground: .gray)
        let document = await MarkdownRenderer(fontSize: 13, themeName: "xcode").render(markdown)
        let view = MarkdownContainerView()
        view.apply(document: document, for: request)
        view.frame = CGRect(origin: .zero, size: view.measuredSize(for: width))
        view.layoutSubtreeIfNeeded()

        let frames = view.subviews.compactMap { $0 as? SMVMediaTileView }.sorted { $0.galleryIndex < $1.galleryIndex }.map(\.frame)
        try #require(frames.count == 4)
        #expect(frames.allSatisfy { $0.size == CGSize(width: 152, height: 152) })
        #expect(frames[1].minX == frames[0].maxX + 4)
        #expect(frames[1].minY == frames[0].minY)
        #expect(frames[2].origin == CGPoint(x: frames[0].minX, y: frames[0].maxY + 4))
        #expect(frames[3].origin == CGPoint(x: frames[1].minX, y: frames[2].minY))
        // The text after the gallery sits below it.
        #expect(view.frame.height > frames[3].maxY)

        // Another layout moves the same tiles.
        view.mediaLayout = AnyMarkdownMediaLayout(.grid(columns: 1, maxSide: 50))
        view.frame.size = view.measuredSize(for: width)
        view.layoutSubtreeIfNeeded()
        let column = view.subviews.compactMap { $0 as? SMVMediaTileView }
        #expect(column.allSatisfy { $0.frame.minX == 0 && $0.frame.width == 50 })
        #expect(view.frame.height > 50 * 4)
    }

    @Test
    func menuOffersTheImagesActions() async throws {
        let request = MarkdownRenderRequest(text: "![shot](/tmp/shot.png)", fontSize: 13, themeName: "xcode", codeBlockBackground: .gray)
        let view = MarkdownContainerView()
        var asked: MarkdownImage?
        view.actions = .with { target in
            guard case .image(let image) = target else { return [] }
            asked = image
            return [MarkdownAction("Reveal in Finder", systemImage: "folder") {}]
        }
        view.apply(document: await MarkdownRenderer(fontSize: 13, themeName: "xcode").render(request.text), for: request)
        let tile = try #require(view.subviews.compactMap { $0 as? SMVMediaTileView }.first)
        #expect(tile.menuElements?().map(\.title) == ["Reveal in Finder"])
        #expect(asked == MarkdownImage(source: "/tmp/shot.png", altText: "shot"))
    }
}
#endif
