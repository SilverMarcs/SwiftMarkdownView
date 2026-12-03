import SwiftUI

extension View {
    /// Formats Markdown texts off the main thread in the style of the
    /// `SwiftMarkdownView`s below, then calls `perform` once all of them are
    /// ready. A view that switches to one of them afterwards shows it at once,
    /// instead of keeping its old text, or a plain placeholder, up while it
    /// formats. Changing `texts` starts over; `perform` isn't called for
    /// texts this view has stopped asking for.
    public func markdownPrerender(_ texts: [String], perform: @escaping @MainActor () -> Void) -> some View {
        modifier(MarkdownPrerenderModifier(texts: texts, perform: perform))
    }
}

private struct MarkdownPrerenderModifier: ViewModifier {
    let texts: [String]
    let perform: @MainActor () -> Void

    @Environment(\.markdownFontSize) private var fontSize
    @Environment(\.markdownCodeBlockBackground) private var codeBlockBackground
    @Environment(\.markdownCodeTheme) private var codeTheme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.task(id: texts) {
            guard !texts.isEmpty else { return }
            // The theme a view picks from its appearance, as MarkdownContainerView does.
            let themeName = colorScheme == .dark ? codeTheme.dark : codeTheme.light
            for text in texts {
                let request = MarkdownRenderRequest(
                    text: text,
                    fontSize: fontSize,
                    themeName: themeName,
                    codeBlockBackground: codeBlockBackground
                )
                guard MarkdownRenderCacheStore.shared.document(for: request) == nil else { continue }
                let document = await MarkdownRenderScheduler.shared.document(for: request)
                guard !Task.isCancelled else { return }
                MarkdownRenderCacheStore.shared.store(document, for: request)
            }
            perform()
        }
    }
}
