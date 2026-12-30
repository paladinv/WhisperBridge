import Foundation

public enum TranscriptTrashRetention: Int, Codable, CaseIterable, Identifiable, Sendable {
    case forever = 0
    case thirtyDays = 30
    case ninetyDays = 90

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .forever: "Keep until I empty Trash"
        case .thirtyDays: "Delete Trash after 30 days"
        case .ninetyDays: "Delete Trash after 90 days"
        }
    }

    public func cutoff(now: Date = Date()) -> Date? {
        guard rawValue > 0 else { return nil }
        return now.addingTimeInterval(-TimeInterval(rawValue) * 24 * 60 * 60)
    }
}

public enum TimestampGranularity: String, Codable, CaseIterable, Sendable {
    case none
    case segment
    case word
}

public enum DecodingStrategy: String, Codable, CaseIterable, Sendable {
    case greedy
    case beam
}

public enum DecodingPreset: String, Codable, CaseIterable, Sendable {
    case fast
    case balanced
    case accurate

    public var title: String { rawValue.capitalized }

    public var options: WhisperDecodingOptions {
        switch self {
        case .fast:
            WhisperDecodingOptions(strategy: .greedy, greedyBestOf: 1)
        case .balanced:
            WhisperDecodingOptions(strategy: .greedy, greedyBestOf: 5)
        case .accurate:
            WhisperDecodingOptions(strategy: .beam, beamSize: 5, patience: 1)
        }
    }
}

public struct WhisperDecodingOptions: Codable, Equatable, Sendable {
    public var strategy: DecodingStrategy
    public var beamSize: Int
    public var greedyBestOf: Int
    public var patience: Float
    public var temperature: Float
    public var temperatureIncrement: Float
    public var initialPrompt: String?
    public var noSpeechThreshold: Float
    public var logProbabilityThreshold: Float

    public init(
        strategy: DecodingStrategy = .greedy,
        beamSize: Int = 5,
        greedyBestOf: Int = 5,
        patience: Float = 1,
        temperature: Float = 0,
        temperatureIncrement: Float = 0.2,
        initialPrompt: String? = nil,
        noSpeechThreshold: Float = 0.6,
        logProbabilityThreshold: Float = -1
    ) {
        self.strategy = strategy
        self.beamSize = beamSize
        self.greedyBestOf = greedyBestOf
        self.patience = patience
        self.temperature = temperature
        self.temperatureIncrement = temperatureIncrement
        self.initialPrompt = initialPrompt
        self.noSpeechThreshold = noSpeechThreshold
        self.logProbabilityThreshold = logProbabilityThreshold
    }

    public func validated() throws -> Self {
        guard (1...10).contains(beamSize) else { throw TranscriptCoreError.invalidSetting("Beam size must be from 1 through 10.") }
        guard (1...10).contains(greedyBestOf) else { throw TranscriptCoreError.invalidSetting("Greedy best-of must be from 1 through 10.") }
        guard (0...2).contains(patience) else { throw TranscriptCoreError.invalidSetting("Beam patience must be from 0 through 2.") }
        guard (0...1).contains(temperature), (0...1).contains(temperatureIncrement) else {
            throw TranscriptCoreError.invalidSetting("Temperature values must be from 0 through 1.")
        }
        guard (0...1).contains(noSpeechThreshold), (-5...0).contains(logProbabilityThreshold) else {
            throw TranscriptCoreError.invalidSetting("The speech thresholds are outside their supported range.")
        }
        guard (initialPrompt?.count ?? 0) <= 1_000 else { throw TranscriptCoreError.invalidSetting("The initial prompt is longer than 1,000 characters.") }
        return self
    }
}

public struct TranscriptTimeRange: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }

    public func validated(duration: Double? = nil) throws -> Self {
        guard start.isFinite, end.isFinite, start >= 0, end > start else {
            throw TranscriptCoreError.invalidTimeRange
        }
        if let duration, end > duration + 0.001 { throw TranscriptCoreError.invalidTimeRange }
        return self
    }
}

