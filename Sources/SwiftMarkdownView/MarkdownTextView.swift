import Foundation

#if os(macOS)
import AppKit
#else
import UIKit
import UniformTypeIdentifiers
#endif

#if os(macOS)

final class MarkdownPlainTextView: NSTextView, NSTextViewDelegate {
    var onOpenURL: ((URL) -> Void)?

    let markdownTextStorage: NSTextStorage
    let markdownLayoutManager: MarkdownLayoutManager
    let markdownTextContainer: NSTextContainer
    private lazy var tiles = MarkdownTextTiles(view: self)

    /// Creates a text view, adopting `prepared` text that's already laid out
    /// at the view's width if there is some.
    init(prepared: MarkdownPreparedText? = nil) {
        if let prepared {
            markdownTextStorage = prepared.storage
            markdownLayoutManager = prepared.layoutManager
            markdownTextContainer = prepared.container
        } else {
            let storage = NSTextStorage()
            let layoutManager = MarkdownLayoutManager()
            let container = NSTextContainer()
            layoutManager.delegate = layoutManager
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            markdownTextStorage = storage
            markdownLayoutManager = layoutManager
            markdownTextContainer = container
        }
        super.init(frame: CGRect(origin: .zero, size: prepared?.size ?? .zero), textContainer: markdownTextContainer)
        delegate = self
        if let prepared {
            displayedSegments = prepared.document.segments
            fittedTableWidth = prepared.size.width
            fittedTableIDs = prepared.fittedTableIDs
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Drawing

    // The text draws into tiles (see MarkdownTextTiles), not the view's layer.
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        tiles.update()
    }

    override var needsDisplay: Bool {
        get { super.needsDisplay }
        set {
            super.needsDisplay = newValue
            if newValue { tiles.invalidateAll() }
        }
    }

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        tiles.invalidate(invalidRect)
    }

    // NSTextView marks selection and text changes dirty through this one.
    override func setNeedsDisplay(_ invalidRect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(invalidRect, avoidAdditionalLayout: flag)
        tiles.invalidate(invalidRect)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        closeSelectionPopover()
        tiles.viewDidMoveToWindow()
    }

