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
        let root = testArtifactsRoot.appending(path: "library-management-migration")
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

    @Test("organization, metadata, recent views, and saved searches persist")
    func organizationAndSavedSearches() throws {
        let store = try makeStore("organization")
        let speaker = TranscriptSpeaker(name: "Ada Lovelace")
        var document = makeDocument(title: "Board Meeting", text: "Quarterly board meeting notes")
        document.duration = 4
        document.segments[0].end = 4
        document.segments[0].speakerID = speaker.id
        document.speakers = [speaker]
        try store.save(document)

        let collection = try store.createCollection(name: "Clients")
        let tag = try store.createTag(name: "Review")
        try store.organizeEntries(
            [document.id], collectionIDs: [collection.id], tagIDs: [tag.id],
            workflowStatus: .needsReview, pinned: true,
            customFieldKey: "Client", customFieldValue: "North Studio",
            renames: [document.id: "North Studio — Board"]
        )
        let openedAt = Date(timeIntervalSince1970: 123)
        try store.recordOpened(id: document.id, at: openedAt)

        let query = LibraryQuery(
            contentText: "board meeting", speakerText: "Ada Lovelace",
            pinnedOnly: true, collectionID: collection.id, tagID: tag.id,
            workflowStatus: .needsReview, minimumDuration: 3, maximumDuration: 5
        )
        let matches = try store.list(query)
        #expect(matches.count == 1 && matches.first?.id == document.id)
        #expect(matches.first?.title == "North Studio — Board")
        #expect(matches.first?.lastOpenedAt == openedAt)
        #expect(try store.list(.init(searchText: "North Studio")).map(\.id) == [document.id])
        #expect(try store.list(.init(recentOnly: true, sort: .init(field: .lastOpenedAt))).map(\.id) == [document.id])

        let saved = try store.saveSearch(name: "Client Review", query: query)
        let loadedSearch = try #require(store.savedSearches().first)
        #expect(loadedSearch.id == saved.id)
        #expect(loadedSearch.query == query)
        #expect(try store.list(loadedSearch.query).map(\.id) == [document.id])
        let legacyData = Data(#"{"scope":"active","searchText":"older saved search"}"#.utf8)
        let legacyQuery = try JSONDecoder().decode(LibraryQuery.self, from: legacyData)
        #expect(legacyQuery.contentText.isEmpty)
        #expect(legacyQuery.speakerText.isEmpty)
        #expect(legacyQuery.transcriptIDs == nil)

        try store.renameCollection(id: collection.id, to: "Accounts")
        try store.renameTag(id: tag.id, to: "Approved")
        let updated = try #require(store.list().first)
        #expect(updated.collectionNames == ["Accounts"])
        #expect(updated.tags == ["Approved"])
        #expect(try store.libraryMetadata(id: document.id)?.customFields["Client"] == "North Studio")

        #expect(throws: TranscriptCoreError.self) {
            try store.organizeEntries([document.id], collectionIDs: [], tagIDs: [], renames: [document.id: " "])
        }
        #expect(try store.list().first?.collectionNames == ["Accounts"])
        try store.saveSearch(name: "Renamed Review", query: loadedSearch.query, id: saved.id)
        #expect(try store.savedSearches().first?.name == "Renamed Review")
        try store.deleteSavedSearch(id: saved.id)
        try store.deleteCollection(id: collection.id)
        try store.deleteTag(id: tag.id)
        let unorganized = try #require(store.list().first)
        #expect(unorganized.collectionNames.isEmpty)
        #expect(unorganized.tags.isEmpty)
    }

    @Test("undo snapshots restore Library entry state and collection or tag associations")
    func undoSnapshotsRestoreLibraryState() throws {
        let store = try makeStore("undo-snapshots")
        let document = makeDocument(title: "Before", text: "undoable organization")
        try store.save(document)
        let collection = try store.createCollection(name: "Original Collection", color: "blue")
        let tag = try store.createTag(name: "Original Tag", color: "purple")
        try store.organizeEntries(
            [document.id], collectionIDs: [collection.id], tagIDs: [tag.id],
            workflowStatus: .needsReview, pinned: true,
            customFieldKey: "Client", customFieldValue: "North Studio",
            renames: [document.id: "Original Name"]
        )
        try store.setFavorite(true, for: document.id)

        let info = try #require(try store.entryInfo(id: document.id))
        let entrySnapshot = LibraryEntryUndoSnapshot(
            id: document.id, name: info.name, isFavorite: info.isFavorite, trashedAt: info.trashedAt,
            metadata: info.metadata, tagIDs: Set(info.tags.map(\.id)), collectionIDs: Set(info.collections.map(\.id))
        )
        let collectionSnapshot = try #require(try store.collectionUndoSnapshot(id: collection.id))
        let tagSnapshot = try #require(try store.tagUndoSnapshot(id: tag.id))

        try store.rename(id: document.id, to: "Changed Name")
        try store.setFavorite(false, for: document.id)
        try store.moveToTrash(id: document.id)
        try store.organizeEntries([document.id], collectionIDs: [], tagIDs: [], workflowStatus: .archived, pinned: false)
        try store.restoreLibraryEntryUndoSnapshots([entrySnapshot])

        let restoredEntry = try #require(try store.entryInfo(id: document.id))
        #expect(restoredEntry.name == "Original Name")
        #expect(restoredEntry.isFavorite)
        #expect(restoredEntry.trashedAt == nil)
        #expect(restoredEntry.metadata.workflowStatus == .needsReview)
        #expect(restoredEntry.metadata.isPinned)
        #expect(restoredEntry.metadata.customFields["Client"] == "North Studio")
        #expect(Set(restoredEntry.tags.map(\.id)) == [tag.id])
        #expect(Set(restoredEntry.collections.map(\.id)) == [collection.id])

        try store.deleteCollection(id: collection.id)
        try store.deleteTag(id: tag.id)
        try store.restoreCollectionUndoSnapshot(collectionSnapshot)
        try store.restoreTagUndoSnapshot(tagSnapshot)
        let restoredAssociations = try #require(try store.entryInfo(id: document.id))
        #expect(restoredAssociations.collections.map(\.name) == ["Original Collection"])
        #expect(restoredAssociations.tags.map(\.name) == ["Original Tag"])

        let saved = try store.saveSearch(name: "Saved Undo View", query: LibraryQuery(searchText: "undoable"))
        try store.deleteSavedSearch(id: saved.id)
        try store.restoreSavedSearch(saved)
        #expect(try store.savedSearches().first(where: { $0.id == saved.id }) == saved)
    }

    @Test("Library backups verify, restore as copies, and report managed audio health")
    func backupRestoreAndStorageHealth() throws {
        let root = testArtifactsRoot.appending(path: "library-management-backup-roundtrip")
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = try TranscriptStore(directory: root.appending(path: "source"))
        let target = try TranscriptStore(directory: root.appending(path: "target"))
        let sourceAudio = root.appending(path: "source-recording.wav")
        try Data("local audio fixture".utf8).write(to: sourceAudio)
        let asset = try source.importAudio(from: sourceAudio, duration: 2)
        var document = makeDocument(title: "Backup Session", text: "verified restore phrase")
        document.audioAssetID = asset.id
        try source.save(document)
        let collection = try source.createCollection(name: "Archive")
        let tag = try source.createTag(name: "Interview")
        try source.organizeEntries(
            [document.id], collectionIDs: [collection.id], tagIDs: [tag.id],
            workflowStatus: .archived, pinned: true,
            customFieldKey: "Project", customFieldValue: "Oral History"
        )
        try source.setFavorite(true, for: document.id)
        let backup = root.appending(path: "backup", directoryHint: .isDirectory)
        try source.createBackup(at: backup)

        #expect(try source.storageSummary().assetCount == 1)
        let audioFolder = source.directory.appending(path: "library/audio", directoryHint: .isDirectory)
        let orphan = audioFolder.appending(path: "orphan.wav")
        try Data("orphan".utf8).write(to: orphan)
        let unreferencedSource = root.appending(path: "unreferenced.wav")
        try Data("unreferenced audio".utf8).write(to: unreferencedSource)
        let unreferencedAsset = try source.importAudio(from: unreferencedSource, duration: 1)
        #expect(try source.storageSummary().orphanedAssetCount == 2)
        #expect(try source.cleanupOrphanedAudioFiles() == 2)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        #expect(try source.audioURL(assetID: unreferencedAsset.id) == nil)

        #expect(try target.restoreBackup(from: backup) == 1)
        let restored = try #require(target.list().first)
        #expect(restored.id != document.id)
        #expect(restored.title == "Backup Session")
        #expect(restored.hasManagedAudio)
        #expect(restored.isFavorite)
        #expect(restored.isPinned)
        #expect(restored.workflowStatus == .archived)
        #expect(restored.collectionNames == ["Archive"])
        #expect(restored.tags == ["Interview"])
        let restoredAssetID = try #require(target.load(id: restored.id)?.audioAssetID)
        #expect(try target.audioURL(assetID: restoredAssetID)?.deletingLastPathComponent() != asset.url.deletingLastPathComponent())
        #expect(try target.libraryMetadata(id: restored.id)?.customFields["Project"] == "Oral History")
    }

    private func makeStore(_ suffix: String) throws -> TranscriptStore {
        let root = testArtifactsRoot.appending(path: "library-management-\(suffix)")
        try? FileManager.default.removeItem(at: root)
        return try TranscriptStore(directory: root)
    }

    private var testArtifactsRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: ".build-artifacts", directoryHint: .isDirectory)
    }

    private func makeDocument(title: String, text: String, createdAt: Date = Date()) -> TranscriptDocument {
        TranscriptDocument(
            title: title, sourceFilename: "\(title).wav", duration: 2,
            modelID: "test", segments: [TranscriptSegment(start: 0, end: 2, rawText: text)],
            createdAt: createdAt, updatedAt: createdAt
        )
    }
}
