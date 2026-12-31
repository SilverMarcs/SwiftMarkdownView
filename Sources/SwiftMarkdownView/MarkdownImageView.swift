import Foundation
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// An embedded image, overlaid on the line the layout manager sizes for it.
/// Shows a placeholder while loading and the image's label if it can't load.
final class MarkdownImageView: PlatformView {
    enum Content {
        case loading
        case loaded(MarkdownImageAsset)
        case failed
    }

    var image: MarkdownImage {
        didSet {
            guard image != oldValue else { return }
            updateAccessibility()
            failureLabel?.text = image.label
        }
    }

    var content: Content = .loading {
        didSet { updateContent() }
    }

    var fillColor: PlatformColor = .quaternarySystemFill {
        didSet { updateFill() }
    }

    var fontSize: CGFloat = 13 {
        didSet {
            guard fontSize != oldValue else { return }
            failureLabel?.font = MarkdownImageMetrics.failureFont(fontSize: fontSize)
        }
    }

    /// Called when the image is tapped or clicked.
    var onTap: (@MainActor () -> Void)? {
        didSet { updateAccessibility() }
    }

    /// What the image's context menu offers ahead of Copy Image.
    var menuActions: (@MainActor () -> [MarkdownAction])?

    /// The file another app gets when the image is dragged there, or nil for
    /// the image as it's shown.
    var dragFile: (@MainActor () -> MarkdownImageFile?)?

    private var failureIcon: PlatformImageView?
    private var failureLabel: PlatformLabel?

    private var loadedAsset: MarkdownImageAsset? {
        if case .loaded(let asset) = content { asset } else { nil }
    }

    private var isTappable: Bool {
        onTap != nil && loadedAsset != nil
    }

