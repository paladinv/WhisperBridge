import AppKit
import AVFoundation
import Combine
import Darwin
import Foundation
import UniformTypeIdentifiers
import WhisperBridgeCore

extension UTType {
    static let whisperBridgeProject = UTType(exportedAs: "com.paladinv.whisperbridge.project", conformingTo: .data)
}

private final class ProjectSaveOptionsAccessory: NSView {
    let storagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let encryptCheckbox = NSButton(checkboxWithTitle: "Encrypt project with a passphrase", target: nil, action: nil)
    let passphraseField = NSSecureTextField(frame: .zero)
    let confirmationField = NSSecureTextField(frame: .zero)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        storagePopup.addItems(withTitles: ["Embed audio in project", "Link to original audio files", "Transcript and edits only"])
        storagePopup.selectItem(at: 0)
        storagePopup.setAccessibilityIdentifier("ProjectAudioStorageOptions")
        storagePopup.widthAnchor.constraint(equalToConstant: 330).isActive = true
        passphraseField.placeholderString = "At least 8 characters"
        confirmationField.placeholderString = "Confirm passphrase"
        encryptCheckbox.setAccessibilityIdentifier("EncryptProjectCheckbox")
        passphraseField.setAccessibilityIdentifier("ProjectPassphraseField")
        confirmationField.setAccessibilityIdentifier("ProjectPassphraseConfirmationField")
        passphraseField.isEnabled = false
        confirmationField.isEnabled = false
        encryptCheckbox.target = self
        encryptCheckbox.action = #selector(toggleEncryption)
        let label = NSTextField(labelWithString: "Audio storage")
        let stack = NSStackView(views: [label, storagePopup, encryptCheckbox, passphraseField, confirmationField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            passphraseField.widthAnchor.constraint(equalToConstant: 330),
            confirmationField.widthAnchor.constraint(equalToConstant: 330)
        ])
    }

    required init?(coder: NSCoder) { return nil }

    var mediaStorage: ProjectMediaStorage {
        switch storagePopup.indexOfSelectedItem {
        case 1: .linked
        case 2: .transcriptOnly
        default: .embedded
        }
    }

    var passphrase: String? {
        guard encryptCheckbox.state == .on else { return nil }
        return passphraseField.stringValue
    }

    var isPassphraseValid: Bool {
        encryptCheckbox.state == .off ||
            (passphraseField.stringValue.count >= 8 && passphraseField.stringValue == confirmationField.stringValue)
    }

    @objc private func toggleEncryption() {
        passphraseField.isEnabled = encryptCheckbox.state == .on
        confirmationField.isEnabled = encryptCheckbox.state == .on
        if encryptCheckbox.state == .off {
            passphraseField.stringValue = ""
            confirmationField.stringValue = ""
        }
    }
}

private final class LibraryExportAccessory: NSView {
    private let formats: [RichTranscriptExportFormat]
    private let presets: [LibraryExportPreset]
    let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let filenameField = NSTextField(frame: .zero)
    let presetNameField = NSTextField(frame: .zero)
    let includeAudioCheckbox = NSButton(checkboxWithTitle: "Include managed audio in .tst exports", target: nil, action: nil)

    init(formats: [RichTranscriptExportFormat], presets: [LibraryExportPreset]) {
        self.formats = formats
        self.presets = presets
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 152))
        presetPopup.addItem(withTitle: "Custom")
        for preset in presets {
            presetPopup.addItem(withTitle: preset.name)
            presetPopup.lastItem?.representedObject = preset.id.uuidString
        }
        formatPopup.addItems(withTitles: formats.map { $0.rawValue.uppercased() })
        filenameField.placeholderString = "Filename pattern: {name}, {index}, {date}"
        filenameField.stringValue = "{name}"
        presetNameField.placeholderString = "Optional: save current settings as a preset"
        includeAudioCheckbox.state = .off
        presetPopup.target = self
        presetPopup.action = #selector(applyPreset)
        presetPopup.setAccessibilityIdentifier("LibraryExportPresetPicker")
        formatPopup.setAccessibilityIdentifier("LibraryExportFormatPicker")
        filenameField.setAccessibilityIdentifier("LibraryExportFilenamePattern")
        let stack = NSStackView(views: [presetPopup, formatPopup, filenameField, includeAudioCheckbox, presetNameField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            presetPopup.widthAnchor.constraint(equalToConstant: 360), formatPopup.widthAnchor.constraint(equalToConstant: 360),
            filenameField.widthAnchor.constraint(equalToConstant: 360), presetNameField.widthAnchor.constraint(equalToConstant: 360)
        ])
    }

    required init?(coder: NSCoder) { return nil }

    var selectedFormat: RichTranscriptExportFormat { formats[max(0, min(formatPopup.indexOfSelectedItem, formats.count - 1))] }
    var includeAudio: Bool { includeAudioCheckbox.state == .on }
    var filenameTemplate: String { filenameField.stringValue.isEmpty ? "{name}" : filenameField.stringValue }
    var newPresetName: String { presetNameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

    @objc private func applyPreset() {
        guard presetPopup.indexOfSelectedItem > 0 else { return }
        let preset = presets[presetPopup.indexOfSelectedItem - 1]
        formatPopup.selectItem(at: formats.firstIndex(of: preset.format) ?? 0)
        filenameField.stringValue = preset.filenameTemplate
        includeAudioCheckbox.state = preset.includeAudio ? .on : .off
    }
}

