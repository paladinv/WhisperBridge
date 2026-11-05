import XCTest
import WhisperBridgeCore

final class PerformanceTests: XCTestCase {
    @MainActor
    func testUndoHistoryCoalescesTenThousandTextUpdatesWithinBudget() {
        let history = StudioUndoHistory(maximumEntries: 100, maximumCost: 1_024 * 1_024)
        let start = ContinuousClock.now
        for index in 0..<10_000 {
            history.register(.init(
                name: "Edit Transcript", cost: 64, coalescingKey: "segment",
                undo: {}, redo: { _ = index }
            ))
        }
        let elapsed = start.duration(to: .now).timeInterval

        XCTAssertEqual(history.undoEntries.count, 1)
        XCTAssertEqual(history.estimatedCost, 64)
        XCTAssertLessThan(elapsed, 1, "Coalescing 10,000 text updates took \(elapsed) seconds")
    }

    func testLargeIndexedTranscriptSearchCompletesWithinBudget() throws {
        let root = Self.artifactRoot.appending(path: "performance/library-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try TranscriptStore(directory: root)
        var segments: [TranscriptSegment] = []
        segments.reserveCapacity(2_000)
        for index in 0..<2_000 {
            let text = index == 1_731 ? "rare searchable phrase" : "ordinary transcript content \(index)"
            segments.append(TranscriptSegment(start: Double(index), end: Double(index + 1), rawText: text))
        }
        try store.save(TranscriptDocument(title: "Large", sourceFilename: "fixture.wav", duration: 2_000, modelID: "fixture", segments: segments))

        let start = ContinuousClock.now
        let results = try store.search("rare searchable")
        let elapsed = start.duration(to: .now).timeInterval

        XCTAssertEqual(results.count, 1)
        XCTAssertLessThan(elapsed, 0.25, "FTS search over 2,000 segments took \(elapsed) seconds")
    }

    func testPinnedModelHashCompletesWithinBudget() async throws {
        let modelURL = Self.artifactRoot.appending(path: "research/ggml-base.bin")
        guard FileManager.default.fileExists(atPath: modelURL.path) else {
            throw XCTSkip("The pinned local model is required for the hashing performance test.")
        }

        let start = ContinuousClock.now
        let digest = try await ModelStore.sha256(of: modelURL)
        let elapsed = start.duration(to: .now).timeInterval

        XCTAssertEqual(digest, ModelCatalog.model(id: ModelCatalog.defaultModelID)?.files.first?.sha256)
        XCTAssertLessThan(elapsed, 3, "Hashing the 148 MB model took \(elapsed) seconds")
    }

    func testShortTranscriptionCompletesWithinBudget() async throws {
        let modelURL = Self.artifactRoot.appending(path: "research/ggml-base.bin")
        let audioURL = Self.artifactRoot.appending(path: "fixtures/whisper-smoke-real.wav")
        guard FileManager.default.fileExists(atPath: modelURL.path),
              FileManager.default.fileExists(atPath: audioURL.path) else {
            throw XCTSkip("The pinned model and local speech fixture are required for the inference performance test.")
        }

        let start = ContinuousClock.now
        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(audioURL)
        let samples = try await decoder.decode(selection) { _ in }
        let result = try await WhisperEngine().transcribe(
            samples: samples,
            modelURL: modelURL,
            language: .english,
            cancellation: TranscriptionCancellation(),
            progress: { _ in }
        )
        let elapsed = start.duration(to: .now).timeInterval

        XCTAssertFalse(result.text.isEmpty)
        XCTAssertLessThan(elapsed, 15, "A 3.1-second fixture took \(elapsed) seconds to transcribe")
    }

    private static let artifactRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: ".build-artifacts", directoryHint: .isDirectory)
    }()
}

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
