import Foundation
import SQLite3
import Testing
@testable import WhisperBridgeCore

struct ProjectPersistenceTests {
    @Test("Native project round trips media, edits, bookmarks, and workspace state")
    func roundTrip() throws {
        let root = try freshRoot("roundtrip")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appending(path: "private recording.wav")
        let media = Data((0..<32_768).map { UInt8($0 % 251) })
        try media.write(to: source)
        let speaker = TranscriptSpeaker(name: "Ada", colorIndex: 2)
        let favorite = TranscriptSegment(start: 0, end: 2, speakerID: speaker.id, rawText: "raw", editedText: "edited", isFavorite: true)
        let document = TranscriptDocument(
            title: "Project", sourceFilename: source.lastPathComponent, duration: 2,
            detectedLanguage: "en", modelID: "whisper-base-multilingual",
            speakers: [speaker], segments: [favorite]
        )
        let workspace = ProjectWorkspaceState(
            playbackTime: 1.25, playbackSpeed: 1.5, rangeStart: 0.25, rangeEnd: 1.75,
            selectedSegmentIDs: [favorite.id], compactMode: true, hideFillers: false,
            selectedModelID: "whisper-base-multilingual", languageCode: "en", diarizationEnabled: true,
            searchOptions: .init(caseSensitive: true, wholeWord: true),
            filterState: .init(
                speakerIDs: [speaker.id], includesUnassignedSpeaker: true, favoritesOnly: true,
                status: .all, overlappingSpeechOnly: true, approximateTimingOnly: true,
                selectedRangeOnly: true
            ),
            sortDescriptor: .init(field: .duration, ascending: false)
        )
        let project = root.appending(path: "meeting.whisperbridge")
        try WhisperBridgeProjectStore.create(document: document, workspace: workspace, mediaURL: source, at: project)
        #expect(try Data(contentsOf: project, options: .mappedIfSafe).prefix(16) == Data("SQLite format 3\0".utf8))

        let store = try TranscriptStore(directory: root.appending(path: "library"))
        let opened = try WhisperBridgeProjectStore.open(from: project, into: store)
        #expect(opened.document.activeText == "edited")
        #expect(opened.document.segments.first?.isFavorite == true)
        #expect(opened.document.speakers.first?.name == "Ada")
        #expect(opened.workspace == workspace)
        let assetID = opened.document.audioAssetID!
        let restoredURL = try store.audioURL(assetID: assetID)!
        #expect(try Data(contentsOf: restoredURL) == media)
    }

    @Test("Version-one workspace JSON defaults missing reader view state")
    func legacyWorkspaceDefaults() throws {
        let segmentID = UUID()
        let json = """
        {
          "playbackTime": 0,
          "playbackSpeed": 1,
          "rangeStart": 0,
          "rangeEnd": 1,
          "selectedSegmentIDs": ["\(segmentID.uuidString)"],
          "compactMode": false,
          "hideFillers": false,
          "selectedModelID": "test",
          "languageCode": "auto",
          "diarizationEnabled": false
        }
        """

        let workspace = try JSONDecoder().decode(ProjectWorkspaceState.self, from: Data(json.utf8))
        #expect(workspace.searchOptions == TranscriptQueryOptions())
        #expect(workspace.filterState == TranscriptFilterState())
        #expect(workspace.sortDescriptor == TranscriptSortDescriptor())
    }

    @Test("Workspace validation removes stale filter speakers")
    func staleFilterSpeakers() throws {
        let speaker = TranscriptSpeaker(name: "Ada", colorIndex: 2)
        let segment = TranscriptSegment(start: 0, end: 1, speakerID: speaker.id, rawText: "hello")
        let document = TranscriptDocument(
            title: "P", sourceFilename: "none", duration: 1, modelID: "test",
            speakers: [speaker], segments: [segment]
        )
        let staleSpeakerID = UUID()
        let workspace = ProjectWorkspaceState(
            rangeEnd: 1,
            filterState: .init(speakerIDs: [speaker.id, staleSpeakerID])
        )

        let validated = try workspace.validated(for: document)
        #expect(validated.filterState.speakerIDs == [speaker.id])
    }