private actor ProjectAutosaveWriter {
    private struct Session {
        var revision: Int64
        var keyData: Data?
        var mediaSourceIDs: Set<UUID>
        var mediaStorage: ProjectMediaStorage
    }
    private var sessions: [String: Session] = [:]

    func establish(url: URL, revision: Int64, keyData: Data?,
                   mediaSourceIDs: Set<UUID> = [], mediaStorage: ProjectMediaStorage = .embedded) {
        sessions.removeAll(keepingCapacity: true)
        sessions[url.standardizedFileURL.path] = Session(revision: revision, keyData: keyData,
                                                         mediaSourceIDs: mediaSourceIDs, mediaStorage: mediaStorage)
    }

    func clear() { sessions.removeAll(keepingCapacity: false) }

    func update(document: TranscriptDocument, workspace: ProjectWorkspaceState, url: URL,
                checkpoint: Bool = false, additionalMediaURLs: [UUID: URL] = [:],
                additionalMediaSourceIDs: Set<UUID> = [], undoHistoryData: Data? = nil) throws -> Int64 {
        let path = url.standardizedFileURL.path
        let session = sessions[path]
        let revision = try WhisperBridgeProjectStore.update(document: document, workspace: workspace, at: url,
                                                            expectedRevision: session?.revision,
                                                            encryptionKeyData: session?.keyData,
                                                            checkpoint: checkpoint,
                                                            additionalMediaURLs: additionalMediaURLs,
                                                            additionalMediaSourceIDs: additionalMediaSourceIDs,
                                                            undoHistoryData: undoHistoryData)
        let documentMediaIDs = Set(document.audioTimeline?.sources.map(\.id)
            ?? (document.audioAssetID == nil ? [] : [document.id]))
        sessions[path] = Session(revision: revision, keyData: session?.keyData,
                                 mediaSourceIDs: (session?.mediaSourceIDs ?? []).union(additionalMediaSourceIDs).union(documentMediaIDs),
                                 mediaStorage: session?.mediaStorage ?? .embedded)
        return revision
    }

    func history(url: URL) throws -> [WhisperBridgeProjectHistoryItem] {
        try WhisperBridgeProjectStore.history(at: url, encryptionKeyData: sessions[url.standardizedFileURL.path]?.keyData)
    }

    func open(url: URL, into store: TranscriptStore) throws -> WhisperBridgeProjectSnapshot {
        let path = url.standardizedFileURL.path
        let keyData = sessions[path]?.keyData
        let snapshot = try WhisperBridgeProjectStore.open(from: url, into: store, encryptionKeyData: keyData)
        sessions[path] = Session(revision: snapshot.revision, keyData: snapshot.encryptionKeyData,
                                 mediaSourceIDs: snapshot.mediaSourceIDs, mediaStorage: snapshot.mediaStorage)
        return snapshot
    }

    func restoreHistoryItem(_ id: Int64, url: URL) throws -> WhisperBridgeProjectSnapshot {
        let path = url.standardizedFileURL.path
        let session = sessions[path]
        let snapshot = try WhisperBridgeProjectStore.restoreHistoryItem(id, at: url,
                                                                        expectedRevision: session?.revision,
                                                                        encryptionKeyData: session?.keyData)
        sessions[path] = Session(revision: snapshot.revision, keyData: session?.keyData,
                                 mediaSourceIDs: session?.mediaSourceIDs ?? snapshot.mediaSourceIDs,
                                 mediaStorage: session?.mediaStorage ?? snapshot.mediaStorage)
        return snapshot
    }

    func relinkMedia(sourceID: UUID, to mediaURL: URL, projectURL: URL) throws {
        let path = projectURL.standardizedFileURL.path
        let session = sessions[path]
        let revision = try WhisperBridgeProjectStore.relinkMedia(sourceID: sourceID, to: mediaURL, at: projectURL,
                                                                 expectedRevision: session?.revision,
                                                                 encryptionKeyData: session?.keyData)
        sessions[path] = Session(revision: revision, keyData: session?.keyData,
                                 mediaSourceIDs: session?.mediaSourceIDs ?? [],
                                 mediaStorage: session?.mediaStorage ?? .embedded)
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
    case library, favorites, recent, pinned, trash

    var id: Self { self }
    var title: String {
        switch self {
        case .library: "Library"
        case .favorites: "Favorites"
        case .recent: "Recent"
        case .pinned: "Pinned"
        case .trash: "Trash"
        }
    }
    var systemImage: String {
        switch self {
        case .library: "books.vertical"
        case .favorites: "star"
        case .recent: "clock"
        case .pinned: "pin"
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
    let metadata: LibraryEntryMetadata
    let tags: [LibraryTag]
    let collections: [LibraryCollection]
    let audioSampleRate: Double?
    let audioChannels: Int?
    let audioBitDepth: Int?
    let audioCodec: String?
    let sharedAudioEntryCount: Int
    let sharedAudioEntryNames: [String]
}

private struct LibrarySessionSnapshot: Sendable {
    let document: TranscriptDocument
    let workspace: ProjectWorkspaceState
    let projectURL: URL?
    let libraryName: String
    let isFavorite: Bool
}

private struct WatchedFileObservation: Equatable {
    let size: Int64
    let modifiedAt: Date?
}

enum StudioUndoContext: Equatable, Sendable {
    case document
    case library
}

private struct StudioUndoPresentation: Equatable {
    var canUndo = false
    var canRedo = false
    var undoName: String?
    var redoName: String?
    var undoScope: StudioUndoScope?
    var redoScope: StudioUndoScope?
}

private struct IndexedSegment: Codable, Sendable {
    let index: Int
    let value: TranscriptSegment
}

private struct IndexedSpeaker: Codable, Sendable {
    let index: Int
    let value: TranscriptSpeaker
}

private struct DocumentHeader: Codable, Equatable, Sendable {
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

private struct DocumentPatch: Codable, Sendable {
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

    func coalesced(with latest: DocumentPatch) -> DocumentPatch? {
        guard documentID == latest.documentID else { return nil }
        let firstSegmentIDs = Set(beforeSegments.map(\.value.id)).union(afterSegments.map(\.value.id))
        let latestSegmentIDs = Set(latest.beforeSegments.map(\.value.id)).union(latest.afterSegments.map(\.value.id))
        let segmentIDs = firstSegmentIDs.union(latestSegmentIDs)
        let firstBeforeSegments = Dictionary(uniqueKeysWithValues: beforeSegments.map { ($0.value.id, $0) })
        let firstAfterSegments = Dictionary(uniqueKeysWithValues: afterSegments.map { ($0.value.id, $0) })
        let latestBeforeSegments = Dictionary(uniqueKeysWithValues: latest.beforeSegments.map { ($0.value.id, $0) })
        let latestAfterSegments = Dictionary(uniqueKeysWithValues: latest.afterSegments.map { ($0.value.id, $0) })
        let mergedBeforeSegments = segmentIDs.compactMap { id in
            firstSegmentIDs.contains(id) ? firstBeforeSegments[id] : latestBeforeSegments[id]
        }.sorted { $0.index < $1.index }
        let mergedAfterSegments = segmentIDs.compactMap { id in
            latestSegmentIDs.contains(id) ? latestAfterSegments[id] : firstAfterSegments[id]
        }.sorted { $0.index < $1.index }

        let firstSpeakerIDs = Set(beforeSpeakers.map(\.value.id)).union(afterSpeakers.map(\.value.id))
        let latestSpeakerIDs = Set(latest.beforeSpeakers.map(\.value.id)).union(latest.afterSpeakers.map(\.value.id))
        let speakerIDs = firstSpeakerIDs.union(latestSpeakerIDs)
        let firstBeforeSpeakers = Dictionary(uniqueKeysWithValues: beforeSpeakers.map { ($0.value.id, $0) })
        let firstAfterSpeakers = Dictionary(uniqueKeysWithValues: afterSpeakers.map { ($0.value.id, $0) })
        let latestBeforeSpeakers = Dictionary(uniqueKeysWithValues: latest.beforeSpeakers.map { ($0.value.id, $0) })
        let latestAfterSpeakers = Dictionary(uniqueKeysWithValues: latest.afterSpeakers.map { ($0.value.id, $0) })
        let mergedBeforeSpeakers = speakerIDs.compactMap { id in
            firstSpeakerIDs.contains(id) ? firstBeforeSpeakers[id] : latestBeforeSpeakers[id]
        }.sorted { $0.index < $1.index }
        let mergedAfterSpeakers = speakerIDs.compactMap { id in
            latestSpeakerIDs.contains(id) ? latestAfterSpeakers[id] : firstAfterSpeakers[id]
        }.sorted { $0.index < $1.index }

        return DocumentPatch(
            documentID: documentID,
            beforeSegments: mergedBeforeSegments,
            afterSegments: mergedAfterSegments,
            beforeSpeakers: mergedBeforeSpeakers,
            afterSpeakers: mergedAfterSpeakers,
            beforeHeader: beforeHeader,
            afterHeader: latest.afterHeader
        )
    }

    private init(documentID: UUID, beforeSegments: [IndexedSegment], afterSegments: [IndexedSegment],
                 beforeSpeakers: [IndexedSpeaker], afterSpeakers: [IndexedSpeaker],
                 beforeHeader: DocumentHeader, afterHeader: DocumentHeader) {
        self.documentID = documentID
        self.beforeSegments = beforeSegments
        self.afterSegments = afterSegments
        self.beforeSpeakers = beforeSpeakers
        self.afterSpeakers = afterSpeakers
        self.beforeHeader = beforeHeader
        self.afterHeader = afterHeader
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

private enum StudioSettingUndo: Codable, Sendable {
    case language(LanguageOption, LanguageOption)
    case timestampGranularity(TimestampGranularity, TimestampGranularity)
    case diarizationEnabled(Bool, Bool)
    case diarizationSensitivity(DiarizationSensitivity, DiarizationSensitivity)
    case audioInputChannel(AudioInputChannel, AudioInputChannel)
    case selectedRange(TranscriptTimeRange, TranscriptTimeRange)
    case decodingOptions(WhisperDecodingOptions, WhisperDecodingOptions)
    case selectedModel(String, String)
    case audioExportSettings(AudioExportSettings, AudioExportSettings)
    case transcriptFilterPresets([TranscriptFilterPreset], [TranscriptFilterPreset])
    case libraryExportPresets([LibraryExportPreset], [LibraryExportPreset])
    case audioTimeline(AudioTimeline?, AudioTimeline?)
}

private enum StudioLibraryUndo: Codable, Sendable {
    case entries(before: [LibraryEntryUndoSnapshot], after: [LibraryEntryUndoSnapshot])
    case collection(before: LibraryCollectionUndoSnapshot?, after: LibraryCollectionUndoSnapshot?)
    case tag(before: LibraryTagUndoSnapshot?, after: LibraryTagUndoSnapshot?)
    case savedSearch(before: LibrarySavedSearch?, after: LibrarySavedSearch?)
}

private enum StudioUndoPayload: Codable, Sendable {
    case document(DocumentPatch)
    case setting(StudioSettingUndo)
    case workspace(documentID: UUID?, before: ProjectWorkspaceState, after: ProjectWorkspaceState)
    case library(StudioLibraryUndo)

    var documentID: UUID? {
        switch self {
        case .document(let patch): patch.documentID
        case .workspace(let documentID, _, _): documentID
        case .setting, .library: nil
        }
    }

    var affectedIDs: Set<UUID> {
        switch self {
        case .document(let patch): [patch.documentID]
        case .workspace(let documentID, _, _): documentID.map { [$0] } ?? []
        case .setting: []
        case .library(let change):
            switch change {
            case .entries(let before, let after): Set(before.map(\.id)).union(after.map(\.id))
            case .collection(let before, let after):
                Set((before?.transcriptIDs ?? []).union(after?.transcriptIDs ?? []))
            case .tag(let before, let after):
                Set((before?.transcriptIDs ?? []).union(after?.transcriptIDs ?? []))
            case .savedSearch: []
            }
        }
    }

    func coalesced(with latest: StudioUndoPayload) -> StudioUndoPayload? {
        switch (self, latest) {
        case let (.document(first), .document(last)):
            return first.coalesced(with: last).map(StudioUndoPayload.document)
        case let (.workspace(firstID, before, _), .workspace(lastID, _, after)) where firstID == lastID:
            return .workspace(documentID: firstID, before: before, after: after)
        case let (.setting(.language(before, _)), .setting(.language(_, after))):
            return .setting(.language(before, after))
        case let (.setting(.timestampGranularity(before, _)), .setting(.timestampGranularity(_, after))):
            return .setting(.timestampGranularity(before, after))
        case let (.setting(.diarizationEnabled(before, _)), .setting(.diarizationEnabled(_, after))):
            return .setting(.diarizationEnabled(before, after))
        case let (.setting(.diarizationSensitivity(before, _)), .setting(.diarizationSensitivity(_, after))):
            return .setting(.diarizationSensitivity(before, after))
        case let (.setting(.audioInputChannel(before, _)), .setting(.audioInputChannel(_, after))):
            return .setting(.audioInputChannel(before, after))
        case let (.setting(.selectedRange(before, _)), .setting(.selectedRange(_, after))):
            return .setting(.selectedRange(before, after))
        case let (.setting(.decodingOptions(before, _)), .setting(.decodingOptions(_, after))):
            return .setting(.decodingOptions(before, after))
        case let (.setting(.selectedModel(before, _)), .setting(.selectedModel(_, after))):
            return .setting(.selectedModel(before, after))
        case let (.setting(.audioExportSettings(before, _)), .setting(.audioExportSettings(_, after))):
            return .setting(.audioExportSettings(before, after))
        case let (.setting(.transcriptFilterPresets(before, _)), .setting(.transcriptFilterPresets(_, after))):
            return .setting(.transcriptFilterPresets(before, after))
        case let (.setting(.libraryExportPresets(before, _)), .setting(.libraryExportPresets(_, after))):
            return .setting(.libraryExportPresets(before, after))
        case let (.setting(.audioTimeline(before, _)), .setting(.audioTimeline(_, after))):
            return .setting(.audioTimeline(before, after))
        default:
            return nil
        }
    }

    static func mergePersistentPayload(_ first: Data, _ latest: Data) -> Data? {
        func decode(_ data: Data) -> [StudioUndoPayload]? {
            guard let archive = try? JSONDecoder().decode(StudioUndoPayloadArchive.self, from: data),
                  archive.version == StudioUndoPayloadArchive.currentVersion else { return nil }
            let payloads = archive.operations.compactMap { try? JSONDecoder().decode(StudioUndoPayload.self, from: $0) }
            return payloads.count == archive.operations.count ? payloads : nil
        }
        guard let firstPayloads = decode(first), let latestPayloads = decode(latest),
              !firstPayloads.isEmpty, firstPayloads.count == latestPayloads.count else { return nil }
        var operations: [Data] = []
        operations.reserveCapacity(firstPayloads.count)
        for (firstPayload, latestPayload) in zip(firstPayloads, latestPayloads) {
            guard let merged = firstPayload.coalesced(with: latestPayload),
                  let data = try? JSONEncoder().encode(merged) else { return nil }
            operations.append(data)
        }
        return try? JSONEncoder().encode(StudioUndoPayloadArchive(operations: operations))
    }
}

@MainActor
final class AppModel: ObservableObject {
    private struct TimelineWaveformLoad {
        let generation: UUID
        let identity: String
        let task: Task<Void, Never>
    }

    @Published private(set) var phase: AppPhase = .checkingModel
    @Published private(set) var isModelInstalled = false
    @Published private(set) var modelStates: [String: ModelInstallationState] = [:]
    @Published var selectedModelID: String {
        didSet {
            guard ModelCatalog.model(id: selectedModelID)?.available == true else { return }
            UserDefaults.standard.set(selectedModelID, forKey: "selectedSpeechModelID")
            Task { await refreshModelState() }
            scheduleProjectAutosave()
            registerSettingChange(name: "Change Speech Model", oldValue: oldValue, newValue: selectedModelID,
                                  persistentPayload: .setting(.selectedModel(oldValue, selectedModelID))) { $0.selectedModelID = $1 }
        }
    }
    @Published private(set) var selection: AudioSelection?
    @Published private(set) var transcript: Transcript?
    @Published private(set) var progress = 0.0
    @Published private(set) var errorMessage: String?
    @Published private(set) var statusMessage = "Checking the local speech model."
    @Published var language: LanguageOption = .auto {
        didSet {
            scheduleProjectAutosave()
            registerSettingChange(name: "Change Language", oldValue: oldValue, newValue: language,
                                  persistentPayload: .setting(.language(oldValue, language))) { $0.language = $1 }
        }
    }
    @Published private(set) var library: [TranscriptSummary] = []
    @Published var selectedLibraryIDs: Set<UUID> = []
    @Published var libraryView: LibraryView = .library { didSet { refreshLibrary() } }
    @Published private(set) var libraryCollections: [LibraryCollection] = []
    @Published private(set) var libraryTags: [LibraryTag] = []
    @Published private(set) var librarySavedSearches: [LibrarySavedSearch] = []
    @Published private(set) var libraryStorageSummary: LibraryStorageSummary?
    @Published private(set) var libraryExportPresets: [LibraryExportPreset] = []
    @Published private(set) var watchedImportFolderName: String?
    @Published private(set) var isWatchingImportFolder = false
    @Published var selectedLibraryCollectionID: UUID? { didSet { refreshLibrary() } }
    @Published var libraryTagFilter: UUID? { didSet { refreshLibrary() } }
    @Published var selectedLibrarySavedSearchID: UUID? { didSet { refreshLibrary() } }
    @Published var libraryWorkflowFilter: LibraryWorkflowStatus? { didSet { refreshLibrary() } }
    @Published var libraryLanguageFilter = "" { didSet { scheduleLibraryRefresh() } }
    @Published var libraryMinimumDuration = "" { didSet { scheduleLibraryRefresh() } }
    @Published var libraryMaximumDuration = "" { didSet { scheduleLibraryRefresh() } }
    @Published var libraryAudioAvailabilityFilter: Bool? { didSet { refreshLibrary() } }
    @Published private(set) var trashRetention: TranscriptTrashRetention = .forever
    @Published private(set) var transcriptFilterPresets: [TranscriptFilterPreset] = []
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
        didSet {
            scheduleTranscriptQueryUpdate(); scheduleProjectAutosave()
            registerWorkspaceValue(name: "Edit Transcript Search", oldValue: oldValue, newValue: transcriptSearchText,
                                   coalescingKey: "workspace-transcript-search") { $0.transcriptSearchText = $1 }
        }
    }
    @Published var transcriptSearchOptions = TranscriptQueryOptions() {
        didSet {
            scheduleTranscriptQueryUpdate(); scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Search Options", oldValue: oldValue, newValue: transcriptSearchOptions,
                                   coalescingKey: "workspace-search-options") { $0.searchOptions = $1 }
        }
    }
    @Published var transcriptFilterState = TranscriptFilterState() {
        didSet {
            scheduleTranscriptQueryUpdate(); scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Transcript Filters", oldValue: oldValue, newValue: transcriptFilterState,
                                   coalescingKey: "workspace-transcript-filter") { $0.filterState = $1 }
        }
    }
    @Published var transcriptSortDescriptor = TranscriptSortDescriptor() {
        didSet {
            scheduleTranscriptQueryUpdate(); scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Transcript Sort", oldValue: oldValue, newValue: transcriptSortDescriptor,
                                   coalescingKey: "workspace-transcript-sort") { $0.sortDescriptor = $1 }
        }
    }
    @Published private(set) var visibleTranscriptSegments: [TranscriptSegment] = []
    @Published private(set) var transcriptMatches: [TranscriptSearchMatch] = []
    @Published private(set) var transcriptFilterCounts = TranscriptFilterCounts()
    @Published private(set) var activeTranscriptMatchIndex: Int?
    @Published private(set) var transcriptQueryError: String?
    @Published private(set) var searchResults: [TranscriptSearchResult] = []
    @Published var selectedSegmentIDs: Set<UUID> = [] { didSet { scheduleProjectAutosave() } }
    @Published var compactMode = false {
        didSet {
            scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Transcript Layout", oldValue: oldValue, newValue: compactMode,
                                   coalescingKey: "workspace-compact-mode") { $0.compactMode = $1 }
        }
    }
    @Published var hideFillers = false {
        didSet {
            scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Filler Word Visibility", oldValue: oldValue, newValue: hideFillers,
                                   coalescingKey: "workspace-hide-fillers") { $0.hideFillers = $1 }
        }
    }
    @Published var timestampGranularity: TimestampGranularity = .segment {
        didSet {
            guard oldValue != timestampGranularity, !suppressUndoRegistration else { return }
            if var document = currentDocument {
                document.timestampGranularity = timestampGranularity
                persist(document)
            }
            registerSettingChange(name: "Change Timestamps", oldValue: oldValue, newValue: timestampGranularity,
                                  persistentPayload: .setting(.timestampGranularity(oldValue, timestampGranularity))) { $0.timestampGranularity = $1 }
        }
    }
    @Published var decodingPreset: DecodingPreset = .balanced
    @Published var decodingOptions = DecodingPreset.balanced.options {
        didSet {
            guard oldValue != decodingOptions, !suppressUndoRegistration else { return }
            if var document = currentDocument {
                document.decodingOptions = decodingOptions
                persist(document)
            }
            decodingPreset = DecodingPreset.allCases.first(where: { $0.options == decodingOptions }) ?? decodingPreset
            registerSettingChange(name: "Change Decoding Options", oldValue: oldValue, newValue: decodingOptions,
                                  coalescingKey: "decoding-options",
                                  persistentPayload: .setting(.decodingOptions(oldValue, decodingOptions))) { model, options in
                model.decodingOptions = options
                model.decodingPreset = DecodingPreset.allCases.first(where: { $0.options == options }) ?? model.decodingPreset
            }
        }
    }
    @Published var diarizationEnabled = true {
        didSet {
            scheduleProjectAutosave()
            registerSettingChange(name: "Change Speaker Detection", oldValue: oldValue, newValue: diarizationEnabled,
                                  persistentPayload: .setting(.diarizationEnabled(oldValue, diarizationEnabled))) { $0.diarizationEnabled = $1 }
        }
    }
    @Published var diarizationSensitivity: DiarizationSensitivity = .balanced {
        didSet {
            UserDefaults.standard.set(diarizationSensitivity.rawValue, forKey: "diarizationSensitivity")
            registerSettingChange(name: "Change Speaker Separation", oldValue: oldValue, newValue: diarizationSensitivity,
                                  persistentPayload: .setting(.diarizationSensitivity(oldValue, diarizationSensitivity))) { $0.diarizationSensitivity = $1 }
        }
    }
    @Published var audioInputChannel: AudioInputChannel = .mix {
        didSet {
            UserDefaults.standard.set(audioInputChannel.rawValue, forKey: "audioInputChannel")
            registerSettingChange(name: "Change Audio Channel", oldValue: oldValue, newValue: audioInputChannel,
                                  persistentPayload: .setting(.audioInputChannel(oldValue, audioInputChannel))) { $0.audioInputChannel = $1 }
        }
    }
    @Published private(set) var isDiarizationModelInstalled = false
    @Published private(set) var diarizationUnavailableReason: String?
    @Published var rangeStart = 0.0 {
        didSet {
            scheduleProjectAutosave(); if transcriptFilterState.selectedRangeOnly { scheduleTranscriptQueryUpdate() }
            registerWorkspaceValue(name: "Change Selected Range", oldValue: oldValue, newValue: rangeStart,
                                   coalescingKey: "workspace-range-start") { $0.rangeStart = $1 }
        }
    }
    @Published var rangeEnd = 0.0 {
        didSet {
            scheduleProjectAutosave(); if transcriptFilterState.selectedRangeOnly { scheduleTranscriptQueryUpdate() }
            registerWorkspaceValue(name: "Change Selected Range", oldValue: oldValue, newValue: rangeEnd,
                                   coalescingKey: "workspace-range-end") { $0.rangeEnd = $1 }
        }
    }
    @Published var playbackTime = 0.0
    @Published private(set) var waveformSamples: [Float] = []
    @Published private(set) var audioTimeline: AudioTimeline? {
        didSet {
            reconcileTimelineWaveforms()
            timelineWaveformRequestRevision &+= 1
        }
    }
    @Published private(set) var timelineWaveformSamples: [UUID: [Float]] = [:]
    @Published private(set) var timelineWaveformUnavailableIDs: Set<UUID> = []
    @Published private(set) var timelineWaveformRequestRevision = 0
    @Published var selectedAudioTrackID: UUID? { didSet { scheduleProjectAutosave() } }
    @Published var selectedAudioClipID: UUID? { didSet { scheduleProjectAutosave() } }
    @Published var timelineZoom = 1.0 {
        didSet {
            scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Timeline Zoom", oldValue: oldValue, newValue: timelineZoom,
                                   coalescingKey: "workspace-timeline-zoom") { $0.timelineZoom = $1 }
        }
    }
    @Published private(set) var masterMeter: AudioMeterSnapshot = .silent
    @Published private(set) var isStudioPlaying = false
    @Published private(set) var isAudioRendering = false
    @Published private(set) var audioRenderProgress = 0.0
    @Published var audioExportSettings = AudioExportSettings() {
        didSet {
            registerSettingChange(name: "Change Audio Export Settings", oldValue: oldValue, newValue: audioExportSettings,
                                  coalescingKey: "audio-export-settings",
                                  persistentPayload: .setting(.audioExportSettings(oldValue, audioExportSettings))) { $0.audioExportSettings = $1 }
        }
    }
    @Published var playbackSpeed = 1.0 {
        didSet {
            if player?.rate ?? 0 > 0 { player?.rate = Float(playbackSpeed) }
            scheduleProjectAutosave()
            registerWorkspaceValue(name: "Change Playback Speed", oldValue: oldValue, newValue: playbackSpeed,
                                   coalescingKey: "workspace-playback-speed") { $0.playbackSpeed = $1 }
        }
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
    private var suppressProjectAutosave = false
    @Published private(set) var missingProjectMediaSourceIDs: Set<UUID> = []
    @Published private(set) var missingLinkedProjectMediaSourceIDs: Set<UUID> = []
    private var projectMediaAssetIDs: [UUID: String] = [:]
    private var projectMediaSourceIDs: Set<UUID> = []
    private var projectMediaStorage: ProjectMediaStorage = .embedded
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
    private var watchedFolderSource: DispatchSourceFileSystemObject?
    private var watchedFolderURL: URL?
    private var hasWatchedFolderAccess = false
    private var watchedScanTask: Task<Void, Never>?
    private var watchedFolderBaselineComplete = false
    private var watchedKnownFiles = Set<String>()
    private var pendingWatchedFiles: [String: WatchedFileObservation] = [:]
    private var waveformTask: Task<Void, Never>?
    private var timelineWaveformLoads: [UUID: TimelineWaveformLoad] = [:]
    private var timelineWaveformSampleIdentities: [UUID: String] = [:]
    private var timelineWaveformUnavailableIdentities: [UUID: String] = [:]
    private let microphoneRecorder = MicrophoneRecorder()
    private let mediaImporter = ExternalMediaImporter()
    private let studioPlayback = AudioStudioPlaybackEngine()
    private let studioRenderer = AudioStudioRenderer()
    private let waveformTileCache = WaveformTileCache()
    private var copiedAudioClip: AudioClip?
    private var diagnosticStarts: [UUID: Date] = [:]
    private var activeTranscriptionOperationID: UUID?
    private let undoHistory = StudioUndoHistory()
    private var suppressUndoRegistration = false
    private static let transcriptFilterPresetsDefaultsKey = "transcriptFilterPresets-v1"
    private static let libraryExportPresetsDefaultsKey = "libraryExportPresets-v1"

    init(
        modelStore: ModelStore = ModelStore(),
        downloader: ModelDownloader = ModelDownloader(),
        decoder: AudioDecoder = AudioDecoder(),
        engine: WhisperEngine = WhisperEngine(),
        diagnostics: (any DiagnosticRecording)? = nil
    ) {
        let savedModel = UserDefaults.standard.string(forKey: "selectedSpeechModelID") ?? ModelCatalog.defaultModelID
        selectedModelID = ModelCatalog.model(id: savedModel)?.available == true ? savedModel : ModelCatalog.defaultModelID
        if let savedSensitivity = UserDefaults.standard.string(forKey: "diarizationSensitivity").flatMap(DiarizationSensitivity.init(rawValue:)) {
            diarizationSensitivity = savedSensitivity
        }
        if let savedChannel = UserDefaults.standard.string(forKey: "audioInputChannel").flatMap(AudioInputChannel.init(rawValue:)) {
            audioInputChannel = savedChannel
        }
        trashRetention = TranscriptTrashRetention(rawValue: UserDefaults.standard.integer(forKey: "transcriptTrashRetentionDays")) ?? .forever
        if let data = UserDefaults.standard.data(forKey: Self.transcriptFilterPresetsDefaultsKey),
           let presets = try? JSONDecoder().decode([TranscriptFilterPreset].self, from: data) {
            transcriptFilterPresets = presets
        }
        if let data = UserDefaults.standard.data(forKey: Self.libraryExportPresetsDefaultsKey),
           let presets = try? JSONDecoder().decode([LibraryExportPreset].self, from: data) {
            libraryExportPresets = presets
        }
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
        if !ProcessInfo.processInfo.arguments.contains("--ui-test-reader") { restoreWatchedImportFolder() }
        if ProcessInfo.processInfo.arguments.contains("--ui-test-reader") {
            loadUITestReaderFixture()
        } else {
            Task {
                await applyTrashRetention()
                await refreshDiarizationAvailability()
                await refreshModelState()
            }
            refreshLibrary()
            refreshLibraryStorage()
        }
    }

    private func loadUITestReaderFixture() {
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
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
                TranscriptSegment(start: 3, end: 7, speakerID: grace.id, rawText: "beta wildcard example", hasOverlappingSpeech: true, transcriptionNeedsReview: true),
                TranscriptSegment(start: 7, end: 10, rawText: "approximate gamma", timingIsApproximate: true, speakerAssignmentConfidence: 0.05),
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

    var canManageLibraryStorage: Bool {
        !isBusy && batchTask == nil && workTask == nil && !isLibraryOperationInProgress
    }

    var canUndo: Bool {
        undoPresentation.canUndo && !isApplyingUndo && !isLibraryOperationInProgress
            && isUndoScopeAvailable(undoPresentation.undoScope)
    }
    var canRedo: Bool {
        undoPresentation.canRedo && !isApplyingUndo && !isLibraryOperationInProgress
            && isUndoScopeAvailable(undoPresentation.redoScope)
    }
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
                self?.persistProjectUndoHistory()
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
                self?.persistProjectUndoHistory()
                self?.statusMessage = history.undoName.map { "Redid \($0.lowercased())." } ?? "Redo complete."
            } catch {
                self?.show(error)
            }
            self?.isApplyingUndo = false
            self?.refreshUndoPresentation()
        }
    }

    private var activeUndoHistory: StudioUndoHistory {
        undoHistory
    }

    private func isUndoScopeAvailable(_ scope: StudioUndoScope?) -> Bool {
        guard let scope else { return true }
        switch scope {
        case .library, .application:
            return true
        case .document(let id):
            return currentDocument?.id == id
        case .workspace(let id):
            return currentDocument?.id == id
        }
    }

    private func refreshUndoPresentation() {
        let history = activeUndoHistory
        undoPresentation = StudioUndoPresentation(
            canUndo: history.canUndo,
            canRedo: history.canRedo,
            undoName: history.undoName,
            redoName: history.redoName,
            undoScope: history.undoScope,
            redoScope: history.redoScope
        )
    }

    private func documentHistory(for id: UUID) -> StudioUndoHistory {
        _ = id
        return undoHistory
    }

    private func registerSettingChange<Value: Equatable>(
        name: String,
        oldValue: Value,
        newValue: Value,
        coalescingKey: String? = nil,
        persistentPayload: StudioUndoPayload? = nil,
        scope: StudioUndoScope? = nil,
        apply: @escaping @MainActor (AppModel, Value) -> Void
    ) {
        guard !suppressUndoRegistration, oldValue != newValue else { return }
        let documentID = currentDocument?.id
        let actionScope = scope ?? documentID.map(StudioUndoScope.document) ?? .application
        let requiresDocumentMatch: Bool
        let affectedDocumentID: UUID?
        switch actionScope {
        case .document(let id):
            requiresDocumentMatch = true
            affectedDocumentID = id
        case .workspace(let id):
            requiresDocumentMatch = true
            affectedDocumentID = id
        case .library, .application:
            requiresDocumentMatch = false
            affectedDocumentID = nil
        }
        activateUndoContext(.document)
        let history = undoHistory
        let encodedPayload = persistentPayload.flatMap(encodeUndoPayload)
        let payloadMerger: (@MainActor (Data, Data) -> Data?)?
        if coalescingKey == nil {
            payloadMerger = nil
        } else {
            payloadMerger = { first, latest in StudioUndoPayload.mergePersistentPayload(first, latest) }
        }
        let undoAction: @MainActor () async throws -> Void = { @MainActor [weak self] in
            guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
            guard !requiresDocumentMatch || self.currentDocument?.id == affectedDocumentID else {
                throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
            }
            if let persistentPayload {
                try await self.applyUndoPayload(persistentPayload, useBefore: true)
            } else {
                let wasSuppressingUndo = self.suppressUndoRegistration
                self.suppressUndoRegistration = true
                defer { self.suppressUndoRegistration = wasSuppressingUndo }
                apply(self, oldValue)
                self.scheduleProjectAutosave()
            }
        }
        let redoAction: @MainActor () async throws -> Void = { @MainActor [weak self] in
            guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
            guard !requiresDocumentMatch || self.currentDocument?.id == affectedDocumentID else {
                throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
            }
            if let persistentPayload {
                try await self.applyUndoPayload(persistentPayload, useBefore: false)
            } else {
                let wasSuppressingUndo = self.suppressUndoRegistration
                self.suppressUndoRegistration = true
                defer { self.suppressUndoRegistration = wasSuppressingUndo }
                apply(self, newValue)
                self.scheduleProjectAutosave()
            }
        }
        history.register(StudioUndoHistory.Entry(
            scope: actionScope,
            affectedIDs: affectedDocumentID.map { [$0] } ?? [],
            name: name,
            cost: 128,
            coalescingKey: coalescingKey,
            persistentPayload: encodedPayload,
            mergePersistentPayload: payloadMerger,
            undo: undoAction,
            redo: redoAction
        ))
        persistProjectUndoHistory()
        refreshUndoPresentation()
    }

    private func registerWorkspaceValue<Value: Equatable>(
        name: String,
        oldValue: Value,
        newValue: Value,
        coalescingKey: String,
        apply: (inout ProjectWorkspaceState, Value) -> Void
    ) {
        guard !suppressUndoRegistration, oldValue != newValue else { return }
        var after = projectWorkspaceState()
        var before = after
        apply(&before, oldValue)
        apply(&after, newValue)
        registerWorkspaceChange(name: name, before: before, after: after, coalescingKey: coalescingKey)
    }

    private func registerWorkspaceChange(
        name: String,
        before: ProjectWorkspaceState,
        after: ProjectWorkspaceState,
        coalescingKey: String,
        includeNoop: Bool = false
    ) {
        guard !suppressUndoRegistration, includeNoop || before != after else { return }
        let documentID = currentDocument?.id
        activateUndoContext(.document)
        let payload = StudioUndoPayload.workspace(documentID: documentID, before: before, after: after)
        let encoded = encodeUndoPayload(payload)
        undoHistory.register(.init(
            scope: .workspace(documentID),
            affectedIDs: documentID.map { [$0] } ?? [],
            name: name,
            cost: encoded?.count ?? 256,
            coalescingKey: coalescingKey,
            persistentPayload: encoded,
            mergePersistentPayload: StudioUndoPayload.mergePersistentPayload,
            undo: { @MainActor [weak self] in
                guard let self, self.currentDocument?.id == documentID else {
                    throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
                }
                self.applyWorkspaceState(before)
            },
            redo: { @MainActor [weak self] in
                guard let self, self.currentDocument?.id == documentID else {
                    throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
                }
                self.applyWorkspaceState(after)
            }
        ))
        persistProjectUndoHistory()
        refreshUndoPresentation()
    }

    func setLanguage(_ value: LanguageOption) {
        language = value
    }

    func setTimestampGranularity(_ value: TimestampGranularity) {
        timestampGranularity = value
    }

    func setDiarizationEnabled(_ value: Bool) {
        diarizationEnabled = value
    }

    func setDiarizationSensitivity(_ value: DiarizationSensitivity) {
        diarizationSensitivity = value
    }

    func setAudioInputChannel(_ value: AudioInputChannel) {
        audioInputChannel = value
    }

    func setSelectedRange(start: Double, end: Double) {
        var before = projectWorkspaceState()
        before.rangeStart = rangeStart
        before.rangeEnd = rangeEnd
        suppressUndoRegistration = true
        rangeStart = start
        rangeEnd = end
        suppressUndoRegistration = false
        registerWorkspaceChange(name: "Change Selected Range", before: before, after: projectWorkspaceState(),
                                coalescingKey: "workspace-selected-range")
    }

    func setDecodingOptions(_ value: WhisperDecodingOptions) {
        decodingOptions = value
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
        selectedModelID = id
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
            var timeline = audioTimeline ?? AudioTimeline()
            var lastTrackID: UUID?
            var lastClipID: UUID?
            for url in urls {
                do {
                    let inspected = try await decoder.inspect(url)
                    let asset = try transcriptStore?.importAudio(from: url, duration: inspected.duration)
                    let source = AudioSource(assetID: asset?.id, displayName: inspected.displayName, duration: inspected.duration)
                    let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: inspected.duration), timelineStart: playbackTime)
                    let track = AudioTrack(name: url.deletingPathExtension().lastPathComponent, colorIndex: timeline.tracks.count % 8, clips: [clip])
                    timeline.sources.append(source); timeline.tracks.append(track)
                    lastTrackID = track.id
                    lastClipID = clip.id
                } catch { show(error); return }
            }
            do {
                try commitTimeline(timeline, name: urls.count == 1 ? "Add Audio Track" : "Add Audio Tracks")
                selectedAudioTrackID = lastTrackID
                selectedAudioClipID = lastClipID
            } catch { show(error); return }
            statusMessage = "Added \(urls.count) audio track\(urls.count == 1 ? "" : "s")."
            refreshLibraryStorage()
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
        selectedAudioTrackID = trackID; selectedAudioClipID = clipID; activateUndoContext(.document); scheduleProjectAutosave()
    }

    func toggleTrackMute(_ id: UUID) { mutateTrack(id, name: "Mute Track") { $0.isMuted.toggle() } }
    func toggleTrackSolo(_ id: UUID) { mutateTrack(id, name: "Solo Track") { $0.isSoloed.toggle() } }
    func toggleTrackArm(_ id: UUID) {
        guard var timeline = audioTimeline else { return }
        for index in timeline.tracks.indices { timeline.tracks[index].isRecordArmed = timeline.tracks[index].id == id ? !timeline.tracks[index].isRecordArmed : false }
        do { try commitTimeline(timeline, name: "Arm Track") } catch { show(error) }
    }
    func setTrackVolume(_ id: UUID, _ value: Double) {
        mutateTrack(id, name: "Adjust Track Level", coalescingKey: "audio-track-volume-\(id.uuidString)") { $0.volumeDB = value }
    }
    func setTrackPan(_ id: UUID, _ value: Double) {
        mutateTrack(id, name: "Adjust Track Pan", coalescingKey: "audio-track-pan-\(id.uuidString)") { $0.pan = value }
    }
    func renameTrack(_ id: UUID, _ name: String) {
        mutateTrack(id, name: "Rename Track", coalescingKey: "audio-track-name-\(id.uuidString)") { $0.name = name }
    }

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
            try commitTimeline(updated, name: ripple ? "Ripple Delete Clip" : "Delete Clip") { document in
                document = ripple
                    ? AudioTranscriptSynchronizer.rippleDeleting(in: document, range: .init(start: clip.timelineStart, end: clip.timelineEnd))
                    : AudioTranscriptSynchronizer.trimming(in: document, clipID: clipID, to: .init(start: 0, end: 0.001))
            }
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
            try commitTimeline(updated, name: "Move Audio Clip") { document in
                document = AudioTranscriptSynchronizer.movingClip(in: document, clipID: clipID, by: delta)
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
            try commitTimeline(timeline, name: "Trim Audio Clip") { document in
                document = AudioTranscriptSynchronizer.trimming(in: document, clipID: clipID, to: .init(start: start, end: end))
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

    func reverseSelectedClip() {
        mutateSelectedClip(name: "Reverse Clip", transcriptMutation: { document, clipID in
            document = AudioTranscriptSynchronizer.markingStale(in: document, clipID: clipID)
        }) { $0.isReversed.toggle() }
    }
    func toggleSelectedClipPolarity() { mutateSelectedClip(name: "Invert Clip Polarity") { $0.isPolarityInverted.toggle() } }
    func toggleSelectedClipDCRemoval() { mutateSelectedClip(name: "Remove DC Offset") { $0.removeDCOffset.toggle() } }
    func setSelectedClipChannelMode(_ mode: AudioChannelMode) { mutateSelectedClip(name: "Change Clip Channels") { $0.channelMode = mode } }
    func toggleSelectedClipMute() { mutateSelectedClip(name: "Mute Clip") { $0.isMuted.toggle() } }
    func setSelectedClipGain(_ value: Double) {
        guard let id = selectedAudioClipID else { return }
        mutateSelectedClip(name: "Adjust Clip Gain", coalescingKey: "audio-clip-gain-\(id.uuidString)") { $0.gainDB = value }
    }
    func setSelectedClipSpeed(_ value: Double) {
        guard let timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let clip = timeline.tracks.first(where: { $0.id == trackID })?.clips.first(where: { $0.id == clipID }) else { return }
        let oldSpeed = clip.speed
        mutateSelectedClip(name: "Change Clip Speed", coalescingKey: "audio-clip-speed-\(clipID.uuidString)", transcriptMutation: { document, clipID in
            document = AudioTranscriptSynchronizer.changingSpeed(in: document, clipID: clipID, timelineStart: clip.timelineStart,
                                                                 oldSpeed: oldSpeed, newSpeed: value)
        }) { $0.speed = value }
    }
    func setSelectedClipPitch(_ value: Double) {
        guard let id = selectedAudioClipID else { return }
        mutateSelectedClip(name: "Change Clip Pitch", coalescingKey: "audio-clip-pitch-\(id.uuidString)") { $0.pitchSemitones = value }
    }
    func setSelectedClipFade(inward: Bool, value: Double) {
        guard let id = selectedAudioClipID else { return }
        let key = inward ? "audio-clip-fade-in-\(id.uuidString)" : "audio-clip-fade-out-\(id.uuidString)"
        mutateSelectedClip(name: inward ? "Adjust Fade In" : "Adjust Fade Out", coalescingKey: key) {
            if inward { $0.fadeIn = value } else { $0.fadeOut = value }
        }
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
                refreshLibraryStorage()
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

    func chooseWatchedImportFolder() {
        let panel = NSOpenPanel()
        panel.title = "Watch a Folder for New Audio"
        panel.prompt = "Watch Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let alert = NSAlert()
        alert.messageText = "Automatically Transcribe New Recordings?"
        alert.informativeText = "New supported audio files added to this folder will enter the batch queue automatically. Existing files are ignored."
        alert.addButton(withTitle: "Start Watching")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            let bookmark = try folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: "libraryWatchedImportFolderBookmark")
            startWatchingImportFolder(folder)
        } catch { show(error) }
    }

    func stopWatchingImportFolder() {
        stopWatchingImportFolder(clearBookmark: true)
    }

    private func restoreWatchedImportFolder() {
        guard let bookmark = UserDefaults.standard.data(forKey: "libraryWatchedImportFolderBookmark") else { return }
        do {
            var stale = false
            let folder = try URL(resolvingBookmarkData: bookmark, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale {
                let renewed = try folder.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
                UserDefaults.standard.set(renewed, forKey: "libraryWatchedImportFolderBookmark")
            }
            startWatchingImportFolder(folder)
        } catch {
            UserDefaults.standard.removeObject(forKey: "libraryWatchedImportFolderBookmark")
        }
    }

    private func startWatchingImportFolder(_ folder: URL) {
        stopWatchingImportFolder(clearBookmark: false)
        let hasAccess = folder.startAccessingSecurityScopedResource()
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            if hasAccess { folder.stopAccessingSecurityScopedResource() }
            show(AppFailure.saveFailed("WhisperBridge could not watch the selected folder."))
            return
        }
        watchedFolderURL = folder
        hasWatchedFolderAccess = hasAccess
        watchedImportFolderName = folder.lastPathComponent
        watchedKnownFiles = Set(UserDefaults.standard.stringArray(forKey: "libraryWatchedImportKnownFiles") ?? [])
        watchedFolderBaselineComplete = false
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .attrib, .rename, .delete],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in self?.scanWatchedImportFolder() }
        }
        source.setCancelHandler { close(descriptor) }
        watchedFolderSource = source
        isWatchingImportFolder = true
        source.resume()
        scanWatchedImportFolder()
        statusMessage = "Watching \(folder.lastPathComponent) for new recordings."
    }

    private func stopWatchingImportFolder(clearBookmark: Bool) {
        watchedScanTask?.cancel()
        watchedScanTask = nil
        watchedFolderSource?.cancel()
        watchedFolderSource = nil
        if hasWatchedFolderAccess { watchedFolderURL?.stopAccessingSecurityScopedResource() }
        hasWatchedFolderAccess = false
        watchedFolderURL = nil
        watchedImportFolderName = nil
        isWatchingImportFolder = false
        pendingWatchedFiles.removeAll()
        watchedFolderBaselineComplete = false
        if clearBookmark { UserDefaults.standard.removeObject(forKey: "libraryWatchedImportFolderBookmark") }
    }

    private func scanWatchedImportFolder() {
        guard let folder = watchedFolderURL, isWatchingImportFolder else { return }
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )) ?? []
        var ready: [URL] = []
        for url in urls {
            guard FilePolicy.allowedExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0 else { continue }
            let observation = WatchedFileObservation(size: Int64(size), modifiedAt: values.contentModificationDate)
            let key = watchedFileKey(url: url, observation: observation)
            if !watchedFolderBaselineComplete {
                watchedKnownFiles.insert(key)
            } else if !watchedKnownFiles.contains(key) {
                let path = url.standardizedFileURL.path
                if let previous = pendingWatchedFiles[path], previous == observation {
                    pendingWatchedFiles.removeValue(forKey: path)
                    watchedKnownFiles.insert(key)
                    ready.append(url)
                } else {
                    pendingWatchedFiles[path] = observation
                }
            }
        }
        if !watchedFolderBaselineComplete {
            watchedFolderBaselineComplete = true
            persistWatchedFileKeys()
        }
        if !ready.isEmpty {
            persistWatchedFileKeys()
            enqueueBatch(ready)
            statusMessage = "Added \(ready.count) new recording \(ready.count == 1 ? "to" : "s to") the batch queue."
        }
        if !pendingWatchedFiles.isEmpty {
            watchedScanTask?.cancel()
            watchedScanTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.scanWatchedImportFolder()
            }
        }
    }

    private func watchedFileKey(url: URL, observation: WatchedFileObservation) -> String {
        "\(url.standardizedFileURL.path)|\(observation.size)|\(observation.modifiedAt?.timeIntervalSince1970 ?? 0)"
    }

    private func persistWatchedFileKeys() {
        if watchedKnownFiles.count > 5_000 { watchedKnownFiles = Set(watchedKnownFiles.suffix(5_000)) }
        UserDefaults.standard.set(Array(watchedKnownFiles), forKey: "libraryWatchedImportKnownFiles")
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
        let selectedAudioInputChannel = audioInputChannel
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
                    let samples = try await decoder.decode(item, channel: selectedAudioInputChannel) { [weak self] value in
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
            if !createdIDs.isEmpty { refreshLibraryStorage() }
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
        let segments = TranscriptQualityFilter.markingPathologicalRepetitions(from: generated)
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
        clearProjectMediaState()
        Task { await projectWriter.clear() }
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
        guard selection != nil else { return }
        transcribe(range: nil)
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
        let selectedDiarizationSensitivity = diarizationSensitivity
        let selectedAudioInputChannel = audioInputChannel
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
                let samples = try await decoder.decode(selection, range: range, channel: selectedAudioInputChannel) { value in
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
                var recognizedSegments = TranscriptQualityFilter.markingPathologicalRepetitions(from: result.segments)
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
                    recognizedSegments = DiarizationService.mapping(reconciled, to: recognizedSegments).segments
                } else if useDiarization && nativeSpeakers.isEmpty && selectedModel.engine != .nemotron {
                    guard #available(macOS 15.0, *) else { throw TranscriptCoreError.invalidSetting("Speaker diarization requires macOS 15 or newer.") }
                    if let reason = diarizationUnavailableReason { throw TranscriptCoreError.invalidSetting(reason) }
                    statusMessage = "Detecting speakers locally."
                    updateDiagnostic(diagnosticID, component: .diarization, stage: .diarization)
                    var diarization = try await DiarizationService.process(
                        samples: samples, modelDirectory: diarizationModelDirectory,
                        sensitivity: selectedDiarizationSensitivity, timeOffset: range?.start ?? 0
                    )
                    if let range, let existing = currentDocument {
                        diarization = DiarizationService.reconciling(diarization, replacing: range, in: existing)
                    }
                    detectedSpeakers = diarization.speakers
                    recognizedSegments = DiarizationService.mapping(diarization, to: recognizedSegments).segments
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
                let reviewCounts = recognizedSegments.reduce(into: (speaker: 0, text: 0)) { counts, segment in
                    if segment.speakerID == nil && segment.speakerAssignmentConfidence != nil { counts.speaker += 1 }
                    if segment.transcriptionNeedsReview { counts.text += 1 }
                }
                let readyMessage = result.detectedLanguage.map { "Transcript ready · \($0)" } ?? "Transcript ready."
                if reviewCounts.speaker > 0 || reviewCounts.text > 0 {
                    var notices: [String] = []
                    if reviewCounts.speaker > 0 { notices.append("\(reviewCounts.speaker) speaker labels need review") }
                    if reviewCounts.text > 0 { notices.append("\(reviewCounts.text) repeated text segments need review") }
                    statusMessage = readyMessage + " · " + notices.joined(separator: "; ")
                } else {
                    statusMessage = readyMessage
                }
                if range == nil { refreshLibraryStorage() }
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
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
        do {
            pendingProjectSave?.cancel()
            releaseProjectScope()
            currentProjectURL = nil
            isProjectDirty = false
            clearProjectMediaState()
            Task { await projectWriter.clear() }
            resetPlayer()
            transcriptFilterState = TranscriptFilterState()
            transcriptSortDescriptor = TranscriptSortDescriptor()
            currentDocument = try transcriptStore?.load(id: id)
            try? transcriptStore?.recordOpened(id: id)
            refreshLibrary()
            if let document = currentDocument {
                transcript = Transcript(rawText: document.segments.map(\.rawText).joined(separator: "\n"), editedText: document.activeText, detectedLanguage: document.detectedLanguage)
                selection = document.audioAssetID.flatMap { try? transcriptStore?.audioURL(assetID: $0) }.flatMap { $0 }.flatMap { url in
                    try? AudioSelection(url: url, displayName: document.sourceFilename, byteCount: Int64(url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0), duration: document.duration)
                }
                if let selection {
                    loadWaveform(for: selection)
                    refreshAudioInputChannelInfo(for: selection, documentID: document.id)
                } else { waveformSamples = [] }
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
        refreshLibrary()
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
        let name = libraryRenameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200 else {
            show(TranscriptCoreError.invalidSetting("Library names must contain 1–200 characters."))
            return
        }
        do {
            guard let store = transcriptStore else { return }
            let before = try libraryUndoSnapshots([id], from: store)
            try transcriptStore?.rename(id: id, to: name)
            cancelLibraryRename()
            refreshLibrary()
            statusMessage = "Renamed Library entry."
            let after = try libraryUndoSnapshots([id], from: store)
            registerLibraryEntrySnapshots(name: "Rename Library Entry", before: before, after: after)
        } catch { show(error) }
    }

    func toggleFavoriteForLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty, let store = transcriptStore else { return }
        let before: [LibraryEntryUndoSnapshot]
        do { before = try libraryUndoSnapshots(Array(ids), from: store) }
        catch { show(error); return }
        let shouldFavorite = ids.contains { id in library.first(where: { $0.id == id })?.isFavorite == false }
        performLibraryMutation(status: shouldFavorite ? "Added to Favorites." : "Removed from Favorites.") { store in
            for id in ids { try store.setFavorite(shouldFavorite, for: id) }
        } onSuccess: { [weak self] in
            guard let self, let after = try? self.libraryUndoSnapshots(Array(ids), from: store) else { return }
            self.registerLibraryEntrySnapshots(name: shouldFavorite ? "Favorite Library Entries" : "Unfavorite Library Entries",
                                               before: before, after: after)
        }
    }

    func togglePinnedForLibrarySelection() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty, let store = transcriptStore else { return }
        let before: [LibraryEntryUndoSnapshot]
        do { before = try libraryUndoSnapshots(Array(ids), from: store) }
        catch { show(error); return }
        let wasPinned = ids.contains { id in library.first(where: { $0.id == id })?.isPinned == true }
        do {
            try store.setPinned(!wasPinned, for: Array(ids))
            refreshLibrary()
            statusMessage = wasPinned ? "Unpinned Library entries." : "Pinned Library entries."
            let after = try libraryUndoSnapshots(Array(ids), from: store)
            registerLibraryEntrySnapshots(name: wasPinned ? "Unpin Library Entries" : "Pin Library Entries",
                                          before: before, after: after)
        } catch { show(error) }
    }

    func promptToSaveLibraryView() {
        let alert = NSAlert()
        alert.messageText = "Save Smart Collection"
        alert.informativeText = "Save the current Library filters as a reusable view."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Collection name"
        alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        saveCurrentSmartCollection(named: field.stringValue)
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
                guard let active = try? libraryUndoSnapshots(created, from: store) else { return }
                let now = Date()
                let trashed = active.map { snapshot in var copy = snapshot; copy.trashedAt = now; return copy }
                registerLibraryEntrySnapshots(name: "Duplicate Library Entries", before: trashed, after: active)
            } catch { self?.isLibraryOperationInProgress = false; self?.show(error) }
        }
    }

    func moveLibrarySelectionToTrash() {
        let ids = effectiveLibrarySelection
        guard !ids.isEmpty, let store = transcriptStore else { return }
        let before: [LibraryEntryUndoSnapshot]
        do { before = try libraryUndoSnapshots(Array(ids), from: store) }
        catch { show(error); return }
        let move: () -> Void = { [weak self] in
            self?.performLibraryMutation(status: ids.count == 1 ? "Moved entry to Trash." : "Moved \(ids.count) entries to Trash.") { store in
                for id in ids { try store.moveToTrash(id: id) }
            } onSuccess: { [weak self] in
                guard let self, let after = try? self.libraryUndoSnapshots(Array(ids), from: store) else { return }
                self.registerLibraryEntrySnapshots(name: "Move Library Entries to Trash", before: before, after: after)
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
        guard !ids.isEmpty, let store = transcriptStore else { return }
        let before: [LibraryEntryUndoSnapshot]
        do { before = try libraryUndoSnapshots(Array(ids), from: store) }
        catch { show(error); return }
        performLibraryMutation(status: ids.count == 1 ? "Restored entry." : "Restored \(ids.count) entries.") { store in
            for id in ids { try store.restore(id: id) }
        } onSuccess: { [weak self] in
            guard let self, let after = try? self.libraryUndoSnapshots(Array(ids), from: store) else { return }
            self.registerLibraryEntrySnapshots(name: "Restore Library Entries", before: before, after: after)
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
            self?.undoHistory.removeEntries(affecting: Set(ids))
            self?.persistProjectUndoHistory()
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
            self?.undoHistory.removeAll()
            self?.persistProjectUndoHistory()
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
            undoHistory.removeAll()
            persistProjectUndoHistory()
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
            let sharedAudioEntries = try store.entriesUsingSameAudio(as: id)
            presentedLibraryDetails = LibraryDetails(
                id: info.id, name: info.name, sourceFilename: info.sourceFilename,
                duration: info.duration, createdAt: info.createdAt, updatedAt: info.updatedAt,
                detectedLanguage: info.detectedLanguage, modelID: info.modelID,
                speakerNames: info.speakerNames, segmentCount: info.segmentCount,
                audioURL: info.audioURL.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
                audioSize: info.audioSize,
                isFavorite: info.isFavorite, trashedAt: info.trashedAt,
                metadata: info.metadata, tags: info.tags, collections: info.collections,
                audioSampleRate: info.audioSampleRate, audioChannels: info.audioChannels,
                audioBitDepth: info.audioBitDepth, audioCodec: info.audioCodec,
                sharedAudioEntryCount: sharedAudioEntries.count,
                sharedAudioEntryNames: sharedAudioEntries.map(\.title)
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
        var count = 0
        if !transcriptFilterState.speakerIDs.isEmpty { count += 1 }
        if !transcriptFilterState.excludedSpeakerIDs.isEmpty { count += 1 }
        if transcriptFilterState.includesUnassignedSpeaker { count += 1 }
        if transcriptFilterState.favoritesOnly { count += 1 }
        if transcriptFilterState.status != .all { count += 1 }
        if transcriptFilterState.overlappingSpeechOnly { count += 1 }
        if transcriptFilterState.approximateTimingOnly { count += 1 }
        if transcriptFilterState.selectedRangeOnly { count += 1 }
        if transcriptFilterState.timeRange != nil { count += 1 }
        if transcriptFilterState.minimumDuration != nil || transcriptFilterState.maximumDuration != nil { count += 1 }
        if transcriptFilterState.textEditStatus != .all { count += 1 }
        if transcriptFilterState.hiddenFillersOnly { count += 1 }
        if transcriptFilterState.missingWordTimingOnly { count += 1 }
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

    func setTranscriptRangeAndDurationFilters(
        timeRange: TranscriptTimeRange?, minimumDuration: Double?, maximumDuration: Double?
    ) {
        var updated = transcriptFilterState
        updated.timeRange = timeRange
        updated.minimumDuration = minimumDuration
        updated.maximumDuration = maximumDuration
        transcriptFilterState = updated
    }

    @discardableResult
    func saveTranscriptFilterPreset(named name: String) -> Bool {
        let cleanedName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !cleanedName.isEmpty else { return false }
        let before = transcriptFilterPresets
        var preset = TranscriptFilterPreset(
            name: cleanedName,
            filterState: transcriptFilterState,
            searchOptions: transcriptSearchOptions,
            sortDescriptor: transcriptSortDescriptor
        )
        if let existingIndex = transcriptFilterPresets.firstIndex(where: {
            $0.name.localizedCaseInsensitiveCompare(cleanedName) == .orderedSame
        }) {
            preset.id = transcriptFilterPresets[existingIndex].id
            transcriptFilterPresets[existingIndex] = preset
        } else {
            transcriptFilterPresets.append(preset)
            transcriptFilterPresets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        persistTranscriptFilterPresets()
        registerSettingChange(
            name: "Save Transcript Filter Preset", oldValue: before, newValue: transcriptFilterPresets,
            persistentPayload: .setting(.transcriptFilterPresets(before, transcriptFilterPresets)), scope: .application
        ) { $0.transcriptFilterPresets = $1 }
        statusMessage = "Saved filter preset: \(cleanedName)."
        return true
    }

    func applyTranscriptFilterPreset(_ preset: TranscriptFilterPreset) {
        var filter = preset.filterState
        if let speakers = currentDocument?.speakers {
            let validIDs = Set(speakers.map(\.id))
            filter.speakerIDs.formIntersection(validIDs)
            filter.excludedSpeakerIDs.formIntersection(validIDs)
        }
        if let duration = currentDocument?.duration,
           let range = filter.timeRange,
           (try? range.validated(duration: duration)) == nil {
            filter.timeRange = nil
        }
        transcriptFilterState = filter
        transcriptSearchOptions = preset.searchOptions
        transcriptSortDescriptor = preset.sortDescriptor
    }

    func deleteTranscriptFilterPreset(_ id: UUID) {
        let before = transcriptFilterPresets
        transcriptFilterPresets.removeAll { $0.id == id }
        guard before != transcriptFilterPresets else { return }
        persistTranscriptFilterPresets()
        registerSettingChange(
            name: "Delete Transcript Filter Preset", oldValue: before, newValue: transcriptFilterPresets,
            persistentPayload: .setting(.transcriptFilterPresets(before, transcriptFilterPresets)), scope: .application
        ) { $0.transcriptFilterPresets = $1 }
    }

    private func persistTranscriptFilterPresets() {
        guard let data = try? JSONEncoder().encode(transcriptFilterPresets) else { return }
        UserDefaults.standard.set(data, forKey: Self.transcriptFilterPresetsDefaultsKey)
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

    func toggleExcludedTranscriptSpeakerFilter(_ id: UUID) {
        if transcriptFilterState.excludedSpeakerIDs.contains(id) {
            transcriptFilterState.excludedSpeakerIDs.remove(id)
        } else {
            transcriptFilterState.excludedSpeakerIDs.insert(id)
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
            transcriptFilterCounts = TranscriptFilterCounts()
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
                transcriptFilterCounts = evaluation.filterCounts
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
                transcriptFilterCounts = evaluation.filterCounts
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
        document.segments[index].transcriptionNeedsReview = false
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
        guard hideFillers != hidden || currentDocument?.segments.contains(where: { $0.fillersHidden != hidden }) == true else { return }
        let scope = currentDocument.map { StudioUndoScope.document($0.id) } ?? .workspace(nil)
        let transaction = undoHistory.beginTransaction(name: hidden ? "Hide Filler Words" : "Show Filler Words", scope: scope)
        hideFillers = hidden
        mutateDocument(hidden ? "Hide Filler Words" : "Show Filler Words") { document in
            for index in document.segments.indices { document.segments[index].fillersHidden = hidden }
        }
        do {
            try undoHistory.commitTransaction(transaction)
            persistProjectUndoHistory()
            refreshUndoPresentation()
        } catch { show(error) }
    }

    func applyPreset(_ preset: DecodingPreset) {
        let old = decodingOptions
        guard old != preset.options else { return }
        suppressUndoRegistration = true
        decodingPreset = preset
        decodingOptions = preset.options
        suppressUndoRegistration = false
        if var document = currentDocument {
            document.decodingOptions = preset.options
            persist(document)
        }
        registerSettingChange(name: "Change Decoding Preset", oldValue: old, newValue: preset.options,
                              persistentPayload: .setting(.decodingOptions(old, preset.options))) { model, options in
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
        if currentDocument != nil, librarySessionHasChanges || transcriptIsDirty {
            requestCloseCurrentEntry { [weak self] in self?.openProject(url) }
            return
        }
        let scoped = url.startAccessingSecurityScopedResource()
        let needsPassphrase: Bool
        do { needsPassphrase = try WhisperBridgeProjectStore.requiresPassphrase(at: url) }
        catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            show(error)
            return
        }
        let passphrase = needsPassphrase ? requestProjectPassphrase() : nil
        if needsPassphrase, passphrase == nil {
            if scoped { url.stopAccessingSecurityScopedResource() }
            return
        }
        let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectOpen)
        isProjectSaving = true
        Task { [weak self] in
            guard let self else { if scoped { url.stopAccessingSecurityScopedResource() }; return }
            do {
                var snapshot = try await Task.detached(priority: .utility) {
                    try WhisperBridgeProjectStore.open(from: url, into: transcriptStore, passphrase: passphrase)
                }.value
                await projectWriter.establish(url: url, revision: snapshot.revision, keyData: snapshot.encryptionKeyData,
                                              mediaSourceIDs: snapshot.mediaSourceIDs, mediaStorage: snapshot.mediaStorage)
                let encryptionKeyData = snapshot.encryptionKeyData
                var relinkedAny = false
                for sourceID in snapshot.missingLinkedMediaSourceIDs {
                    let sourceName = snapshot.document.audioTimeline?.sources.first(where: { $0.id == sourceID })?.displayName ?? snapshot.document.sourceFilename
                    let panel = NSOpenPanel()
                    panel.title = "Relink \(sourceName)"
                    panel.prompt = "Relink Audio"
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    guard panel.runModal() == .OK, let mediaURL = panel.url else { continue }
                    let mediaScoped = mediaURL.startAccessingSecurityScopedResource()
                    do {
                        try await projectWriter.relinkMedia(sourceID: sourceID, to: mediaURL, projectURL: url)
                        relinkedAny = true
                    } catch {
                        if mediaScoped { mediaURL.stopAccessingSecurityScopedResource() }
                        throw error
                    }
                    if mediaScoped { mediaURL.stopAccessingSecurityScopedResource() }
                }
                if relinkedAny {
                    snapshot = try await Task.detached(priority: .utility) {
                        try WhisperBridgeProjectStore.open(from: url, into: transcriptStore, encryptionKeyData: encryptionKeyData)
                    }.value
                    await projectWriter.establish(url: url, revision: snapshot.revision, keyData: snapshot.encryptionKeyData,
                                                  mediaSourceIDs: snapshot.mediaSourceIDs, mediaStorage: snapshot.mediaStorage)
                }
                releaseProjectScope()
                projectScopedURL = url
                hasProjectScopedAccess = scoped
                currentProjectURL = url
                applyProject(snapshot)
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

    private func requestProjectPassphrase() -> String? {
        let alert = NSAlert()
        alert.messageText = "Unlock WhisperBridge Project"
        alert.informativeText = "Enter the project passphrase. It is kept in memory only while the project is open."
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Open Project")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    func restoreProjectVersion() {
        guard let url = currentProjectURL else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let versions = try await projectWriter.history(url: url)
                guard !versions.isEmpty else { statusMessage = "No recovery versions are available yet."; return }
                let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 360, height: 26), pullsDown: false)
                let formatter = DateFormatter()
                formatter.dateStyle = .medium; formatter.timeStyle = .short
                for version in versions {
                    popup.addItem(withTitle: "\(formatter.string(from: version.createdAt)) · \(version.segmentCount) segments · \(version.title)")
                }
                let alert = NSAlert()
                alert.messageText = "Restore a Project Version"
                alert.informativeText = "The selected version will replace the current transcript and workspace. The current version will remain in recovery history."
                alert.accessoryView = popup
                alert.addButton(withTitle: "Restore Version")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn,
                      versions.indices.contains(popup.indexOfSelectedItem) else { return }
                let selected = versions[popup.indexOfSelectedItem]
                var snapshot = try await projectWriter.restoreHistoryItem(selected.id, url: url)
                snapshot.mediaAssetIDs = projectMediaAssetIDs
                if let currentDocument {
                    preserveLocalMediaReferences(from: currentDocument, in: &snapshot.document)
                    snapshot.missingMediaSourceIDs = missingProjectMediaSourceIDs
                    snapshot.missingLinkedMediaSourceIDs = missingLinkedProjectMediaSourceIDs
                }
                applyProject(snapshot)
                isProjectDirty = false
                captureLibrarySessionSnapshot()
                statusMessage = "Restored project version from \(formatter.string(from: selected.createdAt))."
            } catch { show(error) }
        }
    }

    func relinkProjectAudio() {
        guard let url = currentProjectURL, !missingProjectMediaSourceIDs.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let sourceIDs = missingProjectMediaSourceIDs.sorted { $0.uuidString < $1.uuidString }
                for sourceID in sourceIDs {
                    let sourceName = currentDocument?.audioTimeline?.sources.first(where: { $0.id == sourceID })?.displayName
                        ?? currentDocument?.sourceFilename ?? "audio source"
                    let panel = NSOpenPanel()
                    panel.title = "Relink \(sourceName)"
                    panel.prompt = "Relink Audio"
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    guard panel.runModal() == .OK, let mediaURL = panel.url else { return }
                    let scoped = mediaURL.startAccessingSecurityScopedResource()
                    do { try await projectWriter.relinkMedia(sourceID: sourceID, to: mediaURL, projectURL: url) }
                    catch { if scoped { mediaURL.stopAccessingSecurityScopedResource() }; throw error }
                    if scoped { mediaURL.stopAccessingSecurityScopedResource() }
                }
                guard let transcriptStore else { return }
                let snapshot = try await projectWriter.open(url: url, into: transcriptStore)
                applyProject(snapshot)
                isProjectDirty = false
                captureLibrarySessionSnapshot()
                statusMessage = "Relinked project audio."
            } catch { show(error) }
        }
    }

    func saveProject() {
        guard currentDocument != nil else { return }
        guard currentProjectURL != nil else { saveProjectAs(); return }
        scheduleProjectAutosave(immediate: true, checkpoint: true)
    }

    func saveProjectAs() {
        guard let document = currentDocument else { return }
        let panel = NSSavePanel()
        panel.title = "Save WhisperBridge Project"
        panel.prompt = "Save Project"
        panel.nameFieldStringValue = "\(document.title).whisperbridge"
        panel.allowedContentTypes = [.whisperBridgeProject]
        panel.canCreateDirectories = true
        let options = ProjectSaveOptionsAccessory(frame: NSRect(x: 0, y: 0, width: 360, height: 145))
        panel.accessoryView = options
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        if !options.isPassphraseValid {
            show(WhisperBridgeProjectError.invalidPassphrase)
            return
        }
        let scoped = destination.startAccessingSecurityScopedResource()
        let workspace = projectWorkspaceState()
        let mediaURLs: [UUID: URL]
        do {
            mediaURLs = options.mediaStorage == .transcriptOnly ? [:] : try projectMediaURLs(for: document)
        } catch {
            if scoped { destination.stopAccessingSecurityScopedResource() }
            show(error); return
        }
        let undoHistoryState = undoHistory.persistentStateSnapshot()
        let mediaStorage = options.mediaStorage
        let passphrase = options.passphrase
        let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectSave)
        isProjectSaving = true
        projectRevision += 1
        let revision = projectRevision
        Task { [weak self] in
            guard let self else { if scoped { destination.stopAccessingSecurityScopedResource() }; return }
            do {
                let context = try await Task.detached(priority: .utility) {
                    let undoHistoryData = try encodePersistentUndoHistory(undoHistoryState)
                    return try WhisperBridgeProjectStore.create(document: document, workspace: workspace, mediaURLs: mediaURLs,
                                                                at: destination, mediaStorage: mediaStorage,
                                                                passphrase: passphrase, undoHistoryData: undoHistoryData)
                }.value
                releaseProjectScope()
                projectScopedURL = destination
                hasProjectScopedAccess = scoped
                currentProjectURL = destination
                await projectWriter.establish(url: destination, revision: context.revision, keyData: context.encryptionKeyData,
                                              mediaSourceIDs: context.mediaSourceIDs, mediaStorage: mediaStorage)
                projectMediaSourceIDs = context.mediaSourceIDs
                projectMediaStorage = mediaStorage
                if let timeline = document.audioTimeline {
                    projectMediaAssetIDs = Dictionary(uniqueKeysWithValues: timeline.sources.compactMap { source in
                        source.assetID.map { (source.id, $0) }
                    })
                } else if let assetID = document.audioAssetID {
                    projectMediaAssetIDs = [document.id: assetID]
                } else {
                    projectMediaAssetIDs = [:]
                }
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
        do {
            guard let store = transcriptStore else { return }
            libraryCollections = try store.collections()
            libraryTags = try store.tags()
            librarySavedSearches = try store.savedSearches()
            var query = selectedLibrarySavedSearchID.flatMap { id in librarySavedSearches.first(where: { $0.id == id })?.query }
                ?? LibraryQuery(sort: librarySort)
            query.scope = libraryScope
            if !libraryFilterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query.searchText = libraryFilterText }
            query.favoritesOnly = query.favoritesOnly || libraryView == .favorites
            query.pinnedOnly = query.pinnedOnly || libraryView == .pinned
            query.recentOnly = query.recentOnly || libraryView == .recent
            query.collectionID = selectedLibraryCollectionID ?? query.collectionID
            query.tagID = libraryTagFilter ?? query.tagID
            query.workflowStatus = libraryWorkflowFilter ?? query.workflowStatus
            if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query.contentText = searchText }
            if !speakerSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { query.speakerText = speakerSearch }
            let languageFilter = libraryLanguageFilter.trimmingCharacters(in: .whitespacesAndNewlines)
            if !languageFilter.isEmpty { query.language = languageFilter }
            if let minimum = Double(libraryMinimumDuration), minimum.isFinite, minimum >= 0 { query.minimumDuration = minimum }
            if let maximum = Double(libraryMaximumDuration), maximum.isFinite, maximum >= 0 { query.maximumDuration = maximum }
            query.hasManagedAudio = libraryAudioAvailabilityFilter ?? query.hasManagedAudio
            query.sort = libraryView == .recent
                ? LibrarySortDescriptor(field: .lastOpenedAt, direction: .descending)
                : librarySort
            library = try store.list(query)
            let visible = Set(library.map(\.id))
            selectedLibraryIDs.formIntersection(visible)
        } catch { show(error) }
    }

    private var currentLibraryQuery: LibraryQuery {
        var query = LibraryQuery(
            scope: libraryScope, searchText: libraryFilterText, contentText: searchText, speakerText: speakerSearch,
            favoritesOnly: libraryView == .favorites,
            pinnedOnly: libraryView == .pinned, recentOnly: libraryView == .recent,
            collectionID: selectedLibraryCollectionID, tagID: libraryTagFilter, workflowStatus: libraryWorkflowFilter,
            language: libraryLanguageFilter.isEmpty ? nil : libraryLanguageFilter,
            minimumDuration: Double(libraryMinimumDuration), maximumDuration: Double(libraryMaximumDuration),
            hasManagedAudio: libraryAudioAvailabilityFilter, sort: librarySort
        )
        query.minimumDuration = query.minimumDuration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        query.maximumDuration = query.maximumDuration.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        return query
    }

    func saveCurrentSmartCollection(named name: String) {
        guard let store = transcriptStore else { return }
        do {
            let saved = try store.saveSearch(name: name, query: currentLibraryQuery)
            registerLibraryChange(name: "Save Smart Collection", persistentPayload: .library(.savedSearch(before: nil, after: saved)), undo: { store in
                try store.deleteSavedSearch(id: saved.id)
            }, redo: { store in
                try store.restoreSavedSearch(saved)
            })
            selectedLibrarySavedSearchID = saved.id
            statusMessage = "Saved Library view."
            refreshLibrary()
        } catch { show(error) }
    }

    func deleteSmartCollection(_ id: UUID) {
        guard let store = transcriptStore else { return }
        do {
            guard let saved = try store.savedSearches().first(where: { $0.id == id }) else { return }
            try store.deleteSavedSearch(id: id)
            registerLibraryChange(name: "Delete Smart Collection", persistentPayload: .library(.savedSearch(before: saved, after: nil)), undo: { store in
                try store.restoreSavedSearch(saved)
            }, redo: { store in
                try store.deleteSavedSearch(id: id)
            })
            if selectedLibrarySavedSearchID == id { selectedLibrarySavedSearchID = nil }
            refreshLibrary()
        } catch { show(error) }
    }

    func renameSmartCollection(_ id: UUID, to name: String) {
        guard let store = transcriptStore,
              let saved = librarySavedSearches.first(where: { $0.id == id }) else { return }
        do {
            let updated = try store.saveSearch(name: name, query: saved.query, id: id)
            registerLibraryChange(name: "Rename Smart Collection", persistentPayload: .library(.savedSearch(before: saved, after: updated)), undo: { store in
                try store.restoreSavedSearch(saved)
            }, redo: { store in
                try store.restoreSavedSearch(updated)
            })
            refreshLibrary()
        } catch { show(error) }
    }

    func createLibraryCollection(named name: String) {
        guard let store = transcriptStore else { return }
        do {
            let collection = try store.createCollection(name: name)
            let snapshot = LibraryCollectionUndoSnapshot(collection: collection, transcriptIDs: [])
            registerLibraryChange(name: "Create Library Collection", persistentPayload: .library(.collection(before: nil, after: snapshot)), undo: { store in
                try store.deleteCollection(id: collection.id)
            }, redo: { store in
                try store.restoreCollectionUndoSnapshot(snapshot)
            })
            selectedLibraryCollectionID = collection.id
            statusMessage = "Created Library collection."
            refreshLibrary()
        } catch { show(error) }
    }

    func createLibraryTag(named name: String) {
        guard let store = transcriptStore else { return }
        do {
            let tag = try store.createTag(name: name)
            let snapshot = LibraryTagUndoSnapshot(tag: tag, transcriptIDs: [])
            registerLibraryChange(name: "Create Library Tag", persistentPayload: .library(.tag(before: nil, after: snapshot)), undo: { store in
                try store.deleteTag(id: tag.id)
            }, redo: { store in
                try store.restoreTagUndoSnapshot(snapshot)
            })
            refreshLibrary()
        } catch { show(error) }
    }

    func renameLibraryCollection(_ id: UUID, to name: String) {
        guard let store = transcriptStore else { return }
        do {
            guard let before = try store.collectionUndoSnapshot(id: id) else { return }
            try store.renameCollection(id: id, to: name)
            guard let after = try store.collectionUndoSnapshot(id: id) else { return }
            registerLibraryChange(name: "Rename Library Collection", persistentPayload: .library(.collection(before: before, after: after)), undo: { store in
                try store.restoreCollectionUndoSnapshot(before)
            }, redo: { store in
                try store.restoreCollectionUndoSnapshot(after)
            })
            refreshLibrary()
        }
        catch { show(error) }
    }

    func deleteLibraryCollection(_ id: UUID) {
        guard let store = transcriptStore else { return }
        do {
            guard let before = try store.collectionUndoSnapshot(id: id) else { return }
            try store.deleteCollection(id: id)
            registerLibraryChange(name: "Delete Library Collection", persistentPayload: .library(.collection(before: before, after: nil)), undo: { store in
                try store.restoreCollectionUndoSnapshot(before)
            }, redo: { store in
                try store.deleteCollection(id: id)
            })
            if selectedLibraryCollectionID == id { selectedLibraryCollectionID = nil }
            refreshLibrary()
        } catch { show(error) }
    }

    func renameLibraryTag(_ id: UUID, to name: String) {
        guard let store = transcriptStore else { return }
        do {
            guard let before = try store.tagUndoSnapshot(id: id) else { return }
            try store.renameTag(id: id, to: name)
            guard let after = try store.tagUndoSnapshot(id: id) else { return }
            registerLibraryChange(name: "Rename Library Tag", persistentPayload: .library(.tag(before: before, after: after)), undo: { store in
                try store.restoreTagUndoSnapshot(before)
            }, redo: { store in
                try store.restoreTagUndoSnapshot(after)
            })
            refreshLibrary()
        }
        catch { show(error) }
    }

    func deleteLibraryTag(_ id: UUID) {
        guard let store = transcriptStore else { return }
        do {
            guard let before = try store.tagUndoSnapshot(id: id) else { return }
            try store.deleteTag(id: id)
            registerLibraryChange(name: "Delete Library Tag", persistentPayload: .library(.tag(before: before, after: nil)), undo: { store in
                try store.restoreTagUndoSnapshot(before)
            }, redo: { store in
                try store.deleteTag(id: id)
            })
            if libraryTagFilter == id { libraryTagFilter = nil }
            refreshLibrary()
        } catch { show(error) }
    }

    func applyLibraryOrganization(
        ids: [UUID], collectionIDs: Set<UUID>, tagIDs: Set<UUID>,
        workflowStatus: LibraryWorkflowStatus?, pinned: Bool?, renameTemplate: String,
        customFieldKey: String? = nil, customFieldValue: String? = nil
    ) {
        guard let store = transcriptStore, !ids.isEmpty, !isLibraryOperationInProgress else { return }
        let before: [LibraryEntryUndoSnapshot]
        do { before = try libraryUndoSnapshots(ids, from: store) }
        catch { show(error); return }
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let template = renameTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
                    var renames: [UUID: String] = [:]
                    if !template.isEmpty {
                        for (index, id) in ids.enumerated() {
                            guard let info = try store.entryInfo(id: id) else { continue }
                            let date = DateFormatter.localizedString(from: info.createdAt, dateStyle: .short, timeStyle: .none)
                            let name = template
                                .replacingOccurrences(of: "{name}", with: info.name)
                                .replacingOccurrences(of: "{index}", with: String(index + 1))
                                .replacingOccurrences(of: "{date}", with: date)
                            renames[id] = name
                        }
                    }
                    try store.organizeEntries(
                        ids, collectionIDs: collectionIDs, tagIDs: tagIDs,
                        workflowStatus: workflowStatus, pinned: pinned,
                        customFieldKey: customFieldKey, customFieldValue: customFieldValue,
                        renames: renames
                    )
                }.value
                guard let self else { return }
                isLibraryOperationInProgress = false
                libraryOperationProgress = 1
                selectedLibraryIDs = Set(ids)
                statusMessage = "Updated \(ids.count) Library \(ids.count == 1 ? "entry" : "entries")."
                refreshLibrary()
                let after = try libraryUndoSnapshots(ids, from: store)
                registerLibraryEntrySnapshots(name: "Organize Library Entries", before: before, after: after)
            } catch {
                self?.isLibraryOperationInProgress = false
                self?.show(error)
            }
        }
    }

    func updateLibraryMetadata(id: UUID, metadata: LibraryEntryMetadata, tagIDs: Set<UUID>, collectionIDs: Set<UUID>) {
        guard let store = transcriptStore else { return }
        do {
            let before = try libraryUndoSnapshots([id], from: store)
            try store.updateLibraryMetadata(id: id, metadata: metadata)
            try store.setTags(tagIDs, for: [id])
            try store.setCollections(collectionIDs, for: [id])
            let after = try libraryUndoSnapshots([id], from: store)
            registerLibraryEntrySnapshots(name: "Edit Library Metadata", before: before, after: after)
            refreshLibrary()
            if presentedLibraryDetails?.id == id { showLibraryInfo(id) }
        } catch { show(error) }
    }

    func refreshLibraryStorage() {
        guard let store = transcriptStore else { return }
        Task { [weak self] in
            do {
                let summary = try await Task.detached(priority: .utility) { try store.storageSummary() }.value
                self?.libraryStorageSummary = summary
            } catch { self?.show(error) }
        }
    }

    func cleanupOrphanedLibraryAudio() {
        guard let store = transcriptStore, canManageLibraryStorage else { return }
        let count = libraryStorageSummary?.orphanedAssetCount ?? 0
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Remove \(count) Unreferenced Audio \(count == 1 ? "File" : "Files")?"
        alert.informativeText = "Only regular files in the Library’s managed audio folder that no transcript references will be removed. Source recordings and exports are not affected."
        alert.addButton(withTitle: "Remove Files")
        alert.addButton(withTitle: "Cancel")
        guard count > 0, alert.runModal() == .alertFirstButtonReturn else { return }
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            do {
                let removed = try await Task.detached(priority: .utility) { try store.cleanupOrphanedAudioFiles() }.value
                self?.statusMessage = "Removed \(removed) unreferenced managed audio \(removed == 1 ? "file" : "files")."
                self?.libraryOperationProgress = 1
                self?.refreshLibraryStorage()
            } catch { self?.show(error) }
            self?.isLibraryOperationInProgress = false
            self?.libraryOperationTask = nil
        }
    }

    func backupLibrary() {
        guard let store = transcriptStore, canManageLibraryStorage else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder for the Library Backup"
        panel.prompt = "Save Backup Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let scoped = parent.startAccessingSecurityScopedResource()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = "WhisperBridge Library Backup \(formatter.string(from: Date()))"
        let destination = parent.appending(path: name, directoryHint: .isDirectory)
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            defer { if scoped { parent.stopAccessingSecurityScopedResource() } }
            do {
                try await Task.detached(priority: .utility) { try store.createBackup(at: destination) }.value
                self?.libraryOperationProgress = 1
                self?.statusMessage = "Created a verified Library backup."
            } catch { self?.show(error) }
            self?.isLibraryOperationInProgress = false
            self?.libraryOperationTask = nil
        }
    }

    func restoreLibraryBackup() {
        guard let store = transcriptStore, canManageLibraryStorage else { return }
        let panel = NSOpenPanel()
        panel.title = "Choose a WhisperBridge Library Backup"
        panel.prompt = "Restore as Copies"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let backup = panel.url else { return }
        let scoped = backup.startAccessingSecurityScopedResource()
        isLibraryOperationInProgress = true
        libraryOperationProgress = 0
        libraryOperationTask = Task { [weak self] in
            defer { if scoped { backup.stopAccessingSecurityScopedResource() } }
            do {
                let count = try await Task.detached(priority: .utility) { try store.restoreBackup(from: backup) }.value
                self?.libraryOperationProgress = 1
                self?.statusMessage = "Restored \(count) Library \(count == 1 ? "entry" : "entries") as copies."
                self?.refreshLibrary()
                self?.refreshLibraryStorage()
            } catch { self?.show(error) }
            self?.isLibraryOperationInProgress = false
            self?.libraryOperationTask = nil
        }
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
                refreshLibraryStorage()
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
        persistentPayload: StudioUndoPayload? = nil,
        affectedIDs: Set<UUID> = [],
        scope: StudioUndoScope = .library,
        undo: @escaping @Sendable (TranscriptStore) throws -> Void,
        redo: @escaping @Sendable (TranscriptStore) throws -> Void
    ) {
        guard !suppressUndoRegistration, let store = transcriptStore else { return }
        if case .library = scope { activateUndoContext(.library) }
        else { activateUndoContext(.document) }
        undoHistory.register(.init(
            scope: scope,
            affectedIDs: affectedIDs.union(persistentPayload?.affectedIDs ?? []),
            name: name,
            cost: cost,
            coalescingKey: nil,
            persistentPayload: persistentPayload.flatMap(encodeUndoPayload),
            undo: { @MainActor [weak self] in
                try await Task.detached(priority: .userInitiated) { try undo(store) }.value
                self?.refreshLibrary()
            },
            redo: { @MainActor [weak self] in
                try await Task.detached(priority: .userInitiated) { try redo(store) }.value
                self?.refreshLibrary()
            }
        ))
        persistProjectUndoHistory()
        refreshUndoPresentation()
    }

    private func registerCreatedLibraryEntries(_ ids: [UUID], name: String) {
        guard !ids.isEmpty else { return }
        guard let store = transcriptStore,
              let active = try? libraryUndoSnapshots(ids, from: store), !active.isEmpty else { return }
        let now = Date()
        let trashed = active.map { snapshot in
            var copy = snapshot
            copy.trashedAt = now
            return copy
        }
        let scope: StudioUndoScope = ids.count == 1 && currentDocument?.id == ids.first
            ? .document(ids[0]) : .library
        registerLibraryEntrySnapshots(name: name, before: trashed, after: active, scope: scope)
    }

    private func libraryUndoSnapshots(_ ids: [UUID], from store: TranscriptStore) throws -> [LibraryEntryUndoSnapshot] {
        try ids.sorted { $0.uuidString < $1.uuidString }.compactMap { id in
            guard let info = try store.entryInfo(id: id) else { return nil }
            return LibraryEntryUndoSnapshot(
                id: id, name: info.name, isFavorite: info.isFavorite, trashedAt: info.trashedAt,
                metadata: info.metadata, tagIDs: Set(info.tags.map(\.id)), collectionIDs: Set(info.collections.map(\.id))
            )
        }
    }

    private func registerLibraryEntrySnapshots(
        name: String,
        before: [LibraryEntryUndoSnapshot],
        after: [LibraryEntryUndoSnapshot],
        scope: StudioUndoScope = .library
    ) {
        guard before != after else { return }
        let ids = Set(before.map(\.id)).union(after.map(\.id))
        let payload = StudioUndoPayload.library(.entries(before: before, after: after))
        registerLibraryChange(
            name: name, cost: max(256, ids.count * 256), persistentPayload: payload, affectedIDs: ids, scope: scope,
            undo: { store in try store.restoreLibraryEntryUndoSnapshots(before) },
            redo: { store in try store.restoreLibraryEntryUndoSnapshots(after) }
        )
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
        let formats = RichTranscriptExportFormat.allCases
        let accessory = LibraryExportAccessory(formats: formats, presets: libraryExportPresets)
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let format = accessory.selectedFormat
        let includeAudio = accessory.includeAudio
        let filenameTemplate = accessory.filenameTemplate
        if !accessory.newPresetName.isEmpty {
            saveLibraryExportPreset(LibraryExportPreset(
                name: accessory.newPresetName, format: format, includeAudio: includeAudio,
                filenameTemplate: filenameTemplate
            ))
        }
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
                        let date = DateFormatter.localizedString(from: document.createdAt, dateStyle: .short, timeStyle: .none)
                        let filename = filenameTemplate
                            .replacingOccurrences(of: "{name}", with: displayNames[id] ?? document.title)
                            .replacingOccurrences(of: "{index}", with: String(index + 1))
                            .replacingOccurrences(of: "{date}", with: date)
                        let destination = Self.availableExportURL(
                            in: directory,
                            name: filename,
                            extension: format.rawValue
                        )
                        if format == .tst {
                            let audioURL = includeAudio ? try document.audioAssetID.flatMap { try store.audioURL(assetID: $0) } : nil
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

    private func saveLibraryExportPreset(_ preset: LibraryExportPreset) {
        let before = libraryExportPresets
        var values = libraryExportPresets.filter { $0.name.caseInsensitiveCompare(preset.name) != .orderedSame }
        values.insert(preset, at: 0)
        libraryExportPresets = Array(values.prefix(20))
        persistLibraryExportPresets()
        registerSettingChange(
            name: "Save Audio Export Preset", oldValue: before, newValue: libraryExportPresets,
            persistentPayload: .setting(.libraryExportPresets(before, libraryExportPresets)), scope: .application
        ) { $0.libraryExportPresets = $1 }
    }

    func deleteLibraryExportPreset(_ id: UUID) {
        let before = libraryExportPresets
        libraryExportPresets.removeAll { $0.id == id }
        guard before != libraryExportPresets else { return }
        persistLibraryExportPresets()
        registerSettingChange(
            name: "Delete Audio Export Preset", oldValue: before, newValue: libraryExportPresets,
            persistentPayload: .setting(.libraryExportPresets(before, libraryExportPresets)), scope: .application
        ) { $0.libraryExportPresets = $1 }
    }

    private func persistLibraryExportPresets() {
        guard let data = try? JSONEncoder().encode(libraryExportPresets) else { return }
        UserDefaults.standard.set(data, forKey: Self.libraryExportPresetsDefaultsKey)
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
        let payload = encodeUndoPayload(.document(patch))
        let payloadMerger: (@MainActor (Data, Data) -> Data?)?
        if coalescingKey == nil {
            payloadMerger = nil
        } else {
            payloadMerger = { first, latest in StudioUndoPayload.mergePersistentPayload(first, latest) }
        }
        let undoAction: @MainActor () async throws -> Void = { @MainActor [weak self] in
            guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
            try self.applyDocumentPatch(patch, useBefore: true)
        }
        let redoAction: @MainActor () async throws -> Void = { @MainActor [weak self] in
            guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
            try self.applyDocumentPatch(patch, useBefore: false)
        }
        history.register(StudioUndoHistory.Entry(
            scope: .document(patch.documentID),
            affectedIDs: [patch.documentID],
            name: name,
            cost: patch.estimatedCost,
            coalescingKey: coalescingKey,
            persistentPayload: payload,
            mergePersistentPayload: payloadMerger,
            undo: undoAction,
            redo: redoAction
        ))
        persistProjectUndoHistory()
        refreshUndoPresentation()
    }

    private func persistProjectUndoHistory() {
        guard currentProjectURL != nil, currentDocument != nil else { return }
        scheduleProjectAutosave()
    }

    private func restoreProjectUndoHistory(_ data: Data?, documentID: UUID) {
        let history = documentHistory(for: documentID)
        guard let data, let state = try? JSONDecoder().decode(StudioUndoHistory.PersistentState.self, from: data) else {
            history.removeAll()
            refreshUndoPresentation()
            return
        }
        history.restorePersistentState(state) { [weak self] record in
            guard let self, let payloads = Self.decodeUndoPayloadOperations(record.payload), !payloads.isEmpty else { return nil }
            let inferredDocumentID = payloads.compactMap(\.documentID).first ?? documentID
            let resolvedScope = record.scope ?? .document(inferredDocumentID)
            let affectedIDs = payloads.reduce(into: Set<UUID>()) { $0.formUnion($1.affectedIDs) }
            return StudioUndoHistory.Entry(
                scope: resolvedScope,
                affectedIDs: record.affectedIDs ?? affectedIDs,
                name: record.name,
                cost: record.cost,
                coalescingKey: nil,
                persistentPayload: record.payload,
                undo: { @MainActor [weak self] in
                    guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
                    try await self.applyUndoPayloads(payloads, useBefore: true)
                },
                redo: { @MainActor [weak self] in
                    guard let self else { throw TranscriptCoreError.invalidSetting("The workspace is no longer available.") }
                    try await self.applyUndoPayloads(payloads, useBefore: false)
                }
            )
        }
        refreshUndoPresentation()
    }

    private func encodeUndoPayload(_ payload: StudioUndoPayload) -> Data? {
        guard let operation = try? JSONEncoder().encode(payload) else { return nil }
        return try? JSONEncoder().encode(StudioUndoPayloadArchive(operations: [operation]))
    }

    private static func decodeUndoPayloadOperations(_ data: Data) -> [StudioUndoPayload]? {
        if let archive = try? JSONDecoder().decode(StudioUndoPayloadArchive.self, from: data),
           archive.version == StudioUndoPayloadArchive.currentVersion {
            guard !archive.operations.isEmpty else { return nil }
            let payloads = archive.operations.compactMap(decodeLegacyOrCurrentUndoPayload)
            return payloads.count == archive.operations.count ? payloads : nil
        }
        return decodeLegacyOrCurrentUndoPayload(data).map { [$0] }
    }

    private static func decodeLegacyOrCurrentUndoPayload(_ data: Data) -> StudioUndoPayload? {
        if let payload = try? JSONDecoder().decode(StudioUndoPayload.self, from: data) { return payload }
        if let patch = try? JSONDecoder().decode(DocumentPatch.self, from: data) { return .document(patch) }
        return nil
    }

    private func applyUndoPayload(_ payload: StudioUndoPayload, useBefore: Bool) async throws {
        switch payload {
        case .document(let patch):
            try applyDocumentPatch(patch, useBefore: useBefore)
        case .setting(let setting):
            try applySettingUndo(setting, useBefore: useBefore)
        case .workspace(let documentID, let before, let after):
            let expectedID = documentID
            guard currentDocument?.id == expectedID else {
                throw TranscriptCoreError.invalidSetting("Open the workspace associated with this undo history before applying it.")
            }
            applyWorkspaceState(useBefore ? before : after)
        case .library(let change):
            guard let store = transcriptStore else { throw TranscriptCoreError.database("The Library is unavailable.") }
            try await Task.detached(priority: .userInitiated) {
                try Self.applyLibraryUndo(change, useBefore: useBefore, to: store)
            }.value
            refreshLibrary()
        }
        refreshUndoPresentation()
    }

    private func applyUndoPayloads(_ payloads: [StudioUndoPayload], useBefore: Bool) async throws {
        let ordered = useBefore ? Array(payloads.reversed()) : payloads
        var applied: [StudioUndoPayload] = []
        do {
            for payload in ordered {
                try await applyUndoPayload(payload, useBefore: useBefore)
                applied.append(payload)
            }
        } catch {
            for payload in applied.reversed() { try? await applyUndoPayload(payload, useBefore: !useBefore) }
            throw error
        }
    }

    nonisolated private static func applyLibraryUndo(_ change: StudioLibraryUndo, useBefore: Bool, to store: TranscriptStore) throws {
        switch change {
        case .entries(let before, let after):
            try store.restoreLibraryEntryUndoSnapshots(useBefore ? before : after)
        case .collection(let before, let after):
            if let snapshot = useBefore ? before : after { try store.restoreCollectionUndoSnapshot(snapshot) }
            else if let snapshot = useBefore ? after : before { try store.deleteCollection(id: snapshot.collection.id) }
        case .tag(let before, let after):
            if let snapshot = useBefore ? before : after { try store.restoreTagUndoSnapshot(snapshot) }
            else if let snapshot = useBefore ? after : before { try store.deleteTag(id: snapshot.tag.id) }
        case .savedSearch(let before, let after):
            if let saved = useBefore ? before : after { try store.restoreSavedSearch(saved) }
            else if let saved = useBefore ? after : before { try store.deleteSavedSearch(id: saved.id) }
        }
    }

    private func applySettingUndo(_ setting: StudioSettingUndo, useBefore: Bool) throws {
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
        switch setting {
        case .language(let before, let after): language = useBefore ? before : after
        case .timestampGranularity(let before, let after):
            timestampGranularity = useBefore ? before : after
            if var document = currentDocument {
                document.timestampGranularity = timestampGranularity
                persist(document)
            }
        case .diarizationEnabled(let before, let after): diarizationEnabled = useBefore ? before : after
        case .diarizationSensitivity(let before, let after): diarizationSensitivity = useBefore ? before : after
        case .audioInputChannel(let before, let after): audioInputChannel = useBefore ? before : after
        case .selectedRange(let before, let after):
            let value = useBefore ? before : after
            rangeStart = value.start
            rangeEnd = value.end
        case .decodingOptions(let before, let after):
            decodingOptions = useBefore ? before : after
            if var document = currentDocument {
                document.decodingOptions = decodingOptions
                persist(document)
            }
            decodingPreset = DecodingPreset.allCases.first(where: { $0.options == decodingOptions }) ?? decodingPreset
        case .selectedModel(let before, let after): selectedModelID = useBefore ? before : after
        case .audioExportSettings(let before, let after): audioExportSettings = useBefore ? before : after
        case .transcriptFilterPresets(let before, let after):
            transcriptFilterPresets = useBefore ? before : after
            persistTranscriptFilterPresets()
        case .libraryExportPresets(let before, let after):
            libraryExportPresets = useBefore ? before : after
            persistLibraryExportPresets()
        case .audioTimeline(let before, let after):
            audioTimeline = useBefore ? before : after
            scheduleProjectAutosave()
        }
        scheduleProjectAutosave()
    }

    private func applyWorkspaceState(_ state: ProjectWorkspaceState) {
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
        playbackSpeed = state.playbackSpeed
        rangeStart = state.rangeStart
        rangeEnd = state.rangeEnd
        selectedSegmentIDs = state.selectedSegmentIDs
        compactMode = state.compactMode
        hideFillers = state.hideFillers
        selectedModelID = state.selectedModelID
        language = LanguageOption(rawValue: state.languageCode) ?? .auto
        diarizationEnabled = state.diarizationEnabled
        transcriptSearchOptions = state.searchOptions
        transcriptFilterState = state.filterState
        transcriptSortDescriptor = state.sortDescriptor
        selectedAudioTrackID = state.selectedAudioTrackID
        selectedAudioClipID = state.selectedAudioClipID
        timelineZoom = state.timelineZoom
        transcriptSearchText = state.transcriptSearchText
        playbackTime = state.playbackTime
        scheduleProjectAutosave()
    }

    private func applyDocumentPatch(_ patch: DocumentPatch, useBefore: Bool) throws {
        guard let current = currentDocument, current.id == patch.documentID else {
            throw TranscriptCoreError.invalidSetting("Open the transcript associated with this undo history before applying it.")
        }
        var document = current
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
        if useBefore { patch.applyingBefore(to: &document) }
        else { patch.applyingAfter(to: &document) }
        preserveLocalMediaReferences(from: current, in: &document)
        persist(document)
    }

    private func preserveLocalMediaReferences(from current: TranscriptDocument, in restored: inout TranscriptDocument) {
        restored.audioAssetID = current.audioAssetID
        guard var timeline = restored.audioTimeline else {
            restored.audioAssetID = projectMediaAssetIDs.values.first ?? current.audioAssetID
            return
        }
        for index in timeline.sources.indices {
            timeline.sources[index].assetID = projectMediaAssetIDs[timeline.sources[index].id]
        }
        restored.audioTimeline = timeline
        restored.audioAssetID = timeline.sources.first?.assetID ?? current.audioAssetID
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
            timelineZoom: timelineZoom,
            transcriptSearchText: transcriptSearchText
        )
    }

    private func projectMediaURLs(for document: TranscriptDocument, sourceIDs: Set<UUID>? = nil) throws -> [UUID: URL] {
        guard let timeline = document.audioTimeline else {
            guard sourceIDs?.contains(document.id) ?? true else { return [:] }
            if let assetID = document.audioAssetID, let url = try transcriptStore?.audioURL(assetID: assetID) {
                return [document.id: url]
            }
            return [:]
        }
        var result: [UUID: URL] = [:]
        for source in timeline.sources {
            if let sourceIDs, !sourceIDs.contains(source.id) { continue }
            if let assetID = source.assetID, let url = try transcriptStore?.audioURL(assetID: assetID) { result[source.id] = url }
            else if timeline.sources.count == 1, let selection { result[source.id] = selection.url }
            else { throw AudioStudioError.missingSource(source.id) }
        }
        return result
    }

    private func projectMediaAdditions(for document: TranscriptDocument) throws -> (sourceIDs: Set<UUID>, urls: [UUID: URL]) {
        let documentSourceIDs: Set<UUID>
        if let timeline = document.audioTimeline {
            documentSourceIDs = Set(timeline.sources.map(\.id))
        } else if document.audioAssetID != nil || projectMediaStorage == .transcriptOnly {
            documentSourceIDs = [document.id]
        } else {
            documentSourceIDs = []
        }
        let newSourceIDs = documentSourceIDs.subtracting(projectMediaSourceIDs)
        guard !newSourceIDs.isEmpty, projectMediaStorage != .transcriptOnly else { return (newSourceIDs, [:]) }
        return (newSourceIDs, try projectMediaURLs(for: document, sourceIDs: newSourceIDs))
    }

    private func commitTimeline(
        _ timeline: AudioTimeline,
        name: String,
        coalescingKey: String? = nil,
        transcriptMutation: ((inout TranscriptDocument) -> Void)? = nil
    ) throws {
        let timeline = try timeline.validated()
        let previous = audioTimeline
        let scope = currentDocument.map { StudioUndoScope.document($0.id) } ?? .workspace(nil)
        let payloadMerger: (@MainActor (Data, Data) -> Data?)?
        if coalescingKey == nil {
            payloadMerger = nil
        } else {
            payloadMerger = { first, latest in StudioUndoPayload.mergePersistentPayload(first, latest) }
        }
        let transaction = undoHistory.beginTransaction(
            name: name,
            scope: scope,
            coalescingKey: coalescingKey,
            mergePersistentPayload: payloadMerger
        )
        audioTimeline = timeline
        if var document = currentDocument {
            let before = document
            document.audioTimeline = timeline; document.duration = timeline.duration; document.updatedAt = Date()
            transcriptMutation?(&document)
            persist(document); registerDocumentChange(name: name, before: before, after: document, coalescingKey: coalescingKey)
        } else {
            registerSettingChange(name: name, oldValue: previous, newValue: Optional(timeline), coalescingKey: coalescingKey,
                                  persistentPayload: .setting(.audioTimeline(previous, timeline))) { model, value in
                model.audioTimeline = value
            }
        }
        let workspaceBefore = projectWorkspaceState()
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        rangeEnd = min(max(rangeEnd, timeline.duration), AudioTimeline.maximumDuration)
        suppressUndoRegistration = wasSuppressingUndo
        registerWorkspaceChange(name: "Adjust Selected Range", before: workspaceBefore, after: projectWorkspaceState(),
                                coalescingKey: "workspace-range-end", includeNoop: true)
        try undoHistory.commitTransaction(transaction)
        persistProjectUndoHistory()
        refreshUndoPresentation()
        resetPlayer(); scheduleProjectAutosave()
    }

    private func mutateTrack(
        _ id: UUID,
        name: String,
        coalescingKey: String? = nil,
        operation: (inout AudioTrack) -> Void
    ) {
        guard var timeline = audioTimeline, let index = timeline.tracks.firstIndex(where: { $0.id == id }) else { return }
        operation(&timeline.tracks[index])
        do { try commitTimeline(timeline, name: name, coalescingKey: coalescingKey) } catch { show(error) }
    }

    private func mutateSelectedClip(
        name: String,
        coalescingKey: String? = nil,
        transcriptMutation: ((inout TranscriptDocument, UUID) -> Void)? = nil,
        operation: (inout AudioClip) -> Void
    ) {
        guard var timeline = audioTimeline, let trackID = selectedAudioTrackID, let clipID = selectedAudioClipID,
              let trackIndex = timeline.tracks.firstIndex(where: { $0.id == trackID }),
              let clipIndex = timeline.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { return }
        operation(&timeline.tracks[trackIndex].clips[clipIndex])
        do {
            try commitTimeline(timeline, name: name, coalescingKey: coalescingKey) { document in transcriptMutation?(&document, clipID) }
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
        let mediaAdditions: (sourceIDs: Set<UUID>, urls: [UUID: URL])
        do { mediaAdditions = try projectMediaAdditions(for: document) }
        catch { show(error); return }
        let undoHistoryState = projectURL == nil ? nil : documentHistory(for: document.id).persistentStateSnapshot()
        pendingProjectSave?.cancel()
        isProjectSaving = true
        Task { [weak self] in
            do {
                let undoHistoryData: Data?
                if let undoHistoryState {
                    undoHistoryData = try await Task.detached(priority: .utility) {
                        try encodePersistentUndoHistory(undoHistoryState)
                    }.value
                } else {
                    undoHistoryData = nil
                }
                try await Task.detached(priority: .userInitiated) {
                    try store.save(document)
                }.value
                guard let self else { return }
                if let projectURL {
                    _ = try await projectWriter.update(document: document, workspace: workspace, url: projectURL,
                                                       additionalMediaURLs: mediaAdditions.urls,
                                                       additionalMediaSourceIDs: mediaAdditions.sourceIDs,
                                                       undoHistoryData: undoHistoryData ?? Data())
                    projectMediaSourceIDs.formUnion(mediaAdditions.sourceIDs)
                }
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
        let mediaAdditions: (sourceIDs: Set<UUID>, urls: [UUID: URL])
        do { mediaAdditions = try projectMediaAdditions(for: snapshot.document) }
        catch { show(error); return }
        pendingProjectSave?.cancel()
        isProjectSaving = true
        Task { [weak self] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    try store.save(snapshot.document)
                    try store.rename(id: snapshot.document.id, to: snapshot.libraryName)
                    try store.setFavorite(snapshot.isFavorite, for: snapshot.document.id)
                }.value
                guard let self else { return }
                if let projectURL = snapshot.projectURL {
                    _ = try await projectWriter.update(document: snapshot.document, workspace: snapshot.workspace, url: projectURL,
                                                       additionalMediaURLs: mediaAdditions.urls,
                                                       additionalMediaSourceIDs: mediaAdditions.sourceIDs,
                                                       undoHistoryData: Data())
                    projectMediaSourceIDs.formUnion(mediaAdditions.sourceIDs)
                }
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
        let wasSuppressingUndo = suppressUndoRegistration
        suppressUndoRegistration = true
        defer { suppressUndoRegistration = wasSuppressingUndo }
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
        clearProjectMediaState()
        Task { await projectWriter.clear() }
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
        let wasSuppressingUndo = suppressUndoRegistration
        suppressProjectAutosave = true
        suppressUndoRegistration = true
        defer {
            suppressUndoRegistration = wasSuppressingUndo
            suppressProjectAutosave = false
        }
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
        if let selection {
            loadWaveform(for: selection)
            refreshAudioInputChannelInfo(for: selection, documentID: document.id)
        } else { waveformSamples = [] }
        let workspace = snapshot.workspace
        playbackSpeed = workspace.playbackSpeed
        playbackTime = workspace.playbackTime
        rangeStart = workspace.rangeStart
        rangeEnd = workspace.rangeEnd
        selectedSegmentIDs = workspace.selectedSegmentIDs
        compactMode = workspace.compactMode
        hideFillers = workspace.hideFillers
        transcriptSearchOptions = workspace.searchOptions
        transcriptSearchText = workspace.transcriptSearchText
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
        missingProjectMediaSourceIDs = snapshot.missingMediaSourceIDs
        missingLinkedProjectMediaSourceIDs = snapshot.missingLinkedMediaSourceIDs
        projectMediaAssetIDs = snapshot.mediaAssetIDs
        projectMediaSourceIDs = snapshot.mediaSourceIDs
        projectMediaStorage = snapshot.mediaStorage
        restoreProjectUndoHistory(snapshot.undoHistoryData, documentID: document.id)
        phase = .review
        scheduleTranscriptQueryUpdate(immediate: true)
    }

    private func scheduleProjectAutosave(immediate: Bool = false, checkpoint: Bool = false) {
        guard !suppressProjectAutosave, let url = currentProjectURL, let document = currentDocument else { return }
        isProjectDirty = true
        projectRevision += 1
        let revision = projectRevision
        let workspace = projectWorkspaceState()
        pendingProjectSave?.cancel()
        let mediaAdditions: (sourceIDs: Set<UUID>, urls: [UUID: URL])
        do { mediaAdditions = try projectMediaAdditions(for: document) }
        catch {
            pendingProjectSave = nil
            isProjectDirty = true
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        pendingProjectSave = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(350)) }
            guard !Task.isCancelled, let self else { return }
            isProjectSaving = true
            let diagnosticID = beginDiagnostic(.projectPersistence, stage: .projectSave)
            do {
                let undoHistoryState = documentHistory(for: document.id).persistentStateSnapshot()
                let undoHistoryData: Data?
                if let undoHistoryState {
                    undoHistoryData = try await Task.detached(priority: .utility) {
                        try encodePersistentUndoHistory(undoHistoryState)
                    }.value
                } else {
                    undoHistoryData = nil
                }
                guard !Task.isCancelled else { return }
                let savedRevision = try await projectWriter.update(document: document, workspace: workspace, url: url,
                                                                  checkpoint: checkpoint,
                                                                  additionalMediaURLs: mediaAdditions.urls,
                                                                  additionalMediaSourceIDs: mediaAdditions.sourceIDs,
                                                                  undoHistoryData: undoHistoryData ?? Data())
                _ = savedRevision
                projectMediaSourceIDs.formUnion(mediaAdditions.sourceIDs)
                if revision == projectRevision {
                    isProjectDirty = false
                    pendingProjectSave = nil
                }
                isProjectSaving = false
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .succeeded)
            } catch {
                isProjectSaving = false
                if revision == projectRevision { pendingProjectSave = nil }
                isProjectDirty = true
                finishDiagnostic(diagnosticID, component: .projectPersistence, stage: .projectSave, outcome: .failed, error: .storageFailed)
                errorMessage = (error as? LocalizedError)?.errorDescription
                    ?? "The project could not be autosaved. Your transcript remains in the local library."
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
        let needsFinalProjectSave = currentProjectURL != nil && currentDocument != nil
            && (isProjectDirty || pendingProjectSave != nil)
        if needsFinalProjectSave {
            pendingProjectSave?.cancel()
            scheduleProjectAutosave(immediate: true)
            let finalSave = pendingProjectSave
            Task { [self] in
                await finalSave?.value
                releaseProjectScope()
                await projectWriter.clear()
            }
        } else {
            pendingProjectSave?.cancel()
            releaseProjectScope()
            Task { await projectWriter.clear() }
        }
        transcriptionCancellation?.cancel()
        workTask?.cancel()
        batchTask?.cancel()
        batchCancellation?.cancel()
        stopWatchingImportFolder(clearBookmark: false)
        waveformTask?.cancel()
        for load in timelineWaveformLoads.values { load.task.cancel() }
        timelineWaveformLoads.removeAll()
        pendingEditSave?.cancel()
        persistBatchQueue()
        resetPlayer()
        releaseCurrentScope()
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

    private func refreshAudioInputChannelInfo(for selection: AudioSelection, documentID: UUID) {
        let decoder = self.decoder
        let url = selection.url
        Task { [weak self] in
            let inspected = try? await Task.detached(priority: .utility) {
                try await decoder.inspect(url)
            }.value
            guard let self, let inspected,
                  self.currentDocument?.id == documentID,
                  self.selection?.url == url else { return }
            self.selection = inspected
        }
    }

    private func loadWaveform(for selection: AudioSelection) {
        waveformTask?.cancel()
        waveformSamples = []
        waveformTask = Task { [weak self] in
            guard let self else { return }
            let matchingSource = audioTimeline?.sources.first { source in
                guard let timeline = audioTimeline else { return false }
                return timelineSourceURL(for: source, in: timeline) == selection.url
            }
            let assetKey = matchingSource?.assetID ?? selection.url.standardizedFileURL.path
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

    func requestTimelineWaveform(sourceID: UUID) {
        guard let timeline = audioTimeline,
              let source = timeline.sources.first(where: { $0.id == sourceID }) else { return }
        guard let identity = timelineWaveformIdentity(for: source, in: timeline) else {
            timelineWaveformUnavailableIDs.insert(sourceID)
            timelineWaveformUnavailableIdentities[sourceID] = "missing:\(sourceID)"
            return
        }
        guard let url = timelineSourceURL(for: source, in: timeline) else {
            timelineWaveformUnavailableIDs.insert(sourceID)
            timelineWaveformUnavailableIdentities[sourceID] = identity
            return
        }

        if timelineWaveformSampleIdentities[sourceID] == identity,
           timelineWaveformSamples[sourceID] != nil { return }
        if let load = timelineWaveformLoads[sourceID], load.identity == identity { return }
        timelineWaveformLoads[sourceID]?.task.cancel()
        timelineWaveformUnavailableIDs.remove(sourceID)
        timelineWaveformUnavailableIdentities.removeValue(forKey: sourceID)

        let cacheKey = WaveformTileCache.Key(assetID: identity, startBin: 0, binCount: 384, resolution: 1)
        let generation = UUID()
        let decoder = self.decoder
        let cache = waveformTileCache
        let task = Task { [weak self] in
            var didLoadSamples = false
            defer {
                if self?.timelineWaveformLoads[sourceID]?.generation == generation {
                    self?.timelineWaveformLoads.removeValue(forKey: sourceID)
                    if didLoadSamples {
                        self?.timelineWaveformUnavailableIDs.remove(sourceID)
                        self?.timelineWaveformUnavailableIdentities.removeValue(forKey: sourceID)
                    } else if !Task.isCancelled,
                              self?.timelineWaveformIdentity(for: sourceID) == identity {
                        self?.timelineWaveformUnavailableIDs.insert(sourceID)
                        self?.timelineWaveformUnavailableIdentities[sourceID] = identity
                    }
                }
            }

            if let cached = await cache.value(for: cacheKey) {
                guard let self, !Task.isCancelled,
                      self.timelineWaveformLoads[sourceID]?.generation == generation,
                      self.timelineWaveformIdentity(for: sourceID) == identity else { return }
                self.timelineWaveformSamples[sourceID] = cached
                self.timelineWaveformSampleIdentities[sourceID] = identity
                didLoadSamples = true
                return
            }

            let audioSelection: AudioSelection
            if let currentSelection = self?.selection, currentSelection.url == url {
                audioSelection = currentSelection
            } else {
                let inspection = Task.detached(priority: .utility) {
                    try await decoder.inspect(url)
                }
                guard let inspected = try? await inspection.value else { return }
                audioSelection = inspected
            }
            guard let samples = try? await decoder.waveform(audioSelection, binCount: 384),
                  !Task.isCancelled else { return }
            await cache.insert(samples, for: cacheKey)

            guard let self, !Task.isCancelled,
                  self.timelineWaveformLoads[sourceID]?.generation == generation,
                  self.timelineWaveformIdentity(for: sourceID) == identity else { return }
            self.timelineWaveformSamples[sourceID] = samples
            self.timelineWaveformSampleIdentities[sourceID] = identity
            didLoadSamples = true
        }
        timelineWaveformLoads[sourceID] = TimelineWaveformLoad(
            generation: generation,
            identity: identity,
            task: task
        )
    }

    private func timelineWaveformIdentity(for sourceID: UUID) -> String? {
        guard let timeline = audioTimeline,
              let source = timeline.sources.first(where: { $0.id == sourceID }) else { return nil }
        return timelineWaveformIdentity(for: source, in: timeline)
    }

    private func timelineWaveformIdentity(for source: AudioSource, in timeline: AudioTimeline) -> String? {
        if let assetID = source.assetID { return assetID }
        guard timeline.sources.count == 1, let selection else { return nil }
        return selection.url.standardizedFileURL.path
    }

    private func timelineSourceURL(for source: AudioSource, in timeline: AudioTimeline) -> URL? {
        if let assetID = source.assetID {
            return try? transcriptStore?.audioURL(assetID: assetID)
        }
        guard timeline.sources.count == 1,
              let selection,
              selection.displayName == source.displayName else { return nil }
        return selection.url
    }

    private func reconcileTimelineWaveforms() {
        guard let timeline = audioTimeline else {
            for load in timelineWaveformLoads.values { load.task.cancel() }
            timelineWaveformLoads.removeAll()
            timelineWaveformSamples.removeAll()
            timelineWaveformSampleIdentities.removeAll()
            timelineWaveformUnavailableIDs.removeAll()
            timelineWaveformUnavailableIdentities.removeAll()
            return
        }

        var identities: [UUID: String] = [:]
        for source in timeline.sources {
            if let identity = timelineWaveformIdentity(for: source, in: timeline) {
                identities[source.id] = identity
            }
        }
        let staleLoads = timelineWaveformLoads.keys.filter { id in
            timelineWaveformLoads[id].map { identities[id] != $0.identity } ?? true
        }
        for id in staleLoads {
            timelineWaveformLoads[id]?.task.cancel()
            timelineWaveformLoads.removeValue(forKey: id)
        }
        let staleSamples = timelineWaveformSamples.keys.filter { id in
            guard let identity = identities[id] else { return true }
            return timelineWaveformSampleIdentities[id] != identity
        }
        for id in staleSamples {
            timelineWaveformSamples.removeValue(forKey: id)
            timelineWaveformSampleIdentities.removeValue(forKey: id)
        }
        let staleUnavailable = timelineWaveformUnavailableIDs.filter { id in
            guard let identity = identities[id] else { return true }
            return timelineWaveformUnavailableIdentities[id] != identity
        }
        for id in staleUnavailable {
            timelineWaveformUnavailableIDs.remove(id)
            timelineWaveformUnavailableIdentities.removeValue(forKey: id)
        }
    }

    func resetTranscript() {
        let structuredDirty = currentDocument?.segments.contains { $0.editedText != $0.rawText || $0.isDeleted || $0.fillersHidden } == true
        guard transcript?.isDirty == true || structuredDirty else { return }
        guard confirmDiscard(title: "Reset your edits?", detail: "This restores Whisper’s original transcript.") else { return }
        if currentDocument != nil {
            let transaction = undoHistory.beginTransaction(
                name: "Reset Transcript Edits",
                scope: currentDocument.map { StudioUndoScope.document($0.id) }
            )
            mutateDocument("Reset Transcript Edits") { document in
                for index in document.segments.indices {
                    document.segments[index].editedText = document.segments[index].rawText
                    document.segments[index].isDeleted = false
                    document.segments[index].fillersHidden = false
                }
            }
            hideFillers = false
            do {
                try undoHistory.commitTransaction(transaction)
                persistProjectUndoHistory()
                refreshUndoPresentation()
            } catch { show(error) }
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
        clearProjectMediaState()
        Task { await projectWriter.clear() }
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

    private func clearProjectMediaState() {
        missingProjectMediaSourceIDs = []
        missingLinkedProjectMediaSourceIDs = []
        projectMediaAssetIDs = [:]
        projectMediaSourceIDs = []
        projectMediaStorage = .embedded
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
