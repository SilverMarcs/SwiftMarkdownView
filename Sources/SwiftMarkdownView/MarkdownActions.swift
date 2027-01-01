import SwiftUI

/// What a menu is offered for: the link or image under the pointer or
/// finger, or the selected text.
public enum MarkdownMenuTarget: Sendable {
    /// A link's destination as written: a URL, or a path such as
    /// "Sources/App.swift:42".
    case link(String)
    /// An embedded image, video or recording.
    case image(MarkdownImage)
    /// The selected text, as Copy puts it on the pasteboard as plain text.
    case selection(String)
}

/// An item offered in a Markdown view's menus.
public struct MarkdownAction {
    public let title: String
    public let systemImage: String
    public let perform: @MainActor () -> Void

    public init(_ title: String, systemImage: String, perform: @escaping @MainActor () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.perform = perform
    }
}

/// The actions offered for a target, gathered from every `markdownActions`
/// modifier above a view. Compares only how many modifiers there are, so
/// setting new closures on every update of an ancestor doesn't update every
/// Markdown view below; views pick up new closures the next time they update.
/// (SwiftUI keeps the old value of an environment transform whose result
/// compares equal, so they can't all compare equal.)
struct MarkdownActions: Equatable {
    private var providers: [@MainActor (MarkdownMenuTarget) -> [MarkdownAction]] = []

    static let none = MarkdownActions()

    /// The actions of `provider` alone.
    static func with(_ provider: @escaping @MainActor (MarkdownMenuTarget) -> [MarkdownAction]) -> Self {
        var actions = Self()
        actions.prepend(provider)
        return actions
    }

    @MainActor func callAsFunction(_ target: MarkdownMenuTarget) -> [MarkdownAction] {
        providers.flatMap { $0(target) }
    }

    /// Adds `provider`'s actions ahead of those already gathered.
    mutating func prepend(_ provider: @escaping @MainActor (MarkdownMenuTarget) -> [MarkdownAction]) {
        providers.insert(provider, at: 0)
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.providers.count == rhs.providers.count }
}

extension EnvironmentValues {
    @Entry var markdownActions: MarkdownActions = .none
}

public extension View {
    /// Offers items in the menus of the Markdown views below, built each time
    /// a menu opens from what it's for:
    ///
    /// - `.link`: the context menu of a link on macOS, ahead of Copy Link.
    /// - `.image`: the context menu of an image, video or recording, ahead of
    ///   Copy Image.
    /// - `.selection`: after Copy in the selection's menu on iOS, and in the
    ///   context menu and the optional selection popover on macOS. The
    ///   selection is cleared before an action runs.
    ///
    /// Return none for targets you don't handle. Apply it more than once to
    /// offer more; each target's actions are listed in the order the
    /// modifiers are written.
    func markdownActions(_ actions: @escaping @MainActor (MarkdownMenuTarget) -> [MarkdownAction]) -> some View {
        // Outer modifiers run first, so each one goes ahead of those above it.
        transformEnvironment(\.markdownActions) { $0.prepend(actions) }
    }
}

#if os(macOS)
extension MarkdownAction {
    /// A menu item that runs the action.
    @MainActor func menuItem() -> NSMenuItem {
        let runner = MarkdownActionRunner(perform)
        let item = NSMenuItem(title: title, action: #selector(MarkdownActionRunner.run(_:)), keyEquivalent: "")
        item.target = runner
        // A menu item holds its target weakly.
        item.representedObject = runner
        item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        return item
    }
}

@MainActor
private final class MarkdownActionRunner: NSObject {
    private let perform: @MainActor () -> Void

    init(_ perform: @escaping @MainActor () -> Void) {
        self.perform = perform
    }

    @objc func run(_ sender: Any?) {
        perform()
    }
}
#else
extension MarkdownAction {
    /// A menu element that runs the action.
    @MainActor func uiAction() -> UIAction {
        UIAction(title: title, image: UIImage(systemName: systemImage)) { [perform] _ in perform() }
    }
}
#endif
