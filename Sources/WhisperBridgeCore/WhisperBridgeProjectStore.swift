import CryptoKit
import Darwin
import Foundation
import SQLite3

public struct ProjectWorkspaceState: Codable, Equatable, Sendable {
    public var playbackTime: Double
    public var playbackSpeed: Double
    public var rangeStart: Double
    public var rangeEnd: Double
    public var selectedSegmentIDs: Set<UUID>
    public var compactMode: Bool
    public var hideFillers: Bool
    public var selectedModelID: String
    public var languageCode: String
    public var diarizationEnabled: Bool
    public var searchOptions: TranscriptQueryOptions
    public var filterState: TranscriptFilterState
    public var sortDescriptor: TranscriptSortDescriptor
    public var selectedAudioTrackID: UUID?
    public var selectedAudioClipID: UUID?
    public var timelineZoom: Double

    public init(
        playbackTime: Double = 0, playbackSpeed: Double = 1,
        rangeStart: Double = 0, rangeEnd: Double = 0,
        selectedSegmentIDs: Set<UUID> = [], compactMode: Bool = false,
        hideFillers: Bool = false, selectedModelID: String = "",
        languageCode: String = "auto", diarizationEnabled: Bool = false,
        searchOptions: TranscriptQueryOptions = .init(),
        filterState: TranscriptFilterState = .init(),
        sortDescriptor: TranscriptSortDescriptor = .init(),
        selectedAudioTrackID: UUID? = nil, selectedAudioClipID: UUID? = nil, timelineZoom: Double = 1
    ) {
        self.playbackTime = playbackTime
        self.playbackSpeed = playbackSpeed
        self.rangeStart = rangeStart
        self.rangeEnd = rangeEnd
        self.selectedSegmentIDs = selectedSegmentIDs
        self.compactMode = compactMode
        self.hideFillers = hideFillers
        self.selectedModelID = selectedModelID
        self.languageCode = languageCode
        self.diarizationEnabled = diarizationEnabled
        self.searchOptions = searchOptions
        self.filterState = filterState
        self.sortDescriptor = sortDescriptor
        self.selectedAudioTrackID = selectedAudioTrackID
        self.selectedAudioClipID = selectedAudioClipID
        self.timelineZoom = timelineZoom
    }

    private enum CodingKeys: String, CodingKey {
        case playbackTime, playbackSpeed, rangeStart, rangeEnd, selectedSegmentIDs
        case compactMode, hideFillers, selectedModelID, languageCode, diarizationEnabled
        case searchOptions, filterState, sortDescriptor, selectedAudioTrackID, selectedAudioClipID, timelineZoom
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        playbackTime = try container.decode(Double.self, forKey: .playbackTime)
        playbackSpeed = try container.decode(Double.self, forKey: .playbackSpeed)
        rangeStart = try container.decode(Double.self, forKey: .rangeStart)
        rangeEnd = try container.decode(Double.self, forKey: .rangeEnd)
        selectedSegmentIDs = try container.decode(Set<UUID>.self, forKey: .selectedSegmentIDs)
        compactMode = try container.decode(Bool.self, forKey: .compactMode)
        hideFillers = try container.decode(Bool.self, forKey: .hideFillers)
        selectedModelID = try container.decode(String.self, forKey: .selectedModelID)
        languageCode = try container.decode(String.self, forKey: .languageCode)
        diarizationEnabled = try container.decode(Bool.self, forKey: .diarizationEnabled)
        searchOptions = try container.decodeIfPresent(TranscriptQueryOptions.self, forKey: .searchOptions) ?? .init()
        filterState = try container.decodeIfPresent(TranscriptFilterState.self, forKey: .filterState) ?? .init()
        sortDescriptor = try container.decodeIfPresent(TranscriptSortDescriptor.self, forKey: .sortDescriptor) ?? .init()
        selectedAudioTrackID = try container.decodeIfPresent(UUID.self, forKey: .selectedAudioTrackID)
        selectedAudioClipID = try container.decodeIfPresent(UUID.self, forKey: .selectedAudioClipID)
        timelineZoom = try container.decodeIfPresent(Double.self, forKey: .timelineZoom) ?? 1
    }

