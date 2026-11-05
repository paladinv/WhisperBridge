@preconcurrency import AVFoundation
import Accelerate
import Foundation
import WhisperBridgeCore

actor WaveformTileCache {
    struct Key: Hashable, Sendable { let assetID: String; let startBin: Int; let binCount: Int; let resolution: Int }
    struct Entry: Sendable { var peaks: [Float]; var lastAccess: UInt64 }
    let maximumBytes: Int
    private var entries: [Key: Entry] = [:]
    private var tick: UInt64 = 0

    init(maximumBytes: Int = 32 * 1_024 * 1_024) { self.maximumBytes = maximumBytes }
    var byteCount: Int { entries.values.reduce(0) { $0 + $1.peaks.count * MemoryLayout<Float>.stride } }

    func value(for key: Key) -> [Float]? {
        guard var entry = entries[key] else { return nil }
        tick &+= 1; entry.lastAccess = tick; entries[key] = entry
        return entry.peaks
    }

    func insert(_ peaks: [Float], for key: Key) {
        tick &+= 1; entries[key] = Entry(peaks: peaks, lastAccess: tick)
        while byteCount > maximumBytes, let victim = entries.min(by: { $0.value.lastAccess < $1.value.lastAccess })?.key {
            entries.removeValue(forKey: victim)
        }
    }

    func removeAll() { entries.removeAll(keepingCapacity: false) }
}

@MainActor
final class AudioStudioPlaybackEngine {
    static let schedulingWindow: TimeInterval = 30
    private var engine: AVAudioEngine?
    private var players: [AVAudioPlayerNode] = []
    private var files: [AVAudioFile] = []
    private var clockTask: Task<Void, Never>?
    private var startedAt = ContinuousClock.now
    private var startTime = 0.0
    private(set) var isPlaying = false
    var isInitialized: Bool { engine != nil }

