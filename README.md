# SwiftMarkdownView

A fast, native SwiftUI view for rendering Markdown on macOS and iOS, built on TextKit with syntax-highlighted code blocks, tables, images, blockquotes, lists, and headings.

## Features

- Native rendering via `NSTextView` / `UITextView` (no `WKWebView`, no HTML).
- Syntax highlighting for ~50 languages, themed light/dark via [Highlightr](https://github.com/raspu/Highlightr).
- Tables (`NSTextTable` on macOS; tab-stop layout with row shading on iOS), with proportional column widths and inline-markdown cells.
- Images: a line made only of an image, on its own or right after a line of text, shows it as a rounded block, fitted to the width (never scaled past its natural size, very tall ones capped); images written back to back show as a grid of thumbnails. Images are loaded asynchronously through a pluggable loader with an in-memory cache. Tap/click handling, Copy Image in the context menu, and alt text for accessibility.
- Blockquotes with depth bars, thematic breaks, ordered/unordered nested lists, headings (H1–H6), inline code, bold, italic.
- Per-code-block copy button (hover on macOS, always visible on iOS).
- Built for streaming: text that keeps growing (an LLM appending tokens) is formatted as fast as it renders, re-rendering and re-laying out only the blocks that changed, and text selection survives updates.
- LRU render cache.
- Theme-aware: swaps Highlightr theme on light/dark transitions.
- Configurable font size, code-block background, and Highlightr themes via SwiftUI view modifiers.

## Requirements

- iOS 26+ / macOS 26+
- Swift 6.2+
- Xcode 26+

## Installation

Add the package via Swift Package Manager:

```swift
dependencies: [
    .package(url: "https://github.com/SilverMarcs/SwiftMarkdownView", from: "1.0.0")
]
```

Then add `"SwiftMarkdownView"` to your target's dependencies.

## Usage

```swift
import SwiftUI
import SwiftMarkdownView

struct ContentView: View {
    let markdown: String

    var body: some View {
        SwiftMarkdownView(markdown) { height in
            // optional: receive the measured content height
        }
        .markdownFontSize(17)
        .markdownCodeBlockBackground(Color(.quaternarySystemFill))
        .markdownCodeTheme(light: "atom-one-light", dark: "atom-one-dark")
        .markdownImageLoader(id: hostID) { source in
            // Return the image's bytes, or nil to show its alt text.
            try? await imageData(at: source)
        }
        .onMarkdownImageTap { tap in
            // Open or preview tap.image, paging through tap.images.
        }
    }
}
```

## Modifiers

| Modifier | Description |
|---|---|
| `.markdownFontSize(_ size: CGFloat)` | Body font size. Code font derives from this (one point smaller, monospaced). |
| `.markdownCodeBlockBackground(_ color: Color)` | Fill drawn behind fenced code blocks and table cells. |
| `.markdownCodeTheme(light: String, dark: String)` | Highlightr theme names. Resolves against the current appearance and swaps automatically on dark/light transitions. Browse names at the [highlight.js styles directory](https://github.com/highlightjs/highlight.js/tree/main/src/styles). |
| `.markdownImageLoader(id: some Hashable & Sendable, placeholderSize: (@Sendable (MarkdownImage) -> CGSize?)? = nil, _ loader: @Sendable (String) async -> Data?)` | Loads an embedded image's bytes from its source as written (`/tmp/shot.png`, `https://…`). Return `nil` to show the alt text. Decoded images are cached by `id` and source. `placeholderSize` gives sizes known before loading. See [Images](#images). |
| `.onMarkdownImageTap(_ action: @MainActor (MarkdownImageTap) -> Void)` | Called when an image is tapped or clicked, with its gallery's `images`, the tapped one's `index` (a lone image is a gallery of one) and the `sourceView` showing it. |
| `.markdownActions(_ actions: @MainActor (MarkdownMenuTarget) -> [MarkdownAction])` | Your own items in the menus of links, images and selected text. See [Menus](#menus). |
| `.markdownImageDrag(_ file: @MainActor (MarkdownImage) -> MarkdownImageFile?)` | The file an image gives another app it's dragged to, such as its original or the video it stands for, written once that app takes it. Without it, or for nil, images drag as shown. |
| `.markdownSelectionPopover()` | macOS: shows Copy and the selection's actions in a popover after selecting text. |

The constructor's optional `onHeightChange` closure receives the measured rendered height, useful for sizing a parent container around the view.

## Images

A line made only of an image renders it as a block, with or without a blank line after the text above it:

```markdown
Here's the result:
![After](</Users/me/Screen Shot.png> "Optional title")
```

Images written back to back (on one line, on consecutive lines, or in
paragraphs with only blank lines between them) render as a gallery: a grid of
square thumbnails, up to three across (two by two for four), each at most
160 pt, cropped to fill. A gallery's size doesn't depend on its images, so it
never moves as they load. Tapping a thumbnail reports the whole gallery, so an
image viewer can page through it:

```markdown
![Before](/tmp/before.png)
![After](/tmp/after.png)
```

Images inside a sentence keep showing their alt text. Destinations can be
plain, in angle brackets (for paths with spaces, with `\<` and `\>` escapes),
http(s), or data URLs, with an optional title. A path with spaces also works
without angle brackets when the image ends its line, as in
`![Shot](/Users/me/Screen Shots/a.png)`; a title written after such a path
would read as part of it.

Each image fits the available width without being scaled past its natural size
(pixels at the screen scale), is capped at 520 pt tall, and has rounded
corners. A placeholder holds its place while it loads, and if it can't load, a
compact row shows a photo symbol with the alt text (or the file name).

Images load after the text renders, through the loader you set with
`markdownImageLoader(id:_:)`. Without one, http, https and data URLs are fetched
with `URLSession` and any other source shows its alt text. Decoded images
(GIFs show their first frame) are kept in an in-memory cache keyed by the
loader's `id` and the source, shared by every Markdown view, so re-renders,
streaming updates and scrolling back don't reload them, and their sizes are
remembered so a reloaded image doesn't shift the layout. Give each place sources
resolve against its own `id`, such as one per host or conversation, since the
same path there can be a different file. A new loader closure with the same `id`
doesn't reload anything. Loads stop when a view leaves the window, and failed
images are retried when shown again after 30 seconds.

When you know an image's size before it loads, such as one you draw at a fixed
size or one whose title gives it, return it in pixels from the loader's
`placeholderSize` so it takes its place at once instead of a placeholder that
resizes. A tap's `sourceView` is the view showing the tapped image, to zoom from
or to show something in its place, such as a video playing.

```swift
SwiftMarkdownView(message.text)
    .markdownImageLoader(id: message.hostID) { source in
        await host.fileData(atPath: source)
    }
    .onMarkdownImageTap { tap in
        preview(tap.images.map(\.source), startingAt: tap.index)
    }
```

Selecting across an image copies it as Markdown (`![alt](source)`); the image's
context menu has **Copy Image**.

## Menus

Built in: **Copy Link** for a link (macOS), **Copy Image** for an image, and
the platform's text menu for a selection. Any context-menu items supplied by
an ancestor view remain available on macOS.

Add your own with one modifier, called as a menu opens with what it's for:

| Target | Where its actions show |
|---|---|
| `.link(String)` | A link's context menu on macOS, ahead of Copy Link. The destination is as written: a URL or a path. |
| `.image(MarkdownImage)` | An image's context menu, ahead of Copy Image. |
| `.selection(String)` | After Copy in the selection's menu on iOS, and in the context menu and selection popover on macOS. The selection is cleared before the action runs. |

```swift
SwiftMarkdownView(text)
    .markdownActions { target in
        switch target {
        case .link(let link):
            guard let url = URL(string: link) else { return [] }
            return [MarkdownAction("Open in Default Browser", systemImage: "safari") {
                NSWorkspace.shared.open(url)
            }]
        case .selection(let text):
            return [MarkdownAction("Quote", systemImage: "quote.opening") { quote(text) }]
        case .image:
            return []
        }
    }
```

Apply it more than once to offer more; each target's actions are listed in
the order the modifiers are written. Since it runs as the menu opens, an action
can depend on the app's state at that moment; return none to leave it out.

## Links

Markdown links use SwiftUI's environment `openURL` action. By default, macOS opens
the destination with the system handler. Override the action on the view or an
ancestor to handle links in your app:

```swift
SwiftMarkdownView("[Read more](https://example.com)")
    .environment(\.openURL, OpenURLAction { url in
        // Handle selected destinations here and return .handled.
        return .systemAction
    })
```

## Streaming

Streaming needs no setup: pass the text as it grows.

- Renders run off the main thread, one at a time per view, with no delay. Text that arrives during a render waits for it; the finished render is shown, then the latest text renders next. Until a render lands, the view keeps showing the last formatted text, never raw Markdown.
- Rendered blocks (paragraphs, headings, lists, quotes, tables, code blocks) are cached by their source, so only the block still being written renders again.
- The text view replaces only the text after the blocks a new render shares with the one on screen, so TextKit keeps the layout of everything above it.

## Long lists on macOS

Each view draws its text into tiles covering only its visible part, so scrolling past long replies doesn't redraw them. Views of rows that scroll out of a lazy stack are kept for a while and reused when the same text comes back.

To also spare the main thread the first time a row appears, prefetch the texts it's likely to show. They're laid out off the main thread in the style and at the width of the visible views showing any of them:

```swift
LazyVStack {
    ForEach(messages) { MessageRow(message: $0) }
}
.markdownPrefetch(finishedReplies.reversed()) // most likely to be shown first
```

Leave out text that's still changing, such as a streaming reply. Texts with images aren't prepared ahead of time. `markdownPrefetch` has no effect on iOS.

## Limitations

- Custom SwiftUI `openURL` handling is currently supported on macOS only.
- Images inside a sentence, or on an indented or `>` line in a list or blockquote, show their alt text; only lines made only of images render images, and an unindented one ends the list or quote above it. Reference-style images (`![alt][ref]`) aren't supported.
- Animated images show their first frame. SVG and PDF images aren't decoded.
- No math / LaTeX.
- No footnotes or task lists.
- iOS table rendering uses a tab-stop fallback (no cell borders, since `NSTextTable` isn't rendered by TextKit on UIKit). Headers and alternate rows are still shaded.

## License

MIT. See [LICENSE](LICENSE).
