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

public enum DiarizationSensitivity: String, Codable, CaseIterable, Identifiable, Sendable {
    case fewerSpeakers
    case balanced
    case moreSpeakers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fewerSpeakers: "Fewer speakers"
        case .balanced: "Balanced"
        case .moreSpeakers: "More speakers"
        }
    }

    public var clusteringThreshold: Double {
        switch self {
        case .fewerSpeakers: 0.65
        case .balanced: 0.7
        case .moreSpeakers: 0.75
        }
    }
}

public struct DiarizationMappingResult: Equatable, Sendable {
    public let segments: [TranscriptSegment]
    public let uncertainSegmentCount: Int

    public init(segments: [TranscriptSegment], uncertainSegmentCount: Int) {
        self.segments = segments
        self.uncertainSegmentCount = uncertainSegmentCount
    }
}

public struct DiarizationReferenceInterval: Codable, Equatable, Sendable {
    public let start: Double
    public let end: Double
    public let speaker: String

    public init(start: Double, end: Double, speaker: String) {
        self.start = start
        self.end = end
        self.speaker = speaker
    }
}

public struct DiarizationAccuracyScore: Equatable, Sendable {
    public let diarizationErrorRate: Double
    public let jaccardErrorRate: Double
    public let missedSpeakerSeconds: Double
    public let falseAlarmSpeakerSeconds: Double
    public let confusionSpeakerSeconds: Double
    public let referenceSpeakerSeconds: Double
}

/// Computes standard speaker-time DER and per-reference-speaker JER after an
/// optimal global label mapping. This is intended for local labeled QA fixtures.
public enum DiarizationAccuracyMetrics {
    private struct Event {
        let time: Double
        let speaker: String
        let isReference: Bool
        let entering: Bool
    }

    private struct MatchKey: Hashable {
        let row: Int
        let mask: UInt64
    }

    public static func score(
        reference: [DiarizationReferenceInterval],
        hypothesis: [DiarizationInterval]
    ) throws -> DiarizationAccuracyScore {
        let validReference = reference.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start && !$0.speaker.isEmpty }
        let validHypothesis = hypothesis.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
        let referenceLabels = Array(Set(validReference.map(\.speaker))).sorted()
        let hypothesisLabels = Array(Set(validHypothesis.map { $0.speakerID.uuidString })).sorted()
        guard !referenceLabels.isEmpty else {
            throw TranscriptCoreError.invalidSetting("Diarization accuracy requires at least one labeled reference interval.")
        }
        guard referenceLabels.count <= 16, hypothesisLabels.count <= 16 else {
            throw TranscriptCoreError.invalidSetting("Diarization accuracy fixtures can contain at most 16 speakers per side.")
        }

        let referenceIndexes = Dictionary(uniqueKeysWithValues: referenceLabels.enumerated().map { ($0.element, $0.offset) })
        let hypothesisIndexes = Dictionary(uniqueKeysWithValues: hypothesisLabels.enumerated().map { ($0.element, $0.offset) })
        var overlaps = Array(repeating: Array(repeating: 0.0, count: hypothesisLabels.count), count: referenceLabels.count)
        var events = validReference.flatMap { interval in
            [Event(time: interval.start, speaker: interval.speaker, isReference: true, entering: true),
             Event(time: interval.end, speaker: interval.speaker, isReference: true, entering: false)]
        }
        events += validHypothesis.flatMap { interval in
            let label = interval.speakerID.uuidString
            return [Event(time: interval.start, speaker: label, isReference: false, entering: true),
                    Event(time: interval.end, speaker: label, isReference: false, entering: false)]
        }
        events.sort {
            if $0.time != $1.time { return $0.time < $1.time }
            if $0.entering != $1.entering { return !$0.entering }
            if $0.isReference != $1.isReference { return $0.isReference }
            return $0.speaker < $1.speaker
        }

        func visitSpans(_ body: (Double, Set<String>, Set<String>) -> Void) {
            var referenceCounts: [String: Int] = [:]
            var hypothesisCounts: [String: Int] = [:]
            var index = 0
            while index < events.count {
                let time = events[index].time
                while index < events.count, events[index].time == time {
                    let event = events[index]
                    if event.isReference {
                        let count = referenceCounts[event.speaker, default: 0]
                        referenceCounts[event.speaker] = max(0, count + (event.entering ? 1 : -1))
                    } else {
                        let count = hypothesisCounts[event.speaker, default: 0]
                        hypothesisCounts[event.speaker] = max(0, count + (event.entering ? 1 : -1))
                    }
                    index += 1
                }
                guard index < events.count else { break }
                let duration = events[index].time - time
                if duration > 0 {
                    let activeReference = Set(referenceCounts.compactMap { $0.value > 0 ? $0.key : nil })
                    let activeHypothesis = Set(hypothesisCounts.compactMap { $0.value > 0 ? $0.key : nil })
                    body(duration, activeReference, activeHypothesis)
                }
            }
        }

