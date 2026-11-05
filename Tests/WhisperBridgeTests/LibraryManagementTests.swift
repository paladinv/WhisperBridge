import Foundation
import SQLite3
import Testing
@testable import WhisperBridgeCore

@Suite("Library management")
struct LibraryManagementTests {
    @Test("rename, favorite, sort, filter, trash, and scoped search")
    func metadataAndQueries() throws {
        let store = try makeStore("metadata")
        let older = makeDocument(title: "Original", text: "searchable library phrase", createdAt: Date(timeIntervalSince1970: 10))
        let newer = makeDocument(title: "Second", text: "another searchable phrase", createdAt: Date(timeIntervalSince1970: 20))
        try store.save(older)
        try store.save(newer)

        try store.rename(id: older.id, to: "  Renamed Entry  ")
        try store.setFavorite(true, for: older.id)
        let favorites = try store.list(.init(favoritesOnly: true, sort: .init(field: .name, direction: .ascending)))
        #expect(favorites.map(\.title) == ["Renamed Entry"])
        #expect(favorites.first?.createdAt == older.createdAt)
        #expect(favorites.first?.isFavorite == true)
        #expect(try store.load(id: older.id)?.title == "Original")
        #expect(throws: TranscriptCoreError.self) { try store.rename(id: older.id, to: "   ") }
        #expect(try store.list(.init(searchText: "renamed")).map(\.id) == [older.id])

        try store.moveToTrash(id: older.id)
        #expect(!(try store.list()).contains { $0.id == older.id })
        #expect(try store.list(.init(scope: .trash)).map(\.id) == [older.id])
        #expect(try store.search("searchable").allSatisfy { $0.transcriptID != older.id })
        #expect(try store.search("searchable", scope: .trash).map(\.transcriptID) == [older.id])
        try store.restore(id: older.id)
        #expect((try store.list()).contains { $0.id == older.id })
    }

    @Test("duplicate remaps all owned identifiers and shares managed audio")
    func duplicateRemapsIDs() throws {
        let store = try makeStore("duplicate")
        let audio = store.directory.appending(path: "source.wav")
        try Data("managed audio".utf8).write(to: audio)
        let asset = try store.importAudio(from: audio, duration: 2)
        let speaker = TranscriptSpeaker(name: "Speaker")
        let segment = TranscriptSegment(
            start: 0, end: 2, speakerID: speaker.id, rawText: "words",
            words: [TranscriptWord(start: 0, end: 1, rawText: "words")]
        )
        let translation = TranscriptTranslationTrack(
            language: "fr", backend: "test",
            segments: [TranscriptTranslationSegment(sourceSegmentID: segment.id, text: "mots")]
        )
        var source = makeDocument(title: "Source", text: "unused")
        source.audioAssetID = asset.id
        source.speakers = [speaker]
        source.segments = [segment]
        source.translationTracks = [translation]
        try store.save(source)

        let copy = try store.duplicate(id: source.id, name: "Source Copy")
        #expect(copy.id != source.id)
        #expect(copy.audioAssetID == source.audioAssetID)
        #expect(copy.speakers[0].id != speaker.id)
        #expect(copy.segments[0].id != segment.id)
        #expect(copy.segments[0].speakerID == copy.speakers[0].id)
        #expect(copy.segments[0].words[0].id != segment.words[0].id)
        #expect(copy.translationTracks?[0].id != translation.id)
        #expect(copy.translationTracks?[0].segments[0].sourceSegmentID == copy.segments[0].id)
        #expect(try store.list(.init(searchText: "Source Copy")).map(\.id) == [copy.id])
    }

    @Test("permanent deletion retains shared audio until its final reference")
    func sharedAudioCleanup() throws {
        let store = try makeStore("audio-cleanup")
        let sourceURL = store.directory.appending(path: "fixture.wav")
        try Data("shared bytes".utf8).write(to: sourceURL)
        let asset = try store.importAudio(from: sourceURL, duration: 1)
        var first = makeDocument(title: "First", text: "one")
        first.audioAssetID = asset.id
        var second = makeDocument(title: "Second", text: "two")
        second.audioAssetID = asset.id
        try store.save(first)
        try store.save(second)

        try store.deletePermanently(id: first.id)
        #expect(FileManager.default.fileExists(atPath: asset.url.path))
        #expect(try store.audioURL(assetID: asset.id) == asset.url)
        try store.moveToTrash(id: second.id)
        #expect(try store.emptyTrash() == 1)
        #expect(!FileManager.default.fileExists(atPath: asset.url.path))
        #expect(try store.audioURL(assetID: asset.id) == nil)
    }

