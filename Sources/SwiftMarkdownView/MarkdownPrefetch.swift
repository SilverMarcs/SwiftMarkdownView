import SwiftMediaViewer
import SwiftUI

extension View {
    /// Lays out Markdown texts off the main thread before they're shown, so
    /// a `SwiftMarkdownView` showing one of them, such as a row scrolling
    /// into a lazy stack, doesn't typeset it on the main thread.
    ///
    /// Texts are laid out in the style and at the width of the views showing
    /// any of them, once one has appeared. Pass the texts most likely to be
    /// shown next first, and leave out text that's still changing, such as a
    /// reply that's streaming in. Pictures whose size a text's layout depends on
    /// are loaded first, up to a limit. Prepared text is let go when
    /// this view disappears. It has no effect on iOS.
    public func markdownPrefetch(_ texts: [String]) -> some View {
        #if os(macOS)
        modifier(MarkdownPrefetchModifier(texts: texts))
        #else
        self
        #endif
    }
}

#if os(macOS)
import AppKit

private struct MarkdownPrefetchModifier: ViewModifier {
    let texts: [String]
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: texts, initial: true) {
                MarkdownPrefetcher.shared.want(texts, for: id)
            }
            .onDisappear {
                MarkdownPrefetcher.shared.stopWanting(for: id)
            }
    }
}

/// The parts of a render request that change how text lays out, apart from
/// the text.
struct MarkdownRenderStyle: Hashable {
    let fontSize: CGFloat
    let themeName: String
    let codeBlockBackground: Color
}

extension MarkdownRenderRequest {
    var style: MarkdownRenderStyle {
        MarkdownRenderStyle(fontSize: fontSize, themeName: themeName, codeBlockBackground: codeBlockBackground)
    }

    init(text: String, style: MarkdownRenderStyle) {
        self.init(text: text, fontSize: style.fontSize, themeName: style.themeName, codeBlockBackground: style.codeBlockBackground)
    }
}

/// What a prepared text's media is, and how it's laid out.
struct MarkdownPreparedMedia: Sendable {
    let source: MarkdownMediaSource
    let layout: AnyMarkdownMediaLayout
    let displayScale: CGFloat
    /// What was known about each image block's media, by block ID.
    let items: [Int: [MarkdownMediaLayoutItem]]
}

/// A rendered document's text system, laid out at one width, for a text view
/// to adopt.
final class MarkdownPreparedText: @unchecked Sendable {
    let request: MarkdownRenderRequest
    let document: MarkdownRenderedDocument
    let storage: NSTextStorage
    let layoutManager: MarkdownLayoutManager
    let container: NSTextContainer
    let size: CGSize
    let fittedTableIDs: Set<Int>
    /// Its media, if it has any.
    let media: MarkdownPreparedMedia?
    let arrangements: [Int: MarkdownMediaArrangement]

    /// Builds the text system and lays it out. It can run on any thread,
    /// since nothing else touches these objects until a view adopts them on
    /// the main thread. A document with images needs `media`.
    nonisolated init(
        request: MarkdownRenderRequest,
        document: MarkdownRenderedDocument,
        width: CGFloat,
        media: MarkdownPreparedMedia? = nil
    ) {
        let storage = NSTextStorage()
        let layoutManager = MarkdownLayoutManager()
        let container = NSTextContainer()
        layoutManager.delegate = layoutManager
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.codeBlocks = document.codeBlocks
        layoutManager.quoteBlocks = document.quoteBlocks
        layoutManager.tableBlocks = document.tableBlocks
        layoutManager.imageBlocks = document.imageBlocks
        layoutManager.hasThematicBreaks = document.hasThematicBreaks
        let arrangements = media.map { media in
            media.items.mapValues { MarkdownMediaArrangement(items: $0, layout: media.layout, width: width) }
        } ?? [:]
        layoutManager.arrangeImageBlock = { block, _ in arrangements[block.id] }
        storage.setAttributedString(document.attributedString)
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)

        // As MarkdownPlainTextView does: own cell blocks, sized to this width.
        let tables = document.tableBlocks.filter { !$0.columnWidthLimits.isEmpty }
        storage.copyCellBlocks(of: tables)
        for table in tables {
            _ = storage.fitColumns(of: table, to: width)
        }

        layoutManager.ensureLayout(for: container)
        let usedRect = layoutManager.usedRect(for: container)

        self.request = request
        self.document = document
        self.storage = storage
        self.layoutManager = layoutManager
        self.container = container
        self.size = CGSize(width: width, height: ceil(usedRect.height))
        self.fittedTableIDs = Set(tables.map(\.id))
        self.media = media
        self.arrangements = arrangements
    }
}

/// Keeps Markdown text laid out ahead of time, and the views of rows that
/// scrolled away, so showing a reply again or for the first time doesn't
/// typeset it on the main thread.
@MainActor
final class MarkdownPrefetcher {
    static let shared = MarkdownPrefetcher()

