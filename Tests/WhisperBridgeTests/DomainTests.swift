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
    func testUndoHistoryCoalescesPersistentPayloadFromFirstBeforeToLatestAfter() async throws {
        let history = StudioUndoHistory(maximumEntries: 10, maximumCost: 1_024)
        var value = "original"
        let merge: @MainActor (Data, Data) -> Data? = { first, latest in
            let firstParts = String(decoding: first, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false)
            let latestParts = String(decoding: latest, as: UTF8.self).split(separator: "|", omittingEmptySubsequences: false)
            guard let before = firstParts.first, let after = latestParts.last else { return nil }
            return Data("\(before)|\(after)".utf8)
        }
        history.register(.init(name: "Edit Transcript", cost: 10, coalescingKey: "field",
                               persistentPayload: Data("original|a".utf8), mergePersistentPayload: merge,
                               undo: { value = "original" }, redo: { value = "a" }))
        value = "a"
        history.register(.init(name: "Edit Transcript", cost: 12, coalescingKey: "field",
                               persistentPayload: Data("a|alpha".utf8), mergePersistentPayload: merge,
                               undo: { value = "a" }, redo: { value = "alpha" }))
        value = "alpha"

        XCTAssertEqual(history.undoEntries.count, 1)
        XCTAssertEqual(history.undoEntries[0].persistentPayload, Data("original|alpha".utf8))
        try await history.undo()
        XCTAssertEqual(value, "original")
        try await history.redo()
        XCTAssertEqual(value, "alpha")
    }

    @MainActor
    func testUndoTransactionGroupsActionsAndSerializesOperationsInOrder() async throws {
        let history = StudioUndoHistory()
        let documentID = UUID()
        var value = 0
        let transaction = history.beginTransaction(name: "Edit and Relink", scope: .document(documentID))
        value = 1
        history.register(.init(scope: .document(documentID), affectedIDs: [documentID],
                               name: "Edit Transcript", cost: 10,
                               persistentPayload: try payloadArchive("edit"),
                               undo: { value = 0 }, redo: { value = 1 }))
        value = 2
        history.register(.init(scope: .document(documentID), affectedIDs: [documentID],
                               name: "Relink Audio", cost: 12,
                               persistentPayload: try payloadArchive("audio"),
                               undo: { value = 1 }, redo: { value = 2 }))
        try history.commitTransaction(transaction)

        XCTAssertEqual(history.undoEntries.count, 1)
        XCTAssertEqual(history.undoName, "Edit and Relink")
        XCTAssertEqual(history.undoScope, .document(documentID))
        let saved = try XCTUnwrap(history.persistentStateSnapshot()?.undo.first)
        let archive = try JSONDecoder().decode(StudioUndoPayloadArchive.self, from: saved.payload)
        XCTAssertEqual(archive.operations, [Data("edit".utf8), Data("audio".utf8)])

        try await history.undo()
        XCTAssertEqual(value, 0)
        try await history.redo()
        XCTAssertEqual(value, 2)
    }

    @MainActor
    func testUndoTransactionRestoresStateWhenUndoStepFails() async throws {
        enum FixtureError: Error { case failed }
        let history = StudioUndoHistory()
        var value = 2
        let transaction = history.beginTransaction(name: "Grouped Edit")
        history.register(.init(name: "First", cost: 1, coalescingKey: nil,
                               undo: { value = 0 }, redo: { value = 1 }))
        history.register(.init(name: "Failing Step", cost: 1, coalescingKey: nil,
                               undo: { throw FixtureError.failed }, redo: {}))
        history.register(.init(name: "Last", cost: 1, coalescingKey: nil,
                               undo: { value = 1 }, redo: { value = 2 }))
        try history.commitTransaction(transaction)

        do {
            try await history.undo()
            XCTFail("Expected the grouped undo to fail")
        } catch is FixtureError {
            XCTAssertEqual(value, 2, "Completed undo steps should be replayed to restore the starting state.")
            XCTAssertTrue(history.canUndo)
            XCTAssertFalse(history.canRedo)
        }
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

    @MainActor
    func testUndoHistoryBudgetIncludesRedoAndSerializedPayloadBytes() async throws {
        let history = StudioUndoHistory(maximumEntries: 2, maximumCost: 10)
        for index in 0..<3 {
            let payload = Data(repeating: UInt8(index), count: 4)
            history.register(.init(name: "Edit \(index)", cost: 1, coalescingKey: nil,
                                   persistentPayload: payload, undo: {}, redo: {}))
        }

        XCTAssertEqual(history.undoEntries.count, 2)
        XCTAssertLessThanOrEqual(history.estimatedCost, 10)
        try await history.undo()
        try await history.undo()
        XCTAssertEqual(history.undoEntries.count + history.redoEntries.count, 2)
        XCTAssertEqual(history.estimatedCost, 8)

        let archive = try XCTUnwrap(history.encodePersistentState())
        let restoredState = try JSONDecoder().decode(StudioUndoHistory.PersistentState.self, from: archive)
        XCTAssertEqual(restoredState.redo.count, 2)
        XCTAssertEqual(restoredState.redo.reduce(0) { $0 + $1.cost }, 8)
    }

    @MainActor
    func testUndoHistoryDropsEntriesWithUntrustedOverflowingCosts() {
        let history = StudioUndoHistory(maximumEntries: 4, maximumCost: 10)
        let record = StudioUndoHistory.PersistentEntry(name: "Imported", cost: .max, payload: Data([1]))
        let state = StudioUndoHistory.PersistentState(undo: [record], redo: [record])

        history.restorePersistentState(state) { item in
            StudioUndoHistory.Entry(name: item.name, cost: item.cost, coalescingKey: nil,
                                    persistentPayload: item.payload, undo: {}, redo: {})
        }

        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertEqual(history.estimatedCost, 0)
    }

    @MainActor
    func testUndoRedoHistoryCanBeSerializedAndRestored() async throws {
        let history = StudioUndoHistory()
        var value = "after"
        let payload = Data("patch".utf8)
        history.register(.init(name: "Edit Transcript", cost: 12, coalescingKey: nil,
                               persistentPayload: payload,
                               undo: { value = "before" }, redo: { value = "after" }))
        try await history.undo()
        let archive = try XCTUnwrap(history.encodePersistentState())
        let decoded = try JSONDecoder().decode(StudioUndoHistory.PersistentState.self, from: archive)

        let restored = StudioUndoHistory()
        restored.restorePersistentState(decoded) { record in
            StudioUndoHistory.Entry(name: record.name, cost: record.cost, coalescingKey: nil,
                                    persistentPayload: record.payload,
                                    undo: { value = "before" }, redo: { value = "after" })
        }
        XCTAssertTrue(restored.canRedo)
        try await restored.redo()
        XCTAssertEqual(value, "after")
        try await restored.undo()
        XCTAssertEqual(value, "before")
    }

    static let artifactRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: ".build-artifacts/test-runtime", directoryHint: .isDirectory)
    }()

    private func payloadArchive(_ operation: String) throws -> Data {
        try JSONEncoder().encode(StudioUndoPayloadArchive(operations: [Data(operation.utf8)]))
    }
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
