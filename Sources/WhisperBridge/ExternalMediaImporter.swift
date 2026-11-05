import Foundation

actor ExternalMediaImporter {
    static let supportedExtensions: Set<String> = ["mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "mov", "mp4"]

    static func supportsImport(_ source: URL) -> Bool {
        supportedExtensions.contains(source.pathExtension.lowercased())
    }

    nonisolated static func fileURL(from droppedItem: NSSecureCoding?) -> URL? {
        if let url = droppedItem as? URL { return url }
        if let url = droppedItem as? NSURL { return url as URL }
        if let data = droppedItem as? Data {
            return URL(dataRepresentation: data, relativeTo: nil)
                ?? String(data: data, encoding: .utf8).flatMap(URL.init(string:))
        }
        if let value = droppedItem as? String { return URL(string: value) }
        return nil
    }

    static func isYouTubeURL(_ source: URL) -> Bool {
        let host = source.host?.lowercased() ?? ""
        return source.scheme == "https" && (host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com"))
    }

    private func executable(_ names: [String]) throws -> URL {
        for name in names {
            if let url = Bundle.main.url(forAuxiliaryExecutable: name), FileManager.default.isExecutableFile(atPath: url.path) { return url }
            let development = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Vendor/MediaTools/\(name)")
            if FileManager.default.isExecutableFile(atPath: development.path) { return development }
        }
        throw AppFailure.decodeFailed("The bundled media tools are missing. Reinstall WhisperBridge.")
    }

    func normalizeForTranscription(_ source: URL, directory: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = directory.appending(path: "\(UUID().uuidString)-\(source.deletingPathExtension().lastPathComponent).wav")
        let ffmpeg = try executable(["ffmpeg"])
        try await run(ffmpeg, arguments: ["-nostdin", "-hide_banner", "-loglevel", "error", "-i", source.path, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_f32le", destination.path])
        return destination
    }

    func downloadYouTube(_ source: URL, directory: URL) async throws -> URL {
        guard Self.isYouTubeURL(source) else {
            throw AppFailure.decodeFailed("Enter a public youtube.com or youtu.be URL.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let job = directory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: job, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let ytDLP = try executable(["yt-dlp_macos", "yt-dlp"])
        let ffmpeg = try executable(["ffmpeg"])
        let output = job.appending(path: "video.m4a")
        try await run(ytDLP, arguments: ["--no-update", "--no-playlist", "--no-part", "--restrict-filenames", "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path, "-f", "bestaudio", "-x", "--audio-format", "m4a", "-o", output.path, source.absoluteString])
        guard FileManager.default.fileExists(atPath: output.path) else { throw AppFailure.decodeFailed("YouTube did not return a usable audio stream.") }
        return output
    }

    private func run(_ executable: URL, arguments: [String]) async throws {
        let process = Process(); process.executableURL = executable; process.arguments = arguments
        let diagnostics = Pipe(); process.standardError = diagnostics; process.standardOutput = Pipe()
        try process.run()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in process.terminationHandler = { _ in continuation.resume() } }
        } onCancel: {
            process.terminate()
        }
        if Task.isCancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
            let message = String(data: data.suffix(4_096), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppFailure.decodeFailed(message?.isEmpty == false ? message! : "The bundled media tool failed.")
        }
    }
}
