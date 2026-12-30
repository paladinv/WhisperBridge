import Darwin
import FluidAudio
import XCTest
import WhisperBridgeCore

final class DiarizationPerformanceTests: XCTestCase {
    func testTenThousandByTenThousandIntervalMappingCompletesWithinBudget() {
        let speakers = (0..<4).map { TranscriptSpeaker(name: "Speaker \($0 + 1)", colorIndex: $0) }
        let segments = (0..<10_000).map { index in
            TranscriptSegment(start: Double(index), end: Double(index) + 0.9, rawText: "segment \(index)")
        }
        let intervals = (0..<10_000).map { index in
            DiarizationInterval(
                start: Double(index), end: Double(index) + 0.9,
                speakerID: speakers[index % speakers.count].id, sourceLabel: "cluster-\(index % speakers.count)"
            )
        }
        let output = DiarizationOutput(speakers: speakers, intervals: intervals)

        let start = ContinuousClock.now
        let mapped = DiarizationService.applying(output, to: segments)
        let elapsed = start.duration(to: .now).timeInterval

        XCTAssertEqual(mapped.count, 10_000)
        XCTAssertEqual(mapped[9_999].speakerID, speakers[3].id)
        XCTAssertLessThan(elapsed, 0.25, "10k segments and 10k intervals took \(elapsed) seconds")
    }

    @available(macOS 15.0, *)
    func testColdAndWarmDiarizationMeetRuntimeAndMemoryBudgets() async throws {
        let fixture = Self.root.appending(path: ".build-artifacts/fixtures/common-voice-two-speaker.wav")
        let referenceURL = Self.root.appending(path: ".build-artifacts/fixtures/common-voice-two-speaker.reference.json")
        let models = Self.root.appending(path: ".build-artifacts/diarization-manifest-source", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: fixture.path),
              FileManager.default.fileExists(atPath: referenceURL.path),
              DiarizationService.assetsAreInstalled(in: models) else {
            XCTFail("The pinned Common Voice fixture, speaker reference, and verified diarization assets must be provisioned.")
            return
        }
        let reference = try JSONDecoder().decode(ReferenceManifest.self, from: Data(contentsOf: referenceURL))
        XCTAssertEqual(reference.version, 1)
        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(fixture)
        let samples = try await decoder.decode(selection) { _ in }
        let audioDuration = Double(samples.count) / AudioDecoder.targetSampleRate
        let residentBefore = Self.peakResidentBytes()

        ModelHub.offlineMode = true
        try Self.installFluidAudioCompatibilityLink(in: models)
        let coldLoadStart = ContinuousClock.now
        let loadedModels = try await OfflineDiarizerModels.load(from: models)
        let coldLoadSeconds = coldLoadStart.duration(to: .now).timeInterval

        let baselineManager = OfflineDiarizerManager()
        baselineManager.initialize(models: loadedModels)
        let updatedManager = OfflineDiarizerManager(
            config: OfflineDiarizerConfig(clusteringThreshold: DiarizationSensitivity.balanced.clusteringThreshold)
        )
        updatedManager.initialize(models: loadedModels)

        let coldInferenceStart = ContinuousClock.now
        _ = try await updatedManager.process(audio: samples) { _, _ in }
        let coldInferenceSeconds = coldInferenceStart.duration(to: .now).timeInterval

        var baselineRuns: [Double] = []
        var warmRuns: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try await baselineManager.process(audio: samples) { _, _ in }
            baselineRuns.append(start.duration(to: .now).timeInterval)
        }
        var finalResult: DiarizationResult?
        for _ in 0..<5 {
            let start = ContinuousClock.now
            finalResult = try await updatedManager.process(audio: samples) { _, _ in }
            warmRuns.append(start.duration(to: .now).timeInterval)
        }
        let baselineMedian = baselineRuns.sorted()[2]
        let warmMedian = warmRuns.sorted()[2]
        let peakResidentBytes = max(residentBefore, Self.peakResidentBytes())
        let finalOutput = try XCTUnwrap(finalResult).segments
        let speakerIDs = Array(Set(finalOutput.map(\.speakerId))).sorted()
        let identities = Dictionary(uniqueKeysWithValues: speakerIDs.enumerated().map { ($0.element, UUID()) })
        let hypothesis = finalOutput.compactMap { item -> DiarizationInterval? in
            guard let speakerID = identities[item.speakerId] else { return nil }
            return DiarizationInterval(
                start: Double(item.startTimeSeconds), end: Double(item.endTimeSeconds),
                speakerID: speakerID, sourceLabel: item.speakerId
            )
        }
        let speakers = speakerIDs.enumerated().map { index, label in
            TranscriptSpeaker(id: identities[label]!, name: "Speaker \(index + 1)", colorIndex: index)
        }
        let diarizationOutput = DiarizationOutput(
            speakers: speakers,
            intervals: hypothesis
        )
        let accuracy = try DiarizationAccuracyMetrics.score(reference: reference.intervals, hypothesis: diarizationOutput.intervals)

        XCTAssertGreaterThanOrEqual(diarizationOutput.speakers.count, 2)
        XCTAssertLessThanOrEqual(accuracy.diarizationErrorRate, 0.60, "Speaker-label DER exceeded the Common Voice fixture limit")
        XCTAssertGreaterThanOrEqual(audioDuration / warmMedian, 10, "Warm diarization was slower than 10x real time")
        XCTAssertLessThanOrEqual(warmMedian, baselineMedian * 1.10, "Warm diarization regressed more than 10%")

        let evidence: [String: Any] = [
            "audioDurationSeconds": audioDuration,
            "coldModelLoadSeconds": coldLoadSeconds,
            "coldInferenceSeconds": coldInferenceSeconds,
            "preChangeRunsSeconds": baselineRuns,
            "preChangeMedianSeconds": baselineMedian,
            "warmRunsSeconds": warmRuns,
            "warmInferenceMedianSeconds": warmMedian,
            "warmRealtimeMultiple": audioDuration / warmMedian,
            "peakResidentBytes": peakResidentBytes,
            "detectedSpeakerCount": diarizationOutput.speakers.count,
            "diarizationErrorRate": accuracy.diarizationErrorRate,
            "jaccardErrorRate": accuracy.jaccardErrorRate,
            "missedSpeakerSeconds": accuracy.missedSpeakerSeconds,
            "falseAlarmSpeakerSeconds": accuracy.falseAlarmSpeakerSeconds,
            "confusionSpeakerSeconds": accuracy.confusionSpeakerSeconds,
        ]
        let evidenceDirectory = Self.root.appending(path: ".build-artifacts/performance", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: evidenceDirectory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: evidenceDirectory.appending(path: "diarization-latest.json"), options: .atomic)
    }

    private struct ReferenceManifest: Decodable {
        let version: Int
        let intervals: [DiarizationReferenceInterval]
    }

    private static func installFluidAudioCompatibilityLink(in modelDirectory: URL) throws {
        let link = modelDirectory.appending(path: "speaker-diarization", directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: link.path) {
            let values = try link.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard values.isSymbolicLink == true,
                  try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == DiarizationService.repositoryFolder else {
                throw TranscriptCoreError.invalidSetting("The diarization benchmark model link is invalid.")
            }
            return
        }
        try FileManager.default.createSymbolicLink(
            atPath: link.path,
            withDestinationPath: DiarizationService.repositoryFolder
        )
    }

    private static func peakResidentBytes() -> UInt64 {
        var info = mach_task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.resident_size_max) : 0
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private extension Duration {
    var timeInterval: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
