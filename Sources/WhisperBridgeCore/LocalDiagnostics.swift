import Darwin
import Foundation

/// A privacy-safe sink for local diagnostic events. Implementations must treat recording as best effort.
public protocol DiagnosticRecording: Sendable {
    func record(_ event: DiagnosticEvent)
}

public struct NullDiagnosticRecorder: DiagnosticRecording {
    public init() {}
    public func record(_ event: DiagnosticEvent) {}
}

public enum DiagnosticSeverity: String, Codable, CaseIterable, Sendable {
    case debug, info, warning, error
}

public enum DiagnosticComponent: String, Codable, CaseIterable, Sendable {
    case application
    case modelStore = "model_store"
    case mediaImport = "media_import"
    case transcription
    case diarization
    case transcriptExport = "transcript_export"
    case diagnosticsExport = "diagnostics_export"
    case projectPersistence = "project_persistence"
    case plugin
    case helper
}

public enum DiagnosticEventCode: String, Codable, CaseIterable, Sendable {
    case operationStarted = "operation_started"
    case stageChanged = "stage_changed"
    case operationCompleted = "operation_completed"
    case operationCancelled = "operation_cancelled"
    case operationFailed = "operation_failed"
}

public enum DiagnosticStageCode: String, Codable, CaseIterable, Sendable {
    case modelDownload = "model_download"
    case modelVerification = "model_verification"
    case mediaInspection = "media_inspection"
    case mediaImport = "media_import"
    case audioDecode = "audio_decode"
    case transcription
    case diarization
    case transcriptExport = "transcript_export"
    case diagnosticsExport = "diagnostics_export"
    case projectOpen = "project_open"
    case projectSave = "project_save"
}

public enum DiagnosticErrorCode: String, Codable, CaseIterable, Sendable {
    case cancelled
    case invalidInput = "invalid_input"
    case unsupportedFormat = "unsupported_format"
    case permissionDenied = "permission_denied"
    case unavailable
    case modelMissing = "model_missing"
    case modelInvalid = "model_invalid"
    case downloadFailed = "download_failed"
    case decodeFailed = "decode_failed"
    case inferenceFailed = "inference_failed"
    case exportFailed = "export_failed"
    case storageFailed = "storage_failed"
    case unknown
}

public enum DiagnosticOutcome: String, Codable, CaseIterable, Sendable {
    case succeeded, failed, cancelled
}

public enum DiagnosticEngineIdentifier: String, Codable, CaseIterable, Sendable {
    case whisperCpp = "whisper_cpp"
    case mlx
    case nemotronCpp = "nemotron_cpp"
    case fluidAudio = "fluid_audio"
    case system
    case unknown
}

/// Coarse, non-user-provided model families. Exact paths, repositories, and filenames are intentionally unsupported.
public enum DiagnosticModelIdentifier: String, Codable, CaseIterable, Sendable {
    case whisperTiny = "whisper_tiny"
    case whisperBase = "whisper_base"
    case whisperSmall = "whisper_small"
    case whisperMedium = "whisper_medium"
    case whisperLarge = "whisper_large"
    case whisperLargeTurbo = "whisper_large_turbo"
    case parakeet
    case moss
    case cohere
    case granite
    case nemotron
    case unknown
}

public struct DiagnosticVersions: Codable, Equatable, Sendable {
    public let app: String
    public let plugin: String?
    public let protocolVersion: String

    enum CodingKeys: String, CodingKey {
        case app = "app_version"
        case plugin = "plugin_version"
        case protocolVersion = "protocol_version"
    }

    public init(app: String, plugin: String? = nil, protocolVersion: String) throws {
        guard Self.isSafeVersion(app), Self.isSafeVersion(protocolVersion), plugin.map(Self.isSafeVersion) ?? true else {
            throw DiagnosticValidationError.invalidVersion
        }
        self.app = app
        self.plugin = plugin
        self.protocolVersion = protocolVersion
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            app: values.decode(String.self, forKey: .app),
            plugin: values.decodeIfPresent(String.self, forKey: .plugin),
            protocolVersion: values.decode(String.self, forKey: .protocolVersion)
        )
    }

    private static func isSafeVersion(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= 32 else { return false }
        return value.unicodeScalars.allSatisfy {
            CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._+-").contains($0)
        }
    }
}