public struct TranscriptWord: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var start: Double?
    public var end: Double?
    public var rawText: String
    public var isFiller: Bool

    public init(id: UUID = UUID(), start: Double? = nil, end: Double? = nil, rawText: String, isFiller: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.rawText = rawText
        self.isFiller = isFiller
    }
}

public struct TranscriptSpeaker: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var colorIndex: Int

    public init(id: UUID = UUID(), name: String, colorIndex: Int = 0) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
    }
}

public struct TranscriptTranslationSegment: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var sourceSegmentID: UUID
    public var text: String
    public init(id: UUID = UUID(), sourceSegmentID: UUID, text: String) { self.id = id; self.sourceSegmentID = sourceSegmentID; self.text = text }
}

public struct TranscriptTranslationTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var language: String
    public var backend: String
    public var segments: [TranscriptTranslationSegment]
    public init(id: UUID = UUID(), language: String, backend: String, segments: [TranscriptTranslationSegment]) { self.id = id; self.language = language; self.backend = backend; self.segments = segments }
}

public struct TranscriptSegment: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var speakerID: UUID?
    public var rawText: String
    public var editedText: String
    public var words: [TranscriptWord]
    public var isDeleted: Bool
    public var fillersHidden: Bool
    public var hasOverlappingSpeech: Bool
    public var timingIsApproximate: Bool
    public var isFavorite: Bool
    public var audioAnchor: TranscriptAudioAnchor?
    public var speakerAssignmentConfidence: Double?
    public var transcriptionNeedsReview: Bool

    public init(
        id: UUID = UUID(), start: Double, end: Double, speakerID: UUID? = nil,
        rawText: String, editedText: String? = nil, words: [TranscriptWord] = [],
        isDeleted: Bool = false, fillersHidden: Bool = false,
        hasOverlappingSpeech: Bool = false, timingIsApproximate: Bool = false,
        isFavorite: Bool = false, audioAnchor: TranscriptAudioAnchor? = nil,
        speakerAssignmentConfidence: Double? = nil, transcriptionNeedsReview: Bool = false
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.rawText = rawText
        self.editedText = editedText ?? rawText
        self.words = words
        self.isDeleted = isDeleted
        self.fillersHidden = fillersHidden
        self.hasOverlappingSpeech = hasOverlappingSpeech
        self.timingIsApproximate = timingIsApproximate
        self.isFavorite = isFavorite
        self.audioAnchor = audioAnchor
        self.speakerAssignmentConfidence = speakerAssignmentConfidence.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        self.transcriptionNeedsReview = transcriptionNeedsReview
    }

    public var displayText: String {
        guard fillersHidden else { return editedText }
        return FillerWordCleaner.removingFillers(from: editedText)
    }

    private enum CodingKeys: String, CodingKey {
        case id, start, end, speakerID, rawText, editedText, words, isDeleted, fillersHidden
        case hasOverlappingSpeech, timingIsApproximate, isFavorite, audioAnchor
        case speakerAssignmentConfidence, transcriptionNeedsReview
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        start = try values.decode(Double.self, forKey: .start)
        end = try values.decode(Double.self, forKey: .end)
        speakerID = try values.decodeIfPresent(UUID.self, forKey: .speakerID)
        rawText = try values.decode(String.self, forKey: .rawText)
        editedText = try values.decodeIfPresent(String.self, forKey: .editedText) ?? rawText
        words = try values.decodeIfPresent([TranscriptWord].self, forKey: .words) ?? []
        isDeleted = try values.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
        fillersHidden = try values.decodeIfPresent(Bool.self, forKey: .fillersHidden) ?? false
        hasOverlappingSpeech = try values.decodeIfPresent(Bool.self, forKey: .hasOverlappingSpeech) ?? false
        timingIsApproximate = try values.decodeIfPresent(Bool.self, forKey: .timingIsApproximate) ?? false
        isFavorite = try values.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        audioAnchor = try values.decodeIfPresent(TranscriptAudioAnchor.self, forKey: .audioAnchor)
        let confidence = try values.decodeIfPresent(Double.self, forKey: .speakerAssignmentConfidence)
        speakerAssignmentConfidence = confidence.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        transcriptionNeedsReview = try values.decodeIfPresent(Bool.self, forKey: .transcriptionNeedsReview) ?? false
    }
}

