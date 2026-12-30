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
    let channelCount: Int

    init(url: URL, displayName: String, byteCount: Int64, duration: TimeInterval, channelCount: Int = 1) {
        self.url = url
        self.displayName = displayName
        self.byteCount = byteCount
        self.duration = duration
        self.channelCount = max(1, channelCount)
    }

    var detail: String {
        let size = ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
        let seconds = Int(duration.rounded())
        return "\(size) · \(seconds / 60):\(String(format: "%02d", seconds % 60))"
    }
}

enum AudioInputChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case mix
    case left
    case right

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mix: "Mix channels"
        case .left: "Left channel"
        case .right: "Right channel"
        }
    }
}

struct Transcript: Equatable, Sendable {
    let rawText: String
    var editedText: String
    let detectedLanguage: String?

    var isDirty: Bool { editedText != rawText }
}

enum LanguageOption: String, CaseIterable, Identifiable, Codable, Sendable {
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
enum StudioUndoScope: Codable, Equatable, Sendable {
    case document(UUID)
    case library
    case application
    case workspace(UUID?)
}

struct StudioUndoPersistentEntry: Codable, Sendable {
    var id: UUID? = nil
    var sequence: UInt64? = nil
    var scope: StudioUndoScope? = nil
    var affectedIDs: Set<UUID>? = nil
    var name: String
    var cost: Int
    var payload: Data
}

struct StudioUndoPersistentState: Codable, Sendable {
    var undo: [StudioUndoPersistentEntry]
    var redo: [StudioUndoPersistentEntry]
}

struct StudioUndoPayloadArchive: Codable, Sendable {
    static let currentVersion = 1

    var version: Int
    var operations: [Data]

    init(operations: [Data]) {
        version = Self.currentVersion
        self.operations = operations
    }
}

enum StudioUndoHistoryError: Error, Equatable {
    case invalidTransactionOrder
}

func encodePersistentUndoHistory(_ state: StudioUndoPersistentState?) throws -> Data? {
    guard let state else { return nil }
    return try JSONEncoder().encode(state)
}

@MainActor
final class StudioUndoHistory {
    typealias PersistentEntry = StudioUndoPersistentEntry
    typealias PersistentState = StudioUndoPersistentState

    struct Entry {
        var id = UUID()
        var sequence: UInt64 = 0
        var scope: StudioUndoScope? = nil
        var affectedIDs: Set<UUID> = []
        var name: String
        var cost: Int
        var coalescingKey: String?
        var persistentPayload: Data? = nil
        var mergePersistentPayload: (@MainActor (Data, Data) -> Data?)? = nil
        var undo: @MainActor () async throws -> Void
        var redo: @MainActor () async throws -> Void
    }

    private struct Transaction {
        let id: UUID
        let name: String
        let scope: StudioUndoScope?
        let coalescingKey: String?
        let mergePersistentPayload: (@MainActor (Data, Data) -> Data?)?
        var entries: [Entry] = []
    }

    private(set) var undoEntries: [Entry] = []
    private(set) var redoEntries: [Entry] = []
    let maximumEntries: Int
    let maximumCost: Int
    private var nextSequence: UInt64 = 0
    private var mutationGeneration: UInt64 = 0
    private var isExecuting = false
    private var transactions: [Transaction] = []

    init(maximumEntries: Int = 100, maximumCost: Int = 40 * 1_024 * 1_024) {
        self.maximumEntries = maximumEntries
        self.maximumCost = maximumCost
    }

    var canUndo: Bool { !isExecuting && transactions.isEmpty && !undoEntries.isEmpty }
    var canRedo: Bool { !isExecuting && transactions.isEmpty && !redoEntries.isEmpty }
    var undoName: String? { undoEntries.last?.name }
    var redoName: String? { redoEntries.last?.name }
    var undoScope: StudioUndoScope? { undoEntries.last?.scope }
    var redoScope: StudioUndoScope? { redoEntries.last?.scope }
    var estimatedCost: Int {
        func addSaturating(_ total: Int, _ cost: Int) -> Int {
            let (sum, overflow) = total.addingReportingOverflow(max(0, cost))
            return overflow ? .max : sum
        }
        let undoCost = undoEntries.reduce(0) { addSaturating($0, $1.cost) }
        return redoEntries.reduce(undoCost) { addSaturating($0, $1.cost) }
    }

