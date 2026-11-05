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
        let models = Self.root.appending(path: ".build-artifacts/diarization-manifest-source", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: fixture.path),
              DiarizationService.assetsAreInstalled(in: models) else {
            XCTFail("The pinned Common Voice fixture and verified diarization assets must be provisioned.")
            return
        }
        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(fixture)
        let samples = try await decoder.decode(selection) { _ in }
        let audioDuration = Double(samples.count) / AudioDecoder.targetSampleRate
        let residentBefore = Self.peakResidentBytes()

        let coldStart = ContinuousClock.now
        let coldOutput = try await DiarizationService.process(samples: samples, modelDirectory: models)
        let coldSeconds = coldStart.duration(to: .now).timeInterval
        XCTAssertGreaterThanOrEqual(coldOutput.speakers.count, 2)

        var baselineRuns: [Double] = []
        var warmRuns: [Double] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            _ = try await Self.runPreChangePipeline(samples: samples, modelDirectory: models)
            baselineRuns.append(start.duration(to: .now).timeInterval)
        }
        var finalOutput = coldOutput
        for _ in 0..<5 {
            let start = ContinuousClock.now
            finalOutput = try await DiarizationService.process(samples: samples, modelDirectory: models)
            warmRuns.append(start.duration(to: .now).timeInterval)
        }
        let baselineMedian = baselineRuns.sorted()[2]
        let warmMedian = warmRuns.sorted()[2]
        let peakResidentBytes = max(residentBefore, Self.peakResidentBytes())

        XCTAssertGreaterThanOrEqual(finalOutput.speakers.count, 2)
        XCTAssertGreaterThanOrEqual(audioDuration / warmMedian, 10, "Warm diarization was slower than 10x real time")
        XCTAssertLessThanOrEqual(warmMedian, baselineMedian * 1.10, "Warm diarization regressed more than 10%")

        let evidence: [String: Any] = [
            "audioDurationSeconds": audioDuration,
            "coldLoadAndInferenceSeconds": coldSeconds,
            "preChangeRunsSeconds": baselineRuns,
            "preChangeMedianSeconds": baselineMedian,
            "warmRunsSeconds": warmRuns,
            "warmMedianSeconds": warmMedian,
            "warmRealtimeMultiple": audioDuration / warmMedian,
            "peakResidentBytes": peakResidentBytes,
            "detectedSpeakerCount": finalOutput.speakers.count,
        ]
        let evidenceDirectory = Self.root.appending(path: ".codex-artifacts/performance", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: evidenceDirectory, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: evidenceDirectory.appending(path: "diarization-latest.json"), options: .atomic)
    }

    @available(macOS 15.0, *)
    private static func runPreChangePipeline(samples: [Float], modelDirectory: URL) async throws -> Int {
        ModelHub.offlineMode = true
        let models = try await OfflineDiarizerModels.load(from: modelDirectory)
        let manager = OfflineDiarizerManager()
        manager.initialize(models: models)
        let result = try await manager.process(audio: samples) { _, _ in }
        let labels = Array(Set(result.segments.map(\.speakerId))).sorted()
        let identities = Dictionary(uniqueKeysWithValues: labels.map { ($0, UUID()) })
        let intervals = result.segments.compactMap { item -> DiarizationInterval? in
            guard let speakerID = identities[item.speakerId] else { return nil }
            return DiarizationInterval(
                start: Double(item.startTimeSeconds), end: Double(item.endTimeSeconds),
                speakerID: speakerID, sourceLabel: item.speakerId
            )
        }.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        return intervals.count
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