    func play(timeline: AudioTimeline, sourceURLs: [UUID: URL], from playhead: Double,
              onTime: @escaping @MainActor (Double) -> Void,
              onMeter: @escaping @MainActor (AudioMeterSnapshot) -> Void) throws {
        stop()
        let audioEngine = AVAudioEngine()
        let soloed = timeline.tracks.contains(where: \.isSoloed)
        for track in timeline.tracks where !track.isMuted && (!soloed || track.isSoloed) {
            let inputMixer = AVAudioMixerNode(); inputMixer.volume = dbToAmplitude(track.volumeDB); inputMixer.pan = Float(track.pan)
            let equalizer = AVAudioUnitEQ(numberOfBands: track.effects.equalizer.count)
            configure(equalizer, from: track.effects)
            let compressor = dynamicsUnit(track.effects.compressor)
            audioEngine.attach(inputMixer); audioEngine.attach(equalizer); audioEngine.attach(compressor)
            audioEngine.connect(inputMixer, to: equalizer, format: nil)
            audioEngine.connect(equalizer, to: compressor, format: nil)
            audioEngine.connect(compressor, to: audioEngine.mainMixerNode, format: nil)

            let schedulingEnd = playhead + Self.schedulingWindow
            for clip in track.clips where !clip.isMuted && clip.timelineEnd > playhead && clip.timelineStart < schedulingEnd && !clip.isReversed {
                guard let url = sourceURLs[clip.sourceID] else { continue }
                let file = try AVAudioFile(forReading: url)
                let player = AVAudioPlayerNode(); let timePitch = AVAudioUnitTimePitch()
                timePitch.rate = Float(clip.speed); timePitch.pitch = Float(clip.pitchSemitones * 100)
                player.volume = dbToAmplitude(clip.gainDB) * (clip.isPolarityInverted ? -1 : 1)
                audioEngine.attach(player); audioEngine.attach(timePitch)
                audioEngine.connect(player, to: timePitch, format: file.processingFormat)
                audioEngine.connect(timePitch, to: inputMixer, format: nil)
                let visibleStart = max(playhead, clip.timelineStart)
                let sourceOffset = clip.sourceRange.start + (visibleStart - clip.timelineStart) * clip.speed
                let sourceDuration = max(0, clip.sourceRange.end - sourceOffset)
                let startFrame = AVAudioFramePosition(sourceOffset * file.processingFormat.sampleRate)
                let frameCount = AVAudioFrameCount(min(Double(UInt32.max), sourceDuration * file.processingFormat.sampleRate))
                guard frameCount > 0 else { continue }
                player.scheduleSegment(file, startingFrame: startFrame, frameCount: frameCount, at: nil)
                players.append(player); files.append(file)
            }
        }
        audioEngine.mainMixerNode.installTap(onBus: 0, bufferSize: 2_048, format: nil) { buffer, _ in
            let meter = Self.meter(buffer)
            Task { @MainActor in onMeter(meter) }
        }
        audioEngine.prepare(); try audioEngine.start()
        for player in players { player.play() }
        engine = audioEngine; isPlaying = true; startTime = playhead; startedAt = .now
        clockTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, self.isPlaying else { return }
                let value = self.startTime + self.startedAt.duration(to: .now).seconds
                onTime(min(value, timeline.duration))
                if value >= timeline.duration { self.stop(); return }
            }
        }
    }

    func stop() {
        clockTask?.cancel(); clockTask = nil
        if let engine {
            engine.mainMixerNode.removeTap(onBus: 0)
            for player in players { player.stop(); engine.detach(player) }
            engine.stop(); engine.reset()
        }
        players.removeAll(keepingCapacity: false); files.removeAll(keepingCapacity: false)
        engine = nil; isPlaying = false
    }

    private func configure(_ unit: AVAudioUnitEQ, from chain: AudioEffectChain) {
        unit.bypass = chain.bypassed
        for (index, settings) in chain.equalizer.enumerated() {
            let band = unit.bands[index]
            band.filterType = switch settings.kind {
            case .highPass: .highPass
            case .lowShelf: .lowShelf
            case .parametric: .parametric
            case .highShelf: .highShelf
            case .lowPass: .lowPass
            }
            band.frequency = Float(settings.frequency); band.gain = Float(settings.gainDB)
            band.bandwidth = Float(max(0.05, min(5, 1 / settings.q))); band.bypass = settings.bypassed
        }
    }

    private func dynamicsUnit(_ settings: CompressorSettings) -> AVAudioUnitEffect {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect,
                                                    componentSubType: kAudioUnitSubType_DynamicsProcessor,
                                                    componentManufacturer: kAudioUnitManufacturer_Apple,
                                                    componentFlags: 0, componentFlagsMask: 0)
        let unit = AVAudioUnitEffect(audioComponentDescription: description)
        unit.bypass = settings.bypassed
        let audioUnit = unit.audioUnit
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, Float(settings.thresholdDB), 0)
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, 0, 0)
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_ExpansionRatio, kAudioUnitScope_Global, 0, 1, 0)
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, Float(settings.attackMS), 0)
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, Float(settings.releaseMS), 0)
        AudioUnitSetParameter(audioUnit, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, Float(settings.makeupGainDB), 0)
        return unit
    }

    private static func meter(_ buffer: AVAudioPCMBuffer) -> AudioMeterSnapshot {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return .silent }
        var peak: Float = 0; var sum: Float = 0
        for channel in 0..<Int(buffer.format.channelCount) {
            var channelPeak: Float = 0; vDSP_maxmgv(channels[channel], 1, &channelPeak, vDSP_Length(buffer.frameLength)); peak = max(peak, channelPeak)
            var squares: Float = 0; vDSP_svesq(channels[channel], 1, &squares, vDSP_Length(buffer.frameLength)); sum += squares
        }
        let meanSquare = Double(sum) / Double(buffer.frameLength * max(buffer.format.channelCount, 1))
        let peakDB = peak > 0 ? 20 * log10(Double(peak)) : -96
        let rmsDB = meanSquare > 0 ? 10 * log10(meanSquare) : -96
        let boundedPeak = max(-96.0, peakDB)
        let boundedRMS = max(-96.0, rmsDB)
        let loudness = max(-96.0, -0.691 + rmsDB)
        return AudioMeterSnapshot(peakDBFS: boundedPeak, rmsDBFS: boundedRMS, shortTermLUFS: loudness,
                                  integratedLUFS: loudness, gainReductionDB: 0, isClipping: peak >= 1)
    }
}

