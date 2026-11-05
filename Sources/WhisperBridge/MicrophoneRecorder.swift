@preconcurrency import AVFoundation
import Foundation

@MainActor
final class MicrophoneRecorder {
    private let engine = AVAudioEngine()
    private var output: AVAudioFile?
    private(set) var destination: URL?

    func start() async throws -> URL {
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        guard allowed else { throw AppFailure.decodeFailed("Microphone access is required to record.") }
        let directory: URL
        if let override = ProcessInfo.processInfo.environment["WHISPERBRIDGE_DATA_DIR"] {
            directory = URL(fileURLWithPath: override, isDirectory: true).appending(path: "recordings", directoryHint: .isDirectory)
        } else {
            directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "WhisperBridge/recordings", directoryHint: .isDirectory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = directory.appending(path: "Recording-\(ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-"))-(UUID().uuidString.prefix(8)).wav")
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else { throw AppFailure.noAudioTrack }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        output = file; destination = url
        input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in try? self?.output?.write(from: buffer) }
        engine.prepare()
        try engine.start()
        return url
    }

    func stop() -> URL? {
        guard engine.isRunning else { return destination }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        output = nil
        return destination
    }
}
