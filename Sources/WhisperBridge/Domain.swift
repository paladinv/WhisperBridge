import Foundation

enum AppPhase: Equatable {
    case checkingModel
    case needsModel
    case downloadingModel
    case ready
    case inspectingAudio
    case decoding
    case transcribing
    case review
    case failed

    var label: String {
        switch self {
        case .checkingModel: "Checking speech model…"
        case .needsModel: "Speech model required"
        case .downloadingModel: "Downloading speech model…"
        case .ready: "Ready"
        case .inspectingAudio: "Checking audio…"
        case .decoding: "Preparing audio…"
        case .transcribing: "Transcribing locally…"
        case .review: "Transcript ready"
        case .failed: "Needs attention"
        }
    }
}

struct AudioSelection: Equatable, Sendable {
    let url: URL
    let displayName: String
    let byteCount: Int64
    let duration: TimeInterval

    var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        let seconds = Int(duration.rounded())
        return "\(size) · \(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

struct Transcript: Equatable, Sendable {
    let rawText: String
    var editedText: String
    let detectedLanguage: String?

    var isDirty: Bool { editedText != rawText }
}

enum LanguageOption: String, CaseIterable, Identifiable, Sendable {
    case auto
    case english = "en"
    case french = "fr"
    case spanish = "es"
    case german = "de"
    case italian = "it"
    case portuguese = "pt"
    case japanese = "ja"
    case chinese = "zh"
    case korean = "ko"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: "Detect automatically"
        case .english: "English"
        case .french: "French"
        case .spanish: "Spanish"
        case .german: "German"
        case .italian: "Italian"
        case .portuguese: "Portuguese"
        case .japanese: "Japanese"
        case .chinese: "Chinese"
        case .korean: "Korean"
        }
    }
}

enum FilePolicy {
    static let maximumBytes: Int64 = 500 * 1_024 * 1_024
    static let maximumDuration: TimeInterval = 7_200
    static let allowedExtensions: Set<String> = ["wav", "mp3", "m4a", "aac", "flac", "ogg", "opus", "mov", "mp4"]

    static func validate(url: URL, byteCount: Int64, duration: TimeInterval) throws {
        guard allowedExtensions.contains(url.pathExtension.lowercased()) else {
            throw AppFailure.unsupportedFormat
        }
        guard byteCount <= maximumBytes else { throw AppFailure.fileTooLarge }
        guard duration <= maximumDuration else { throw AppFailure.audioTooLong }
        guard duration.isFinite, duration > 0 else { throw AppFailure.unreadableAudio }
    }
}

enum AppFailure: LocalizedError, Equatable {
    case unsupportedFormat
    case fileTooLarge
    case audioTooLong
    case unreadableAudio
    case noAudioTrack
    case decodeFailed(String)
    case modelDownloadFailed(String)
    case modelInvalid
    case modelUnavailable
    case modelUnsupported(String)
    case transcriptionFailed
    case noSpeech
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "Choose a WAV, MP3, M4A, AAC, FLAC, OGG, Opus, MOV, or MP4 media file."
        case .fileTooLarge: "This file is larger than the 500 MiB limit."
        case .audioTooLong: "This recording is longer than the 2-hour limit."
        case .unreadableAudio: "This file does not contain readable audio."
        case .noAudioTrack: "No audio track was found in this file."
        case .decodeFailed(let detail): "The audio could not be prepared. \(detail)"
        case .modelDownloadFailed(let detail): "The speech model could not be downloaded. \(detail)"
        case .modelInvalid: "The speech model is incomplete or did not pass verification. Download it again."
        case .modelUnavailable: "Download the speech model before transcribing."
        case .modelUnsupported(let detail): detail
        case .transcriptionFailed: "Whisper could not transcribe this recording."
        case .noSpeech: "No speech was detected. Try another recording or check its volume."
        case .saveFailed(let detail): "The transcript could not be saved. \(detail)"
        }
    }
}

enum BatchJobState: String, Codable, Sendable {
    case queued, interrupted, needsSource, inspecting, decoding, transcribing, completed, failed, cancelled

    var isRunning: Bool { self == .inspecting || self == .decoding || self == .transcribing }

    var label: String {
        switch self {
        case .queued: "Queued"
        case .interrupted: "Interrupted"
        case .needsSource: "Source file missing"
        case .inspecting: "Checking audio"
        case .decoding: "Preparing audio"
        case .transcribing: "Transcribing"
        case .completed: "Completed"
        case .failed: "Failed"
        case .cancelled: "Cancelled"
        }
    }
}

