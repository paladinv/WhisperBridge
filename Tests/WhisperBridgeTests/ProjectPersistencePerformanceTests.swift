import Foundation
import XCTest
import WhisperBridgeCore

final class ProjectPersistencePerformanceTests: XCTestCase {
    func testIncrementalProjectUpdatesDoNotRewriteMedia() throws {
        let root = Self.artifactRoot.appending(path: "project-performance-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let media = root.appending(path: "fixture.wav")
        try Data(repeating: 0x31, count: 8 * 1_024 * 1_024).write(to: media)
        var segments = (0..<2_000).map { TranscriptSegment(start: Double($0), end: Double($0 + 1), rawText: "segment \($0)") }
        var document = TranscriptDocument(title: "Large", sourceFilename: "fixture.wav", duration: 2_000, modelID: "test", segments: segments)
        let project = root.appending(path: "large.whisperbridge")
        try WhisperBridgeProjectStore.create(document: document, workspace: .init(rangeEnd: 2_000), mediaURL: media, at: project)
        let initialSize = try XCTUnwrap(project.resourceValues(forKeys: [.fileSizeKey]).fileSize)

        let start = ContinuousClock.now
        for index in 0..<20 {
            segments[index].editedText = "edited \(index)"
            document.segments = segments
            try WhisperBridgeProjectStore.update(document: document, workspace: .init(playbackTime: Double(index), rangeEnd: 2_000), at: project)
        }
        let elapsed = start.duration(to: .now).projectSeconds
        let finalSize = try XCTUnwrap(project.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertLessThan(elapsed, 3, "Twenty large-document incremental saves took \(elapsed) seconds")
        XCTAssertLessThan(finalSize - initialSize, 2 * 1_024 * 1_024, "Incremental saves grew as though media was rewritten")
    }

    func testEncryptedProjectUpdatesStayWithinBudget() throws {
        let root = Self.artifactRoot.appending(path: "encrypted-project-performance-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let segments = (0..<2_000).map { TranscriptSegment(start: Double($0), end: Double($0 + 1), rawText: "segment \($0)") }
        var document = TranscriptDocument(title: "Encrypted", sourceFilename: "none", duration: 2_000,
                                          modelID: "test", segments: segments)
        let project = root.appending(path: "encrypted.whisperbridge")
        let clock = ContinuousClock()
        let start = clock.now
        let context = try WhisperBridgeProjectStore.create(document: document, workspace: .init(rangeEnd: 2_000),
                                                           mediaURL: nil, at: project, passphrase: "performance passphrase")
        var revision = context.revision
        for index in 0..<10 {
            document.segments[index].editedText = "edited \(index)"
            revision = try WhisperBridgeProjectStore.update(document: document, workspace: .init(rangeEnd: 2_000),
                                                              at: project, expectedRevision: revision,
                                                              encryptionKeyData: context.encryptionKeyData)
        }
        let elapsed = start.duration(to: clock.now).projectSeconds
        XCTAssertLessThan(elapsed, 4, "Encrypted project creation and updates took \(elapsed) seconds")
    }

    private static let artifactRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)
}

private extension Duration {
    var projectSeconds: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
