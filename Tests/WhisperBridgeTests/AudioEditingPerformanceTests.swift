import Foundation
import AVFoundation
import XCTest
import WhisperBridgeCore

final class AudioEditingPerformanceTests: XCTestCase {
    func testThousandClipTimelineValidationAndEditingStayMetadataOnly() throws {
        let sources = (0..<32).map { AudioSource(displayName: "Source \($0)", duration: 7_200) }
        var tracks: [AudioTrack] = []
        for trackIndex in 0..<32 {
            var clips: [AudioClip] = []
            for clipIndex in 0..<32 {
                let sourceRange = TranscriptTimeRange(start: Double(clipIndex), end: Double(clipIndex + 1))
                clips.append(AudioClip(sourceID: sources[trackIndex].id, sourceRange: sourceRange,
                                       timelineStart: Double(clipIndex * 2)))
            }
            tracks.append(AudioTrack(name: "Track \(trackIndex)", clips: clips))
        }
        let timeline = AudioTimeline(sources: sources, tracks: tracks)
        let selected = tracks[17].clips[19]
        let start = ContinuousClock.now
        var value = try timeline.validated()
        for index in 0..<1_000 {
            value = try AudioTimelineEditor.move(value, trackID: tracks[17].id, clipID: selected.id, to: Double(index % 120))
        }
        let elapsed = start.duration(to: .now).audioSeconds
        XCTAssertEqual(value.tracks.count, 32)
        XCTAssertEqual(value.tracks.flatMap(\.clips).count, 1_024)
        XCTAssertLessThan(elapsed, 5, "Validating and moving 1,024-clip metadata 1,000 times took \(elapsed) seconds")
    }

    func testWaveformTileCacheHonorsItsExplicitMemoryBudget() async {
        let budget = 64 * 1_024
        let cache = WaveformTileCache(maximumBytes: budget)
        for index in 0..<128 {
            let key = WaveformTileCache.Key(assetID: "fixture", startBin: index * 4_096, binCount: 4_096, resolution: 1)
            await cache.insert([Float](repeating: Float(index), count: 4_096), for: key)
        }
        let bytes = await cache.byteCount
        XCTAssertLessThanOrEqual(bytes, budget)
        let newest = await cache.value(for: .init(assetID: "fixture", startBin: 127 * 4_096, binCount: 4_096, resolution: 1))
        XCTAssertNotNil(newest)
    }

    @MainActor
    func testPlaybackEngineDoesNotInitializeWithoutAnOpenTimeline() {
        let engine = AudioStudioPlaybackEngine()
        XCTAssertFalse(engine.isInitialized)
        XCTAssertFalse(engine.isPlaying)
        XCTAssertEqual(AudioStudioPlaybackEngine.schedulingWindow, 30)
    }

    func testOfflineRenderIsDeterministicAndFasterThanRealTime() async throws {
        let root = Self.artifactRoot.appending(path: "audio-render-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceURL = root.appending(path: "source.wav")
        try Self.writeSineWave(to: sourceURL, duration: 2)
        let source = AudioSource(displayName: "source.wav", duration: 2, sampleRate: 48_000, channelCount: 2)
        let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: 2), fadeIn: 0.05, fadeOut: 0.05)
        let timeline = AudioTimeline(sources: [source], tracks: [AudioTrack(name: "Voice", clips: [clip])])
        let renderer = AudioStudioRenderer()
        let settings = AudioExportSettings(container: .wav, sampleRate: 48_000, channelCount: 2, pcmDepth: .float32)
        let first = root.appending(path: "first.wav")
        let second = root.appending(path: "second.wav")
        let start = ContinuousClock.now
        try await renderer.render(timeline: timeline, sourceURLs: [source.id: sourceURL], settings: settings,
                                  range: nil, destination: first, progress: { _ in })
        let elapsed = start.duration(to: .now).audioSeconds
        try await renderer.render(timeline: timeline, sourceURLs: [source.id: sourceURL], settings: settings,
                                  range: nil, destination: second, progress: { _ in })
        XCTAssertLessThan(elapsed, 2, "Two seconds of offline audio rendered in \(elapsed) seconds")
        XCTAssertEqual(try Data(contentsOf: first), try Data(contentsOf: second))
    }

    private static let artifactRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: ".codex-artifacts/test-runtime", directoryHint: .isDirectory)

    private static func writeSineWave(to url: URL, duration: TimeInterval) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
        let frames = AVAudioFrameCount(duration * format.sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for channel in 0..<Int(format.channelCount) {
            guard let samples = buffer.floatChannelData?[channel] else { continue }
            for frame in 0..<Int(frames) {
                samples[frame] = 0.2 * sin(Float(frame) * 2 * .pi * 440 / 48_000)
            }
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

private extension Duration {
    var audioSeconds: TimeInterval {
        let value = components
        return Double(value.seconds) + Double(value.attoseconds) / 1_000_000_000_000_000_000
    }
}