        var missed = 0.0
        var falseAlarm = 0.0
        var referenceSpeakerTime = 0.0
        visitSpans { duration, activeReference, activeHypothesis in
            referenceSpeakerTime += Double(activeReference.count) * duration
            missed += Double(max(0, activeReference.count - activeHypothesis.count)) * duration
            falseAlarm += Double(max(0, activeHypothesis.count - activeReference.count)) * duration
            for referenceLabel in activeReference {
                for hypothesisLabel in activeHypothesis {
                    if let row = referenceIndexes[referenceLabel], let column = hypothesisIndexes[hypothesisLabel] {
                        overlaps[row][column] += duration
                    }
                }
            }
        }
        guard referenceSpeakerTime > 0 else {
            throw TranscriptCoreError.invalidSetting("Diarization accuracy references contain no active speaker time.")
        }

        let mapping = optimalMapping(referenceLabels, hypothesisLabels, overlaps)
        var intersections: [String: Double] = [:]
        var unions: [String: Double] = [:]
        var confusion = 0.0
        visitSpans { duration, activeReference, activeHypothesis in
            let correct = activeReference.reduce(into: 0) { value, label in
                if let mapped = mapping[label], activeHypothesis.contains(mapped) { value += 1 }
            }
            confusion += Double(max(0, min(activeReference.count, activeHypothesis.count) - correct)) * duration
            for referenceLabel in referenceLabels {
                let referenceActive = activeReference.contains(referenceLabel)
                let hypothesisActive = mapping[referenceLabel].map(activeHypothesis.contains) ?? false
                if referenceActive || hypothesisActive { unions[referenceLabel, default: 0] += duration }
                if referenceActive && hypothesisActive { intersections[referenceLabel, default: 0] += duration }
            }
        }
        let jaccard = referenceLabels.map { label -> Double in
            let union = unions[label, default: 0]
            return union > 0 ? 1 - intersections[label, default: 0] / union : 0
        }
        return DiarizationAccuracyScore(
            diarizationErrorRate: (missed + falseAlarm + confusion) / referenceSpeakerTime,
            jaccardErrorRate: jaccard.reduce(0, +) / Double(jaccard.count),
            missedSpeakerSeconds: missed,
            falseAlarmSpeakerSeconds: falseAlarm,
            confusionSpeakerSeconds: confusion,
            referenceSpeakerSeconds: referenceSpeakerTime
        )
    }

    private static func optimalMapping(
        _ referenceLabels: [String], _ hypothesisLabels: [String], _ overlaps: [[Double]]
    ) -> [String: String] {
        guard !referenceLabels.isEmpty, !hypothesisLabels.isEmpty else { return [:] }
        var memo: [MatchKey: (weight: Double, pairs: [Int: Int])] = [:]
        func solve(_ row: Int, _ mask: UInt64) -> (weight: Double, pairs: [Int: Int]) {
            guard row < referenceLabels.count else { return (0, [:]) }
            let key = MatchKey(row: row, mask: mask)
            if let cached = memo[key] { return cached }
            var best = solve(row + 1, mask)
            for column in hypothesisLabels.indices where mask & (UInt64(1) << UInt64(column)) == 0 {
                let suffix = solve(row + 1, mask | (UInt64(1) << UInt64(column)))
                let candidateWeight = overlaps[row][column] + suffix.weight
                if candidateWeight > best.weight {
                    var pairs = suffix.pairs
                    pairs[row] = column
                    best = (candidateWeight, pairs)
                }
            }
            memo[key] = best
            return best
        }
        let pairs = solve(0, 0).pairs
        return Dictionary(uniqueKeysWithValues: pairs.map { (referenceLabels[$0.key], hypothesisLabels[$0.value]) })
    }
}

