#if os(macOS)
import AppKit
import Testing
@testable import SwiftMarkdownView

@MainActor
struct MarkdownScrollTests {
    @Test
    func resizingDoesNotRevealTheInsertionPoint() {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 3000))
        scroll.documentView = document
        let text = MarkdownPlainTextView()
        text.isEditable = false
        text.setFrameOrigin(NSPoint(x: 0, y: 2000))
        document.addSubview(text)
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: 500))
        let before = clip.bounds.origin
        let insertionPoint = NSRect(x: 0, y: 0, width: 1, height: 12)

        // Reproduce AppKit's reveal request during layout, after a nested resize.
        text.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: text, queue: nil
        ) { _ in
            MainActor.assumeIsolated {
                guard text.frame.width == 380 else { return }
                text.setFrameSize(NSSize(width: 379, height: 44))
                #expect(!text.scrollToVisible(insertionPoint))
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        text.setFrameSize(NSSize(width: 380, height: 44))
        #expect(text.frame.width == 379)
        #expect(clip.bounds.origin == before)
        #expect(text.scrollToVisible(insertionPoint))
        #expect(clip.bounds.origin != before)
    }
}
#endif