public enum TranscriptQualityFilter {
    /// Finds adjacent runs of three or more identical substantive sentences.
    /// The range is retained for a localized retry, and the original segments
    /// remain available if retrying cannot improve the result.
    public static func repeatedSubstantiveRuns(in segments: [TranscriptSegment]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var index = 0
        while index < segments.count {
            let key = normalized(segments[index].rawText)
            var end = index + 1
            while end < segments.count, normalized(segments[end].rawText) == key { end += 1 }
            let isSubstantive = key.count >= 16 && key.split(separator: " ").count >= 3
            if isSubstantive, end - index >= 3 { runs.append(index..<end) }
            index = end
        }
        return runs
    }

    /// Keeps all recognized speech and marks repeated runs for targeted review.
    /// Repeated spoken sentences are valid, so a text-only heuristic must not
    /// silently delete them.
    public static func markingPathologicalRepetitions(from segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var result = segments
        for run in repeatedSubstantiveRuns(in: segments) {
            for index in run { result[index].transcriptionNeedsReview = true }
        }
        return result
    }

    private static func normalized(_ text: String) -> String {
        let characters = text.lowercased().unicodeScalars.map { scalar -> Character in
            CharacterSet.alphanumerics.contains(scalar) ? Character(String(scalar)) : " "
        }
        return String(characters).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

public struct TranscriptDocument: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var sourceFilename: String
    public var audioAssetID: String?
    public var duration: Double
    public var detectedLanguage: String?
    public var modelID: String
    public var modelRevision: String
    public var sourceRange: TranscriptTimeRange?
    public var timestampGranularity: TimestampGranularity
    public var decodingOptions: WhisperDecodingOptions
    public var speakers: [TranscriptSpeaker]
    public var segments: [TranscriptSegment]
    public var createdAt: Date
    public var updatedAt: Date
    public var legacyMetadata: [String: String]
    public var translationTracks: [TranscriptTranslationTrack]?
    public var audioTimeline: AudioTimeline?

    public init(
        id: UUID = UUID(), title: String, sourceFilename: String, audioAssetID: String? = nil,
        duration: Double, detectedLanguage: String? = nil, modelID: String,
        modelRevision: String = "", sourceRange: TranscriptTimeRange? = nil,
        timestampGranularity: TimestampGranularity = .segment,
        decodingOptions: WhisperDecodingOptions = DecodingPreset.balanced.options,
        speakers: [TranscriptSpeaker] = [], segments: [TranscriptSegment],
        createdAt: Date = Date(), updatedAt: Date = Date(), legacyMetadata: [String: String] = [:],
        translationTracks: [TranscriptTranslationTrack]? = nil, audioTimeline: AudioTimeline? = nil
    ) {
        self.id = id
        self.title = title
        self.sourceFilename = sourceFilename
        self.audioAssetID = audioAssetID
        self.duration = duration
        self.detectedLanguage = detectedLanguage
        self.modelID = modelID
        self.modelRevision = modelRevision
        self.sourceRange = sourceRange
        self.timestampGranularity = timestampGranularity
        self.decodingOptions = decodingOptions
        self.speakers = speakers
        self.segments = segments
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.legacyMetadata = legacyMetadata
        self.translationTracks = translationTracks
        self.audioTimeline = audioTimeline
    }

    public var activeText: String {
        segments.filter { !$0.isDeleted }.map(\.displayText).filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

public struct TranscriptSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    /// The user-facing name stored by the Library. This is intentionally
    /// independent of the source filename and exported project names.
    public let title: String
    public let sourceFilename: String
    public let duration: Double
    public let createdAt: Date
    public let updatedAt: Date
    public let speakerNames: [String]
    public let isFavorite: Bool
    public let trashedAt: Date?
    public let hasManagedAudio: Bool
    public let isPinned: Bool
    public let lastOpenedAt: Date?
    public let workflowStatus: LibraryWorkflowStatus
    public let tags: [String]
    public let collectionNames: [String]
    public let detectedLanguage: String?
    public let speakerCount: Int
    public let audioSize: Int64?
    public let audioSampleRate: Double?
    public let audioChannels: Int?
    public let audioBitDepth: Int?
    public let audioCodec: String?
}

public enum LibraryScope: String, Codable, CaseIterable, Sendable {
    case active
    case trash
    case all
}

public enum LibrarySortField: String, Codable, CaseIterable, Sendable {
    case name
    case createdAt
    case updatedAt
    case duration
    case language
    case speakerCount
    case audioSize
    case lastOpenedAt
}

public enum LibrarySortDirection: String, Codable, CaseIterable, Sendable {
    case ascending
    case descending
}

public struct LibrarySortDescriptor: Codable, Equatable, Sendable {
    public var field: LibrarySortField
    public var direction: LibrarySortDirection

    public init(field: LibrarySortField = .updatedAt, direction: LibrarySortDirection = .descending) {
        self.field = field
        self.direction = direction
    }
}

public struct LibraryQuery: Codable, Equatable, Sendable {
    public var scope: LibraryScope
    public var searchText: String
    public var contentText: String
    public var speakerText: String
    public var transcriptIDs: [UUID]?
    public var favoritesOnly: Bool
    public var pinnedOnly: Bool
    public var recentOnly: Bool
    public var collectionID: UUID?
    public var tagID: UUID?
    public var workflowStatus: LibraryWorkflowStatus?
    public var language: String?
    public var minimumDuration: Double?
    public var maximumDuration: Double?
    public var hasManagedAudio: Bool?
    public var sort: LibrarySortDescriptor
    public var limit: Int
    public var offset: Int

    public init(
        scope: LibraryScope = .active,
        searchText: String = "",
        contentText: String = "",
        speakerText: String = "",
        transcriptIDs: [UUID]? = nil,
        favoritesOnly: Bool = false,
        pinnedOnly: Bool = false,
        recentOnly: Bool = false,
        collectionID: UUID? = nil,
        tagID: UUID? = nil,
        workflowStatus: LibraryWorkflowStatus? = nil,
        language: String? = nil,
        minimumDuration: Double? = nil,
        maximumDuration: Double? = nil,
        hasManagedAudio: Bool? = nil,
        sort: LibrarySortDescriptor = .init(),
        limit: Int = 200,
        offset: Int = 0
    ) {
        self.scope = scope
        self.searchText = searchText
        self.contentText = contentText
        self.speakerText = speakerText
        self.transcriptIDs = transcriptIDs
        self.favoritesOnly = favoritesOnly
        self.pinnedOnly = pinnedOnly
        self.recentOnly = recentOnly
        self.collectionID = collectionID
        self.tagID = tagID
        self.workflowStatus = workflowStatus
        self.language = language
        self.minimumDuration = minimumDuration
        self.maximumDuration = maximumDuration
        self.hasManagedAudio = hasManagedAudio
        self.sort = sort
        self.limit = limit
        self.offset = offset
    }

    private enum CodingKeys: String, CodingKey {
        case scope, searchText, contentText, speakerText, transcriptIDs, favoritesOnly, pinnedOnly, recentOnly
        case collectionID, tagID, workflowStatus, language, minimumDuration, maximumDuration, hasManagedAudio
        case sort, limit, offset
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            scope: try values.decodeIfPresent(LibraryScope.self, forKey: .scope) ?? .active,
            searchText: try values.decodeIfPresent(String.self, forKey: .searchText) ?? "",
            contentText: try values.decodeIfPresent(String.self, forKey: .contentText) ?? "",
            speakerText: try values.decodeIfPresent(String.self, forKey: .speakerText) ?? "",
            transcriptIDs: try values.decodeIfPresent([UUID].self, forKey: .transcriptIDs),
            favoritesOnly: try values.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? false,
            pinnedOnly: try values.decodeIfPresent(Bool.self, forKey: .pinnedOnly) ?? false,
            recentOnly: try values.decodeIfPresent(Bool.self, forKey: .recentOnly) ?? false,
            collectionID: try values.decodeIfPresent(UUID.self, forKey: .collectionID),
            tagID: try values.decodeIfPresent(UUID.self, forKey: .tagID),
            workflowStatus: try values.decodeIfPresent(LibraryWorkflowStatus.self, forKey: .workflowStatus),
            language: try values.decodeIfPresent(String.self, forKey: .language),
            minimumDuration: try values.decodeIfPresent(Double.self, forKey: .minimumDuration),
            maximumDuration: try values.decodeIfPresent(Double.self, forKey: .maximumDuration),
            hasManagedAudio: try values.decodeIfPresent(Bool.self, forKey: .hasManagedAudio),
            sort: try values.decodeIfPresent(LibrarySortDescriptor.self, forKey: .sort) ?? .init(),
            limit: try values.decodeIfPresent(Int.self, forKey: .limit) ?? 200,
            offset: try values.decodeIfPresent(Int.self, forKey: .offset) ?? 0
        )
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(scope, forKey: .scope)
        try values.encode(searchText, forKey: .searchText)
        try values.encode(contentText, forKey: .contentText)
        try values.encode(speakerText, forKey: .speakerText)
        try values.encodeIfPresent(transcriptIDs, forKey: .transcriptIDs)
        try values.encode(favoritesOnly, forKey: .favoritesOnly)
        try values.encode(pinnedOnly, forKey: .pinnedOnly)
        try values.encode(recentOnly, forKey: .recentOnly)
        try values.encodeIfPresent(collectionID, forKey: .collectionID)
        try values.encodeIfPresent(tagID, forKey: .tagID)
        try values.encodeIfPresent(workflowStatus, forKey: .workflowStatus)
        try values.encodeIfPresent(language, forKey: .language)
        try values.encodeIfPresent(minimumDuration, forKey: .minimumDuration)
        try values.encodeIfPresent(maximumDuration, forKey: .maximumDuration)
        try values.encodeIfPresent(hasManagedAudio, forKey: .hasManagedAudio)
        try values.encode(sort, forKey: .sort)
        try values.encode(limit, forKey: .limit)
        try values.encode(offset, forKey: .offset)
    }
}

public enum LibraryWorkflowStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case inProgress
    case needsReview
    case approved
    case delivered
    case archived

