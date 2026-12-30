import CryptoKit
import CommonCrypto
import Darwin
import Foundation
import Security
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
    public var transcriptSearchText: String

    public init(
        playbackTime: Double = 0, playbackSpeed: Double = 1,
        rangeStart: Double = 0, rangeEnd: Double = 0,
        selectedSegmentIDs: Set<UUID> = [], compactMode: Bool = false,
        hideFillers: Bool = false, selectedModelID: String = "",
        languageCode: String = "auto", diarizationEnabled: Bool = false,
        searchOptions: TranscriptQueryOptions = .init(),
        filterState: TranscriptFilterState = .init(),
        sortDescriptor: TranscriptSortDescriptor = .init(),
        selectedAudioTrackID: UUID? = nil, selectedAudioClipID: UUID? = nil, timelineZoom: Double = 1,
        transcriptSearchText: String = ""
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
        self.transcriptSearchText = transcriptSearchText
    }

    private enum CodingKeys: String, CodingKey {
        case playbackTime, playbackSpeed, rangeStart, rangeEnd, selectedSegmentIDs
        case compactMode, hideFillers, selectedModelID, languageCode, diarizationEnabled
        case searchOptions, filterState, sortDescriptor, selectedAudioTrackID, selectedAudioClipID, timelineZoom
        case transcriptSearchText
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
        transcriptSearchText = try container.decodeIfPresent(String.self, forKey: .transcriptSearchText) ?? ""
    }

    public func validated(for document: TranscriptDocument) throws -> Self {
        guard playbackTime.isFinite, playbackTime >= 0, playbackTime <= document.duration + 0.001,
              playbackSpeed.isFinite, (0.5...3).contains(playbackSpeed),
              rangeStart.isFinite, rangeEnd.isFinite, rangeStart >= 0,
              rangeEnd >= rangeStart, rangeEnd <= document.duration + 0.001,
              selectedModelID.utf8.count <= 128, languageCode.utf8.count <= 16,
              timelineZoom.isFinite, (0.5...8).contains(timelineZoom),
              transcriptSearchText.utf8.count <= 2_048 else {
            throw WhisperBridgeProjectError.invalidWorkspace
        }
        let segmentIDs = Set(document.segments.map(\.id))
        guard selectedSegmentIDs.isSubset(of: segmentIDs) else { throw WhisperBridgeProjectError.invalidWorkspace }
        _ = try filterState.validated(duration: document.duration)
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
        result.filterState.excludedSpeakerIDs.formIntersection(speakerIDs)
        return result
    }
}

public struct WhisperBridgeProjectSnapshot: Equatable, Sendable {
    public var document: TranscriptDocument
    public var workspace: ProjectWorkspaceState
    public var revision: Int64
    public var undoHistoryData: Data?
    public var missingMediaSourceIDs: Set<UUID>
    public var missingLinkedMediaSourceIDs: Set<UUID>
    public var mediaAssetIDs: [UUID: String]
    public var mediaSourceIDs: Set<UUID>
    public var mediaStorage: ProjectMediaStorage
    public var encryptionKeyData: Data?

    public init(document: TranscriptDocument, workspace: ProjectWorkspaceState, revision: Int64 = 0,
                undoHistoryData: Data? = nil, missingMediaSourceIDs: Set<UUID> = [],
                missingLinkedMediaSourceIDs: Set<UUID> = [], mediaAssetIDs: [UUID: String] = [:],
                mediaSourceIDs: Set<UUID> = [], mediaStorage: ProjectMediaStorage = .embedded,
                encryptionKeyData: Data? = nil) {
        self.document = document
        self.workspace = workspace
        self.revision = revision
        self.undoHistoryData = undoHistoryData
        self.missingMediaSourceIDs = missingMediaSourceIDs
        self.missingLinkedMediaSourceIDs = missingLinkedMediaSourceIDs
        self.mediaAssetIDs = mediaAssetIDs
        self.mediaSourceIDs = mediaSourceIDs
        self.mediaStorage = mediaStorage
        self.encryptionKeyData = encryptionKeyData
    }
}

public struct WhisperBridgeProjectWriteContext: Equatable, Sendable {
    public var revision: Int64
    public var mediaSourceIDs: Set<UUID>
    public var encryptionKeyData: Data?

    public init(revision: Int64, mediaSourceIDs: Set<UUID>, encryptionKeyData: Data?) {
        self.revision = revision
        self.mediaSourceIDs = mediaSourceIDs
        self.encryptionKeyData = encryptionKeyData
    }
}

public enum ProjectMediaStorage: String, Codable, CaseIterable, Sendable {
    case embedded
    case linked
    case transcriptOnly
}

public struct WhisperBridgeProjectHistoryItem: Codable, Equatable, Identifiable, Sendable {
    public var id: Int64
    public var createdAt: Date
    public var title: String
    public var segmentCount: Int
}

public enum WhisperBridgeProjectError: LocalizedError, Equatable, Sendable {
    case invalidProject(String)
    case unsupportedVersion(Int)
    case invalidWorkspace
    case mediaTooLarge
    case database(String)
    case projectConflict
    case passwordRequired
    case invalidPassphrase
    case authenticationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidProject(let detail): "The WhisperBridge project is invalid. \(detail)"
        case .unsupportedVersion(let version): "This WhisperBridge project uses unsupported format version \(version)."
        case .invalidWorkspace: "The project contains invalid resumable workspace state."
        case .mediaTooLarge: "The project media exceeds the 500 MiB limit."
        case .database(let detail): "The WhisperBridge project could not be updated. \(detail)"
        case .projectConflict: "This project changed in another app window or process. Reopen it or save your work as a separate project."
        case .passwordRequired: "This project is encrypted and requires its passphrase."
        case .invalidPassphrase: "Use a passphrase with at least eight characters and confirm it correctly."
        case .authenticationFailed: "The passphrase is incorrect or the encrypted project is damaged."
        }
    }
}

