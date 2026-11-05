import AppKit
import AVFoundation
import Combine
import Foundation
import UniformTypeIdentifiers
import WhisperBridgeCore

extension UTType {
    static let whisperBridgeProject = UTType(exportedAs: "com.paladinv.whisperbridge.project", conformingTo: .data)
}

private actor ProjectAutosaveWriter {
    func update(document: TranscriptDocument, workspace: ProjectWorkspaceState, url: URL) throws {
        try WhisperBridgeProjectStore.update(document: document, workspace: workspace, at: url)
    }
}

private final class DroppedURLCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var urls: [URL] = []
    private let completion: @Sendable ([URL]) -> Void

    init(expectedCount: Int, completion: @escaping @Sendable ([URL]) -> Void) {
        remaining = expectedCount
        self.completion = completion
    }

    func add(_ url: URL?) {
        lock.lock()
        if let url { urls.append(url) }
        remaining -= 1
        let result = remaining == 0 ? urls : nil
        lock.unlock()
        if let result { completion(result) }
    }
}

enum LibraryView: String, CaseIterable, Identifiable {
    case library, favorites, trash

    var id: Self { self }
    var title: String {
        switch self {
        case .library: "Library"
        case .favorites: "Favorites"
        case .trash: "Trash"
        }
    }
    var systemImage: String {
        switch self {
        case .library: "books.vertical"
        case .favorites: "star"
        case .trash: "trash"
        }
    }
}

struct LibraryDetails: Identifiable, Equatable {
    let id: UUID
    let name: String
    let sourceFilename: String
    let duration: Double
    let createdAt: Date
    let updatedAt: Date
    let detectedLanguage: String?
    let modelID: String
    let speakerNames: [String]
    let segmentCount: Int
    let audioURL: URL?
    let audioSize: Int64?
    let isFavorite: Bool
    let trashedAt: Date?
}

private struct LibrarySessionSnapshot: Sendable {
    let document: TranscriptDocument
    let workspace: ProjectWorkspaceState
    let projectURL: URL?
    let libraryName: String
    let isFavorite: Bool
}

enum StudioUndoContext: Sendable {
    case document
    case library
}

private struct StudioUndoPresentation: Equatable {
    var canUndo = false
    var canRedo = false
    var undoName: String?
    var redoName: String?
}

private struct IndexedSegment: Sendable {
    let index: Int
    let value: TranscriptSegment
}

private struct IndexedSpeaker: Sendable {
    let index: Int
    let value: TranscriptSpeaker
}

private struct DocumentHeader: Equatable, Sendable {
    let title: String
    let sourceFilename: String
    let audioAssetID: String?
    let duration: Double
    let detectedLanguage: String?
    let modelID: String
    let modelRevision: String
    let sourceRange: TranscriptTimeRange?
    let timestampGranularity: TimestampGranularity
    let decodingOptions: WhisperDecodingOptions
    let legacyMetadata: [String: String]
    let translationTracks: [TranscriptTranslationTrack]?
    let audioTimeline: AudioTimeline?

    init(_ document: TranscriptDocument) {
        title = document.title
        sourceFilename = document.sourceFilename
        audioAssetID = document.audioAssetID
        duration = document.duration
        detectedLanguage = document.detectedLanguage
        modelID = document.modelID
        modelRevision = document.modelRevision
        sourceRange = document.sourceRange
        timestampGranularity = document.timestampGranularity
        decodingOptions = document.decodingOptions
        legacyMetadata = document.legacyMetadata
        translationTracks = document.translationTracks
        audioTimeline = document.audioTimeline
    }

    func apply(to document: inout TranscriptDocument) {
        document.title = title
        document.sourceFilename = sourceFilename
        document.audioAssetID = audioAssetID
        document.duration = duration
        document.detectedLanguage = detectedLanguage
        document.modelID = modelID
        document.modelRevision = modelRevision
        document.sourceRange = sourceRange
        document.timestampGranularity = timestampGranularity
        document.decodingOptions = decodingOptions
        document.legacyMetadata = legacyMetadata
        document.translationTracks = translationTracks
        document.audioTimeline = audioTimeline
    }
}

private struct DocumentPatch: Sendable {
    let documentID: UUID
    let beforeSegments: [IndexedSegment]
    let afterSegments: [IndexedSegment]
    let beforeSpeakers: [IndexedSpeaker]
    let afterSpeakers: [IndexedSpeaker]
    let beforeHeader: DocumentHeader
    let afterHeader: DocumentHeader

    init?(before: TranscriptDocument, after: TranscriptDocument) {
        guard before.id == after.id else { return nil }
        documentID = before.id
        let beforeSegmentMap = Dictionary(uniqueKeysWithValues: before.segments.map { ($0.id, $0) })
        let afterSegmentMap = Dictionary(uniqueKeysWithValues: after.segments.map { ($0.id, $0) })
        let changedSegmentIDs = Set(beforeSegmentMap.keys).union(afterSegmentMap.keys).filter {
            beforeSegmentMap[$0] != afterSegmentMap[$0]
        }
        beforeSegments = before.segments.enumerated().compactMap { changedSegmentIDs.contains($0.element.id) ? IndexedSegment(index: $0.offset, value: $0.element) : nil }
        afterSegments = after.segments.enumerated().compactMap { changedSegmentIDs.contains($0.element.id) ? IndexedSegment(index: $0.offset, value: $0.element) : nil }

        let beforeSpeakerMap = Dictionary(uniqueKeysWithValues: before.speakers.map { ($0.id, $0) })
        let afterSpeakerMap = Dictionary(uniqueKeysWithValues: after.speakers.map { ($0.id, $0) })
        let changedSpeakerIDs = Set(beforeSpeakerMap.keys).union(afterSpeakerMap.keys).filter {
            beforeSpeakerMap[$0] != afterSpeakerMap[$0]
        }
        beforeSpeakers = before.speakers.enumerated().compactMap { changedSpeakerIDs.contains($0.element.id) ? IndexedSpeaker(index: $0.offset, value: $0.element) : nil }
        afterSpeakers = after.speakers.enumerated().compactMap { changedSpeakerIDs.contains($0.element.id) ? IndexedSpeaker(index: $0.offset, value: $0.element) : nil }
        beforeHeader = DocumentHeader(before)
        afterHeader = DocumentHeader(after)
        guard !beforeSegments.isEmpty || !afterSegments.isEmpty || !beforeSpeakers.isEmpty || !afterSpeakers.isEmpty || beforeHeader != afterHeader else { return nil }
    }

    var estimatedCost: Int {
        let text = (beforeSegments + afterSegments).reduce(0) { $0 + $1.value.rawText.utf8.count + $1.value.editedText.utf8.count + $1.value.words.count * 48 }
        let speakers = (beforeSpeakers + afterSpeakers).reduce(0) { $0 + $1.value.name.utf8.count + 32 }
        return max(256, text + speakers)
    }

    func applyingBefore(to document: inout TranscriptDocument) { apply(segments: beforeSegments, speakers: beforeSpeakers, header: beforeHeader, to: &document) }
    func applyingAfter(to document: inout TranscriptDocument) { apply(segments: afterSegments, speakers: afterSpeakers, header: afterHeader, to: &document) }

    private func apply(segments: [IndexedSegment], speakers: [IndexedSpeaker], header: DocumentHeader, to document: inout TranscriptDocument) {
        let segmentIDs = Set(beforeSegments.map(\.value.id)).union(afterSegments.map(\.value.id))
        document.segments.removeAll { segmentIDs.contains($0.id) }
        for item in segments.sorted(by: { $0.index < $1.index }) {
            document.segments.insert(item.value, at: min(item.index, document.segments.count))
        }
        let speakerIDs = Set(beforeSpeakers.map(\.value.id)).union(afterSpeakers.map(\.value.id))
        document.speakers.removeAll { speakerIDs.contains($0.id) }
        for item in speakers.sorted(by: { $0.index < $1.index }) {
            document.speakers.insert(item.value, at: min(item.index, document.speakers.count))
        }
        header.apply(to: &document)
        document.updatedAt = Date()
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var phase: AppPhase = .checkingModel
    @Published private(set) var isModelInstalled = false
    @Published private(set) var modelStates: [String: ModelInstallationState] = [:]
    @Published var selectedModelID: String {
        didSet {
            guard ModelCatalog.model(id: selectedModelID)?.available == true else { return }
            UserDefaults.standard.set(selectedModelID, forKey: "selectedSpeechModelID")
            Task { await refreshModelState() }
            scheduleProjectAutosave()
        }
    }
    @Published private(set) var selection: AudioSelection?
    @Published private(set) var transcript: Transcript?
    @Published private(set) var progress = 0.0
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage = "Checking the local speech model."
    @Published var language: LanguageOption = .auto { didSet { scheduleProjectAutosave() } }
    @Published private(set) var library: [TranscriptSummary] = []
    @Published var selectedLibraryIDs: Set<UUID> = []
    @Published var libraryView: LibraryView = .library { didSet { refreshLibrary() } }
    @Published private(set) var trashRetention: TranscriptTrashRetention = .forever
    @Published var librarySort = LibrarySortDescriptor() { didSet { refreshLibrary() } }
    @Published var libraryFilterText = "" { didSet { scheduleLibraryRefresh() } }
    @Published private(set) var renamingLibraryID: UUID?
    @Published var libraryRenameDraft = ""
    @Published private(set) var presentedLibraryDetails: LibraryDetails?
    @Published private(set) var isLibraryOperationInProgress = false
    @Published private(set) var libraryOperationProgress = 0.0
    @Published var currentDocument: TranscriptDocument? {
        didSet { scheduleTranscriptQueryUpdate(); refreshUndoPresentation() }
    }
    @Published var searchText = ""
    @Published var speakerSearch = ""
    @Published var transcriptSearchText = "" {
        didSet { scheduleTranscriptQueryUpdate() }
    }
    @Published var transcriptSearchOptions = TranscriptQueryOptions() {
        didSet { scheduleTranscriptQueryUpdate(); scheduleProjectAutosave() }
    }
    @Published var transcriptFilterState = TranscriptFilterState() {
        didSet { scheduleTranscriptQueryUpdate(); scheduleProjectAutosave() }
    }
    @Published var transcriptSortDescriptor = TranscriptSortDescriptor() {
        didSet { scheduleTranscriptQueryUpdate(); scheduleProjectAutosave() }
    }
    @Published private(set) var visibleTranscriptSegments: [TranscriptSegment] = []
    @Published private(set) var transcriptMatches: [TranscriptSearchMatch] = []
    @Published private(set) var activeTranscriptMatchIndex: Int?
    @Published private(set) var transcriptQueryError: String?
    @Published private(set) var searchResults: [TranscriptSearchResult] = []
    @Published var selectedSegmentIDs: Set<UUID> = [] { didSet { scheduleProjectAutosave() } }
    @Published var compactMode = false { didSet { scheduleProjectAutosave() } }
    @Published var hideFillers = false { didSet { scheduleProjectAutosave() } }
    @Published var timestampGranularity: TimestampGranularity = .segment
    @Published var decodingPreset: DecodingPreset = .balanced
    @Published var decodingOptions = DecodingPreset.balanced.options
    @Published var diarizationEnabled = true { didSet { scheduleProjectAutosave() } }
    @Published private(set) var isDiarizationModelInstalled = false
    @Published private(set) var diarizationUnavailableReason: String?
    @Published var rangeStart = 0.0 {
        didSet { scheduleProjectAutosave(); if transcriptFilterState.selectedRangeOnly { scheduleTranscriptQueryUpdate() } }
    }
    @Published var rangeEnd = 0.0 {
        didSet { scheduleProjectAutosave(); if transcriptFilterState.selectedRangeOnly { scheduleTranscriptQueryUpdate() } }
    }
    @Published var playbackTime = 0.0
    @Published private(set) var waveformSamples: [Float] = []
    @Published private(set) var audioTimeline: AudioTimeline?
    @Published var selectedAudioTrackID: UUID?
    @Published var selectedAudioClipID: UUID?
    @Published var timelineZoom = 1.0
    @Published private(set) var masterMeter: AudioMeterSnapshot = .silent
    @Published private(set) var isStudioPlaying = false
    @Published private(set) var isAudioRendering = false
    @Published private(set) var audioRenderProgress = 0.0
    @Published var audioExportSettings = AudioExportSettings()
    @Published var playbackSpeed = 1.0 {
        didSet { if player?.rate ?? 0 > 0 { player?.rate = Float(playbackSpeed) }; scheduleProjectAutosave() }
    }
    @Published private(set) var batchJobs: [BatchTranscriptionJob] = []
    @Published private(set) var isRecording = false
    @Published private(set) var currentProjectURL: URL?
    @Published private(set) var isProjectDirty = false
    @Published private(set) var isProjectSaving = false
    @Published var undoContext: StudioUndoContext = .document
    @Published private(set) var isApplyingUndo = false
    @Published private var undoPresentation = StudioUndoPresentation()

    private let modelStore: ModelStore
    private let downloader: ModelDownloader
    private let diarizationModelStore: ModelStore
    private let decoder: AudioDecoder
    private let engine: WhisperEngine
    private let mlxEngine = MLXEngine()
    private let transcriptStore: TranscriptStore?
    private let batchQueueURL: URL
    private let diagnostics: any DiagnosticRecording
    private let diagnosticVersions: DiagnosticVersions
    private var workTask: Task<Void, Never>?
    private var transcriptionCancellation: TranscriptionCancellation?
    private var scopedURL: URL?
    private var hasScopedAccess = false
    @Published private(set) var player: AVPlayer?
    private var playerObserver: Any?
    private var pendingEditSave: Task<Void, Never>?
    private var pendingProjectSave: Task<Void, Never>?
    private let projectWriter = ProjectAutosaveWriter()
    private var projectRevision = 0
    private var projectScopedURL: URL?
    private var hasProjectScopedAccess = false
    private var lastPlaybackProjectCheckpoint = Date.distantPast
    private var searchTask: Task<Void, Never>?
    private var libraryRefreshTask: Task<Void, Never>?
    private var libraryOperationTask: Task<Void, Never>?
    private var librarySessionSnapshot: LibrarySessionSnapshot?
    private var transcriptQueryTask: Task<Void, Never>?
    private var transcriptQueryGeneration = UUID()
    private var batchTask: Task<Void, Never>?
    private var batchCancellation: TranscriptionCancellation?
    private var activeBatchJobID: UUID?
    private var waveformTask: Task<Void, Never>?
    private let microphoneRecorder = MicrophoneRecorder()
    private let mediaImporter = ExternalMediaImporter()
    private let studioPlayback = AudioStudioPlaybackEngine()
    private let studioRenderer = AudioStudioRenderer()
    private let waveformTileCache = WaveformTileCache()
    private var copiedAudioClip: AudioClip?
    private var diagnosticStarts: [UUID: Date] = [:]
    private var activeTranscriptionOperationID: UUID?
    private var documentUndoHistories: [UUID: StudioUndoHistory] = [:]
    private let workspaceUndoHistory = StudioUndoHistory()
    private let libraryUndoHistory = StudioUndoHistory()
    private var suppressUndoRegistration = false

    init(
        modelStore: ModelStore = ModelStore(),
        downloader: ModelDownloader = ModelDownloader(),
        decoder: AudioDecoder = AudioDecoder(),
        engine: WhisperEngine = WhisperEngine(),
        diagnostics: (any DiagnosticRecording)? = nil
    ) {
        let savedModel = UserDefaults.standard.string(forKey: "selectedSpeechModelID") ?? ModelCatalog.defaultModelID
        selectedModelID = ModelCatalog.model(id: savedModel)?.available == true ? savedModel : ModelCatalog.defaultModelID
        trashRetention = TranscriptTrashRetention(rawValue: UserDefaults.standard.integer(forKey: "transcriptTrashRetentionDays")) ?? .forever
        self.modelStore = modelStore
        self.downloader = downloader
        let libraryDirectory = TranscriptStore.defaultDirectory()
        diarizationModelStore = ModelStore(directory: libraryDirectory.appending(path: "models", directoryHint: .isDirectory))
        self.decoder = decoder
        self.engine = engine
        if let diagnostics {
            self.diagnostics = diagnostics
        } else if let store = try? DiagnosticStore() {
            self.diagnostics = store
        } else {
            self.diagnostics = NullDiagnosticRecorder()
        }
        diagnosticVersions = (try? DiagnosticVersions(
            app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development",
            protocolVersion: "3"
        )) ?? (try! DiagnosticVersions(app: "development", protocolVersion: "3"))
        transcriptStore = try? TranscriptStore(directory: libraryDirectory)
        batchQueueURL = libraryDirectory.appending(path: "batch-queue-v1.json")
        restoreBatchQueue()
        if ProcessInfo.processInfo.arguments.contains("--ui-test-reader") {
            loadUITestReaderFixture()
        } else {
            Task {
                await applyTrashRetention()
                await refreshDiarizationAvailability()
                await refreshModelState()
            }
            refreshLibrary()
        }
    }

    private func loadUITestReaderFixture() {
        let ada = TranscriptSpeaker(name: "Ada", colorIndex: 0)
        let grace = TranscriptSpeaker(name: "Grace", colorIndex: 1)
        let audioSource = AudioSource(displayName: "search-fixture.wav", duration: 12)
        let audioClip = AudioClip(sourceID: audioSource.id, sourceRange: .init(start: 0, end: 12))
        let audioTrack = AudioTrack(name: "Interview", clips: [audioClip])
        let audioTimeline = AudioTimeline(sources: [audioSource], tracks: [audioTrack])
        let document = TranscriptDocument(
            title: "Search Fixture", sourceFilename: "search-fixture.wav", duration: 12,
            detectedLanguage: "en", modelID: "ui-test", speakers: [ada, grace],
            segments: [
                TranscriptSegment(start: 0, end: 3, speakerID: ada.id, rawText: "alpha phrase and alpha phrase", isFavorite: true),
                TranscriptSegment(start: 3, end: 7, speakerID: grace.id, rawText: "beta wildcard example", hasOverlappingSpeech: true),
                TranscriptSegment(start: 7, end: 10, rawText: "approximate gamma", timingIsApproximate: true),
                TranscriptSegment(start: 10, end: 12, speakerID: ada.id, rawText: "deleted alpha", isDeleted: true)
            ], audioTimeline: audioTimeline
        )
        currentDocument = document
        self.audioTimeline = audioTimeline
        selectedAudioTrackID = audioTrack.id
        selectedAudioClipID = audioClip.id
        try? transcriptStore?.save(document)
        refreshLibrary()
        selectedLibraryIDs = [document.id]
        transcript = Transcript(rawText: document.activeText, editedText: document.activeText, detectedLanguage: "en")
        rangeStart = 0
        rangeEnd = document.duration
        phase = .review
        statusMessage = "UI test transcript ready."
        scheduleTranscriptQueryUpdate(immediate: true)
        captureLibrarySessionSnapshot()
    }

    var isBusy: Bool {
        switch phase {
        case .checkingModel, .downloadingModel, .inspectingAudio, .decoding, .transcribing: true
        default: false
        }
    }

    var canUndo: Bool { undoPresentation.canUndo && !isApplyingUndo && !isLibraryOperationInProgress }
    var canRedo: Bool { undoPresentation.canRedo && !isApplyingUndo && !isLibraryOperationInProgress }
    var undoMenuTitle: String { undoPresentation.undoName.map { "Undo \($0)" } ?? "Undo" }
    var redoMenuTitle: String { undoPresentation.redoName.map { "Redo \($0)" } ?? "Redo" }

    func activateUndoContext(_ context: StudioUndoContext) {
        if undoContext != context { activeUndoHistory.breakCoalescing() }
        undoContext = context
        refreshUndoPresentation()
    }

    func undo() {
        guard canUndo else { return }
        let history = activeUndoHistory
        isApplyingUndo = true
        Task { [weak self] in
            do {
                try await history.undo()
                self?.statusMessage = history.redoName.map { "Undid \($0.lowercased())." } ?? "Undo complete."
            } catch {
                self?.show(error)
            }
            self?.isApplyingUndo = false
            self?.refreshUndoPresentation()
        }
    }

    func redo() {
        guard canRedo else { return }
        let history = activeUndoHistory
        isApplyingUndo = true
        Task { [weak self] in
            do {
                try await history.redo()
                self?.statusMessage = history.undoName.map { "Redid \($0.lowercased())." } ?? "Redo complete."
            } catch {
                self?.show(error)
            }
            self?.isApplyingUndo = false
            self?.refreshUndoPresentation()
        }
    }

    private var activeUndoHistory: StudioUndoHistory {
        if undoContext == .library { return libraryUndoHistory }
        guard let id = currentDocument?.id else { return workspaceUndoHistory }
        if let history = documentUndoHistories[id] { return history }
        let history = StudioUndoHistory()
        documentUndoHistories[id] = history
        return history
    }

    private func refreshUndoPresentation() {
        let history = activeUndoHistory
        undoPresentation = StudioUndoPresentation(
            canUndo: history.canUndo,
            canRedo: history.canRedo,
            undoName: history.undoName,
            redoName: history.redoName
        )
    }

    private func documentHistory(for id: UUID) -> StudioUndoHistory {
        if let history = documentUndoHistories[id] { return history }
        let history = StudioUndoHistory()
        documentUndoHistories[id] = history
        return history
    }

    private func registerSettingChange<Value: Equatable>(
        name: String,
        oldValue: Value,
        newValue: Value,
        coalescingKey: String? = nil,
        apply: @escaping @MainActor (AppModel, Value) -> Void
    ) {
        guard !suppressUndoRegistration, oldValue != newValue else { return }
        let documentID = currentDocument?.id
        activateUndoContext(.document)
        let history = documentID.map(documentHistory(for:)) ?? workspaceUndoHistory
        history.register(.init(
            name: name,
            cost: 128,
            coalescingKey: coalescingKey,
            undo: { @MainActor [weak self] in
                guard let self, self.currentDocument?.id == documentID else {
                    throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
                }
                self.suppressUndoRegistration = true
                apply(self, oldValue)
                self.suppressUndoRegistration = false
                self.scheduleProjectAutosave()
            },
            redo: { @MainActor [weak self] in
                guard let self, self.currentDocument?.id == documentID else {
                    throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
                }
                self.suppressUndoRegistration = true
                apply(self, newValue)
                self.suppressUndoRegistration = false
                self.scheduleProjectAutosave()
            }
        ))
        refreshUndoPresentation()
    }

    func setLanguage(_ value: LanguageOption) {
        let old = language
        language = value
        registerSettingChange(name: "Change Language", oldValue: old, newValue: value) { $0.language = $1 }
    }

    func setTimestampGranularity(_ value: TimestampGranularity) {
        let old = timestampGranularity
        timestampGranularity = value
        registerSettingChange(name: "Change Timestamps", oldValue: old, newValue: value) { $0.timestampGranularity = $1 }
    }

    func setDiarizationEnabled(_ value: Bool) {
        let old = diarizationEnabled
        diarizationEnabled = value
        registerSettingChange(name: "Change Speaker Detection", oldValue: old, newValue: value) { $0.diarizationEnabled = $1 }
    }

    func setSelectedRange(start: Double, end: Double) {
        let old = TranscriptTimeRange(start: rangeStart, end: rangeEnd)
        let new = TranscriptTimeRange(start: start, end: end)
        rangeStart = start
        rangeEnd = end
        registerSettingChange(name: "Change Selected Range", oldValue: old, newValue: new, coalescingKey: "selected-range") {
            $0.rangeStart = $1.start
            $0.rangeEnd = $1.end
        }
    }

    func setDecodingOptions(_ value: WhisperDecodingOptions) {
        let old = decodingOptions
        decodingOptions = value
        decodingPreset = DecodingPreset.allCases.first(where: { $0.options == value }) ?? decodingPreset
        registerSettingChange(name: "Change Decoding Options", oldValue: old, newValue: value, coalescingKey: "decoding-options") { model, options in
            model.decodingOptions = options
            model.decodingPreset = DecodingPreset.allCases.first(where: { $0.options == options }) ?? model.decodingPreset
        }
    }

    var selectedModel: SpeechModelDescriptor? { ModelCatalog.model(id: selectedModelID) }

    var diarizationModelDirectory: URL {
        TranscriptStore.defaultDirectory()
            .appending(path: "models", directoryHint: .isDirectory)
            .appending(path: ModelCatalog.diarizationModel.id, directoryHint: .isDirectory)
            .appending(path: ModelCatalog.diarizationModel.revision, directoryHint: .isDirectory)
    }

    func refreshDiarizationAvailability() async {
        guard #available(macOS 15.0, *) else {
            isDiarizationModelInstalled = false
            diarizationUnavailableReason = "Speaker diarization requires macOS 15 or newer."
            return
        }
        isDiarizationModelInstalled = await diarizationModelStore.isInstalled(ModelCatalog.diarizationModel)
        diarizationUnavailableReason = isDiarizationModelInstalled ? nil : "The automatic speaker detection model is not installed."
    }

