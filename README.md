# SwiftMarkdownView

A fast, native SwiftUI view for rendering Markdown on macOS and iOS, built on TextKit with syntax-highlighted code blocks, tables, photos, videos, audio, blockquotes, lists, and headings.

## Features

- Native rendering via `NSTextView` / `UITextView` (no `WKWebView`, no HTML).
- Syntax highlighting for ~50 languages, themed light/dark via [Highlightr](https://github.com/raspu/Highlightr).
- Tables (`NSTextTable` on macOS; tab-stop layout with row shading on iOS), with proportional column widths and inline-markdown cells.
- Photos, videos, audio and PDFs, shown by [SwiftMediaViewer](https://github.com/SilverMarcs/SwiftMediaViewer): a line made only of `![alt](source)` shows what it points to, and ones written back to back show together in a grid or in a layout of your own. Photos and videos open in one viewer, in any mix: it zooms out of the one tapped, swipes through the rest, and zooms back to the one it's on. Recordings play in place. PDFs open in Quick Look. Put embeds in their own table cells to compare media side by side. Mixed prose and image cells keep their inline text.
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
    .package(url: "https://github.com/SilverMarcs/SwiftMarkdownView", from: "2.0.0")
]
```

Then add `"SwiftMarkdownView"` to your target's dependencies.

## Usage

```swift
import SwiftUI
import SwiftMarkdownView
import SwiftMediaViewer

struct ContentView: View {
    let markdown: String
    let folder: URL

    var body: some View {
        SwiftMarkdownView(markdown) { height in
            // optional: receive the measured content height
        }
        .markdownFontSize(17)
        .markdownCodeBlockBackground(Color(.quaternarySystemFill))
        .markdownCodeTheme(light: "atom-one-light", dark: "atom-one-dark")
        .markdownMedia { image in
            // The photo, video or recording it stands for, or nil to show its alt text.
            SMVMedia(folder.appending(path: image.source), title: image.label)
        }
        .markdownMediaLayout(.grid(columns: 2))
    }
}
```

## Modifiers

| Modifier | Description |
|---|---|
| `.markdownFontSize(_ size: CGFloat)` | Body font size. Code font derives from this (one point smaller, monospaced). |
| `.markdownCodeBlockBackground(_ color: Color)` | Fill drawn behind fenced code blocks and table cells. |
| `.markdownCodeTheme(light: String, dark: String)` | Highlightr theme names. Resolves against the current appearance and swaps automatically on dark/light transitions. Browse names at the [highlight.js styles directory](https://github.com/highlightjs/highlight.js/tree/main/src/styles). |
| `.markdownMedia(id:targetSize:_ resolve: (MarkdownImage) -> SMVMedia?)` | Says what the images in a document are, from their source as written (`/tmp/shot.png`, `https://…`). Return `nil` to show the alt text. See [Photos, videos and audio](#photos-videos-and-audio). |
| `.markdownMediaLayout(_ layout: some MarkdownMediaLayout)` | How the ones written back to back are arranged: `.grid` (the default) or your own. See [Layouts](#layouts). |
| `.markdownActions(_ actions: @MainActor (MarkdownMenuTarget) -> [MarkdownAction])` | Your own items in the menus of links, images and selected text. See [Menus](#menus). |
| `.markdownSelectionPopover()` | macOS: shows Copy and the selection's actions in a popover after selecting text. |

The constructor's optional `onHeightChange` closure receives the measured rendered height, useful for sizing a parent container around the view.

## Photos, videos and audio

A line made only of an image renders as a block, with or without a blank line
after the text above it. Its source can also be a video or a recording:

```markdown
Here's the result:
![After](</Users/me/Screen Shot.png> "Optional title")
```

Ones written back to back (on one line, on consecutive lines, or in paragraphs
with only blank lines between them) show together, in any mix:

```markdown
![Before](/tmp/before.png)
![The change](/tmp/demo.mp4)
![After](/tmp/after.png)
```

Images inside a sentence keep showing their alt text. Destinations can be
plain, in angle brackets (for paths with spaces, with `\<` and `\>` escapes),
http(s), or data URLs, with an optional title. A path with spaces also works
without angle brackets when the image ends its line, as in
`![Shot](/Users/me/Screen Shots/a.png)`; a title written after such a path
would read as part of it.

### Where they come from

http, https and data URLs work as they are. For anything else, return an
`SMVMedia` from `markdownMedia`:

```swift
SwiftMarkdownView(message.text)
    .markdownMedia(id: message.hostID) { image in
        SMVMedia(host.url(forPath: image.source), title: image.label)
    }
```

- The URL's file extension tells a photo, video and recording apart. Pass
  `kind:` when it has none.
- Pass `pixelSize:` when you know it, so nothing moves as it loads.
- For files only your app can read, use URLs in a scheme of your own, registered
  once with `SMVImageSources` (pictures) and `SMVStreamSources` (videos and
  recordings).
- The URL is what's cached, so the same path in two places needs two URLs.
- Views ask again when `id` changes, not when the closure does.

What can't load shows its alt text, or the file name, on a compact row, and is
tried again when shown after 30 seconds. Selecting across one copies it as
Markdown (`![alt](source)`).

### The viewer

Every photo and video in a document opens in the same viewer. To page through
several documents, or to mix in media of your own, put them in one gallery:

```swift
SMVGallery {
    ForEach(message.parts) { part in
        SwiftMarkdownView(part.text)
    }
    SMVMediaTile(attachment)
}
```

On the Mac, a video that has its gallery to itself plays in place. See
[SwiftMediaViewer](https://github.com/SilverMarcs/SwiftMediaViewer) for
remembering where videos were left (`smvPlaybackPositions`) and knowing when the
viewer is open (`onSMVViewerPresentation`).

### Layouts

The default is `.grid`: square thumbnails, up to three across (two by two for
four), each at most 160 pt. They don't move as they load. A recording has a row
of its own, and a photo or video with no others beside it shows uncropped:
fitted to the width, never past its natural size, and at most 520 pt tall.
Change any of that with `.grid(columns:maxSide:spacing:maxHeight:)`.

For anything else, return a frame for each item:

```swift
/// One above another, each uncropped.
struct Stack: MarkdownMediaLayout {
    func frames(for items: [MarkdownMediaLayoutItem], width: CGFloat) -> [CGRect] {
        var y: CGFloat = 0
        return items.map { item in
            let frame = CGRect(origin: CGPoint(x: 0, y: y), size: item.size(fitting: CGSize(width: width, height: 520)))
            y = frame.maxY + 8
            return frame
        }
    }
}

SwiftMarkdownView(text).markdownMediaLayout(Stack())
```

Photos and videos fill their frames, cropped. An item's `size(fitting:)` is the
size that shows it whole, or that a recording's player needs. To change only some
cases, call `MarkdownMediaGrid().frames(for:width:)` for the rest.

## Menus

Built in: **Copy Link** for a link (macOS), **Copy Image** for an image, and
the platform's text menu for a selection. Any context-menu items supplied by
an ancestor view remain available on macOS.

Add your own with one modifier, called as a menu opens with what it's for:

| Target | Where its actions show |
|---|---|
| `.link(String)` | A link's context menu on macOS, ahead of Copy Link. The destination is as written: a URL or a path. |
| `.image(MarkdownImage)` | The context menu of an image, video or recording, ahead of Copy Image. |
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

Leave out text that's still changing, such as a streaming reply. `markdownPrefetch` has no effect on iOS.

## Limitations

- Custom SwiftUI `openURL` handling is currently supported on macOS only.
- Images inside a sentence, or on an indented or `>` line in a list or blockquote, show their alt text; only lines made only of images show them, and an unindented one ends the list or quote above it. Reference-style images (`![alt][ref]`) aren't supported.
- Animated images show their first frame. SVG and PDF images aren't decoded.
- No math / LaTeX.
- No footnotes or task lists.
- iOS table rendering uses a tab-stop fallback (no cell borders, since `NSTextTable` isn't rendered by TextKit on UIKit). Headers and alternate rows are still shaded.

## License

MIT. See [LICENSE](LICENSE).

## Moving from 1.x

| 1.x | 2.0 |
|---|---|
| `.markdownImageLoader(id:placeholderSize:_:)` | `.markdownMedia(id:_:)` returning an `SMVMedia`, with `pixelSize:` for a size known ahead. Bytes only your app can read come from `SMVImageSources.register(scheme:_:)`. |
| `.onMarkdownImageTap(_:)` | Not needed: the viewer opens itself. |
| `.markdownImageDrag(_:)` | Not needed: photos, videos and recordings drag as their originals. |
| `MarkdownImageMetrics` | `.markdownMediaLayout(_:)` |
| `MarkdownImageBlock.image`, `.gallery` | `MarkdownImageBlock.images`: one block for all those written back to back. |

Views with only web images, and no image modifiers, need no changes.
