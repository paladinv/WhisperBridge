import Foundation
import Testing
@testable import WhisperBridgeCore

struct DiagnosticsTests {
    @Test("Diagnostic events expose only allowlisted structured fields")
    func allowlistedSchemaExcludesPrivateContent() throws {
        let versions = try DiagnosticVersions(app: "1.2.3", protocolVersion: "3")
        let event = try DiagnosticEvent(
            severity: .error,
            component: .transcription,
            event: .operationFailed,
            stage: .transcription,
            error: .inferenceFailed,
            operationID: UUID(),
            model: .whisperBase,
            engine: .whisperCpp,
            outcome: .failed,
            duration: .milliseconds(1_249),
            versions: versions
        )

        let data = try JSONEncoder.diagnostic.encode(event)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == [
            "schema_version", "timestamp", "severity", "component", "event", "stage", "error",
            "operation_id", "model", "engine", "outcome", "duration_ms", "versions"
        ])
        #expect(event.durationMilliseconds == 1_200)
        let serialized = try #require(String(data: data, encoding: .utf8))
        for prohibited in ["transcript", "prompt", "speaker", "clipboard", "filename", "path", "stderr", "message", "audio"] {
            #expect(!serialized.lowercased().contains("\"\(prohibited)\""))
        }
    }

    @Test("Version fields reject paths, whitespace, and oversized values")
    func rejectsFreeFormVersionContent() {
        #expect(throws: DiagnosticValidationError.invalidVersion) {
            _ = try DiagnosticVersions(app: "/Users/person/private", protocolVersion: "3")
        }
        #expect(throws: DiagnosticValidationError.invalidVersion) {
            _ = try DiagnosticVersions(app: "private transcript", protocolVersion: "3")
        }
        #expect(throws: DiagnosticValidationError.invalidVersion) {
            _ = try DiagnosticVersions(app: String(repeating: "a", count: 33), protocolVersion: "3")
        }
    }

    @Test("Invalid field combinations and unrecognized enum values do not decode")
    func validatesDecodedRecords() throws {
        let valid = try makeEvent()
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder.diagnostic.encode(valid)) as? [String: Any])
        object["event"] = "made_up_event"
        #expect(throws: (any Error).self) {
            _ = try JSONDecoder.diagnostic.decode(DiagnosticEvent.self, from: JSONSerialization.data(withJSONObject: object))
        }

        object["event"] = "operation_completed"
        object["error"] = "unknown"
        #expect(throws: DiagnosticValidationError.inconsistentFields) {
            _ = try JSONDecoder.diagnostic.decode(DiagnosticEvent.self, from: JSONSerialization.data(withJSONObject: object))
        }
    }

    @Test("Concurrent recording is complete and creates private files")
    func concurrentRecordingAndPermissions() async throws {
        let root = try freshRoot("concurrency")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DiagnosticStore(directory: root)
        let event = try makeEvent()

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 {
                group.addTask { store.record(event) }
            }
        }
        await store.flush()
        let exportURL = root.deletingLastPathComponent().appending(path: "concurrency-export.json")
        defer { try? FileManager.default.removeItem(at: exportURL) }
        #expect(try await store.export(to: exportURL) == 200)
        let payload = try JSONDecoder.diagnostic.decode(DiagnosticExport.self, from: Data(contentsOf: exportURL))
        #expect(payload.events.count == 200)

        let directoryMode = try posixMode(root)
        #expect(directoryMode == 0o700)
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            #expect(try posixMode(file) == 0o600)
        }
        #expect(try posixMode(exportURL) == 0o600)
    }

    @Test("Rotation remains bounded and export is one validated JSON object")
    func rotationCapAndExport() async throws {
        let root = try freshRoot("rotation")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixedNow = Date(timeIntervalSince1970: 1_757_937_600)
        let configuration = DiagnosticStoreConfiguration(maximumFileBytes: 700, maximumTotalBytes: 2_100)
        let store = try DiagnosticStore(directory: root, configuration: configuration, now: { fixedNow })
        for _ in 0..<100 { store.record(try makeEvent()) }
        await store.flush()

        let logs = try logFiles(in: root)
        #expect(logs.count >= 2)
        let sizes = try logs.map { try #require($0.resourceValues(forKeys: [.fileSizeKey]).fileSize) }
        #expect(sizes.allSatisfy { $0 <= 700 })
        #expect(sizes.reduce(0, +) <= 2_100)

        let destination = root.deletingLastPathComponent().appending(path: "rotation-export.json")
        defer { try? FileManager.default.removeItem(at: destination) }
        let count = try await store.export(to: destination)
        #expect(FileManager.default.fileExists(atPath: destination.path))
        let payload = try JSONDecoder.diagnostic.decode(DiagnosticExport.self, from: Data(contentsOf: destination))
        #expect(payload.events.count == count)
        #expect(payload.source == .application)
        #expect(payload.exportedAt == fixedNow)
        #expect(DiagnosticExport.suggestedFilename(at: fixedNow) == "WhisperBridge Diagnostics 2025-09-15T12-00-00.000Z.json")
        let siblings = try FileManager.default.contentsOfDirectory(at: destination.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        #expect(!siblings.contains { $0.lastPathComponent.contains("partial") })
    }

    @Test("Expired, malformed, and unknown fields never enter an export")
    func retentionAndSanitizingExport() async throws {
        let root = try freshRoot("retention")
        defer { try? FileManager.default.removeItem(at: root) }
        let fixedNow = Date(timeIntervalSince1970: 2_000_000)
        let store = try DiagnosticStore(
            directory: root,
            configuration: .init(retention: 60),
            now: { fixedNow }
        )
        store.record(try makeEvent(timestamp: fixedNow.addingTimeInterval(-61)))
        store.record(try makeEvent(timestamp: fixedNow))
        await store.flush()

        let injected = root.appending(path: "diagnostic-injected.jsonl")
        let privateMarker = "PRIVATE_TRANSCRIPT_MARKER_/Users/person/audio.wav"
        var injectedObject = try #require(JSONSerialization.jsonObject(with: JSONEncoder.diagnostic.encode(makeEvent(timestamp: fixedNow))) as? [String: Any])
        injectedObject["message"] = privateMarker
        var injectedData = try JSONSerialization.data(withJSONObject: injectedObject)
        injectedData.append(Data("\n{malformed record}\n".utf8))
        try injectedData.write(to: injected)
        let destination = root.deletingLastPathComponent().appending(path: "retention-export.json")
        defer { try? FileManager.default.removeItem(at: destination) }
        #expect(try await store.export(to: destination) == 2)
        let exported = try Data(contentsOf: destination)
        #expect(!String(decoding: exported, as: UTF8.self).contains(privateMarker))
        let payload = try JSONDecoder.diagnostic.decode(DiagnosticExport.self, from: exported)
        #expect(payload.events.map(\.timestamp) == [fixedNow, fixedNow])
    }

    @Test("A failed export leaves an existing destination untouched and no partial file")
    func atomicExportFailure() async throws {
        let root = try freshRoot("atomic")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try DiagnosticStore(directory: root)
        store.record(try makeEvent())
        await store.flush()

        let destination = root.deletingLastPathComponent().appending(path: "existing-directory", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        await #expect(throws: (any Error).self) { try await store.export(to: destination) }
        #expect((try destination.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true)
        let siblings = try FileManager.default.contentsOfDirectory(at: destination.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        #expect(!siblings.contains { $0.lastPathComponent.hasPrefix(".existing-directory.partial-") })
    }

    @Test("Recording failures are isolated from callers")
    func recordingFailureIsNonFatal() async throws {
        let parent = try freshRoot("failure")
        defer { try? FileManager.default.removeItem(at: parent) }
        let root = parent.appending(path: "diagnostics")
        let store = try DiagnosticStore(directory: root)
        try FileManager.default.removeItem(at: root)
        try Data("blocking file".utf8).write(to: root)
        store.record(try makeEvent())
        await store.flush()
        #expect((try root.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true)
    }

    private func makeEvent(timestamp: Date = Date()) throws -> DiagnosticEvent {
        try DiagnosticEvent(
            timestamp: timestamp,
            severity: .info,
            component: .transcription,
            event: .operationCompleted,
            stage: .transcription,
            operationID: UUID(),
            model: .whisperBase,
            engine: .whisperCpp,
            outcome: .succeeded,
            duration: .milliseconds(400),
            versions: DiagnosticVersions(app: "1.0", protocolVersion: "3")
        )
    }

    private func freshRoot(_ name: String) throws -> URL {
        let root = Self.artifactRoot.appending(path: "diagnostics/\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        return root
    }

    private func logFiles(in root: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
    }

    private func posixMode(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    private static let artifactRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)
}

private extension JSONEncoder {
    static var diagnostic: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var diagnostic: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