    /// The most text kept laid out ahead of time, in UTF-16 units of source.
    private static let preparedLimit = 3_000_000
    /// How many views of rows that scrolled away are kept, and how much text
    /// they may hold between them.
    private static let reusableViewLimit = 32
    private static let reusableLengthLimit = 600_000
    /// The most decoded pictures loaded ahead of time from one source, in
    /// bytes. Half the cache, leaving room for the ones on screen.
    private static let pictureBytesLimit = 96 * 1024 * 1024
    /// How long to wait for a text's pictures before giving up on it.
    private static let pictureLoadTimeout: Duration = .seconds(10)

    /// What the wanted texts are laid out in, from the latest view showing one.
    private struct Layout: Equatable {
        let style: MarkdownRenderStyle
        let width: CGFloat
        let mediaSource: MarkdownMediaSource
        let mediaLayout: AnyMarkdownMediaLayout
        let displayScale: CGFloat
    }

    /// The wanted texts of each `markdownPrefetch` view, first first.
    private var registrations: [UUID: [String]] = [:]
    private var wantedTexts: Set<String> = []
    private var layout: Layout?
    /// Decoded pictures loaded ahead of time from the layout's source.
    private var pictureBytesLoaded = 0

    private var prepared: [String: MarkdownPreparedText] = [:]
    private var preparedLength = 0
    /// Wanted texts that can't be prepared, because their pictures didn't
    /// load in time or would go past the limit.
    private var unpreparable: Set<String> = []
    /// Texts to prepare, the next one last.
    private var queue: [String] = []
    private var worker: Task<Void, Never>?
    private var pendingRebuild: Task<Void, Never>?

    private var reusableViews: [MarkdownRenderRequest: MarkdownContainerView] = [:]
    private var reusableOrder: [MarkdownRenderRequest] = []
    private var reusableLength = 0

    // MARK: - Registrations

    func want(_ texts: [String], for id: UUID) {
        registrations[id] = texts
        wantedTextsDidChange()
    }

    func stopWanting(for id: UUID) {
        guard registrations.removeValue(forKey: id) != nil else { return }
        wantedTextsDidChange()
    }

    private func wantedTextsDidChange() {
        wantedTexts = Set(registrations.values.joined())
        scheduleRebuild()
    }

    /// Notes how a view lays `request` out, which the other wanted texts
    /// are prepared in.
    func noteLayout(
        of request: MarkdownRenderRequest, width: CGFloat,
        mediaSource: MarkdownMediaSource, mediaLayout: AnyMarkdownMediaLayout, displayScale: CGFloat
    ) {
        let next = Layout(style: request.style, width: width, mediaSource: mediaSource, mediaLayout: mediaLayout, displayScale: displayScale)
        guard layout != next, wantedTexts.contains(request.text) else { return }
        if layout?.mediaSource != mediaSource {
            pictureBytesLoaded = 0
        }
        layout = next
        scheduleRebuild()
    }

    // MARK: - Preparing

