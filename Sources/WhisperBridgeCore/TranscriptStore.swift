import CryptoKit
import AVFoundation
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private struct LibraryBackupManifest: Codable {
    let schemaVersion: Int
    let createdAt: Date
    let databaseSHA256: String
    let entryCount: Int
}

public final class TranscriptStore: @unchecked Sendable {
    public static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let override = environment["WHISPERBRIDGE_DATA_DIR"] { return URL(fileURLWithPath: override, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LM Studio/WhisperBridge", directoryHint: .isDirectory)
    }

    public let directory: URL
    public let databaseURL: URL
    private let lock = NSRecursiveLock()
    private var database: OpaquePointer?

    public init(directory: URL = TranscriptStore.defaultDirectory(), readOnly: Bool = false) throws {
        self.directory = directory
        databaseURL = directory.appending(path: "library-v1.sqlite3")
        if !readOnly {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let databaseExisted = FileManager.default.fileExists(atPath: databaseURL.path)
        let openFlags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard (!readOnly || databaseExisted), sqlite3_open_v2(databaseURL.path, &database, openFlags, nil) == SQLITE_OK else {
            throw TranscriptCoreError.database("The SQLite file could not be opened.")
        }
        if readOnly {
            guard try query("PRAGMA integrity_check").first?.string(0) == "ok",
                  try query("PRAGMA user_version").first?.int(0) == 8 else {
                throw TranscriptCoreError.invalidArchive("The Library backup database is invalid or uses an unsupported version.")
            }
        } else if databaseExisted {
            do {
                guard try query("PRAGMA integrity_check").first?.string(0) == "ok" else { throw TranscriptCoreError.database("SQLite integrity check failed.") }
            } catch {
                try recoverCorruptDatabase()
            }
        }
        try execute("PRAGMA foreign_keys=ON")
        try execute("PRAGMA busy_timeout=5000")
        if !readOnly {
            try execute("PRAGMA journal_mode=WAL")
            try migrate()
        }
    }

    deinit { sqlite3_close(database) }

    public func save(_ document: TranscriptDocument, batchJobID: UUID? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let metadata = try json(document.legacyMetadata)
            let options = try json(document.decodingOptions)
            let translations = try json(document.translationTracks ?? [])
            let audioTimeline = try document.audioTimeline.map(json) ?? ""
            try run(
                """
                INSERT INTO transcripts(id,title,source_filename,audio_asset_id,duration,detected_language,model_id,model_revision,
                source_start,source_end,timestamp_granularity,decoding_json,created_at,updated_at,legacy_metadata_json,translations_json,
                library_name,is_favorite,trashed_at,audio_timeline_json)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET title=excluded.title,source_filename=excluded.source_filename,
                audio_asset_id=excluded.audio_asset_id,duration=excluded.duration,detected_language=excluded.detected_language,
                model_id=excluded.model_id,model_revision=excluded.model_revision,source_start=excluded.source_start,
                source_end=excluded.source_end,timestamp_granularity=excluded.timestamp_granularity,
                decoding_json=excluded.decoding_json,updated_at=excluded.updated_at,legacy_metadata_json=excluded.legacy_metadata_json,
                translations_json=excluded.translations_json,audio_timeline_json=excluded.audio_timeline_json
                """,
                [.text(document.id.uuidString), .text(document.title), .text(document.sourceFilename), .optionalText(document.audioAssetID),
                 .double(document.duration), .optionalText(document.detectedLanguage), .text(document.modelID), .text(document.modelRevision),
                 .optionalDouble(document.sourceRange?.start), .optionalDouble(document.sourceRange?.end), .text(document.timestampGranularity.rawValue),
                 .text(options), .double(document.createdAt.timeIntervalSince1970), .double(document.updatedAt.timeIntervalSince1970), .text(metadata), .text(translations),
                 .text(document.title), .bool(false), .optionalDouble(nil), .text(audioTimeline)]
            )
            let libraryName = try query("SELECT library_name FROM transcripts WHERE id=?", [.text(document.id.uuidString)]).first?.string(0) ?? document.title
            try run("INSERT OR IGNORE INTO library_entries(transcript_id) VALUES(?)", [.text(document.id.uuidString)])
            try run("DELETE FROM transcript_audio_assets WHERE transcript_id=?", [.text(document.id.uuidString)])
            let linkedAssets = Set((document.audioTimeline?.sources.compactMap(\.assetID) ?? []) + [document.audioAssetID].compactMap { $0 })
            for assetID in linkedAssets {
                try run("INSERT INTO transcript_audio_assets(transcript_id,asset_id) VALUES(?,?)",
                        [.text(document.id.uuidString), .text(assetID)])
            }
            try run("DELETE FROM speakers WHERE transcript_id=?", [.text(document.id.uuidString)])
            try run("DELETE FROM segments WHERE transcript_id=?", [.text(document.id.uuidString)])
            try run("DELETE FROM transcript_fts WHERE transcript_id=?", [.text(document.id.uuidString)])
            for (index, speaker) in document.speakers.enumerated() {
                try run("INSERT INTO speakers(id,transcript_id,name,color_index,ordinal) VALUES(?,?,?,?,?)",
                        [.text(speaker.id.uuidString), .text(document.id.uuidString), .text(speaker.name), .int(speaker.colorIndex), .int(index)])
            }
            let speakerNames = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.name) })
            for (index, segment) in document.segments.enumerated() {
                try run(
                    "INSERT INTO segments(id,transcript_id,ordinal,start_time,end_time,speaker_id,raw_text,edited_text,is_deleted,fillers_hidden,overlap,timing_approximate,is_favorite,audio_anchor_json,speaker_confidence,transcription_needs_review) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    [.text(segment.id.uuidString), .text(document.id.uuidString), .int(index), .double(segment.start), .double(segment.end),
                     .optionalText(segment.speakerID?.uuidString), .text(segment.rawText), .text(segment.editedText), .bool(segment.isDeleted),
                     .bool(segment.fillersHidden), .bool(segment.hasOverlappingSpeech), .bool(segment.timingIsApproximate), .bool(segment.isFavorite),
                     .text(try segment.audioAnchor.map(json) ?? ""), .optionalDouble(segment.speakerAssignmentConfidence),
                     .bool(segment.transcriptionNeedsReview)]
                )
                for (wordIndex, word) in segment.words.enumerated() {
                    try run("INSERT INTO words(id,segment_id,ordinal,start_time,end_time,raw_text,is_filler) VALUES(?,?,?,?,?,?,?)",
                            [.text(word.id.uuidString), .text(segment.id.uuidString), .int(wordIndex), .optionalDouble(word.start),
                             .optionalDouble(word.end), .text(word.rawText), .bool(word.isFiller)])
                }
                if !segment.isDeleted {
                    try run("INSERT INTO transcript_fts(transcript_id,segment_id,title,text,speaker) VALUES(?,?,?,?,?)",
                            [.text(document.id.uuidString), .text(segment.id.uuidString), .text(libraryName), .text(segment.displayText),
                             .text(segment.speakerID.flatMap { speakerNames[$0] } ?? "")])
                }
            }
            if let batchJobID {
                try run(
                    "INSERT INTO batch_transcription_jobs(job_id,transcript_id) VALUES(?,?) ON CONFLICT(job_id) DO UPDATE SET transcript_id=excluded.transcript_id",
                    [.text(batchJobID.uuidString), .text(document.id.uuidString)]
                )
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Returns a transcript committed for a batch job, including the narrow
    /// crash window after the transcript transaction and before queue cleanup.
    public func batchTranscriptID(for jobID: UUID) throws -> UUID? {
        lock.lock(); defer { lock.unlock() }
        guard let value = try query("SELECT transcript_id FROM batch_transcription_jobs WHERE job_id=?", [.text(jobID.uuidString)]).first?.string(0) else { return nil }
        return UUID(uuidString: value)
    }

    public func load(id: UUID) throws -> TranscriptDocument? {
        lock.lock(); defer { lock.unlock() }
        let rows = try query("SELECT title,source_filename,audio_asset_id,duration,detected_language,model_id,model_revision,source_start,source_end,timestamp_granularity,decoding_json,created_at,updated_at,legacy_metadata_json,translations_json,audio_timeline_json FROM transcripts WHERE id=?", [.text(id.uuidString)])
        guard let row = rows.first else { return nil }
        let speakers = try query("SELECT id,name,color_index FROM speakers WHERE transcript_id=? ORDER BY ordinal", [.text(id.uuidString)]).compactMap { item -> TranscriptSpeaker? in
            guard let uuid = UUID(uuidString: item.string(0)) else { return nil }
            return TranscriptSpeaker(id: uuid, name: item.string(1), colorIndex: item.int(2))
        }
        let segments = try query("SELECT id,start_time,end_time,speaker_id,raw_text,edited_text,is_deleted,fillers_hidden,overlap,timing_approximate,is_favorite,audio_anchor_json,speaker_confidence,transcription_needs_review FROM segments WHERE transcript_id=? ORDER BY ordinal", [.text(id.uuidString)]).compactMap { item -> TranscriptSegment? in
            guard let segmentID = UUID(uuidString: item.string(0)) else { return nil }
            let words = (try? query("SELECT id,start_time,end_time,raw_text,is_filler FROM words WHERE segment_id=? ORDER BY ordinal", [.text(segmentID.uuidString)]))?.compactMap { word -> TranscriptWord? in
                guard let wordID = UUID(uuidString: word.string(0)) else { return nil }
                return TranscriptWord(id: wordID, start: word.optionalDouble(1), end: word.optionalDouble(2), rawText: word.string(3), isFiller: word.bool(4))
            } ?? []
            let anchor = item.string(11).isEmpty ? nil : try? decode(TranscriptAudioAnchor.self, item.string(11))
            return TranscriptSegment(id: segmentID, start: item.double(1), end: item.double(2), speakerID: UUID(uuidString: item.optionalString(3) ?? ""), rawText: item.string(4), editedText: item.string(5), words: words, isDeleted: item.bool(6), fillersHidden: item.bool(7), hasOverlappingSpeech: item.bool(8), timingIsApproximate: item.bool(9), isFavorite: item.bool(10), audioAnchor: anchor, speakerAssignmentConfidence: item.optionalDouble(12), transcriptionNeedsReview: item.bool(13))
        }
        let options = (try? decode(WhisperDecodingOptions.self, row.string(10))) ?? DecodingPreset.balanced.options
        let metadata = (try? decode([String: String].self, row.string(13))) ?? [:]
        let translations = (try? decode([TranscriptTranslationTrack].self, row.string(14))) ?? []
        let audioTimeline = row.string(15).isEmpty ? nil : try? decode(AudioTimeline.self, row.string(15))
        let sourceRange = row.optionalDouble(7).flatMap { start in row.optionalDouble(8).map { TranscriptTimeRange(start: start, end: $0) } }
        return TranscriptDocument(id: id, title: row.string(0), sourceFilename: row.string(1), audioAssetID: row.optionalString(2), duration: row.double(3), detectedLanguage: row.optionalString(4), modelID: row.string(5), modelRevision: row.string(6), sourceRange: sourceRange, timestampGranularity: TimestampGranularity(rawValue: row.string(9)) ?? .segment, decodingOptions: options, speakers: speakers, segments: segments, createdAt: Date(timeIntervalSince1970: row.double(11)), updatedAt: Date(timeIntervalSince1970: row.double(12)), legacyMetadata: metadata, translationTracks: translations, audioTimeline: audioTimeline)
    }

    public func list(limit: Int = 200, offset: Int = 0) throws -> [TranscriptSummary] {
        try list(LibraryQuery(limit: limit, offset: offset))
    }

    public func list(_ libraryQuery: LibraryQuery) throws -> [TranscriptSummary] {
        lock.lock(); defer { lock.unlock() }
        var predicates: [String] = []
        var values: [Value] = []
        switch libraryQuery.scope {
        case .active: predicates.append("t.trashed_at IS NULL")
        case .trash: predicates.append("t.trashed_at IS NOT NULL")
        case .all: break
        }
        if let transcriptIDs = libraryQuery.transcriptIDs {
            if transcriptIDs.isEmpty {
                predicates.append("0=1")
            } else {
                let placeholders = Array(repeating: "?", count: transcriptIDs.count).joined(separator: ",")
                predicates.append("t.id IN (\(placeholders))")
                values.append(contentsOf: transcriptIDs.map { .text($0.uuidString) })
            }
        }
        if libraryQuery.favoritesOnly { predicates.append("t.is_favorite=1") }
        if libraryQuery.pinnedOnly { predicates.append("le.is_pinned=1") }
        if libraryQuery.recentOnly { predicates.append("le.last_opened_at IS NOT NULL") }
        if let collectionID = libraryQuery.collectionID {
            predicates.append("EXISTS(SELECT 1 FROM transcript_collections tc WHERE tc.transcript_id=t.id AND tc.collection_id=? )")
            values.append(.text(collectionID.uuidString))
        }
        if let tagID = libraryQuery.tagID {
            predicates.append("EXISTS(SELECT 1 FROM transcript_tags tt WHERE tt.transcript_id=t.id AND tt.tag_id=? )")
            values.append(.text(tagID.uuidString))
        }
        if let workflowStatus = libraryQuery.workflowStatus {
            predicates.append("le.workflow_status=?")
            values.append(.text(workflowStatus.rawValue))
        }
        if let language = libraryQuery.language, !language.isEmpty {
            predicates.append("t.detected_language=? COLLATE NOCASE")
            values.append(.text(language))
        }
        if let minimumDuration = libraryQuery.minimumDuration, minimumDuration.isFinite, minimumDuration >= 0 {
            predicates.append("t.duration>=?")
            values.append(.double(minimumDuration))
        }
        if let maximumDuration = libraryQuery.maximumDuration, maximumDuration.isFinite, maximumDuration >= 0 {
            predicates.append("t.duration<=?")
            values.append(.double(maximumDuration))
        }
        if let hasManagedAudio = libraryQuery.hasManagedAudio {
            predicates.append(hasManagedAudio
                ? "EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.transcript_id=t.id)"
                : "NOT EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.transcript_id=t.id)")
        }
        let searchText = libraryQuery.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !searchText.isEmpty {
            predicates.append("(t.library_name LIKE ? ESCAPE '\\' COLLATE NOCASE OR t.source_filename LIKE ? ESCAPE '\\' COLLATE NOCASE OR le.notes LIKE ? ESCAPE '\\' COLLATE NOCASE OR le.custom_fields_json LIKE ? ESCAPE '\\' COLLATE NOCASE OR EXISTS(SELECT 1 FROM transcript_tags tt JOIN library_tags lt ON lt.id=tt.tag_id WHERE tt.transcript_id=t.id AND lt.name LIKE ? ESCAPE '\\' COLLATE NOCASE) OR EXISTS(SELECT 1 FROM transcript_collections tc JOIN library_collections lc ON lc.id=tc.collection_id WHERE tc.transcript_id=t.id AND lc.name LIKE ? ESCAPE '\\' COLLATE NOCASE))")
            let escaped = searchText
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            values.append(.text("%\(escaped)%"))
            values.append(.text("%\(escaped)%"))
            values.append(.text("%\(escaped)%"))
            values.append(.text("%\(escaped)%"))
            values.append(.text("%\(escaped)%"))
            values.append(.text("%\(escaped)%"))
        }
        if let expression = Self.ftsExpression(libraryQuery.contentText, column: "text") {
            predicates.append("EXISTS(SELECT 1 FROM transcript_fts WHERE transcript_fts MATCH ? AND transcript_fts.transcript_id=t.id)")
            values.append(.text(expression))
        }
        if let expression = Self.ftsExpression(libraryQuery.speakerText, column: "speaker") {
            predicates.append("EXISTS(SELECT 1 FROM transcript_fts WHERE transcript_fts MATCH ? AND transcript_fts.transcript_id=t.id)")
            values.append(.text(expression))
        }
        let whereClause = predicates.isEmpty ? "" : "WHERE " + predicates.joined(separator: " AND ")
        let sortColumn: String
        switch libraryQuery.sort.field {
        case .name: sortColumn = "t.library_name COLLATE NOCASE"
        case .createdAt: sortColumn = "t.created_at"
        case .updatedAt: sortColumn = "t.updated_at"
        case .duration: sortColumn = "t.duration"
        case .language: sortColumn = "COALESCE(t.detected_language,'') COLLATE NOCASE"
        case .speakerCount: sortColumn = "(SELECT COUNT(*) FROM speakers sp WHERE sp.transcript_id=t.id)"
        case .audioSize: sortColumn = "COALESCE((SELECT SUM(a.size_bytes) FROM transcript_audio_assets ta JOIN audio_assets a ON a.id=ta.asset_id WHERE ta.transcript_id=t.id),0)"
        case .lastOpenedAt: sortColumn = "COALESCE(le.last_opened_at,0)"
        }
        let direction = libraryQuery.sort.direction == .ascending ? "ASC" : "DESC"
        values.append(.int(max(1, min(libraryQuery.limit, 500))))
        values.append(.int(max(0, libraryQuery.offset)))
        let rows = try query(
            "SELECT t.id,t.library_name,t.source_filename,t.duration,t.created_at,t.updated_at,t.is_favorite,t.trashed_at,EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.transcript_id=t.id),le.is_pinned,le.last_opened_at,le.workflow_status,t.detected_language,(SELECT COUNT(*) FROM speakers sp WHERE sp.transcript_id=t.id),(SELECT SUM(a.size_bytes) FROM transcript_audio_assets ta JOIN audio_assets a ON a.id=ta.asset_id WHERE ta.transcript_id=t.id),a.sample_rate,a.channels,a.bit_depth,a.codec FROM transcripts t JOIN library_entries le ON le.transcript_id=t.id LEFT JOIN audio_assets a ON a.id=(SELECT ta.asset_id FROM transcript_audio_assets ta WHERE ta.transcript_id=t.id ORDER BY ta.asset_id LIMIT 1) \(whereClause) ORDER BY \(sortColumn) \(direction),t.id ASC LIMIT ? OFFSET ?",
            values
        )
        let identifiers = rows.map { $0.string(0) }
        var speakersByTranscript: [String: [String]] = [:]
        var tagsByTranscript: [String: [String]] = [:]
        var collectionsByTranscript: [String: [String]] = [:]
        if !identifiers.isEmpty {
            let placeholders = Array(repeating: "?", count: identifiers.count).joined(separator: ",")
            let speakerRows = try query(
                "SELECT transcript_id,name FROM speakers WHERE transcript_id IN (\(placeholders)) ORDER BY transcript_id,ordinal",
                identifiers.map(Value.text)
            )
            for speaker in speakerRows { speakersByTranscript[speaker.string(0), default: []].append(speaker.string(1)) }
            let tagRows = try query(
                "SELECT tt.transcript_id,lt.name FROM transcript_tags tt JOIN library_tags lt ON lt.id=tt.tag_id WHERE tt.transcript_id IN (\(placeholders)) ORDER BY lt.name COLLATE NOCASE",
                identifiers.map(Value.text)
            )
            for tag in tagRows { tagsByTranscript[tag.string(0), default: []].append(tag.string(1)) }
            let collectionRows = try query(
                "SELECT tc.transcript_id,lc.name FROM transcript_collections tc JOIN library_collections lc ON lc.id=tc.collection_id WHERE tc.transcript_id IN (\(placeholders)) ORDER BY lc.name COLLATE NOCASE",
                identifiers.map(Value.text)
            )
            for collection in collectionRows { collectionsByTranscript[collection.string(0), default: []].append(collection.string(1)) }
        }
        return rows.compactMap { row in
            let identifier = row.string(0)
            guard let id = UUID(uuidString: identifier) else { return nil }
            return TranscriptSummary(
                id: id, title: row.string(1), sourceFilename: row.string(2), duration: row.double(3),
                createdAt: Date(timeIntervalSince1970: row.double(4)), updatedAt: Date(timeIntervalSince1970: row.double(5)),
                speakerNames: speakersByTranscript[identifier] ?? [], isFavorite: row.bool(6),
                trashedAt: row.optionalDouble(7).map(Date.init(timeIntervalSince1970:)), hasManagedAudio: row.bool(8),
                isPinned: row.bool(9), lastOpenedAt: row.optionalDouble(10).map(Date.init(timeIntervalSince1970:)),
                workflowStatus: LibraryWorkflowStatus(rawValue: row.string(11)) ?? .inProgress,
                tags: tagsByTranscript[identifier] ?? [], collectionNames: collectionsByTranscript[identifier] ?? [],
                detectedLanguage: row.optionalString(12), speakerCount: row.int(13), audioSize: row.optionalInt64(14),
                audioSampleRate: row.optionalDouble(15), audioChannels: row.values[16].map { Int($0 as? Int64 ?? 0) },
                audioBitDepth: row.values[17].map { Int($0 as? Int64 ?? 0) }, audioCodec: row.optionalString(18)
            )
        }
    }

    public func search(_ queryText: String, speaker: String? = nil, limit: Int = 50, scope: LibraryScope = .active) throws -> [TranscriptSearchResult] {
        lock.lock(); defer { lock.unlock() }
        let terms = queryText.split(whereSeparator: \.isWhitespace).map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }.joined(separator: " AND ")
        guard !terms.isEmpty || !(speaker?.isEmpty ?? true) else { return [] }
        let match = terms.isEmpty ? "speaker:\"\((speaker ?? "").replacingOccurrences(of: "\"", with: "\"\""))\"" : terms + (speaker.map { " AND speaker:\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" } ?? "")
        let sql = """
        SELECT f.transcript_id,f.segment_id,t.library_name,s.name,
        snippet(transcript_fts,3,'‹','›','…',18),g.start_time,bm25(transcript_fts)
        FROM transcript_fts f JOIN transcripts t ON t.id=f.transcript_id
        JOIN segments g ON g.id=f.segment_id LEFT JOIN speakers s ON s.id=g.speaker_id
        WHERE transcript_fts MATCH ? AND
        CASE ? WHEN 'active' THEN t.trashed_at IS NULL WHEN 'trash' THEN t.trashed_at IS NOT NULL ELSE 1 END
        ORDER BY bm25(transcript_fts),t.updated_at DESC LIMIT ?
        """
        return try query(sql, [.text(match), .text(scope.rawValue), .int(max(1, min(limit, 200)))]).compactMap { row in
            guard let transcriptID = UUID(uuidString: row.string(0)), let segmentID = UUID(uuidString: row.string(1)) else { return nil }
            return TranscriptSearchResult(transcriptID: transcriptID, segmentID: segmentID, title: row.string(2), speakerName: row.optionalString(3), snippet: row.string(4), start: row.double(5), rank: row.double(6))
        }
    }

    public func delete(id: UUID) throws {
        try deletePermanently(id: id)
    }

    public func rename(id: UUID, to name: String) throws {
        lock.lock(); defer { lock.unlock() }
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(normalized.count) else {
            throw TranscriptCoreError.invalidSetting("Library names must contain from 1 through 200 characters.")
        }
        try execute("BEGIN IMMEDIATE")
        do {
            guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(id.uuidString)]).first != nil else {
                throw TranscriptCoreError.database("The Library entry no longer exists.")
            }
            let now = Date().timeIntervalSince1970
            try run("UPDATE transcripts SET library_name=?,updated_at=? WHERE id=?", [.text(normalized), .double(now), .text(id.uuidString)])
            try run("UPDATE transcript_fts SET title=? WHERE transcript_id=?", [.text(normalized), .text(id.uuidString)])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func setFavorite(_ favorite: Bool, for id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(id.uuidString)]).first != nil else {
            throw TranscriptCoreError.database("The Library entry no longer exists.")
        }
        try run("UPDATE transcripts SET is_favorite=?,updated_at=? WHERE id=?", [.bool(favorite), .double(Date().timeIntervalSince1970), .text(id.uuidString)])
    }

    public func collections() throws -> [LibraryCollection] {
        lock.lock(); defer { lock.unlock() }
        return try query("SELECT id,name,color,created_at FROM library_collections ORDER BY name COLLATE NOCASE,id", []).compactMap { row in
            guard let id = UUID(uuidString: row.string(0)) else { return nil }
            return LibraryCollection(id: id, name: row.string(1), color: row.string(2), createdAt: Date(timeIntervalSince1970: row.double(3)))
        }
    }

    @discardableResult
    public func createCollection(name: String, color: String = "blue") throws -> LibraryCollection {
        let collection = LibraryCollection(name: try validatedLibraryLabel(name), color: color)
        lock.lock(); defer { lock.unlock() }
        try run("INSERT INTO library_collections(id,name,color,created_at) VALUES(?,?,?,?)", [
            .text(collection.id.uuidString), .text(collection.name), .text(collection.color), .double(collection.createdAt.timeIntervalSince1970)
        ])
        return collection
    }

    public func renameCollection(id: UUID, to name: String, color: String? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        guard try query("SELECT 1 FROM library_collections WHERE id=?", [.text(id.uuidString)]).first != nil else {
            throw TranscriptCoreError.database("The Library collection no longer exists.")
        }
        if let color {
            try run("UPDATE library_collections SET name=?,color=? WHERE id=?", [.text(try validatedLibraryLabel(name)), .text(color), .text(id.uuidString)])
        } else {
            try run("UPDATE library_collections SET name=? WHERE id=?", [.text(try validatedLibraryLabel(name)), .text(id.uuidString)])
        }
    }

    public func deleteCollection(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try run("DELETE FROM library_collections WHERE id=?", [.text(id.uuidString)])
    }

    public func collectionUndoSnapshot(id: UUID) throws -> LibraryCollectionUndoSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let row = try query("SELECT id,name,color,created_at FROM library_collections WHERE id=?", [.text(id.uuidString)]).first,
              let collectionID = UUID(uuidString: row.string(0)) else { return nil }
        let collection = LibraryCollection(id: collectionID, name: row.string(1), color: row.string(2),
                                           createdAt: Date(timeIntervalSince1970: row.double(3)))
        let transcriptIDs = Set(try query("SELECT transcript_id FROM transcript_collections WHERE collection_id=?", [.text(id.uuidString)])
            .compactMap { UUID(uuidString: $0.string(0)) })
        return LibraryCollectionUndoSnapshot(collection: collection, transcriptIDs: transcriptIDs)
    }

    public func restoreCollectionUndoSnapshot(_ snapshot: LibraryCollectionUndoSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let collection = snapshot.collection
            try run("INSERT OR REPLACE INTO library_collections(id,name,color,created_at) VALUES(?,?,?,?)", [
                .text(collection.id.uuidString), .text(try validatedLibraryLabel(collection.name)),
                .text(collection.color), .double(collection.createdAt.timeIntervalSince1970)
            ])
            for transcriptID in snapshot.transcriptIDs {
                try run("INSERT OR IGNORE INTO transcript_collections(transcript_id,collection_id) VALUES(?,?)", [
                    .text(transcriptID.uuidString), .text(collection.id.uuidString)
                ])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func tags() throws -> [LibraryTag] {
        lock.lock(); defer { lock.unlock() }
        return try query("SELECT id,name,color FROM library_tags ORDER BY name COLLATE NOCASE,id", []).compactMap { row in
            guard let id = UUID(uuidString: row.string(0)) else { return nil }
            return LibraryTag(id: id, name: row.string(1), color: row.string(2))
        }
    }

    @discardableResult
    public func createTag(name: String, color: String = "gray") throws -> LibraryTag {
        let tag = LibraryTag(name: try validatedLibraryLabel(name), color: color)
        lock.lock(); defer { lock.unlock() }
        try run("INSERT INTO library_tags(id,name,color) VALUES(?,?,?)", [.text(tag.id.uuidString), .text(tag.name), .text(tag.color)])
        return tag
    }

    public func renameTag(id: UUID, to name: String, color: String? = nil) throws {
        lock.lock(); defer { lock.unlock() }
        guard try query("SELECT 1 FROM library_tags WHERE id=?", [.text(id.uuidString)]).first != nil else {
            throw TranscriptCoreError.database("The Library tag no longer exists.")
        }
        if let color {
            try run("UPDATE library_tags SET name=?,color=? WHERE id=?", [.text(try validatedLibraryLabel(name)), .text(color), .text(id.uuidString)])
        } else {
            try run("UPDATE library_tags SET name=? WHERE id=?", [.text(try validatedLibraryLabel(name)), .text(id.uuidString)])
        }
    }

    public func deleteTag(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try run("DELETE FROM library_tags WHERE id=?", [.text(id.uuidString)])
    }

    public func tagUndoSnapshot(id: UUID) throws -> LibraryTagUndoSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard let row = try query("SELECT id,name,color FROM library_tags WHERE id=?", [.text(id.uuidString)]).first,
              let tagID = UUID(uuidString: row.string(0)) else { return nil }
        let tag = LibraryTag(id: tagID, name: row.string(1), color: row.string(2))
        let transcriptIDs = Set(try query("SELECT transcript_id FROM transcript_tags WHERE tag_id=?", [.text(id.uuidString)])
            .compactMap { UUID(uuidString: $0.string(0)) })
        return LibraryTagUndoSnapshot(tag: tag, transcriptIDs: transcriptIDs)
    }

    public func restoreTagUndoSnapshot(_ snapshot: LibraryTagUndoSnapshot) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let tag = snapshot.tag
            try run("INSERT OR REPLACE INTO library_tags(id,name,color) VALUES(?,?,?)", [
                .text(tag.id.uuidString), .text(try validatedLibraryLabel(tag.name)), .text(tag.color)
            ])
            for transcriptID in snapshot.transcriptIDs {
                try run("INSERT OR IGNORE INTO transcript_tags(transcript_id,tag_id) VALUES(?,?)", [
                    .text(transcriptID.uuidString), .text(tag.id.uuidString)
                ])
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func restoreLibraryEntryUndoSnapshots(_ snapshots: [LibraryEntryUndoSnapshot]) throws {
        guard snapshots.count <= 10_000 else { throw TranscriptCoreError.invalidArchive("Too many Library entries were included in the undo operation.") }
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            for snapshot in snapshots {
                let name = try validatedLibraryLabel(snapshot.name)
                let fields = snapshot.metadata.customFields.reduce(into: [String: String]()) { result, pair in
                    let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
                    let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty, !value.isEmpty { result[String(key.prefix(100))] = String(value.prefix(2_000)) }
                }
                try run("UPDATE transcripts SET library_name=?,is_favorite=?,trashed_at=?,updated_at=? WHERE id=?", [
                    .text(name), .bool(snapshot.isFavorite), .optionalDouble(snapshot.trashedAt?.timeIntervalSince1970),
                    .double(Date().timeIntervalSince1970), .text(snapshot.id.uuidString)
                ])
                guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(snapshot.id.uuidString)]).first != nil else {
                    throw TranscriptCoreError.database("A Library entry needed by this undo operation no longer exists.")
                }
                try run("UPDATE transcript_fts SET title=? WHERE transcript_id=?", [.text(name), .text(snapshot.id.uuidString)])
                try run("UPDATE library_entries SET workflow_status=?,notes=?,custom_fields_json=?,is_pinned=?,last_opened_at=? WHERE transcript_id=?", [
                    .text(snapshot.metadata.workflowStatus.rawValue), .text(String(snapshot.metadata.notes.prefix(10_000))),
                    .text(try json(fields)), .bool(snapshot.metadata.isPinned),
                    .optionalDouble(snapshot.metadata.lastOpenedAt?.timeIntervalSince1970), .text(snapshot.id.uuidString)
                ])
                try run("DELETE FROM transcript_tags WHERE transcript_id=?", [.text(snapshot.id.uuidString)])
                for tagID in snapshot.tagIDs {
                    try run("INSERT INTO transcript_tags(transcript_id,tag_id) VALUES(?,?)", [.text(snapshot.id.uuidString), .text(tagID.uuidString)])
                }
                try run("DELETE FROM transcript_collections WHERE transcript_id=?", [.text(snapshot.id.uuidString)])
                for collectionID in snapshot.collectionIDs {
                    try run("INSERT INTO transcript_collections(transcript_id,collection_id) VALUES(?,?)", [.text(snapshot.id.uuidString), .text(collectionID.uuidString)])
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Applies organization, metadata, and optional batch renames atomically.
    public func organizeEntries(
        _ transcriptIDs: [UUID],
        collectionIDs: Set<UUID>,
        tagIDs: Set<UUID>,
        workflowStatus: LibraryWorkflowStatus? = nil,
        pinned: Bool? = nil,
        customFieldKey: String? = nil,
        customFieldValue: String? = nil,
        renames: [UUID: String] = [:]
    ) throws {
        let identifiers = Array(Set(transcriptIDs))
        var normalizedRenames: [UUID: String] = [:]
        for (id, name) in renames { normalizedRenames[id] = try validatedLibraryLabel(name) }
        let fieldKey = customFieldKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedFieldKey = fieldKey.flatMap { $0.isEmpty ? nil : String($0.prefix(100)) }

        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            for transcriptID in identifiers {
                guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(transcriptID.uuidString)]).first != nil else { continue }
                try run("DELETE FROM transcript_collections WHERE transcript_id=?", [.text(transcriptID.uuidString)])
                for collectionID in collectionIDs {
                    try run("INSERT INTO transcript_collections(transcript_id,collection_id) VALUES(?,?)", [.text(transcriptID.uuidString), .text(collectionID.uuidString)])
                }
                try run("DELETE FROM transcript_tags WHERE transcript_id=?", [.text(transcriptID.uuidString)])
                for tagID in tagIDs {
                    try run("INSERT INTO transcript_tags(transcript_id,tag_id) VALUES(?,?)", [.text(transcriptID.uuidString), .text(tagID.uuidString)])
                }

                if workflowStatus != nil || pinned != nil || normalizedFieldKey != nil,
                   var metadata = try libraryMetadata(id: transcriptID) {
                    if let workflowStatus { metadata.workflowStatus = workflowStatus }
                    if let pinned { metadata.isPinned = pinned }
                    if let normalizedFieldKey {
                        let value = customFieldValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        if value.isEmpty { metadata.customFields.removeValue(forKey: normalizedFieldKey) }
                        else { metadata.customFields[normalizedFieldKey] = String(value.prefix(2_000)) }
                    }
                    try updateLibraryMetadata(id: transcriptID, metadata: metadata)
                }

                if let name = normalizedRenames[transcriptID] {
                    try run("UPDATE transcripts SET library_name=?,updated_at=? WHERE id=?", [.text(name), .double(Date().timeIntervalSince1970), .text(transcriptID.uuidString)])
                    try run("UPDATE transcript_fts SET title=? WHERE transcript_id=?", [.text(name), .text(transcriptID.uuidString)])
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func setCollections(_ collectionIDs: Set<UUID>, for transcriptIDs: [UUID]) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            for transcriptID in Set(transcriptIDs) {
                guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(transcriptID.uuidString)]).first != nil else { continue }
                try run("DELETE FROM transcript_collections WHERE transcript_id=?", [.text(transcriptID.uuidString)])
                for collectionID in collectionIDs {
                    try run("INSERT INTO transcript_collections(transcript_id,collection_id) VALUES(?,?)", [.text(transcriptID.uuidString), .text(collectionID.uuidString)])
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func setTags(_ tagIDs: Set<UUID>, for transcriptIDs: [UUID]) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            for transcriptID in Set(transcriptIDs) {
                guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(transcriptID.uuidString)]).first != nil else { continue }
                try run("DELETE FROM transcript_tags WHERE transcript_id=?", [.text(transcriptID.uuidString)])
                for tagID in tagIDs {
                    try run("INSERT INTO transcript_tags(transcript_id,tag_id) VALUES(?,?)", [.text(transcriptID.uuidString), .text(tagID.uuidString)])
                }
            }
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    public func libraryMetadata(id: UUID) throws -> LibraryEntryMetadata? {
        lock.lock(); defer { lock.unlock() }
        guard let row = try query("SELECT workflow_status,notes,custom_fields_json,is_pinned,last_opened_at FROM library_entries WHERE transcript_id=?", [.text(id.uuidString)]).first else { return nil }
        return LibraryEntryMetadata(
            workflowStatus: LibraryWorkflowStatus(rawValue: row.string(0)) ?? .inProgress,
            notes: row.string(1), customFields: (try? decode([String: String].self, row.string(2))) ?? [:],
            isPinned: row.bool(3), lastOpenedAt: row.optionalDouble(4).map(Date.init(timeIntervalSince1970:))
        )
    }

    public func updateLibraryMetadata(id: UUID, metadata: LibraryEntryMetadata) throws {
        lock.lock(); defer { lock.unlock() }
        guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(id.uuidString)]).first != nil else {
            throw TranscriptCoreError.database("The Library entry no longer exists.")
        }
        let fields = metadata.customFields.reduce(into: [String: String]()) { result, pair in
            let key = pair.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty, !value.isEmpty { result[String(key.prefix(100))] = String(value.prefix(2_000)) }
        }
        try run("UPDATE library_entries SET workflow_status=?,notes=?,custom_fields_json=?,is_pinned=? WHERE transcript_id=?", [
            .text(metadata.workflowStatus.rawValue), .text(String(metadata.notes.prefix(10_000))), .text(try json(fields)),
            .bool(metadata.isPinned), .text(id.uuidString)
        ])
    }

    public func setPinned(_ pinned: Bool, for transcriptIDs: [UUID]) throws {
        lock.lock(); defer { lock.unlock() }
        for id in Set(transcriptIDs) {
            try run("UPDATE library_entries SET is_pinned=? WHERE transcript_id=?", [.bool(pinned), .text(id.uuidString)])
        }
    }

    public func recordOpened(id: UUID, at date: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        try run("UPDATE library_entries SET last_opened_at=? WHERE transcript_id=?", [.double(date.timeIntervalSince1970), .text(id.uuidString)])
    }

    public func savedSearches() throws -> [LibrarySavedSearch] {
        lock.lock(); defer { lock.unlock() }
        return try query("SELECT id,name,query_json,created_at FROM library_saved_searches ORDER BY name COLLATE NOCASE,id", []).compactMap { row in
            guard let id = UUID(uuidString: row.string(0)), let query = try? decode(LibraryQuery.self, row.string(2)) else { return nil }
            return LibrarySavedSearch(id: id, name: row.string(1), query: query, createdAt: Date(timeIntervalSince1970: row.double(3)))
        }
    }

    @discardableResult
    public func saveSearch(name: String, query: LibraryQuery, id: UUID = UUID()) throws -> LibrarySavedSearch {
        let saved = LibrarySavedSearch(id: id, name: try validatedLibraryLabel(name), query: query)
        lock.lock(); defer { lock.unlock() }
        try run("INSERT INTO library_saved_searches(id,name,query_json,created_at) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,query_json=excluded.query_json", [
            .text(saved.id.uuidString), .text(saved.name), .text(try json(saved.query)), .double(saved.createdAt.timeIntervalSince1970)
        ])
        return saved
    }

    public func deleteSavedSearch(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try run("DELETE FROM library_saved_searches WHERE id=?", [.text(id.uuidString)])
    }

    public func restoreSavedSearch(_ saved: LibrarySavedSearch) throws {
        lock.lock(); defer { lock.unlock() }
        try run("INSERT OR REPLACE INTO library_saved_searches(id,name,query_json,created_at) VALUES(?,?,?,?)", [
            .text(saved.id.uuidString), .text(try validatedLibraryLabel(saved.name)),
            .text(try json(saved.query)), .double(saved.createdAt.timeIntervalSince1970)
        ])
    }

    public func entriesUsingSameAudio(as id: UUID) throws -> [TranscriptSummary] {
        lock.lock(); defer { lock.unlock() }
        let assetIDs = try query("SELECT asset_id FROM transcript_audio_assets WHERE transcript_id=?", [.text(id.uuidString)]).map { $0.string(0) }
        guard !assetIDs.isEmpty else { return [] }
        let placeholders = Array(repeating: "?", count: assetIDs.count).joined(separator: ",")
        let matches = try query(
            "SELECT DISTINCT transcript_id FROM transcript_audio_assets WHERE asset_id IN (\(placeholders)) AND transcript_id<>?",
            assetIDs.map(Value.text) + [.text(id.uuidString)]
        ).compactMap { UUID(uuidString: $0.string(0)) }
        let orderedMatches = matches.sorted { $0.uuidString < $1.uuidString }
        var results: [TranscriptSummary] = []
        for start in stride(from: 0, to: orderedMatches.count, by: 500) {
            let end = min(start + 500, orderedMatches.count)
            results.append(contentsOf: try list(LibraryQuery(scope: .all, transcriptIDs: Array(orderedMatches[start..<end]), limit: 500)))
        }
        return results.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    @discardableResult
    public func duplicate(id: UUID, name: String? = nil) throws -> TranscriptDocument {
        lock.lock(); defer { lock.unlock() }
        guard var source = try load(id: id) else {
            throw TranscriptCoreError.database("The Library entry no longer exists.")
        }
        let currentName = try query("SELECT library_name FROM transcripts WHERE id=?", [.text(id.uuidString)]).first?.string(0) ?? source.title
        let duplicateName = (name ?? "\(currentName) Copy").trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...200).contains(duplicateName.count) else {
            throw TranscriptCoreError.invalidSetting("Library names must contain from 1 through 200 characters.")
        }

        let speakerIDs = Dictionary(uniqueKeysWithValues: source.speakers.map { ($0.id, UUID()) })
        let segmentIDs = Dictionary(uniqueKeysWithValues: source.segments.map { ($0.id, UUID()) })
        source.id = UUID()
        source.speakers = source.speakers.map {
            TranscriptSpeaker(id: speakerIDs[$0.id]!, name: $0.name, colorIndex: $0.colorIndex)
        }
        source.segments = source.segments.map { segment in
            TranscriptSegment(
                id: segmentIDs[segment.id]!, start: segment.start, end: segment.end,
                speakerID: segment.speakerID.flatMap { speakerIDs[$0] }, rawText: segment.rawText,
                editedText: segment.editedText,
                words: segment.words.map { TranscriptWord(start: $0.start, end: $0.end, rawText: $0.rawText, isFiller: $0.isFiller) },
                isDeleted: segment.isDeleted, fillersHidden: segment.fillersHidden,
                hasOverlappingSpeech: segment.hasOverlappingSpeech, timingIsApproximate: segment.timingIsApproximate,
                isFavorite: segment.isFavorite, speakerAssignmentConfidence: segment.speakerAssignmentConfidence,
                transcriptionNeedsReview: segment.transcriptionNeedsReview
            )
        }
        source.translationTracks = source.translationTracks?.map { track in
            TranscriptTranslationTrack(
                language: track.language, backend: track.backend,
                segments: track.segments.compactMap { segment in
                    guard let sourceSegmentID = segmentIDs[segment.sourceSegmentID] else { return nil }
                    return TranscriptTranslationSegment(sourceSegmentID: sourceSegmentID, text: segment.text)
                }
            )
        }
        let now = Date()
        source.createdAt = now
        source.updatedAt = now
        try save(source)
        do {
            try rename(id: source.id, to: duplicateName)
            try copyLibraryOrganization(from: id, to: source.id)
        } catch {
            try? deletePermanently(id: source.id)
            throw error
        }
        return source
    }

    public func moveToTrash(id: UUID, at date: Date = Date()) throws {
        try setTrashDate(date, for: id)
    }

    public func restore(id: UUID) throws {
        try setTrashDate(nil, for: id)
    }

    public func emptyTrash(olderThan cutoff: Date? = nil) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let timeFilter = cutoff == nil ? "" : " AND trashed_at<=?"
        let values: [Value] = cutoff.map { [.double($0.timeIntervalSince1970)] } ?? []
        let identifiers = try query("SELECT id FROM transcripts WHERE trashed_at IS NOT NULL\(timeFilter)", values).compactMap { UUID(uuidString: $0.string(0)) }
        guard !identifiers.isEmpty else { return 0 }
        let assetFilter = cutoff == nil ? "" : " AND t.trashed_at<=?"
        let assets = try query("SELECT DISTINCT a.id,a.relative_path FROM transcripts t JOIN transcript_audio_assets ta ON ta.transcript_id=t.id JOIN audio_assets a ON a.id=ta.asset_id WHERE t.trashed_at IS NOT NULL\(assetFilter)", values)
        var filesToRemove: [URL] = []
        try execute("BEGIN IMMEDIATE")
        do {
            for id in identifiers {
                try run("DELETE FROM transcripts WHERE id=?", [.text(id.uuidString)])
                try run("DELETE FROM transcript_fts WHERE transcript_id=?", [.text(id.uuidString)])
            }
            for asset in assets where try query("SELECT 1 FROM transcript_audio_assets WHERE asset_id=? LIMIT 1", [.text(asset.string(0))]).isEmpty {
                try run("DELETE FROM audio_assets WHERE id=?", [.text(asset.string(0))])
                filesToRemove.append(directory.appending(path: asset.string(1)))
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        // The authoritative records are already removed. A failed best-effort
        // unlink leaves only an unreferenced file, never a broken live entry.
        for file in filesToRemove { try? FileManager.default.removeItem(at: file) }
        return identifiers.count
    }

    public func entryInfo(id: UUID) throws -> LibraryEntryInfo? {
        lock.lock(); defer { lock.unlock() }
        let sql = """
        SELECT t.library_name,t.source_filename,t.duration,t.created_at,t.updated_at,t.detected_language,
        t.model_id,t.model_revision,t.is_favorite,t.trashed_at,a.relative_path,a.size_bytes,
        le.workflow_status,le.notes,le.custom_fields_json,le.is_pinned,le.last_opened_at,
        a.sample_rate,a.channels,a.bit_depth,a.codec,
        (SELECT COUNT(*) FROM segments g WHERE g.transcript_id=t.id)
        FROM transcripts t JOIN library_entries le ON le.transcript_id=t.id
        LEFT JOIN audio_assets a ON a.id=(SELECT ta.asset_id FROM transcript_audio_assets ta WHERE ta.transcript_id=t.id ORDER BY ta.asset_id LIMIT 1)
        WHERE t.id=?
        """
        guard let row = try query(sql, [.text(id.uuidString)]).first else { return nil }
        let speakers = try query("SELECT name FROM speakers WHERE transcript_id=? ORDER BY ordinal", [.text(id.uuidString)]).map { $0.string(0) }
        let tags = try query("SELECT lt.id,lt.name,lt.color FROM transcript_tags tt JOIN library_tags lt ON lt.id=tt.tag_id WHERE tt.transcript_id=? ORDER BY lt.name COLLATE NOCASE", [.text(id.uuidString)]).compactMap { value -> LibraryTag? in
            guard let tagID = UUID(uuidString: value.string(0)) else { return nil }
            return LibraryTag(id: tagID, name: value.string(1), color: value.string(2))
        }
        let collections = try query("SELECT lc.id,lc.name,lc.color,lc.created_at FROM transcript_collections tc JOIN library_collections lc ON lc.id=tc.collection_id WHERE tc.transcript_id=? ORDER BY lc.name COLLATE NOCASE", [.text(id.uuidString)]).compactMap { value -> LibraryCollection? in
            guard let collectionID = UUID(uuidString: value.string(0)) else { return nil }
            return LibraryCollection(id: collectionID, name: value.string(1), color: value.string(2), createdAt: Date(timeIntervalSince1970: value.double(3)))
        }
        let candidateAudioURL = row.optionalString(10).map { directory.appending(path: $0) }
        let availableAudioURL = candidateAudioURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        return LibraryEntryInfo(
            id: id, name: row.string(0), sourceFilename: row.string(1), duration: row.double(2),
            createdAt: Date(timeIntervalSince1970: row.double(3)), updatedAt: Date(timeIntervalSince1970: row.double(4)),
            detectedLanguage: row.optionalString(5), modelID: row.string(6), modelRevision: row.string(7),
            speakerNames: speakers, segmentCount: row.int(21), isFavorite: row.bool(8),
            trashedAt: row.optionalDouble(9).map(Date.init(timeIntervalSince1970:)),
            audioURL: availableAudioURL, audioSize: row.optionalInt64(11),
            metadata: LibraryEntryMetadata(
                workflowStatus: LibraryWorkflowStatus(rawValue: row.string(12)) ?? .inProgress,
                notes: row.string(13), customFields: (try? decode([String: String].self, row.string(14))) ?? [:],
                isPinned: row.bool(15), lastOpenedAt: row.optionalDouble(16).map(Date.init(timeIntervalSince1970:))
            ), tags: tags, collections: collections,
            audioSampleRate: row.optionalDouble(17), audioChannels: row.values[18].map { Int($0 as? Int64 ?? 0) },
            audioBitDepth: row.values[19].map { Int($0 as? Int64 ?? 0) }, audioCodec: row.optionalString(20)
        )
    }

    public func deletePermanently(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        var filesToRemove: [URL] = []
        try execute("BEGIN IMMEDIATE")
        do {
            let assets = try query("SELECT a.id,a.relative_path FROM transcript_audio_assets ta JOIN audio_assets a ON a.id=ta.asset_id WHERE ta.transcript_id=?", [.text(id.uuidString)])
            try run("DELETE FROM transcripts WHERE id=?", [.text(id.uuidString)])
            try run("DELETE FROM transcript_fts WHERE transcript_id=?", [.text(id.uuidString)])
            for asset in assets where try query("SELECT 1 FROM transcript_audio_assets WHERE asset_id=? LIMIT 1", [.text(asset.string(0))]).isEmpty {
                try run("DELETE FROM audio_assets WHERE id=?", [.text(asset.string(0))])
                filesToRemove.append(directory.appending(path: asset.string(1)))
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        // Keep the database result authoritative. Failure to unlink cannot
        // corrupt a surviving entry and can be reclaimed by later maintenance.
        for file in filesToRemove { try? FileManager.default.removeItem(at: file) }
    }

    private func setTrashDate(_ date: Date?, for id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard try query("SELECT 1 FROM transcripts WHERE id=?", [.text(id.uuidString)]).first != nil else {
            throw TranscriptCoreError.database("The Library entry no longer exists.")
        }
        try run(
            "UPDATE transcripts SET trashed_at=?,updated_at=? WHERE id=?",
            [.optionalDouble(date?.timeIntervalSince1970), .double(Date().timeIntervalSince1970), .text(id.uuidString)]
        )
    }

    public func importAudio(from source: URL, duration: Double) throws -> (id: String, url: URL) {
        lock.lock(); defer { lock.unlock() }
        let assetDirectory = directory.appending(path: "library/audio", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: assetDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let digest = try sha256(source)
        let audioMetadata = Self.inspectAudioMetadata(source)
        let ext = source.pathExtension.lowercased()
        let filename = ext.isEmpty ? digest : "\(digest).\(ext)"
        let destination = assetDirectory.appending(path: filename)
        if !FileManager.default.fileExists(atPath: destination.path) {
            let values = try source.resourceValues(forKeys: [.fileSizeKey])
            let required = Int64(values.fileSize ?? 0)
            let resourceCapacity = try assetDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            let attributesCapacity = (try? FileManager.default.attributesOfFileSystem(forPath: assetDirectory.path)[.systemFreeSize] as? NSNumber)?.int64Value
            let capacity = resourceCapacity.volumeAvailableCapacityForImportantUsage
                ?? resourceCapacity.volumeAvailableCapacity.map(Int64.init)
                ?? attributesCapacity
            if let capacity, capacity > 0, capacity < required + 64 * 1_048_576 {
                throw TranscriptCoreError.audioCopy("There is not enough free disk space.")
            }
            let partial = assetDirectory.appending(path: ".\(filename).partial-\(UUID().uuidString)")
            do {
                try FileManager.default.copyItem(at: source, to: partial)
                guard try sha256(partial) == digest else { throw TranscriptCoreError.audioCopy("The copied file failed verification.") }
                try FileManager.default.moveItem(at: partial, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: partial)
                throw error
            }
        }
        let size = (try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        try run("INSERT INTO audio_assets(id,sha256,relative_path,original_name,size_bytes,duration,sample_rate,channels,bit_depth,codec) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET original_name=excluded.original_name,sample_rate=COALESCE(audio_assets.sample_rate,excluded.sample_rate),channels=COALESCE(audio_assets.channels,excluded.channels),bit_depth=COALESCE(audio_assets.bit_depth,excluded.bit_depth),codec=COALESCE(audio_assets.codec,excluded.codec)",
                [.text(digest), .text(digest), .text("library/audio/\(filename)"), .text(source.lastPathComponent), .int64(size), .double(duration),
                 .optionalDouble(audioMetadata.sampleRate), .optionalInt(audioMetadata.channels), .optionalInt(audioMetadata.bitDepth), .optionalText(audioMetadata.codec)])
        return (digest, destination)
    }

    private static func inspectAudioMetadata(_ url: URL) -> (sampleRate: Double?, channels: Int?, bitDepth: Int?, codec: String?) {
        guard let file = try? AVAudioFile(forReading: url) else { return (nil, nil, nil, nil) }
        let format = file.fileFormat
        let settings = format.settings
        let bitDepth = (settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue ?? {
            switch format.commonFormat {
            case .pcmFormatInt16: 16
            case .pcmFormatInt32, .pcmFormatFloat32: 32
            case .pcmFormatFloat64: 64
            default: 0
            }
        }()
        let formatID = (settings[AVFormatIDKey] as? NSNumber)?.uint32Value
        let codec = formatID.flatMap { value -> String? in
            let bytes = [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
            return String(bytes: bytes, encoding: .macOSRoman)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (format.sampleRate, Int(format.channelCount), bitDepth == 0 ? nil : bitDepth, codec)
    }

    public func audioURL(assetID: String) throws -> URL? {
        try query("SELECT relative_path FROM audio_assets WHERE id=?", [.text(assetID)]).first.map { directory.appending(path: $0.string(0)) }
    }

    public func storageSummary() throws -> LibraryStorageSummary {
        lock.lock(); defer { lock.unlock() }
        let totals = try query("SELECT COUNT(*),(SELECT COUNT(*) FROM transcripts WHERE trashed_at IS NOT NULL) FROM transcripts", []).first
        let assets = try query(
            "SELECT a.relative_path,a.size_bytes,(SELECT COUNT(*) FROM transcript_audio_assets ta WHERE ta.asset_id=a.id),EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.asset_id=a.id) OR EXISTS(SELECT 1 FROM transcripts t WHERE t.audio_asset_id=a.id) FROM audio_assets a",
            []
        )
        let referencedPaths = Set(try query(
            "SELECT a.relative_path FROM audio_assets a WHERE EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.asset_id=a.id) OR EXISTS(SELECT 1 FROM transcripts t WHERE t.audio_asset_id=a.id)", []
        ).map { directory.appending(path: $0.string(0)).standardizedFileURL.path })
        var missing = 0
        var shared = 0
        var bytes: Int64 = 0
        for asset in assets {
            bytes += asset.optionalInt64(1) ?? 0
            if asset.bool(3) && !FileManager.default.fileExists(atPath: directory.appending(path: asset.string(0)).path) { missing += 1 }
            if asset.int(2) > 1 { shared += 1 }
        }
        let audioDirectory = directory.appending(path: "library/audio", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(
            at: audioDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )) ?? []
        let orphaned = files.filter { file in
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            return values?.isRegularFile == true && values?.isSymbolicLink != true
                && !referencedPaths.contains(file.standardizedFileURL.path)
        }.count
        let unusedMissingAssetRows = assets.filter { asset in
            !asset.bool(3) && !FileManager.default.fileExists(atPath: directory.appending(path: asset.string(0)).path)
        }.count
        return LibraryStorageSummary(
            entryCount: totals?.int(0) ?? 0, trashedEntryCount: totals?.int(1) ?? 0,
            managedAudioBytes: bytes, assetCount: assets.count, missingAssetCount: missing,
            sharedAssetCount: shared, orphanedAssetCount: orphaned + unusedMissingAssetRows
        )
    }

    public func cleanupOrphanedAudioFiles() throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let rows = try query(
            "SELECT relative_path FROM audio_assets a WHERE EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.asset_id=a.id) OR EXISTS(SELECT 1 FROM transcripts t WHERE t.audio_asset_id=a.id)", []
        )
        let known = Set(rows.map { directory.appending(path: $0.string(0)).standardizedFileURL.path })
        let audioDirectory = directory.appending(path: "library/audio", directoryHint: .isDirectory)
        var removed = 0
        let directoryValues = try? audioDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if directoryValues?.isDirectory == true, directoryValues?.isSymbolicLink != true {
            let files = try FileManager.default.contentsOfDirectory(at: audioDirectory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            for file in files {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true,
                      !known.contains(file.standardizedFileURL.path) else { continue }
                try FileManager.default.removeItem(at: file)
                removed += 1
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM audio_assets WHERE NOT EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.asset_id=audio_assets.id) AND NOT EXISTS(SELECT 1 FROM transcripts t WHERE t.audio_asset_id=audio_assets.id)")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
        return removed
    }

    public func createBackup(at destination: URL) throws {
        lock.lock(); defer { lock.unlock() }
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else {
            throw TranscriptCoreError.invalidSetting("Choose a new destination for the Library backup.")
        }
        try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).partial-\(UUID().uuidString)", directoryHint: .isDirectory)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let rootPath = directory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
            let audioRows = try query(
                "SELECT a.relative_path,a.sha256 FROM audio_assets a WHERE EXISTS(SELECT 1 FROM transcript_audio_assets ta WHERE ta.asset_id=a.id) OR EXISTS(SELECT 1 FROM transcripts t WHERE t.audio_asset_id=a.id)", []
            )
            for row in audioRows {
                let relativePath = row.string(0)
                let source = directory.appending(path: relativePath)
                let resolvedPath = source.resolvingSymlinksInPath().standardizedFileURL.path
                let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard Self.isManagedAudioRelativePath(relativePath), resolvedPath.hasPrefix(rootPath),
                      values?.isRegularFile == true, values?.isSymbolicLink != true,
                      try sha256(source) == row.string(1) else {
                    throw TranscriptCoreError.database("Managed audio failed verification; the Library backup was not created.")
                }
                let destinationAudio = staging.appending(path: relativePath)
                try manager.createDirectory(at: destinationAudio.deletingLastPathComponent(), withIntermediateDirectories: true)
                try manager.copyItem(at: source, to: destinationAudio)
                guard try sha256(destinationAudio) == row.string(1) else {
                    throw TranscriptCoreError.database("Managed audio changed while the Library backup was being created.")
                }
            }
            var logFrames: Int32 = 0
            var checkpointedFrames: Int32 = 0
            guard sqlite3_wal_checkpoint_v2(database, nil, SQLITE_CHECKPOINT_FULL, &logFrames, &checkpointedFrames) == SQLITE_OK else { throw dbError() }
            let backupDatabase = staging.appending(path: "library-v1.sqlite3")
            var targetDatabase: OpaquePointer?
            guard sqlite3_open_v2(backupDatabase.path, &targetDatabase, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
                  let targetDatabase,
                  let backup = sqlite3_backup_init(targetDatabase, "main", database, "main") else {
                if let targetDatabase { sqlite3_close(targetDatabase) }
                throw TranscriptCoreError.database("A consistent Library database snapshot could not be created.")
            }
            let stepResult = sqlite3_backup_step(backup, -1)
            let finishResult = sqlite3_backup_finish(backup)
            // A published backup is a standalone file, so it cannot depend on
            // the source database's WAL or shared-memory sidecars.
            let journalModeResult = sqlite3_exec(targetDatabase, "PRAGMA journal_mode=DELETE", nil, nil, nil)
            let closeResult = sqlite3_close(targetDatabase)
            guard stepResult == SQLITE_DONE, finishResult == SQLITE_OK,
                  journalModeResult == SQLITE_OK, closeResult == SQLITE_OK else {
                throw TranscriptCoreError.database("The Library database snapshot could not be completed.")
            }
            let count = try query("SELECT COUNT(*) FROM transcripts", []).first?.int(0) ?? 0
            let manifest = LibraryBackupManifest(schemaVersion: 1, createdAt: Date(), databaseSHA256: try sha256(backupDatabase), entryCount: count)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: staging.appending(path: "manifest.json"), options: .atomic)
            try manager.moveItem(at: staging, to: destination)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    /// Restores a backup by adding independent copies of its entries. Existing
    /// Library records are never overwritten or deleted.
    public func restoreBackup(from backupDirectory: URL) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let manifestURL = backupDirectory.appending(path: "manifest.json")
        let databaseURL = backupDirectory.appending(path: "library-v1.sqlite3")
        let manifest: LibraryBackupManifest
        do { manifest = try JSONDecoder().decode(LibraryBackupManifest.self, from: Data(contentsOf: manifestURL)) }
        catch { throw TranscriptCoreError.invalidArchive("The Library backup manifest could not be read.") }
        guard manifest.schemaVersion == 1, try sha256(databaseURL) == manifest.databaseSHA256 else {
            throw TranscriptCoreError.invalidArchive("The Library backup failed its integrity check.")
        }
        let sourceStore = try TranscriptStore(directory: backupDirectory, readOnly: true)
        let sourceCollections = try sourceStore.collections()
        let sourceTags = try sourceStore.tags()
        var summaries: [TranscriptSummary] = []
        var offset = 0
        while true {
            let page = try sourceStore.list(LibraryQuery(scope: .all, limit: 500, offset: offset))
            summaries += page
            if page.count < 500 { break }
            offset += page.count
        }
        guard summaries.count == manifest.entryCount else {
            throw TranscriptCoreError.invalidArchive("The Library backup entry count does not match its manifest.")
        }
        var restoredIDs: [UUID] = []
        var createdCollectionIDs: [UUID] = []
        var createdTagIDs: [UUID] = []
        var collectionMap: [UUID: UUID] = [:]
        var tagMap: [UUID: UUID] = [:]
        do {
            for sourceCollection in sourceCollections {
                let target: LibraryCollection
                if let existing = try collections().first(where: { $0.name.caseInsensitiveCompare(sourceCollection.name) == .orderedSame }) {
                    target = existing
                } else {
                    target = try createCollection(name: sourceCollection.name, color: sourceCollection.color)
                    createdCollectionIDs.append(target.id)
                }
                collectionMap[sourceCollection.id] = target.id
            }
            for sourceTag in sourceTags {
                let target: LibraryTag
                if let existing = try tags().first(where: { $0.name.caseInsensitiveCompare(sourceTag.name) == .orderedSame }) {
                    target = existing
                } else {
                    target = try createTag(name: sourceTag.name, color: sourceTag.color)
                    createdTagIDs.append(target.id)
                }
                tagMap[sourceTag.id] = target.id
            }
            for summary in summaries {
                guard let sourceDocument = try sourceStore.load(id: summary.id) else { continue }
                var restored = Self.reidentifiedCopy(sourceDocument)
                var audioMap: [String: String] = [:]
                let assetIDs = Set(([restored.audioAssetID].compactMap { $0 }) + (restored.audioTimeline?.sources.compactMap(\.assetID) ?? []))
                for assetID in assetIDs {
                    guard let audioURL = try sourceStore.audioURL(assetID: assetID) else {
                        throw TranscriptCoreError.invalidArchive("A referenced managed audio file is missing from the backup.")
                    }
                    let standardizedAudio = audioURL.resolvingSymlinksInPath().standardizedFileURL.path
                    let rootPath = backupDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
                    let relativePath = try sourceStore.query("SELECT relative_path FROM audio_assets WHERE id=?", [.text(assetID)]).first?.string(0) ?? ""
                    let audioValues = try? audioURL.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
                    guard Self.isManagedAudioRelativePath(relativePath), standardizedAudio.hasPrefix(rootPath), audioValues?.isSymbolicLink != true,
                          audioValues?.isRegularFile == true, FileManager.default.fileExists(atPath: standardizedAudio),
                          try sha256(audioURL) == assetID else {
                        throw TranscriptCoreError.invalidArchive("A managed audio file is missing or outside the backup package.")
                    }
                    audioMap[assetID] = try importAudio(from: audioURL, duration: restored.duration).id
                }
                if let assetID = restored.audioAssetID { restored.audioAssetID = audioMap[assetID] }
                if var timeline = restored.audioTimeline {
                    for index in timeline.sources.indices {
                        if let assetID = timeline.sources[index].assetID { timeline.sources[index].assetID = audioMap[assetID] }
                    }
                    restored.audioTimeline = timeline
                }
                try save(restored)
                restoredIDs.append(restored.id)
                try rename(id: restored.id, to: summary.title)
                try setFavorite(summary.isFavorite, for: restored.id)
                if let trashedAt = summary.trashedAt { try moveToTrash(id: restored.id, at: trashedAt) }
                if let metadata = try sourceStore.libraryMetadata(id: summary.id) {
                    var restoredMetadata = metadata
                    restoredMetadata.lastOpenedAt = nil
                    try updateLibraryMetadata(id: restored.id, metadata: restoredMetadata)
                }
                let sourceCollectionIDs = try sourceStore.query("SELECT collection_id FROM transcript_collections WHERE transcript_id=?", [.text(summary.id.uuidString)]).compactMap { UUID(uuidString: $0.string(0)) }
                try setCollections(Set(sourceCollectionIDs.compactMap { collectionMap[$0] }), for: [restored.id])
                let sourceTagIDs = try sourceStore.query("SELECT tag_id FROM transcript_tags WHERE transcript_id=?", [.text(summary.id.uuidString)]).compactMap { UUID(uuidString: $0.string(0)) }
                try setTags(Set(sourceTagIDs.compactMap { tagMap[$0] }), for: [restored.id])
            }
        } catch {
            for id in restoredIDs.reversed() { try? deletePermanently(id: id) }
            for id in createdCollectionIDs { try? deleteCollection(id: id) }
            for id in createdTagIDs { try? deleteTag(id: id) }
            throw error
        }
        return restoredIDs.count
    }

    private static func reidentifiedCopy(_ original: TranscriptDocument) -> TranscriptDocument {
        var copy = original
        let speakerIDs = Dictionary(uniqueKeysWithValues: original.speakers.map { ($0.id, UUID()) })
        let segmentIDs = Dictionary(uniqueKeysWithValues: original.segments.map { ($0.id, UUID()) })
        copy.id = UUID()
        copy.speakers = original.speakers.map { TranscriptSpeaker(id: speakerIDs[$0.id]!, name: $0.name, colorIndex: $0.colorIndex) }
        copy.segments = original.segments.map { segment in
            TranscriptSegment(
                id: segmentIDs[segment.id]!, start: segment.start, end: segment.end,
                speakerID: segment.speakerID.flatMap { speakerIDs[$0] }, rawText: segment.rawText,
                editedText: segment.editedText,
                words: segment.words.map { TranscriptWord(start: $0.start, end: $0.end, rawText: $0.rawText, isFiller: $0.isFiller) },
                isDeleted: segment.isDeleted, fillersHidden: segment.fillersHidden,
                hasOverlappingSpeech: segment.hasOverlappingSpeech, timingIsApproximate: segment.timingIsApproximate,
                isFavorite: segment.isFavorite, audioAnchor: segment.audioAnchor,
                speakerAssignmentConfidence: segment.speakerAssignmentConfidence,
                transcriptionNeedsReview: segment.transcriptionNeedsReview
            )
        }
        copy.translationTracks = original.translationTracks?.map { track in
            TranscriptTranslationTrack(language: track.language, backend: track.backend, segments: track.segments.compactMap { item in
                guard let sourceID = segmentIDs[item.sourceSegmentID] else { return nil }
                return TranscriptTranslationSegment(sourceSegmentID: sourceID, text: item.text)
            })
        }
        return copy
    }

    private static func isManagedAudioRelativePath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.count == 3 && components[0] == "library" && components[1] == "audio"
            && !components[2].isEmpty && components[2] != "." && components[2] != ".."
    }

    private func migrate() throws {
        let previousSchemaVersion = try query("PRAGMA user_version").first?.int(0) ?? 0
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
            CREATE TABLE IF NOT EXISTS audio_assets(id TEXT PRIMARY KEY,sha256 TEXT UNIQUE NOT NULL,relative_path TEXT NOT NULL,original_name TEXT NOT NULL,size_bytes INTEGER NOT NULL,duration REAL NOT NULL,sample_rate REAL,channels INTEGER,bit_depth INTEGER,codec TEXT);
            CREATE TABLE IF NOT EXISTS transcripts(id TEXT PRIMARY KEY,title TEXT NOT NULL,source_filename TEXT NOT NULL,audio_asset_id TEXT REFERENCES audio_assets(id),duration REAL NOT NULL,detected_language TEXT,model_id TEXT NOT NULL,model_revision TEXT NOT NULL,source_start REAL,source_end REAL,timestamp_granularity TEXT NOT NULL,decoding_json TEXT NOT NULL,created_at REAL NOT NULL,updated_at REAL NOT NULL,legacy_metadata_json TEXT NOT NULL,translations_json TEXT NOT NULL DEFAULT '[]',library_name TEXT NOT NULL,is_favorite INTEGER NOT NULL DEFAULT 0,trashed_at REAL,audio_timeline_json TEXT NOT NULL DEFAULT '');
            CREATE TABLE IF NOT EXISTS transcript_audio_assets(transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE,asset_id TEXT NOT NULL REFERENCES audio_assets(id),PRIMARY KEY(transcript_id,asset_id));
            CREATE TABLE IF NOT EXISTS batch_transcription_jobs(job_id TEXT PRIMARY KEY,transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE);
            CREATE TABLE IF NOT EXISTS speakers(id TEXT PRIMARY KEY,transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE,name TEXT NOT NULL,color_index INTEGER NOT NULL,ordinal INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS segments(id TEXT PRIMARY KEY,transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE,ordinal INTEGER NOT NULL,start_time REAL NOT NULL,end_time REAL NOT NULL,speaker_id TEXT REFERENCES speakers(id) ON DELETE SET NULL,raw_text TEXT NOT NULL,edited_text TEXT NOT NULL,is_deleted INTEGER NOT NULL,fillers_hidden INTEGER NOT NULL,overlap INTEGER NOT NULL,timing_approximate INTEGER NOT NULL,is_favorite INTEGER NOT NULL DEFAULT 0,audio_anchor_json TEXT NOT NULL DEFAULT '',speaker_confidence REAL,transcription_needs_review INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE IF NOT EXISTS words(id TEXT PRIMARY KEY,segment_id TEXT NOT NULL REFERENCES segments(id) ON DELETE CASCADE,ordinal INTEGER NOT NULL,start_time REAL,end_time REAL,raw_text TEXT NOT NULL,is_filler INTEGER NOT NULL);
            CREATE VIRTUAL TABLE IF NOT EXISTS transcript_fts USING fts5(transcript_id UNINDEXED,segment_id UNINDEXED,title,text,speaker,tokenize='unicode61 remove_diacritics 2',prefix='2 3 4');
            CREATE TABLE IF NOT EXISTS library_entries(transcript_id TEXT PRIMARY KEY REFERENCES transcripts(id) ON DELETE CASCADE,workflow_status TEXT NOT NULL DEFAULT 'inProgress',notes TEXT NOT NULL DEFAULT '',custom_fields_json TEXT NOT NULL DEFAULT '{}',is_pinned INTEGER NOT NULL DEFAULT 0,last_opened_at REAL);
            CREATE TABLE IF NOT EXISTS library_collections(id TEXT PRIMARY KEY,name TEXT NOT NULL,color TEXT NOT NULL DEFAULT 'blue',created_at REAL NOT NULL);
            CREATE TABLE IF NOT EXISTS transcript_collections(transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE,collection_id TEXT NOT NULL REFERENCES library_collections(id) ON DELETE CASCADE,PRIMARY KEY(transcript_id,collection_id));
            CREATE TABLE IF NOT EXISTS library_tags(id TEXT PRIMARY KEY,name TEXT NOT NULL,color TEXT NOT NULL DEFAULT 'gray');
            CREATE TABLE IF NOT EXISTS transcript_tags(transcript_id TEXT NOT NULL REFERENCES transcripts(id) ON DELETE CASCADE,tag_id TEXT NOT NULL REFERENCES library_tags(id) ON DELETE CASCADE,PRIMARY KEY(transcript_id,tag_id));
            CREATE TABLE IF NOT EXISTS library_saved_searches(id TEXT PRIMARY KEY,name TEXT NOT NULL,query_json TEXT NOT NULL,created_at REAL NOT NULL);
            """)
            let audioColumns = try query("PRAGMA table_info(audio_assets)").map { $0.string(1) }
            if !audioColumns.contains("sample_rate") { try execute("ALTER TABLE audio_assets ADD COLUMN sample_rate REAL") }
            if !audioColumns.contains("channels") { try execute("ALTER TABLE audio_assets ADD COLUMN channels INTEGER") }
            if !audioColumns.contains("bit_depth") { try execute("ALTER TABLE audio_assets ADD COLUMN bit_depth INTEGER") }
            if !audioColumns.contains("codec") { try execute("ALTER TABLE audio_assets ADD COLUMN codec TEXT") }
            let segmentColumns = try query("PRAGMA table_info(segments)").map { $0.string(1) }
            if !segmentColumns.contains("is_favorite") {
                try execute("ALTER TABLE segments ADD COLUMN is_favorite INTEGER NOT NULL DEFAULT 0")
            }
            if !segmentColumns.contains("audio_anchor_json") {
                try execute("ALTER TABLE segments ADD COLUMN audio_anchor_json TEXT NOT NULL DEFAULT ''")
            }
            if !segmentColumns.contains("speaker_confidence") {
                try execute("ALTER TABLE segments ADD COLUMN speaker_confidence REAL")
            }
            if !segmentColumns.contains("transcription_needs_review") {
                try execute("ALTER TABLE segments ADD COLUMN transcription_needs_review INTEGER NOT NULL DEFAULT 0")
            }
            let transcriptColumns = try query("PRAGMA table_info(transcripts)").map { $0.string(1) }
            if !transcriptColumns.contains("translations_json") {
                try execute("ALTER TABLE transcripts ADD COLUMN translations_json TEXT NOT NULL DEFAULT '[]'")
            }
            if !transcriptColumns.contains("library_name") {
                try execute("ALTER TABLE transcripts ADD COLUMN library_name TEXT NOT NULL DEFAULT ''")
                try execute("UPDATE transcripts SET library_name=title WHERE library_name='' OR library_name IS NULL")
            }
            if !transcriptColumns.contains("is_favorite") {
                try execute("ALTER TABLE transcripts ADD COLUMN is_favorite INTEGER NOT NULL DEFAULT 0")
            }
            if !transcriptColumns.contains("trashed_at") {
                try execute("ALTER TABLE transcripts ADD COLUMN trashed_at REAL")
            }
            if !transcriptColumns.contains("audio_timeline_json") {
                try execute("ALTER TABLE transcripts ADD COLUMN audio_timeline_json TEXT NOT NULL DEFAULT ''")
            }
            try execute("INSERT OR IGNORE INTO library_entries(transcript_id) SELECT id FROM transcripts")
            try execute("INSERT OR IGNORE INTO transcript_audio_assets(transcript_id,asset_id) SELECT id,audio_asset_id FROM transcripts WHERE audio_asset_id IS NOT NULL")
            if previousSchemaVersion < 8 {
                let timelineRows = try query("SELECT id,audio_timeline_json FROM transcripts WHERE audio_timeline_json<>''", [])
                for row in timelineRows {
                    guard let timeline = try? decode(AudioTimeline.self, row.string(1)) else { continue }
                    for assetID in Set(timeline.sources.compactMap(\.assetID)) {
                        try run(
                            "INSERT OR IGNORE INTO transcript_audio_assets(transcript_id,asset_id) SELECT ?,? WHERE EXISTS(SELECT 1 FROM audio_assets WHERE id=?)",
                            [.text(row.string(0)), .text(assetID), .text(assetID)]
                        )
                    }
                }
            }
            try execute("CREATE INDEX IF NOT EXISTS segments_transcript_time_idx ON segments(transcript_id,start_time,end_time)")
            try execute("CREATE INDEX IF NOT EXISTS segments_favorite_idx ON segments(is_favorite,transcript_id)")
            try execute("CREATE INDEX IF NOT EXISTS transcripts_updated_idx ON transcripts(updated_at DESC)")
            try execute("CREATE INDEX IF NOT EXISTS transcripts_scope_updated_idx ON transcripts(trashed_at,updated_at DESC)")
            try execute("CREATE INDEX IF NOT EXISTS transcripts_favorite_updated_idx ON transcripts(is_favorite,trashed_at,updated_at DESC)")
            try execute("CREATE INDEX IF NOT EXISTS transcripts_library_name_idx ON transcripts(library_name COLLATE NOCASE)")
            try execute("CREATE INDEX IF NOT EXISTS library_entries_status_pinned_idx ON library_entries(workflow_status,is_pinned,last_opened_at DESC)")
            try execute("CREATE INDEX IF NOT EXISTS transcript_collections_collection_idx ON transcript_collections(collection_id,transcript_id)")
            try execute("CREATE INDEX IF NOT EXISTS transcript_tags_tag_idx ON transcript_tags(tag_id,transcript_id)")
            try execute("CREATE UNIQUE INDEX IF NOT EXISTS library_collections_name_idx ON library_collections(name COLLATE NOCASE)")
            try execute("CREATE UNIQUE INDEX IF NOT EXISTS library_tags_name_idx ON library_tags(name COLLATE NOCASE)")
            try execute("PRAGMA user_version=8")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func recoverCorruptDatabase() throws {
        sqlite3_close(database)
        database = nil
        let recoveryDirectory = directory.appending(path: "library/recovery", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let recoveryID = "corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString)"
        for suffix in ["", "-wal", "-shm"] {
            let source = URL(fileURLWithPath: databaseURL.path + suffix)
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            try FileManager.default.moveItem(at: source, to: recoveryDirectory.appending(path: recoveryID + suffix))
        }
        guard sqlite3_open_v2(databaseURL.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw TranscriptCoreError.database("A clean SQLite library could not be created after preserving the corrupt file.")
        }
    }

    private func copyLibraryOrganization(from sourceID: UUID, to destinationID: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            try run("UPDATE library_entries SET workflow_status=(SELECT workflow_status FROM library_entries WHERE transcript_id=?),notes=(SELECT notes FROM library_entries WHERE transcript_id=?),custom_fields_json=(SELECT custom_fields_json FROM library_entries WHERE transcript_id=?),is_pinned=0 WHERE transcript_id=?", [
                .text(sourceID.uuidString), .text(sourceID.uuidString), .text(sourceID.uuidString), .text(destinationID.uuidString)
            ])
            try run("INSERT OR IGNORE INTO transcript_collections(transcript_id,collection_id) SELECT ?,collection_id FROM transcript_collections WHERE transcript_id=?", [.text(destinationID.uuidString), .text(sourceID.uuidString)])
            try run("INSERT OR IGNORE INTO transcript_tags(transcript_id,tag_id) SELECT ?,tag_id FROM transcript_tags WHERE transcript_id=?", [.text(destinationID.uuidString), .text(sourceID.uuidString)])
            try execute("COMMIT")
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func validatedLibraryLabel(_ value: String) throws -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...100).contains(normalized.count) else {
            throw TranscriptCoreError.invalidSetting("Library labels must contain 1–100 characters.")
        }
        return normalized
    }

    private static func ftsExpression(_ value: String, column: String) -> String? {
        let terms = value.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return nil }
        let safeTerms = terms.map { term in
            let phrase = String(term).replacingOccurrences(of: "\"", with: "\"\"")
            return "\(column) : \"\(phrase)\""
        }
        return safeTerms.joined(separator: " AND ")
    }

    private enum Value {
        case text(String), optionalText(String?), double(Double), optionalDouble(Double?), int(Int), optionalInt(Int?), int64(Int64), bool(Bool)
    }

    private struct Row {
        let values: [Any?]
        func string(_ index: Int) -> String { values[index] as? String ?? "" }
        func optionalString(_ index: Int) -> String? { values[index] as? String }
        func double(_ index: Int) -> Double { values[index] as? Double ?? 0 }
        func optionalDouble(_ index: Int) -> Double? { values[index] as? Double }
        func int(_ index: Int) -> Int { Int(values[index] as? Int64 ?? 0) }
        func optionalInt64(_ index: Int) -> Int64? { values[index] as? Int64 }
        func bool(_ index: Int) -> Bool { (values[index] as? Int64 ?? 0) != 0 }
    }

    private func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "SQLite operation failed."
            sqlite3_free(error)
            throw TranscriptCoreError.database(message)
        }
    }

    private func run(_ sql: String, _ values: [Value] = []) throws {
        _ = try query(sql, values)
    }

    private func query(_ sql: String, _ values: [Value] = []) throws -> [Row] {
        lock.lock(); defer { lock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw dbError() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case .text(let item): sqlite3_bind_text(statement, index, item, -1, SQLITE_TRANSIENT)
            case .optionalText(let item):
                if let item { sqlite3_bind_text(statement, index, item, -1, SQLITE_TRANSIENT) }
                else { sqlite3_bind_null(statement, index) }
            case .double(let item): sqlite3_bind_double(statement, index, item)
            case .optionalDouble(let item):
                if let item { sqlite3_bind_double(statement, index, item) }
                else { sqlite3_bind_null(statement, index) }
            case .int(let item): sqlite3_bind_int64(statement, index, Int64(item))
            case .optionalInt(let item):
                if let item { sqlite3_bind_int64(statement, index, Int64(item)) }
                else { sqlite3_bind_null(statement, index) }
            case .int64(let item): sqlite3_bind_int64(statement, index, item)
            case .bool(let item): sqlite3_bind_int(statement, index, item ? 1 : 0)
            }
        }
        var rows: [Row] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else { throw dbError() }
            var columns: [Any?] = []
            for column in 0..<sqlite3_column_count(statement) {
                switch sqlite3_column_type(statement, column) {
                case SQLITE_INTEGER: columns.append(sqlite3_column_int64(statement, column))
                case SQLITE_FLOAT: columns.append(sqlite3_column_double(statement, column))
                case SQLITE_TEXT: columns.append(sqlite3_column_text(statement, column).map { String(cString: $0) })
                default: columns.append(nil)
                }
            }
            rows.append(Row(values: columns))
        }
        return rows
    }

    private func dbError() -> TranscriptCoreError { .database(database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite operation failed.") }
    private func json<T: Encodable>(_ value: T) throws -> String { String(data: try JSONEncoder().encode(value), encoding: .utf8)! }
    private func decode<T: Decodable>(_ type: T.Type, _ value: String) throws -> T { try JSONDecoder().decode(type, from: Data(value.utf8)) }

    private func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