/// A single-file project that updates state incrementally and stores newly added audio sources once.
public enum WhisperBridgeProjectStore {
    public static let formatVersion = 3
    public static let maximumMediaBytes: Int64 = 500 * 1_024 * 1_024
    public static let maximumProjectMediaBytes: Int64 = 2 * 1_024 * 1_024 * 1_024
    private static let maximumJSONBytes = 64 * 1_024 * 1_024
    private static let chunkBytes = 1 * 1_024 * 1_024
    private static let maximumHistoryEntries = 24
    private static let maximumHistoryBytes = 128 * 1_024 * 1_024
    private static let pbkdf2Rounds: UInt32 = 250_000

    @discardableResult
    public static func create(
        document: TranscriptDocument, workspace: ProjectWorkspaceState,
        mediaURL: URL?, at destination: URL,
        mediaStorage: ProjectMediaStorage = .embedded,
        passphrase: String? = nil,
        undoHistoryData: Data? = nil
    ) throws -> WhisperBridgeProjectWriteContext {
        let sourceID = document.audioTimeline?.sources.first?.id ?? document.id
        return try create(document: document, workspace: workspace,
                          mediaURLs: mediaURL.map { [sourceID: $0] } ?? [:], at: destination,
                          mediaStorage: mediaStorage, passphrase: passphrase, undoHistoryData: undoHistoryData)
    }

