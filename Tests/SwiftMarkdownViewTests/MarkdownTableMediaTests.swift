import SwiftMediaViewer
import SwiftUI
import Testing
@testable import SwiftMarkdownView

@MainActor
struct MarkdownTableMediaTests {
    private let table = """
    | macOS | iPad |
    | --- | --- |
    | ![Mac pinned chats](</tmp/mac shot.png>) | ![iPad pinned chats](/tmp/ipad.png) |
    | ![sound](memo.m4a) | ![notes](notes.pdf) |
    | Mixed ![inline](in.png) | `![code](x.png)` |
    """

    @Test func mediaIsSeparateFromSelectableText() async throws {
        let doc = await MarkdownRenderer(fontSize: 15, themeName: "xcode").render(table)
        let cells = try #require(doc.tableBlocks.first).mediaCells
        #expect(cells.map(\.row) == [1, 1, 2, 2])
        #expect(cells.map(\.column) == [0, 1, 0, 1])
        #expect(cells.flatMap(\.images).map(\.source) == ["/tmp/mac shot.png", "/tmp/ipad.png", "memo.m4a", "notes.pdf"])
        #expect(cells.last?.height == SMVDocument.height)
        #expect(doc.imageBlocks.isEmpty)
    }

    @Test func stackedMediaAndDocumentsKeepTheirOwnRows() async throws {
        let markdown = "| A | B |\n|---|---|\n| ![movie](clip.mp4) ![image](a.png) | text |"
        let doc = await MarkdownRenderer(fontSize: 15, themeName: "xcode").render(markdown)
        let cell = try #require(doc.tableBlocks.first?.mediaCells.first)
        #expect(cell.images.map(\.source) == ["clip.mp4", "a.png"])
        #expect(cell.height > cell.heights.max()!)
        let items = [
            MarkdownMediaLayoutItem(image: cell.images[0], kind: .video),
            MarkdownMediaLayoutItem(image: MarkdownImage(source: "notes.pdf", altText: ""), kind: .pdf),
            MarkdownMediaLayoutItem(image: cell.images[1])
        ]
        let frames = MarkdownMediaGrid().frames(for: items, width: 320)
        #expect(frames[1].height == SMVDocument.height)
        #expect(frames[1].minY > frames[0].maxY)
        #expect(frames[2].minY > frames[1].maxY)
    }

    #if os(macOS)
    @Test func tableHeaderLengthCountsRenderedUTF16() async throws {
        let text = "| ![🍎](/tmp/long-file-name.png) | **Name** |\n|---|---|\n| A | B |"
        let doc = await MarkdownRenderer(fontSize: 15, themeName: "xcode").render(text)
        let table = try #require(doc.tableBlocks.first)
        #expect(table.headerCharacterCount == "🍎\nName\n".utf16.count)
    }
    #endif

    @Test func reusesTilesInReadingOrder() async throws {
        let view = MarkdownContainerView(frame: CGRect(x: 0, y: 0, width: 360, height: 1000))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.mediaSource = MarkdownMediaSource(id: "table", targetSize: 1600) { image in
            SMVMedia(URL(filePath: image.source), pixelSize: CGSize(width: 680, height: 1060))
        }
        func tiles(in parent: SMVPlatformView) -> [SMVMediaTileView] {
            if let tile = parent as? SMVMediaTileView { return [tile] }
            return parent.subviews.flatMap { tiles(in: $0) }
        }
        func show(_ text: String) async -> [SMVMediaTileView] {
            let request = MarkdownRenderRequest(text: text, fontSize: 15, themeName: "xcode", codeBlockBackground: .gray)
            let doc = await MarkdownRenderer(fontSize: 15, themeName: "xcode").render(text)
            view.apply(document: doc, for: request)
            _ = view.measuredSize(for: 360)
            #if os(macOS)
            view.layoutSubtreeIfNeeded()
            #else
            view.layoutIfNeeded()
            #endif
            return tiles(in: view).sorted { $0.galleryIndex < $1.galleryIndex }
        }
        let reply = "![before](first.png)\n\n" + table + "\n\n![after](last.png)"
        let shown = await show(reply)
        #expect(shown.map { $0.media?.url.lastPathComponent } == ["first.png", "mac shot.png", "ipad.png", "memo.m4a", "notes.pdf", "last.png"])
        try #require(shown.count == 6)
        #expect(shown.allSatisfy { !$0.isHidden && $0.frame.width > 0 })
        #expect(shown[1].frame.maxX <= shown[2].frame.minX)
        #expect(shown[1].frame.maxY <= shown[3].frame.minY)
        #expect(abs(shown[1].frame.width / shown[1].frame.height - 680.0 / 1060) < 0.01)
        #expect(shown[1].targetSize < 1600)
        let next = await show(reply + "\n\nMore text")
        #expect(next.elementsEqual(shown, by: ===))
        #expect(await show("Plain").isEmpty)
    }
}