    // NSTextView tries to reveal the insertion point when resized. This
    // read-only view is measured inside a scrolling document, where doing
    // so would scroll the entire document as new text comes into view.
    private var resizing = false

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        guard !resizing else { return false }
        return super.scrollToVisible(rect)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let wasResizing = resizing
        resizing = true
        super.setFrameSize(newSize)
        resizing = wasResizing
        tiles.update()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        tiles.scaleDidChange()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tiles.invalidateAll()
    }

    /// Draws `rect` of the text into a tile's context, which is already in
    /// the view's coordinates.
    func drawTile(_ rect: NSRect, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            super.draw(rect)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        closeSelectionPopover()
        let point = convert(event.locationInWindow, from: nil)
        let link = link(at: point)
        let menu = super.menu(for: event) ?? NSMenu()
        menu.allowsContextMenuPlugIns = false

        var linkItems: [NSMenuItem] = []
        if let link {
            linkItems = actions(.link(link)).map { $0.menuItem() }
            let action = #selector(copyLink(_:))
            let item = menu.items.first { $0.action == action }
                ?? NSMenuItem(title: String(localized: "Copy Link"), action: action, keyEquivalent: "")
            if item.menu === menu { menu.removeItem(item) }
            // Preserve the Markdown destination, including workspace-relative paths.
            item.target = self
            item.representedObject = link
            linkItems.append(item)
        }

        var selectionItems: [NSMenuItem] = []
        let selection = selectedRange()
        if selection.length > 0 {
            let action = #selector(copy(_:))
            let item = menu.items.first { $0.action == action }
                ?? NSMenuItem(title: String(localized: "Copy"), action: action, keyEquivalent: "")
            if item.menu === menu { menu.removeItem(item) }
            item.target = self
            selectionItems.append(item)

            selectionItems += selectionActions(for: selection).map { $0.menuItem() }
        }

        // The link's items, then the selection's, each group set apart.
        for group in [selectionItems, linkItems] where !group.isEmpty {
            if menu.items.first?.isSeparatorItem == false {
                menu.insertItem(.separator(), at: 0)
            }
            for item in group.reversed() {
                menu.insertItem(item, at: 0)
            }
        }

        if let ancestorMenu = markdownAncestorMenu(from: self)?.copy() as? NSMenu, !ancestorMenu.items.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for item in ancestorMenu.items {
                ancestorMenu.removeItem(item)
                menu.addItem(item)
            }
        }
        return menu.items.isEmpty ? nil : menu
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyLink(_:)) {
            // This copies the clicked link, even without a text selection.
            return menuItem.representedObject is String
        }
        return super.validateMenuItem(menuItem)
    }

    // MARK: - Actions

    /// What the menus and the selection popover offer.
    var actions: MarkdownActions = .none

    var showsSelectionPopover = false {
        didSet {
            if showsSelectionPopover {
                MarkdownSelectionPanel.prepare()
            } else {
                closeSelectionPopover()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        closeSelectionPopover()
        let previous = selectedRange()
        super.mouseDown(with: event)
        // AppKit tracks the drag inside mouseDown and returns after selection.
        guard !event.modifierFlags.contains(.control),
              selectedRange() != previous || event.clickCount > 1 else { return }
        showSelectionPopover()
    }

    override func keyDown(with event: NSEvent) {
        let previous = selectedRange()
        super.keyDown(with: event)
        if selectedRange() != previous { showSelectionPopover() }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { closeSelectionPopover() }
        return resigned
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        closeSelectionPopover()
    }

    private func showSelectionPopover() {
        let selection = selectedRange()
        guard showsSelectionPopover, selection.length > 0, window?.firstResponder === self,
              let anchor = selectionAnchor(for: selection) else { return }
        MarkdownSelectionPanel.show(selectionActions(for: selection), relativeTo: anchor, in: self)
    }

    private func selectionAnchor(for selection: NSRange) -> NSRect? {
        let glyphs = markdownLayoutManager.glyphRange(forCharacterRange: selection, actualCharacterRange: nil)
        let visible = visibleRect
        let origin = textContainerOrigin
        var anchor: NSRect?
        markdownLayoutManager.enumerateEnclosingRects(
            forGlyphRange: glyphs,
            withinSelectedGlyphRange: glyphs,
            in: markdownTextContainer
        ) { rect, stop in
            let visibleSelection = rect.offsetBy(dx: origin.x, dy: origin.y).intersection(visible)
            guard !visibleSelection.isEmpty else { return }
            anchor = visibleSelection
            stop.pointee = true
        }
        return anchor
    }

    private func closeSelectionPopover() {
        MarkdownSelectionPanel.dismiss(for: self)
    }

    /// The selection's actions, each clearing it before it runs.
    private func selectionActions(for selection: NSRange) -> [MarkdownAction] {
        actions(.selection(selectedPlainText(in: selection))).map { action in
            MarkdownAction(action.title, systemImage: action.systemImage) { [weak self] in
                self?.setSelectedRange(NSRange(location: selection.location, length: 0))
                action.perform()
            }
        }
    }

    /// The selection as Copy puts it on the pasteboard as plain text.
    private func selectedPlainText(in selection: NSRange) -> String {
        MarkdownCopyPayload.build(
            from: markdownTextStorage,
            tableBlocks: markdownLayoutManager.tableBlocks,
            imageBlocks: markdownLayoutManager.imageBlocks,
            selection: selection
        )?.plainText ?? (markdownTextStorage.string as NSString).substring(with: selection)
    }

    private func link(at point: NSPoint) -> String? {
        let textPoint = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        markdownLayoutManager.ensureLayout(for: markdownTextContainer)
        let glyphIndex = markdownLayoutManager.glyphIndex(
            for: textPoint,
            in: markdownTextContainer,
            fractionOfDistanceThroughGlyph: nil
        )
        guard glyphIndex < markdownLayoutManager.numberOfGlyphs,
              markdownLayoutManager.boundingRect(
                forGlyphRange: NSRange(location: glyphIndex, length: 1),
                in: markdownTextContainer
              ).contains(textPoint) else { return nil }

        let index = markdownLayoutManager.characterIndexForGlyph(at: glyphIndex)
        guard index < markdownTextStorage.length else { return nil }
        let value = markdownTextStorage.attribute(.link, at: index, effectiveRange: nil)
        return (value as? URL)?.absoluteString ?? (value as? String)
    }

    @objc private func copyLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link, forType: .string)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        guard let onOpenURL else { return false }
        let url = (link as? URL) ?? (link as? String).flatMap { URL(string: $0) }
        guard let url else { return false }
        onOpenURL(url)
        return true
    }

    override func copy(_ sender: Any?) {
        closeSelectionPopover()
        let selection = selectedRange()
        guard selection.length > 0 else { return }

        guard let payload = MarkdownCopyPayload.build(
            from: markdownTextStorage,
            tableBlocks: markdownLayoutManager.tableBlocks,
            imageBlocks: markdownLayoutManager.imageBlocks,
            selection: selection
        ) else {
            super.copy(sender)
            return
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(payload.plainText, forType: .string)
        if let htmlData = payload.html.data(using: .utf8) {
            pasteboard.setData(htmlData, forType: .html)
        }
    }

    private var displayedSegments: [MarkdownSegmentSpan] = []

    func update(document: MarkdownRenderedDocument) {
        let preservedSelection = selectedRange()
        markdownLayoutManager.codeBlocks = document.codeBlocks
        markdownLayoutManager.quoteBlocks = document.quoteBlocks
        markdownLayoutManager.tableBlocks = document.tableBlocks
        markdownLayoutManager.imageBlocks = document.imageBlocks
        markdownLayoutManager.hasThematicBreaks = document.hasThematicBreaks
        let changedFrom = markdownTextStorage.replaceChangedText(
            with: document,
            displayedSegments: displayedSegments
        )
        displayedSegments = document.segments
        // Tables before the change keep their cell blocks and fitted widths.
        copyTableBlocks(from: changedFrom)
        fittedTableIDs.formIntersection(document.tableBlocks.filter { NSMaxRange($0.range) <= changedFrom }.map(\.id))
        restoreSelectionIfNeeded(preservedSelection)
    }

    private func restoreSelectionIfNeeded(_ previous: NSRange) {
        guard previous.length > 0 else { return }
        let length = markdownTextStorage.length
        let location = min(previous.location, length)
        let maxLength = max(0, length - location)
        let clamped = NSRange(location: location, length: min(previous.length, maxLength))
        guard clamped.length > 0 else { return }
        setSelectedRange(clamped)
    }

    // MARK: - Tables

    private var fittedTableWidth: CGFloat?
    /// The tables whose columns fit `fittedTableWidth`.
    private var fittedTableIDs: Set<Int> = []

    /// Sizes each table's columns to fill `width`, since `NSTextTable` can't
    /// size columns to their content itself.
    func fitTables(to width: CGFloat) {
        if width != fittedTableWidth {
            fittedTableWidth = width
            fittedTableIDs = []
        }

        for table in markdownLayoutManager.tableBlocks where !table.columnWidthLimits.isEmpty && !fittedTableIDs.contains(table.id) {
            fittedTableIDs.insert(table.id)
            let range = markdownTextStorage.fitColumns(of: table, to: width)
            markdownLayoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
    }

    /// Gives this view its own cell blocks, so fitting them to its width
    /// doesn't resize the same cached document shown in another view.
    private func copyTableBlocks(from location: Int) {
        markdownTextStorage.copyCellBlocks(of: markdownLayoutManager.tableBlocks.filter { NSMaxRange($0.range) > location })
    }

    func codeBlockFrames() -> [(codeBlock: MarkdownCodeBlock, frame: CGRect)] {
        markdownLayoutManager.codeBlockFrames(in: markdownTextContainer)
    }

    func imageBlockFrames() -> [(imageBlock: MarkdownImageBlock, frame: CGRect)] {
        markdownLayoutManager.imageBlockFrames(in: markdownTextContainer)
    }
}

public func markdownAncestorMenu(from view: NSView) -> NSMenu? {
    var currentView = unsafe view.superview

    while let candidate = currentView {
        if let menu = candidate.menu {
            return menu
        }

        currentView = unsafe candidate.superview
    }

    return nil
}

#else

final class MarkdownPlainTextView: UITextView, UITextViewDelegate {
    let markdownTextStorage = NSTextStorage()
    let markdownLayoutManager = MarkdownLayoutManager()
    let markdownTextContainer = NSTextContainer()

    init() {
        markdownLayoutManager.delegate = markdownLayoutManager
        markdownLayoutManager.addTextContainer(markdownTextContainer)
        markdownTextStorage.addLayoutManager(markdownLayoutManager)
        super.init(frame: .zero, textContainer: markdownTextContainer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func copy(_ sender: Any?) {
        let selection = selectedRange
        guard selection.length > 0 else { return }

        guard let payload = MarkdownCopyPayload.build(
            from: markdownTextStorage,
            tableBlocks: markdownLayoutManager.tableBlocks,
            codeBlocks: markdownLayoutManager.codeBlocks,
            imageBlocks: markdownLayoutManager.imageBlocks,
            selection: selection
        ) else {
            super.copy(sender)
            return
        }

        let pasteboard = UIPasteboard.general
        let htmlType = UTType.html.identifier
        let plainType = UTType.utf8PlainText.identifier
        pasteboard.items = [[
            plainType: payload.plainText,
            htmlType: payload.html
        ]]
    }

    // MARK: - Actions

    /// What the selection's menu offers after Copy.
    var actions: MarkdownActions = .none

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard range.length > 0 else { return nil }
        let actions = actions(.selection(selectedPlainText(in: range))).map { action in
            MarkdownAction(action.title, systemImage: action.systemImage) { [weak self] in
                self?.selectedRange = NSRange(location: range.location, length: 0)
                action.perform()
            }.uiAction()
        }
        guard !actions.isEmpty else { return nil }
        var elements = suggestedActions
        let copyGroup = elements.firstIndex { ($0 as? UIMenu)?.identifier == .standardEdit }
        elements.insert(contentsOf: actions, at: copyGroup.map { $0 + 1 } ?? 0)
        return UIMenu(children: elements)
    }

    /// The selection as Copy puts it on the pasteboard as plain text.
    private func selectedPlainText(in selection: NSRange) -> String {
        MarkdownCopyPayload.build(
            from: markdownTextStorage,
            tableBlocks: markdownLayoutManager.tableBlocks,
            codeBlocks: markdownLayoutManager.codeBlocks,
            imageBlocks: markdownLayoutManager.imageBlocks,
            selection: selection
        )?.plainText ?? (markdownTextStorage.string as NSString).substring(with: selection)
    }

    private var displayedSegments: [MarkdownSegmentSpan] = []

    func update(document: MarkdownRenderedDocument) {
        let preservedSelection = selectedRange
        markdownLayoutManager.codeBlocks = document.codeBlocks
        markdownLayoutManager.quoteBlocks = document.quoteBlocks
        markdownLayoutManager.tableBlocks = document.tableBlocks
        markdownLayoutManager.imageBlocks = document.imageBlocks
        markdownLayoutManager.hasThematicBreaks = document.hasThematicBreaks
        markdownTextStorage.replaceChangedText(with: document, displayedSegments: displayedSegments)
        displayedSegments = document.segments
        restoreSelectionIfNeeded(preservedSelection)
    }

    private func restoreSelectionIfNeeded(_ previous: NSRange) {
        guard previous.length > 0 else { return }
        let length = markdownTextStorage.length
        let location = min(previous.location, length)
        let maxLength = max(0, length - location)
        let clamped = NSRange(location: location, length: min(previous.length, maxLength))
        guard clamped.length > 0 else { return }
        selectedRange = clamped
    }

    func codeBlockFrames() -> [(codeBlock: MarkdownCodeBlock, frame: CGRect)] {
        markdownLayoutManager.codeBlockFrames(in: markdownTextContainer)
    }

    func tableBlockFrames() -> [(tableBlock: MarkdownTableBlock, frame: CGRect)] {
        markdownLayoutManager.tableBlockFrames(in: markdownTextContainer)
    }

    func overlaidCodeBlockFrames() -> [(codeBlock: MarkdownCodeBlock, frame: CGRect)] {
        markdownLayoutManager.overlaidCodeBlockFrames(in: markdownTextContainer)
    }

    func imageBlockFrames() -> [(imageBlock: MarkdownImageBlock, frame: CGRect)] {
        markdownLayoutManager.imageBlockFrames(in: markdownTextContainer)
    }
}

#endif

// MARK: - Updating the text

extension NSTextStorage {
    #if os(macOS)
    /// Replaces the cell blocks of `tables` with copies, so resizing their
    /// columns doesn't resize the same blocks in another storage.
    func copyCellBlocks(of tables: [MarkdownTableBlock]) {
        let tables = tables.filter { !$0.columnWidthLimits.isEmpty }
        guard !tables.isEmpty else { return }

        var copies: [ObjectIdentifier: NSTextTableBlock] = [:]
        beginEditing()
        for table in tables {
            let range = NSIntersectionRange(table.range, fullRange)
            enumerateAttribute(.paragraphStyle, in: range) { value, styleRange, _ in
                guard let style = value as? NSParagraphStyle,
                      let block = style.textBlocks.first as? NSTextTableBlock,
                      let copy = copies[ObjectIdentifier(block)] ?? block.copy() as? NSTextTableBlock,
                      let copiedStyle = style.mutableCopy() as? NSMutableParagraphStyle else { return }
                copies[ObjectIdentifier(block)] = copy
                copiedStyle.textBlocks = [copy]
                addAttribute(.paragraphStyle, value: copiedStyle, range: styleRange)
            }
        }
        endEditing()
    }

    /// Sizes a table's columns to fill `width`, since `NSTextTable` can't
    /// size columns to their content itself. Returns the table's range.
    func fitColumns(of table: MarkdownTableBlock, to width: CGFloat) -> NSRange {
        let columnWidths = table.columnWidths(fitting: width)
        let range = NSIntersectionRange(table.range, fullRange)
        enumerateAttribute(.paragraphStyle, in: range) { value, _, _ in
            guard let block = (value as? NSParagraphStyle)?.textBlocks.first as? NSTextTableBlock,
                  columnWidths.indices.contains(block.startingColumn) else { return }
            // The content width includes the cell's half-point borders.
            block.setContentWidth(columnWidths[block.startingColumn] + 1, type: .absoluteValueType)
        }
        return range
    }
    #endif

    /// Shows `document`, replacing only the text after the segments it shares
    /// with the one shown, so the layout manager keeps the layout of the rest.
    /// Returns where the text changed.
    @discardableResult
    func replaceChangedText(with document: MarkdownRenderedDocument, displayedSegments: [MarkdownSegmentSpan]) -> Int {
        guard let start = MarkdownSegmentSpan.firstDifference(from: displayedSegments, to: document.segments),
              start <= length, start <= document.attributedString.length else {
            setAttributedString(document.attributedString)
            return 0
        }
        let newLength = document.attributedString.length - start
        guard length != start || newLength != 0 else { return start }
        beginEditing()
        replaceCharacters(
            in: NSRange(location: start, length: length - start),
            with: document.attributedString.attributedSubstring(from: NSRange(location: start, length: newLength))
        )
        endEditing()
        return start
    }
}

// MARK: - Shared copy payload builder

struct MarkdownCopyPayload {
    let plainText: String
    let html: String

    static func build(
        from storage: NSTextStorage,
        tableBlocks: [MarkdownTableBlock],
        codeBlocks: [MarkdownCodeBlock] = [],
        imageBlocks: [MarkdownImageBlock] = [],
        selection: NSRange
    ) -> MarkdownCopyPayload? {
        // Tables, overlaid code blocks and images are blank placeholder lines in
        // the text, so their source is substituted when they're in the selection.
        // One element type for every kind of block: arrays of closures whose
        // tuple results differ only in labels fail to convert at runtime.
        typealias Replacement = (range: NSRange, representations: () -> (plain: String, html: String))
        let tableReplacements = tableBlocks.map { table -> Replacement in
            (range: table.range, representations: {
                // macOS tables are real text, so a partial selection copies
                // just the selected cells; iOS overlays copy whole.
                #if os(macOS)
                if let cells = selectedTableCellRepresentations(in: storage, table: table, selection: selection) {
                    return cells
                }
                #endif
                return tablePasteboardRepresentations(from: table.content)
            })
        }
        let codeReplacements = codeBlocks.filter { $0.layout != nil }.map { code -> Replacement in
            (range: code.range, representations: { (plain: code.content, html: "<pre><code>\(htmlEscaped(code.content))</code></pre>") })
        }
        let imageReplacements = imageBlocks.flatMap { block in
            block.images.enumerated().map { offset, image -> Replacement in
                (range: NSRange(location: block.range.location + offset, length: 1), representations: { imagePasteboardRepresentations(of: image) })
            }
        }
        let intersectingBlocks = (tableReplacements + codeReplacements + imageReplacements).filter {
            NSIntersectionRange($0.range, selection).length > 0
        }.sorted { $0.range.location < $1.range.location }

        let hasThematicBreaks = selectionContainsThematicBreak(in: storage, range: selection)

        guard !intersectingBlocks.isEmpty || hasThematicBreaks else { return nil }

        let fullString = storage.string as NSString
        let selEnd = selection.location + selection.length
        var plainText = ""
        var html = ""
        var cursor = selection.location

        for block in intersectingBlocks {
            let tableStart = block.range.location
            let tableEnd = block.range.location + block.range.length

            if cursor < tableStart {
                let pre = fullString.substring(with: NSRange(location: cursor, length: min(tableStart, selEnd) - cursor))
                plainText += pre
                html += htmlEscaped(pre)
            }

            let (tablePlain, tableHTML) = block.representations()
            plainText += tablePlain
            html += tableHTML
            cursor = min(tableEnd, selEnd)
        }

        if cursor < selEnd {
            let post = fullString.substring(with: NSRange(location: cursor, length: selEnd - cursor))
            plainText += post
            html += htmlEscaped(post)
        }

        if hasThematicBreaks {
            plainText = replaceThematicBreakCharacters(
                in: plainText,
                storage: storage,
                selectionRange: selection
            )
        }

        return MarkdownCopyPayload(plainText: plainText, html: html)
    }

    private static func selectionContainsThematicBreak(
        in storage: NSTextStorage,
        range: NSRange
    ) -> Bool {
        var found = false
        storage.enumerateAttribute(.markdownThematicBreak, in: range) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    private static func replaceThematicBreakCharacters(
        in plainText: String,
        storage: NSTextStorage,
        selectionRange: NSRange
    ) -> String {
        var breakOffsets: [Int] = []
        storage.enumerateAttribute(.markdownThematicBreak, in: selectionRange) { value, range, _ in
            guard value != nil else { return }
            for i in 0..<range.length {
                breakOffsets.append(range.location + i - selectionRange.location)
            }
        }

        guard !breakOffsets.isEmpty else { return plainText }

        let breakSet = Set(breakOffsets)
        var result = ""
        var utf16Offset = 0
        for char in plainText {
            if breakSet.contains(utf16Offset) && char == "\u{200B}" {
                result += "---"
            } else {
                result += String(char)
            }
            utf16Offset += char.utf16.count
        }
        return result
    }

    private static func tablePasteboardRepresentations(from rawMarkdown: String) -> (plain: String, html: String) {
        let lines = rawMarkdown.components(separatedBy: .newlines)
        guard lines.count >= 2 else { return (rawMarkdown, htmlEscaped(rawMarkdown)) }

        let headers = MarkdownTableBlock.parseCells(from: lines[0])
        let bodyLines = lines.dropFirst(MarkdownTableBlock.isSeparatorLine(lines[1]) ? 2 : 1)
        let rows = bodyLines.map { MarkdownTableBlock.parseCells(from: $0) }

        var plain = headers.joined(separator: "\t")
        for row in rows {
            plain += "\n" + row.joined(separator: "\t")
        }

        var html = "<table><thead><tr>"
        for header in headers {
            html += "<th>\(htmlEscaped(header))</th>"
        }
        html += "</tr></thead><tbody>"
        for row in rows {
            html += "<tr>"
            for cell in row {
                html += "<td>\(htmlEscaped(cell))</td>"
            }
            html += "</tr>"
        }
        html += "</tbody></table>"

        return (plain, html)
    }

    #if os(macOS)
    /// The selected part of an `NSTextTable`, or `nil` when all of it is
    /// selected. Text within one cell copies as plain text; across cells as
    /// tab-separated rows and an HTML table of the selected cells.
    private static func selectedTableCellRepresentations(
        in storage: NSTextStorage,
        table: MarkdownTableBlock,
        selection: NSRange
    ) -> (plain: String, html: String)? {
        let tableRange = NSIntersectionRange(table.range, storage.fullRange)
        let range = NSIntersectionRange(tableRange, selection)
        // The last cell's newline needn't be selected for the whole table to be.
        guard range.location > tableRange.location || NSMaxRange(range) < NSMaxRange(tableRange) - 1 else { return nil }

        // Each cell is one paragraph, ending in a newline, whose block names its row.
        let string = storage.string as NSString
        var cells: [(row: Int, text: String)] = []
        var location = range.location
        while location < NSMaxRange(range) {
            let paragraph = string.lineRange(for: NSRange(location: location, length: 0))
            let text = NSRange(location: paragraph.location, length: max(paragraph.length - 1, 0))
            let style = storage.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            let row = (style?.textBlocks.first as? NSTextTableBlock)?.startingRow ?? 0
            cells.append((row, string.substring(with: NSIntersectionRange(text, range))))
            location = NSMaxRange(paragraph)
        }

        if cells.count == 1 { return (cells[0].text, htmlEscaped(cells[0].text)) }

        let rows = Dictionary(grouping: cells, by: \.row).sorted { $0.key < $1.key }.map(\.value)
        let plain = rows.map { $0.map(\.text).joined(separator: "\t") }.joined(separator: "\n")
        let html = "<table>" + rows.map { row in
            let tag = row[0].row == 0 ? "th" : "td"
            return "<tr>" + row.map { "<\(tag)>\(htmlEscaped($0.text))</\(tag)>" }.joined() + "</tr>"
        }.joined() + "</table>"
        return (plain, html)
    }
    #endif

    private static func imagePasteboardRepresentations(of image: MarkdownImage) -> (plain: String, html: String) {
        let needsBrackets = image.source.contains { $0.isWhitespace || $0 == "(" || $0 == ")" || $0 == "<" || $0 == ">" }
        let destination = needsBrackets
            ? "<" + image.source.replacing("<", with: "\\<").replacing(">", with: "\\>") + ">"
            : image.source
        let alt = image.altText.replacing("[", with: "\\[").replacing("]", with: "\\]")
        let html = "<img src=\"\(htmlEscaped(image.source))\" alt=\"\(htmlEscaped(image.altText))\">"
        return ("![\(alt)](\(destination))", html)
    }

    private static func htmlEscaped(_ string: String) -> String {
        string
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