    func register(_ originalEntry: Entry) {
        var entry = originalEntry
        entry.cost = max(max(0, entry.cost), entry.persistentPayload?.count ?? 0)
        if !transactions.isEmpty {
            transactions[transactions.count - 1].entries.append(entry)
            return
        }

        appendCommitted(entry)
    }

    @discardableResult
    func beginTransaction(
        name: String,
        scope: StudioUndoScope? = nil,
        coalescingKey: String? = nil,
        mergePersistentPayload: (@MainActor (Data, Data) -> Data?)? = nil
    ) -> UUID {
        let id = UUID()
        transactions.append(Transaction(id: id, name: name, scope: scope, coalescingKey: coalescingKey,
                                        mergePersistentPayload: mergePersistentPayload))
        return id
    }

    func commitTransaction(_ id: UUID) throws {
        guard let transaction = transactions.last, transaction.id == id else {
            throw StudioUndoHistoryError.invalidTransactionOrder
        }
        transactions.removeLast()
        guard !transaction.entries.isEmpty else { return }
        let entry = makeTransactionEntry(transaction)
        if !transactions.isEmpty {
            transactions[transactions.count - 1].entries.append(entry)
        } else {
            appendCommitted(entry)
        }
    }

    func cancelTransaction(_ id: UUID) async throws {
        guard let transaction = transactions.last, transaction.id == id else {
            throw StudioUndoHistoryError.invalidTransactionOrder
        }
        transactions.removeLast()
        var undone: [Entry] = []
        do {
            for entry in transaction.entries.reversed() {
                try await entry.undo()
                undone.append(entry)
            }
        } catch {
            for entry in undone.reversed() { try? await entry.redo() }
            throw error
        }
    }

    private func appendCommitted(_ entry: Entry) {
        var wasCoalesced = false
        if let key = entry.coalescingKey, let previous = undoEntries.last,
           previous.coalescingKey == key, previous.scope == entry.scope {
            let mergeResult = coalescedPayload(previous: previous, next: entry)
            if mergeResult.canCoalesce {
                let index = undoEntries.count - 1
                undoEntries[index].name = entry.name
                undoEntries[index].cost = max(max(undoEntries[index].cost, entry.cost), mergeResult.payload?.count ?? 0)
                undoEntries[index].affectedIDs.formUnion(entry.affectedIDs)
                undoEntries[index].persistentPayload = mergeResult.payload
                undoEntries[index].redo = entry.redo
                wasCoalesced = true
            }
        }
        if !wasCoalesced {
            nextSequence &+= 1
            var sequenced = entry
            sequenced.sequence = nextSequence
            undoEntries.append(sequenced)
        }
        mutationGeneration &+= 1
        redoEntries.removeAll(keepingCapacity: true)
        trim()
    }

    private func coalescedPayload(previous: Entry, next: Entry) -> (canCoalesce: Bool, payload: Data?) {
        switch (previous.persistentPayload, next.persistentPayload) {
        case (nil, nil): return (true, nil)
        case let (first?, latest?):
            guard let merge = previous.mergePersistentPayload,
                  let merged = merge(first, latest) else { return (false, nil) }
            return (true, merged)
        default: return (false, nil)
        }
    }

    private func makeTransactionEntry(_ transaction: Transaction) -> Entry {
        let entries = transaction.entries
        let payload: Data?
        if entries.allSatisfy({ $0.persistentPayload != nil }) {
            var operations: [Data] = []
            for item in entries {
                guard let bytes = item.persistentPayload else { continue }
                if let archive = try? JSONDecoder().decode(StudioUndoPayloadArchive.self, from: bytes),
                   archive.version == StudioUndoPayloadArchive.currentVersion {
                    operations.append(contentsOf: archive.operations)
                } else {
                    operations.append(bytes)
                }
            }
            payload = try? JSONEncoder().encode(StudioUndoPayloadArchive(operations: operations))
        } else {
            payload = nil
        }

        let cost = entries.reduce(0) { total, item in
            let (sum, overflow) = total.addingReportingOverflow(max(0, item.cost))
            return overflow ? .max : sum
        }
        let affectedIDs = entries.reduce(into: Set<UUID>()) { $0.formUnion($1.affectedIDs) }
        let mergePayload = transaction.mergePersistentPayload
            ?? (entries.count == 1 ? entries[0].mergePersistentPayload : nil)
        return Entry(
            scope: transaction.scope,
            affectedIDs: affectedIDs,
            name: transaction.name,
            cost: max(cost, payload?.count ?? 0),
            coalescingKey: transaction.coalescingKey,
            persistentPayload: payload,
            mergePersistentPayload: mergePayload,
            undo: {
                var undone: [Entry] = []
                do {
                    for item in entries.reversed() {
                        try await item.undo()
                        undone.append(item)
                    }
                } catch {
                    for item in undone.reversed() { try? await item.redo() }
                    throw error
                }
            },
            redo: {
                var redone: [Entry] = []
                do {
                    for item in entries {
                        try await item.redo()
                        redone.append(item)
                    }
                } catch {
                    for item in redone.reversed() { try? await item.undo() }
                    throw error
                }
            }
        )
    }