    public var id: Self { self }
    public var title: String {
        switch self {
        case .inProgress: "In Progress"
        case .needsReview: "Needs Review"
        case .approved: "Approved"
        case .delivered: "Delivered"
        case .archived: "Archived"
        }
    }
}

public struct LibraryCollection: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var color: String
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, color: String = "blue", createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.color = color
        self.createdAt = createdAt
    }
}

public struct LibraryTag: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var color: String

    public init(id: UUID = UUID(), name: String, color: String = "gray") {
        self.id = id
        self.name = name
        self.color = color
    }
}

public struct LibrarySavedSearch: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var query: LibraryQuery
    public let createdAt: Date

    public init(id: UUID = UUID(), name: String, query: LibraryQuery, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.query = query
        self.createdAt = createdAt
    }
}

public struct LibraryCollectionUndoSnapshot: Codable, Equatable, Sendable {
    public var collection: LibraryCollection
    public var transcriptIDs: Set<UUID>

    public init(collection: LibraryCollection, transcriptIDs: Set<UUID>) {
        self.collection = collection
        self.transcriptIDs = transcriptIDs
    }
}

public struct LibraryTagUndoSnapshot: Codable, Equatable, Sendable {
    public var tag: LibraryTag
    public var transcriptIDs: Set<UUID>

