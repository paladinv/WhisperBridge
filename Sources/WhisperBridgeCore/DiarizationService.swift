import Foundation
import FluidAudio

public struct DiarizationInterval: Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let speakerID: UUID
    public let sourceLabel: String

    public init(start: Double, end: Double, speakerID: UUID, sourceLabel: String) {
        self.start = start
        self.end = end
        self.speakerID = speakerID
        self.sourceLabel = sourceLabel
    }
}

public struct DiarizationOutput: Equatable, Sendable {
    public let speakers: [TranscriptSpeaker]
    public let intervals: [DiarizationInterval]

    public init(speakers: [TranscriptSpeaker], intervals: [DiarizationInterval]) {
        self.speakers = speakers
        self.intervals = intervals
    }
}

public enum DiarizationService {
    public static let repositoryFolder = "speaker-diarization-coreml"
    public static let clusteringThreshold = 0.7
    private static let fluidAudioRepositoryFolder = "speaker-diarization"
    public static let requiredFiles = [
        "Segmentation.mlmodelc", "FBank.mlmodelc", "Embedding.mlmodelc",
        "PldaRho.mlmodelc", "plda-parameters.json",
    ]

    /// Performs a metadata-only preflight. This deliberately avoids opening or
    /// hashing the Core ML bundles so rendering the editor cannot trigger model
    /// I/O or inference work.
    public static func missingAssets(in modelDirectory: URL) -> [String] {
        let repositoryDirectory = modelDirectory.appending(path: repositoryFolder, directoryHint: .isDirectory)
        return requiredFiles.filter { relativePath in
            let candidate = repositoryDirectory.appending(path: relativePath)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory) else { return true }
            return relativePath.hasSuffix(".mlmodelc") ? !isDirectory.boolValue : isDirectory.boolValue
        }
    }

    public static func assetsAreInstalled(in modelDirectory: URL) -> Bool {
        missingAssets(in: modelDirectory).isEmpty
    }

    /// Runs FluidAudio's offline pipeline only against an explicitly supplied,
    /// already-verified model directory. No default or host-global cache is used.
    @available(macOS 15.0, *)
    public static func process(
        samples: [Float],
        modelDirectory: URL,
        timeOffset: Double = 0,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> DiarizationOutput {
        guard !samples.isEmpty else { throw TranscriptCoreError.invalidSetting("Diarization needs decoded audio.") }
        if let relativePath = missingAssets(in: modelDirectory).first {
            throw TranscriptCoreError.invalidSetting("The verified diarization assets are incomplete (missing or invalid \(relativePath)).")
        }

        // FluidAudio otherwise falls back to ModelHub downloads and its default
        // cache. Production assets are installed and verified by WhisperBridge.
        ModelHub.offlineMode = true
        let models = try await OfflineDiarizerModels.load(from: try fluidAudioModelDirectory(in: modelDirectory))
        // FluidAudio's community preset uses 0.6, which favors merging clusters
        // and can undercount speakers in meeting audio. Its published AMI-SDM
        // benchmark recommends 0.7 when speaker separation is more important.
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig(clusteringThreshold: clusteringThreshold))
        manager.initialize(models: models)
        let result = try await manager.process(audio: samples) { completed, total in
            progress?(total > 0 ? Double(completed) / Double(total) : 0)
        }
        return makeOutput(
            segments: result.segments.map {
                (Double($0.startTimeSeconds), Double($0.endTimeSeconds), $0.speakerId)
            },
            timeOffset: timeOffset
        )
    }

    /// FluidAudio currently looks for a fixed `speaker-diarization` cache
    /// folder, while the pinned upstream repository is installed as
    /// `speaker-diarization-coreml`. A relative symlink avoids copying the
    /// 21 MB model on every install and keeps the loader in the verified root.
    private static func fluidAudioModelDirectory(in modelDirectory: URL) throws -> URL {
        let alias = modelDirectory.appending(path: fluidAudioRepositoryFolder, directoryHint: .isDirectory)
        let expectedDestination = repositoryFolder
        if FileManager.default.fileExists(atPath: alias.path) {
            let values = try alias.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == true,
                  try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == expectedDestination else {
                throw TranscriptCoreError.invalidSetting("The diarization model compatibility link is invalid.")
            }
            return modelDirectory
        }
        do {
            try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: expectedDestination)
        } catch {
            // Concurrent first use can create the same link between the
            // existence check and creation. Accept only the exact safe target.
            let values = try alias.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == true,
                  try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == expectedDestination else {
                throw error
            }
        }
        return modelDirectory
    }

    /// Converts engine labels into stable, anonymous speaker records without
    /// retaining engine-specific identifiers in the user-facing name.
    static func makeOutput(
        segments: [(start: Double, end: Double, label: String)],
        timeOffset: Double = 0
    ) -> DiarizationOutput {
        let validSegments = segments.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && !$0.label.isEmpty
        }.sorted { ($0.start, $0.end, $0.label) < ($1.start, $1.end, $1.label) }
        var labels: [String] = []
        var seenLabels = Set<String>()
        for segment in validSegments where seenLabels.insert(segment.label).inserted { labels.append(segment.label) }
        let identities = Dictionary(uniqueKeysWithValues: labels.enumerated().map { index, label in
            (label, UUID())
        })
        let speakers = labels.enumerated().map { index, label in
            TranscriptSpeaker(id: identities[label]!, name: "Speaker \(index + 1)", colorIndex: index)
        }
        let intervals = validSegments.compactMap { item -> DiarizationInterval? in
            guard let speakerID = identities[item.label] else { return nil }
            return DiarizationInterval(
                start: item.start + timeOffset,
                end: item.end + timeOffset,
                speakerID: speakerID,
                sourceLabel: item.label
            )
        }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        return DiarizationOutput(speakers: speakers, intervals: intervals)
    }

    public static func applying(_ output: DiarizationOutput, to segments: [TranscriptSegment]) -> [TranscriptSegment] {
        let intervals = output.intervals.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var result = segments
        var splits: [Int: [TranscriptSegment]] = [:]
        let orderedSegments = segments.indices.sorted { (segments[$0].start, segments[$0].end) < (segments[$1].start, segments[$1].end) }
        var intervalStart = 0
        for segmentIndex in orderedSegments {
            let source = segments[segmentIndex]
            guard source.start.isFinite, source.end.isFinite, source.end > source.start else {
                var invalid = source
                invalid.speakerID = nil
                invalid.hasOverlappingSpeech = false
                result[segmentIndex] = invalid
                continue
            }
            let segmentAssignment = assignment(start: source.start, end: source.end, intervals: intervals, cursor: &intervalStart)
            if let split = splitByTimedWords(source, intervals: intervals, fallback: segmentAssignment) {
                splits[segmentIndex] = split
            } else {
                var assigned = source
                assigned.speakerID = segmentAssignment.speakerID
                assigned.hasOverlappingSpeech = segmentAssignment.hasOverlap
                result[segmentIndex] = assigned
            }
        }
        guard !splits.isEmpty else { return result }
        return result.indices.flatMap { splits[$0] ?? [result[$0]] }
    }

    private static func assignment(
        start: Double, end: Double, intervals: [DiarizationInterval], cursor: inout Int
    ) -> (speakerID: UUID?, hasOverlap: Bool) {
        while cursor < intervals.count, intervals[cursor].end <= start { cursor += 1 }
        var candidate = cursor
        var totals: [UUID: Double] = [:]
        while candidate < intervals.count, intervals[candidate].start < end {
            let interval = intervals[candidate]
            let overlap = max(0, min(end, interval.end) - max(start, interval.start))
            if overlap > 0 { totals[interval.speakerID, default: 0] += overlap }
            candidate += 1
        }
        let speakerID = totals.max {
            ($0.value, $0.key.uuidString) < ($1.value, $1.key.uuidString)
        }?.key
        return (speakerID, totals.count > 1)
    }

    /// Word timestamps let a single ASR segment be divided at actual speaker
    /// changes instead of assigning the whole sentence to whichever speaker had
    /// the largest aggregate overlap.
    private static func splitByTimedWords(
        _ source: TranscriptSegment,
        intervals: [DiarizationInterval],
        fallback: (speakerID: UUID?, hasOverlap: Bool)
    ) -> [TranscriptSegment]? {
        guard source.words.count > 1 else { return nil }
        var cursor = 0
        var previousStart = -Double.infinity
        var groups: [(speakerID: UUID?, overlap: Bool, words: [TranscriptWord])] = []
        for word in source.words {
            guard let start = word.start, let end = word.end,
                  start.isFinite, end.isFinite, end > start, start >= previousStart else { return nil }
            previousStart = start
            let match = assignment(start: start, end: end, intervals: intervals, cursor: &cursor)
            let speakerID = match.speakerID ?? fallback.speakerID
            if groups.last?.speakerID == speakerID {
                groups[groups.count - 1].overlap = groups[groups.count - 1].overlap || match.hasOverlap
                groups[groups.count - 1].words.append(word)
            } else {
                groups.append((speakerID, match.hasOverlap, [word]))
            }
        }
        guard Set(groups.compactMap { $0.speakerID }).count > 1 else { return nil }
        return groups.compactMap { group in
            guard let start = group.words.first?.start, let end = group.words.last?.end else { return nil }
            let text = joinedWordText(group.words)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(
                start: start, end: end, speakerID: group.speakerID,
                rawText: text, words: group.words,
                fillersHidden: source.fillersHidden,
                hasOverlappingSpeech: group.overlap,
                timingIsApproximate: source.timingIsApproximate,
                isFavorite: source.isFavorite
            )
        }
    }

    private static func joinedWordText(_ words: [TranscriptWord]) -> String {
        var result = ""
        let punctuation = CharacterSet.punctuationCharacters
        for word in words {
            let value = word.rawText
            guard !value.isEmpty else { continue }
            if result.isEmpty || value.first?.isWhitespace == true || value.unicodeScalars.first.map({ punctuation.contains($0) }) == true {
                result += value
            } else {
                result += " " + value
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Reuses existing user-facing speaker identities when diarizing a replacement range.
    public static func reconciling(
        _ output: DiarizationOutput, replacing range: TranscriptTimeRange, in document: TranscriptDocument
    ) -> DiarizationOutput {
        let existing = document.segments.filter {
            $0.speakerID != nil && $0.start < range.end && $0.end > range.start
        }
        var scores: [(detected: UUID, existing: UUID, overlap: Double)] = []
        for detected in output.speakers {
            var totals: [UUID: Double] = [:]
            for interval in output.intervals where interval.speakerID == detected.id {
                for segment in existing {
                    guard let existingID = segment.speakerID else { continue }
                    let overlap = max(0, min(interval.end, segment.end) - max(interval.start, segment.start))
                    if overlap > 0 { totals[existingID, default: 0] += overlap }
                }
            }
            for (existingID, overlap) in totals where overlap > 0 {
                scores.append((detected.id, existingID, overlap))
            }
        }
        scores.sort {
            if $0.overlap != $1.overlap { return $0.overlap > $1.overlap }
            return ($0.detected.uuidString, $0.existing.uuidString) < ($1.detected.uuidString, $1.existing.uuidString)
        }
        var mapping: [UUID: UUID] = [:]
        var claimed = Set<UUID>()
        for score in scores where mapping[score.detected] == nil && !claimed.contains(score.existing) {
            mapping[score.detected] = score.existing
            claimed.insert(score.existing)
        }
        let usedNames = Set(document.speakers.map { $0.name.lowercased() })
        var nextNumber = 1
        var speakers: [TranscriptSpeaker] = []
        for detected in output.speakers {
            if let existingID = mapping[detected.id], let speaker = document.speakers.first(where: { $0.id == existingID }) {
                speakers.append(speaker)
                continue
            }
            while usedNames.contains("speaker \(nextNumber)") { nextNumber += 1 }
            let replacement = TranscriptSpeaker(id: detected.id, name: "Speaker \(nextNumber)", colorIndex: document.speakers.count + speakers.count)
            mapping[detected.id] = replacement.id
            speakers.append(replacement)
            nextNumber += 1
        }
        let intervals = output.intervals.map {
            DiarizationInterval(start: $0.start, end: $0.end, speakerID: mapping[$0.speakerID] ?? $0.speakerID, sourceLabel: $0.sourceLabel)
        }
        return DiarizationOutput(speakers: speakers, intervals: intervals)
    }
}
