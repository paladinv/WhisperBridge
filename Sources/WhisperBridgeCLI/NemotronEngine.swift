import Foundation

/// Shared by Transcript Studio and the plugin helper. The bundled NeMo-Speech.cpp
/// executable only receives verified local GGUF paths and a local PCM WAV file.
struct NemotronEngine: Sendable {
    static let maximumDurationSeconds = 3_600.0
    static let minimumMemoryBytes: UInt64 = 32 * 1_024 * 1_024 * 1_024

    static func runtimeURL() -> URL? {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let candidates = [
            Bundle.main.resourceURL?.appending(path: "nemo-speech/bin/nemo-speech"),
            executable.deletingLastPathComponent().appending(path: "nemo-speech/bin/nemo-speech")
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func hasEnoughMemory() -> Bool {
        ProcessInfo.processInfo.physicalMemory >= minimumMemoryBytes
    }

    func transcribe(
        samples: [Float], modelDirectory: URL, entryFile: String,
        language: String, diarize: Bool, wordTimestamps: Bool
    ) async throws -> MLXTranscriptionResult {
        guard Double(samples.count) / 16_000 <= Self.maximumDurationSeconds else {
            throw AppFailure.audioTooLong
        }
        guard Self.hasEnoughMemory() else {
            throw AppFailure.modelUnsupported("Nemotron requires at least 32 GB of unified memory.")
        }
        guard let runtime = Self.runtimeURL() else {
            throw AppFailure.modelUnsupported("The bundled NeMo-Speech.cpp runtime is missing. Reinstall WhisperBridge.")
        }
        let model = modelDirectory.appending(path: entryFile)
        let encoder = modelDirectory.appending(path: "NVIDIA-Nemotron-3.5-Transcribe-30B-A4B-Encoder-F16.gguf")
        guard FileManager.default.isReadableFile(atPath: model.path),
              FileManager.default.isReadableFile(atPath: encoder.path) else {
            throw AppFailure.modelUnavailable
        }

        let scratch = modelDirectory.appending(path: ".runtime-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let wave = scratch.appending(path: "audio.wav")
        let output = scratch.appending(path: "transcript.json")
        let error = scratch.appending(path: "runtime.log")
        try Self.writeWAV(samples, to: wave)
        try Data().write(to: error)

        let process = Process()
        process.executableURL = runtime
        process.arguments = ["transcribe", wave.path, "--model", model.path,
                             "--salm-encoder", encoder.path, "--format", "json",
                             "--output", output.path, "--backend", "metal"]
        if language != "auto" { process.arguments! += ["--language", language] }
        if diarize {
            process.arguments! += [
                "--diarize", "--instruction",
                "Transcribe this audio with punctuation and capitalization. Include all spoken words and verbal fillers. Write numbers in their standard written form. Put speaker tags <spk:0> <spk:1> <spk:2> <spk:3> <spk:4> <spk:5> <spk:6> <spk:7> on the transcription."
            ]
        }
        else if wordTimestamps { process.arguments! += ["--word-times"] }
        process.standardOutput = try FileHandle(forWritingTo: error)
        process.standardError = process.standardOutput
        try process.run()
        await withTaskCancellationHandler {
            process.waitUntilExit()
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            throw AppFailure.modelUnsupported("NeMo-Speech.cpp could not transcribe this recording. \(String((try? String(contentsOf: error, encoding: .utf8))?.suffix(300) ?? ""))")
        }
        return try Self.parse(try Data(contentsOf: output), diarize: diarize, wordTimestamps: wordTimestamps)
    }

    static func parse(_ data: Data, diarize: Bool, wordTimestamps: Bool) throws -> MLXTranscriptionResult {
        let raw = try JSONDecoder().decode(RuntimeResponse.self, from: data)
        let transcript = raw.text
            .replacingOccurrences(of: #"<spk:[0-9]+>"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { throw AppFailure.noSpeech }
        let language = raw.languages.first.flatMap { $0 == "und" ? nil : $0 }
        guard diarize || wordTimestamps, !raw.words.isEmpty else {
            return MLXTranscriptionResult(text: transcript, detectedLanguage: language, segments: [])
        }
        let words = raw.words
        guard words.allSatisfy({ !$0.word.isEmpty && $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.end >= $0.start }) else {
            return MLXTranscriptionResult(text: transcript, detectedLanguage: language, segments: [])
        }
        guard let tokens = alignedTokens(words, in: transcript) else {
            // The runtime may return text without a usable alignment. Keep its
            // transcript and let the caller mark the timing as approximate.
            return MLXTranscriptionResult(text: transcript, detectedLanguage: language, segments: [])
        }
        var segments: [HelperSegment] = []
        var current: [HelperWord] = []
        var currentSpeaker: String?
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let text = current.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            segments.append(HelperSegment(start: first.start, end: last.end, text: text,
                                          speaker: currentSpeaker, words: current))
            current = []
        }
        for (index, word) in words.enumerated() {
            let speaker = diarize ? word.speaker.map { "Speaker \($0)" } : nil
            if let previous = current.last,
               (speaker != currentSpeaker || word.start - (previous.end ?? word.start) > 1.2 || current.count >= 40) {
                flush()
            }
            if current.isEmpty { currentSpeaker = speaker }
            current.append(HelperWord(start: word.start, end: word.end, text: tokens[index]))
        }
        flush()
        return MLXTranscriptionResult(text: transcript, detectedLanguage: language, segments: segments)
    }

    private static func alignedTokens(_ words: [RuntimeWord], in transcript: String) -> [String]? {
        let wordText = words.map(\.word).joined()
        guard alignmentKey(wordText) == alignmentKey(transcript) else { return nil }
        var cursor = transcript.startIndex
        var matches: [Range<String.Index>] = []
        for word in words {
            guard let match = transcript.range(of: word.word, options: [.caseInsensitive, .diacriticInsensitive], range: cursor..<transcript.endIndex) else {
                return nil
            }
            matches.append(match)
            cursor = match.upperBound
        }
        return words.indices.map { index in
            let match = matches[index]
            let start = index == 0 ? transcript.startIndex : match.lowerBound
            let end = index + 1 < matches.count ? matches[index + 1].lowerBound : transcript.endIndex
            return String(transcript[start..<end])
        }
    }

    private static func alignmentKey(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init)
            .joined()
    }

    private static func writeWAV(_ samples: [Float], to url: URL) throws {
        let dataLength = UInt32(samples.count * 2)
        var header = Data()
        header.append(contentsOf: Array("RIFF".utf8))
        header.appendLE(dataLength + 36)
        header.append(contentsOf: Array("WAVEfmt ".utf8))
        header.appendLE(UInt32(16))
        header.appendLE(UInt16(1))
        header.appendLE(UInt16(1))
        header.appendLE(UInt32(16_000))
        header.appendLE(UInt32(32_000))
        header.appendLE(UInt16(2))
        header.appendLE(UInt16(16))
        header.append(contentsOf: Array("data".utf8))
        header.appendLE(dataLength)
        try header.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        for start in stride(from: 0, to: samples.count, by: 32_768) {
            var chunk = Data(capacity: min(32_768, samples.count - start) * 2)
            for sample in samples[start..<min(samples.count, start + 32_768)] {
                let value = Int16((max(-1, min(1, sample)) * 32_767).rounded())
                chunk.appendLE(value)
            }
            try handle.write(contentsOf: chunk)
        }
    }
}

private struct RuntimeResponse: Decodable {
    let text: String
    let languages: [String]
    let words: [RuntimeWord]
}

private struct RuntimeWord: Decodable {
    let word: String
    let start: Double
    let end: Double
    let speaker: Int?
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var value = value.littleEndian
        Swift.withUnsafeBytes(of: &value) { append(contentsOf: $0) }
    }
}