    /// Rebuilds the queue once things settle, such as at the end of a live
    /// window resize, which changes the width every frame.
    private func scheduleRebuild() {
        pendingRebuild?.cancel()
        pendingRebuild = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            pendingRebuild = nil
            rebuildQueue()
        }
    }

    private func rebuildQueue() {
        for (text, entry) in prepared where !wantedTexts.contains(text) || !matchesLayout(entry) {
            prepared[text] = nil
            preparedLength -= text.utf16.count
        }
        unpreparable.formIntersection(wantedTexts)

        queue = []
        guard let layout else { return }
        var queued: Set<String> = []
        for texts in registrations.values {
            for text in texts where prepared[text] == nil && !unpreparable.contains(text) && queued.insert(text).inserted {
                let view = reusableViews[MarkdownRenderRequest(text: text, style: layout.style)]
                if view?.isLaidOut(atWidth: layout.width) != true { queue.append(text) }
            }
        }
        queue.reverse()
        startWorkerIfNeeded()
    }

    private func matchesLayout(_ entry: MarkdownPreparedText) -> Bool {
        guard let layout, entry.request.style == layout.style, entry.size.width == layout.width else { return false }
        guard let media = entry.media else { return true }
        return media.source == layout.mediaSource && media.layout == layout.mediaLayout && media.displayScale == layout.displayScale
    }

    private func startWorkerIfNeeded() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task(priority: .utility) {
            while let text = queue.last, let layout, preparedLength + text.utf16.count <= Self.preparedLimit {
                queue.removeLast()
                guard wantedTexts.contains(text), prepared[text] == nil else { continue }
                await prepare(text, in: layout)
            }
            worker = nil
        }
    }

    private func prepare(_ text: String, in layout: Layout) async {
        let request = MarkdownRenderRequest(text: text, style: layout.style)
        let width = layout.width
        let document: MarkdownRenderedDocument
        if let cached = MarkdownRenderCacheStore.shared.document(for: request) {
            document = cached
        } else {
            document = await MarkdownRenderScheduler.shared.document(for: request)
            MarkdownRenderCacheStore.shared.store(document, for: request)
        }
        var media: MarkdownPreparedMedia?
        if !document.imageBlocks.isEmpty {
            media = await loadMedia(of: document.imageBlocks, in: layout)
            guard media != nil else {
                unpreparable.insert(text)
                return
            }
        }
        let preparedText = await Task.detached(priority: .utility) { [media] in
            MarkdownPreparedText(request: request, document: document, width: width, media: media)
        }.value
        // The layout may have changed, or the text gone, while it was laid out.
        guard prepared[text] == nil, wantedTexts.contains(text), matchesLayout(preparedText) else { return }
        prepared[text] = preparedText
        preparedLength += text.utf16.count
    }

    /// What the media of a text about to be laid out is, with the pictures
    /// loaded whose sizes the layout depends on, so it doesn't change once a
    /// view loads them. Nil if they don't load in time, or loading them would
    /// go past the limit.
    private func loadMedia(of blocks: [MarkdownImageBlock], in layout: Layout) async -> MarkdownPreparedMedia? {
        let source = layout.mediaSource
        let media = Dictionary(blocks.flatMap(\.images).map { ($0, source.resolve($0)) }, uniquingKeysWith: { first, _ in first })
        func items(of block: MarkdownImageBlock) -> [MarkdownMediaLayoutItem] {
            block.images.map { image in
                MarkdownMediaLayoutItem(image, media: media[image] ?? nil, displayScale: layout.displayScale, fontSize: layout.style.fontSize)
            }
        }
        func needsSizes(_ block: MarkdownImageBlock) -> Bool {
            MarkdownMediaArrangement.needsSizes(of: items(of: block), layout: layout.mediaLayout, width: layout.width)
        }

        let pending = Set(blocks.filter(needsSizes).flatMap { block in
            zip(block.images, items(of: block)).compactMap { image, item in item.hasUnknownSize ? media[image] ?? nil : nil }
        })
        if !pending.isEmpty {
            guard pictureBytesLoaded < Self.pictureBytesLimit else { return nil }
            let bytes = await load(pending, targetSize: source.targetSize)
            if source == self.layout?.mediaSource { pictureBytesLoaded += bytes }
            guard !blocks.contains(where: needsSizes) else { return nil }
        }
        return MarkdownPreparedMedia(
            source: source, layout: layout.mediaLayout, displayScale: layout.displayScale,
            items: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, items(of: $0)) })
        )
    }

    /// Loads pictures until they're all done or it has taken too long, and
    /// returns their size in memory.
    private func load(_ media: Set<SMVMedia>, targetSize: Int) async -> Int {
        let (loaded, continuation) = AsyncStream.makeStream(of: Int.self)
        let loads = media.map { media in
            Task { continuation.yield(await SMVPictures.shared.load(media, targetSize: targetSize)?.byteCount ?? 0) }
        }
        let timeout = Task {
            try? await Task.sleep(for: Self.pictureLoadTimeout)
            continuation.finish()
        }
        var bytes = 0
        var remaining = loads.count
        for await size in loaded {
            bytes += size
            remaining -= 1
            if remaining == 0 { break }
        }
        timeout.cancel()
        loads.forEach { $0.cancel() }
        return bytes
    }

    /// Prepared text for `request`, as a view with this media source and
    /// layout lays it out, which the caller adopts.
    func takePrepared(_ request: MarkdownRenderRequest, mediaSource: MarkdownMediaSource, mediaLayout: AnyMarkdownMediaLayout) -> MarkdownPreparedText? {
        guard let entry = prepared[request.text], entry.request == request,
              entry.media.map({ $0.source == mediaSource && $0.layout == mediaLayout }) ?? true else { return nil }
        prepared[request.text] = nil
        preparedLength -= request.text.utf16.count
        // Room for text the limit held back.
        startWorkerIfNeeded()
        return entry
    }

    // MARK: - Reusable views

    /// Keeps the view of a row that scrolled away, laid out, in case the row
    /// comes back.
    func reuseLater(_ view: MarkdownContainerView, showing request: MarkdownRenderRequest) {
        if reusableViews.updateValue(view, forKey: request) == nil {
            reusableOrder.append(request)
            reusableLength += request.text.utf16.count
        }
        while reusableOrder.count > Self.reusableViewLimit || (reusableLength > Self.reusableLengthLimit && reusableOrder.count > 1) {
            let evicted = reusableOrder.removeFirst()
            reusableViews[evicted] = nil
            reusableLength -= evicted.text.utf16.count
            // Laid out again ahead of time, if it's wanted.
            if evicted.style == layout?.style, prepared[evicted.text] == nil, wantedTexts.contains(evicted.text) {
                queue.append(evicted.text)
                startWorkerIfNeeded()
            }
        }
    }

    func reusableView(for request: MarkdownRenderRequest) -> MarkdownContainerView? {
        guard let view = reusableViews.removeValue(forKey: request) else { return nil }
        reusableOrder.removeAll { $0 == request }
        reusableLength -= request.text.utf16.count
        return view
    }
}
#endif
