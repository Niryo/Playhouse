import Foundation
import Observation

package enum ConversationArtifactFormat: String, Codable, Sendable {
    case pdf, html, mp4
}

package struct ConversationArtifact: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let title: String
    package let format: ConversationArtifactFormat
    package let turnGeneration: UUID?
    package let stagingPath: String
    package let sourceURL: String?
    package let previewPath: String?
}

@Observable
final class StoredConversationArtifact: PersistentModel {
    static let tableName = "conversation_artifacts"
    static let persistedProperties: [PersistedProperty<StoredConversationArtifact>] = [
        .init("id", \.id), .init("taskID", \.taskID), .init("title", \.title),
        .init("format", \.format), .init("createdAt", \.createdAt), .init("revisionID", \.revisionID),
        .init("sourceURL", \.sourceURL), .init("turnGeneration", \.turnGeneration),
    ]

    var id: UUID
    @ObservationIgnored let persistenceState = ModelPersistenceState()
    var taskID = UUID()
    var title = ""
    var format = ""
    var createdAt = Date()
    var sourceURL: String?
    var revisionID: UUID?
    var turnGeneration: UUID?

    init(storedID: UUID) { id = storedID }
}

@MainActor
package struct ConversationArtifactManager {
    private let context: PlayhouseModelContext

    package init(context: PlayhouseModelContext) { self.context = context }

    private var files: URL {
        context.storeURL.deletingLastPathComponent().appendingPathComponent("ConversationArtifacts", isDirectory: true)
    }

    func begin(taskID: UUID, title: String, format: String, sourceURL: String? = nil) throws -> ConversationArtifact {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 120,
              let format = ConversationArtifactFormat(rawValue: format) else {
            throw BridgeCommandError(code: "invalid_argument", message: "Use a title of 1–120 characters and format pdf, html, or mp4.")
        }
        if let sourceURL {
            guard let url = URLComponents(string: sourceURL, encodingInvalidCharacters: false),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  url.port.map({ (1...65535).contains($0) }) ?? true else {
                throw BridgeCommandError(code: "invalid_argument", message: "Use an HTTP or HTTPS URL without credentials.")
            }
        }
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let record = StoredConversationArtifact(storedID: UUID())
        record.taskID = taskID
        record.title = title
        record.sourceURL = sourceURL
        record.format = format.rawValue
        record.turnGeneration = ConversationTurnEvents.activeGenerations[taskID]
        context.insert(record)
        try context.save()
        return artifact(record, format: format)
    }

    package func list(taskID: UUID) throws -> [ConversationArtifact] {
        try context.fetch(ModelFetch<StoredConversationArtifact>(
            .equals("taskID", taskID), sortBy: [("createdAt", true), ("id", true)]
        )).compactMap { record in
            ConversationArtifactFormat(rawValue: record.format).map { artifact(record, format: $0) }
        }
    }

    /// Include artifact rows in the caller's deletion transaction. Remove their files once
    /// that transaction succeeds so a failed deletion leaves previews available.
    func retire(taskID: UUID) throws -> [URL] {
        let records = try context.fetch(ModelFetch<StoredConversationArtifact>(.equals("taskID", taskID)))
        return records.flatMap { record -> [URL] in
            context.delete(record)
            guard let format = ConversationArtifactFormat(rawValue: record.format) else { return [] }
            let item = artifact(record, format: format)
            return ([item.stagingPath] + [item.previewPath].compactMap { $0 }).map { URL(fileURLWithPath: $0) }
        }
    }

    static func removeFiles(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        _ = try? await PlayhouseBackgroundOperation.run {
            for url in urls { try? FileManager.default.removeItem(at: url) }
        }
    }

    func publish(taskID: UUID, artifactID: UUID) async throws -> ConversationArtifact {
        let request = ModelFetch<StoredConversationArtifact>(
            .equals("id", artifactID), .equals("taskID", taskID), limit: 1
        )
        guard let record = try context.fetch(request).first, let format = ConversationArtifactFormat(rawValue: record.format) else {
            throw BridgeCommandError(code: "not_found", message: "This conversation has no artifact with that ID.")
        }
        let staging = artifact(record, format: format).stagingPath
        let revisionID = UUID()
        let destination = previewURL(revisionID, format: format)
        try await PlayhouseBackgroundOperation.run {
            try Self.copyPreview(from: URL(fileURLWithPath: staging), to: destination, format: format)
        }
        // The task-operation lock keeps publication and permanent deletion ordered.
        // Re-read before committing so the record still owns this revision.
        guard let refreshed = try context.fetch(request).first else {
            try? FileManager.default.removeItem(at: destination)
            throw BridgeCommandError(code: "not_found", message: "The artifact was removed before it could be published.")
        }
        let previous = refreshed.revisionID
        refreshed.revisionID = revisionID
        do {
            try context.save()
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        if let previous {
            try? FileManager.default.removeItem(at: previewURL(previous, format: format))
        }
        return artifact(refreshed, format: format)
    }

    private func artifact(_ record: StoredConversationArtifact, format: ConversationArtifactFormat) -> ConversationArtifact {
        ConversationArtifact(
            id: record.id, title: record.title, format: format, turnGeneration: record.turnGeneration,
            stagingPath: files.appendingPathComponent("draft-\(record.id).\(format.rawValue)").path,
            sourceURL: record.sourceURL,
            previewPath: record.revisionID.map { previewURL($0, format: format).path }
        )
    }

    private func previewURL(_ revisionID: UUID, format: ConversationArtifactFormat) -> URL {
        files.appendingPathComponent("preview-\(revisionID).\(format.rawValue)")
    }

    nonisolated private static func copyPreview(
        from source: URL, to destination: URL, format: ConversationArtifactFormat
    ) throws {
        let invalid = BridgeCommandError(code: "invalid_argument", message: "Write a valid \(format.rawValue.uppercased()) file to the assigned staging path before publishing.")
        guard let input = try? POSIX.openArtifactStagingFile(source) else { throw invalid }
        defer { try? input.close() }
        let prefix = try input.read(upToCount: 12) ?? Data()
        switch format {
        case .pdf:
            guard prefix.starts(with: Data("%PDF-".utf8)) else { throw invalid }
        case .mp4:
            guard prefix.count >= 12, prefix[4..<8].elementsEqual("ftyp".utf8) else { throw invalid }
        case .html:
            break
        }
        try input.seek(toOffset: 0)
        let limit = format == .mp4 ? 512_000_000 : 32_000_000
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var count = 0
            var html = Data()
            while let chunk = try input.read(upToCount: 1_048_576), !chunk.isEmpty {
                count += chunk.count
                guard count <= limit else {
                    throw BridgeCommandError(code: "invalid_argument", message: "The preview exceeds the \(limit / 1_000_000) MB limit.")
                }
                if format == .html { html.append(chunk) }
                try output.write(contentsOf: chunk)
            }
            if format == .html {
                guard let document = String(data: html, encoding: .utf8),
                      document.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else { throw invalid }
            }
            try output.synchronize()
            switch format {
            case .pdf:
                let snapshot = try FileHandle(forReadingFrom: destination)
                defer { try? snapshot.close() }
                try snapshot.seek(toOffset: UInt64(max(0, count - 4096)))
                let tail = try snapshot.readToEnd() ?? Data()
                guard let trailer = tail.range(of: Data("startxref".utf8), options: .backwards),
                      tail.suffix(from: trailer.upperBound).range(of: Data("%%EOF".utf8)) != nil else { throw invalid }
            case .mp4:
                guard try hasMP4Boxes(at: destination, size: UInt64(count)) else { throw invalid }
            case .html:
                break
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    /// ISO base media files may use either 32- or 64-bit top-level box sizes.
    nonisolated private static func hasMP4Boxes(at url: URL, size: UInt64) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var offset: UInt64 = 0
        var hasMovie = false
        var hasMedia = false
        while offset < size {
            try file.seek(toOffset: offset)
            guard let header = try file.read(upToCount: 8), header.count == 8 else { return false }
            let shortSize = header.prefix(4).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            let type = String(decoding: header.suffix(4), as: UTF8.self)
            let length: UInt64
            if shortSize == 1 {
                guard let extended = try file.read(upToCount: 8), extended.count == 8 else { return false }
                length = extended.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            } else {
                length = shortSize == 0 ? size - offset : shortSize
            }
            let headerLength: UInt64 = shortSize == 1 ? 16 : 8
            guard length >= headerLength, length <= size - offset else { return false }
            hasMovie = hasMovie || (type == "moov" && length > headerLength)
            hasMedia = hasMedia || (type == "mdat" && length > headerLength)
            offset += length
        }
        return hasMovie && hasMedia
    }
}

/// A preview document has no base URL and cannot load external resources.
package enum ArtifactHTMLPreview {
    package static func document(at url: URL) throws -> String {
        let source = try String(contentsOf: url, encoding: .utf8)
        return """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'">
        <meta http-equiv="x-dns-prefetch-control" content="off">
        \(source)
        """
    }
}