    @discardableResult
    public static func create(
        document: TranscriptDocument, workspace: ProjectWorkspaceState,
        mediaURLs: [UUID: URL], at destination: URL,
        mediaStorage: ProjectMediaStorage = .embedded,
        passphrase: String? = nil,
        undoHistoryData: Data? = nil
    ) throws -> WhisperBridgeProjectWriteContext {
        let workspace = try workspace.validated(for: document)
        if let timeline = document.audioTimeline { _ = try timeline.validated() }
        if let passphrase, passphrase.count < 8 { throw WhisperBridgeProjectError.invalidPassphrase }
        let parent = destination.deletingLastPathComponent()
        let temporary = parent.appending(path: ".\(destination.lastPathComponent).partial-\(UUID().uuidString)")
        try? FileManager.default.removeItem(at: temporary)
        do {
            let salt = try passphrase == nil ? nil : secureRandomData(count: 16)
            let key = try passphrase.flatMap { value in try salt.map { try deriveKey(passphrase: value, salt: $0) } }
            let database = try Database(url: temporary, create: true, encryptionKeyData: key)
            defer { database.close() }
            try database.createSchema(encryptionSalt: salt, mediaStorage: mediaStorage)
            try database.transaction {
                try database.store(document: portable(document), workspace: workspace)
                var sourceIDs = Set(document.audioTimeline?.sources.map(\.id) ?? Array(mediaURLs.keys))
                if sourceIDs.isEmpty, mediaStorage == .transcriptOnly { sourceIDs.insert(document.id) }
                try database.storeMedia(mediaURLs, storage: mediaStorage, knownSourceIDs: sourceIDs)
                try database.storeUndoHistory(undoHistoryData)
                try database.addHistorySnapshotIfNeeded(force: true)
            }
            try database.verifyIntegrity()
            let mediaSourceIDs = try database.mediaSourceIDs
            // SQLite must release the vnode before the atomic rename. The
            // deferred close remains as an idempotent failure-path safeguard.
            database.close()
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard rename(temporary.path, destination.path) == 0 else {
                throw WhisperBridgeProjectError.database(String(cString: strerror(errno)))
            }
            return WhisperBridgeProjectWriteContext(revision: 1, mediaSourceIDs: mediaSourceIDs,
                                                    encryptionKeyData: key)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    @discardableResult
    public static func update(
        document: TranscriptDocument, workspace: ProjectWorkspaceState, at projectURL: URL,
        expectedRevision: Int64? = nil, encryptionKeyData: Data? = nil, checkpoint: Bool = false,
        additionalMediaURLs: [UUID: URL] = [:], additionalMediaSourceIDs: Set<UUID> = [],
        undoHistoryData: Data? = nil
    ) throws -> Int64 {
        let workspace = try workspace.validated(for: document)
        if let timeline = document.audioTimeline { _ = try timeline.validated() }
        let database = try Database(url: projectURL, create: false, encryptionKeyData: encryptionKeyData)
        defer { database.close() }
        try database.validateSchema()
        if database.schemaVersion < formatVersion {
            database.close()
            try migrateLegacy(document: document, workspace: workspace, projectURL: projectURL,
                              expectedRevision: expectedRevision, additionalMediaURLs: additionalMediaURLs,
                              undoHistoryData: undoHistoryData)
            return 1
        }
        let nextRevision = try database.transactionWithRevision(expectedRevision: expectedRevision) {
            if !additionalMediaSourceIDs.isEmpty {
                try database.storeMedia(additionalMediaURLs, storage: database.mediaStorage,
                                        knownSourceIDs: additionalMediaSourceIDs)
            }
            let encoded = try database.encodeState(document: portable(document), workspace: workspace)
            if try database.documentDiffers(from: encoded.documentPlain) {
                try database.addHistorySnapshotIfNeeded(force: false)
            }
            try database.store(encoded)
            if let undoHistoryData { try database.storeUndoHistory(undoHistoryData) }
            if checkpoint { try database.addHistorySnapshotIfNeeded(force: true) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: projectURL.path)
        return nextRevision
    }

    public static func open(from projectURL: URL, into transcriptStore: TranscriptStore,
                            passphrase: String? = nil, encryptionKeyData: Data? = nil) throws -> WhisperBridgeProjectSnapshot {
        let database = try Database(url: projectURL, create: false)
        defer { database.close() }
        try database.validateSchema()
        if database.isEncrypted {
            if let encryptionKeyData {
                database.setEncryptionKey(encryptionKeyData)
            } else {
                guard let passphrase else { throw WhisperBridgeProjectError.passwordRequired }
                guard passphrase.count >= 8 else { throw WhisperBridgeProjectError.invalidPassphrase }
                database.setEncryptionKey(try deriveKey(passphrase: passphrase, salt: database.encryptionSalt))
            }
        }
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
            let sourceID = snapshot.document.audioTimeline?.sources.first?.id ?? snapshot.document.id
            snapshot.mediaAssetIDs[sourceID] = asset.id
            snapshot.mediaSourceIDs.insert(sourceID)
        } else if database.schemaVersion >= 2 {
            let durations = Dictionary(uniqueKeysWithValues: (snapshot.document.audioTimeline?.sources ?? []).map { ($0.id, $0.duration) })
            let mediaResult = try database.extractMediaAssets(into: transcriptStore, durations: durations)
            let assets = mediaResult.assets
            snapshot.mediaAssetIDs = assets
            snapshot.missingMediaSourceIDs = mediaResult.missingIDs
            snapshot.missingLinkedMediaSourceIDs = mediaResult.missingLinkedIDs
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

    public static func requiresPassphrase(at projectURL: URL) throws -> Bool {
        let database = try Database(url: projectURL, create: false)
        defer { database.close() }
        try database.validateSchema()
        return database.isEncrypted
    }

    public static func requiresFormatUpgrade(at projectURL: URL) throws -> Bool {
        let database = try Database(url: projectURL, create: false)
        defer { database.close() }
        try database.validateSchema()
        return database.schemaVersion < formatVersion
    }

    public static func saveUndoHistory(_ data: Data?, at projectURL: URL,
                                       expectedRevision: Int64? = nil, encryptionKeyData: Data? = nil) throws -> Int64 {
        let database = try Database(url: projectURL, create: false, encryptionKeyData: encryptionKeyData)
        defer { database.close() }
        try database.validateSchema()
        return try database.transactionWithRevision(expectedRevision: expectedRevision) {
            try database.storeUndoHistory(data)
        }
    }

    public static func history(at projectURL: URL, encryptionKeyData: Data? = nil) throws -> [WhisperBridgeProjectHistoryItem] {
        let database = try Database(url: projectURL, create: false, encryptionKeyData: encryptionKeyData)
        defer { database.close() }
        try database.validateSchema()
        guard database.schemaVersion >= formatVersion else { return [] }
        return try database.historyItems()
    }

    @discardableResult
    public static func restoreHistoryItem(_ id: Int64, at projectURL: URL,
                                          expectedRevision: Int64? = nil,
                                          encryptionKeyData: Data? = nil) throws -> WhisperBridgeProjectSnapshot {
        let database = try Database(url: projectURL, create: false, encryptionKeyData: encryptionKeyData)
        defer { database.close() }
        try database.validateSchema()
        _ = try database.transactionWithRevision(expectedRevision: expectedRevision) {
            try database.restoreHistoryItem(id)
        }
        return try database.loadSnapshot()
    }

    @discardableResult
    public static func relinkMedia(sourceID: UUID, to url: URL, at projectURL: URL,
                                   expectedRevision: Int64? = nil,
                                   encryptionKeyData: Data? = nil) throws -> Int64 {
        let database = try Database(url: projectURL, create: false, encryptionKeyData: encryptionKeyData)
        defer { database.close() }
        try database.validateSchema()
        return try database.transactionWithRevision(expectedRevision: expectedRevision) {
            try database.relinkMedia(sourceID: sourceID, to: url)
        }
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

    private static func migrateLegacy(document: TranscriptDocument, workspace: ProjectWorkspaceState,
                                      projectURL: URL, expectedRevision: Int64?,
                                      additionalMediaURLs: [UUID: URL] = [:],
                                      undoHistoryData: Data? = nil) throws {
        let old = try Database(url: projectURL, create: false)
        defer { old.close() }
        try old.validateSchema()
        if let expectedRevision, old.revision != expectedRevision { old.close(); throw WhisperBridgeProjectError.projectConflict }
        let parent = projectURL.deletingLastPathComponent()
        let staging = parent.appending(path: ".\(projectURL.lastPathComponent).migration-\(UUID().uuidString)", directoryHint: .isDirectory)
        let replacement = parent.appending(path: ".\(projectURL.lastPathComponent).v3-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(at: replacement)
        }
        var media: [UUID: URL] = [:]
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if old.schemaVersion == 1, old.hasMedia {
            let target = staging.appending(path: "legacy-media.\(old.mediaExtension)")
            try old.extractMedia(to: target)
            media[document.audioTimeline?.sources.first?.id ?? document.id] = target
        } else if old.schemaVersion == 2 {
            media = try old.extractEmbeddedMediaAssets(to: staging)
        }
        media.merge(additionalMediaURLs) { _, added in added }
        old.close()
        _ = try create(document: document, workspace: workspace, mediaURLs: media, at: replacement,
                       undoHistoryData: undoHistoryData)
        try preserveMigrationBackup(for: projectURL)
        _ = try FileManager.default.replaceItemAt(projectURL, withItemAt: replacement)
    }

    private static func preserveMigrationBackup(for projectURL: URL) throws {
        let parent = projectURL.deletingLastPathComponent()
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = parent.appending(path: "\(projectURL.lastPathComponent).pre-v3-\(stamp).bak")
        try FileManager.default.copyItem(at: projectURL, to: backup)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        let prefix = "\(projectURL.lastPathComponent).pre-v3-"
        let backups = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "bak" }
            .sorted { lhs, rhs in
                let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return left > right
            }
        for stale in backups.dropFirst(3) { try? FileManager.default.removeItem(at: stale) }
    }

    private static func secureRandomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw WhisperBridgeProjectError.database("Secure random generation failed.") }
        return data
    }

    private static func deriveKey(passphrase: String, salt: Data) throws -> Data {
        let password = Data(passphrase.utf8)
        var result = Data(count: kCCKeySizeAES256)
        let keyLength = result.count
        let status = result.withUnsafeMutableBytes { keyBuffer in
            password.withUnsafeBytes { passwordBuffer in
                salt.withUnsafeBytes { saltBuffer in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBuffer.bindMemory(to: Int8.self).baseAddress, password.count,
                        saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), pbkdf2Rounds,
                        keyBuffer.bindMemory(to: UInt8.self).baseAddress, keyLength
                    )
                }
            }
        }
        guard status == kCCSuccess else { throw WhisperBridgeProjectError.database("Passphrase key derivation failed.") }
        return result
    }