public struct DiagnosticEvent: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public let schemaVersion: Int
    public let timestamp: Date
    public let severity: DiagnosticSeverity
    public let component: DiagnosticComponent
    public let event: DiagnosticEventCode
    public let stage: DiagnosticStageCode?
    public let error: DiagnosticErrorCode?
    public let operationID: UUID
    public let model: DiagnosticModelIdentifier?
    public let engine: DiagnosticEngineIdentifier?
    public let outcome: DiagnosticOutcome?
    /// Duration rounded to 100 ms and capped at seven days.
    public let durationMilliseconds: Int?
    public let versions: DiagnosticVersions

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case timestamp, severity, component, event, stage, error
        case operationID = "operation_id"
        case model, engine, outcome
        case durationMilliseconds = "duration_ms"
        case versions
    }

    public init(
        timestamp: Date = Date(),
        severity: DiagnosticSeverity,
        component: DiagnosticComponent,
        event: DiagnosticEventCode,
        stage: DiagnosticStageCode? = nil,
        error: DiagnosticErrorCode? = nil,
        operationID: UUID,
        model: DiagnosticModelIdentifier? = nil,
        engine: DiagnosticEngineIdentifier? = nil,
        outcome: DiagnosticOutcome? = nil,
        duration: Duration? = nil,
        versions: DiagnosticVersions
    ) throws {
        let milliseconds = duration.map(Self.coarseMilliseconds)
        try Self.validate(event: event, error: error, outcome: outcome, durationMilliseconds: milliseconds)
        self.schemaVersion = Self.schemaVersion
        self.timestamp = timestamp
        self.severity = severity
        self.component = component
        self.event = event
        self.stage = stage
        self.error = error
        self.operationID = operationID
        self.model = model
        self.engine = engine
        self.outcome = outcome
        self.durationMilliseconds = milliseconds
        self.versions = versions
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.schemaVersion else { throw DiagnosticValidationError.unsupportedSchema }
        let event = try values.decode(DiagnosticEventCode.self, forKey: .event)
        let error = try values.decodeIfPresent(DiagnosticErrorCode.self, forKey: .error)
        let outcome = try values.decodeIfPresent(DiagnosticOutcome.self, forKey: .outcome)
        let durationMilliseconds = try values.decodeIfPresent(Int.self, forKey: .durationMilliseconds)
        try Self.validate(event: event, error: error, outcome: outcome, durationMilliseconds: durationMilliseconds)
        self.schemaVersion = schemaVersion
        self.timestamp = try values.decode(Date.self, forKey: .timestamp)
        self.severity = try values.decode(DiagnosticSeverity.self, forKey: .severity)
        self.component = try values.decode(DiagnosticComponent.self, forKey: .component)
        self.event = event
        self.stage = try values.decodeIfPresent(DiagnosticStageCode.self, forKey: .stage)
        self.error = error
        self.operationID = try values.decode(UUID.self, forKey: .operationID)
        self.model = try values.decodeIfPresent(DiagnosticModelIdentifier.self, forKey: .model)
        self.engine = try values.decodeIfPresent(DiagnosticEngineIdentifier.self, forKey: .engine)
        self.outcome = outcome
        self.durationMilliseconds = durationMilliseconds
        self.versions = try values.decode(DiagnosticVersions.self, forKey: .versions)
    }

    private static func validate(event: DiagnosticEventCode, error: DiagnosticErrorCode?, outcome: DiagnosticOutcome?, durationMilliseconds: Int?) throws {
        if let durationMilliseconds, !(0...(7 * 24 * 60 * 60 * 1_000)).contains(durationMilliseconds) {
            throw DiagnosticValidationError.invalidDuration
        }
        if error != nil && event != .operationFailed { throw DiagnosticValidationError.inconsistentFields }
        if outcome == .failed && event != .operationFailed { throw DiagnosticValidationError.inconsistentFields }
        if outcome == .cancelled && event != .operationCancelled { throw DiagnosticValidationError.inconsistentFields }
    }

    private static func coarseMilliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        let raw = max(0, Double(parts.seconds) * 1_000 + Double(parts.attoseconds) / 1_000_000_000_000_000)
        let maximum = 7 * 24 * 60 * 60 * 1_000
        let bounded = min(Double(maximum), raw)
        return min(maximum, Int((bounded / 100).rounded()) * 100)
    }
}

