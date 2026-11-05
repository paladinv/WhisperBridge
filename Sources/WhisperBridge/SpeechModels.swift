import Foundation

enum SpeechEngineID: String, Codable, Sendable {
    case whisperCpp, moonshine, parakeet, moss, cohere, granite, nemotron, canaryQwen
}

enum SpeechOutputStyle: String, Codable, Sendable { case plain, speakerTimestamped }

struct SpeechModelFile: Codable, Hashable, Sendable {
    let path: String
    let sourcePath: String?
    let sizeBytes: Int64
    let sha256: String

    init(path: String, sourcePath: String? = nil, sizeBytes: Int64, sha256: String) {
        self.path = path
        self.sourcePath = sourcePath
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }

    var downloadPath: String { sourcePath ?? path }
}

struct SpeechModelDescriptor: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let displayName: String
    let engine: SpeechEngineID
    let repository: String
    let revision: String
    let license: String
    let attribution: String
    let languages: [String]
    let automaticLanguageDetection: Bool
    let outputStyle: SpeechOutputStyle
    let estimatedPeakMemoryBytes: Int64
    let minimumMacOS: String
    let available: Bool
    let unavailableReason: String?
    let files: [SpeechModelFile]
    let entryFile: String?
    var minimumMemoryBytes: Int64? = nil
    var maximumDurationSeconds: Double? = nil

    var shortName: String { displayName.components(separatedBy: " · ").first ?? displayName }
    var downloadBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }
    var formattedDownloadSize: String { ByteCountFormatter.string(fromByteCount: downloadBytes, countStyle: .file) }
    var formattedMemory: String { ByteCountFormatter.string(fromByteCount: estimatedPeakMemoryBytes, countStyle: .memory) }
    var isWhisper: Bool { engine == .whisperCpp }
    var supportsWordTimestamps: Bool { isWhisper || engine == .nemotron }
    var supportsAdvancedDecoding: Bool { isWhisper }

    func supports(language: String) -> Bool {
        language == "auto" ? automaticLanguageDetection || languages.count == 1 : languages.contains(language)
    }
}

enum ModelCatalog {
    static let defaultModelID = "whisper-base-multilingual"
    static let models: [SpeechModelDescriptor] = {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Resources/model-catalog.json")
        let candidates = [Bundle.main.url(forResource: "model-catalog", withExtension: "json"), sourceURL].compactMap { $0 }
        for url in candidates {
            if let data = try? Data(contentsOf: url), let values = try? JSONDecoder().decode([SpeechModelDescriptor].self, from: data), !values.isEmpty { return values }
        }
        assertionFailure("The bundled speech model catalog is missing or invalid.")
        return []
    }()
    static var availableModels: [SpeechModelDescriptor] { models.filter(\.available) }
    static var curatedModels: [SpeechModelDescriptor] {
        let ids = [defaultModelID, "moonshine-tiny-english", "parakeet-tdt-0.6b-v3-mlx-8bit", "cohere-transcribe-2b-mlx-4bit", "granite-4.0-1b-speech-mlx-5bit", "nemotron-3.5-transcribe-iq4-nl", "moss-transcribe-diarize-0.9b-mlx-5bit", "canary-qwen-2.5b"]
        return ids.compactMap { model(id: $0) }
    }
    static var advancedWhisperModels: [SpeechModelDescriptor] { models.filter { $0.isWhisper && $0.id != defaultModelID } }
    static func model(id: String) -> SpeechModelDescriptor? { models.first { $0.id == id } }

    static let diarizationModel: SpeechModelDescriptor = {
        let sourceURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Resources/diarization-model.json")
        let candidates = [Bundle.main.url(forResource: "diarization-model", withExtension: "json"), sourceURL].compactMap { $0 }
        for url in candidates {
            if let data = try? Data(contentsOf: url), let value = try? JSONDecoder().decode(SpeechModelDescriptor.self, from: data) { return value }
        }
        fatalError("The bundled diarization model manifest is missing or invalid.")
    }()
}

enum ModelInstallationState: Equatable, Sendable {
    case checking, notInstalled, installed
    case downloading(Double)
    case unavailable(String)
    case failed(String)
}