struct BatchTranscriptionJob: Identifiable, Codable, Sendable {
    let id: UUID
    var sourceURL: URL
    var sourceBookmark: Data?
    var state: BatchJobState
    var progress: Double
    var transcriptID: UUID?
    var error: String?

    init(id: UUID = UUID(), sourceURL: URL, sourceBookmark: Data? = nil, state: BatchJobState = .queued, progress: Double = 0, transcriptID: UUID? = nil, error: String? = nil) {
        self.id = id
        self.sourceURL = sourceURL
        self.sourceBookmark = sourceBookmark
        self.state = state
        self.progress = progress
        self.transcriptID = transcriptID
        self.error = error
    }

    var displayName: String { sourceURL.lastPathComponent }
}

struct BatchQueueArchive: Codable {
    static let currentVersion = 1
    private static let maximumJobs = 500
    private static let maximumFileBytes = 5 * 1_024 * 1_024

    let version: Int
    var jobs: [BatchTranscriptionJob]

    init(jobs: [BatchTranscriptionJob]) {
        version = Self.currentVersion
        self.jobs = jobs
    }

    static func load(from url: URL) throws -> [BatchTranscriptionJob] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard ((attributes[.size] as? NSNumber)?.intValue ?? 0) <= maximumFileBytes else {
            throw CocoaError(.fileReadTooLarge)
        }
        let archive = try JSONDecoder().decode(BatchQueueArchive.self, from: Data(contentsOf: url))
        guard archive.version == currentVersion, archive.jobs.count <= maximumJobs else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return archive.jobs.map { persisted in
            var job = persisted
            if job.state == .queued || job.state.isRunning {
                job.state = .interrupted
                job.progress = 0
            }
            return job
        }
    }

    static func save(_ jobs: [BatchTranscriptionJob], to url: URL) throws {
        let retained = jobs.filter { $0.state != .completed }
        guard retained.count <= maximumJobs else { throw CocoaError(.fileWriteOutOfSpace) }
        guard !retained.isEmpty else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        var snapshot = retained
        for index in snapshot.indices where snapshot[index].state == .queued || snapshot[index].state.isRunning {
            snapshot[index].state = .interrupted
            snapshot[index].progress = 0
        }
        let parent = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(BatchQueueArchive(jobs: snapshot))
        guard data.count <= maximumFileBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// A small, app-owned undo stack. Entries carry semantic inverse operations
/// instead of retaining whole workspace snapshots, so large transcripts do not
/// become progressively more expensive as history grows.
@MainActor
final class StudioUndoHistory {
    struct Entry {
        var name: String
        var cost: Int
        var coalescingKey: String?
        var undo: @MainActor () async throws -> Void
        var redo: @MainActor () async throws -> Void
    }

    private(set) var undoEntries: [Entry] = []
    private(set) var redoEntries: [Entry] = []
    let maximumEntries: Int
    let maximumCost: Int

    init(maximumEntries: Int = 100, maximumCost: Int = 64 * 1_024 * 1_024) {
        self.maximumEntries = maximumEntries
        self.maximumCost = maximumCost
    }

    var canUndo: Bool { !undoEntries.isEmpty }
    var canRedo: Bool { !redoEntries.isEmpty }
    var undoName: String? { undoEntries.last?.name }
    var redoName: String? { redoEntries.last?.name }
    var estimatedCost: Int { undoEntries.reduce(0) { $0 + $1.cost } }

    func register(_ entry: Entry) {
        if let key = entry.coalescingKey,
           undoEntries.last?.coalescingKey == key {
            undoEntries[undoEntries.count - 1].name = entry.name
            undoEntries[undoEntries.count - 1].cost = entry.cost
            undoEntries[undoEntries.count - 1].redo = entry.redo
        } else {
            undoEntries.append(entry)
        }
        redoEntries.removeAll(keepingCapacity: true)
        trim()
    }

    func breakCoalescing() {
        guard !undoEntries.isEmpty else { return }
        undoEntries[undoEntries.count - 1].coalescingKey = nil
    }

    func undo() async throws {
        guard let entry = undoEntries.last else { return }
        try await entry.undo()
        undoEntries.removeLast()
        redoEntries.append(entry)
    }

    func redo() async throws {
        guard let entry = redoEntries.last else { return }
        try await entry.redo()
        redoEntries.removeLast()
        undoEntries.append(entry)
    }

    func removeAll() {
        undoEntries.removeAll()
        redoEntries.removeAll()
    }

    private func trim() {
        while undoEntries.count > maximumEntries || estimatedCost > maximumCost {
            undoEntries.removeFirst()
        }
    }
}