public enum DiagnosticValidationError: Error, Equatable, Sendable {
    case invalidVersion
    case invalidDuration
    case inconsistentFields
    case unsupportedSchema
    case invalidExport
}

public struct DiagnosticExport: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public let schemaVersion: Int
    public let exportedAt: Date
    public let source: DiagnosticExportSource
    public let events: [DiagnosticEvent]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case exportedAt = "exported_at"
        case source, events
    }

    public init(exportedAt: Date, source: DiagnosticExportSource, events: [DiagnosticEvent]) {
        schemaVersion = Self.schemaVersion
        self.exportedAt = exportedAt
        self.source = source
        self.events = events
    }

    public static func suggestedFilename(at date: Date = Date()) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.string(from: date).replacingOccurrences(of: ":", with: "-")
        return "WhisperBridge Diagnostics \(timestamp).json"
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == Self.schemaVersion else { throw DiagnosticValidationError.unsupportedSchema }
        exportedAt = try values.decode(Date.self, forKey: .exportedAt)
        source = try values.decode(DiagnosticExportSource.self, forKey: .source)
        events = try values.decode([DiagnosticEvent].self, forKey: .events)
    }
}

public enum DiagnosticExportSource: String, Codable, CaseIterable, Sendable {
    case application, plugin
}

public struct DiagnosticStoreConfiguration: Sendable {
    public let maximumFileBytes: Int
    public let maximumTotalBytes: Int
    public let retention: TimeInterval

    public init(maximumFileBytes: Int = 1_048_576, maximumTotalBytes: Int = 5 * 1_048_576, retention: TimeInterval = 7 * 24 * 60 * 60) {
        self.maximumFileBytes = max(512, maximumFileBytes)
        self.maximumTotalBytes = max(self.maximumFileBytes, maximumTotalBytes)
        self.retention = max(1, retention)
    }
}

/// A bounded JSON-lines store. Writes are serialized off the caller's thread and failures are intentionally swallowed.
public final class DiagnosticStore: DiagnosticRecording, @unchecked Sendable {
    public static func defaultDirectory(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let root = environment["WHISPERBRIDGE_DATA_DIR"] {
            return URL(fileURLWithPath: root, isDirectory: true).appending(path: "diagnostics", directoryHint: .isDirectory)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "LM Studio/WhisperBridge/diagnostics", directoryHint: .isDirectory)
    }

    public let directory: URL
    private let configuration: DiagnosticStoreConfiguration
    private let queue = DispatchQueue(label: "com.paladinv.WhisperBridge.local-diagnostics", qos: .utility)
    private let now: @Sendable () -> Date
    // Accessed only on `queue`; cached so the recording hot path does not enumerate the directory.
    private var activeFile: URL?
    private var activeFileBytes = 0
    private var totalBytes = 0
    private var stateLoaded = false

    public init(
        directory: URL = DiagnosticStore.defaultDirectory(),
        configuration: DiagnosticStoreConfiguration = .init(),
        now: @escaping @Sendable () -> Date = Date.init
    ) throws {
        self.directory = directory
        self.configuration = configuration
        self.now = now
        try Self.secureDirectory(directory)
    }

    public func record(_ event: DiagnosticEvent) {
        queue.async { [self] in
            do { try append(event) }
            catch { /* Diagnostics must never alter product behavior. */ }
        }
    }