public enum DiarizationService {
    public static let repositoryFolder = "speaker-diarization-coreml"
    public static let clusteringThreshold = DiarizationSensitivity.balanced.clusteringThreshold
    public static let minimumAssignmentCoverage = 0.30
    public static let minimumAssignmentConfidence = 0.12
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
        sensitivity: DiarizationSensitivity = .balanced,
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
        let manager = OfflineDiarizerManager(config: OfflineDiarizerConfig(clusteringThreshold: sensitivity.clusteringThreshold))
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
        mapping(output, to: segments).segments
    }

    public static func mapping(_ output: DiarizationOutput, to segments: [TranscriptSegment]) -> DiarizationMappingResult {
        let intervals = output.intervals.filter { $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
            .sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        var prefixMaximumEnds: [Double] = []
        prefixMaximumEnds.reserveCapacity(intervals.count)
        var maximumEnd = -Double.infinity
        for interval in intervals {
            maximumEnd = max(maximumEnd, interval.end)
            prefixMaximumEnds.append(maximumEnd)
        }
        var result = segments
        var splits: [Int: [TranscriptSegment]] = [:]
        let orderedSegments = segments.indices.sorted {
            let left = segments[$0]
            let right = segments[$1]
            if left.start.isFinite, right.start.isFinite {
                if left.start != right.start { return left.start < right.start }
                if left.end != right.end { return left.end < right.end }
                return $0 < $1
            }
            if left.start.isFinite != right.start.isFinite { return left.start.isFinite }
            return $0 < $1
        }
        for segmentIndex in orderedSegments {
            let source = segments[segmentIndex]
            guard source.start.isFinite, source.end.isFinite, source.end > source.start else {
                var invalid = source
                invalid.speakerID = nil
                invalid.hasOverlappingSpeech = false
                invalid.speakerAssignmentConfidence = nil
                result[segmentIndex] = invalid
                continue
            }
            let segmentAssignment = assignment(
                start: source.start, end: source.end,
                intervals: intervals, prefixMaximumEnds: prefixMaximumEnds
            )
            if let split = splitByTimedWords(source, intervals: intervals, prefixMaximumEnds: prefixMaximumEnds) {
                splits[segmentIndex] = split
            } else {
                var assigned = source
                assigned.speakerID = segmentAssignment.speakerID
                assigned.hasOverlappingSpeech = segmentAssignment.hasOverlap
                assigned.speakerAssignmentConfidence = segmentAssignment.confidence
                result[segmentIndex] = assigned
            }
        }
        let mapped = splits.isEmpty ? result : result.indices.flatMap { splits[$0] ?? [result[$0]] }
        let uncertain = mapped.reduce(into: 0) { count, segment in
            if segment.speakerID == nil && segment.speakerAssignmentConfidence != nil { count += 1 }
        }
        return DiarizationMappingResult(segments: mapped, uncertainSegmentCount: uncertain)
    }

    private struct Assignment {
        let speakerID: UUID?
        let confidence: Double?
        let hasOverlap: Bool
        let hasEvidence: Bool
    }

    private struct SpeakerCoverage {
        var total = 0.0
        var coveredThrough = -Double.infinity
    }

    private static func assignment(
        start: Double, end: Double,
        intervals: [DiarizationInterval], prefixMaximumEnds: [Double]
    ) -> Assignment {
        var lowerBound = 0
        var upperBound = prefixMaximumEnds.count
        while lowerBound < upperBound {
            let middle = lowerBound + (upperBound - lowerBound) / 2
            if prefixMaximumEnds[middle] <= start {
                lowerBound = middle + 1
            } else {
                upperBound = middle
            }
        }

        var candidate = lowerBound
        var coverageBySpeaker: [UUID: SpeakerCoverage] = [:]
        var hasOverlap = false
        var maximumEndBySpeaker: [UUID: Double] = [:]
        var latestSpeakerEnd: (speakerID: UUID, end: Double)?
        var secondLatestSpeakerEnd: (speakerID: UUID, end: Double)?

        func recordMaximumEnd(_ end: Double, for speakerID: UUID) {
            guard end > maximumEndBySpeaker[speakerID, default: -Double.infinity] else { return }
            maximumEndBySpeaker[speakerID] = end
            if latestSpeakerEnd?.speakerID == speakerID {
                latestSpeakerEnd?.end = end
            } else if secondLatestSpeakerEnd?.speakerID == speakerID {
                secondLatestSpeakerEnd?.end = end
                if let latest = latestSpeakerEnd, let second = secondLatestSpeakerEnd, second.end > latest.end {
                    latestSpeakerEnd = second
                    secondLatestSpeakerEnd = latest
                }
            } else if latestSpeakerEnd == nil || end > latestSpeakerEnd!.end {
                secondLatestSpeakerEnd = latestSpeakerEnd
                latestSpeakerEnd = (speakerID, end)
            } else if secondLatestSpeakerEnd == nil || end > secondLatestSpeakerEnd!.end {
                secondLatestSpeakerEnd = (speakerID, end)
            }
        }

        while candidate < intervals.count, intervals[candidate].start < end {
            let interval = intervals[candidate]
            let overlapStart = max(start, interval.start)
            let overlapEnd = min(end, interval.end)
            guard overlapEnd > overlapStart else {
                candidate += 1
                continue
            }

            let latestOtherSpeakerEnd = latestSpeakerEnd?.speakerID == interval.speakerID
                ? secondLatestSpeakerEnd?.end ?? -Double.infinity
                : latestSpeakerEnd?.end ?? -Double.infinity
            if latestOtherSpeakerEnd > overlapStart {
                hasOverlap = true
            }
            recordMaximumEnd(overlapEnd, for: interval.speakerID)

            var coverage = coverageBySpeaker[interval.speakerID] ?? SpeakerCoverage()
            let uniqueStart = max(overlapStart, coverage.coveredThrough)
            if overlapEnd > uniqueStart { coverage.total += overlapEnd - uniqueStart }
            coverage.coveredThrough = max(coverage.coveredThrough, overlapEnd)
            coverageBySpeaker[interval.speakerID] = coverage
            candidate += 1
        }
        var winner: (speakerID: UUID, total: Double)?
        var runnerUp = 0.0
        for (speakerID, coverage) in coverageBySpeaker {
            let isPreferred = winner.map {
                coverage.total > $0.total ||
                    (coverage.total == $0.total && speakerID.uuidString > $0.speakerID.uuidString)
            } ?? true
            if isPreferred {
                runnerUp = winner?.total ?? 0
                winner = (speakerID, coverage.total)
            } else if coverage.total > runnerUp {
                runnerUp = coverage.total
            }
        }
        guard let winner else {
            return Assignment(speakerID: nil, confidence: nil, hasOverlap: false, hasEvidence: false)
        }
        let duration = end - start
        let coverage = min(1, winner.total / duration)
        let confidence = min(1, max(0, (winner.total - runnerUp) / duration))
        let isConfident = coverage >= minimumAssignmentCoverage && confidence >= minimumAssignmentConfidence
        return Assignment(
            speakerID: isConfident ? winner.speakerID : nil,
            confidence: confidence,
            hasOverlap: hasOverlap,
            hasEvidence: true
        )
    }

    /// Word timestamps let a single ASR segment be divided at actual speaker
    /// changes instead of assigning the whole sentence to whichever speaker had
    /// the largest aggregate overlap.
    private static func splitByTimedWords(
        _ source: TranscriptSegment,
        intervals: [DiarizationInterval],
        prefixMaximumEnds: [Double]
    ) -> [TranscriptSegment]? {
        guard source.words.count > 1, source.editedText == source.rawText, source.audioAnchor == nil else { return nil }
        var previousStart = -Double.infinity
        var groups: [(speakerID: UUID?, overlap: Bool, words: [TranscriptWord], confidences: [Double])] = []
        for word in source.words {
            guard let start = word.start, let end = word.end,
                  start.isFinite, end.isFinite, end > start, start >= previousStart else { return nil }
            previousStart = start
            let assignment = assignment(
                start: start, end: end,
                intervals: intervals, prefixMaximumEnds: prefixMaximumEnds
            )
            let speakerID = assignment.speakerID
            if groups.last?.speakerID == speakerID {
                groups[groups.count - 1].overlap = groups[groups.count - 1].overlap || assignment.hasOverlap
                groups[groups.count - 1].words.append(word)
                if let confidence = assignment.confidence {
                    groups[groups.count - 1].confidences.append(confidence)
                }
            } else {
                groups.append((speakerID, assignment.hasOverlap, [word], assignment.confidence.map { [$0] } ?? []))
            }
        }
        let hasUncertainWord = groups.contains { $0.speakerID == nil && !$0.confidences.isEmpty }
        let hasKnownWord = groups.contains { $0.speakerID != nil }
        let hasUncoveredWord = groups.contains { $0.speakerID == nil && $0.confidences.isEmpty }
        guard Set(groups.compactMap { $0.speakerID }).count > 1 || hasUncertainWord || (hasKnownWord && hasUncoveredWord) else {
            return nil
        }
        return groups.compactMap { group in
            guard let start = group.words.first?.start, let end = group.words.last?.end else { return nil }
            let text = joinedWordText(group.words)
            guard !text.isEmpty else { return nil }
            return TranscriptSegment(
                start: start, end: end, speakerID: group.speakerID,
                rawText: text, words: group.words,
                isDeleted: source.isDeleted,
                fillersHidden: source.fillersHidden,
                hasOverlappingSpeech: group.overlap,
                timingIsApproximate: source.timingIsApproximate,
                isFavorite: source.isFavorite,
                speakerAssignmentConfidence: group.confidences.min(),
                transcriptionNeedsReview: source.transcriptionNeedsReview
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

    /// Finds the maximum total temporal overlap while allowing unmatched detected
    /// clusters to receive a new speaker identity.
    private static func maximumWeightAssignment(_ weights: [[Double]]) -> [Int?] {
        let rowCount = weights.count
        guard rowCount > 0 else { return [] }
        let realColumnCount = weights.first?.count ?? 0
        let columnCount = realColumnCount + rowCount
        let maximumWeight = weights.flatMap { $0 }.max() ?? 0
        var rowPotential = [Double](repeating: 0, count: rowCount + 1)
        var columnPotential = [Double](repeating: 0, count: columnCount + 1)
        var matchedRow = [Int](repeating: 0, count: columnCount + 1)
        var previousColumn = [Int](repeating: 0, count: columnCount + 1)

        for row in 1...rowCount {
            matchedRow[0] = row
            var currentColumn = 0
            var minimumReducedCost = [Double](repeating: .infinity, count: columnCount + 1)
            var used = [Bool](repeating: false, count: columnCount + 1)
            repeat {
                used[currentColumn] = true
                let currentRow = matchedRow[currentColumn]
                var delta = Double.infinity
                var nextColumn = 0
                for column in 1...columnCount where !used[column] {
                    let weight = column <= realColumnCount ? weights[currentRow - 1][column - 1] : 0
                    let reducedCost = maximumWeight - weight - rowPotential[currentRow] - columnPotential[column]
                    if reducedCost < minimumReducedCost[column] {
                        minimumReducedCost[column] = reducedCost
                        previousColumn[column] = currentColumn
                    }
                    if minimumReducedCost[column] < delta {
                        delta = minimumReducedCost[column]
                        nextColumn = column
                    }
                }
                for column in 0...columnCount {
                    if used[column] {
                        rowPotential[matchedRow[column]] += delta
                        columnPotential[column] -= delta
                    } else {
                        minimumReducedCost[column] -= delta
                    }
                }
                currentColumn = nextColumn
            } while matchedRow[currentColumn] != 0

            repeat {
                let priorColumn = previousColumn[currentColumn]
                matchedRow[currentColumn] = matchedRow[priorColumn]
                currentColumn = priorColumn
            } while currentColumn != 0
        }

        var assignments = [Int?](repeating: nil, count: rowCount)
        if realColumnCount > 0 {
            for column in 1...realColumnCount where matchedRow[column] > 0 {
                let row = matchedRow[column] - 1
                let realColumn = column - 1
                if weights[row][realColumn] > 0 { assignments[row] = realColumn }
            }
        }
        return assignments
    }

    /// Reuses existing user-facing speaker identities when diarizing a replacement range.
    public static func reconciling(
        _ output: DiarizationOutput, replacing range: TranscriptTimeRange, in document: TranscriptDocument
    ) -> DiarizationOutput {
        let existing = document.segments.filter {
            $0.speakerID != nil && $0.start.isFinite && $0.end.isFinite && $0.end > $0.start &&
                $0.start < range.end && $0.end > range.start
        }
        let existingIDs = Set(existing.compactMap(\.speakerID))
        let existingSpeakers = document.speakers.filter { existingIDs.contains($0.id) }
        var weights = Array(
            repeating: Array(repeating: 0.0, count: existingSpeakers.count),
            count: output.speakers.count
        )
        let detectedIndexes = Dictionary(uniqueKeysWithValues: output.speakers.enumerated().map { ($0.element.id, $0.offset) })
        let existingIndexes = Dictionary(uniqueKeysWithValues: existingSpeakers.enumerated().map { ($0.element.id, $0.offset) })
        for interval in output.intervals where interval.start.isFinite && interval.end.isFinite && interval.end > interval.start {
            guard let row = detectedIndexes[interval.speakerID] else { continue }
            for segment in existing {
                guard let existingID = segment.speakerID, let column = existingIndexes[existingID] else { continue }
                let overlap = max(0, min(interval.end, segment.end) - max(interval.start, segment.start))
                if overlap > 0 { weights[row][column] += overlap }
            }
        }
        var mapping: [UUID: UUID] = [:]
        for (row, column) in maximumWeightAssignment(weights).enumerated() {
            guard let column else { continue }
            mapping[output.speakers[row].id] = existingSpeakers[column].id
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