    func downloadDiarizationModel() {
        guard !isBusy else { return }
        guard #available(macOS 15.0, *) else {
            show(TranscriptCoreError.invalidSetting("Speaker diarization requires macOS 15 or newer."))
            return
        }
        clearError()
        phase = .downloadingModel
        progress = 0
        let descriptor = ModelCatalog.diarizationModel
        statusMessage = "Downloading automatic speaker detection (\(descriptor.formattedDownloadSize))."
        let diagnosticID = beginDiagnostic(.modelStore, stage: .modelDownload)
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await downloader.download(descriptor, store: diarizationModelStore) { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                }
                isDiarizationModelInstalled = true
                diarizationUnavailableReason = nil
                phase = isModelInstalled ? .ready : .needsModel
                statusMessage = "Automatic speaker detection is ready."
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .succeeded)
            } catch is CancellationError {
                phase = isModelInstalled ? .ready : .needsModel
                statusMessage = "Speaker detection download cancelled."
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .cancelled)
            } catch {
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .failed, error: diagnosticError(error))
                show(error)
            }
            workTask = nil
        }
    }

    func removeDiarizationModel() {
        guard !isBusy else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await diarizationModelStore.remove(ModelCatalog.diarizationModel)
                isDiarizationModelInstalled = false
                diarizationUnavailableReason = "The automatic speaker detection model is not installed."
                statusMessage = "Removed the automatic speaker detection model."
            } catch { show(error) }
        }
    }

    var canTranscribe: Bool { isModelInstalled && selection != nil && !isBusy }
    var hasTranscript: Bool { !(transcript?.editedText.isEmpty ?? true) }
    var transcriptIsDirty: Bool { transcript?.isDirty == true }

    var editedText: String {
        get { transcript?.editedText ?? "" }
        set {
            guard var current = transcript else { return }
            current.editedText = newValue
            transcript = current
        }
    }

    var characterCount: String {
        let count = editedText.count
        return "\(count.formatted()) character\(count == 1 ? "" : "s")"
    }

    func refreshModelState() async {
        let diagnosticID = beginDiagnostic(.modelStore, stage: .modelVerification)
        phase = .checkingModel
        statusMessage = "Verifying the local speech model."
        guard let selectedModel else {
            isModelInstalled = false
            phase = .needsModel
            statusMessage = "Choose an available speech model."
            finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelVerification, outcome: .failed, error: .modelMissing)
            return
        }
        modelStates[selectedModel.id] = .checking
        isModelInstalled = await modelStore.isInstalled(selectedModel)
        modelStates[selectedModel.id] = isModelInstalled ? .installed : .notInstalled
        phase = isModelInstalled ? .ready : .needsModel
        statusMessage = isModelInstalled ? "Speech model ready." : "Download the speech model once to transcribe locally."
        finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelVerification, outcome: .succeeded)
    }

    func downloadModel() {
        guard !isBusy, let selectedModel, selectedModel.available else { return }
        clearError()
        phase = .downloadingModel
        statusMessage = "Downloading \(selectedModel.shortName) (\(selectedModel.formattedDownloadSize))."
        modelStates[selectedModel.id] = .downloading(0)
        progress = 0
        let diagnosticID = beginDiagnostic(.modelStore, stage: .modelDownload)
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await downloader.download(selectedModel, store: modelStore) { value in
                    Task { @MainActor [weak self] in
                        self?.progress = value
                        self?.modelStates[selectedModel.id] = .downloading(value)
                    }
                }
                isModelInstalled = true
                modelStates[selectedModel.id] = .installed
                phase = .ready
                statusMessage = "Speech model ready. Choose an audio file."
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .succeeded)
                startBatch()
            } catch is CancellationError {
                modelStates[selectedModel.id] = .notInstalled
                phase = .needsModel
                statusMessage = "Model download cancelled."
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .cancelled)
            } catch {
                modelStates[selectedModel.id] = .failed(error.localizedDescription)
                finishDiagnostic(diagnosticID, component: .modelStore, stage: .modelDownload, outcome: .failed, error: diagnosticError(error))
                show(error)
            }
            workTask = nil
        }
    }

    func selectModel(_ id: String) {
        guard let model = ModelCatalog.model(id: id), model.available else { return }
        let old = selectedModelID
        selectedModelID = id
        registerSettingChange(name: "Change Speech Model", oldValue: old, newValue: id) { $0.selectedModelID = $1 }
    }

    func refreshModelStates() async {
        for model in ModelCatalog.models {
            if !model.available {
                modelStates[model.id] = .unavailable(model.unavailableReason ?? "Unavailable")
            } else if case .downloading = modelStates[model.id] {
                continue
            } else {
                modelStates[model.id] = await modelStore.isInstalled(model) ? .installed : .notInstalled
            }
        }
        if let selectedModel { isModelInstalled = modelStates[selectedModel.id] == .installed }
    }

    func removeModel(_ model: SpeechModelDescriptor) {
        guard !isBusy else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await modelStore.remove(model)
                modelStates[model.id] = .notInstalled
                if model.id == selectedModelID { isModelInstalled = false; phase = .needsModel }
                statusMessage = "Removed \(model.shortName)."
            } catch { show(error) }
        }
    }

    func chooseAudio() {
        guard !isBusy else {
            statusMessage = "Wait for the current operation to finish before choosing another recording."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Choose an audio file"
        panel.prompt = "Choose Audio"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.resolvesAliases = true
        panel.allowedContentTypes = [.audio, .movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        requestImport(url)
    }

    func importAudioToTimeline() {
        guard !isBusy else { return }
        let panel = NSOpenPanel(); panel.title = "Add Audio Tracks"; panel.prompt = "Add to Timeline"
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false; panel.allowedContentTypes = [.audio, .movie]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { [weak self] in
            guard let self else { return }
            for url in urls {
                do {
                    let inspected = try await decoder.inspect(url)
                    let asset = try transcriptStore?.importAudio(from: url, duration: inspected.duration)
                    var timeline = audioTimeline ?? AudioTimeline()
                    let source = AudioSource(assetID: asset?.id, displayName: inspected.displayName, duration: inspected.duration)
                    let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: inspected.duration), timelineStart: playbackTime)
                    let track = AudioTrack(name: url.deletingPathExtension().lastPathComponent, colorIndex: timeline.tracks.count % 8, clips: [clip])
                    timeline.sources.append(source); timeline.tracks.append(track)
                    try commitTimeline(timeline, name: "Add Audio Track")
                    selectedAudioTrackID = track.id; selectedAudioClipID = clip.id
                } catch { show(error); return }
            }
            statusMessage = "Added \(urls.count) audio track\(urls.count == 1 ? "" : "s")."
        }
    }

    func addEmptyAudioTrack() {
        var timeline = audioTimeline ?? AudioTimeline()
        let track = AudioTrack(name: "Audio \(timeline.tracks.count + 1)", colorIndex: timeline.tracks.count % 8)
        timeline.tracks.append(track)
        do { try commitTimeline(timeline, name: "Add Audio Track"); selectedAudioTrackID = track.id }
        catch { show(error) }
    }

    func selectAudio(trackID: UUID, clipID: UUID? = nil) {
        selectedAudioTrackID = trackID; selectedAudioClipID = clipID; activateUndoContext(.document)
    }

    func toggleTrackMute(_ id: UUID) { mutateTrack(id, name: "Mute Track") { $0.isMuted.toggle() } }
    func toggleTrackSolo(_ id: UUID) { mutateTrack(id, name: "Solo Track") { $0.isSoloed.toggle() } }
    func toggleTrackArm(_ id: UUID) {
        guard var timeline = audioTimeline else { return }
        for index in timeline.tracks.indices { timeline.tracks[index].isRecordArmed = timeline.tracks[index].id == id ? !timeline.tracks[index].isRecordArmed : false }
        do { try commitTimeline(timeline, name: "Arm Track") } catch { show(error) }
    }
    func setTrackVolume(_ id: UUID, _ value: Double) { mutateTrack(id, name: "Adjust Track Level") { $0.volumeDB = value } }
    func setTrackPan(_ id: UUID, _ value: Double) { mutateTrack(id, name: "Adjust Track Pan") { $0.pan = value } }
    func renameTrack(_ id: UUID, _ name: String) { mutateTrack(id, name: "Rename Track") { $0.name = name } }

    func splitSelectedClip() {
        guard let timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID else { return }
        do {
            let updated = try AudioTimelineEditor.split(timeline, trackID: trackID, clipID: clipID, at: playbackTime)
            try commitTimeline(updated, name: "Split Clip")
            selectedAudioClipID = updated.tracks.first(where: { $0.id == trackID })?.clips.first(where: { abs($0.timelineStart - playbackTime) < 0.001 })?.id
        } catch { show(error) }
    }

    func deleteSelectedClip(ripple: Bool) {
        guard let timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let clip = timeline.tracks.first(where: { $0.id == trackID })?.clips.first(where: { $0.id == clipID }) else { return }
        do {
            let updated = try AudioTimelineEditor.delete(timeline, trackID: trackID, clipID: clipID, ripple: ripple)
            if var document = currentDocument {
                document = ripple
                    ? AudioTranscriptSynchronizer.rippleDeleting(in: document, range: .init(start: clip.timelineStart, end: clip.timelineEnd))
                    : AudioTranscriptSynchronizer.trimming(in: document, clipID: clipID, to: .init(start: 0, end: 0.001))
                document.audioTimeline = updated; document.duration = updated.duration; persist(document)
            } else { try commitTimeline(updated, name: ripple ? "Ripple Delete Clip" : "Delete Clip") }
            selectedAudioClipID = nil
        } catch { show(error) }
    }

    func duplicateSelectedClip() {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }),
              let clip = timeline.tracks[trackIndex].clips.first(where: { $0.id == clipID }) else { return }
        var copy = clip; copy.id = UUID(); copy.timelineStart = clip.timelineEnd
        timeline.tracks[trackIndex].clips.append(copy)
        do { try commitTimeline(timeline, name: "Duplicate Clip"); selectedAudioClipID = copy.id } catch { show(error) }
    }

    func copySelectedAudioClip() {
        copiedAudioClip = selectedClipValue
        if copiedAudioClip != nil { statusMessage = "Copied the selected audio clip." }
    }

    func pasteAudioClip() {
        guard var timeline = audioTimeline, var clip = copiedAudioClip,
              let trackID = selectedAudioTrackID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }) else { return }
        clip.id = UUID(); clip.timelineStart = playbackTime
        timeline.tracks[trackIndex].clips.append(clip)
        do { try commitTimeline(timeline, name: "Paste Audio Clip"); selectedAudioClipID = clip.id } catch { show(error) }
    }

    func moveSelectedClip(to start: Double) {
        guard let timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let clip = selectedClipValue else { return }
        do {
            let updated = try AudioTimelineEditor.move(timeline, trackID: trackID, clipID: clipID, to: start)
            let delta = start - clip.timelineStart
            try commitTimeline(updated, name: "Move Audio Clip")
            if var document = currentDocument {
                document = AudioTranscriptSynchronizer.movingClip(in: document, clipID: clipID, by: delta)
                document.audioTimeline = updated; document.duration = updated.duration; persist(document)
            }
        } catch { show(error) }
    }

    func trimSelectedClipToRange() {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }),
              let clipIndex = timeline.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { return }
        let clip = timeline.tracks[trackIndex].clips[clipIndex]
        let start = max(clip.timelineStart, rangeStart); let end = min(clip.timelineEnd, rangeEnd)
        guard end > start else { return }
        let sourceStart = clip.sourceRange.start + (start - clip.timelineStart) * clip.speed
        let sourceEnd = clip.sourceRange.end - (clip.timelineEnd - end) * clip.speed
        timeline.tracks[trackIndex].clips[clipIndex].sourceRange = .init(start: sourceStart, end: sourceEnd)
        timeline.tracks[trackIndex].clips[clipIndex].timelineStart = start
        do {
            try commitTimeline(timeline, name: "Trim Audio Clip")
            if var document = currentDocument {
                document = AudioTranscriptSynchronizer.trimming(in: document, clipID: clipID, to: .init(start: start, end: end))
                document.audioTimeline = timeline; document.duration = timeline.duration; persist(document)
            }
        } catch { show(error) }
    }

    func crossfadeSelectedWithNext(duration: Double = 0.25) {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }),
              let clipIndex = timeline.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { return }
        let ordered = timeline.tracks[trackIndex].clips.indices.sorted { timeline.tracks[trackIndex].clips[$0].timelineStart < timeline.tracks[trackIndex].clips[$1].timelineStart }
        guard let position = ordered.firstIndex(of: clipIndex), position + 1 < ordered.count else { return }
        let nextIndex = ordered[position + 1]
        let actual = min(duration, min(timeline.tracks[trackIndex].clips[clipIndex].duration / 2,
                                       timeline.tracks[trackIndex].clips[nextIndex].duration / 2))
        timeline.tracks[trackIndex].clips[clipIndex].fadeOut = actual
        timeline.tracks[trackIndex].clips[nextIndex].fadeIn = actual
        timeline.tracks[trackIndex].clips[nextIndex].timelineStart = timeline.tracks[trackIndex].clips[clipIndex].timelineEnd - actual
        do { try commitTimeline(timeline, name: "Crossfade Clips") } catch { show(error) }
    }

    func concatenateSelectedTrack() {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID,
              let index = timeline.tracks.firstIndex(where: { $0.id == trackID }) else { return }
        let order = timeline.tracks[index].clips.indices.sorted { timeline.tracks[index].clips[$0].timelineStart < timeline.tracks[index].clips[$1].timelineStart }
        var cursor = order.first.map { timeline.tracks[index].clips[$0].timelineStart } ?? 0
        for clipIndex in order { timeline.tracks[index].clips[clipIndex].timelineStart = cursor; cursor += timeline.tracks[index].clips[clipIndex].duration }
        do { try commitTimeline(timeline, name: "Concatenate Track Clips") } catch { show(error) }
    }

    func reverseSelectedClip() { mutateSelectedClip(name: "Reverse Clip", invalidatesTranscript: true) { $0.isReversed.toggle() } }
    func toggleSelectedClipPolarity() { mutateSelectedClip(name: "Invert Clip Polarity") { $0.isPolarityInverted.toggle() } }
    func toggleSelectedClipDCRemoval() { mutateSelectedClip(name: "Remove DC Offset") { $0.removeDCOffset.toggle() } }
    func setSelectedClipChannelMode(_ mode: AudioChannelMode) { mutateSelectedClip(name: "Change Clip Channels") { $0.channelMode = mode } }
    func toggleSelectedClipMute() { mutateSelectedClip(name: "Mute Clip") { $0.isMuted.toggle() } }
    func setSelectedClipGain(_ value: Double) { mutateSelectedClip(name: "Adjust Clip Gain") { $0.gainDB = value } }
    func setSelectedClipSpeed(_ value: Double) {
        guard let timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let clip = timeline.tracks.first(where: { $0.id == trackID })?.clips.first(where: { $0.id == clipID }) else { return }
        let oldSpeed = clip.speed
        mutateSelectedClip(name: "Change Clip Speed") { $0.speed = value }
        if var document = currentDocument {
            document = AudioTranscriptSynchronizer.changingSpeed(in: document, clipID: clipID, timelineStart: clip.timelineStart, oldSpeed: oldSpeed, newSpeed: value)
            document.audioTimeline = audioTimeline; persist(document)
        }
    }
    func setSelectedClipPitch(_ value: Double) { mutateSelectedClip(name: "Change Clip Pitch") { $0.pitchSemitones = value } }
    func setSelectedClipFade(inward: Bool, value: Double) {
        mutateSelectedClip(name: inward ? "Adjust Fade In" : "Adjust Fade Out") { if inward { $0.fadeIn = value } else { $0.fadeOut = value } }
    }

    func addMarker() {
        guard var timeline = audioTimeline else { return }
        timeline.markers.append(.init(time: playbackTime, name: "Marker \(timeline.markers.count + 1)"))
        do { try commitTimeline(timeline, name: "Add Marker") } catch { show(error) }
    }

    func insertSilence(duration: Double = 1) {
        guard let timeline = audioTimeline else { return }
        do { try commitTimeline(AudioTimelineEditor.insertSilence(timeline, at: playbackTime, duration: duration), name: "Insert Silence") }
        catch { show(error) }
    }

    func toggleTrackEffectsBypass(_ id: UUID) { mutateTrack(id, name: "Bypass Track Effects") { $0.effects.bypassed.toggle() } }
    func toggleNoiseGate(_ id: UUID) { mutateTrack(id, name: "Toggle Noise Gate") { $0.effects.gate.bypassed.toggle() } }
    func toggleDeEsser(_ id: UUID) { mutateTrack(id, name: "Toggle De-Esser") { $0.effects.deEsser.bypassed.toggle() } }
    func toggleCompressor(_ id: UUID) { mutateTrack(id, name: "Toggle Compressor") { $0.effects.compressor.bypassed.toggle() } }
    func toggleLimiter(_ id: UUID) { mutateTrack(id, name: "Toggle Limiter") { $0.effects.limiter.bypassed.toggle() } }
    func resetTrackEffects(_ id: UUID) { mutateTrack(id, name: "Reset Track Effects") { $0.effects = .init() } }

    private var selectedClipValue: AudioClip? {
        guard let selectedAudioClipID else { return nil }
        return audioTimeline?.tracks.lazy.flatMap(\.clips).first(where: { $0.id == selectedAudioClipID })
    }

    func toggleRecording() {
        if isRecording {
            let url = microphoneRecorder.stop()
            isRecording = false
            if let url, audioTimeline != nil { importRecordedClip(url) }
            else if let url { requestImport(url) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await microphoneRecorder.start()
                isRecording = true
                statusMessage = "Recording from the microphone."
            } catch { show(error) }
        }
    }

    private func importRecordedClip(_ url: URL) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let inspected = try await decoder.inspect(url)
                let asset = try transcriptStore?.importAudio(from: url, duration: inspected.duration)
                var timeline = audioTimeline ?? AudioTimeline()
                let source = AudioSource(assetID: asset?.id, displayName: inspected.displayName, duration: inspected.duration)
                let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: inspected.duration), timelineStart: playbackTime)
                timeline.sources.append(source)
                if let armed = timeline.tracks.firstIndex(where: \.isRecordArmed) { timeline.tracks[armed].clips.append(clip); selectedAudioTrackID = timeline.tracks[armed].id }
                else {
                    let track = AudioTrack(name: "Recorded Audio", colorIndex: timeline.tracks.count % 8, clips: [clip])
                    timeline.tracks.append(track); selectedAudioTrackID = track.id
                }
                selectedAudioClipID = clip.id
                try commitTimeline(timeline, name: "Record Audio Clip")
                statusMessage = "Added the recording to the timeline."
            } catch { show(error) }
        }
    }

    func importTranscriptFile() {
        let panel = NSOpenPanel()
        panel.title = "Import transcript or STTTTS project"
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "tst")!, UTType(filenameExtension: "srt")!, UTType(filenameExtension: "vtt")!, .plainText, .json, .commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url, let store = transcriptStore else { return }
        do {
            let document: TranscriptDocument
            switch url.pathExtension.lowercased() {
            case "tst": document = try TSTArchiveService.importProject(from: url, into: store)
            case "json":
                var imported = try JSONDecoder().decode(TranscriptDocument.self, from: Data(contentsOf: url))
                // An exported asset identifier belongs to the source library and
                // cannot safely reference this library without importing audio.
                imported.audioAssetID = nil
                document = imported
            case "csv":
                document = try CSVTranscriptCodec.parse(
                    String(contentsOf: url, encoding: .utf8),
                    title: url.deletingPathExtension().lastPathComponent,
                    sourceFilename: url.lastPathComponent
                )
            case "srt", "vtt":
                let format: SubtitleFormat = url.pathExtension.lowercased() == "srt" ? .srt : .vtt
                let segments = try SubtitleCodec.parse(String(contentsOf: url, encoding: .utf8), format: format)
                document = TranscriptDocument(title: url.deletingPathExtension().lastPathComponent, sourceFilename: url.lastPathComponent, duration: segments.map(\.end).max() ?? 0, modelID: "subtitle-import", segments: segments)
            default:
                let text = try String(contentsOf: url, encoding: .utf8)
                document = TranscriptDocument(title: url.deletingPathExtension().lastPathComponent, sourceFilename: url.lastPathComponent, duration: 0, modelID: "text-import", timestampGranularity: .none, segments: [TranscriptSegment(start: 0, end: 0, rawText: text)])
            }
            try store.save(document)
            refreshLibrary(); selectTranscript(document.id)
            registerCreatedLibraryEntries([document.id], name: "Import Transcript")
            statusMessage = "Imported \(url.lastPathComponent)."
        } catch { show(error) }
    }

    func receiveDrop(_ providers: [NSItemProvider]) -> Bool {
        let diagnosticID = beginDiagnostic(.mediaImport, stage: .mediaImport)
        guard !isBusy else {
            statusMessage = "Wait for the current operation to finish before dropping another recording."
            finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .failed, error: .unavailable)
            return false
        }
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else {
            show(AppFailure.unsupportedFormat)
            finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .failed, error: .unsupportedFormat)
            return false
        }
        let collector = DroppedURLCollector(expectedCount: fileProviders.count) { [weak self] urls in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if urls.isEmpty {
                    finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .failed, error: .invalidInput)
                    show(AppFailure.unsupportedFormat)
                } else {
                    finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .succeeded)
                    receiveDrop(urls)
                }
            }
        }
        for provider in fileProviders {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                collector.add(ExternalMediaImporter.fileURL(from: item))
            }
        }
        return true
    }

    private func receiveDrop(_ urls: [URL]) {
        let supported = urls.filter { FilePolicy.allowedExtensions.contains($0.pathExtension.lowercased()) }
        guard !supported.isEmpty else { show(AppFailure.unsupportedFormat); return }
        if supported.count == 1, let url = supported.first { requestImport(url) }
        else { enqueueBatch(supported) }
    }

    func enqueueBatch(_ urls: [URL]) {
        batchJobs.append(contentsOf: urls.map { BatchTranscriptionJob(sourceURL: $0, sourceBookmark: makeSourceBookmark($0)) })
        persistBatchQueue()
        startBatch()
    }

    func cancelBatch() {
        batchTask?.cancel()
        batchCancellation?.cancel()
        for index in batchJobs.indices where batchJobs[index].state == .queued {
            batchJobs[index].state = .cancelled
        }
        persistBatchQueue()
    }

    func cancelBatchJob(_ id: UUID) {
        guard let index = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        let state = batchJobs[index].state
        if state == .queued {
            batchJobs[index].state = .cancelled
        } else if state == .inspecting || state == .decoding || state == .transcribing {
            if activeBatchJobID == id { batchCancellation?.cancel() }
            batchJobs[index].state = .cancelled
        }
        persistBatchQueue()
    }

    func retryBatchJob(_ id: UUID) {
        guard let index = batchJobs.firstIndex(where: { $0.id == id }),
              batchJobs[index].state == .failed || batchJobs[index].state == .cancelled || batchJobs[index].state == .interrupted else { return }
        batchJobs[index].state = .queued
        batchJobs[index].progress = 0
        batchJobs[index].error = nil
        persistBatchQueue()
        startBatch()
    }

    func resumeInterruptedBatch() {
        for index in batchJobs.indices where batchJobs[index].state == .interrupted {
            batchJobs[index].state = .queued
            batchJobs[index].error = nil
        }
        persistBatchQueue()
        startBatch()
    }

    func locateSourceForBatchJob(_ id: UUID) {
        guard batchJobs.first(where: { $0.id == id })?.state == .needsSource else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate Recording"
        panel.message = "Choose the original recording to resume this queued job."
        panel.prompt = "Choose"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url,
                  FilePolicy.allowedExtensions.contains(url.pathExtension.lowercased()) else { return }
            Task { @MainActor [weak self] in
                guard let self, let index = self.batchJobs.firstIndex(where: { $0.id == id }) else { return }
                self.batchJobs[index].sourceURL = url
                self.batchJobs[index].sourceBookmark = self.makeSourceBookmark(url)
                self.batchJobs[index].state = .interrupted
                self.batchJobs[index].error = nil
                self.persistBatchQueue()
            }
        }
    }

    func removeBatchJob(_ id: UUID) {
        guard let index = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        let state = batchJobs[index].state
        guard state != .inspecting, state != .decoding, state != .transcribing else { return }
        batchJobs.remove(at: index)
        persistBatchQueue()
    }

    func canMoveBatchJob(_ id: UUID, by offset: Int) -> Bool {
        guard let index = batchJobs.firstIndex(where: { $0.id == id }), batchJobs[index].state == .queued else { return false }
        let queuedIndices = batchJobs.indices.filter { batchJobs[$0].state == .queued }
        guard let position = queuedIndices.firstIndex(of: index) else { return false }
        return queuedIndices.indices.contains(position + offset)
    }

    func moveBatchJob(_ id: UUID, by offset: Int) {
        guard offset == -1 || offset == 1,
              let index = batchJobs.firstIndex(where: { $0.id == id }), batchJobs[index].state == .queued else { return }
        let queuedIndices = batchJobs.indices.filter { batchJobs[$0].state == .queued }
        guard let position = queuedIndices.firstIndex(of: index), queuedIndices.indices.contains(position + offset) else { return }
        batchJobs.swapAt(index, queuedIndices[position + offset])
        persistBatchQueue()
    }

    private func updateBatchJob(_ id: UUID, persist: Bool = false, _ update: (inout BatchTranscriptionJob) -> Void) {
        guard let index = batchJobs.firstIndex(where: { $0.id == id }) else { return }
        update(&batchJobs[index])
        if persist { persistBatchQueue() }
    }

    private func restoreBatchQueue() {
        do {
            batchJobs = try BatchQueueArchive.load(from: batchQueueURL).map { saved in
                var job = saved
                guard let bookmark = job.sourceBookmark else {
                    job.state = .needsSource
                    job.error = "Choose the original recording to resume this job."
                    return job
                }
                do {
                    var isStale = false
                    job.sourceURL = try URL(
                        resolvingBookmarkData: bookmark,
                        options: [.withSecurityScope, .withoutUI],
                        relativeTo: nil,
                        bookmarkDataIsStale: &isStale
                    )
                    if isStale { job.sourceBookmark = makeSourceBookmark(job.sourceURL) }
                    let scoped = job.sourceURL.startAccessingSecurityScopedResource()
                    defer { if scoped { job.sourceURL.stopAccessingSecurityScopedResource() } }
                    if !FileManager.default.fileExists(atPath: job.sourceURL.path) {
                        job.state = .needsSource
                        job.error = "Choose the original recording to resume this job."
                    }
                } catch {
                    job.state = .needsSource
                    job.error = "Choose the original recording to resume this job."
                }
                if let store = transcriptStore,
                   let transcriptID = try? store.batchTranscriptID(for: job.id) {
                    job.state = .completed
                    job.progress = 1
                    job.transcriptID = transcriptID
                    job.error = nil
                }
                return job
            }
            if batchJobs.contains(where: { $0.state == .completed }) { persistBatchQueue() }
            if batchJobs.contains(where: { $0.state == .interrupted || $0.state == .needsSource }) {
                statusMessage = "Some batch jobs need attention. Resume or locate them in the queue."
            }
        } catch {
            statusMessage = "The saved batch queue could not be read. Its file was preserved."
        }
    }

    private func makeSourceBookmark(_ url: URL) -> Data? {
        try? url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    private func persistBatchQueue() {
        do {
            try BatchQueueArchive.save(batchJobs, to: batchQueueURL)
        } catch {
            statusMessage = "Could not save the batch queue. Check available disk space and permissions."
        }
    }

    private func startBatch() {
        guard batchTask == nil, isModelInstalled, let selectedModel else { return }
        let selectedLanguage = language
        let selectedTimestamps = timestampGranularity
        let selectedDecodingOptions = decodingOptions
        batchTask = Task { [weak self] in
            guard let self else { return }
            var createdIDs: [UUID] = []
            while !Task.isCancelled, let next = batchJobs.first(where: { $0.state == .queued }) {
                let jobID = next.id
                let url = next.sourceURL
                let cancellation = TranscriptionCancellation()
                batchCancellation = cancellation
                activeBatchJobID = jobID
                do {
                    updateBatchJob(jobID, persist: true) { $0.state = .inspecting; $0.error = nil }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let decodeURL: URL
                    if ["ogg", "opus"].contains(url.pathExtension.lowercased()) {
                        let directory = TranscriptStore.defaultDirectory().appending(path: "imports/batch", directoryHint: .isDirectory)
                        decodeURL = try await mediaImporter.normalizeForTranscription(url, directory: directory)
                    } else {
                        decodeURL = url
                    }
                    try Task.checkCancellation()
                    if cancellation.isCancelled { throw CancellationError() }
                    let item = try await decoder.inspect(decodeURL)
                    try Task.checkCancellation()
                    if cancellation.isCancelled || batchJobs.first(where: { $0.id == jobID })?.state == .cancelled { throw CancellationError() }
                    updateBatchJob(jobID, persist: true) { $0.state = .decoding }
                    let samples = try await decoder.decode(item) { [weak self] value in
                        Task { @MainActor [weak self] in
                            self?.updateBatchJob(jobID) { job in
                                if job.state == .decoding { job.progress = value * 0.2 }
                            }
                        }
                    }
                    try Task.checkCancellation()
                    if cancellation.isCancelled || batchJobs.first(where: { $0.id == jobID })?.state == .cancelled { throw CancellationError() }
                    updateBatchJob(jobID, persist: true) { $0.state = .transcribing }
                    let result = try await recognizeBatch(
                        samples: samples,
                        model: selectedModel,
                        language: selectedLanguage,
                        timestamps: selectedTimestamps,
                        options: selectedDecodingOptions,
                        cancellation: cancellation
                    ) { [weak self] value in
                        self?.updateBatchJob(jobID) { job in
                            if job.state == .transcribing { job.progress = 0.2 + value * 0.8 }
                        }
                    }
                    try Task.checkCancellation()
                    if cancellation.isCancelled || batchJobs.first(where: { $0.id == jobID })?.state == .cancelled { throw CancellationError() }
                    let asset = try transcriptStore?.importAudio(from: url, duration: item.duration)
                    let document = TranscriptDocument(title: url.deletingPathExtension().lastPathComponent, sourceFilename: url.lastPathComponent, audioAssetID: asset?.id, duration: item.duration, detectedLanguage: result.detectedLanguage, modelID: selectedModel.id, modelRevision: selectedModel.revision, timestampGranularity: selectedModel.supportsWordTimestamps ? selectedTimestamps : .segment, decodingOptions: selectedDecodingOptions, segments: result.segments)
                    try transcriptStore?.save(document, batchJobID: jobID)
                    createdIDs.append(document.id)
                    updateBatchJob(jobID, persist: true) { $0.transcriptID = document.id; $0.state = .completed; $0.progress = 1 }
                } catch is CancellationError {
                    updateBatchJob(jobID, persist: true) { $0.state = .cancelled }
                } catch {
                    updateBatchJob(jobID, persist: true) { $0.state = .failed; $0.error = error.localizedDescription }
                }
                batchCancellation = nil
                activeBatchJobID = nil
            }
            if Task.isCancelled {
                for index in batchJobs.indices where batchJobs[index].state == .queued {
                    batchJobs[index].state = .cancelled
                }
                persistBatchQueue()
            }
            refreshLibrary()
            registerCreatedLibraryEntries(createdIDs, name: "Transcribe Batch")
            batchTask = nil
            if batchJobs.contains(where: { $0.state == .queued }) { startBatch() }
        }
    }

    private func recognizeBatch(
        samples: [Float],
        model: SpeechModelDescriptor,
        language: LanguageOption,
        timestamps: TimestampGranularity,
        options: WhisperDecodingOptions,
        cancellation: TranscriptionCancellation,
        progress: @escaping @MainActor (Double) -> Void
    ) async throws -> TranscriptionResult {
        if model.isWhisper {
            guard let url = await modelStore.entryURL(for: model) else { throw AppFailure.modelUnavailable }
            return try await withTaskCancellationHandler {
                try await engine.transcribe(samples: samples, modelURL: url, language: language, timestampGranularity: timestamps, decodingOptions: options, cancellation: cancellation) { value in
                    Task { @MainActor in progress(Double(value) / 100) }
                }
            } onCancel: {
                cancellation.cancel()
            }
        }
        let output: MLXTranscriptionResult
        if model.engine == .nemotron {
            guard let entryFile = model.entryFile else { throw AppFailure.modelUnavailable }
            output = try await NemotronEngine().transcribe(samples: samples, modelDirectory: await modelStore.modelRoot(for: model), entryFile: entryFile, language: language.rawValue, diarize: false, wordTimestamps: timestamps == .word)
        } else {
            output = try await mlxEngine.transcribe(samples: samples, engine: model.engine.rawValue, repository: model.repository, modelDirectory: await modelStore.modelRoot(for: model), language: language.rawValue, outputStyle: model.outputStyle.rawValue)
        }
        if cancellation.isCancelled { throw CancellationError() }
        let duration = Double(samples.count) / AudioDecoder.targetSampleRate
        let generated = output.segments.isEmpty ? [TranscriptSegment(start: 0, end: duration, rawText: output.text, timingIsApproximate: true)] : output.segments.map { item in
            TranscriptSegment(start: item.start ?? 0, end: item.end ?? duration, rawText: item.text,
                              words: (item.words ?? []).map { TranscriptWord(start: $0.start, end: $0.end, rawText: $0.text) },
                              timingIsApproximate: item.start == nil || item.end == nil)
        }
        let segments = TranscriptQualityFilter.removingPathologicalRepetitions(from: generated)
        progress(1)
        return TranscriptionResult(text: model.engine == .nemotron ? output.text : segments.map(\.rawText).joined(separator: " "), detectedLanguage: output.detectedLanguage, segments: segments)
    }

    private func requestImport(_ url: URL) {
        if transcriptIsDirty, !confirmDiscard(title: "Replace edited transcript?", detail: "Your edits have not been saved. Choose Cancel to keep working on them.") {
            return
        }
        pendingProjectSave?.cancel()
        releaseProjectScope()
        currentProjectURL = nil
        isProjectDirty = false
        if ["ogg", "opus"].contains(url.pathExtension.lowercased()) {
            normalizeAndInspect(url)
        } else {
            inspectAudio(url)
        }
    }

    private func normalizeAndInspect(_ url: URL) {
        clearError(); phase = .decoding; statusMessage = "Preparing \(url.lastPathComponent) with the bundled media decoder."
        let diagnosticID = beginDiagnostic(.mediaImport, stage: .mediaImport)
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                let directory = TranscriptStore.defaultDirectory().appending(path: "imports", directoryHint: .isDirectory)
                let normalized = try await mediaImporter.normalizeForTranscription(url, directory: directory)
                finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .succeeded)
                phase = .ready; workTask = nil; inspectAudio(normalized)
            } catch {
                finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaImport, outcome: .failed, error: diagnosticError(error))
                workTask = nil; show(error)
            }
        }
    }

    func importYouTube() {
        let alert = NSAlert(); alert.messageText = "Transcribe a YouTube video"; alert.informativeText = "Enter a public YouTube URL. Private, DRM-protected, and playlist downloads are not supported."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 420, height: 24)); field.placeholderString = "https://www.youtube.com/watch?v=…"; alert.accessoryView = field
        alert.addButton(withTitle: "Download"); alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, let url = URL(string: field.stringValue) else { return }
        clearError(); phase = .decoding; statusMessage = "Downloading audio from YouTube."
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                let directory = TranscriptStore.defaultDirectory().appending(path: "imports/youtube", directoryHint: .isDirectory)
                let downloaded = try await mediaImporter.downloadYouTube(url, directory: directory)
                phase = .ready; workTask = nil; inspectAudio(downloaded)
            } catch is CancellationError { phase = .ready; workTask = nil; statusMessage = "YouTube import cancelled." }
            catch { workTask = nil; show(error) }
        }
    }

    private func inspectAudio(_ url: URL) {
        clearError()
        phase = .inspectingAudio
        statusMessage = "Checking \(url.lastPathComponent)."
        let diagnosticID = beginDiagnostic(.mediaImport, stage: .mediaInspection)
        let gainedAccess = url.startAccessingSecurityScopedResource()
        workTask = Task { [weak self] in
            guard let self else {
                if gainedAccess { url.stopAccessingSecurityScopedResource() }
                return
            }
            do {
                let inspected = try await decoder.inspect(url)
                releaseCurrentScope()
                resetPlayer()
                scopedURL = url
                hasScopedAccess = gainedAccess
                selection = inspected
                let source = AudioSource(displayName: inspected.displayName, duration: inspected.duration)
                let timeline = AudioTimeline.legacy(source: source)
                audioTimeline = timeline
                selectedAudioTrackID = timeline.tracks.first?.id
                selectedAudioClipID = timeline.tracks.first?.clips.first?.id
                loadWaveform(for: inspected)
                rangeStart = 0
                rangeEnd = inspected.duration
                transcript = nil
                phase = isModelInstalled ? .ready : .needsModel
                statusMessage = isModelInstalled ? "Audio ready to transcribe." : "Audio selected. Download the speech model to continue."
                finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaInspection, outcome: .succeeded)
            } catch {
                if gainedAccess { url.stopAccessingSecurityScopedResource() }
                finishDiagnostic(diagnosticID, component: .mediaImport, stage: .mediaInspection, outcome: .failed, error: diagnosticError(error))
                show(error)
            }
            workTask = nil
        }
    }

    func transcribe() {
        guard let selection else { return }
        do { transcribe(range: try TranscriptTimeRange(start: rangeStart, end: rangeEnd).validated(duration: selection.duration)) }
        catch { show(error) }
    }

    func transcribeSelection() { transcribe() }

    private func transcribe(range: TranscriptTimeRange?) {
        guard canTranscribe, let selection, let selectedModel else { return }
        if selectedModel.engine == .nemotron && (range.map { $0.end - $0.start } ?? selection.duration) > NemotronEngine.maximumDurationSeconds {
            show(AppFailure.audioTooLong)
            return
        }
        if transcriptIsDirty, !confirmDiscard(title: "Transcribe again?", detail: "Transcribing again replaces your edited transcript.") {
            return
        }
        if diarizationEnabled && selectedModel.engine != .nemotron && !isDiarizationModelInstalled {
            guard #available(macOS 15.0, *) else {
                let alert = NSAlert()
                alert.messageText = "Automatic speaker detection is unavailable"
                alert.informativeText = "Speaker detection requires macOS 15 or newer. You can continue transcription without speaker labels."
                alert.addButton(withTitle: "Continue Without Speakers")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                diarizationEnabled = false
                startTranscription(range: range, selection: selection, selectedModel: selectedModel, useDiarization: false)
                return
            }
            let descriptor = ModelCatalog.diarizationModel
            let alert = NSAlert()
            alert.messageText = "Download automatic speaker detection?"
            alert.informativeText = "WhisperBridge needs a \(descriptor.formattedDownloadSize) CC BY 4.0 model from Fluid Inference. It will be verified and stored locally in \(diarizationModelDirectory.path)."
            alert.addButton(withTitle: "Download and Continue")
            alert.addButton(withTitle: "Continue Without Speakers")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                downloadDiarizationAndTranscribe(range: range, selection: selection, selectedModel: selectedModel)
            case .alertSecondButtonReturn:
                diarizationEnabled = false
                startTranscription(range: range, selection: selection, selectedModel: selectedModel, useDiarization: false)
            default:
                break
            }
            return
        }
        startTranscription(range: range, selection: selection, selectedModel: selectedModel, useDiarization: diarizationEnabled)
    }

    private func downloadDiarizationAndTranscribe(
        range: TranscriptTimeRange?, selection: AudioSelection, selectedModel: SpeechModelDescriptor
    ) {
        clearError()
        phase = .downloadingModel
        progress = 0
        statusMessage = "Downloading automatic speaker detection (\(ModelCatalog.diarizationModel.formattedDownloadSize))."
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await downloader.download(ModelCatalog.diarizationModel, store: diarizationModelStore) { value in
                    Task { @MainActor [weak self] in self?.progress = value }
                }
                await refreshDiarizationAvailability()
                phase = .ready
                workTask = nil
                startTranscription(range: range, selection: selection, selectedModel: selectedModel, useDiarization: true)
            } catch is CancellationError {
                phase = .ready
                progress = 0
                statusMessage = "Speaker model download cancelled."
                workTask = nil
            } catch {
                workTask = nil
                show(error)
            }
        }
    }

    private func startTranscription(
        range: TranscriptTimeRange?, selection: AudioSelection, selectedModel: SpeechModelDescriptor, useDiarization: Bool
    ) {
        clearError()
        let cancellation = TranscriptionCancellation()
        transcriptionCancellation = cancellation
        progress = 0
        phase = .decoding
        statusMessage = "Preparing audio locally."
        let diagnosticID = beginDiagnostic(.transcription, stage: .audioDecode)
        activeTranscriptionOperationID = diagnosticID
        let documentBeforeTranscription = currentDocument

        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                let samples = try await decoder.decode(selection, range: range) { value in
                    Task { @MainActor [weak self] in
                        guard let self, self.phase == .decoding else { return }
                        self.progress = value
                    }
                }
                try Task.checkCancellation()
                phase = .transcribing
                progress = 0
                statusMessage = "\(selectedModel.shortName) is transcribing locally."
                updateDiagnostic(diagnosticID, component: .transcription, stage: .transcription)
                let result: TranscriptionResult
                var nativeSpeakers: [TranscriptSpeaker] = []
                if selectedModel.isWhisper {
                    guard let modelURL = await modelStore.entryURL(for: selectedModel) else { throw AppFailure.modelUnavailable }
                    result = try await engine.transcribe(
                        samples: samples,
                        modelURL: modelURL,
                        language: language,
                        timestampGranularity: useDiarization ? .word : timestampGranularity,
                        decodingOptions: decodingOptions,
                        timeOffset: range?.start ?? 0,
                        cancellation: cancellation
                    ) { value in
                        Task { @MainActor [weak self] in
                            guard let self, self.phase == .transcribing else { return }
                            self.progress = Double(value) / 100
                        }
                    }
                } else {
                    let mlx: MLXTranscriptionResult
                    if selectedModel.engine == .nemotron {
                        guard let entryFile = selectedModel.entryFile else { throw AppFailure.modelUnavailable }
                        mlx = try await NemotronEngine().transcribe(
                            samples: samples, modelDirectory: await modelStore.modelRoot(for: selectedModel),
                            entryFile: entryFile, language: language.rawValue, diarize: useDiarization,
                            wordTimestamps: timestampGranularity == .word
                        )
                    } else {
                        mlx = try await mlxEngine.transcribe(
                            samples: samples,
                            engine: selectedModel.engine.rawValue,
                            repository: selectedModel.repository,
                            modelDirectory: await modelStore.modelRoot(for: selectedModel),
                            language: language.rawValue,
                            outputStyle: selectedModel.outputStyle.rawValue
                        )
                    }
                    let offset = range?.start ?? 0
                    let decodedDuration = Double(samples.count) / AudioDecoder.targetSampleRate
                    let labels = mlx.segments.compactMap(\.speaker).reduce(into: [String]()) { values, label in
                        if !values.contains(label) { values.append(label) }
                    }
                    let identities = Dictionary(uniqueKeysWithValues: labels.enumerated().map { ($0.element, UUID()) })
                    nativeSpeakers = labels.enumerated().map { TranscriptSpeaker(id: identities[$0.element]!, name: "Speaker \($0.offset + 1)", colorIndex: $0.offset) }
                    var segments = mlx.segments.map { item in
                        TranscriptSegment(
                            start: (item.start ?? 0) + offset,
                            end: max((item.start ?? 0) + offset, (item.end ?? decodedDuration) + offset),
                            speakerID: item.speaker.flatMap { identities[$0] },
                            rawText: item.text,
                            words: (item.words ?? []).map { word in
                                TranscriptWord(start: word.start.map { $0 + offset }, end: word.end.map { $0 + offset }, rawText: word.text)
                            },
                            timingIsApproximate: item.start == nil || item.end == nil
                        )
                    }
                    if segments.isEmpty {
                        segments = [TranscriptSegment(start: offset, end: range?.end ?? selection.duration, rawText: mlx.text, timingIsApproximate: true)]
                    }
                    result = TranscriptionResult(text: mlx.text, detectedLanguage: mlx.detectedLanguage, segments: segments)
                    progress = 1
                }
                try Task.checkCancellation()
                var recognizedSegments = TranscriptQualityFilter.removingPathologicalRepetitions(from: result.segments)
                var detectedSpeakers = nativeSpeakers
                if !nativeSpeakers.isEmpty, let range, let existing = currentDocument {
                    let nativeIntervals = recognizedSegments.compactMap { segment -> DiarizationInterval? in
                        guard let speakerID = segment.speakerID, segment.end > segment.start else { return nil }
                        return DiarizationInterval(
                            start: segment.start, end: segment.end, speakerID: speakerID,
                            sourceLabel: speakerID.uuidString
                        )
                    }
                    let nativeOutput = DiarizationOutput(speakers: nativeSpeakers, intervals: nativeIntervals)
                    let reconciled = DiarizationService.reconciling(nativeOutput, replacing: range, in: existing)
                    detectedSpeakers = reconciled.speakers
                    recognizedSegments = DiarizationService.applying(reconciled, to: recognizedSegments)
                } else if useDiarization && nativeSpeakers.isEmpty && selectedModel.engine != .nemotron {
                    guard #available(macOS 15.0, *) else { throw TranscriptCoreError.invalidSetting("Speaker diarization requires macOS 15 or newer.") }
                    if let reason = diarizationUnavailableReason { throw TranscriptCoreError.invalidSetting(reason) }
                    statusMessage = "Detecting speakers locally."
                    updateDiagnostic(diagnosticID, component: .diarization, stage: .diarization)
                    var diarization = try await DiarizationService.process(samples: samples, modelDirectory: diarizationModelDirectory, timeOffset: range?.start ?? 0)
                    if let range, let existing = currentDocument {
                        diarization = DiarizationService.reconciling(diarization, replacing: range, in: existing)
                    }
                    detectedSpeakers = diarization.speakers
                    recognizedSegments = DiarizationService.applying(diarization, to: recognizedSegments)
                }
                if let range, var existing = currentDocument {
                    TranscriptEditing.replace(range: range, with: recognizedSegments, in: &existing)
                    for speaker in detectedSpeakers where !existing.speakers.contains(where: { $0.id == speaker.id }) { existing.speakers.append(speaker) }
                    existing.timestampGranularity = timestampGranularity
                    existing.decodingOptions = decodingOptions
                    currentDocument = existing
                } else {
                    let asset = try transcriptStore?.importAudio(from: selection.url, duration: selection.duration)
                    var storedTimeline = audioTimeline ?? AudioTimeline.legacy(source: AudioSource(displayName: selection.displayName, duration: selection.duration))
                    if !storedTimeline.sources.isEmpty { storedTimeline.sources[0].assetID = asset?.id }
                    if let track = storedTimeline.tracks.first, let clip = track.clips.first {
                        for index in recognizedSegments.indices {
                            let sourceRange = TranscriptTimeRange(start: max(0, recognizedSegments[index].start), end: min(selection.duration, recognizedSegments[index].end))
                            recognizedSegments[index].audioAnchor = TranscriptAudioAnchor(
                                trackID: track.id, clipID: clip.id, sourceRange: sourceRange,
                                timelineRange: .init(start: recognizedSegments[index].start, end: recognizedSegments[index].end)
                            )
                        }
                    }
                    audioTimeline = storedTimeline
                    currentDocument = TranscriptDocument(
                        title: selection.url.deletingPathExtension().lastPathComponent,
                        sourceFilename: selection.displayName,
                        audioAssetID: asset?.id,
                        duration: selection.duration,
                        detectedLanguage: result.detectedLanguage,
                        modelID: selectedModel.id,
                        modelRevision: selectedModel.revision,
                        timestampGranularity: timestampGranularity,
                        decodingOptions: decodingOptions,
                        speakers: detectedSpeakers,
                        segments: recognizedSegments,
                        audioTimeline: storedTimeline
                    )
                }
                if hideFillers, var document = currentDocument {
                    for index in document.segments.indices { document.segments[index].fillersHidden = true }
                    currentDocument = document
                }
                if let document = currentDocument { try transcriptStore?.save(document) }
                refreshLibrary()
                if let before = documentBeforeTranscription, let after = currentDocument, before.id == after.id {
                    registerDocumentChange(name: "Transcribe Selected Range", before: before, after: after)
                } else if documentBeforeTranscription == nil, let createdID = currentDocument?.id {
                    registerCreatedLibraryEntries([createdID], name: "Create Transcript")
                }
                let recognizedText = recognizedSegments.map(\.rawText).joined(separator: " ")
                let displayed = currentDocument?.activeText ?? recognizedText
                transcript = Transcript(rawText: recognizedText, editedText: displayed, detectedLanguage: result.detectedLanguage)
                scheduleProjectAutosave()
                phase = .review
                progress = 1
                statusMessage = result.detectedLanguage.map { "Transcript ready · \($0)" } ?? "Transcript ready."
                finishDiagnostic(diagnosticID, component: .transcription, stage: useDiarization ? .diarization : .transcription, outcome: .succeeded)
            } catch is CancellationError {
                phase = .ready
                progress = 0
                statusMessage = "Transcription cancelled."
                finishDiagnostic(diagnosticID, component: .transcription, stage: .transcription, outcome: .cancelled)
            } catch {
                finishDiagnostic(diagnosticID, component: .transcription, stage: .transcription, outcome: .failed, error: diagnosticError(error))
                show(error)
            }
            if activeTranscriptionOperationID == diagnosticID { activeTranscriptionOperationID = nil }
            transcriptionCancellation = nil
            workTask = nil
        }
    }

    func selectTranscript(_ id: UUID) {
        if currentDocument?.id != id, currentDocument != nil {
            requestCloseCurrentEntry { [weak self] in self?.loadLibraryEntry(id) }
        } else {
            loadLibraryEntry(id)
        }
    }

    private func loadLibraryEntry(_ id: UUID) {
        do {
            pendingProjectSave?.cancel()
            releaseProjectScope()
            currentProjectURL = nil
            isProjectDirty = false
            resetPlayer()
            transcriptFilterState = TranscriptFilterState()
            transcriptSortDescriptor = TranscriptSortDescriptor()
            currentDocument = try transcriptStore?.load(id: id)
            if let document = currentDocument {
                transcript = Transcript(rawText: document.segments.map(\.rawText).joined(separator: "\n"), editedText: document.activeText, detectedLanguage: document.detectedLanguage)
                selection = document.audioAssetID.flatMap { try? transcriptStore?.audioURL(assetID: $0) }.flatMap { $0 }.flatMap { url in
                    try? AudioSelection(url: url, displayName: document.sourceFilename, byteCount: Int64(url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0), duration: document.duration)
                }
                if let selection { loadWaveform(for: selection) } else { waveformSamples = [] }
                rangeStart = 0; rangeEnd = document.duration
                timestampGranularity = document.timestampGranularity
                decodingOptions = document.decodingOptions
                phase = .review
                selectedLibraryIDs = [id]
                captureLibrarySessionSnapshot()
            }
        } catch { show(error) }
    }

    func searchLibrary() {
        do { searchResults = try transcriptStore?.search(searchText, speaker: speakerSearch.isEmpty ? nil : speakerSearch, scope: libraryScope) ?? [] }
        catch { show(error) }
    }

    func scheduleSearch() {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            self?.searchLibrary()
        }
    }

    func selectSearchResult(_ result: TranscriptSearchResult) {
        let reveal = { [weak self] in
            guard let self else { return }
            self.loadLibraryEntry(result.transcriptID)
            self.selectedSegmentIDs = [result.segmentID]
            self.seek(to: result.start)
        }
        if currentDocument?.id != result.transcriptID, currentDocument != nil {
            requestCloseCurrentEntry(afterClose: reveal)
        } else {
            reveal()
        }
    }

    func beginLibraryRename(_ id: UUID) {
        guard libraryView != .trash, let item = library.first(where: { $0.id == id }) else { return }
        selectedLibraryIDs = [id]
        libraryRenameDraft = item.title
        renamingLibraryID = id
    }

    func cancelLibraryRename() {
        renamingLibraryID = nil
        libraryRenameDraft = ""
    }

    func commitLibraryRename() {
        guard let id = renamingLibraryID else { return }
        let oldName = library.first(where: { $0.id == id })?.title
        let name = libraryRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else {
            show(TranscriptCoreError.invalidSetting("Library names must contain 1–200 characters."))
            return
        }
        do {
            try transcriptStore?.rename(id: id, to: name)
            cancelLibraryRename()
            refreshLibrary()
            statusMessage = "Renamed Library entry."
            if let oldName {
                registerLibraryChange(name: "Rename Library Entry", undo: { try $0.rename(id: id, to: oldName) }, redo: { try $0.rename(id: id, to: name) })
            }
        } catch { show(error) }
    }

    func toggleFavoriteForLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty else { return }
        let previous = Dictionary(uniqueKeysWithValues: ids.compactMap { id in library.first(where: { $0.id == id }).map { (id, $0.isFavorite) } })
        let shouldFavorite = ids.contains { id in library.first(where: { $0.id == id })?.isFavorite == false }
        performLibraryMutation(status: shouldFavorite ? "Added to Favorites." : "Removed from Favorites.") { store in
            for id in ids { try store.setFavorite(shouldFavorite, for: id) }
        } onSuccess: { [weak self] in
            self?.registerLibraryChange(name: shouldFavorite ? "Favorite Library Entries" : "Unfavorite Library Entries", cost: ids.count * 48, undo: { store in
                for (id, value) in previous { try store.setFavorite(value, for: id) }
            }, redo: { store in
                for id in ids { try store.setFavorite(shouldFavorite, for: id) }
            })
        }
    }

    func duplicateLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty, let store = transcriptStore, !isLibraryOperationInProgress else { return }
        isLibraryOperationInProgress = true
        libraryOperationTask = Task { [weak self] in
            do {
                let created = try await Task.detached(priority: .userInitiated) {
                    try ids.map { try store.duplicate(id: $0, name: nil).id }
                }.value
                guard let self else { return }
                isLibraryOperationInProgress = false
                selectedLibraryIDs = Set(created)
                statusMessage = ids.count == 1 ? "Duplicated Library entry." : "Duplicated \(ids.count) Library entries."
                refreshLibrary()
                registerLibraryChange(name: "Duplicate Library Entries", cost: created.count * 64, undo: { store in
                    for id in created { try store.moveToTrash(id: id) }
                }, redo: { store in
                    for id in created { try store.restore(id: id) }
                })
            } catch { self?.isLibraryOperationInProgress = false; self?.show(error) }
        }
    }

    func moveLibrarySelectionToTrash() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty else { return }
        let move: () -> Void = { [weak self] in
            self?.performLibraryMutation(status: ids.count == 1 ? "Moved entry to Trash." : "Moved \(ids.count) entries to Trash.") { store in
                for id in ids { try store.moveToTrash(id: id) }
            } onSuccess: { [weak self] in
                self?.registerLibraryChange(name: "Move Library Entries to Trash", cost: ids.count * 48, undo: { store in
                    for id in ids { try store.restore(id: id) }
                }, redo: { store in
                    for id in ids { try store.moveToTrash(id: id) }
                })
            }
        }
        if let activeID = currentDocument?.id, ids.contains(activeID) {
            requestCloseCurrentEntry(afterClose: move)
        } else {
            move()
        }
    }

    func restoreLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty else { return }
        performLibraryMutation(status: ids.count == 1 ? "Restored entry." : "Restored \(ids.count) entries.") { store in
            for id in ids { try store.restore(id: id) }
        } onSuccess: { [weak self] in
            self?.registerLibraryChange(name: "Restore Library Entries", cost: ids.count * 48, undo: { store in
                for id in ids { try store.moveToTrash(id: id) }
            }, redo: { store in
                for id in ids { try store.restore(id: id) }
            })
        }
    }

    func deleteLibrarySelectionPermanently() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = ids.count == 1 ? "Delete this entry permanently?" : "Delete \(ids.count) entries permanently?"
        alert.informativeText = "This cannot be undone. Managed audio is removed only when no other Library entry uses it. Exported files and saved projects are not affected."
        alert.addButton(withTitle: "Delete Permanently")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performLibraryMutation(status: "Deleted \(ids.count) Library \(ids.count == 1 ? "entry" : "entries").") { store in
            for id in ids { try store.deletePermanently(id: id) }
        } onSuccess: { [weak self] in
            ids.forEach { self?.documentUndoHistories.removeValue(forKey: $0) }
            self?.libraryUndoHistory.removeAll()
            self?.refreshUndoPresentation()
        }
    }

    func emptyLibraryTrash() {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Empty Trash?"
        alert.informativeText = "All trashed Library entries will be permanently deleted. This cannot be undone."
        alert.addButton(withTitle: "Empty Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        performLibraryMutation(status: "Trash emptied.") { store in _ = try store.emptyTrash() } onSuccess: { [weak self] in
            self?.documentUndoHistories.removeAll()
            self?.libraryUndoHistory.removeAll()
            self?.refreshUndoPresentation()
        }
    }

    func setTrashRetention(_ retention: TranscriptTrashRetention) {
        guard retention != trashRetention else { return }
        if retention.rawValue > 0 && (trashRetention.rawValue == 0 || retention.rawValue < trashRetention.rawValue) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Automatically delete older Trash items?"
            alert.informativeText = "Only entries already in Trash are affected. Active Library entries stay until you move them to Trash. Expired transcripts and managed audio are deleted permanently. This does not change LM Studio chat history."
            alert.addButton(withTitle: "Enable Retention")
            alert.addButton(withTitle: "Keep Current Setting")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        trashRetention = retention
        UserDefaults.standard.set(retention.rawValue, forKey: "transcriptTrashRetentionDays")
        Task { await applyTrashRetention() }
    }

    func openLocalLibraryFolder() {
        NSWorkspace.shared.open(TranscriptStore.defaultDirectory())
    }

    private func applyTrashRetention() async {
        guard let cutoff = trashRetention.cutoff(), let store = transcriptStore else { return }
        do {
            let deletedCount = try await Task.detached(priority: .utility) {
                try store.emptyTrash(olderThan: cutoff)
            }.value
            guard deletedCount > 0 else { return }
            libraryUndoHistory.removeAll()
            refreshLibrary()
            statusMessage = "Permanently deleted \(deletedCount) expired Trash \(deletedCount == 1 ? "entry" : "entries")."
        } catch {
            statusMessage = "Automatic Trash cleanup could not finish. Your remaining Library entries are safe."
        }
    }

    func showLibraryInfo(_ id: UUID) {
        guard let store = transcriptStore else { return }
        do {
            guard let info = try store.entryInfo(id: id) else { return }
            presentedLibraryDetails = LibraryDetails(
                id: info.id, name: info.name, sourceFilename: info.sourceFilename,
                duration: info.duration, createdAt: info.createdAt, updatedAt: info.updatedAt,
                detectedLanguage: info.detectedLanguage, modelID: info.modelID,
                speakerNames: info.speakerNames, segmentCount: info.segmentCount,
                audioURL: info.audioURL, audioSize: info.audioSize,
                isFavorite: info.isFavorite, trashedAt: info.trashedAt
            )
        } catch { show(error) }
    }

    func dismissLibraryInfo() { presentedLibraryDetails = nil }

    func revealManagedAudio(_ id: UUID) {
        do {
            guard let document = try transcriptStore?.load(id: id),
                  let assetID = document.audioAssetID,
                  let url = try transcriptStore?.audioURL(assetID: assetID) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch { show(error) }
    }

    func closeCurrentEntry() { requestCloseCurrentEntry() }

    var activeTranscriptMatch: TranscriptSearchMatch? {
        guard let activeTranscriptMatchIndex, transcriptMatches.indices.contains(activeTranscriptMatchIndex) else { return nil }
        return transcriptMatches[activeTranscriptMatchIndex]
    }

    var transcriptMatchStatus: String {
        guard !transcriptMatches.isEmpty else { return "0 matches" }
        return "\((activeTranscriptMatchIndex ?? 0) + 1) of \(transcriptMatches.count)"
    }

    var activeTranscriptFilterCount: Int {
        var count = transcriptFilterState.speakerIDs.isEmpty && !transcriptFilterState.includesUnassignedSpeaker ? 0 : 1
        if transcriptFilterState.favoritesOnly { count += 1 }
        if transcriptFilterState.status != .all { count += 1 }
        if transcriptFilterState.overlappingSpeechOnly { count += 1 }
        if transcriptFilterState.approximateTimingOnly { count += 1 }
        if transcriptFilterState.selectedRangeOnly { count += 1 }
        return count
    }

    func selectNextTranscriptMatch(reverse: Bool = false) {
        guard !transcriptMatches.isEmpty else { return }
        let current = activeTranscriptMatchIndex ?? (reverse ? 0 : -1)
        activeTranscriptMatchIndex = reverse
            ? (current - 1 + transcriptMatches.count) % transcriptMatches.count
            : (current + 1) % transcriptMatches.count
        revealActiveTranscriptMatch()
    }

    func selectTranscriptMatch(at index: Int) {
        guard transcriptMatches.indices.contains(index) else { return }
        activeTranscriptMatchIndex = index
        revealActiveTranscriptMatch()
    }

    func resetTranscriptFilters() {
        transcriptFilterState = TranscriptFilterState()
    }

    func resetTranscriptSort() {
        transcriptSortDescriptor = TranscriptSortDescriptor()
    }

    func toggleTranscriptSpeakerFilter(_ id: UUID) {
        if transcriptFilterState.speakerIDs.contains(id) {
            transcriptFilterState.speakerIDs.remove(id)
        } else {
            transcriptFilterState.speakerIDs.insert(id)
        }
    }

    func insertTranscriptSearchSyntax(_ token: String) {
        if transcriptSearchText.isEmpty {
            transcriptSearchText = token
        } else if transcriptSearchText.last?.isWhitespace == true {
            transcriptSearchText += token
        } else {
            transcriptSearchText += " \(token)"
        }
    }

    private func revealActiveTranscriptMatch() {
        guard let match = activeTranscriptMatch else { return }
        selectedSegmentIDs = [match.segmentID]
        if let segment = currentDocument?.segments.first(where: { $0.id == match.segmentID }) {
            seek(to: segment.start)
        }
    }

    private func scheduleTranscriptQueryUpdate(immediate: Bool = false) {
        transcriptQueryTask?.cancel()
        let generation = UUID()
        transcriptQueryGeneration = generation
        guard let document = currentDocument else {
            visibleTranscriptSegments = []
            transcriptMatches = []
            activeTranscriptMatchIndex = nil
            transcriptQueryError = nil
            return
        }
        let query = transcriptSearchText
        let options = transcriptSearchOptions
        let filter = transcriptFilterState
        let sort = transcriptSortDescriptor
        let selectedRange = rangeEnd > rangeStart ? TranscriptTimeRange(start: rangeStart, end: rangeEnd) : nil
        transcriptQueryTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { () -> (TranscriptQueryEvaluation, TranscriptQueryError?) in
                do {
                    return (
                        try TranscriptQueryEngine.evaluate(
                            document: document, query: query, options: options,
                            filter: filter, sort: sort, selectedRange: selectedRange
                        ), nil
                    )
                } catch let error as TranscriptQueryError {
                    let fallback = try! TranscriptQueryEngine.evaluate(
                        document: document, query: "", options: options,
                        filter: filter, sort: sort, selectedRange: selectedRange
                    )
                    return (fallback, error)
                } catch {
                    let fallback = try! TranscriptQueryEngine.evaluate(
                        document: document, query: "", options: options,
                        filter: filter, sort: sort, selectedRange: selectedRange
                    )
                    return (fallback, .incompleteOperator)
                }
            }.value
            guard !Task.isCancelled, let self, transcriptQueryGeneration == generation else { return }
            let (evaluation, queryError) = result
            if queryError == nil {
                let previousMatch = activeTranscriptMatch
                visibleTranscriptSegments = evaluation.visibleSegments
                transcriptMatches = evaluation.matches
                transcriptQueryError = nil
                if let previousMatch, let index = evaluation.matches.firstIndex(of: previousMatch) {
                    activeTranscriptMatchIndex = index
                } else {
                    activeTranscriptMatchIndex = evaluation.matches.isEmpty ? nil : 0
                }
                let visibleIDs = Set(evaluation.visibleSegments.map(\.id))
                let retainedSelection = selectedSegmentIDs.intersection(visibleIDs)
                if retainedSelection != selectedSegmentIDs { selectedSegmentIDs = retainedSelection }
            } else {
                visibleTranscriptSegments = evaluation.visibleSegments
                transcriptMatches = []
                activeTranscriptMatchIndex = nil
                transcriptQueryError = queryError?.localizedDescription
            }
            transcriptQueryTask = nil
        }
    }

    func updateSegment(id: UUID, text: String) {
        guard var document = currentDocument, let index = document.segments.firstIndex(where: { $0.id == id }) else { return }
        let before = document
        guard document.segments[index].editedText != text else { return }
        document.segments[index].editedText = text
        document.updatedAt = Date()
        currentDocument = document
        transcript = Transcript(rawText: document.segments.map(\.rawText).joined(separator: "\n"), editedText: document.activeText, detectedLanguage: document.detectedLanguage)
        scheduleProjectAutosave()
        pendingEditSave?.cancel()
        pendingEditSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, let latest = self.currentDocument else { return }
            do { try self.transcriptStore?.save(latest); self.refreshLibrary() }
            catch { self.show(error) }
        }
        registerDocumentChange(name: "Edit Transcript", before: before, after: document, coalescingKey: "segment-text-\(id.uuidString)")
    }

    func endUndoCoalescing() { activeUndoHistory.breakCoalescing(); objectWillChange.send() }

    func deleteSelectedSegments() { mutateDocument("Delete Segments") { TranscriptEditing.delete(selectedSegmentIDs, in: &$0) } }
    func restoreSelectedSegments() { mutateDocument("Restore Segments") { TranscriptEditing.restore(selectedSegmentIDs, in: &$0) } }
    func mergeSelectedSegments() { do { try mutateDocumentThrowing("Merge Segments") { try TranscriptEditing.merge(selectedSegmentIDs, in: &$0) } } catch { show(error) } }
    func splitSelectedSegment() {
        guard selectedSegmentIDs.count == 1, let id = selectedSegmentIDs.first,
              let segment = currentDocument?.segments.first(where: { $0.id == id }) else { return }
        do { try mutateDocumentThrowing("Split Segment") { try TranscriptEditing.split(segmentID: id, at: (segment.start + segment.end) / 2, in: &$0) }; selectedSegmentIDs = [] }
        catch { show(error) }
    }

    func addSpeaker() {
        mutateDocument("Add Speaker") { document in
            document.speakers.append(TranscriptSpeaker(name: "Speaker \(document.speakers.count + 1)", colorIndex: document.speakers.count))
        }
    }

    func renameSpeaker(_ id: UUID, name: String) {
        mutateDocument("Rename Speaker", coalescingKey: "speaker-name-\(id.uuidString)") { document in
            if let index = document.speakers.firstIndex(where: { $0.id == id }) { document.speakers[index].name = name }
        }
    }

    func mergeSpeaker(_ sourceID: UUID, into destinationID: UUID) {
        guard sourceID != destinationID else { return }
        mutateDocument("Merge Speakers") { document in
            for index in document.segments.indices where document.segments[index].speakerID == sourceID { document.segments[index].speakerID = destinationID }
            document.speakers.removeAll { $0.id == sourceID }
        }
    }

    func assignSpeaker(_ id: UUID?) { mutateDocument("Assign Speaker") { TranscriptEditing.assignSpeaker(id, to: selectedSegmentIDs, in: &$0) } }

    func toggleFavorite(_ id: UUID) {
        mutateDocument("Toggle Segment Favorite") { document in
            guard let index = document.segments.firstIndex(where: { $0.id == id }) else { return }
            document.segments[index].isFavorite.toggle()
        }
    }

    func setFillersHidden(_ hidden: Bool) {
        hideFillers = hidden
        mutateDocument(hidden ? "Hide Filler Words" : "Show Filler Words") { document in
            for index in document.segments.indices { document.segments[index].fillersHidden = hidden }
        }
    }

    func applyPreset(_ preset: DecodingPreset) {
        let old = decodingOptions
        decodingPreset = preset
        decodingOptions = preset.options
        registerSettingChange(name: "Change Decoding Preset", oldValue: old, newValue: preset.options) { model, options in
            model.decodingOptions = options
            model.decodingPreset = DecodingPreset.allCases.first(where: { $0.options == options }) ?? model.decodingPreset
        }
    }

    func copyDocumentForLMStudio() {
        guard let document = currentDocument else { copyTranscript(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TranscriptFormatting.renderedSegments(document, compact: compactMode), forType: .string)
        statusMessage = "Copied the structured transcript for LM Studio."
    }

    func copySelectedSegments() {
        guard let document = currentDocument else { return }
        let selected = document.segments.filter { selectedSegmentIDs.contains($0.id) && !$0.isDeleted }
        guard !selected.isEmpty else { return }
        var excerpt = document
        excerpt.segments = selected
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(TranscriptFormatting.renderedSegments(excerpt, compact: compactMode), forType: .string)
        statusMessage = "Copied \(selected.count) selected segment\(selected.count == 1 ? "" : "s")."
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.title = "Open WhisperBridge Project"
        panel.prompt = "Open Project"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.whisperBridgeProject]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openProject(url)
    }

    func openProject(_ url: URL) {
        guard !isBusy, let transcriptStore else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectOpen)
        isProjectSaving = true
        Task { [weak self] in
            guard let self else { if scoped { url.stopAccessingSecurityScopedResource() }; return }
            do {
                let snapshot = try await Task.detached(priority: .utility) {
                    try WhisperBridgeProjectStore.open(from: url, into: transcriptStore)
                }.value
                releaseProjectScope()
                projectScopedURL = url
                hasProjectScopedAccess = scoped
                applyProject(snapshot)
                currentProjectURL = url
                isProjectDirty = false
                isProjectSaving = false
                captureLibrarySessionSnapshot()
                statusMessage = "Opened \(url.lastPathComponent)."
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectOpen, outcome: .succeeded)
                refreshLibrary()
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                isProjectSaving = false
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectOpen, outcome: .failed, error: .storageFailed)
                show(error)
            }
        }
    }

    func saveProject() {
        guard currentDocument != nil else { return }
        guard currentProjectURL != nil else { saveProjectAs(); return }
        scheduleProjectAutosave(immediate: true)
    }

    func saveProjectAs() {
        guard let document = currentDocument else { return }
        let panel = NSSavePanel()
        panel.title = "Save WhisperBridge Project"
        panel.prompt = "Save Project"
        panel.nameFieldStringValue = "\(document.title).whisperbridge"
        panel.allowedContentTypes = [.whisperBridgeProject]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let scoped = destination.startAccessingSecurityScopedResource()
        let workspace = projectWorkspaceState()
        let mediaURLs: [UUID: URL]
        do {
            mediaURLs = try projectMediaURLs(for: document)
        } catch { show(error); return }
        let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectSave)
        isProjectSaving = true
        projectRevision += 1
        let revision = projectRevision
        Task { [weak self] in
            guard let self else { if scoped { destination.stopAccessingSecurityScopedResource() }; return }
            do {
                try await Task.detached(priority: .utility) {
                    try WhisperBridgeProjectStore.create(document: document, workspace: workspace, mediaURLs: mediaURLs, at: destination)
                }.value
                releaseProjectScope()
                projectScopedURL = destination
                hasProjectScopedAccess = scoped
                currentProjectURL = destination
                let changedDuringSave = currentDocument != document || projectWorkspaceState() != workspace
                if revision == projectRevision { isProjectDirty = changedDuringSave }
                isProjectSaving = false
                statusMessage = "Saved \(destination.lastPathComponent)."
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .succeeded)
                if changedDuringSave { scheduleProjectAutosave() }
            } catch {
                if scoped { destination.stopAccessingSecurityScopedResource() }
                isProjectSaving = false
                isProjectDirty = true
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .failed, error: .storageFailed)
                show(error)
            }
        }
    }

    func exportDocument() {
        guard let document = currentDocument else { saveTranscript(); return }
        let panel = NSSavePanel()
        panel.title = "Export transcript"
        panel.nameFieldStringValue = "\(document.title).md"
        panel.allowedContentTypes = [.plainText, .json, .commaSeparatedText, UTType(filenameExtension: "md")!, UTType(filenameExtension: "html")!, UTType(filenameExtension: "xlsx")!, UTType(filenameExtension: "docx")!, UTType.pdf, UTType(filenameExtension: "srt")!, UTType(filenameExtension: "vtt")!, UTType(filenameExtension: "tst")!]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let diagnosticID = beginDiagnostic(.transcriptExport, stage: .transcriptExport)
        do {
            let audioURL = try document.audioAssetID.flatMap { try transcriptStore?.audioURL(assetID: $0) }
            let ext = url.pathExtension.lowercased()
            if ext == "tst" { try TSTArchiveService.exportProject(document, audioURL: audioURL, to: url) }
            else if let format = RichTranscriptExportFormat(rawValue: ext.isEmpty ? "txt" : ext) { try RichTranscriptExporter.write(document, format: format, to: url) }
            else { throw AppFailure.saveFailed("The selected export format is unsupported.") }
            statusMessage = "Exported \(url.lastPathComponent)."
            finishDiagnostic(diagnosticID, component: .transcriptExport, stage: .transcriptExport, outcome: .succeeded)
        } catch {
            finishDiagnostic(diagnosticID, component: .transcriptExport, stage: .transcriptExport, outcome: .failed, error: diagnosticError(error))
            show(error)
        }
    }

    func exportDiagnostics() {
        guard let store = diagnostics as? DiagnosticStore else {
            show(AppFailure.saveFailed("Local diagnostics are unavailable."))
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export diagnostics"
        panel.nameFieldStringValue = DiagnosticExport.suggestedFilename()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let isSecurityScoped = destination.startAccessingSecurityScopedResource()
        let diagnosticID = beginDiagnostic(.diagnosticsExport, stage: .diagnosticsExport)
        Task { [weak self] in
            defer {
                if isSecurityScoped { destination.stopAccessingSecurityScopedResource() }
            }
            guard let self else { return }
            do {
                _ = try await store.export(to: destination)
                finishDiagnostic(diagnosticID, component: .diagnosticsExport, stage: .diagnosticsExport, outcome: .succeeded)
                statusMessage = "Exported local diagnostics."
            } catch {
                finishDiagnostic(diagnosticID, component: .diagnosticsExport, stage: .diagnosticsExport, outcome: .failed, error: .exportFailed)
                show(AppFailure.saveFailed("The diagnostic export could not be written."))
            }
        }
    }

    private var libraryScope: LibraryScope {
        libraryView == .trash ? .trash : .active
    }

    private var effectiveLibrarySelection: Set<UUID> {
        if !selectedLibraryIDs.isEmpty { return selectedLibraryIDs }
        return currentDocument.map { [$0.id] } ?? []
    }

    private func refreshLibrary() {
        let query = LibraryQuery(
            scope: libraryScope,
            searchText: libraryFilterText,
            favoritesOnly: libraryView == .favorites,
            sort: librarySort
        )
        do {
            library = try transcriptStore?.list(query) ?? []
            let visible = Set(library.map(\.id))
            selectedLibraryIDs.formIntersection(visible)
        } catch { show(error) }
    }

    private func scheduleLibraryRefresh() {
        libraryRefreshTask?.cancel()
        libraryRefreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            self?.refreshLibrary()
        }
    }

    private func performLibraryMutation(
        status: String,
        operation: @escaping @Sendable (TranscriptStore) throws -> Void,
        onSuccess: @escaping @MainActor () -> Void = {}
    ) {
        guard let store = transcriptStore, !isLibraryOperationInProgress else { return }
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) { try operation(store) }.value
                guard let self else { return }
                isLibraryOperationInProgress = false
                libraryOperationProgress = 1
                selectedLibraryIDs = []
                statusMessage = status
                refreshLibrary()
                onSuccess()
            } catch is CancellationError {
                self?.isLibraryOperationInProgress = false
                self?.statusMessage = "Library operation cancelled."
            } catch {
                self?.isLibraryOperationInProgress = false
                self?.show(error)
            }
        }
    }

    private func registerLibraryChange(
        name: String,
        cost: Int = 256,
        undo: @escaping @Sendable (TranscriptStore) throws -> Void,
        redo: @escaping @Sendable (TranscriptStore) throws -> Void
    ) {
        guard !suppressUndoRegistration, let store = transcriptStore else { return }
        activateUndoContext(.library)
        libraryUndoHistory.register(.init(
            name: name,
            cost: cost,
            coalescingKey: nil,
            undo: { @MainActor [weak self] in
                try await Task.detached(priority: .userInitiated) { try undo(store) }.value
                self?.refreshLibrary()
            },
            redo: { @MainActor [weak self] in
                try await Task.detached(priority: .userInitiated) { try redo(store) }.value
                self?.refreshLibrary()
            }
        ))
        refreshUndoPresentation()
    }

    private func registerCreatedLibraryEntries(_ ids: [UUID], name: String) {
        guard !ids.isEmpty else { return }
        registerLibraryChange(name: name, cost: ids.count * 64, undo: { store in
            for id in ids { try store.moveToTrash(id: id) }
        }, redo: { store in
            for id in ids { try store.restore(id: id) }
        })
    }

    func cancelLibraryOperation() {
        libraryOperationTask?.cancel()
        libraryOperationTask = nil
        isLibraryOperationInProgress = false
    }

    func exportLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty, let store = transcriptStore else { return }
        let displayNames = Dictionary(uniqueKeysWithValues: library.filter { ids.contains($0.id) }.map { ($0.id, $0.title) })
        let panel = NSOpenPanel()
        panel.title = "Export Library Entries"
        panel.prompt = "Export"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        let formatPicker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26))
        let formats = RichTranscriptExportFormat.allCases
        formatPicker.addItems(withTitles: formats.map { $0.rawValue.uppercased() })
        panel.accessoryView = formatPicker
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let format = formats[formatPicker.indexOfSelectedItem]
        let scoped = directory.startAccessingSecurityScopedResource()
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
            var failures: [String] = []
            for (index, id) in ids.enumerated() {
                guard !Task.isCancelled else { break }
                do {
                    try await Task.detached(priority: .utility) {
                        guard let document = try store.load(id: id) else { return }
                        let destination = Self.availableExportURL(
                            in: directory,
                            name: displayNames[id] ?? document.title,
                            extension: format.rawValue
                        )
                        if format == .tst {
                            let audioURL = try document.audioAssetID.flatMap { try store.audioURL(assetID: $0) }
                            try TSTArchiveService.exportProject(document, audioURL: audioURL, to: destination)
                        } else {
                            try RichTranscriptExporter.write(document, format: format, to: destination)
                        }
                    }.value
                } catch { failures.append(id.uuidString) }
                self?.libraryOperationProgress = Double(index + 1) / Double(ids.count)
            }
            guard let self else { return }
            isLibraryOperationInProgress = false
            libraryOperationTask = nil
            if Task.isCancelled {
                statusMessage = "Library export cancelled."
            } else if failures.isEmpty {
                statusMessage = "Exported \(ids.count) Library \(ids.count == 1 ? "entry" : "entries")."
            } else {
                show(AppFailure.saveFailed("Exported \(ids.count - failures.count) entries; \(failures.count) failed."))
            }
        }
    }

    nonisolated private static func availableExportURL(in directory: URL, name: String, extension ext: String) -> URL {
        let forbidden = CharacterSet(charactersIn: "/:")
        let safeName = name.components(separatedBy: forbidden).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        let base = safeName.isEmpty ? "Transcript" : safeName
        var candidate = directory.appending(path: "\(base).\(ext)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appending(path: "\(base) \(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    private func persist(_ document: TranscriptDocument) {
        pendingEditSave?.cancel()
        pendingEditSave = nil
        currentDocument = document
        audioTimeline = document.audioTimeline
        transcript = Transcript(rawText: document.segments.map(\.rawText).joined(separator: "\n"), editedText: document.activeText, detectedLanguage: document.detectedLanguage)
        do { try transcriptStore?.save(document); refreshLibrary() } catch { show(error) }
        scheduleProjectAutosave()
    }

    private func registerDocumentChange(
        name: String,
        before: TranscriptDocument,
        after: TranscriptDocument,
        coalescingKey: String? = nil
    ) {
        guard !suppressUndoRegistration, let patch = DocumentPatch(before: before, after: after) else { return }
        activateUndoContext(.document)
        let history = documentHistory(for: patch.documentID)
        history.register(.init(
            name: name,
            cost: patch.estimatedCost,
            coalescingKey: coalescingKey,
            undo: { @MainActor [weak self] in try self?.applyDocumentPatch(patch, useBefore: true) },
            redo: { @MainActor [weak self] in try self?.applyDocumentPatch(patch, useBefore: false) }
        ))
        refreshUndoPresentation()
    }

    private func applyDocumentPatch(_ patch: DocumentPatch, useBefore: Bool) throws {
        guard var document = currentDocument, document.id == patch.documentID else {
            throw TranscriptCoreError.invalidSetting("Open the transcript associated with this undo history before applying it.")
        }
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = false }
        if useBefore { patch.applyingBefore(to: &document) }
        else { patch.applyingAfter(to: &document) }
        persist(document)
    }

    private func mutateDocument(
        _ name: String,
        coalescingKey: String? = nil,
        operation: (inout TranscriptDocument) -> Void
    ) {
        guard var document = currentDocument else { return }
        let before = document
        operation(&document)
        document.updatedAt = Date()
        guard document != before else { return }
        persist(document)
        registerDocumentChange(name: name, before: before, after: document, coalescingKey: coalescingKey)
    }

    private func mutateDocumentThrowing(
        _ name: String,
        operation: (inout TranscriptDocument) throws -> Void
    ) throws {
        guard var document = currentDocument else { return }
        let before = document
        try operation(&document)
        document.updatedAt = Date()
        guard document != before else { return }
        persist(document)
        registerDocumentChange(name: name, before: before, after: document)
    }

    private func projectWorkspaceState() -> ProjectWorkspaceState {
        ProjectWorkspaceState(
            playbackTime: min(max(0, playbackTime), currentDocument?.duration ?? 0),
            playbackSpeed: playbackSpeed,
            rangeStart: rangeStart,
            rangeEnd: rangeEnd,
            selectedSegmentIDs: selectedSegmentIDs,
            compactMode: compactMode,
            hideFillers: hideFillers,
            selectedModelID: selectedModelID,
            languageCode: language.rawValue,
            diarizationEnabled: diarizationEnabled,
            searchOptions: transcriptSearchOptions,
            filterState: transcriptFilterState,
            sortDescriptor: transcriptSortDescriptor,
            selectedAudioTrackID: selectedAudioTrackID,
            selectedAudioClipID: selectedAudioClipID,
            timelineZoom: timelineZoom
        )
    }

    private func projectMediaURLs(for document: TranscriptDocument) throws -> [UUID: URL] {
        guard let timeline = document.audioTimeline ?? audioTimeline else {
            if let assetID = document.audioAssetID, let url = try transcriptStore?.audioURL(assetID: assetID) {
                return [UUID(): url]
            }
            return [:]
        }
        var result: [UUID: URL] = [:]
        for source in timeline.sources {
            if let assetID = source.assetID, let url = try transcriptStore?.audioURL(assetID: assetID) { result[source.id] = url }
            else if timeline.sources.count == 1, let selection { result[source.id] = selection.url }
            else { throw AudioStudioError.missingSource(source.id) }
        }
        return result
    }

    private func commitTimeline(_ timeline: AudioTimeline, name: String) throws {
        let timeline = try timeline.validated()
        let previous = audioTimeline
        audioTimeline = timeline
        if var document = currentDocument {
            let before = document
            document.audioTimeline = timeline; document.duration = timeline.duration; document.updatedAt = Date()
            persist(document); registerDocumentChange(name: name, before: before, after: document)
        } else {
            registerSettingChange(name: name, oldValue: previous, newValue: Optional(timeline)) { model, value in
                model.audioTimeline = value
            }
        }
        rangeEnd = min(max(rangeEnd, timeline.duration), AudioTimeline.maximumDuration)
        resetPlayer(); scheduleProjectAutosave()
    }

    private func mutateTrack(_ id: UUID, name: String, operation: (inout AudioTrack) -> Void) {
        guard var timeline = audioTimeline, let index = timeline.tracks.firstIndex(where: { $0.id == id }) else { return }
        operation(&timeline.tracks[index])
        do { try commitTimeline(timeline, name: name) } catch { show(error) }
    }

    private func mutateSelectedClip(name: String, invalidatesTranscript: Bool = false,
                                    operation: (inout AudioClip) -> Void) {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }),
              let clipIndex = timeline.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { return }
        operation(&timeline.tracks[trackIndex].clips[clipIndex])
        do {
            try commitTimeline(timeline, name: name)
            if invalidatesTranscript, var document = currentDocument {
                document = AudioTranscriptSynchronizer.markingStale(in: document, clipID: clipID)
                document.audioTimeline = timeline; persist(document)
            }
        } catch { show(error) }
    }

    func exportAudioMix() {
        guard let timeline = audioTimeline, timeline.duration > 0 else { return }
        let panel = NSSavePanel(); panel.title = "Export Audio Mix"; panel.prompt = "Export"
        let ext = audioExportSettings.container.rawValue
        panel.nameFieldStringValue = "\(currentDocument?.title ?? "Audio Mix").\(ext)"
        panel.allowedContentTypes = [UTType(filenameExtension: ext)!]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            let urls = try timelineSourceURLs(timeline)
            isAudioRendering = true; audioRenderProgress = 0; statusMessage = "Rendering audio mix."
            workTask = Task { [weak self] in
                guard let self else { return }
                do {
                    try await studioRenderer.render(timeline: timeline, sourceURLs: urls, settings: audioExportSettings, range: nil, destination: destination) { value in
                        Task { @MainActor [weak self] in self?.audioRenderProgress = value; self?.progress = value }
                    }
                    isAudioRendering = false; audioRenderProgress = 1; workTask = nil
                    statusMessage = "Exported \(destination.lastPathComponent)."
                } catch is CancellationError {
                    isAudioRendering = false; workTask = nil; statusMessage = "Audio export cancelled."
                } catch { isAudioRendering = false; workTask = nil; show(error) }
            }
        } catch { show(error) }
    }

    func setAudioExportContainer(_ container: AudioExportContainer) {
        audioExportSettings.container = container
        if container == .m4a { audioExportSettings.pcmDepth = .int16 }
        else if audioExportSettings.pcmDepth == .float32 && container == .aiff { audioExportSettings.pcmDepth = .int24 }
    }

    func exportAudioStems() {
        guard let timeline = audioTimeline, timeline.duration > 0 else { return }
        let panel = NSOpenPanel(); panel.title = "Choose a Folder for Audio Stems"; panel.prompt = "Export Stems"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false; panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        do {
            let urls = try timelineSourceURLs(timeline); let settings = audioExportSettings
            isAudioRendering = true; audioRenderProgress = 0
            workTask = Task { [weak self] in
                guard let self else { return }
                do {
                    for (offset, track) in timeline.tracks.enumerated() {
                        try Task.checkCancellation()
                        var stem = timeline
                        for index in stem.tracks.indices { stem.tracks[index].isMuted = stem.tracks[index].id != track.id; stem.tracks[index].isSoloed = false }
                        let safe = track.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                        let destination = Self.availableExportURL(in: directory, name: safe, extension: settings.container.rawValue)
                        try await studioRenderer.render(timeline: stem, sourceURLs: urls, settings: settings, range: nil, destination: destination) { value in
                            Task { @MainActor [weak self] in self?.audioRenderProgress = (Double(offset) + value) / Double(max(timeline.tracks.count, 1)) }
                        }
                    }
                    isAudioRendering = false; audioRenderProgress = 1; workTask = nil; statusMessage = "Exported \(timeline.tracks.count) stems."
                } catch is CancellationError { isAudioRendering = false; workTask = nil; statusMessage = "Stem export cancelled." }
                catch { isAudioRendering = false; workTask = nil; show(error) }
            }
        } catch { show(error) }
    }

    private func captureLibrarySessionSnapshot() {
        guard let document = currentDocument else { return }
        let summary = library.first(where: { $0.id == document.id })
        librarySessionSnapshot = LibrarySessionSnapshot(
            document: document,
            workspace: projectWorkspaceState(),
            projectURL: currentProjectURL,
            libraryName: summary?.title ?? document.title,
            isFavorite: summary?.isFavorite ?? false
        )
    }

    private var librarySessionHasChanges: Bool {
        guard let snapshot = librarySessionSnapshot, let document = currentDocument else { return false }
        let summary = library.first(where: { $0.id == snapshot.document.id })
        let metadataChanged = summary.map { $0.title != snapshot.libraryName || $0.isFavorite != snapshot.isFavorite } ?? false
        return document != snapshot.document || projectWorkspaceState() != snapshot.workspace || isProjectDirty || metadataChanged
    }

    private func requestCloseCurrentEntry(afterClose: (() -> Void)? = nil) {
        guard currentDocument != nil else { afterClose?(); return }
        let alert = NSAlert()
        alert.messageText = "Close Library entry?"
        if librarySessionHasChanges {
            alert.informativeText = "Save your changes, revert to the state from when this entry was opened, or keep working."
            alert.addButton(withTitle: "Save & Close")
            alert.addButton(withTitle: "Revert & Close")
            alert.addButton(withTitle: "Cancel")
            switch alert.runModal() {
            case .alertFirstButtonReturn: saveAndCloseCurrentEntry(afterClose: afterClose)
            case .alertSecondButtonReturn: revertAndCloseCurrentEntry(afterClose: afterClose)
            default: break
            }
        } else {
            alert.informativeText = "The transcript will remain in your Library."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() == .alertFirstButtonReturn {
                clearCurrentEntry()
                afterClose?()
            }
        }
    }

    private func saveAndCloseCurrentEntry(afterClose: (() -> Void)?) {
        guard let store = transcriptStore, let document = currentDocument else { return }
        let workspace = projectWorkspaceState()
        let projectURL = currentProjectURL
        isProjectSaving = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try store.save(document)
                    if let projectURL { try WhisperBridgeProjectStore.update(document: document, workspace: workspace, at: projectURL) }
                }.value
                guard let self else { return }
                isProjectSaving = false
                clearCurrentEntry()
                refreshLibrary()
                afterClose?()
            } catch {
                self?.isProjectSaving = false
                self?.show(error)
            }
        }
    }

    private func revertAndCloseCurrentEntry(afterClose: (() -> Void)?) {
        guard let store = transcriptStore, let snapshot = librarySessionSnapshot else { return }
        isProjectSaving = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try store.save(snapshot.document)
                    try store.rename(id: snapshot.document.id, to: snapshot.libraryName)
                    try store.setFavorite(snapshot.isFavorite, for: snapshot.document.id)
                    if let projectURL = snapshot.projectURL {
                        try WhisperBridgeProjectStore.update(document: snapshot.document, workspace: snapshot.workspace, at: projectURL)
                    }
                }.value
                guard let self else { return }
                isProjectSaving = false
                clearCurrentEntry()
                refreshLibrary()
                afterClose?()
            } catch {
                self?.isProjectSaving = false
                self?.show(error)
            }
        }
    }

    private func clearCurrentEntry() {
        pendingEditSave?.cancel()
        pendingProjectSave?.cancel()
        resetPlayer()
        releaseCurrentScope()
        releaseProjectScope()
        selection = nil
        audioTimeline = nil
        selectedAudioTrackID = nil
        selectedAudioClipID = nil
        transcript = nil
        currentDocument = nil
        currentProjectURL = nil
        isProjectDirty = false
        selectedSegmentIDs = []
        selectedLibraryIDs = []
        waveformSamples = []
        playbackTime = 0
        rangeStart = 0
        rangeEnd = 0
        librarySessionSnapshot = nil
        phase = isModelInstalled ? .ready : .needsModel
        statusMessage = "Library entry closed."
    }

    private func applyProject(_ snapshot: WhisperBridgeProjectSnapshot) {
        resetPlayer()
        let document = snapshot.document
        currentDocument = document
        audioTimeline = document.audioTimeline
        selectedAudioTrackID = document.audioTimeline?.tracks.first?.id
        selectedAudioClipID = document.audioTimeline?.tracks.first?.clips.first?.id
        transcript = Transcript(rawText: document.segments.map(\.rawText).joined(separator: "\n"), editedText: document.activeText, detectedLanguage: document.detectedLanguage)
        let primaryAssetID = document.audioTimeline?.sources.first?.assetID ?? document.audioAssetID
        selection = primaryAssetID.flatMap { try? transcriptStore?.audioURL(assetID: $0) }.flatMap { $0 }.flatMap { url in
            try? AudioSelection(url: url, displayName: document.sourceFilename, byteCount: Int64(url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0), duration: document.duration)
        }
        if let selection { loadWaveform(for: selection) } else { waveformSamples = [] }
        let workspace = snapshot.workspace
        playbackSpeed = workspace.playbackSpeed
        playbackTime = workspace.playbackTime
        rangeStart = workspace.rangeStart
        rangeEnd = workspace.rangeEnd
        selectedSegmentIDs = workspace.selectedSegmentIDs
        compactMode = workspace.compactMode
        hideFillers = workspace.hideFillers
        transcriptSearchOptions = workspace.searchOptions
        transcriptFilterState = workspace.filterState
        transcriptSortDescriptor = workspace.sortDescriptor
        selectedAudioTrackID = workspace.selectedAudioTrackID ?? document.audioTimeline?.tracks.first?.id
        selectedAudioClipID = workspace.selectedAudioClipID ?? document.audioTimeline?.tracks.first?.clips.first?.id
        timelineZoom = workspace.timelineZoom
        if ModelCatalog.model(id: workspace.selectedModelID)?.available == true { selectedModelID = workspace.selectedModelID }
        language = LanguageOption(rawValue: workspace.languageCode) ?? .auto
        diarizationEnabled = workspace.diarizationEnabled
        timestampGranularity = document.timestampGranularity
        decodingOptions = document.decodingOptions
        phase = .review
        scheduleTranscriptQueryUpdate(immediate: true)
    }

    private func scheduleProjectAutosave(immediate: Bool = false) {
        guard let url = currentProjectURL, let document = currentDocument else { return }
        isProjectDirty = true
        projectRevision += 1
        let revision = projectRevision
        let workspace = projectWorkspaceState()
        pendingProjectSave?.cancel()
        pendingProjectSave = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled, let self else { return }
            isProjectSaving = true
            let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectSave)
            do {
                try await projectWriter.update(document: document, workspace: workspace, url: url)
                if revision == projectRevision { isProjectDirty = false }
                isProjectSaving = false
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .succeeded)
            } catch {
                isProjectSaving = false
                isProjectDirty = true
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .failed, error: .storageFailed)
                errorMessage = "The project could not be autosaved. Your transcript remains in the local library."
            }
        }
    }

    func cancelWork() {
        transcriptionCancellation?.cancel()
        workTask?.cancel()
        if let diagnosticID = activeTranscriptionOperationID {
            finishDiagnostic(diagnosticID, component: .transcription, stage: .transcription, outcome: .cancelled)
            activeTranscriptionOperationID = nil
        }
        statusMessage = "Cancelling…"
    }

    func closeWorkspace() {
        transcriptionCancellation?.cancel()
        workTask?.cancel()
        batchTask?.cancel()
        batchCancellation?.cancel()
        waveformTask?.cancel()
        pendingEditSave?.cancel()
        pendingProjectSave?.cancel()
        persistBatchQueue()
        resetPlayer()
        releaseCurrentScope()
        releaseProjectScope()
    }

    func playPause() {
        if let timeline = audioTimeline {
            if isStudioPlaying {
                studioPlayback.stop(); isStudioPlaying = false
                statusMessage = "Audio paused."; scheduleProjectAutosave(immediate: true)
                return
            }
            do {
                let urls = try timelineSourceURLs(timeline)
                try studioPlayback.play(timeline: timeline, sourceURLs: urls, from: playbackTime) { [weak self] time in
                    self?.playbackTime = time
                } onMeter: { [weak self] meter in
                    self?.masterMeter = meter
                }
                isStudioPlaying = true; statusMessage = "Playing the multitrack mix."
            } catch { show(error) }
            return
        }
        guard let url = selection?.url else { return }
        preparePlayer(url)
        if player?.rate == 0 { player?.playImmediately(atRate: Float(playbackSpeed)); statusMessage = "Playing audio." }
        else { player?.pause(); statusMessage = "Audio paused."; scheduleProjectAutosave(immediate: true) }
    }

    func seek(to seconds: Double) {
        if let timeline = audioTimeline {
            let wasPlaying = isStudioPlaying
            studioPlayback.stop(); isStudioPlaying = false
            playbackTime = max(0, min(seconds, timeline.duration))
            if wasPlaying { playPause() }
            scheduleProjectAutosave()
            return
        }
        guard let url = selection?.url else { return }
        preparePlayer(url)
        let value = max(0, min(seconds, selection?.duration ?? seconds))
        player?.seek(to: CMTime(seconds: value, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        playbackTime = value
        scheduleProjectAutosave()
    }

    private func preparePlayer(_ url: URL) {
        guard player == nil else { return }
        let newPlayer = AVPlayer(url: url)
        player = newPlayer
        playerObserver = newPlayer.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                self.playbackTime = time.seconds.isFinite ? time.seconds : 0
                if Date().timeIntervalSince(self.lastPlaybackProjectCheckpoint) >= 5 {
                    self.lastPlaybackProjectCheckpoint = Date()
                    self.scheduleProjectAutosave()
                }
            }
        }
    }

    private func timelineSourceURLs(_ timeline: AudioTimeline) throws -> [UUID: URL] {
        var result: [UUID: URL] = [:]
        for source in timeline.sources {
            if let assetID = source.assetID, let url = try transcriptStore?.audioURL(assetID: assetID) { result[source.id] = url }
            else if timeline.sources.count == 1, let selection { result[source.id] = selection.url }
            else { throw AudioStudioError.missingSource(source.id) }
        }
        return result
    }

    private func loadWaveform(for selection: AudioSelection) {
        waveformTask?.cancel()
        waveformSamples = []
        waveformTask = Task { [weak self] in
            guard let self else { return }
            let assetKey = audioTimeline?.sources.first(where: { $0.displayName == selection.displayName })?.assetID ?? selection.url.path
            let key = WaveformTileCache.Key(assetID: assetKey, startBin: 0, binCount: 384, resolution: 1)
            if let cached = await waveformTileCache.value(for: key) {
                guard !Task.isCancelled, self.selection?.url == selection.url else { return }
                waveformSamples = cached; waveformTask = nil; return
            }
            let samples = try? await decoder.waveform(selection)
            guard !Task.isCancelled, self.selection?.url == selection.url else { return }
            waveformSamples = samples ?? []
            if let samples { await waveformTileCache.insert(samples, for: key) }
            waveformTask = nil
        }
    }

    func resetTranscript() {
        let structuredDirty = currentDocument?.segments.contains { $0.editedText != $0.rawText || $0.isDeleted || $0.fillersHidden } == true
        guard transcript?.isDirty == true || structuredDirty else { return }
        guard confirmDiscard(title: "Reset your edits?", detail: "This restores Whisper’s original transcript.") else { return }
        if currentDocument != nil {
            mutateDocument("Reset Transcript Edits") { document in
                for index in document.segments.indices {
                    document.segments[index].editedText = document.segments[index].rawText
                    document.segments[index].isDeleted = false
                    document.segments[index].fillersHidden = false
                }
            }
            hideFillers = false
        } else if var current = transcript {
            current.editedText = current.rawText
            transcript = current
        }
        statusMessage = "Edits reset to the original transcript."
    }

    func clearTranscript() {
        if transcriptIsDirty, !confirmDiscard(title: "Clear edited transcript?", detail: "Your edits have not been saved.") {
            return
        }
        transcript = nil
        currentDocument = nil
        pendingProjectSave?.cancel()
        releaseProjectScope()
        currentProjectURL = nil
        isProjectDirty = false
        selectedSegmentIDs = []
        progress = 0
        phase = isModelInstalled ? .ready : .needsModel
        statusMessage = selection == nil ? "Choose an audio file." : "Audio ready to transcribe."
    }

    func copyTranscript() {
        guard hasTranscript else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(editedText, forType: .string)
        statusMessage = "Copied. Paste into the LM Studio prompt when you are ready."
    }

    func saveTranscript() {
        guard hasTranscript else { return }
        let panel = NSSavePanel()
        panel.title = "Save transcript"
        panel.nameFieldStringValue = suggestedTranscriptName
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        do {
            try editedText.write(to: destination, atomically: true, encoding: .utf8)
            statusMessage = "Transcript saved to \(destination.lastPathComponent)."
        } catch {
            show(AppFailure.saveFailed(error.localizedDescription))
        }
    }

    func dismissError() {
        clearError()
        phase = transcript != nil ? .review : (isModelInstalled ? .ready : .needsModel)
        statusMessage = selection == nil ? "Choose an audio file." : "Ready to continue."
    }

    private var suggestedTranscriptName: String {
        let base = selection?.url.deletingPathExtension().lastPathComponent ?? "Transcript"
        return base + " transcript.txt"
    }

    @discardableResult
    private func beginDiagnostic(_ component: DiagnosticComponent, stage: DiagnosticStageCode) -> UUID {
        let operationID = UUID()
        diagnosticStarts[operationID] = Date()
        recordDiagnostic(severity: .info, component: component, event: .operationStarted, stage: stage, operationID: operationID)
        return operationID
    }

    private func updateDiagnostic(_ operationID: UUID, component: DiagnosticComponent, stage: DiagnosticStageCode) {
        recordDiagnostic(severity: .info, component: component, event: .stageChanged, stage: stage, operationID: operationID)
    }

    private func finishDiagnostic(
        _ operationID: UUID,
        component: DiagnosticComponent,
        stage: DiagnosticStageCode,
        outcome: DiagnosticOutcome,
        error: DiagnosticErrorCode? = nil
    ) {
        guard let startedAt = diagnosticStarts.removeValue(forKey: operationID) else { return }
        let elapsed = max(0, Date().timeIntervalSince(startedAt))
        let event: DiagnosticEventCode = switch outcome {
        case .succeeded: .operationCompleted
        case .failed: .operationFailed
        case .cancelled: .operationCancelled
        }
        recordDiagnostic(
            severity: outcome == .failed ? .error : .info,
            component: component,
            event: event,
            stage: stage,
            error: error,
            operationID: operationID,
            outcome: outcome,
            duration: .milliseconds(Int64(elapsed * 1_000))
        )
    }

    private func recordDiagnostic(
        severity: DiagnosticSeverity,
        component: DiagnosticComponent,
        event: DiagnosticEventCode,
        stage: DiagnosticStageCode,
        error: DiagnosticErrorCode? = nil,
        operationID: UUID,
        outcome: DiagnosticOutcome? = nil,
        duration: Duration? = nil
    ) {
        guard let value = try? DiagnosticEvent(
            severity: severity,
            component: component,
            event: event,
            stage: stage,
            error: error,
            operationID: operationID,
            model: diagnosticModel,
            engine: diagnosticEngine,
            outcome: outcome,
            duration: duration,
            versions: diagnosticVersions
        ) else { return }
        diagnostics.record(value)
    }

    private var diagnosticModel: DiagnosticModelIdentifier? {
        guard let model = selectedModel else { return nil }
        switch model.engine {
        case .moonshine: return .unknown
        case .parakeet: return .parakeet
        case .moss: return .moss
        case .cohere: return .cohere
        case .granite: return .granite
        case .nemotron: return .nemotron
        case .canaryQwen: return .unknown
        case .whisperCpp:
            if model.id.contains("turbo") { return .whisperLargeTurbo }
            if model.id.contains("large") { return .whisperLarge }
            if model.id.contains("medium") { return .whisperMedium }
            if model.id.contains("small") { return .whisperSmall }
            if model.id.contains("tiny") { return .whisperTiny }
            return .whisperBase
        }
    }

    private var diagnosticEngine: DiagnosticEngineIdentifier? {
        guard let engine = selectedModel?.engine else { return nil }
        if engine == .whisperCpp { return .whisperCpp }
        if engine == .nemotron { return .nemotronCpp }
        return .mlx
    }

    private func diagnosticError(_ error: Error) -> DiagnosticErrorCode {
        guard let failure = error as? AppFailure else {
            return error is CancellationError ? .cancelled : .unknown
        }
        switch failure {
        case .unsupportedFormat: return .unsupportedFormat
        case .fileTooLarge, .audioTooLong, .unreadableAudio, .noAudioTrack, .noSpeech: return .invalidInput
        case .decodeFailed: return .decodeFailed
        case .modelDownloadFailed: return .downloadFailed
        case .modelInvalid: return .modelInvalid
        case .modelUnavailable, .modelUnsupported: return .modelMissing
        case .transcriptionFailed: return .inferenceFailed
        case .saveFailed: return .exportFailed
        }
    }

    private func show(_ error: Error) {
        errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        phase = .failed
        progress = 0
        statusMessage = "The current step could not be completed."
    }

    private func clearError() { errorMessage = nil }

    private func releaseCurrentScope() {
        if hasScopedAccess { scopedURL?.stopAccessingSecurityScopedResource() }
        scopedURL = nil
        hasScopedAccess = false
    }

    private func releaseProjectScope() {
        if hasProjectScopedAccess { projectScopedURL?.stopAccessingSecurityScopedResource() }
        projectScopedURL = nil
        hasProjectScopedAccess = false
    }

    private func resetPlayer() {
        studioPlayback.stop()
        isStudioPlaying = false
        masterMeter = .silent
        if let playerObserver { player?.removeTimeObserver(playerObserver) }
        playerObserver = nil
        player?.pause()
        player = nil
        playbackTime = 0
    }

    private func confirmDiscard(title: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