    @Test("Incremental saves preserve embedded media and reject stale workspace references")
    func incrementalSave() throws {
        let root = try freshRoot("incremental")
        defer { try? FileManager.default.removeItem(at: root) }
        let mediaURL = root.appending(path: "audio.bin")
        try Data(repeating: 0x5A, count: 2 * 1_024 * 1_024).write(to: mediaURL)
        var document = TranscriptDocument(title: "P", sourceFilename: "audio.bin", duration: 2, modelID: "test", segments: [TranscriptSegment(start: 0, end: 2, rawText: "one")])
        let project = root.appending(path: "p.whisperbridge")
        try WhisperBridgeProjectStore.create(document: document, workspace: .init(rangeEnd: 2), mediaURL: mediaURL, at: project)
        let before = try mediaDigestAndCount(project)
        let initialSize = try #require(project.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        document.segments[0].editedText = "two"
        try WhisperBridgeProjectStore.update(document: document, workspace: .init(playbackTime: 1, rangeEnd: 2), at: project)
        #expect(try mediaDigestAndCount(project) == before)
        let finalSize = try #require(project.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(finalSize - initialSize < 1_048_576)

        let stale = ProjectWorkspaceState(rangeEnd: 2, selectedSegmentIDs: [UUID()])
        #expect(throws: WhisperBridgeProjectError.invalidWorkspace) {
            try WhisperBridgeProjectStore.update(document: document, workspace: stale, at: project)
        }
    }

    @Test("Corrupt and unsupported projects fail without creating library records")
    func validation() throws {
        let root = try freshRoot("validation")
        defer { try? FileManager.default.removeItem(at: root) }
        let corrupt = root.appending(path: "corrupt.whisperbridge")
        try Data("not sqlite".utf8).write(to: corrupt)
        let store = try TranscriptStore(directory: root.appending(path: "library"))
        #expect(throws: (any Error).self) { try WhisperBridgeProjectStore.open(from: corrupt, into: store) }
        #expect(try store.list().isEmpty)

        let project = root.appending(path: "future.whisperbridge")
        let document = TranscriptDocument(title: "P", sourceFilename: "none", duration: 1, modelID: "test", segments: [TranscriptSegment(start: 0, end: 1, rawText: "safe")])
        try WhisperBridgeProjectStore.create(document: document, workspace: .init(rangeEnd: 1), mediaURL: nil, at: project)
        var database: OpaquePointer?
        #expect(sqlite3_open(project.path, &database) == SQLITE_OK)
        defer { sqlite3_close(database) }
        #expect(sqlite3_exec(database, "PRAGMA user_version=99", nil, nil, nil) == SQLITE_OK)
        #expect(throws: WhisperBridgeProjectError.unsupportedVersion(99)) { try WhisperBridgeProjectStore.open(from: project, into: store) }
        #expect(try store.list().isEmpty)
    }

    @Test("Version-two projects round trip multiple deduplicated timeline sources")
    func multitrackRoundTrip() throws {
        let root = try freshRoot("multitrack")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstURL = root.appending(path: "host.wav"); let secondURL = root.appending(path: "guest.wav")
        try Data(repeating: 0x41, count: 32_768).write(to: firstURL)
        try Data(repeating: 0x42, count: 48_000).write(to: secondURL)
        let first = AudioSource(displayName: "Host", duration: 4)
        let second = AudioSource(displayName: "Guest", duration: 5)
        let timeline = AudioTimeline(sources: [first, second], tracks: [
            AudioTrack(name: "Host", clips: [AudioClip(sourceID: first.id, sourceRange: .init(start: 0, end: 4))]),
            AudioTrack(name: "Guest", clips: [AudioClip(sourceID: second.id, sourceRange: .init(start: 0, end: 5), timelineStart: 1)]),
        ])
        let document = TranscriptDocument(title: "Mix", sourceFilename: "host.wav", duration: 6, modelID: "test",
                                          segments: [], audioTimeline: timeline)
        let project = root.appending(path: "mix.whisperbridge")
        try WhisperBridgeProjectStore.create(document: document, workspace: .init(rangeEnd: 6),
                                             mediaURLs: [first.id: firstURL, second.id: secondURL], at: project)
        let store = try TranscriptStore(directory: root.appending(path: "library"))
        let opened = try WhisperBridgeProjectStore.open(from: project, into: store)
        let openedTimeline = try #require(opened.document.audioTimeline)
        #expect(openedTimeline.sources.count == 2)
        let assetIDs = openedTimeline.sources.compactMap(\.assetID)
        #expect(assetIDs.count == 2)
        #expect(Set(assetIDs).count == 2)
    }

    private func freshRoot(_ name: String) throws -> URL {
        let root = Self.artifactRoot.appending(path: "projects/\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func mediaDigestAndCount(_ project: URL) throws -> String {
        var database: OpaquePointer?
        guard sqlite3_open_v2(project.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw WhisperBridgeProjectError.invalidProject("test open") }
        defer { sqlite3_close(database) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*),COALESCE(SUM(length(data)),0) FROM media_asset_chunks", -1, &statement, nil) == SQLITE_OK else { throw WhisperBridgeProjectError.invalidProject("test query") }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw WhisperBridgeProjectError.invalidProject("test row") }
        return "\(sqlite3_column_int64(statement, 0)):\(sqlite3_column_int64(statement, 1))"
    }

    private static let artifactRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)
}