    public func validated(for document: TranscriptDocument) throws -> Self {
        guard playbackTime.isFinite, playbackTime >= 0, playbackTime <= document.duration + 0.001,
              playbackSpeed.isFinite, (0.5...3).contains(playbackSpeed),
              rangeStart.isFinite, rangeEnd.isFinite, rangeStart >= 0,
              rangeEnd >= rangeStart, rangeEnd <= document.duration + 0.001,
              selectedModelID.utf8.count <= 128, languageCode.utf8.count <= 16,
              timelineZoom.isFinite, (0.5...8).contains(timelineZoom) else {
            throw WhisperBridgeProjectError.invalidWorkspace
        }
        let segmentIDs = Set(document.segments.map(\.id))
        guard selectedSegmentIDs.isSubset(of: segmentIDs) else { throw WhisperBridgeProjectError.invalidWorkspace }
        if let timeline = document.audioTimeline {
            let trackIDs = Set(timeline.tracks.map(\.id)); let clipIDs = Set(timeline.tracks.flatMap(\.clips).map(\.id))
            guard selectedAudioTrackID.map(trackIDs.contains) ?? true,
                  selectedAudioClipID.map(clipIDs.contains) ?? true else { throw WhisperBridgeProjectError.invalidWorkspace }
        } else if selectedAudioTrackID != nil || selectedAudioClipID != nil {
            throw WhisperBridgeProjectError.invalidWorkspace
        }
        var result = self
        let speakerIDs = Set(document.speakers.map(\.id))
        result.filterState.speakerIDs.formIntersection(speakerIDs)
        return result
    }
}

public struct WhisperBridgeProjectSnapshot: Equatable, Sendable {
    public var document: TranscriptDocument
    public var workspace: ProjectWorkspaceState

    public init(document: TranscriptDocument, workspace: ProjectWorkspaceState) {
        self.document = document
        self.workspace = workspace
    }
}

public enum WhisperBridgeProjectError: LocalizedError, Equatable, Sendable {
    case invalidProject(String)
    case unsupportedVersion(Int)
    case invalidWorkspace
    case mediaTooLarge
    case database(String)

    public var errorDescription: String? {
        switch self {
        case .invalidProject(let detail): "The WhisperBridge project is invalid. \(detail)"
        case .unsupportedVersion(let version): "This WhisperBridge project uses unsupported format version \(version)."
        case .invalidWorkspace: "The project contains invalid resumable workspace state."
        case .mediaTooLarge: "The project media exceeds the 500 MiB limit."
        case .database(let detail): "The WhisperBridge project could not be updated. \(detail)"
        }
    }
}

/// A single-file, incrementally updated project. Media is inserted once; later saves update only JSON rows.
public enum WhisperBridgeProjectStore {
    public static let formatVersion = 2
    public static let maximumMediaBytes: Int64 = 500 * 1_024 * 1_024
    public static let maximumProjectMediaBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
    private static let maximumJSONBytes = 64 * 1_024 * 1_024
    private static let chunkBytes = 1 * 1_024 * 1_024

    public static func create(
        document: TranscriptDocument, workspace: ProjectWorkspaceState,
        mediaURL: URL?, at destination: URL
    ) throws {
        let sourceID = document.audioTimeline?.sources.first?.id ?? UUID()
        try create(document: document, workspace: workspace,
                   mediaURLs: mediaURL.map { [sourceID: $0] } ?? [:], at: destination)
    }