    public init(tag: LibraryTag, transcriptIDs: Set<UUID>) {
        self.tag = tag
        self.transcriptIDs = transcriptIDs
    }
}

public struct LibraryEntryUndoSnapshot: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var isFavorite: Bool
    public var trashedAt: Date?
    public var metadata: LibraryEntryMetadata
    public var tagIDs: Set<UUID>
    public var collectionIDs: Set<UUID>

    public init(id: UUID, name: String, isFavorite: Bool, trashedAt: Date?,
                metadata: LibraryEntryMetadata, tagIDs: Set<UUID>, collectionIDs: Set<UUID>) {
        self.id = id
        self.name = name
        self.isFavorite = isFavorite
        self.trashedAt = trashedAt
        self.metadata = metadata
        self.tagIDs = tagIDs
        self.collectionIDs = collectionIDs
    }
}

public struct LibraryEntryMetadata: Codable, Equatable, Sendable {
    public var workflowStatus: LibraryWorkflowStatus
    public var notes: String
    public var customFields: [String: String]
    public var isPinned: Bool
    public var lastOpenedAt: Date?

    public init(
        workflowStatus: LibraryWorkflowStatus = .inProgress,
        notes: String = "",
        customFields: [String: String] = [:],
        isPinned: Bool = false,
        lastOpenedAt: Date? = nil
    ) {
        self.workflowStatus = workflowStatus
        self.notes = notes
        self.customFields = customFields
        self.isPinned = isPinned
        self.lastOpenedAt = lastOpenedAt
    }
}

