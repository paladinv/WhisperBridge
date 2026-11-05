import Foundation
import XCTest
import WhisperBridgeCore

final class DiagnosticsPerformanceTests: XCTestCase {
    func testTenThousandRecordsSubmitWithoutCallerThreadContention() async throws {
        let root = Self.artifactRoot.appending(path: "diagnostics-performance-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DiagnosticStore(directory: root)
        let event = try DiagnosticEvent(
            severity: .info,
            component: .transcription,
            event: .operationCompleted,
            stage: .transcription,
            operationID: UUID(),
            model: .whisperBase,
            engine: .whisperCpp,
            outcome: .succeeded,
            duration: .milliseconds(500),
            versions: DiagnosticVersions(app: "1.0", protocolVersion: "3")
        )

        let submissionStart = ContinuousClock.now
        for _ in 0..<10_000 { store.record(event) }
        let submissionElapsed = submissionStart.duration(to: .now).timeInterval
        XCTAssertLessThan(submissionElapsed, 0.25, "Best-effort recording blocked callers for \(submissionElapsed) seconds")

        let flushStart = ContinuousClock.now
        await store.flush()
        let flushElapsed = flushStart.duration(to: .now).timeInterval
        XCTAssertLessThan(flushElapsed, 8, "Persisting bounded diagnostics took \(flushElapsed) seconds")

        let exportURL = root.deletingLastPathComponent().appending(path: "diagnostics-performance-export.json")
        defer { try? FileManager.default.removeItem(at: exportURL) }
        let exportStart = ContinuousClock.now
        _ = try await store.export(to: exportURL)
        let exportElapsed = exportStart.duration(to: .now).timeInterval
        XCTAssertLessThan(exportElapsed, 1, "Exporting the maximum retained set took \(exportElapsed) seconds")
    }

    private static let artifactRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)
}

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