    private final class Database {
        private var handle: OpaquePointer?
        private let url: URL
        private var encryptionKeyData: Data?

        init(url: URL, create: Bool, encryptionKeyData: Data? = nil) throws {
            self.url = url
            self.encryptionKeyData = encryptionKeyData
            let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX | (create ? SQLITE_OPEN_CREATE : 0)
            guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
                let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Unable to open the project."
                sqlite3_close(handle); handle = nil
                throw WhisperBridgeProjectError.database(message)
            }
            sqlite3_busy_timeout(handle, 5_000)
            do {
                try execute("PRAGMA foreign_keys=ON; PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;")
            } catch {
                close()
                throw error
            }
        }

        func close() { if let handle { sqlite3_close(handle); self.handle = nil } }

        func createSchema(encryptionSalt: Data?, mediaStorage: ProjectMediaStorage) throws {
            try execute("""
            CREATE TABLE project_info(id INTEGER PRIMARY KEY CHECK(id=1),format_version INTEGER NOT NULL,media_extension TEXT NOT NULL DEFAULT '',media_size INTEGER NOT NULL DEFAULT 0,media_sha256 TEXT,revision INTEGER NOT NULL DEFAULT 1,encrypted INTEGER NOT NULL DEFAULT 0,encryption_salt BLOB,last_checkpoint REAL NOT NULL DEFAULT 0,media_storage TEXT NOT NULL DEFAULT 'embedded');
            CREATE TABLE state(id INTEGER PRIMARY KEY CHECK(id=1),document_json BLOB NOT NULL,workspace_json BLOB NOT NULL,updated_at REAL NOT NULL);
            CREATE TABLE media_chunks(ordinal INTEGER PRIMARY KEY,data BLOB NOT NULL);
            CREATE TABLE media_assets(source_id TEXT PRIMARY KEY,media_extension TEXT NOT NULL,media_size INTEGER NOT NULL,media_sha256 TEXT NOT NULL,storage_kind TEXT NOT NULL DEFAULT 'embedded',link_data BLOB);
            CREATE TABLE media_asset_chunks(source_id TEXT NOT NULL REFERENCES media_assets(source_id) ON DELETE CASCADE,ordinal INTEGER NOT NULL,data BLOB NOT NULL,PRIMARY KEY(source_id,ordinal));
            CREATE TABLE project_history(id INTEGER PRIMARY KEY AUTOINCREMENT,document_json BLOB NOT NULL,workspace_json BLOB NOT NULL,created_at REAL NOT NULL);
            CREATE TABLE undo_state(id INTEGER PRIMARY KEY CHECK(id=1),state_json BLOB NOT NULL);
            """)
            if let encryptionSalt {
                try run("INSERT INTO project_info(id,format_version,encrypted,encryption_salt,last_checkpoint) VALUES(1,?,?,?,?)",
                        int: formatVersion, int2: 1, blob: encryptionSalt, double: 0)
            } else {
                try execute("INSERT INTO project_info(id,format_version,last_checkpoint) VALUES(1,\(formatVersion),0)")
            }
            try execute("UPDATE project_info SET media_storage='\(mediaStorage.rawValue)' WHERE id=1")
            try execute("PRAGMA user_version=\(formatVersion);")
        }

        func validateSchema() throws {
            let version = Int(try scalarInt("PRAGMA user_version"))
            guard (1...formatVersion).contains(version) else { throw WhisperBridgeProjectError.unsupportedVersion(version) }
            guard try scalarInt("SELECT COUNT(*) FROM project_info WHERE id=1") == 1,
                  try scalarInt("SELECT COUNT(*) FROM state WHERE id=1") == 1 else {
                throw WhisperBridgeProjectError.invalidProject("Required project records are missing.")
            }
        }