    public static func create(
        document: TranscriptDocument, workspace: ProjectWorkspaceState,
        mediaURLs: [UUID: URL], at destination: URL
    ) throws {
        let workspace = try workspace.validated(for: document)
        if let timeline = document.audioTimeline { _ = try timeline.validated() }
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appending(path: ".\(destination.lastPathComponent).partial-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: temporary)
        do {
            let database = try Database(url: temporary, create: true)
            defer { database.close() }
            try database.createSchema()
            try database.transaction {
                try database.store(document: portable(document), workspace: workspace)
                try database.storeMedia(mediaURLs)
            }
            try database.verifyIntegrity()
            // SQLite must release the vnode before the atomic rename. The
            // deferred close remains as an idempotent failure-path safeguard.
            database.close()
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, destination.path) == 0 else {
                throw WhisperBridgeProjectError.database(String(cString: strerror(errno)))
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    public static func update(
        document: TranscriptDocument, workspace: ProjectWorkspaceState, at projectURL: URL
    ) throws {
        let workspace = try workspace.validated(for: document)
        if let timeline = document.audioTimeline { _ = try timeline.validated() }
        let database = try Database(url: projectURL, create: false)
        defer { database.close() }
        try database.validateSchema()
        if database.schemaVersion == 1 {
            database.close()
            try migrateV1(document: document, workspace: workspace, projectURL: projectURL)
            return
        }
        try database.transaction { try database.store(document: portable(document), workspace: workspace) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: projectURL.path)
    }

    public static func open(from projectURL: URL, into transcriptStore: TranscriptStore) throws -> WhisperBridgeProjectSnapshot {
        let database = try Database(url: projectURL, create: false)
        defer { database.close() }
        try database.validateSchema()
        var snapshot = try database.loadSnapshot()
        if database.schemaVersion == 1, database.hasMedia {
            let staging = transcriptStore.directory.appending(path: "library/import-staging", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let suffix = database.mediaExtension
            let target = staging.appending(path: "project-\(UUID().uuidString)\(suffix.isEmpty ? "" : ".\(suffix)")")
            defer { try? FileManager.default.removeItem(at: target) }
            try database.extractMedia(to: target)
            let asset = try transcriptStore.importAudio(from: target, duration: snapshot.document.duration)
            snapshot.document.audioAssetID = asset.id
        } else if database.schemaVersion == formatVersion {
            let durations = Dictionary(uniqueKeysWithValues: (snapshot.document.audioTimeline?.sources ?? []).map { ($0.id, $0.duration) })
            let assets = try database.extractMediaAssets(into: transcriptStore, durations: durations)
            if var timeline = snapshot.document.audioTimeline {
                for index in timeline.sources.indices {
                    timeline.sources[index].assetID = assets[timeline.sources[index].id]
                }
                snapshot.document.audioTimeline = timeline
                snapshot.document.audioAssetID = timeline.sources.first?.assetID
            } else {
                snapshot.document.audioAssetID = assets.values.first
            }
        }
        try transcriptStore.save(snapshot.document)
        return snapshot
    }

    private static func portable(_ document: TranscriptDocument) -> TranscriptDocument {
        var copy = document
        copy.audioAssetID = nil
        if var timeline = copy.audioTimeline {
            for index in timeline.sources.indices { timeline.sources[index].assetID = nil }
            copy.audioTimeline = timeline
        }
        return copy
    }

    private static func migrateV1(document: TranscriptDocument, workspace: ProjectWorkspaceState, projectURL: URL) throws {
        let old = try Database(url: projectURL, create: false)
        defer { old.close() }
        let parent = projectURL.deletingLastPathComponent()
        let migrationMedia = parent.appending(path: ".\(projectURL.lastPathComponent).v1-media-\(UUID().uuidString)")
        let replacement = parent.appending(path: ".\(projectURL.lastPathComponent).v2-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: migrationMedia)
            try? FileManager.default.removeItem(at: replacement)
        }
        var media: [UUID: URL] = [:]
        if old.hasMedia {
            try old.extractMedia(to: migrationMedia)
            media[document.audioTimeline?.sources.first?.id ?? UUID()] = migrationMedia
        }
        try create(document: document, workspace: workspace, mediaURLs: media, at: replacement)
        _ = try FileManager.default.replaceItemAt(projectURL, withItemAt: replacement)
    }

    private final class Database {
        private var handle: OpaquePointer?
        private let url: URL

        init(url: URL, create: Bool) throws {
            self.url = url
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (create ? SQLITE_OPEN_CREATE : 0)
            guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open the project."
                sqlite3_close(handle); handle = nil
                throw WhisperBridgeProjectError.database(message)
            }
            sqlite3_busy_timeout(handle, 5_000)
            do {
                try execute("PRAGMA foreign_keys=ON; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL;")
            } catch {
                close()
                throw error
            }
        }

        func close() { if let handle { sqlite3_close(handle); self.handle = nil } }

        func createSchema() throws {
            try execute("""
            CREATE TABLE project_info(id INTEGER PRIMARY KEY CHECK(id=1),format_version INTEGER NOT NULL,media_extension TEXT NOT NULL DEFAULT '',media_size INTEGER NOT NULL DEFAULT 0,media_sha256 TEXT);
            CREATE TABLE state(id INTEGER PRIMARY KEY CHECK(id=1),document_json BLOB NOT NULL,workspace_json BLOB NOT NULL,updated_at REAL NOT NULL);
            CREATE TABLE media_chunks(ordinal INTEGER PRIMARY KEY,data BLOB NOT NULL);
            CREATE TABLE media_assets(source_id TEXT PRIMARY KEY,media_extension TEXT NOT NULL,media_size INTEGER NOT NULL,media_sha256 TEXT NOT NULL);
            CREATE TABLE media_asset_chunks(source_id TEXT NOT NULL REFERENCES media_assets(source_id) ON DELETE CASCADE,ordinal INTEGER NOT NULL,data BLOB NOT NULL,PRIMARY KEY(source_id,ordinal));
            INSERT INTO project_info(id,format_version) VALUES(1,\(formatVersion));
            PRAGMA user_version=2;
            """)
        }

        func validateSchema() throws {
            let version = Int(try scalarInt("PRAGMA user_version"))
            guard version == 1 || version == formatVersion else { throw WhisperBridgeProjectError.unsupportedVersion(version) }
            guard try scalarInt("SELECT COUNT(*) FROM project_info WHERE id=1") == 1,
                  try scalarInt("SELECT COUNT(*) FROM state WHERE id=1") == 1 else {
                throw WhisperBridgeProjectError.invalidProject("Required project records are missing.")
            }
        }

        var schemaVersion: Int { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }

        func transaction(_ operation: () throws -> Void) throws {
            try execute("BEGIN IMMEDIATE")
            do { try operation(); try execute("COMMIT") }
            catch { try? execute("ROLLBACK"); throw error }
        }

        func store(document: TranscriptDocument, workspace: ProjectWorkspaceState) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let documentData = try encoder.encode(document)
            let workspaceData = try encoder.encode(workspace)
            guard documentData.count <= maximumJSONBytes, workspaceData.count <= maximumJSONBytes else {
                throw WhisperBridgeProjectError.invalidProject("Project state is too large.")
            }
            try run("INSERT OR REPLACE INTO state(id,document_json,workspace_json,updated_at) VALUES(1,?,?,?)", blobs: [documentData, workspaceData], double: Date().timeIntervalSince1970)
        }

        func loadSnapshot() throws -> WhisperBridgeProjectSnapshot {
            let statement = try prepare("SELECT document_json,workspace_json FROM state WHERE id=1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let documentBytes = sqlite3_column_blob(statement, 0),
                  let workspaceBytes = sqlite3_column_blob(statement, 1) else {
                throw WhisperBridgeProjectError.invalidProject("Project state cannot be read.")
            }
            let documentSize = Int(sqlite3_column_bytes(statement, 0))
            let workspaceSize = Int(sqlite3_column_bytes(statement, 1))
            guard documentSize <= maximumJSONBytes, workspaceSize <= maximumJSONBytes else { throw WhisperBridgeProjectError.invalidProject("Project state is too large.") }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            do {
                let document = try decoder.decode(TranscriptDocument.self, from: Data(bytes: documentBytes, count: documentSize))
                let workspace = try decoder.decode(ProjectWorkspaceState.self, from: Data(bytes: workspaceBytes, count: workspaceSize))
                return WhisperBridgeProjectSnapshot(document: document, workspace: try workspace.validated(for: document))
            } catch let error as WhisperBridgeProjectError { throw error }
            catch { throw WhisperBridgeProjectError.invalidProject("Project state is malformed.") }
        }

        var hasMedia: Bool { (try? scalarInt("SELECT media_size FROM project_info WHERE id=1")) ?? 0 > 0 }
        var mediaExtension: String { (try? scalarText("SELECT media_extension FROM project_info WHERE id=1")) ?? "" }

        func storeMedia(from source: URL) throws {
            let values = try source.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(values.fileSize ?? 0)
            guard size >= 0, size <= maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            var ordinal = 0
            var actual: Int64 = 0
            var digest = SHA256()
            while let data = try input.read(upToCount: chunkBytes), !data.isEmpty {
                actual += Int64(data.count)
                guard actual <= maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                digest.update(data: data)
                try run("INSERT INTO media_chunks(ordinal,data) VALUES(?,?)", int: ordinal, blob: data)
                ordinal += 1
            }
            guard actual == size else { throw WhisperBridgeProjectError.invalidProject("The source media changed while it was saved.") }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16)
            try run("UPDATE project_info SET media_extension=?,media_size=?,media_sha256=? WHERE id=1", text: [String(ext), hash], int64: actual)
        }

        func storeMedia(_ sources: [UUID: URL]) throws {
            guard sources.count <= 512 else { throw WhisperBridgeProjectError.mediaTooLarge }
            var projectSize: Int64 = 0
            for (sourceID, source) in sources.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                let values = try source.resourceValues(forKeys: [.fileSizeKey])
                let size = Int64(values.fileSize ?? 0)
                guard size >= 0, size <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                projectSize += size
                guard projectSize <= WhisperBridgeProjectStore.maximumProjectMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16)
                try runMediaAsset("INSERT INTO media_assets(source_id,media_extension,media_size,media_sha256) VALUES(?,?,?,?)",
                                  text: [sourceID.uuidString, String(ext), "pending"], int64: size)
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                var ordinal = 0; var actual: Int64 = 0; var digest = SHA256()
                while let data = try input.read(upToCount: WhisperBridgeProjectStore.chunkBytes), !data.isEmpty {
                    actual += Int64(data.count); digest.update(data: data)
                    try run("INSERT INTO media_asset_chunks(source_id,ordinal,data) VALUES(?,?,?)", text: sourceID.uuidString, int: ordinal, blob: data)
                    ordinal += 1
                }
                guard actual == size else { throw WhisperBridgeProjectError.invalidProject("The source media changed while it was saved.") }
                let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
                try run("UPDATE media_assets SET media_size=?,media_sha256=? WHERE source_id=?",
                        int64: actual, text: [hash, sourceID.uuidString])
            }
        }

        func extractMediaAssets(into store: TranscriptStore, durations: [UUID: Double]) throws -> [UUID: String] {
            let rows = try stringRows("SELECT source_id,media_extension FROM media_assets ORDER BY source_id")
            var result: [UUID: String] = [:]
            let staging = store.directory.appending(path: "library/import-staging", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for row in rows {
                guard let sourceID = UUID(uuidString: row[0]) else { throw WhisperBridgeProjectError.invalidProject("A media source identifier is invalid.") }
                let target = staging.appending(path: "project-\(sourceID.uuidString).\(row[1])")
                defer { try? FileManager.default.removeItem(at: target) }
                try extractMediaAsset(sourceID: sourceID, to: target)
                let asset = try store.importAudio(from: target, duration: durations[sourceID] ?? 0)
                result[sourceID] = asset.id
            }
            return result
        }

        private func extractMediaAsset(sourceID: UUID, to destination: URL) throws {
            let metadata = try stringRows("SELECT CAST(media_size AS TEXT),media_sha256 FROM media_assets WHERE source_id='\(sourceID.uuidString)' LIMIT 1")
            guard let row = metadata.first, let expectedSize = Int64(row[0]), expectedSize <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
            FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: destination); defer { try? output.close() }
            let statement = try prepare("SELECT data FROM media_asset_chunks WHERE source_id=? ORDER BY ordinal")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, sourceID.uuidString, -1, SQLITE_TRANSIENT_PROJECT)
            var actual: Int64 = 0; var digest = SHA256()
            while sqlite3_step(statement) == SQLITE_ROW {
                let count = Int(sqlite3_column_bytes(statement, 0))
                guard let bytes = sqlite3_column_blob(statement, 0), count <= WhisperBridgeProjectStore.chunkBytes else { throw WhisperBridgeProjectError.invalidProject("A media chunk is invalid.") }
                let data = Data(bytes: bytes, count: count); actual += Int64(count); digest.update(data: data); try output.write(contentsOf: data)
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSize, hash == row[1] else { throw WhisperBridgeProjectError.invalidProject("Embedded media failed integrity validation.") }
        }

        func extractMedia(to destination: URL) throws {
            let expectedSize = try scalarInt("SELECT media_size FROM project_info WHERE id=1")
            guard expectedSize <= maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
            let expectedHash = try scalarText("SELECT media_sha256 FROM project_info WHERE id=1")
            FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            let statement = try prepare("SELECT data FROM media_chunks ORDER BY ordinal")
            defer { sqlite3_finalize(statement) }
            var actual: Int64 = 0
            var digest = SHA256()
            while sqlite3_step(statement) == SQLITE_ROW {
                let count = Int(sqlite3_column_bytes(statement, 0))
                guard let bytes = sqlite3_column_blob(statement, 0), count <= chunkBytes else { throw WhisperBridgeProjectError.invalidProject("A media chunk is invalid.") }
                let data = Data(bytes: bytes, count: count)
                actual += Int64(count)
                guard actual <= maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                digest.update(data: data); try output.write(contentsOf: data)
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSize, hash == expectedHash else { throw WhisperBridgeProjectError.invalidProject("Embedded media failed integrity validation.") }
        }

        func verifyIntegrity() throws {
            guard try scalarText("PRAGMA integrity_check") == "ok" else { throw WhisperBridgeProjectError.invalidProject("SQLite integrity validation failed.") }
        }

        private func execute(_ sql: String) throws {
            var error: UnsafeMutablePointer<CChar>?
            guard sqlite3_exec(handle, sql, nil, nil, &error) == SQLITE_OK else {
                let message = error.map { String(cString: $0) } ?? "SQLite operation failed."
                sqlite3_free(error); throw WhisperBridgeProjectError.database(message)
            }
        }

        private func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw dbError() }
            return statement
        }

