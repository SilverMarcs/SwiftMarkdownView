import SwiftUI
import UniformTypeIdentifiers

/// The file an embedded image hands to another app when it's dragged there,
/// written only once that app takes it.
public struct MarkdownImageFile: Sendable {
    /// The name the file is given, with its extension.
    public let name: String
    public let contentType: UTType
    /// Writes the file to the given URL, which doesn't exist yet.
    public let write: @Sendable (URL) async throws -> Void

    public init(name: String, contentType: UTType, write: @escaping @Sendable (URL) async throws -> Void) {
        self.name = name
        self.contentType = contentType
        self.write = write
    }

    /// Writes the file to a folder of its own and returns it, for an app
    /// that takes a file at a URL. Remove the folder when it's been read.
    func writeToTemporaryFolder() async throws -> URL {
        let folder = URL.temporaryDirectory.appending(component: "MarkdownImageDrag-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(component: name.isEmpty ? "Image" : name)
        do {
            try await write(file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return file
    }
}

extension EnvironmentValues {
    @Entry var markdownImageDrag: MarkdownEnvironmentAction<@MainActor (MarkdownImage) -> MarkdownImageFile?>? = nil
}

public extension View {
    /// The file an embedded image gives the app it's dragged to, such as the
    /// original it was loaded from or a video its picture stands for. Return
    /// nil, or leave this out, to drag the image as it's shown.
    func markdownImageDrag(_ file: @escaping @MainActor (MarkdownImage) -> MarkdownImageFile?) -> some View {
        environment(\.markdownImageDrag, MarkdownEnvironmentAction(file))
    }
}
