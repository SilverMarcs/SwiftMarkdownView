import Foundation
import SwiftMediaViewer
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class MarkdownContainerView: PlatformView {
    fileprivate enum Layout {
        #if os(macOS)
        static let copyButtonInset: CGFloat = 4
        static let copyButtonSize: CGFloat = 23
        #else
        static let copyButtonInset: CGFloat = 6
        static let copyButtonSize: CGFloat = 18
        #endif
    }

    fileprivate let textView: MarkdownPlainTextView
    fileprivate var currentWidth: CGFloat = 0
    fileprivate var lastReportedHeight: CGFloat = 0
    fileprivate var lastMeasuredSize: CGSize = .zero
    fileprivate var currentDocument: MarkdownRenderedDocument?
    fileprivate var currentRequest: MarkdownRenderRequest?
    fileprivate var currentThemeName: String?
    fileprivate var isShowingPlaceholder = false
    fileprivate var needsMeasurement = false
    fileprivate var cachedCodeBlockFrames: [(codeBlock: MarkdownCodeBlock, frame: CGRect)] = []

    var onThemeChange: ((String) -> Void)?
    var onHeightChange: ((CGFloat) -> Void)?
    var mediaSource: MarkdownMediaSource = .default {
        didSet {
            // Asked again even when it's the same source, whose answers can
            // have gained a size.
            guard !mediaTiles.isEmpty else { return }
            resolvedMedia.removeAll()
            updateMediaTiles()
            relayoutStaleImageBlocks()
            if tileImages.keys.contains(where: { $0.cell != nil }) { setNeedsMediaLayout() }
        }
    }
    var mediaLayout = AnyMarkdownMediaLayout(.grid) {
        didSet {
            if mediaLayout != oldValue { relayoutStaleImageBlocks() }
        }
    }
    /// What the document's media pages through once it's opened.
    weak var gallery: SMVTileGallery? {
        didSet {
            guard gallery !== oldValue else { return }
            for tile in mediaTiles.values { tile.gallery = gallery }
        }
    }

    /// What the text's and images' menus offer.
    var actions: MarkdownActions {
        get { textView.actions }
        set { textView.actions = newValue }
    }

    private struct TileID: Hashable {
        let block: Int
        let index: Int
        var cell: Int? = nil
    }

    private var tileImages: [TileID: MarkdownImage] = [:]

    private var mediaTiles: [TileID: SMVMediaTileView] = [:]
    private var resolvedMedia: [MarkdownImage: SMVMedia?] = [:]
    /// How each image block is laid out, by block ID.
    private var arrangements: [Int: MarkdownMediaArrangement] = [:]

    var codeBlockBackground: PlatformColor = .quaternarySystemFill {
        didSet {
            guard codeBlockBackground != oldValue else { return }
            textView.markdownLayoutManager.codeBlockBackgroundColor = codeBlockBackground
            for tile in mediaTiles.values {
                tile.fillColor = codeBlockBackground
            }
            #if !os(macOS)
            for tableView in tableViews.values {
                tableView.stripeColor = codeBlockBackground
            }
            for codeBlockView in codeBlockViews.values {
                codeBlockView.backgroundColor = codeBlockBackground
            }
            #endif
            #if os(macOS)
            textView.needsDisplay = true
            #else
            textView.setNeedsDisplay()
            #endif
        }
    }

    var codeTheme: MarkdownCodeTheme = .default {
        didSet {
            guard codeTheme != oldValue else { return }
            let newName = resolvedThemeName
            guard currentThemeName != newName else { return }
            currentThemeName = newName
            onThemeChange?(newName)
        }
    }

    fileprivate var widthConstraint: NSLayoutConstraint?

    #if os(macOS)
    var showsSelectionPopover: Bool {
        get { textView.showsSelectionPopover }
        set { textView.showsSelectionPopover = newValue }
    }

    var onOpenURL: ((URL) -> Void)? {
        didSet { textView.onOpenURL = onOpenURL }
    }

    /// One copy button, shown over the code block under the pointer.
    private var copyButton: NSButton?
    private var hoveredCodeBlockID: Int?
    private var codeBlockFramesNeedUpdate = true
    private var trackingArea: NSTrackingArea?
    #else
    private var codeBlockButtons: [Int: UIButton] = [:]
    private var tableViews: [Int: MarkdownTableView] = [:]
    private var codeBlockViews: [Int: MarkdownCodeBlockView] = [:]
    #endif

    // MARK: - Init

    #if os(macOS)
    override init(frame frameRect: NSRect) {
        textView = MarkdownPlainTextView()
        super.init(frame: frameRect)
        commonInit()
    }

    /// A view showing text that's already laid out at its width.
    init(prepared: MarkdownPreparedText) {
        textView = MarkdownPlainTextView(prepared: prepared)
        super.init(frame: CGRect(origin: .zero, size: prepared.size))
        commonInit()
        currentRequest = prepared.request
        currentDocument = prepared.document
        currentThemeName = prepared.request.themeName
        currentWidth = prepared.size.width
        lastMeasuredSize = prepared.size
        if let media = prepared.media {
            mediaSource = media.source
            mediaLayout = media.layout
            arrangements = prepared.arrangements
        }
        syncMediaTiles(with: prepared.document)
    }

    override var isFlipped: Bool { true }
    #else
    override init(frame: CGRect) {
        textView = MarkdownPlainTextView()
        super.init(frame: frame)
        commonInit()
    }
    #endif

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func commonInit() {
        translatesAutoresizingMaskIntoConstraints = false

        #if os(macOS)
        textView.drawsBackground = false
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.textContainerInset = .zero
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        #else
        textView.backgroundColor = .clear
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.textContainerInset = .zero
        // UITextView's selection menu defaults already include Copy.
        textView.delegate = textView
        #endif

        // Setting these, even to the same value, would throw away prepared layout.
        if textView.markdownTextContainer.lineFragmentPadding != 0 {
            textView.markdownTextContainer.lineFragmentPadding = 0
        }
        if !textView.markdownTextContainer.widthTracksTextView {
            textView.markdownTextContainer.widthTracksTextView = true
        }

        addSubview(textView)

        textView.markdownLayoutManager.arrangeImageBlock = { [weak self] imageBlock, availableWidth in
            self?.arrangement(of: imageBlock, width: availableWidth)
        }

        #if os(macOS)
        // Frames, not Auto Layout: a constraint pass each time a row is
        // added to a lazy stack costs more than the layout it does.
        textView.autoresizingMask = []
        #else
        textView.translatesAutoresizingMaskIntoConstraints = false
        let widthConstraint = textView.widthAnchor.constraint(equalToConstant: 0)
        self.widthConstraint = widthConstraint

        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthConstraint
        ])
        #endif
    }

    // MARK: - Layout

    #if os(macOS)
    override func layout() {
        super.layout()
        if textView.frame != bounds {
            textView.frame = bounds
        }
        performLayoutPass()
    }
    #else
    override func layoutSubviews() {
        super.layoutSubviews()
        performLayoutPass()
    }
    #endif

    private func performLayoutPass() {
        let width = bounds.width > 0 ? bounds.width : currentWidth
        guard width > 0 else { return }

        recalculateIfNeeded(for: width, reportHeight: true)
        #if !os(macOS)
        layoutTableViews()
        layoutCodeBlockViews()
        #endif
        layoutCodeBlockButtons()
        layoutMediaTiles()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: lastMeasuredSize.width, height: lastMeasuredSize.height)
    }

    // MARK: - Appearance / theme

    #if os(macOS)
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        themeDidChangeIfNeeded()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        relayoutStaleImageBlocks()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        relayoutStaleImageBlocks()
    }
    #else
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            themeDidChangeIfNeeded()
            setNeedsDisplay()
            textView.setNeedsDisplay()
        }
        if previousTraitCollection?.displayScale != traitCollection.displayScale {
            relayoutStaleImageBlocks()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        relayoutStaleImageBlocks()
    }
    #endif

    private func themeDidChangeIfNeeded() {
        let themeName = resolvedThemeName
        guard currentThemeName != themeName else { return }
        currentThemeName = themeName
        onThemeChange?(themeName)
    }

    var activeThemeName: String {
        currentThemeName ?? resolvedThemeName
    }

    private var resolvedThemeName: String {
        #if os(macOS)
        switch effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) {
        case .darkAqua: return codeTheme.dark
        default: return codeTheme.light
        }
        #else
        return traitCollection.userInterfaceStyle == .dark ? codeTheme.dark : codeTheme.light
        #endif
    }

    // MARK: - Public update API

    func showPlaceholder(text: String, fontSize: CGFloat, for request: MarkdownRenderRequest) {
        currentThemeName = request.themeName

        guard currentRequest != request || !isShowingPlaceholder else {
            recalculateIfNeeded(for: currentWidth, reportHeight: true)
            return
        }

        currentRequest = request
        currentDocument = nil
        isShowingPlaceholder = true
        display(document: .placeholder(text: text, fontSize: fontSize))
    }

    func apply(document: MarkdownRenderedDocument, for request: MarkdownRenderRequest) {
        currentThemeName = request.themeName

        guard currentRequest != request || isShowingPlaceholder || currentDocument == nil else {
            recalculateIfNeeded(for: currentWidth, reportHeight: true)
            return
        }

        currentRequest = request
        currentDocument = document
        isShowingPlaceholder = false
        display(document: document)
    }

    /// Whether the view shows the rendered document for `request`.
    func isShowing(_ request: MarkdownRenderRequest) -> Bool {
        currentRequest == request && !isShowingPlaceholder && currentDocument != nil
    }

    /// The rendered document's request, if the view shows one.
    var shownRequest: MarkdownRenderRequest? {
        isShowingPlaceholder || currentDocument == nil ? nil : currentRequest
    }

    #if os(macOS)
    /// Clears what a reader left behind before the view is kept for reuse.
    func resetForReuse() {
        showsSelectionPopover = false
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        hoveredCodeBlockID = nil
        copyButton?.isHidden = true
        // The next owner hears the height too, and sets its own callbacks.
        lastReportedHeight = 0
        onHeightChange = nil
        onThemeChange = nil
        onOpenURL = nil
        gallery = nil
        actions = .none
    }
    #endif

    func isLaidOut(atWidth width: CGFloat) -> Bool {
        !needsMeasurement && lastMeasuredSize.width == width
    }

    func measuredSize(for width: CGFloat) -> CGSize {
        recalculateIfNeeded(for: width, reportHeight: false)
        return lastMeasuredSize
    }

    // MARK: - Rendering

    private func display(document: MarkdownRenderedDocument) {
        // Unchanged text above the change stays laid out as it is.
        let blocks = Dictionary(uniqueKeysWithValues: document.imageBlocks.map { ($0.id, $0.images) })
        arrangements = arrangements.filter { id, arrangement in blocks[id] == arrangement.items.map(\.image) }
        textView.update(document: document)
        syncCodeBlockButtons(with: document.codeBlocks)
        #if !os(macOS)
        syncTableViews(with: document.tableBlocks)
        syncCodeBlockViews(with: document.codeBlocks)
        #endif
        syncMediaTiles(with: document)
        needsMeasurement = true
        #if os(macOS)
        needsLayout = true
        #else
        setNeedsLayout()
        #endif
        invalidateIntrinsicContentSize()
        recalculateIfNeeded(for: currentWidth, reportHeight: true)
    }

    private func recalculateIfNeeded(for width: CGFloat, reportHeight: Bool) {
        let resolvedWidth = ceil(width)
        guard resolvedWidth > 0 else { return }

        currentWidth = resolvedWidth

        guard needsMeasurement || lastMeasuredSize.width != resolvedWidth else {
            if reportHeight {
                reportHeightIfNeeded(lastMeasuredSize.height)
            }
            return
        }

        widthConstraint?.constant = resolvedWidth
        let measuredHeight = measureHeight()
        lastMeasuredSize = CGSize(width: resolvedWidth, height: measuredHeight)
        needsMeasurement = false
        #if os(macOS)
        if let shownRequest {
            MarkdownPrefetcher.shared.noteLayout(
                of: shownRequest,
                width: resolvedWidth,
                mediaSource: mediaSource,
                mediaLayout: mediaLayout,
                displayScale: displayScale
            )
        }
        #endif

        if reportHeight {
            reportHeightIfNeeded(measuredHeight)
        }
    }

    private func measureHeight() -> CGFloat {
        guard currentWidth > 0 else { return 0 }

        // Setting the same size again would still throw away the whole layout.
        if textView.frame.size.width != currentWidth {
            textView.frame.size.width = currentWidth
        }
        let containerSize = CGSize(width: currentWidth, height: CGFloat.greatestFiniteMagnitude)
        #if os(macOS)
        if textView.markdownTextContainer.containerSize != containerSize {
            textView.markdownTextContainer.containerSize = containerSize
        }
        textView.fitTables(to: currentWidth)
        #else
        if textView.markdownTextContainer.size != containerSize {
            textView.markdownTextContainer.size = containerSize
        }
        #endif
        textView.markdownLayoutManager.ensureLayout(for: textView.markdownTextContainer)
        let usedRect = textView.markdownLayoutManager.usedRect(for: textView.markdownTextContainer)
        return ceil(usedRect.height)
    }

    private func reportHeightIfNeeded(_ measuredHeight: CGFloat) {
        guard measuredHeight > 0, measuredHeight != lastReportedHeight else { return }
        lastReportedHeight = measuredHeight
        onHeightChange?(measuredHeight)
    }

    // MARK: - Copy buttons

    #if os(macOS)
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // AppKit keeps an in-visible-rect area's rect up to date itself.
        guard trackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHoveredCodeBlock(for: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredCodeBlockID = nil
        updateCopyButton()
    }
    #endif

    #if os(macOS)
    private func syncCodeBlockButtons(with codeBlocks: [MarkdownCodeBlock]) {
        codeBlockFramesNeedUpdate = true
        if let hoveredCodeBlockID, !codeBlocks.contains(where: { $0.id == hoveredCodeBlockID }) {
            self.hoveredCodeBlockID = nil
        }
        updateCopyButton()
    }
    #else
    private func syncCodeBlockButtons(with codeBlocks: [MarkdownCodeBlock]) {
        let nextIDs = Set(codeBlocks.map(\.id))

        for id in codeBlockButtons.keys where !nextIDs.contains(id) {
            codeBlockButtons[id]?.removeFromSuperview()
            codeBlockButtons[id] = nil
        }

        for codeBlock in codeBlocks where codeBlockButtons[codeBlock.id] == nil {
            let button = makeCopyButton(for: codeBlock.id)
            addSubview(button)
            codeBlockButtons[codeBlock.id] = button
        }
    }
    #endif

    #if os(macOS)
    private func makeCopyButton() -> NSButton {
        let button = NSButton(
            image: NSImage(
                systemSymbolName: "clipboard",
                accessibilityDescription: "Copy code"
            ) ?? NSImage(),
            target: self,
            action: #selector(copyCodeBlock(_:))
        )
        button.imagePosition = .imageOnly
        button.bezelStyle = .regularSquare
        button.controlSize = .small
        button.translatesAutoresizingMaskIntoConstraints = true
        button.wantsLayer = true
        button.layer?.cornerRadius = 8
        return button
    }
    #else
    private func makeCopyButton(for id: Int) -> UIButton {
        var config = UIButton.Configuration.plain()
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        config.image = UIImage(systemName: "clipboard", withConfiguration: symbolConfig)
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
        config.baseForegroundColor = .secondaryLabel
        let button = UIButton(configuration: config)
        button.tag = id
        button.addTarget(self, action: #selector(copyCodeBlockTouchUp(_:)), for: .touchUpInside)
        button.backgroundColor = .clear
        button.translatesAutoresizingMaskIntoConstraints = true
        button.accessibilityLabel = "Copy code"
        return button
    }
    #endif

    private func copyButtonFrame(over codeBlockRect: CGRect) -> CGRect {
        CGRect(
            x: codeBlockRect.maxX - Layout.copyButtonSize - Layout.copyButtonInset,
            y: codeBlockRect.maxY - Layout.copyButtonSize - Layout.copyButtonInset,
            width: Layout.copyButtonSize,
            height: Layout.copyButtonSize
        ).integral
    }

    #if os(macOS)
    private func layoutCodeBlockButtons() {
        codeBlockFramesNeedUpdate = true
        if hoveredCodeBlockID != nil {
            updateCopyButton()
        }
    }

    private func updateCodeBlockFramesIfNeeded() {
        guard codeBlockFramesNeedUpdate else { return }
        codeBlockFramesNeedUpdate = false
        cachedCodeBlockFrames = currentDocument?.codeBlocks.isEmpty == false ? textView.codeBlockFrames() : []
    }

    /// Shows the copy button over the hovered code block, making it the
    /// first time one is hovered.
    private func updateCopyButton() {
        guard let hoveredCodeBlockID else {
            copyButton?.isHidden = true
            return
        }
        updateCodeBlockFramesIfNeeded()
        guard let rect = cachedCodeBlockFrames.first(where: { $0.codeBlock.id == hoveredCodeBlockID })?.frame else {
            copyButton?.isHidden = true
            return
        }
        let button = copyButton ?? {
            let button = makeCopyButton()
            addSubview(button)
            copyButton = button
            return button
        }()
        button.identifier = NSUserInterfaceItemIdentifier(String(hoveredCodeBlockID))
        button.frame = copyButtonFrame(over: textView.convert(rect, to: self))
        button.isHidden = false
    }
    #else
    private func layoutCodeBlockButtons() {
        cachedCodeBlockFrames = textView.codeBlockFrames()
        let codeBlockRects = Dictionary(
            uniqueKeysWithValues: cachedCodeBlockFrames.map { ($0.codeBlock.id, $0.frame) }
        )

        for (id, button) in codeBlockButtons {
            let overlaidFrame = codeBlockViews[id].flatMap { $0.isHidden ? nil : $0.frame }
            guard let convertedRect = overlaidFrame ?? codeBlockRects[id].map({ textView.convert($0, to: self) }) else {
                button.isHidden = true
                continue
            }
            button.frame = copyButtonFrame(over: convertedRect)
            button.isHidden = false
        }
    }
    #endif

    // MARK: - Media

    private var displayScale: CGFloat {
        #if os(macOS)
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        #else
        traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        #endif
    }

    private func media(for image: MarkdownImage) -> SMVMedia? {
        if let media = resolvedMedia[image] { return media }
        let media = mediaSource.resolve(image)
        resolvedMedia[image] = .some(media)
        return media
    }

    /// How an image block was last laid out at `width`, or is laid out with
    /// what's known about its media now.
    private func arrangement(of block: MarkdownImageBlock, width: CGFloat) -> MarkdownMediaArrangement {
        if let arrangement = arrangements[block.id], arrangement.width == width { return arrangement }
        let arrangement = currentArrangement(of: block, width: width)
        arrangements[block.id] = arrangement
        return arrangement
    }

    private func currentArrangement(of block: MarkdownImageBlock, width: CGFloat) -> MarkdownMediaArrangement {
        let items = block.images.map { image in
            MarkdownMediaLayoutItem(image, media: media(for: image), displayScale: displayScale, fontSize: currentRequest?.fontSize ?? 13)
        }
        return MarkdownMediaArrangement(items: items, layout: mediaLayout, width: width)
    }

    private func syncMediaTiles(with document: MarkdownRenderedDocument) {
        // Number table and standalone tiles together in document order,
        // independently of horizontal scrolling or repeated URLs.
        var ids: [TileID] = []
        tileImages.removeAll(keepingCapacity: true)
        func append(_ images: [MarkdownImage], block: Int, cell: Int? = nil) {
            for (index, image) in images.enumerated() {
                let id = TileID(block: block, index: index, cell: cell)
                ids.append(id)
                tileImages[id] = image
            }
        }
        var blocks = document.imageBlocks[...]
        for table in document.tableBlocks where !table.mediaCells.isEmpty {
            while let block = blocks.first, block.range.location < table.range.location {
                append(block.images, block: block.id)
                blocks.removeFirst()
            }
            for (index, cell) in table.mediaCells.enumerated() {
                append(cell.images, block: table.id, cell: index)
            }
        }
        for block in blocks { append(block.images, block: block.id) }
        for (id, tile) in mediaTiles where tileImages[id] == nil {
            tile.gallery = nil
            tile.removeFromSuperview()
            mediaTiles[id] = nil
        }

        for (place, id) in ids.enumerated() {
            let tile = mediaTiles[id] ?? makeMediaTile(id)
            tile.galleryIndex = place
        }
        updateMediaTiles()
        relayoutStaleImageBlocks()
    }

    private func makeMediaTile(_ id: TileID) -> SMVMediaTileView {
        let tile = SMVMediaTileView(frame: .zero)
        tile.fillColor = codeBlockBackground
        tile.gallery = gallery
        tile.galleryContainer = self
        tile.onLoad = { [weak self] in
            if id.cell == nil { self?.relayoutStaleImageBlocks() }
            else { self?.setNeedsMediaLayout() }
        }
        tile.menuElements = { [weak self] in
            guard let self, let image = tileImages[id] else { return [] }
            #if os(macOS)
            return actions(.image(image)).map { $0.menuItem() }
            #else
            return actions(.image(image)).map { $0.uiAction() }
            #endif
        }
        tile.isHidden = true
        #if os(macOS)
        addSubview(tile)
        #else
        if id.cell != nil {
            tableViews[id.block]?.contentView.addSubview(tile)
        } else {
            addSubview(tile)
        }
        #endif
        mediaTiles[id] = tile
        return tile
    }

    /// Gives each tile what the document has in its place.
    private func updateMediaTiles() {
        let font = MarkdownMediaLayoutItem.labelFont(fontSize: currentRequest?.fontSize ?? 13)
        let thumbnailSize = Int(MarkdownTableLayout.maxCellTextWidth * displayScale)
        for (id, tile) in mediaTiles {
            guard let image = tileImages[id] else { continue }
            tile.label = image.label
            tile.labelFont = font
            tile.targetSize = id.cell == nil ? mediaSource.targetSize : min(mediaSource.targetSize, thumbnailSize)
            tile.media = media(for: image)
        }
    }

    /// Lays out again the image blocks that what's known now about their media
    /// places differently, such as once a picture's size is known.
    private func relayoutStaleImageBlocks() {
        guard !mediaTiles.isEmpty else { return }
        var staleBlocks: [MarkdownImageBlock] = []
        for block in textView.markdownLayoutManager.imageBlocks {
            guard let laidOut = arrangements[block.id] else { continue }
            let current = currentArrangement(of: block, width: laidOut.width)
            arrangements[block.id] = current
            if current.size != laidOut.size {
                staleBlocks.append(block)
            } else if current.frames != laidOut.frames {
                setNeedsMediaLayout()
            }
        }
        guard !staleBlocks.isEmpty else { return }
        textView.markdownLayoutManager.invalidateImageBlocks(staleBlocks)
        needsMeasurement = true
        setNeedsMediaLayout()
        invalidateIntrinsicContentSize()
        recalculateIfNeeded(for: currentWidth, reportHeight: true)
    }

    private func setNeedsMediaLayout() {
        #if os(macOS)
        needsLayout = true
        #else
        setNeedsLayout()
        #endif
    }

    private func layoutMediaTiles() {
        guard !mediaTiles.isEmpty else { return }

        var hidden = Set(mediaTiles.keys)
        for (block, line) in textView.imageBlockFrames() {
            guard let arrangement = arrangements[block.id] else { continue }
            let origin = textView.convert(line.origin, to: self)
            for (index, frame) in arrangement.frames.enumerated() {
                let id = TileID(block: block.id, index: index)
                guard let tile = mediaTiles[id] else { continue }
                tile.frame = frame.offsetBy(dx: origin.x, dy: origin.y)
                tile.isHidden = false
                hidden.remove(id)
            }
        }
        layoutTableMedia(hidden: &hidden)
        for id in hidden { mediaTiles[id]?.isHidden = true }
    }

    private func layoutTableMedia(hidden: inout Set<TileID>) {
        let manager = textView.markdownLayoutManager
        for table in manager.tableBlocks where !table.mediaCells.isEmpty {
            for (cellIndex, cell) in table.mediaCells.enumerated() {
                #if os(macOS)
                let glyph = manager.glyphIndexForCharacter(at: table.range.location + cell.offset)
                let line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let origin = textView.convert(line.origin, to: self)
                let width = line.width
                #else
                guard let layout = table.layout else { continue }
                let origin = cell.origin
                let width = layout.columnWidths[cell.column] - MarkdownTableLayout.cellPadding.width * 2
                #endif
                var y = origin.y
                for (index, height) in cell.heights.enumerated() {
                    let id = TileID(block: table.id, index: index, cell: cellIndex)
                    defer { y += height + MarkdownTableMedia.spacing }
                    guard let tile = mediaTiles[id], width > 0 else { continue }
                    var size = CGSize(width: width, height: height)
                    if let media = tile.media, media.kind.isVisual,
                       case .known(let pixels) = SMVPictures.shared.size(of: media) {
                        let scale = min(width / pixels.width, height / pixels.height)
                        size = CGSize(width: pixels.width * scale, height: pixels.height * scale)
                    }
                    tile.frame = CGRect(x: origin.x + (width - size.width) / 2,
                                        y: y + (height - size.height) / 2, width: size.width, height: size.height)
                    tile.isHidden = false
                    hidden.remove(id)
                }
            }
        }
    }

    // MARK: - Tables

    #if !os(macOS)
    private func syncTableViews(with tableBlocks: [MarkdownTableBlock]) {
        let nextIDs = Set(tableBlocks.map(\.id))

        for id in tableViews.keys where !nextIDs.contains(id) {
            tableViews[id]?.removeFromSuperview()
            tableViews[id] = nil
        }

        for tableBlock in tableBlocks {
            let tableView = tableViews[tableBlock.id] ?? {
                let view = MarkdownTableView()
                view.stripeColor = codeBlockBackground
                insertSubview(view, aboveSubview: textView)
                tableViews[tableBlock.id] = view
                return view
            }()
            tableView.tableLayout = tableBlock.layout
        }
    }

    private func syncCodeBlockViews(with codeBlocks: [MarkdownCodeBlock]) {
        let nextIDs = Set(codeBlocks.compactMap { $0.layout == nil ? nil : $0.id })

        for id in codeBlockViews.keys where !nextIDs.contains(id) {
            codeBlockViews[id]?.removeFromSuperview()
            codeBlockViews[id] = nil
        }

        for codeBlock in codeBlocks {
            guard let layout = codeBlock.layout else { continue }
            let codeBlockView = codeBlockViews[codeBlock.id] ?? {
                let view = MarkdownCodeBlockView()
                view.backgroundColor = codeBlockBackground
                insertSubview(view, aboveSubview: textView)
                codeBlockViews[codeBlock.id] = view
                return view
            }()
            codeBlockView.codeLayout = layout
        }
    }

    private func layoutCodeBlockViews() {
        guard !codeBlockViews.isEmpty else { return }

        for codeBlockView in codeBlockViews.values {
            codeBlockView.isHidden = true
        }
        for (codeBlock, lineRect) in textView.overlaidCodeBlockFrames() {
            guard let codeBlockView = codeBlockViews[codeBlock.id], let layout = codeBlock.layout else { continue }
            let convertedRect = textView.convert(lineRect, to: self)
            codeBlockView.isHidden = false
            codeBlockView.frame = CGRect(
                x: convertedRect.minX,
                y: convertedRect.minY,
                width: bounds.width - convertedRect.minX,
                height: layout.height
            )
        }
    }

    private func layoutTableViews() {
        guard !tableViews.isEmpty else { return }

        for (tableBlock, lineRect) in textView.tableBlockFrames() {
            guard let tableView = tableViews[tableBlock.id], let layout = tableBlock.layout else { continue }
            let convertedRect = textView.convert(lineRect, to: self)
            tableView.frame = CGRect(
                x: convertedRect.minX,
                y: convertedRect.minY,
                width: min(layout.width, bounds.width - convertedRect.minX),
                height: layout.height
            )
        }
    }
    #endif

    #if os(macOS)
    private func updateHoveredCodeBlock(for event: NSEvent) {
        updateCodeBlockFramesIfNeeded()
        let locationInTextView = textView.convert(event.locationInWindow, from: nil)
        var newHoveredID: Int?

        for (codeBlock, frame) in cachedCodeBlockFrames {
            if frame.contains(locationInTextView) {
                newHoveredID = codeBlock.id
                break
            }
        }

        guard hoveredCodeBlockID != newHoveredID else { return }
        hoveredCodeBlockID = newHoveredID
        updateCopyButton()
    }

    @objc
    private func copyCodeBlock(_ sender: NSButton) {
        guard let identifier = sender.identifier?.rawValue,
              let codeBlockID = Int(identifier),
              let codeBlock = currentDocument?.codeBlocks.first(where: { $0.id == codeBlockID }) else {
            return
        }

        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(codeBlock.content, forType: .string)
    }
    #else
    @objc
    private func copyCodeBlockTouchUp(_ sender: UIButton) {
        guard let codeBlock = currentDocument?.codeBlocks.first(where: { $0.id == sender.tag }) else {
            return
        }
        UIPasteboard.general.string = codeBlock.content
    }
    #endif
}