        private func scalarInt(_ sql: String) throws -> Int64 {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw dbError() }
            return sqlite3_column_int64(statement, 0)
        }

        private func scalarText(_ sql: String) throws -> String {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { throw dbError() }
            return String(cString: text)
        }

        private func run(_ sql: String, blobs: [Data], double: Double) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            for (offset, data) in blobs.enumerated() { _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, Int32(offset + 1), $0.baseAddress, Int32(data.count), SQLITE_TRANSIENT_PROJECT) } }
            sqlite3_bind_double(statement, 3, double)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, int: Int, blob: Data) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(int))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32(blob.count), SQLITE_TRANSIENT_PROJECT) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, text: [String], int64: Int64) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, text[0], -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_int64(statement, 2, int64)
            sqlite3_bind_text(statement, 3, text[1], -1, SQLITE_TRANSIENT_PROJECT)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, text: String, int: Int, blob: Data) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, text, -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_int64(statement, 2, Int64(int))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(blob.count), SQLITE_TRANSIENT_PROJECT) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, int64: Int64, text: [String]) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, int64)
            sqlite3_bind_text(statement, 2, text[0], -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_text(statement, 3, text[1], -1, SQLITE_TRANSIENT_PROJECT)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func runMediaAsset(_ sql: String, text: [String], int64: Int64) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, text[0], -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_text(statement, 2, text[1], -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_int64(statement, 3, int64)
            sqlite3_bind_text(statement, 4, text[2], -1, SQLITE_TRANSIENT_PROJECT)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func stringRows(_ sql: String) throws -> [[String]] {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            var rows: [[String]] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
                })
            }
            return rows
        }

        private func dbError() -> WhisperBridgeProjectError { .database(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite operation failed.") }
    }
}

private let SQLITE_TRANSIENT_PROJECT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