public struct LibraryExportPreset: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var format: RichTranscriptExportFormat
    public var includeAudio: Bool
    public var filenameTemplate: String

    public init(
        id: UUID = UUID(),
        name: String,
        format: RichTranscriptExportFormat,
        includeAudio: Bool = false,
        filenameTemplate: String = "{name}"
    ) {
        self.id = id
        self.name = name
        self.format = format
        self.includeAudio = includeAudio
        self.filenameTemplate = filenameTemplate
    }
}

public struct LibraryStorageSummary: Equatable, Sendable {
    public let entryCount: Int
    public let trashedEntryCount: Int
    public let managedAudioBytes: Int64
    public let assetCount: Int
    public let missingAssetCount: Int
    public let sharedAssetCount: Int
    public let orphanedAssetCount: Int
}

public struct LibraryEntryInfo: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let sourceFilename: String
    public let duration: Double
    public let createdAt: Date
    public let updatedAt: Date
    public let detectedLanguage: String?
    public let modelID: String
    public let modelRevision: String
    public let speakerNames: [String]
    public let segmentCount: Int
    public let isFavorite: Bool
    public let trashedAt: Date?
    public let audioURL: URL?
    public let audioSize: Int64?
    public let metadata: LibraryEntryMetadata
    public let tags: [LibraryTag]
    public let collections: [LibraryCollection]
    public let audioSampleRate: Double?
    public let audioChannels: Int?
    public let audioBitDepth: Int?
    public let audioCodec: String?
}

public struct TranscriptSearchResult: Identifiable, Equatable, Sendable {
    public var id: String { "\(transcriptID.uuidString):\(segmentID.uuidString)" }
    public let transcriptID: UUID
    public let segmentID: UUID
    public let title: String
    public let speakerName: String?
    public let snippet: String
    public let start: Double
    public let rank: Double
}

public enum TranscriptCoreError: LocalizedError, Equatable {
    case invalidSetting(String)
    case invalidTimeRange
    case invalidArchive(String)
    case database(String)
    case audioCopy(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSetting(let message): message
        case .invalidTimeRange: "The selected range must start at or after zero and end after its start within the recording."
        case .invalidArchive(let message): "The STTTTS project is invalid. \(message)"
        case .database(let message): "The transcript library could not be updated. \(message)"
        case .audioCopy(let message): "The audio could not be copied into the library. \(message)"
        }
    }
}
