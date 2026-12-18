import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum ConfigurationTransferError: Error, Equatable, Sendable {
    case codec(ConfigurationCodecError)
    case protectedByNewerVersion
    case credentialConflict
    case secretCheckFailed
    case runInProgress
}

struct ConfigurationImportSummary: Equatable, Sendable {
    let workflowCount: Int
    let glossaryTermCount: Int
    let replacementCount: Int
    let providerProfileCount: Int
    let profilesNeedingKeysCount: Int
}

struct ConfigurationExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    static let writableContentTypes: [UTType] = [.json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let fileData = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        data = fileData
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
