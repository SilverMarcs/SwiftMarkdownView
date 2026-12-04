#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import SwiftMarkdownView

@MainActor
struct MarkdownActionsTests {
    @Test
    func actionsAreOfferedInTheOrderTheModifiersAreWritten() {
        let view = ActionsProbe()
            .markdownActions { target in
                guard case .selection = target else { return [] }
                return [MarkdownAction("Quote", systemImage: "quote.opening") {}]
            }
            .markdownActions { target in
                guard case .link(let link) = target else { return [] }
                return [MarkdownAction("Open \(link)", systemImage: "globe") {}]
            }
            .markdownActions { target in
                guard case .selection = target else { return [] }
                return [MarkdownAction("Scratchpad", systemImage: "note.text") {}]
            }
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        host.layoutSubtreeIfNeeded()
        #expect(ActionsProbe.actions(.selection("text")).map(\.title) == ["Quote", "Scratchpad"])
        #expect(ActionsProbe.actions(.link("a.swift")).map(\.title) == ["Open a.swift"])
        #expect(ActionsProbe.actions(.image(MarkdownImage(source: "a.png", altText: ""))).isEmpty)
    }
}

private struct ActionsProbe: View {
    @MainActor static var actions = MarkdownActions.none
    @Environment(\.markdownActions) private var actions

    var body: some View {
        Self.actions = actions
        return Color.clear
    }
}
#endif
