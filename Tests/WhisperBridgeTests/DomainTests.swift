import CryptoKit
import XCTest
final class DomainTests: XCTestCase {
    func testFilePolicyAcceptsDocumentedBoundaries() throws {
        let url = URL(fileURLWithPath: "recording.wav")
        XCTAssertNoThrow(try FilePolicy.validate(
            url: url,
            byteCount: FilePolicy.maximumBytes,
            duration: FilePolicy.maximumDuration
        ))
    }

    func testFilePolicyRejectsOversizeAndUnsupportedInputs() {
        XCTAssertThrowsError(try FilePolicy.validate(
            url: URL(fileURLWithPath: "recording.wav"),
            byteCount: FilePolicy.maximumBytes + 1,
            duration: 10
        )) { XCTAssertEqual($0 as? AppFailure, .fileTooLarge) }

        XCTAssertThrowsError(try FilePolicy.validate(
            url: URL(fileURLWithPath: "notes.txt"),
            byteCount: 20,
            duration: 10
        )) { XCTAssertEqual($0 as? AppFailure, .unsupportedFormat) }
    }

    func testTranscriptTracksEditsWithoutChangingRawText() {
        var transcript = Transcript(rawText: "forty two", editedText: "forty two", detectedLanguage: "English")
        XCTAssertFalse(transcript.isDirty)
        transcript.editedText = "42"
        XCTAssertTrue(transcript.isDirty)
        XCTAssertEqual(transcript.rawText, "forty two")
    }

    func testCancellationFlagIsSafeToRepeat() {
        let flag = TranscriptionCancellation()
        XCTAssertFalse(flag.isCancelled)
        flag.cancel()
        flag.cancel()
        XCTAssertTrue(flag.isCancelled)
    }

    func testBatchQueueArchiveRestoresInterruptedJobsAndDropsCompletedRows() throws {
        let root = Self.artifactRoot.appending(path: "batch-queue-archive-test", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        let file = root.appending(path: "batch-queue-v1.json")
        let interruptedID = UUID()
        let jobs = [
            BatchTranscriptionJob(id: interruptedID, sourceURL: URL(fileURLWithPath: "/recordings/interview.wav"), sourceBookmark: Data([1, 2, 3]), state: .transcribing, progress: 0.6),
            BatchTranscriptionJob(sourceURL: URL(fileURLWithPath: "/recordings/finished.wav"), sourceBookmark: Data([4]), state: .completed)
        ]

        try BatchQueueArchive.save(jobs, to: file)
        let restored = try BatchQueueArchive.load(from: file)
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored[0].id, interruptedID)
        XCTAssertEqual(restored[0].state, .interrupted)
        XCTAssertEqual(restored[0].progress, 0)
        XCTAssertEqual(restored[0].sourceBookmark, Data([1, 2, 3]))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))

        try BatchQueueArchive.save([], to: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    @MainActor
    func testUndoHistoryCoalescesAndPreservesRedo() async throws {
        let history = StudioUndoHistory(maximumEntries: 10, maximumCost: 1_024)
        var value = "original"
        history.register(.init(
            name: "Edit Transcript", cost: 20, coalescingKey: "field",
            undo: { value = "original" }, redo: { value = "a" }
        ))
        value = "a"
        history.register(.init(
            name: "Edit Transcript", cost: 24, coalescingKey: "field",
            undo: { value = "a" }, redo: { value = "alpha" }
        ))
        value = "alpha"

        XCTAssertEqual(history.undoEntries.count, 1)
        try await history.undo()
        XCTAssertEqual(value, "original")
        try await history.redo()
        XCTAssertEqual(value, "alpha")
    }

    @MainActor
    func testUndoHistoryKeepsFailedEntryAndClearsRedoAfterNewWork() async throws {
        enum FixtureError: Error { case failed }
        let history = StudioUndoHistory()
        history.register(.init(name: "Fail", cost: 1, coalescingKey: nil, undo: { throw FixtureError.failed }, redo: {}))
        do {
            try await history.undo()
            XCTFail("Expected undo to fail")
        } catch is FixtureError {
            XCTAssertTrue(history.canUndo)
            XCTAssertFalse(history.canRedo)
        }

        history.removeAll()
        history.register(.init(name: "First", cost: 1, coalescingKey: nil, undo: {}, redo: {}))
        try await history.undo()
        XCTAssertTrue(history.canRedo)
        history.register(.init(name: "Second", cost: 1, coalescingKey: nil, undo: {}, redo: {}))
        XCTAssertFalse(history.canRedo)
    }

    @MainActor
    func testUndoHistoryEnforcesEntryAndCostLimits() {
        let history = StudioUndoHistory(maximumEntries: 3, maximumCost: 10)
        for index in 0..<6 {
            history.register(.init(name: "Edit \(index)", cost: 4, coalescingKey: nil, undo: {}, redo: {}))
        }
        XCTAssertEqual(history.undoEntries.count, 2)
        XCTAssertLessThanOrEqual(history.estimatedCost, 10)
        XCTAssertEqual(history.undoName, "Edit 5")
    }

    static let artifactRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: ".build-artifacts/test-runtime", directoryHint: .isDirectory)
    }()
}

private extension XCTestCase {
    func XCTAssertThrowsErrorAsync(
        _ expression: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await expression()
            XCTFail("Expected an error", file: file, line: line)
        } catch {
            // Expected.
        }
    }
}