    @Test("entry information is lightweight and complete")
    func entryInformation() throws {
        let store = try makeStore("information")
        let speaker = TranscriptSpeaker(name: "Ada")
        var document = makeDocument(title: "Info", text: "hello")
        document.detectedLanguage = "en"
        document.modelRevision = "revision"
        document.speakers = [speaker]
        document.segments[0].speakerID = speaker.id
        try store.save(document)
        try store.rename(id: document.id, to: "Library Info")
        let info = try store.entryInfo(id: document.id)
        #expect(info?.name == "Library Info")
        #expect(info?.speakerNames == ["Ada"])
        #expect(info?.segmentCount == 1)
        #expect(info?.detectedLanguage == "en")
        #expect(info?.audioURL == nil)
    }

    @Test("v2 Library rows migrate transactionally and backfill display names")
    func legacyMigration() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build-artifacts/library-management-migration")
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID()
        var database: OpaquePointer?
        #expect(sqlite3_open(root.appending(path: "library-v1.sqlite3").path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        let legacySQL = """
        CREATE TABLE transcripts(id TEXT PRIMARY KEY,title TEXT NOT NULL,source_filename TEXT NOT NULL,audio_asset_id TEXT,duration REAL NOT NULL,detected_language TEXT,model_id TEXT NOT NULL,model_revision TEXT NOT NULL,source_start REAL,source_end REAL,timestamp_granularity TEXT NOT NULL,decoding_json TEXT NOT NULL,created_at REAL NOT NULL,updated_at REAL NOT NULL,legacy_metadata_json TEXT NOT NULL,translations_json TEXT NOT NULL DEFAULT '[]');
        CREATE TABLE segments(id TEXT PRIMARY KEY,transcript_id TEXT NOT NULL,ordinal INTEGER NOT NULL,start_time REAL NOT NULL,end_time REAL NOT NULL,speaker_id TEXT,raw_text TEXT NOT NULL,edited_text TEXT NOT NULL,is_deleted INTEGER NOT NULL,fillers_hidden INTEGER NOT NULL,overlap INTEGER NOT NULL,timing_approximate INTEGER NOT NULL,is_favorite INTEGER NOT NULL DEFAULT 0);
        INSERT INTO transcripts VALUES('\(id.uuidString)','Legacy Name','legacy.wav',NULL,3,NULL,'test','',NULL,NULL,'segment','{}',10,20,'{}','[]');
        PRAGMA user_version=2;
        """
        #expect(sqlite3_exec(database, legacySQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        database = nil

        let store = try TranscriptStore(directory: root)
        let migrated = try store.list(.init(scope: .all))
        #expect(migrated.count == 1)
        #expect(migrated.first?.id == id)
        #expect(migrated.first?.title == "Legacy Name")
        #expect(migrated.first?.isFavorite == false)
        #expect(migrated.first?.trashedAt == nil)
    }

    @Test("failed operations leave Library state unchanged")
    func failureAtomicity() throws {
        let store = try makeStore("atomicity")
        let document = makeDocument(title: "Stable", text: "unchanged")
        try store.save(document)
        let missingID = UUID()
        #expect(throws: TranscriptCoreError.self) { try store.duplicate(id: missingID) }
        #expect(throws: TranscriptCoreError.self) { try store.rename(id: document.id, to: "\n") }
        #expect(throws: TranscriptCoreError.self) { try store.moveToTrash(id: missingID) }
        let entries = try store.list(.init(scope: .all))
        #expect(entries.count == 1)
        #expect(entries.first?.id == document.id)
        #expect(entries.first?.title == "Stable")
        #expect(entries.first?.trashedAt == nil)
    }

    private func makeStore(_ suffix: String) throws -> TranscriptStore {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appending(path: ".build-artifacts/library-management-\(suffix)")
        try? FileManager.default.removeItem(at: root)
        return try TranscriptStore(directory: root)
    }

    private func makeDocument(title: String, text: String, createdAt: Date = Date()) -> TranscriptDocument {
        TranscriptDocument(
            title: title, sourceFilename: "\(title).wav", duration: 2,
            modelID: "test", segments: [TranscriptSegment(start: 0, end: 2, rawText: text)],
            createdAt: createdAt, updatedAt: createdAt
        )
    }
}
