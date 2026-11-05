import CryptoKit
import XCTest

final class ModelStoreTests: XCTestCase {
    func testMultiFileInstallUsesReceiptAndRejectsCorruption() async throws {
        let root = artifactRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Data("first".utf8), second = Data("second".utf8)
        let model = descriptor(files: [("config.json", first), ("nested/model.bin", second)])
        let staged = root.appending(path: "staged", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let firstURL = staged.appending(path: "first"), secondURL = staged.appending(path: "second")
        try first.write(to: firstURL); try second.write(to: secondURL)
        let store = ModelStore(directory: root.appending(path: "models", directoryHint: .isDirectory))
        try await store.install(model, stagedFiles: ["config.json": firstURL, "nested/model.bin": secondURL])
        let installedBeforeCorruption = await store.isInstalled(model)
        XCTAssertTrue(installedBeforeCorruption)
        let installed = await store.payloadDirectory(for: model).appending(path: "nested/model.bin")
        try Data("broken".utf8).write(to: installed)
        let installedAfterCorruption = await store.isInstalled(model)
        XCTAssertFalse(installedAfterCorruption)
    }

    func testReceiptRehashesOnlyChangedMetadataAndAcceptsUnchangedContent() async throws {
        let root = artifactRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("verified".utf8)
        let model = descriptor(files: [("nested/model.bin", payload)])
        let staged = root.appending(path: "staged")
        try payload.write(to: staged)
        let store = ModelStore(directory: root.appending(path: "models", directoryHint: .isDirectory))
        try await store.install(model, stagedFiles: ["nested/model.bin": staged])
        let installed = await store.payloadDirectory(for: model).appending(path: "nested/model.bin")

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 10)], ofItemAtPath: installed.path)
        let installedAfterTouch = await store.isInstalled(model)
        XCTAssertTrue(installedAfterTouch)
        try Data("tampered".utf8).write(to: installed)
        let installedAfterTamper = await store.isInstalled(model)
        XCTAssertFalse(installedAfterTamper)
    }

    func testInterruptedInstallLeavesNoPartialModelAndMissingNestedFileInvalidatesReceipt() async throws {
        let root = artifactRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Data("first".utf8), second = Data("second".utf8)
        let model = descriptor(files: [("config.json", first), ("bundle/weights.bin", second)])
        let staged = root.appending(path: "first")
        try first.write(to: staged)
        let store = ModelStore(directory: root.appending(path: "models", directoryHint: .isDirectory))

        await XCTAssertThrowsErrorAsync {
            try await store.install(model, stagedFiles: ["config.json": staged])
        }
        let installedAfterInterruptedInstall = await store.isInstalled(model)
        XCTAssertFalse(installedAfterInterruptedInstall)

        let stagedFirst = root.appending(path: "first-again")
        let stagedSecond = root.appending(path: "second")
        try first.write(to: stagedFirst)
        try second.write(to: stagedSecond)
        try await store.install(model, stagedFiles: ["config.json": stagedFirst, "bundle/weights.bin": stagedSecond])
        let nested = await store.payloadDirectory(for: model).appending(path: "bundle/weights.bin")
        try FileManager.default.removeItem(at: nested)
        let installedAfterNestedFileRemoval = await store.isInstalled(model)
        XCTAssertFalse(installedAfterNestedFileRemoval)
    }

    func testInstallRejectsTraversalPathsBeforeWritingOutsideStaging() async throws {
        let root = artifactRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data("escape".utf8)
        let unsafe = descriptor(files: [("../escaped.bin", payload)])
        let staged = root.appending(path: "staged")
        try payload.write(to: staged)
        let store = ModelStore(directory: root.appending(path: "models", directoryHint: .isDirectory))

        await XCTAssertThrowsErrorAsync {
            try await store.install(unsafe, stagedFiles: ["../escaped.bin": staged])
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "escaped.bin").path))
    }

    func testManifestRejectsTraversalInRemoteSourcePath() {
        let digest = String(repeating: "a", count: 64)
        let unsafeFile = SpeechModelFile(path: "model.bin", sourcePath: "../model.bin", sizeBytes: 1, sha256: digest)
        let unsafe = SpeechModelDescriptor(
            id: "fixture-model", displayName: "Fixture", engine: .moonshine,
            repository: "fixture/model", revision: String(repeating: "a", count: 40),
            license: "MIT", attribution: "Fixture", languages: ["en"],
            automaticLanguageDetection: false, outputStyle: .plain,
            estimatedPeakMemoryBytes: 1, minimumMacOS: "14.0", available: true,
            unavailableReason: nil, files: [unsafeFile], entryFile: nil
        )

        XCTAssertThrowsError(try ModelStore.validateManifest(unsafe))
    }

    private func descriptor(files: [(String, Data)]) -> SpeechModelDescriptor {
        SpeechModelDescriptor(id: "fixture-model", displayName: "Fixture", engine: .moonshine, repository: "fixture/model", revision: String(repeating: "a", count: 40), license: "MIT", attribution: "Fixture", languages: ["en"], automaticLanguageDetection: false, outputStyle: .plain, estimatedPeakMemoryBytes: 1, minimumMacOS: "14.0", available: true, unavailableReason: nil, files: files.map { SpeechModelFile(path: $0.0, sizeBytes: Int64($0.1.count), sha256: SHA256.hash(data: $0.1).map { String(format: "%02x", $0) }.joined()) }, entryFile: nil)
    }

    private var artifactRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)
    }
}

private func XCTAssertThrowsErrorAsync(
    _ expression: () async throws -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
) async {
    do {
        try await expression()
        XCTFail("Expected an error", file: file, line: line)
    } catch { }
}
