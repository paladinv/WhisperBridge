@preconcurrency import AVFoundation
import XCTest
import WhisperBridgeCore
final class AudioDecoderTests: XCTestCase {
    func testDecodesWaveToWhisperSampleRate() async throws {
        let url = Self.artifactRoot.appending(path: "decoder-tone.wav")
        try FileManager.default.createDirectory(at: Self.artifactRoot, withIntermediateDirectories: true)
        try Self.writeTone(to: url, sampleRate: 44_100, seconds: 1)

        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(url)
        let samples = try await decoder.decode(selection) { _ in }

        XCTAssertEqual(selection.duration, 1, accuracy: 0.02)
        XCTAssertEqual(samples.count, 16_000, accuracy: 100)
        XCTAssertGreaterThan(samples.map(abs).max() ?? 0, 0.05)
    }

    func testDecodesOnlySelectedTimeRange() async throws {
        let url = Self.artifactRoot.appending(path: "decoder-range-tone.wav")
        try FileManager.default.createDirectory(at: Self.artifactRoot, withIntermediateDirectories: true)
        try Self.writeTone(to: url, sampleRate: 44_100, seconds: 2)

        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(url)
        let range = TranscriptTimeRange(start: 0.5, end: 1.25)
        let samples = try await decoder.decode(selection, range: range) { _ in }

        XCTAssertEqual(samples.count, 12_000, accuracy: 160)
        XCTAssertLessThan(samples.count, 16_000)
    }

    func testPreservesSelectableStereoChannelsForSpeakerSeparation() async throws {
        let url = Self.artifactRoot.appending(path: "decoder-stereo-tone.wav")
        try FileManager.default.createDirectory(at: Self.artifactRoot, withIntermediateDirectories: true)
        try Self.writeStereoTone(to: url, seconds: 1)

        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(url)
        XCTAssertEqual(selection.channelCount, 2)
        let left = try await decoder.decode(selection, channel: .left) { _ in }
        let right = try await decoder.decode(selection, channel: .right) { _ in }

        XCTAssertEqual(left.count, 16_000, accuracy: 100)
        XCTAssertEqual(right.count, 16_000, accuracy: 100)
        XCTAssertEqual(left.map { abs($0) }.max() ?? 0, 0.2, accuracy: 0.02)
        XCTAssertEqual(right.map { abs($0) }.max() ?? 0, 0.6, accuracy: 0.03)
    }

    func testBuildsFixedSizeWaveformFromAudioSamples() async throws {
        let url = Self.artifactRoot.appending(path: "decoder-waveform-tone.wav")
        try FileManager.default.createDirectory(at: Self.artifactRoot, withIntermediateDirectories: true)
        try Self.writeTone(to: url, sampleRate: 44_100, seconds: 1)

        let decoder = AudioDecoder()
        let selection = try await decoder.inspect(url)
        let waveform = try await decoder.waveform(selection, binCount: 64)

        XCTAssertEqual(waveform.count, 64)
        XCTAssertEqual(waveform.max() ?? 0, 1, accuracy: 0.001)
        XCTAssertGreaterThan(waveform.filter { $0 > 0.5 }.count, 48)
    }

    func testRejectsFileWithAudioExtensionButInvalidContents() async throws {
        let url = Self.artifactRoot.appending(path: "invalid.mp3")
        try FileManager.default.createDirectory(at: Self.artifactRoot, withIntermediateDirectories: true)
        try Data("not audio".utf8).write(to: url)

        do {
            _ = try await AudioDecoder().inspect(url)
            XCTFail("Invalid audio should not be accepted")
        } catch {
            XCTAssertFalse(error.localizedDescription.isEmpty)
        }
    }

    private static func writeTone(to url: URL, sampleRate: Double, seconds: Double) throws {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
        let frameCount = AVAudioFrameCount(sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let channel = buffer.floatChannelData![0]
        let angularFrequency = 2.0 * Double.pi * 440.0
        for frame in 0..<Int(frameCount) {
            let phase = angularFrequency * Double(frame) / sampleRate
            channel[frame] = Float(0.2 * sin(phase))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    private static func writeStereoTone(to url: URL, seconds: Double) throws {
        let sampleRate = 16_000.0
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 2, interleaved: false)!
        let frameCount = AVAudioFrameCount(sampleRate * seconds)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount
        let left = buffer.floatChannelData![0]
        let right = buffer.floatChannelData![1]
        for frame in 0..<Int(frameCount) {
            let phase = 2.0 * Double.pi * 440.0 * Double(frame) / sampleRate
            left[frame] = Float(0.2 * sin(phase))
            right[frame] = Float(0.6 * sin(phase))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    static let artifactRoot: URL = {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: ".build-artifacts/test-runtime", directoryHint: .isDirectory)
    }()
}
