import SwiftUI
import UniformTypeIdentifiers

struct MarkdownFile: FileDocument {
    static let markdownType = UTType(importedAs: "net.daringfireball.markdown")
    static let juliaType = UTType(importedAs: "com.peekaboo.julia-source")
    static var readableContentTypes: [UTType] { [markdownType, .plainText, .sourceCode, juliaType] }

    let text: String

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
    }

    // Never written through the document system: `DocumentModel` saves to disk directly,
    // so an NSDocument save would work from a stale snapshot.
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.fileWriteNoPermission)
    }
}