    func breakCoalescing() {
        guard !undoEntries.isEmpty else { return }
        undoEntries[undoEntries.count - 1].coalescingKey = nil
    }

    func undo() async throws {
        guard !isExecuting, transactions.isEmpty, let entry = undoEntries.popLast() else { return }
        let generation = mutationGeneration
        isExecuting = true
        do {
            try await entry.undo()
            isExecuting = false
            if generation == mutationGeneration {
                redoEntries.append(entry)
                trim()
            }
        } catch {
            undoEntries.append(entry)
            isExecuting = false
            trim()
            throw error
        }
    }

    func redo() async throws {
        guard !isExecuting, transactions.isEmpty, let entry = redoEntries.popLast() else { return }
        let generation = mutationGeneration
        isExecuting = true
        do {
            try await entry.redo()
            isExecuting = false
            if generation == mutationGeneration {
                undoEntries.append(entry)
                trim()
            }
        } catch {
            redoEntries.append(entry)
            isExecuting = false
            trim()
            throw error
        }
    }

    func removeAll() {
        undoEntries.removeAll()
        redoEntries.removeAll()
        transactions.removeAll()
        mutationGeneration &+= 1
    }

    func removeEntries(affecting identifiers: Set<UUID>) {
        guard !identifiers.isEmpty else { return }
        undoEntries.removeAll { !$0.affectedIDs.isDisjoint(with: identifiers) }
        redoEntries.removeAll { !$0.affectedIDs.isDisjoint(with: identifiers) }
        mutationGeneration &+= 1
        trim()
    }

    func persistentStateSnapshot() -> PersistentState? {
        let undo = undoEntries.compactMap { entry in
            entry.persistentPayload.map {
                PersistentEntry(id: entry.id, sequence: entry.sequence, scope: entry.scope, affectedIDs: entry.affectedIDs,
                                name: entry.name, cost: entry.cost, payload: $0)
            }
        }
        let redo = redoEntries.compactMap { entry in
            entry.persistentPayload.map {
                PersistentEntry(id: entry.id, sequence: entry.sequence, scope: entry.scope, affectedIDs: entry.affectedIDs,
                                name: entry.name, cost: entry.cost, payload: $0)
            }
        }
        guard !undo.isEmpty || !redo.isEmpty else { return nil }
        return PersistentState(undo: undo, redo: redo)
    }

    func encodePersistentState() throws -> Data? {
        try encodePersistentUndoHistory(persistentStateSnapshot())
    }

    func restorePersistentState(
        _ state: PersistentState,
        makeEntry: (PersistentEntry) -> Entry?
    ) {
        func restore(_ record: PersistentEntry) -> Entry? {
            guard var entry = makeEntry(record) else { return nil }
            entry.id = record.id ?? entry.id
            entry.sequence = record.sequence ?? 0
            entry.scope = record.scope ?? entry.scope
            entry.affectedIDs = record.affectedIDs ?? []
            entry.cost = max(max(0, entry.cost), record.payload.count)
            entry.persistentPayload = record.payload
            return entry
        }
        undoEntries = state.undo.compactMap(restore)
        redoEntries = state.redo.compactMap(restore)
        transactions.removeAll()
        nextSequence = (undoEntries + redoEntries).map(\.sequence).max() ?? 0
        mutationGeneration &+= 1
        trim()
    }

    private func trim() {
        while undoEntries.count + redoEntries.count > maximumEntries || estimatedCost > maximumCost {
            if !redoEntries.isEmpty {
                redoEntries.removeFirst()
            } else if !undoEntries.isEmpty {
                undoEntries.removeFirst()
            } else {
                break
            }
        }
    }
}
