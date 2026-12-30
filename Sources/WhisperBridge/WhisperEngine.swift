import Foundation
import whisper
import WhisperBridgeCore

struct TranscriptionResult: Sendable, Equatable {
    let text: String
    let detectedLanguage: String?
    let segments: [TranscriptSegment]
}

final class TranscriptionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class CallbackBox: @unchecked Sendable {
    let cancellation: TranscriptionCancellation
    let progress: @Sendable (Int) -> Void

    init(cancellation: TranscriptionCancellation, progress: @escaping @Sendable (Int) -> Void) {
        self.cancellation = cancellation
        self.progress = progress
    }
}

actor WhisperEngine {
    func transcribe(
        samples: [Float],
        modelURL: URL,
        language: LanguageOption,
        timestampGranularity: TimestampGranularity = .segment,
        decodingOptions: WhisperDecodingOptions = DecodingPreset.balanced.options,
        timeOffset: Double = 0,
        cancellation: TranscriptionCancellation,
        progress: @escaping @Sendable (Int) -> Void
    ) throws -> TranscriptionResult {
        var contextParameters = whisper_context_default_params()
        contextParameters.use_gpu = true
        contextParameters.flash_attn = true
        guard let context = whisper_init_from_file_with_params(modelURL.path, contextParameters) else {
            throw AppFailure.modelInvalid
        }
        defer { whisper_free(context) }

        let box = CallbackBox(cancellation: cancellation, progress: progress)
        let pointer = Unmanaged.passUnretained(box).toOpaque()
        let options = try decodingOptions.validated()
        let sampling = options.strategy == .beam ? WHISPER_SAMPLING_BEAM_SEARCH : WHISPER_SAMPLING_GREEDY
        var parameters = whisper_full_default_params(sampling)
        parameters.n_threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))
        parameters.translate = false
        parameters.no_context = true
        parameters.no_timestamps = timestampGranularity == .none
        parameters.token_timestamps = timestampGranularity == .word
        parameters.single_segment = false
        parameters.print_special = false
        parameters.print_progress = false
        parameters.print_realtime = false
        parameters.print_timestamps = false
        parameters.suppress_blank = true
        parameters.suppress_nst = true
        parameters.temperature = options.temperature
        parameters.temperature_inc = options.temperatureIncrement
        parameters.no_speech_thold = options.noSpeechThreshold
        parameters.logprob_thold = options.logProbabilityThreshold
        parameters.greedy.best_of = Int32(options.greedyBestOf)
        parameters.beam_search.beam_size = Int32(options.beamSize)
        parameters.beam_search.patience = options.patience
        // `detect_language` is a detection-only mode in whisper.cpp and returns before
        // decoding segments. Automatic transcription uses the special `auto` language
        // value with detection-only mode disabled.
        parameters.detect_language = false
        parameters.progress_callback = { _, _, value, userData in
            guard let userData else { return }
            Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue().progress(Int(value))
        }
        parameters.progress_callback_user_data = pointer
        parameters.abort_callback = { userData in
            guard let userData else { return false }
            return Unmanaged<CallbackBox>.fromOpaque(userData).takeUnretainedValue().cancellation.isCancelled
        }
        parameters.abort_callback_user_data = pointer

        var segments = try decodeSegments(
            context: context, samples: samples, languageCode: language.rawValue,
            timestampGranularity: timestampGranularity, timeOffset: timeOffset,
            cancellation: cancellation, parameters: parameters,
            initialPrompt: options.initialPrompt, reportsProgress: true
        )
        let languageID = whisper_full_lang_id(context)
        let detected = languageID >= 0 ? String(cString: whisper_lang_str_full(languageID)) : nil

        // Decoder loops are rare. Retry only the affected short windows, with
        // stronger candidate search and no context prompt, rather than paying for
        // a second full-file decode on ordinary recordings.
        let repeatedRuns = TranscriptQualityFilter.repeatedSubstantiveRuns(in: segments)
        for run in repeatedRuns.reversed().prefix(2) {
            guard let first = segments[run.lowerBound..<run.upperBound].first,
                  let last = segments[run.lowerBound..<run.upperBound].last else { continue }
            let localStart = max(0, first.start - timeOffset - 0.75)
            let localEnd = min(Double(samples.count) / AudioDecoder.targetSampleRate, last.end - timeOffset + 0.75)
            guard localEnd > localStart, localEnd - localStart <= 32 else { continue }
            let lower = max(0, min(samples.count, Int(localStart * AudioDecoder.targetSampleRate)))
            let upper = max(lower, min(samples.count, Int(localEnd * AudioDecoder.targetSampleRate)))
            guard upper > lower else { continue }

            var retryParameters = parameters
            retryParameters.temperature = 0
            retryParameters.temperature_inc = 0
            retryParameters.greedy.best_of = max(5, Int32(options.greedyBestOf + 2))
            retryParameters.beam_search.beam_size = max(6, Int32(options.beamSize + 2))
            do {
                let retryOffset = timeOffset + Double(lower) / AudioDecoder.targetSampleRate
                let retried = try decodeSegments(
                    context: context, samples: Array(samples[lower..<upper]),
                    languageCode: language.rawValue, timestampGranularity: timestampGranularity,
                    timeOffset: retryOffset, cancellation: cancellation,
                    parameters: retryParameters, initialPrompt: nil, reportsProgress: false
                ).filter { $0.end > first.start && $0.start < last.end }
                let remainingRepeats = TranscriptQualityFilter.repeatedSubstantiveRuns(in: retried)
                    .reduce(0) { $0 + $1.count }
                guard !retried.isEmpty, remainingRepeats < run.count else { continue }
                segments.replaceSubrange(run, with: retried)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Retain the first decode and mark it for review below.
            }
        }
        segments = TranscriptQualityFilter.markingPathologicalRepetitions(from: segments)
        let text = segments.map(\.rawText).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AppFailure.noSpeech }
        return TranscriptionResult(text: text, detectedLanguage: detected, segments: segments)
    }

    private func decodeSegments(
        context: OpaquePointer,
        samples: [Float],
        languageCode: String,
        timestampGranularity: TimestampGranularity,
        timeOffset: Double,
        cancellation: TranscriptionCancellation,
        parameters: whisper_full_params,
        initialPrompt: String?,
        reportsProgress: Bool
    ) throws -> [TranscriptSegment] {
        var runParameters = parameters
        if !reportsProgress { runParameters.progress_callback = nil }
        let run: (UnsafePointer<CChar>?) -> Int32 = { promptPointer in
            languageCode.withCString { languagePointer in
                runParameters.language = languagePointer
                runParameters.initial_prompt = promptPointer
                return samples.withUnsafeBufferPointer { buffer in
                    whisper_full(context, runParameters, buffer.baseAddress, Int32(buffer.count))
                }
            }
        }
        let resultCode = if let initialPrompt, !initialPrompt.isEmpty {
            initialPrompt.withCString { run($0) }
        } else {
            run(nil)
        }
        if cancellation.isCancelled { throw CancellationError() }
        guard resultCode == 0 else { throw AppFailure.transcriptionFailed }

        var segments: [TranscriptSegment] = []
        for index in 0..<whisper_full_n_segments(context) {
            let part = String(cString: whisper_full_get_segment_text(context, index))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty else { continue }
            let start = timeOffset + Double(whisper_full_get_segment_t0(context, index)) / 100
            let end = timeOffset + Double(whisper_full_get_segment_t1(context, index)) / 100
            var words: [TranscriptWord] = []
            if timestampGranularity == .word {
                for tokenIndex in 0..<whisper_full_n_tokens(context, index) {
                    let token = String(cString: whisper_full_get_token_text(context, index, tokenIndex))
                    let data = whisper_full_get_token_data(context, index, tokenIndex)
                    guard !token.isEmpty, data.t1 > data.t0 else { continue }
                    words.append(TranscriptWord(
                        start: timeOffset + Double(data.t0) / 100,
                        end: timeOffset + Double(data.t1) / 100,
                        rawText: token,
                        isFiller: FillerWordCleaner.isFiller(token)
                    ))
                }
            }
            segments.append(TranscriptSegment(start: start, end: max(start, end), rawText: part, words: words))
        }
        return segments
    }
}
