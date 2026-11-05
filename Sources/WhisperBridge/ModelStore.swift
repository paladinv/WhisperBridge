import CryptoKit
import Foundation

private struct VerifiedModelFile: Codable, Sendable {
    let path: String
    let sizeBytes: Int64
    let modifiedAt: TimeInterval
    let sha256: String
}

private struct ModelVerificationReceipt: Codable, Sendable {
    let modelID: String
    let revision: String
    let files: [VerifiedModelFile]
}

actor ModelStore {
    let directory: URL

    init(directory: URL? = nil) {
        if let directory { self.directory = directory }
        else if let override = ProcessInfo.processInfo.environment["WHISPERBRIDGE_DATA_DIR"] {
            self.directory = URL(fileURLWithPath: override, isDirectory: true).appending(path: "models", directoryHint: .isDirectory)
        } else {
            self.directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "WhisperBridge/models", directoryHint: .isDirectory)
        }
    }

    func modelRoot(for model: SpeechModelDescriptor) -> URL {
        directory.appending(path: model.id, directoryHint: .isDirectory).appending(path: model.revision, directoryHint: .isDirectory)
    }

    func payloadDirectory(for model: SpeechModelDescriptor) -> URL {
        let root = modelRoot(for: model)
        guard model.engine != .whisperCpp && model.engine != .nemotron else { return root }
        return root.appending(path: "mlx-audio", directoryHint: .isDirectory)
            .appending(path: model.repository.replacingOccurrences(of: "/", with: "_"), directoryHint: .isDirectory)
    }

    func entryURL(for model: SpeechModelDescriptor) -> URL? {
        model.entryFile.map { payloadDirectory(for: model).appending(path: $0) }
    }

    func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    func isInstalled(_ model: SpeechModelDescriptor) async -> Bool {
        guard model.available, !model.files.isEmpty else { return false }
        do {
            try Self.validateManifest(model)
            try prepareDirectory()
            try await migrateLegacyBaseIfNeeded(model)
            let root = modelRoot(for: model)
            let receipt = try JSONDecoder().decode(ModelVerificationReceipt.self, from: Data(contentsOf: root.appending(path: "verification.json")))
            guard receipt.modelID == model.id, receipt.revision == model.revision, receipt.files.count == model.files.count else { return false }
            var refreshedFiles: [VerifiedModelFile] = []
            var receiptChanged = false
            for file in model.files {
                let url = payloadDirectory(for: model).appending(path: file.path)
                let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey])
                guard values.isRegularFile == true, Int64(values.fileSize ?? 0) == file.sizeBytes,
                      let cached = receipt.files.first(where: { $0.path == file.path }),
                      cached.sha256 == file.sha256, cached.sizeBytes == file.sizeBytes,
                      let modifiedAt = values.contentModificationDate?.timeIntervalSince1970 else { return false }
                if cached.modifiedAt == modifiedAt {
                    refreshedFiles.append(cached)
                } else {
                    guard try await Self.sha256(of: url) == file.sha256 else { return false }
                    refreshedFiles.append(.init(path: file.path, sizeBytes: file.sizeBytes, modifiedAt: modifiedAt, sha256: file.sha256))
                    receiptChanged = true
                }
            }
            if receiptChanged {
                try JSONEncoder().encode(ModelVerificationReceipt(
                    modelID: model.id, revision: model.revision, files: refreshedFiles
                )).write(to: root.appending(path: "verification.json"), options: .atomic)
            }
            return true
        } catch { return false }
    }

    func install(_ model: SpeechModelDescriptor, stagedFiles: [String: URL]) async throws {
        try Self.validateManifest(model)
        try prepareDirectory()
        let parent = directory.appending(path: model.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stagingRoot = parent.appending(path: "\(model.revision).partial-\(UUID().uuidString)", directoryHint: .isDirectory)
        let stagingPayload = model.engine == .whisperCpp || model.engine == .nemotron ? stagingRoot : stagingRoot
            .appending(path: "mlx-audio", directoryHint: .isDirectory)
            .appending(path: model.repository.replacingOccurrences(of: "/", with: "_"), directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: stagingPayload, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var verified: [VerifiedModelFile] = []
            for file in model.files {
                guard let source = stagedFiles[file.path] else { throw AppFailure.modelInvalid }
                let destination = stagingPayload.appending(path: file.path)
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let values = try source.resourceValues(forKeys: [.fileSizeKey])
                guard Int64(values.fileSize ?? 0) == file.sizeBytes, try await Self.sha256(of: source) == file.sha256 else { throw AppFailure.modelInvalid }
                try FileManager.default.moveItem(at: source, to: destination)
                let installed = try destination.resourceValues(forKeys: [.contentModificationDateKey])
                verified.append(.init(path: file.path, sizeBytes: file.sizeBytes, modifiedAt: installed.contentModificationDate?.timeIntervalSince1970 ?? 0, sha256: file.sha256))
            }
            try JSONEncoder().encode(ModelVerificationReceipt(modelID: model.id, revision: model.revision, files: verified))
                .write(to: stagingRoot.appending(path: "verification.json"), options: .atomic)
            let finalRoot = modelRoot(for: model)
            if FileManager.default.fileExists(atPath: finalRoot.path) { try FileManager.default.removeItem(at: finalRoot) }
            try FileManager.default.moveItem(at: stagingRoot, to: finalRoot)
        } catch {
            try? FileManager.default.removeItem(at: stagingRoot)
            throw error
        }
    }

    func remove(_ model: SpeechModelDescriptor) throws {
        let root = directory.appending(path: model.id, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    func availableCapacity() throws -> Int64? {
        try prepareDirectory()
        let values = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        return values.volumeAvailableCapacityForImportantUsage ?? values.volumeAvailableCapacity.map(Int64.init)
    }

    private func migrateLegacyBaseIfNeeded(_ model: SpeechModelDescriptor) async throws {
        guard model.id == ModelCatalog.defaultModelID, model.files.count == 1 else { return }
        let legacyCandidates = [
            directory.deletingLastPathComponent().appending(path: "Models/ggml-base.bin"),
            directory.deletingLastPathComponent().appending(path: "ggml-base.bin"),
        ]
        guard let legacy = legacyCandidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
              !FileManager.default.fileExists(atPath: modelRoot(for: model).path) else { return }
        let file = model.files[0]
        let values = try legacy.resourceValues(forKeys: [.fileSizeKey])
        guard Int64(values.fileSize ?? 0) == file.sizeBytes, try await Self.sha256(of: legacy) == file.sha256 else { return }
        let root = modelRoot(for: model)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = root.appending(path: file.path)
        try FileManager.default.moveItem(at: legacy, to: destination)
        let installed = try destination.resourceValues(forKeys: [.contentModificationDateKey])
        let receipt = ModelVerificationReceipt(modelID: model.id, revision: model.revision, files: [.init(path: file.path, sizeBytes: file.sizeBytes, modifiedAt: installed.contentModificationDate?.timeIntervalSince1970 ?? 0, sha256: file.sha256)])
        try JSONEncoder().encode(receipt).write(to: root.appending(path: "verification.json"), options: .atomic)
    }

    static func sha256(of url: URL) async throws -> String {
        try await Task.detached(priority: .utility) {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while let data = try handle.read(upToCount: 1_048_576), !data.isEmpty {
                try Task.checkCancellation()
                hasher.update(data: data)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    static func validateManifest(_ model: SpeechModelDescriptor) throws {
        let safeIdentifier = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard !model.id.isEmpty,
              model.id.unicodeScalars.allSatisfy(safeIdentifier.contains),
              model.revision.count == 40,
              model.revision.allSatisfy({ $0.isHexDigit && !$0.isUppercase }),
              model.repository.split(separator: "/", omittingEmptySubsequences: false).count == 2 else {
            throw AppFailure.modelInvalid
        }
        var paths = Set<String>()
        for file in model.files {
            let components = file.path.split(separator: "/", omittingEmptySubsequences: false)
            let sourceComponents = file.downloadPath.split(separator: "/", omittingEmptySubsequences: false)
            guard paths.insert(file.path).inserted,
                  !file.path.hasPrefix("/"), !components.isEmpty,
                  components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  !file.downloadPath.hasPrefix("/"), !sourceComponents.isEmpty,
                  sourceComponents.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
                  file.sizeBytes > 0, file.sha256.count == 64,
                  file.sha256.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw AppFailure.modelInvalid
            }
        }
    }
}

actor ModelDownloader {
    func download(_ model: SpeechModelDescriptor, store: ModelStore, progress: @escaping @Sendable (Double) -> Void) async throws {
        try ModelStore.validateManifest(model)
        guard model.available else { throw AppFailure.modelDownloadFailed(model.unavailableReason ?? "This model is unavailable.") }
        if let minimumMemory = model.minimumMemoryBytes,
           ProcessInfo.processInfo.physicalMemory < UInt64(minimumMemory) {
            throw AppFailure.modelDownloadFailed("Nemotron requires at least 32 GB of unified memory.")
        }
        let required = model.downloadBytes + max(64 * 1_048_576, model.downloadBytes / 10)
        if let capacity = try await store.availableCapacity(), capacity < required {
            throw AppFailure.modelDownloadFailed("Free at least \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) and try again.")
        }
        let root = store.directory
        let staging = root.appending(path: ".downloads/\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var stagedFiles: [String: URL] = [:]
        var completed: Int64 = 0
        do {
            for file in model.files {
                let destination = staging.appending(path: UUID().uuidString)
                _ = FileManager.default.createFile(atPath: destination.path, contents: nil, attributes: [.posixPermissions: 0o600])
                let handle = try FileHandle(forWritingTo: destination)
                let url = try Self.downloadURL(for: file, in: model)
                var request = URLRequest(url: url)
                request.setValue("WhisperBridge/1.0", forHTTPHeaderField: "User-Agent")
                let (bytes, response) = try await URLSession.shared.bytes(for: request)
                guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode else {
                    let status = (response as? HTTPURLResponse)?.statusCode.description ?? "an unexpected response"
                    throw AppFailure.modelDownloadFailed("The model server returned \(status) for \(file.downloadPath).")
                }
                var buffer = Data(); buffer.reserveCapacity(65_536)
                var fileBytes: Int64 = 0
                for try await byte in bytes {
                    try Task.checkCancellation()
                    buffer.append(byte); fileBytes += 1
                    if buffer.count >= 65_536 {
                        try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true)
                        progress(min(Double(completed + fileBytes) / Double(max(model.downloadBytes, 1)), 0.99))
                    }
                }
                if !buffer.isEmpty { try handle.write(contentsOf: buffer) }
                try handle.close()
                guard fileBytes == file.sizeBytes else { throw AppFailure.modelInvalid }
                stagedFiles[file.path] = destination; completed += file.sizeBytes
            }
            try await store.install(model, stagedFiles: stagedFiles)
            try? FileManager.default.removeItem(at: staging)
            progress(1)
        } catch is CancellationError {
            try? FileManager.default.removeItem(at: staging); throw CancellationError()
        } catch let error as AppFailure {
            try? FileManager.default.removeItem(at: staging); throw error
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw AppFailure.modelDownloadFailed(error.localizedDescription)
        }
    }

    static func downloadURL(for file: SpeechModelFile, in model: SpeechModelDescriptor) throws -> URL {
        let encoded = file.downloadPath.split(separator: "/").map {
            String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0)
        }.joined(separator: "/")
        guard let url = URL(string: "https://huggingface.co/\(model.repository)/resolve/\(model.revision)/\(encoded)") else {
            throw AppFailure.modelInvalid
        }
        return url
    }
}