    /// Waits for previously submitted best-effort writes and applies retention/cap maintenance.
    public func flush() async {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                try? maintain()
                continuation.resume()
            }
        }
    }

    /// Writes one validated JSON object using a same-directory temporary and atomic rename.
    @discardableResult
    public func export(to destination: URL, source: DiagnosticExportSource = .application) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    try maintain()
                    let events = try loadEvents().sorted { $0.timestamp < $1.timestamp }
                    let payload = DiagnosticExport(exportedAt: now(), source: source, events: events)
                    let encoder = Self.encoder
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    let data = try encoder.encode(payload)
                    guard let validated = try? Self.decoder.decode(DiagnosticExport.self, from: data),
                          validated.schemaVersion == DiagnosticExport.schemaVersion,
                          validated.source == source,
                          validated.events.count == events.count else {
                        throw DiagnosticValidationError.invalidExport
                    }
                    try Self.atomicWrite(data, to: destination)
                    continuation.resume(returning: events.count)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func append(_ event: DiagnosticEvent) throws {
        try Self.secureDirectory(directory)
        let encoder = Self.encoder
        var data = try encoder.encode(event)
        data.append(0x0A)
        if !stateLoaded { try refreshState() }
        if activeFile == nil || activeFileBytes + data.count > configuration.maximumFileBytes {
            activeFile = directory.appending(path: "diagnostic-\(Int(now().timeIntervalSince1970))-\(UUID().uuidString).jsonl")
            FileManager.default.createFile(atPath: activeFile!.path, contents: nil, attributes: [.posixPermissions: 0o600])
            activeFileBytes = 0
        }
        let handle = try FileHandle(forWritingTo: activeFile!)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        activeFileBytes += data.count
        totalBytes += data.count
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: activeFile!.path)
        if totalBytes > configuration.maximumTotalBytes {
            try enforceTotalCap()
            try refreshState()
        }
    }

    private func maintain() throws {
        try Self.secureDirectory(directory)
        let cutoff = now().addingTimeInterval(-configuration.retention)
        let encoder = Self.encoder
        for file in try logFiles() {
            let retained = try events(in: file).filter { $0.timestamp >= cutoff }
            if retained.isEmpty {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            var data = Data()
            for event in retained {
                data.append(try encoder.encode(event))
                data.append(0x0A)
            }
            try Self.atomicWrite(data, to: file)
        }
        try enforceTotalCap()
        try refreshState()
    }

    private func loadEvents() throws -> [DiagnosticEvent] {
        try logFiles().flatMap(events(in:))
    }

    private func events(in file: URL) throws -> [DiagnosticEvent] {
        let data = try Data(contentsOf: file, options: [.mappedIfSafe])
        return data.split(separator: 0x0A).compactMap { try? Self.decoder.decode(DiagnosticEvent.self, from: Data($0)) }
    }

    private func logFiles() throws -> [URL] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
            .filter { url in
                url.lastPathComponent.hasPrefix("diagnostic-") && url.pathExtension == "jsonl" && (try? url.resourceValues(forKeys: keys).isRegularFile) == true
            }
            .sorted { left, right in
                let l = (try? left.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let r = (try? right.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                if l == r { return left.lastPathComponent < right.lastPathComponent }
                return l < r
            }
    }

    private func enforceTotalCap() throws {
        var files = try logFiles()
        var total = try files.reduce(0) { $0 + (try fileSize($1)) }
        while total > configuration.maximumTotalBytes, files.count > 1 {
            let oldest = files.removeFirst()
            total -= try fileSize(oldest)
            try FileManager.default.removeItem(at: oldest)
        }
    }

    private func refreshState() throws {
        let files = try logFiles()
        activeFile = files.last
        activeFileBytes = try activeFile.map(fileSize) ?? 0
        totalBytes = try files.reduce(0) { $0 + (try fileSize($1)) }
        stateLoaded = true
    }

    private func fileSize(_ file: URL) throws -> Int {
        try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    private static func secureDirectory(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    private static func atomicWrite(_ data: Data, to destination: URL) throws {
        // Foundation coordinates the atomic replacement with the sandbox extension
        // granted for an NSSavePanel destination. Creating our own sibling temporary
        // can be denied even when the selected destination itself is writable.
        try data.write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    private static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