    init(image: MarkdownImage) {
        self.image = image
        super.init(frame: .zero)
        commonInit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Content

    private func updateContent() {
        let isFailed = if case .failed = content { true } else { false }
        if isFailed {
            makeFailureViewsIfNeeded()
        }
        failureIcon?.isHidden = !isFailed
        failureLabel?.isHidden = !isFailed
        updateFill()
        updateAccessibility()
    }

    private func makeFailureViewsIfNeeded() {
        guard failureIcon == nil else { return }
        let font = MarkdownImageMetrics.failureFont(fontSize: fontSize)

        #if os(macOS)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: font.pointSize, weight: .regular)
        icon.contentTintColor = .markdownSecondaryLabel
        icon.imageScaling = .scaleProportionallyDown
        let label = NSTextField(labelWithString: image.label)
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        #else
        let icon = UIImageView(image: UIImage(systemName: "photo"))
        icon.preferredSymbolConfiguration = .init(font: font)
        icon.tintColor = .markdownSecondaryLabel
        icon.contentMode = .center
        let label = UILabel()
        label.text = image.label
        label.lineBreakMode = .byTruncatingMiddle
        #endif

        label.font = font
        label.textColor = .markdownSecondaryLabel
        addSubview(icon)
        addSubview(label)
        failureIcon = icon
        failureLabel = label
        layoutFailureViews()
    }

    private func layoutFailureViews() {
        guard let failureIcon, let failureLabel else { return }
        let padding = MarkdownImageMetrics.failurePadding
        let font = MarkdownImageMetrics.failureFont(fontSize: fontSize)
        let iconWidth = ceil(font.pointSize * 1.25)
        failureIcon.frame = CGRect(x: padding.width, y: 0, width: iconWidth, height: bounds.height)
        let labelX = padding.width + iconWidth + MarkdownImageMetrics.failureIconSpacing
        let labelHeight = ceil(font.ascender - font.descender + font.leading)
        failureLabel.frame = CGRect(
            x: labelX,
            y: ((bounds.height - labelHeight) / 2).rounded(),
            width: max(0, bounds.width - labelX - padding.width),
            height: labelHeight
        )
    }

    private func updateAccessibility() {
        #if os(macOS)
        setAccessibilityElement(true)
        setAccessibilityRole(isTappable ? .button : .image)
        setAccessibilityLabel(image.label)
        #else
        isAccessibilityElement = true
        accessibilityLabel = image.label
        accessibilityTraits = isTappable ? [.image, .button] : .image
        #endif
    }

    private func performTap() {
        guard isTappable else { return }
        onTap?()
    }

    private func copyImage() {
        guard let loadedAsset else { return }
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([loadedAsset.platformImage])
        #else
        UIPasteboard.general.image = loadedAsset.platformImage
        #endif
    }

    // MARK: - Platform

    #if os(macOS)
    private var trackingArea: NSTrackingArea?

    private func commonInit() {
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.cornerRadius = MarkdownImageMetrics.cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.contentsGravity = .resizeAspectFill
        updateAccessibility()
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    private func updateFill() {
        needsDisplay = true
    }

    override func updateLayer() {
        // The appearance is current here, so the fill resolves for it.
        if let loadedAsset {
            layer?.contents = loadedAsset.cgImage
            layer?.backgroundColor = nil
        } else {
            layer?.contents = nil
            layer?.backgroundColor = fillColor.cgColor
        }
    }

    override func layout() {
        super.layout()
        layoutFailureViews()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        if isTappable {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var mouseDownLocation: CGPoint?

    override func mouseDown(with event: NSEvent) {
        // Claim the click so it doesn't start a text selection underneath.
        mouseDownLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation, let loadedAsset else { return }
        let location = event.locationInWindow
        guard hypot(location.x - start.x, location.y - start.y) >= 4 else { return }
        mouseDownLocation = nil
        let item = NSDraggingItem(pasteboardWriter: pasteboardWriter(for: loadedAsset))
        item.setDraggingFrame(bounds, contents: dragImage(of: loadedAsset))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        // A drag that began doesn't end in a click.
        guard mouseDownLocation != nil else { return }
        mouseDownLocation = nil
        guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        performTap()
    }

    /// The file when there is one, which also offers the image as shown to apps
    /// that take image data rather than files.
    private func pasteboardWriter(for asset: MarkdownImageAsset) -> NSPasteboardWriting {
        guard let file = dragFile?() else { return asset.platformImage }
        let promise = MarkdownFilePromise(file: file)
        if file.contentType.conforms(to: .image) { promise.image = asset.platformImage }
        return promise
    }

    /// The image as it's drawn: filling the view, cropped to its shape.
    private func dragImage(of asset: MarkdownImageAsset) -> NSImage {
        let image = asset.cgImage
        let size = CGSize(width: image.width, height: image.height)
        guard bounds.width > 0, bounds.height > 0, size.width > 0, size.height > 0 else { return asset.platformImage }
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let crop = CGRect(
            x: (size.width - bounds.width / scale) / 2, y: (size.height - bounds.height / scale) / 2,
            width: bounds.width / scale, height: bounds.height / scale
        ).integral
        return NSImage(cgImage: image.cropping(to: crop) ?? image, size: bounds.size)
    }

    override func accessibilityPerformPress() -> Bool {
        guard isTappable else { return false }
        performTap()
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let ancestorMenu = markdownAncestorMenu(from: self)
        var items = menuActions?().map { $0.menuItem() } ?? []
        if loadedAsset != nil {
            let item = NSMenuItem(title: String(localized: "Copy Image"), action: #selector(copyImage(_:)), keyEquivalent: "")
            item.target = self
            items.append(item)
        }
        guard !items.isEmpty else { return ancestorMenu }

        let menu = (ancestorMenu?.copy() as? NSMenu) ?? NSMenu()
        if !menu.items.isEmpty {
            menu.insertItem(.separator(), at: 0)
        }
        for item in items.reversed() {
            menu.insertItem(item, at: 0)
        }
        return menu
    }

    @objc private func copyImage(_ sender: NSMenuItem) {
        copyImage()
    }
    #else
    private func commonInit() {
        clipsToBounds = true
        layer.cornerRadius = MarkdownImageMetrics.cornerRadius
        layer.cornerCurve = .continuous
        layer.contentsGravity = .resizeAspectFill
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap)))
        addInteraction(UIContextMenuInteraction(delegate: self))
        let drag = UIDragInteraction(delegate: self)
        // Off by default on iPhone.
        drag.isEnabled = true
        addInteraction(drag)
        updateFill()
        updateAccessibility()
    }

    private func updateFill() {
        if let loadedAsset {
            layer.contents = loadedAsset.cgImage
            backgroundColor = nil
        } else {
            layer.contents = nil
            backgroundColor = fillColor
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutFailureViews()
    }

    @objc private func handleTap() {
        performTap()
    }

    override func accessibilityActivate() -> Bool {
        guard isTappable else { return false }
        performTap()
        return true
    }
    #endif
}

#if !os(macOS)
extension MarkdownImageView: UIDragInteractionDelegate {
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard let loadedAsset else { return [] }
        let provider = NSItemProvider()
        let file = dragFile?()
        if let file {
            provider.suggestedName = (file.name as NSString).deletingPathExtension
            provider.registerFileRepresentation(for: file.contentType) { completionHandler in
                // UIKit calls it once, from any thread.
                nonisolated(unsafe) let completion = completionHandler
                let progress = Progress(totalUnitCount: 1)
                let task = Task {
                    do {
                        let url = try await file.writeToTemporaryFolder()
                        completion(url, false, nil)
                        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    } catch {
                        completion(nil, false, error)
                    }
                    progress.completedUnitCount = 1
                }
                progress.cancellationHandler = { task.cancel() }
                return progress
            }
        }
        // The image as shown, for apps that take images rather than files. A
        // video's picture isn't the video, so it isn't offered in its place.
        if file == nil || file?.contentType.conforms(to: .image) == true {
            provider.registerObject(loadedAsset.platformImage, visibility: .all)
        }
        return [UIDragItem(itemProvider: provider)]
    }

    func dragInteraction(_ interaction: UIDragInteraction, previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
        let parameters = UIDragPreviewParameters()
        parameters.visiblePath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius)
        return UITargetedDragPreview(view: self, parameters: parameters)
    }
}

extension MarkdownImageView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        var elements: [UIMenuElement] = menuActions?().map { $0.uiAction() } ?? []
        if loadedAsset != nil {
            elements.append(UIAction(title: String(localized: "Copy Image"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copyImage()
            })
        }
        guard !elements.isEmpty else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: elements) })
    }
}
#endif

#if os(macOS)
extension MarkdownImageView: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}

/// Promises the file, written once an app takes it, and offers the image as
/// shown to apps that take image data.
private final class MarkdownFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    let file: MarkdownImageFile
    var image: NSImage?

    init(file: MarkdownImageFile) {
        self.file = file
        super.init()
        fileType = file.contentType.identifier
        delegate = self
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + (image == nil ? [] : [.tiff])
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .tiff ? image?.tiffRepresentation : super.pasteboardPropertyList(forType: type)
    }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        file.name.isEmpty ? "Image" : file.name
    }

    func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let write = file.write
        // AppKit calls it once, from any thread.
        nonisolated(unsafe) let completion = completionHandler
        Task {
            do {
                try await write(url)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }
}

private typealias PlatformImageView = NSImageView
private typealias PlatformLabel = NSTextField

private extension NSTextField {
    var text: String {
        get { stringValue }
        set { stringValue = newValue }
    }
}
#else
private typealias PlatformImageView = UIImageView
private typealias PlatformLabel = UILabel
#endif