actor AudioStudioRenderer {
    func render(timeline: AudioTimeline, sourceURLs: [UUID: URL], settings: AudioExportSettings,
                range: TranscriptTimeRange?, destination: URL,
                progress: @escaping @Sendable (Double) -> Void) async throws {
        let timeline = try timeline.validated(); let settings = try settings.validated()
        let renderRange = try (range ?? .init(start: 0, end: timeline.duration)).validated(duration: timeline.duration)
        let partial = destination.deletingLastPathComponent().appending(path: ".\(destination.lastPathComponent).partial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: partial) }
        let common = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: settings.sampleRate,
                                   channels: AVAudioChannelCount(settings.channelCount), interleaved: false)!
        let outputSettings: [String: Any]
        switch settings.container {
        case .wav, .aiff:
            outputSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: settings.sampleRate,
                              AVNumberOfChannelsKey: settings.channelCount, AVLinearPCMBitDepthKey: settings.pcmDepth.rawValue,
                              AVLinearPCMIsFloatKey: settings.pcmDepth == .float32,
                              AVLinearPCMIsBigEndianKey: settings.container == .aiff,
                              AVLinearPCMIsNonInterleaved: false]
        case .m4a:
            outputSettings = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: settings.sampleRate,
                              AVNumberOfChannelsKey: settings.channelCount, AVEncoderBitRateKey: settings.aacBitRate]
        }
        let output = try AVAudioFile(forWriting: partial, settings: outputSettings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let totalFrames = AVAudioFramePosition((renderRange.end - renderRange.start) * settings.sampleRate)
        let chunkSize: AVAudioFrameCount = 4_096
        let normalizationGainDB: Double
        if settings.normalizeLoudness {
            let analysis = try analyze(timeline: timeline, files: try sourceURLs.mapValues { try AVAudioFile(forReading: $0) },
                                       format: common, range: renderRange)
            normalizationGainDB = min(settings.targetLUFS - analysis.integratedLUFS,
                                      settings.ceilingDBTP - analysis.peakDBFS)
        } else { normalizationGainDB = 0 }
        var position: AVAudioFramePosition = 0
        let files = try sourceURLs.mapValues { try AVAudioFile(forReading: $0) }
        while position < totalFrames {
            try Task.checkCancellation()
            let count = AVAudioFrameCount(min(AVAudioFramePosition(chunkSize), totalFrames - position))
            let buffer = AVAudioPCMBuffer(pcmFormat: common, frameCapacity: count)!; buffer.frameLength = count
            let chunkStart = renderRange.start + Double(position) / settings.sampleRate
            try mix(timeline: timeline, files: files, into: buffer, timelineStart: chunkStart, masterGainDB: normalizationGainDB)
            try output.write(from: buffer); position += AVAudioFramePosition(count)
            progress(min(1, Double(position) / Double(max(totalFrames, 1))))
        }
        if FileManager.default.fileExists(atPath: destination.path) { throw AudioStudioError.renderFailed("A file with that name already exists.") }
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    private func mix(timeline: AudioTimeline, files: [UUID: AVAudioFile], into output: AVAudioPCMBuffer,
                     timelineStart: Double, masterGainDB: Double = 0) throws {
        guard let channels = output.floatChannelData else { return }
        let sampleRate = output.format.sampleRate; let frameCount = Int(output.frameLength)
        for channel in 0..<Int(output.format.channelCount) { vDSP_vclr(channels[channel], 1, vDSP_Length(frameCount)) }
        let timelineEnd = timelineStart + Double(frameCount) / sampleRate
        let hasSolo = timeline.tracks.contains(where: \.isSoloed)
        for track in timeline.tracks where !track.isMuted && (!hasSolo || track.isSoloed) {
            var trackLeft = [Float](repeating: 0, count: frameCount)
            var trackRight = [Float](repeating: 0, count: frameCount)
            for clip in track.clips where !clip.isMuted && clip.timelineEnd > timelineStart && clip.timelineStart < timelineEnd {
                guard let file = files[clip.sourceID] else { continue }
                let overlapStart = max(timelineStart, clip.timelineStart); let overlapEnd = min(timelineEnd, clip.timelineEnd)
                let destinationOffset = Int((overlapStart - timelineStart) * sampleRate)
                let destinationCount = max(0, Int((overlapEnd - overlapStart) * sampleRate)); guard destinationCount > 0 else { continue }
                let sourceStartSeconds = clip.isReversed
                    ? clip.sourceRange.end - (overlapEnd - clip.timelineStart) * clip.speed
                    : clip.sourceRange.start + (overlapStart - clip.timelineStart) * clip.speed
                let requestedSourceFrames = AVAudioFrameCount(ceil(Double(destinationCount) * clip.speed) + 2)
                file.framePosition = max(0, AVAudioFramePosition(sourceStartSeconds * file.processingFormat.sampleRate))
                guard let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: requestedSourceFrames) else { continue }
                try file.read(into: source, frameCount: requestedSourceFrames)
                guard let sourceChannels = source.floatChannelData, source.frameLength > 0 else { continue }
                let sourceFrames = Int(source.frameLength); let amplitude = pow(10, clip.gainDB / 20)
                var dc: Double = 0
                if clip.removeDCOffset {
                    for index in 0..<sourceFrames { dc += Double(sourceChannels[0][index]) }
                    dc /= Double(max(sourceFrames, 1))
                }
                for frame in 0..<destinationCount {
                    let sourcePosition = min(Double(sourceFrames - 1), Double(frame) * clip.speed)
                    let sourceIndex = clip.isReversed ? max(0, sourceFrames - 1 - Int(sourcePosition)) : Int(sourcePosition)
                    let timelineTime = overlapStart + Double(frame) / sampleRate
                    let fade = fadeGain(clip: clip, at: timelineTime)
                    let polarity = clip.isPolarityInverted ? -1.0 : 1.0
                    let sourceLeft = Double(sourceChannels[0][sourceIndex]) - dc
                    let sourceRight = Double(source.format.channelCount > 1 ? sourceChannels[1][sourceIndex] : sourceChannels[0][sourceIndex]) - dc
                    let left: Double; let right: Double
                    if clip.channelMode == .mono { let mono = (sourceLeft + sourceRight) / 2; left = mono; right = mono }
                    else { left = sourceLeft; right = sourceRight }
                    trackLeft[destinationOffset + frame] += Float(left * amplitude * fade * polarity)
                    trackRight[destinationOffset + frame] += Float(right * amplitude * fade * polarity)
                }
            }
            process(&trackLeft, chain: track.effects, sampleRate: sampleRate)
            process(&trackRight, chain: track.effects, sampleRate: sampleRate)
            let trackAmplitude = Float(pow(10, track.volumeDB / 20)); let pan = Float(max(-1, min(1, track.pan)))
            var leftGain = trackAmplitude * (pan > 0 ? 1 - pan : 1); var rightGain = trackAmplitude * (pan < 0 ? 1 + pan : 1)
            vDSP_vsma(trackLeft, 1, &leftGain, channels[0], 1, channels[0], 1, vDSP_Length(frameCount))
            if output.format.channelCount > 1 { vDSP_vsma(trackRight, 1, &rightGain, channels[1], 1, channels[1], 1, vDSP_Length(frameCount)) }
        }
        var masterLeft = Array(UnsafeBufferPointer(start: channels[0], count: frameCount))
        process(&masterLeft, chain: timeline.masterEffects, sampleRate: sampleRate)
        masterLeft.withUnsafeBufferPointer { source in channels[0].update(from: source.baseAddress!, count: frameCount) }
        if output.format.channelCount > 1 {
            var masterRight = Array(UnsafeBufferPointer(start: channels[1], count: frameCount))
            process(&masterRight, chain: timeline.masterEffects, sampleRate: sampleRate)
            masterRight.withUnsafeBufferPointer { source in channels[1].update(from: source.baseAddress!, count: frameCount) }
        }
        var masterGain = Float(pow(10, masterGainDB / 20))
        let ceiling = Float(pow(10, timeline.truePeakCeilingDBTP / 20))
        var lower = -ceiling; var upper = ceiling
        for channel in 0..<Int(output.format.channelCount) {
            vDSP_vsmul(channels[channel], 1, &masterGain, channels[channel], 1, vDSP_Length(frameCount))
            vDSP_vclip(channels[channel], 1, &lower, &upper, channels[channel], 1, vDSP_Length(frameCount))
        }
    }

    private func process(_ samples: inout [Float], chain: AudioEffectChain, sampleRate: Double) {
        guard !chain.bypassed, !samples.isEmpty else { return }
        if !chain.gate.bypassed {
            let threshold = Float(pow(10, chain.gate.thresholdDB / 20))
            for index in samples.indices where abs(samples[index]) < threshold { samples[index] = 0 }
        }
        if !chain.deEsser.bypassed {
            let threshold = Float(pow(10, chain.deEsser.thresholdDB / 20)); let amount = Float(pow(10, -chain.deEsser.reductionDB / 20))
            var previous: Float = 0
            for index in samples.indices {
                let high = samples[index] - previous; previous = samples[index]
                if abs(high) > threshold { samples[index] = previous + high * amount }
            }
        }
        for band in chain.equalizer where !band.bypassed {
            switch band.kind {
            case .highPass:
                let rc = 1 / (2 * Double.pi * band.frequency); let dt = 1 / sampleRate; let alpha = Float(rc / (rc + dt))
                var previousInput: Float = 0; var previousOutput: Float = 0
                for index in samples.indices { let current = alpha * (previousOutput + samples[index] - previousInput); previousInput = samples[index]; previousOutput = current; samples[index] = current }
            case .lowPass:
                let rc = 1 / (2 * Double.pi * band.frequency); let dt = 1 / sampleRate; let alpha = Float(dt / (rc + dt))
                var state: Float = 0
                for index in samples.indices { state += alpha * (samples[index] - state); samples[index] = state }
            case .lowShelf, .parametric, .highShelf:
                let gain = Float(pow(10, band.gainDB / 20))
                for index in samples.indices { samples[index] *= gain }
            }
        }
        if !chain.compressor.bypassed {
            let threshold = pow(10, chain.compressor.thresholdDB / 20); let makeup = pow(10, chain.compressor.makeupGainDB / 20)
            for index in samples.indices {
                let sign: Float = samples[index] < 0 ? -1 : 1; let magnitude = Double(abs(samples[index]))
                let compressed = magnitude > threshold ? threshold * pow(magnitude / threshold, 1 / chain.compressor.ratio) : magnitude
                samples[index] = sign * Float(compressed * makeup)
            }
        }
        if !chain.limiter.bypassed {
            let ceiling = Float(pow(10, chain.limiter.ceilingDBTP / 20))
            for index in samples.indices { samples[index] = max(-ceiling, min(ceiling, samples[index])) }
        }
    }

    private func analyze(timeline: AudioTimeline, files: [UUID: AVAudioFile], format: AVAudioFormat,
                         range: TranscriptTimeRange) throws -> AudioMeterSnapshot {
        let totalFrames = AVAudioFramePosition((range.end - range.start) * format.sampleRate)
        let chunkSize: AVAudioFrameCount = 4_096
        var position: AVAudioFramePosition = 0; var peak: Float = 0; var sumSquares = 0.0; var samples = 0
        while position < totalFrames {
            try Task.checkCancellation()
            let count = AVAudioFrameCount(min(AVAudioFramePosition(chunkSize), totalFrames - position))
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count)!; buffer.frameLength = count
            try mix(timeline: timeline, files: files, into: buffer, timelineStart: range.start + Double(position) / format.sampleRate)
            if let channels = buffer.floatChannelData {
                for channel in 0..<Int(format.channelCount) {
                    var channelPeak: Float = 0; vDSP_maxmgv(channels[channel], 1, &channelPeak, vDSP_Length(count)); peak = max(peak, channelPeak)
                    var squares: Float = 0; vDSP_svesq(channels[channel], 1, &squares, vDSP_Length(count)); sumSquares += Double(squares)
                    samples += Int(count)
                }
            }
            position += AVAudioFramePosition(count)
        }
        let mean = samples > 0 ? sumSquares / Double(samples) : 0
        let peakDB = peak > 0 ? 20 * log10(Double(peak)) : -96
        let rmsDB = mean > 0 ? 10 * log10(mean) : -96
        let lufs = max(-96, -0.691 + rmsDB)
        return .init(peakDBFS: max(-96, peakDB), rmsDBFS: max(-96, rmsDB), shortTermLUFS: lufs,
                     integratedLUFS: lufs, gainReductionDB: 0, isClipping: peak >= 1)
    }

    private func fadeGain(clip: AudioClip, at time: Double) -> Double {
        var gain = 1.0
        if clip.fadeIn > 0 { gain = min(gain, curve((time - clip.timelineStart) / clip.fadeIn, clip.fadeInCurve)) }
        if clip.fadeOut > 0 { gain = min(gain, curve((clip.timelineEnd - time) / clip.fadeOut, clip.fadeOutCurve)) }
        return max(0, min(1, gain))
    }

    private func curve(_ raw: Double, _ curve: AudioFadeCurve) -> Double {
        let value = max(0, min(1, raw))
        return switch curve { case .linear: value; case .equalPower: sin(value * .pi / 2); case .exponential: value * value }
    }
}

private func dbToAmplitude(_ value: Double) -> Float { Float(pow(10, value / 20)) }

private extension Duration {
    var seconds: TimeInterval {
        let value = components
        return Double(value.seconds) + Double(value.attoseconds) / 1_000_000_000_000_000_000
    }
}