        var schemaVersion: Int { Int((try? scalarInt("PRAGMA user_version")) ?? 0) }
        var revision: Int64 { schemaVersion >= 3 ? ((try? scalarInt("SELECT revision FROM project_info WHERE id=1")) ?? 0) : 0 }
        var isEncrypted: Bool { schemaVersion >= 3 && ((try? scalarInt("SELECT encrypted FROM project_info WHERE id=1")) ?? 0) == 1 }
        var mediaStorage: ProjectMediaStorage {
            guard schemaVersion >= 3, let raw = try? scalarText("SELECT media_storage FROM project_info WHERE id=1") else { return .embedded }
            return ProjectMediaStorage(rawValue: raw) ?? .embedded
        }
        var mediaSourceIDs: Set<UUID> {
            get throws {
                guard schemaVersion >= 2 else { return [] }
                let statement = try prepare("SELECT source_id FROM media_assets ORDER BY source_id")
                defer { sqlite3_finalize(statement) }
                var result: Set<UUID> = []
                while sqlite3_step(statement) == SQLITE_ROW {
                    guard let rawID = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: rawID)) else {
                        throw WhisperBridgeProjectError.invalidProject("A media source identifier is invalid.")
                    }
                    result.insert(id)
                }
                return result
            }
        }
        var encryptionSalt: Data {
            guard let handle else { return Data() }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "SELECT encryption_salt FROM project_info WHERE id=1", -1, &statement, nil) == SQLITE_OK,
                  let statement else { return Data() }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let bytes = sqlite3_column_blob(statement, 0) else { return Data() }
            return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        }

        func setEncryptionKey(_ key: Data) { encryptionKeyData = key }

        func transaction(_ operation: () throws -> Void) throws {
            try execute("BEGIN IMMEDIATE")
            do { try operation(); try execute("COMMIT") }
            catch { try? execute("ROLLBACK"); throw error }
        }

        func transactionWithRevision(expectedRevision: Int64?, _ operation: () throws -> Void) throws -> Int64 {
            try execute("BEGIN IMMEDIATE")
            do {
                if isEncrypted, encryptionKeyData == nil { throw WhisperBridgeProjectError.passwordRequired }
                let current = revision
                if let expectedRevision, current != expectedRevision { throw WhisperBridgeProjectError.projectConflict }
                try operation()
                let next = current + 1
                try run("UPDATE project_info SET revision=? WHERE id=1", int64: next)
                try execute("COMMIT")
                return next
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }

        func store(document: TranscriptDocument, workspace: ProjectWorkspaceState) throws {
            try store(encodeState(document: document, workspace: workspace))
        }

        fileprivate struct EncodedState {
            var document: Data
            var workspace: Data
            var documentPlain: Data
        }

        fileprivate func encodeState(document: TranscriptDocument, workspace: ProjectWorkspaceState) throws -> EncodedState {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            let plainDocumentData = try encoder.encode(document)
            let plainWorkspaceData = try encoder.encode(workspace)
            let documentData = try encryptIfNeeded(plainDocumentData)
            let workspaceData = try encryptIfNeeded(plainWorkspaceData)
            guard documentData.count <= maximumJSONBytes, workspaceData.count <= maximumJSONBytes else {
                throw WhisperBridgeProjectError.invalidProject("Project state is too large.")
            }
            return EncodedState(document: documentData, workspace: workspaceData, documentPlain: plainDocumentData)
        }

        func documentDiffers(from encodedDocument: Data) throws -> Bool {
            let statement = try prepare("SELECT document_json FROM state WHERE id=1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let bytes = sqlite3_column_blob(statement, 0) else { return true }
            let stored = try decryptIfNeeded(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
            return stored != encodedDocument
        }

        fileprivate func store(_ state: EncodedState) throws {
            try run("INSERT OR REPLACE INTO state(id,document_json,workspace_json,updated_at) VALUES(1,?,?,?)",
                    blobs: [state.document, state.workspace], double: Date().timeIntervalSince1970)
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
            guard documentSize <= maximumJSONBytes + 64, workspaceSize <= maximumJSONBytes + 64 else { throw WhisperBridgeProjectError.invalidProject("Project state is too large.") }
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            do {
                let documentData = try decryptIfNeeded(Data(bytes: documentBytes, count: documentSize))
                let workspaceData = try decryptIfNeeded(Data(bytes: workspaceBytes, count: workspaceSize))
                let document = try decoder.decode(TranscriptDocument.self, from: documentData)
                let workspace = try decoder.decode(ProjectWorkspaceState.self, from: workspaceData)
                return WhisperBridgeProjectSnapshot(document: document, workspace: try workspace.validated(for: document),
                                                    revision: revision, undoHistoryData: schemaVersion >= 3 ? try loadUndoHistory() : nil,
                                                    mediaSourceIDs: try mediaSourceIDs,
                                                    mediaStorage: mediaStorage,
                                                    encryptionKeyData: encryptionKeyData)
            } catch let error as WhisperBridgeProjectError { throw error }
            catch is CryptoKitError {
                throw WhisperBridgeProjectError.authenticationFailed
            }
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

        func storeMedia(_ sources: [UUID: URL], storage: ProjectMediaStorage, knownSourceIDs: Set<UUID>) throws {
            guard sources.count <= 512, knownSourceIDs.count <= 512 else { throw WhisperBridgeProjectError.mediaTooLarge }
            let existingIDs = try mediaSourceIDs
            let newIDs = knownSourceIDs.subtracting(existingIDs)
            if storage != .transcriptOnly {
                guard Set(sources.keys).isSuperset(of: newIDs) else {
                    throw WhisperBridgeProjectError.invalidProject("A timeline source is missing from the saved media set.")
                }
            }
            if storage == .transcriptOnly {
                for sourceID in newIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                    let source = sources[sourceID]
                    let ext = source.map { String($0.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16)) } ?? ""
                    try insertMediaMetadata(sourceID: sourceID, extension: ext, size: 0,
                                            hash: "omitted", kind: storage.rawValue, linkData: nil)
                }
                return
            }
            var projectSize: Int64 = 0
            if storage == .embedded {
                projectSize = try scalarInt("SELECT COALESCE(SUM(media_size),0) FROM media_assets WHERE storage_kind='embedded'")
            }
            for sourceID in newIDs.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard let source = sources[sourceID] else { continue }
                let values = try source.resourceValues(forKeys: [.fileSizeKey])
                let size = Int64(values.fileSize ?? 0)
                guard size >= 0, size <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                if storage == .embedded {
                    projectSize += size
                    guard projectSize <= WhisperBridgeProjectStore.maximumProjectMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                }
                let ext = source.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16)
                if storage == .linked {
                    let bookmark = try bookmarkData(for: source)
                    try insertMediaMetadata(sourceID: sourceID, extension: String(ext), size: size,
                                            hash: "linked", kind: storage.rawValue,
                                            linkData: try encryptIfNeeded(bookmark))
                    continue
                }
                try insertMediaMetadata(sourceID: sourceID, extension: String(ext), size: size,
                                        hash: "pending", kind: storage.rawValue, linkData: nil)
                let input = try FileHandle(forReadingFrom: source)
                defer { try? input.close() }
                var ordinal = 0; var actual: Int64 = 0; var digest = SHA256()
                while let data = try input.read(upToCount: WhisperBridgeProjectStore.chunkBytes), !data.isEmpty {
                    actual += Int64(data.count); digest.update(data: data)
                    try run("INSERT INTO media_asset_chunks(source_id,ordinal,data) VALUES(?,?,?)",
                            text: sourceID.uuidString, int: ordinal, blob: try encryptIfNeeded(data))
                    ordinal += 1
                }
                guard actual == size else { throw WhisperBridgeProjectError.invalidProject("The source media changed while it was saved.") }
                let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
                let storedHash = try encryptStringIfNeeded(hash)
                try run("UPDATE media_assets SET media_size=?,media_sha256=? WHERE source_id=?",
                        int64: actual, text: [storedHash, sourceID.uuidString])
            }
        }

        fileprivate struct MediaExtractionResult {
            var assets: [UUID: String] = [:]
            var missingIDs: Set<UUID> = []
            var missingLinkedIDs: Set<UUID> = []
        }

        private struct MediaRow {
            var id: UUID
            var ext: String
            var kind: String
            var linkData: Data?
        }

        fileprivate func extractMediaAssets(into store: TranscriptStore, durations: [UUID: Double]) throws -> MediaExtractionResult {
            let rows = try mediaRows()
            var result = MediaExtractionResult()
            let staging = store.directory.appending(path: "library/import-staging", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            for row in rows {
                let sourceID = row.id
                if row.kind == ProjectMediaStorage.transcriptOnly.rawValue {
                    result.missingIDs.insert(sourceID)
                    continue
                }
                if row.kind == ProjectMediaStorage.linked.rawValue {
                    guard let bookmark = row.linkData,
                          let linkedURL = resolvedBookmark(bookmark) else {
                        result.missingIDs.insert(sourceID); result.missingLinkedIDs.insert(sourceID)
                        continue
                    }
                    let scoped = linkedURL.startAccessingSecurityScopedResource()
                    defer { if scoped { linkedURL.stopAccessingSecurityScopedResource() } }
                    do {
                        let asset = try store.importAudio(from: linkedURL, duration: durations[sourceID] ?? 0)
                        result.assets[sourceID] = asset.id
                    } catch {
                        result.missingIDs.insert(sourceID); result.missingLinkedIDs.insert(sourceID)
                    }
                    continue
                }
                let target = staging.appending(path: "project-\(sourceID.uuidString).\(row.ext)")
                defer { try? FileManager.default.removeItem(at: target) }
                try extractMediaAsset(sourceID: sourceID, to: target)
                let asset = try store.importAudio(from: target, duration: durations[sourceID] ?? 0)
                result.assets[sourceID] = asset.id
            }
            return result
        }

        private func mediaRows() throws -> [MediaRow] {
            let query = schemaVersion >= 3
                ? "SELECT source_id,media_extension,storage_kind,link_data FROM media_assets ORDER BY source_id"
                : "SELECT source_id,media_extension,'embedded',NULL FROM media_assets ORDER BY source_id"
            let statement = try prepare(query); defer { sqlite3_finalize(statement) }
            var rows: [MediaRow] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let rawID = sqlite3_column_text(statement, 0), let id = UUID(uuidString: String(cString: rawID)) else {
                    throw WhisperBridgeProjectError.invalidProject("A media source identifier is invalid.")
                }
                let ext = sqlite3_column_text(statement, 1).map { String(cString: $0) } ?? ""
                let kind = sqlite3_column_text(statement, 2).map { String(cString: $0) } ?? "embedded"
                var linkData: Data?
                if sqlite3_column_type(statement, 3) != SQLITE_NULL,
                   let bytes = sqlite3_column_blob(statement, 3) {
                    linkData = try decryptIfNeeded(Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 3))))
                }
                rows.append(MediaRow(id: id, ext: ext, kind: kind, linkData: linkData))
            }
            return rows
        }

        private func resolvedBookmark(_ data: Data) -> URL? {
            var stale = false
            if let url = try? URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale) { return url }
            return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        }

        private func bookmarkData(for url: URL) throws -> Data {
            if let scoped = try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil) { return scoped }
            return try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }

        private func extractMediaAsset(sourceID: UUID, to destination: URL) throws {
            let metadata = try stringRows("SELECT CAST(media_size AS TEXT),media_sha256 FROM media_assets WHERE source_id='\(sourceID.uuidString)' LIMIT 1")
            guard let row = metadata.first, let expectedSize = Int64(row[0]),
                  expectedSize >= 0, expectedSize <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
            FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let output = try FileHandle(forWritingTo: destination); defer { try? output.close() }
            let statement = try prepare("SELECT data FROM media_asset_chunks WHERE source_id=? ORDER BY ordinal")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, sourceID.uuidString, -1, SQLITE_TRANSIENT_PROJECT)
            var actual: Int64 = 0; var digest = SHA256()
            while sqlite3_step(statement) == SQLITE_ROW {
                let count = Int(sqlite3_column_bytes(statement, 0))
                guard let bytes = sqlite3_column_blob(statement, 0), count <= WhisperBridgeProjectStore.chunkBytes else { throw WhisperBridgeProjectError.invalidProject("A media chunk is invalid.") }
                let encrypted = Data(bytes: bytes, count: count)
                let data = try decryptIfNeeded(encrypted)
                actual += Int64(data.count)
                guard actual <= expectedSize, actual <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
                digest.update(data: data); try output.write(contentsOf: data)
            }
            let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
            guard actual == expectedSize, hash == (try decryptStringIfNeeded(row[1])) else { throw WhisperBridgeProjectError.invalidProject("Embedded media failed integrity validation.") }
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

        func extractEmbeddedMediaAssets(to directory: URL) throws -> [UUID: URL] {
            let rows = try stringRows("SELECT source_id,media_extension FROM media_assets ORDER BY source_id")
            var result: [UUID: URL] = [:]
            for row in rows {
                guard let id = UUID(uuidString: row[0]) else { throw WhisperBridgeProjectError.invalidProject("A media source identifier is invalid.") }
                let target = directory.appending(path: "\(id.uuidString).\(row[1])")
                try extractMediaAsset(sourceID: id, to: target)
                result[id] = target
            }
            return result
        }

        func storeUndoHistory(_ data: Data?) throws {
            guard let data, !data.isEmpty else {
                try execute("DELETE FROM undo_state WHERE id=1")
                return
            }
            guard data.count <= maximumJSONBytes else { throw WhisperBridgeProjectError.invalidProject("The saved undo history is too large.") }
            try run("INSERT OR REPLACE INTO undo_state(id,state_json) VALUES(1,?)", blob: try encryptIfNeeded(data))
        }

        private func loadUndoHistory() throws -> Data? {
            let statement = try prepare("SELECT state_json FROM undo_state WHERE id=1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            guard let bytes = sqlite3_column_blob(statement, 0) else { return nil }
            let count = Int(sqlite3_column_bytes(statement, 0))
            guard count <= maximumJSONBytes + 64 else { throw WhisperBridgeProjectError.invalidProject("The saved undo history is too large.") }
            let data = try decryptIfNeeded(Data(bytes: bytes, count: count))
            return data.isEmpty ? nil : data
        }

        func addHistorySnapshotIfNeeded(force: Bool) throws {
            guard schemaVersion >= 3 else { return }
            let now = Date().timeIntervalSince1970
            let last = (try? scalarDouble("SELECT last_checkpoint FROM project_info WHERE id=1")) ?? 0
            if !force, now - last < 60 { return }
            guard let (documentData, workspaceData) = try readStateBlobs() else { return }
            if let (latestDocument, latestWorkspace) = try latestHistoryBlobs(),
               latestDocument == documentData, latestWorkspace == workspaceData {
                try run("UPDATE project_info SET last_checkpoint=? WHERE id=1", double: now)
                return
            }
            try run("INSERT INTO project_history(document_json,workspace_json,created_at) VALUES(?,?,?)",
                    blobs: [try encryptIfNeeded(documentData), try encryptIfNeeded(workspaceData)], double: now)
            try run("UPDATE project_info SET last_checkpoint=? WHERE id=1", double: now)
            try trimHistory()
        }

        func historyItems() throws -> [WhisperBridgeProjectHistoryItem] {
            let statement = try prepare("SELECT id,document_json,created_at FROM project_history ORDER BY created_at DESC,id DESC")
            defer { sqlite3_finalize(statement) }
            var items: [WhisperBridgeProjectHistoryItem] = []
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let bytes = sqlite3_column_blob(statement, 1) else { continue }
                let count = Int(sqlite3_column_bytes(statement, 1))
                let data = try decryptIfNeeded(Data(bytes: bytes, count: count))
                let document = try decoder.decode(TranscriptDocument.self, from: data)
                items.append(.init(id: sqlite3_column_int64(statement, 0),
                                   createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                                   title: document.title, segmentCount: document.segments.count))
            }
            return items
        }

        func restoreHistoryItem(_ id: Int64) throws {
            try addHistorySnapshotIfNeeded(force: true)
            let stored: (Data, Data) = try {
                let statement = try prepare("SELECT document_json,workspace_json FROM project_history WHERE id=?")
                defer { sqlite3_finalize(statement) }
                sqlite3_bind_int64(statement, 1, id)
                guard sqlite3_step(statement) == SQLITE_ROW,
                      let documentBytes = sqlite3_column_blob(statement, 0),
                      let workspaceBytes = sqlite3_column_blob(statement, 1) else {
                    throw WhisperBridgeProjectError.invalidProject("The selected recovery version is unavailable.")
                }
                return (
                    try decryptIfNeeded(Data(bytes: documentBytes, count: Int(sqlite3_column_bytes(statement, 0)))),
                    try decryptIfNeeded(Data(bytes: workspaceBytes, count: Int(sqlite3_column_bytes(statement, 1))))
                )
            }()
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            let restoredDocument = try decoder.decode(TranscriptDocument.self, from: stored.0)
            let restoredWorkspace = try decoder.decode(ProjectWorkspaceState.self, from: stored.1).validated(for: restoredDocument)
            try store(document: restoredDocument, workspace: restoredWorkspace)
            try storeUndoHistory(nil)
        }

        func relinkMedia(sourceID: UUID, to url: URL) throws {
            let values = try url.resourceValues(forKeys: [.fileSizeKey])
            let size = Int64(values.fileSize ?? 0)
            guard size >= 0, size <= WhisperBridgeProjectStore.maximumMediaBytes else { throw WhisperBridgeProjectError.mediaTooLarge }
            let bookmark = try bookmarkData(for: url)
            let ext = String(url.pathExtension.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(16))
            let statement = try prepare("UPDATE media_assets SET media_extension=?,media_size=?,media_sha256='linked',storage_kind='linked',link_data=? WHERE source_id=?")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, ext, -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_int64(statement, 2, size)
            let encoded = try encryptIfNeeded(bookmark)
            _ = encoded.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(encoded.count), SQLITE_TRANSIENT_PROJECT) }
            sqlite3_bind_text(statement, 4, sourceID.uuidString, -1, SQLITE_TRANSIENT_PROJECT)
            guard sqlite3_step(statement) == SQLITE_DONE, sqlite3_changes(handle) == 1 else {
                throw WhisperBridgeProjectError.invalidProject("The selected audio source is not part of this project.")
            }
            let chunkCleanup = try prepare("DELETE FROM media_asset_chunks WHERE source_id=?")
            defer { sqlite3_finalize(chunkCleanup) }
            sqlite3_bind_text(chunkCleanup, 1, sourceID.uuidString, -1, SQLITE_TRANSIENT_PROJECT)
            guard sqlite3_step(chunkCleanup) == SQLITE_DONE else { throw dbError() }
        }

        private func readStateBlobs() throws -> (Data, Data)? {
            let statement = try prepare("SELECT document_json,workspace_json FROM state WHERE id=1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let documentBytes = sqlite3_column_blob(statement, 0),
                  let workspaceBytes = sqlite3_column_blob(statement, 1) else { return nil }
            let document = try decryptIfNeeded(Data(bytes: documentBytes, count: Int(sqlite3_column_bytes(statement, 0))))
            let workspace = try decryptIfNeeded(Data(bytes: workspaceBytes, count: Int(sqlite3_column_bytes(statement, 1))))
            return (document, workspace)
        }

        private func latestHistoryBlobs() throws -> (Data, Data)? {
            let statement = try prepare("SELECT document_json,workspace_json FROM project_history ORDER BY id DESC LIMIT 1")
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW,
                  let documentBytes = sqlite3_column_blob(statement, 0),
                  let workspaceBytes = sqlite3_column_blob(statement, 1) else { return nil }
            return (
                try decryptIfNeeded(Data(bytes: documentBytes, count: Int(sqlite3_column_bytes(statement, 0)))),
                try decryptIfNeeded(Data(bytes: workspaceBytes, count: Int(sqlite3_column_bytes(statement, 1))))
            )
        }

        private func trimHistory() throws {
            while true {
                let count = try scalarInt("SELECT COUNT(*) FROM project_history")
                let bytes = try scalarInt("SELECT COALESCE(SUM(length(document_json)+length(workspace_json)),0) FROM project_history")
                guard count > Int64(WhisperBridgeProjectStore.maximumHistoryEntries)
                        || bytes > Int64(WhisperBridgeProjectStore.maximumHistoryBytes) else { break }
                try execute("DELETE FROM project_history WHERE id=(SELECT MIN(id) FROM project_history)")
            }
        }

        private func insertMediaMetadata(sourceID: UUID, extension ext: String, size: Int64,
                                         hash: String, kind: String, linkData: Data?) throws {
            let statement = try prepare("INSERT INTO media_assets(source_id,media_extension,media_size,media_sha256,storage_kind,link_data) VALUES(?,?,?,?,?,?)")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, sourceID.uuidString, -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_text(statement, 2, ext, -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_int64(statement, 3, size)
            sqlite3_bind_text(statement, 4, hash, -1, SQLITE_TRANSIENT_PROJECT)
            sqlite3_bind_text(statement, 5, kind, -1, SQLITE_TRANSIENT_PROJECT)
            if let linkData {
                _ = linkData.withUnsafeBytes { sqlite3_bind_blob(statement, 6, $0.baseAddress, Int32(linkData.count), SQLITE_TRANSIENT_PROJECT) }
            } else { sqlite3_bind_null(statement, 6) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func encryptIfNeeded(_ data: Data) throws -> Data {
            guard let encryptionKeyData else { return data }
            do {
                guard let combined = try AES.GCM.seal(data, using: SymmetricKey(data: encryptionKeyData)).combined else {
                    throw WhisperBridgeProjectError.database("Project encryption failed.")
                }
                return combined
            }
            catch { throw WhisperBridgeProjectError.database("Project encryption failed.") }
        }

        private func decryptIfNeeded(_ data: Data) throws -> Data {
            guard let encryptionKeyData else {
                if isEncrypted { throw WhisperBridgeProjectError.passwordRequired }
                return data
            }
            do {
                let box = try AES.GCM.SealedBox(combined: data)
                return try AES.GCM.open(box, using: SymmetricKey(data: encryptionKeyData))
            } catch { throw WhisperBridgeProjectError.authenticationFailed }
        }

        private func encryptStringIfNeeded(_ value: String) throws -> String {
            guard encryptionKeyData != nil else { return value }
            return try encryptIfNeeded(Data(value.utf8)).base64EncodedString()
        }

        private func decryptStringIfNeeded(_ value: String) throws -> String {
            guard encryptionKeyData != nil else { return value }
            guard let data = Data(base64Encoded: value) else { throw WhisperBridgeProjectError.authenticationFailed }
            guard let value = String(data: try decryptIfNeeded(data), encoding: .utf8) else { throw WhisperBridgeProjectError.authenticationFailed }
            return value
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

        private func scalarDouble(_ sql: String) throws -> Double {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { throw dbError() }
            return sqlite3_column_double(statement, 0)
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

        private func run(_ sql: String, blob: Data) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(blob.count), SQLITE_TRANSIENT_PROJECT) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, int: Int, int2: Int, blob: Data, double: Double) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(int))
            sqlite3_bind_int64(statement, 2, Int64(int2))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 3, $0.baseAddress, Int32(blob.count), SQLITE_TRANSIENT_PROJECT) }
            sqlite3_bind_double(statement, 4, double)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, int64: Int64) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, int64)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw dbError() }
        }

        private func run(_ sql: String, double: Double) throws {
            let statement = try prepare(sql); defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, double)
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
