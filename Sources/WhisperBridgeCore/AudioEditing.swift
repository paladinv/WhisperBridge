import Foundation

public enum AudioStudioError: LocalizedError, Equatable, Sendable {
    case invalidTimeline(String)
    case missingSource(UUID)
    case missingTrack(UUID)
    case missingClip(UUID)
    case renderFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidTimeline(let detail): "The audio timeline is invalid. \(detail)"
        case .missingSource: "An audio clip refers to media that is no longer available."
        case .missingTrack: "The selected audio track is no longer available."
        case .missingClip: "The selected audio clip is no longer available."
        case .renderFailed(let detail): "The audio could not be rendered. \(detail)"
        }
    }
}

public enum AudioAnchorState: String, Codable, CaseIterable, Sendable { case fresh, stale }
public enum AudioFadeCurve: String, Codable, CaseIterable, Sendable { case linear, equalPower, exponential }
public enum AudioChannelMode: String, Codable, CaseIterable, Sendable { case source, mono, stereo }

public struct TranscriptAudioAnchor: Codable, Equatable, Sendable {
    public var trackID: UUID
    public var clipID: UUID
    public var sourceRange: TranscriptTimeRange
    public var timelineRange: TranscriptTimeRange
    public var state: AudioAnchorState

    public init(trackID: UUID, clipID: UUID, sourceRange: TranscriptTimeRange,
                timelineRange: TranscriptTimeRange, state: AudioAnchorState = .fresh) {
        self.trackID = trackID; self.clipID = clipID; self.sourceRange = sourceRange
        self.timelineRange = timelineRange; self.state = state
    }
}

public struct AudioSource: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var assetID: String?
    public var displayName: String
    public var duration: Double
    public var sampleRate: Double
    public var channelCount: Int

    public init(id: UUID = UUID(), assetID: String? = nil, displayName: String, duration: Double,
                sampleRate: Double = 48_000, channelCount: Int = 2) {
        self.id = id; self.assetID = assetID; self.displayName = displayName; self.duration = duration
        self.sampleRate = sampleRate; self.channelCount = channelCount
    }

    public func validated() throws -> Self {
        guard !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              displayName.utf8.count <= 512, duration.isFinite, duration > 0, duration <= AudioTimeline.maximumDuration,
              sampleRate.isFinite, (8_000...384_000).contains(sampleRate), (1...32).contains(channelCount) else {
            throw AudioStudioError.invalidTimeline("A source has unsupported metadata.")
        }
        return self
    }
}

public struct AudioEQBand: Codable, Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case highPass, lowShelf, parametric, highShelf, lowPass }
    public var id: UUID
    public var kind: Kind
    public var frequency: Double
    public var gainDB: Double
    public var q: Double
    public var bypassed: Bool

    public init(id: UUID = UUID(), kind: Kind = .parametric, frequency: Double = 1_000,
                gainDB: Double = 0, q: Double = 1, bypassed: Bool = false) {
        self.id = id; self.kind = kind; self.frequency = frequency; self.gainDB = gainDB; self.q = q; self.bypassed = bypassed
    }

    public func validated() throws -> Self {
        guard frequency.isFinite, (20...20_000).contains(frequency), gainDB.isFinite,
              (-24...24).contains(gainDB), q.isFinite, (0.1...20).contains(q) else {
            throw AudioStudioError.invalidTimeline("An equalizer band is outside its supported range.")
        }
        return self
    }
}

public struct NoiseGateSettings: Codable, Equatable, Sendable {
    public var bypassed = true
    public var thresholdDB = -48.0
    public var attackMS = 5.0
    public var releaseMS = 120.0
    public init(bypassed: Bool = true, thresholdDB: Double = -48, attackMS: Double = 5, releaseMS: Double = 120) {
        self.bypassed = bypassed; self.thresholdDB = thresholdDB; self.attackMS = attackMS; self.releaseMS = releaseMS
    }
    public func validated() throws -> Self {
        guard thresholdDB.isFinite, (-80...0).contains(thresholdDB), attackMS.isFinite,
              (0.1...200).contains(attackMS), releaseMS.isFinite, (10...2_000).contains(releaseMS) else {
            throw AudioStudioError.invalidTimeline("Noise gate settings are outside their supported range.")
        }
        return self
    }
}

public struct DeEsserSettings: Codable, Equatable, Sendable {
    public var bypassed = true
    public var frequency = 6_000.0
    public var thresholdDB = -24.0
    public var reductionDB = 6.0
    public init(bypassed: Bool = true, frequency: Double = 6_000, thresholdDB: Double = -24, reductionDB: Double = 6) {
        self.bypassed = bypassed; self.frequency = frequency; self.thresholdDB = thresholdDB; self.reductionDB = reductionDB
    }
    public func validated() throws -> Self {
        guard frequency.isFinite, (2_000...12_000).contains(frequency), thresholdDB.isFinite,
              (-60...0).contains(thresholdDB), reductionDB.isFinite, (0...24).contains(reductionDB) else {
            throw AudioStudioError.invalidTimeline("De-esser settings are outside their supported range.")
        }
        return self
    }
}

public struct CompressorSettings: Codable, Equatable, Sendable {
    public var bypassed = true
    public var thresholdDB = -18.0
    public var ratio = 3.0
    public var attackMS = 10.0
    public var releaseMS = 120.0
    public var makeupGainDB = 0.0
    public init(bypassed: Bool = true, thresholdDB: Double = -18, ratio: Double = 3, attackMS: Double = 10,
                releaseMS: Double = 120, makeupGainDB: Double = 0) {
        self.bypassed = bypassed; self.thresholdDB = thresholdDB; self.ratio = ratio; self.attackMS = attackMS
        self.releaseMS = releaseMS; self.makeupGainDB = makeupGainDB
    }
    public func validated() throws -> Self {
        guard thresholdDB.isFinite, (-60...0).contains(thresholdDB), ratio.isFinite, (1...20).contains(ratio),
              attackMS.isFinite, (0.1...200).contains(attackMS), releaseMS.isFinite, (10...2_000).contains(releaseMS),
              makeupGainDB.isFinite, (0...24).contains(makeupGainDB) else {
            throw AudioStudioError.invalidTimeline("Compressor settings are outside their supported range.")
        }
        return self
    }
}

public struct LimiterSettings: Codable, Equatable, Sendable {
    public var bypassed = false
    public var ceilingDBTP = -1.0
    public var releaseMS = 80.0
    public init(bypassed: Bool = false, ceilingDBTP: Double = -1, releaseMS: Double = 80) {
        self.bypassed = bypassed; self.ceilingDBTP = ceilingDBTP; self.releaseMS = releaseMS
    }
    public func validated() throws -> Self {
        guard ceilingDBTP.isFinite, (-12...0).contains(ceilingDBTP), releaseMS.isFinite, (10...1_000).contains(releaseMS) else {
            throw AudioStudioError.invalidTimeline("Limiter settings are outside their supported range.")
        }
        return self
    }
}

public struct AudioEffectChain: Codable, Equatable, Sendable {
    public var bypassed = false
    public var gate = NoiseGateSettings()
    public var deEsser = DeEsserSettings()
    public var equalizer: [AudioEQBand] = [
        .init(kind: .highPass, frequency: 80), .init(kind: .parametric, frequency: 250),
        .init(kind: .parametric, frequency: 2_500), .init(kind: .highShelf, frequency: 8_000),
    ]
    public var compressor = CompressorSettings()
    public var limiter = LimiterSettings(bypassed: true)

    public init(bypassed: Bool = false, gate: NoiseGateSettings = .init(), deEsser: DeEsserSettings = .init(),
                equalizer: [AudioEQBand]? = nil, compressor: CompressorSettings = .init(),
                limiter: LimiterSettings = .init(bypassed: true)) {
        self.bypassed = bypassed; self.gate = gate; self.deEsser = deEsser
        if let equalizer { self.equalizer = equalizer }
        self.compressor = compressor; self.limiter = limiter
    }

    public func validated() throws -> Self {
        guard equalizer.count <= 8 else { throw AudioStudioError.invalidTimeline("An effect chain has too many EQ bands.") }
        _ = try gate.validated(); _ = try deEsser.validated(); _ = try compressor.validated(); _ = try limiter.validated()
        for band in equalizer { _ = try band.validated() }
        return self
    }
}

public struct AudioClip: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var sourceID: UUID
    public var sourceRange: TranscriptTimeRange
    public var timelineStart: Double
    public var gainDB: Double
    public var fadeIn: Double
    public var fadeOut: Double
    public var fadeInCurve: AudioFadeCurve
    public var fadeOutCurve: AudioFadeCurve
    public var speed: Double
    public var pitchSemitones: Double
    public var isMuted: Bool
    public var isReversed: Bool
    public var isPolarityInverted: Bool
    public var removeDCOffset: Bool
    public var channelMode: AudioChannelMode

    public init(id: UUID = UUID(), sourceID: UUID, sourceRange: TranscriptTimeRange, timelineStart: Double = 0,
                gainDB: Double = 0, fadeIn: Double = 0, fadeOut: Double = 0,
                fadeInCurve: AudioFadeCurve = .equalPower, fadeOutCurve: AudioFadeCurve = .equalPower,
                speed: Double = 1, pitchSemitones: Double = 0, isMuted: Bool = false,
                isReversed: Bool = false, isPolarityInverted: Bool = false, removeDCOffset: Bool = false,
                channelMode: AudioChannelMode = .source) {
        self.id = id; self.sourceID = sourceID; self.sourceRange = sourceRange; self.timelineStart = timelineStart
        self.gainDB = gainDB; self.fadeIn = fadeIn; self.fadeOut = fadeOut
        self.fadeInCurve = fadeInCurve; self.fadeOutCurve = fadeOutCurve; self.speed = speed
        self.pitchSemitones = pitchSemitones; self.isMuted = isMuted; self.isReversed = isReversed
        self.isPolarityInverted = isPolarityInverted; self.removeDCOffset = removeDCOffset; self.channelMode = channelMode
    }

    public var duration: Double { (sourceRange.end - sourceRange.start) / speed }
    public var timelineEnd: Double { timelineStart + duration }

    public func validated(source: AudioSource) throws -> Self {
        _ = try sourceRange.validated(duration: source.duration)
        guard timelineStart.isFinite, timelineStart >= 0, timelineEnd <= AudioTimeline.maximumDuration + 0.001,
              speed.isFinite, (0.25...4).contains(speed), pitchSemitones.isFinite, (-24...24).contains(pitchSemitones),
              gainDB.isFinite, (-96...24).contains(gainDB), fadeIn.isFinite, fadeOut.isFinite,
              fadeIn >= 0, fadeOut >= 0, fadeIn + fadeOut <= duration + 0.001 else {
            throw AudioStudioError.invalidTimeline("A clip has invalid timing or transformation values.")
        }
        return self
    }
}

public struct AudioTrack: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var colorIndex: Int
    public var clips: [AudioClip]
    public var isMuted: Bool
    public var isSoloed: Bool
    public var isRecordArmed: Bool
    public var volumeDB: Double
    public var pan: Double
    public var effects: AudioEffectChain

    public init(id: UUID = UUID(), name: String, colorIndex: Int = 0, clips: [AudioClip] = [],
                isMuted: Bool = false, isSoloed: Bool = false, isRecordArmed: Bool = false,
                volumeDB: Double = 0, pan: Double = 0, effects: AudioEffectChain = .init()) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.clips = clips
        self.isMuted = isMuted; self.isSoloed = isSoloed; self.isRecordArmed = isRecordArmed
        self.volumeDB = volumeDB; self.pan = pan; self.effects = effects
    }
}

public struct AudioMarker: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var time: Double
    public var name: String
    public init(id: UUID = UUID(), time: Double, name: String) { self.id = id; self.time = time; self.name = name }
}

public struct AudioTimeline: Codable, Equatable, Sendable {
    public static let sampleRate = 48_000.0
    public static let maximumDuration = 7_200.0
    public var sources: [AudioSource]
    public var tracks: [AudioTrack]
    public var markers: [AudioMarker]
    public var loopRange: TranscriptTimeRange?
    public var masterEffects: AudioEffectChain
    public var loudnessTargetLUFS: Double
    public var truePeakCeilingDBTP: Double

    public init(sources: [AudioSource] = [], tracks: [AudioTrack] = [], markers: [AudioMarker] = [],
                loopRange: TranscriptTimeRange? = nil, masterEffects: AudioEffectChain = .init(),
                loudnessTargetLUFS: Double = -16, truePeakCeilingDBTP: Double = -1) {
        self.sources = sources; self.tracks = tracks; self.markers = markers; self.loopRange = loopRange
        self.masterEffects = masterEffects; self.loudnessTargetLUFS = loudnessTargetLUFS
        self.truePeakCeilingDBTP = truePeakCeilingDBTP
    }

    public var duration: Double { tracks.flatMap(\.clips).map(\.timelineEnd).max() ?? 0 }
    public var activeTracks: [AudioTrack] {
        let hasSolo = tracks.contains(where: \.isSoloed)
        return tracks.filter { !$0.isMuted && (!hasSolo || $0.isSoloed) }
    }

    public func validated() throws -> Self {
        guard sources.count <= 512, tracks.count <= 128, markers.count <= 10_000,
              loudnessTargetLUFS.isFinite, (-36 ... -5).contains(loudnessTargetLUFS),
              truePeakCeilingDBTP.isFinite, (-12...0).contains(truePeakCeilingDBTP) else {
            throw AudioStudioError.invalidTimeline("The project exceeds an audio-studio limit.")
        }
        let sourceMap = Dictionary(uniqueKeysWithValues: try sources.map { source in (source.id, try source.validated()) })
        guard sourceMap.count == sources.count, Set(tracks.map(\.id)).count == tracks.count else {
            throw AudioStudioError.invalidTimeline("Source and track identifiers must be unique.")
        }
        for track in tracks {
            guard !track.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, track.name.utf8.count <= 200,
                  track.colorIndex >= 0, track.volumeDB.isFinite, (-96...12).contains(track.volumeDB),
                  track.pan.isFinite, (-1...1).contains(track.pan), Set(track.clips.map(\.id)).count == track.clips.count else {
                throw AudioStudioError.invalidTimeline("A track has invalid controls or duplicate clips.")
            }
            _ = try track.effects.validated()
            for clip in track.clips {
                guard let source = sourceMap[clip.sourceID] else { throw AudioStudioError.missingSource(clip.sourceID) }
                _ = try clip.validated(source: source)
            }
        }
        for marker in markers {
            guard marker.time.isFinite, marker.time >= 0, marker.time <= Self.maximumDuration,
                  !marker.name.isEmpty, marker.name.utf8.count <= 200 else {
                throw AudioStudioError.invalidTimeline("A marker is invalid.")
            }
        }
        if let loopRange { _ = try loopRange.validated(duration: max(duration, 0.001)) }
        _ = try masterEffects.validated()
        return self
    }

    public static func legacy(source: AudioSource) -> Self {
        let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: source.duration))
        return AudioTimeline(sources: [source], tracks: [AudioTrack(name: "Audio 1", clips: [clip])])
    }
}

public struct AudioMeterSnapshot: Codable, Equatable, Sendable {
    public var peakDBFS: Double
    public var rmsDBFS: Double
    public var shortTermLUFS: Double
    public var integratedLUFS: Double
    public var gainReductionDB: Double
    public var isClipping: Bool
    public init(peakDBFS: Double, rmsDBFS: Double, shortTermLUFS: Double, integratedLUFS: Double,
                gainReductionDB: Double, isClipping: Bool) {
        self.peakDBFS = peakDBFS; self.rmsDBFS = rmsDBFS; self.shortTermLUFS = shortTermLUFS
        self.integratedLUFS = integratedLUFS; self.gainReductionDB = gainReductionDB; self.isClipping = isClipping
    }
    public static let silent = Self(peakDBFS: -96, rmsDBFS: -96, shortTermLUFS: -96, integratedLUFS: -96, gainReductionDB: 0, isClipping: false)
}

public enum AudioExportContainer: String, Codable, CaseIterable, Sendable { case wav, aiff, m4a }
public enum AudioPCMDepth: Int, Codable, CaseIterable, Sendable { case int16 = 16, int24 = 24, float32 = 32 }
public struct AudioExportSettings: Codable, Equatable, Sendable {
    public var container: AudioExportContainer = .wav
    public var sampleRate = 48_000.0
    public var channelCount = 2
    public var pcmDepth: AudioPCMDepth = .int24
    public var aacBitRate = 256_000
    public var normalizeLoudness = false
    public var targetLUFS = -16.0
    public var ceilingDBTP = -1.0

    public init(container: AudioExportContainer = .wav, sampleRate: Double = 48_000, channelCount: Int = 2,
                pcmDepth: AudioPCMDepth = .int24, aacBitRate: Int = 256_000,
                normalizeLoudness: Bool = false, targetLUFS: Double = -16, ceilingDBTP: Double = -1) {
        self.container = container; self.sampleRate = sampleRate; self.channelCount = channelCount
        self.pcmDepth = pcmDepth; self.aacBitRate = aacBitRate; self.normalizeLoudness = normalizeLoudness
        self.targetLUFS = targetLUFS; self.ceilingDBTP = ceilingDBTP
    }

    public func validated() throws -> Self {
        guard [44_100.0, 48_000.0, 96_000.0].contains(sampleRate), [1, 2].contains(channelCount),
              [128_000, 192_000, 256_000, 320_000].contains(aacBitRate), (-36 ... -5).contains(targetLUFS),
              (-12...0).contains(ceilingDBTP), container != .m4a || pcmDepth == .int16 else {
            throw AudioStudioError.invalidTimeline("Audio export settings are not supported.")
        }
        return self
    }
}

public enum AudioTimelineEditor {
    public static func split(_ timeline: AudioTimeline, trackID: UUID, clipID: UUID, at time: Double) throws -> AudioTimeline {
        var value = timeline
        guard let trackIndex = value.tracks.firstIndex(where: { $0.id == trackID }) else { throw AudioStudioError.missingTrack(trackID) }
        guard let clipIndex = value.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { throw AudioStudioError.missingClip(clipID) }
        let clip = value.tracks[trackIndex].clips[clipIndex]
        guard time > clip.timelineStart + 0.001, time < clip.timelineEnd - 0.001 else {
            throw AudioStudioError.invalidTimeline("The split point must be inside the clip.")
        }
        let sourceSplit = clip.sourceRange.start + (time - clip.timelineStart) * clip.speed
        var left = clip; left.sourceRange.end = sourceSplit; left.fadeOut = min(left.fadeOut, left.duration)
        var right = clip; right.id = UUID(); right.sourceRange.start = sourceSplit; right.timelineStart = time
        right.fadeIn = min(right.fadeIn, right.duration)
        value.tracks[trackIndex].clips.replaceSubrange(clipIndex...clipIndex, with: [left, right])
        return try value.validated()
    }

    public static func move(_ timeline: AudioTimeline, trackID: UUID, clipID: UUID, to start: Double) throws -> AudioTimeline {
        var value = timeline
        guard let trackIndex = value.tracks.firstIndex(where: { $0.id == trackID }) else { throw AudioStudioError.missingTrack(trackID) }
        guard let clipIndex = value.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { throw AudioStudioError.missingClip(clipID) }
        value.tracks[trackIndex].clips[clipIndex].timelineStart = start
        return try value.validated()
    }

    public static func delete(_ timeline: AudioTimeline, trackID: UUID, clipID: UUID, ripple: Bool) throws -> AudioTimeline {
        var value = timeline
        guard let trackIndex = value.tracks.firstIndex(where: { $0.id == trackID }) else { throw AudioStudioError.missingTrack(trackID) }
        guard let clipIndex = value.tracks[trackIndex].clips.firstIndex(where: { $0.id == clipID }) else { throw AudioStudioError.missingClip(clipID) }
        let removed = value.tracks[trackIndex].clips.remove(at: clipIndex)
        if ripple {
            for index in value.tracks.indices {
                for item in value.tracks[index].clips.indices where value.tracks[index].clips[item].timelineStart >= removed.timelineEnd - 0.001 {
                    value.tracks[index].clips[item].timelineStart -= removed.duration
                }
            }
            for index in value.markers.indices where value.markers[index].time >= removed.timelineEnd - 0.001 {
                value.markers[index].time -= removed.duration
            }
        }
        return try value.validated()
    }

    public static func insertSilence(_ timeline: AudioTimeline, at time: Double, duration: Double) throws -> AudioTimeline {
        guard time.isFinite, time >= 0, duration.isFinite, duration > 0 else {
            throw AudioStudioError.invalidTimeline("Silence timing is invalid.")
        }
        var value = timeline
        for track in value.tracks.indices {
            for clip in value.tracks[track].clips.indices where value.tracks[track].clips[clip].timelineStart >= time {
                value.tracks[track].clips[clip].timelineStart += duration
            }
        }
        for marker in value.markers.indices where value.markers[marker].time >= time { value.markers[marker].time += duration }
        return try value.validated()
    }
}

public enum AudioTranscriptSynchronizer {
    public static func movingClip(in document: TranscriptDocument, clipID: UUID, by delta: Double) -> TranscriptDocument {
        var value = document
        for index in value.segments.indices where value.segments[index].audioAnchor?.clipID == clipID {
            value.segments[index].start = max(0, value.segments[index].start + delta)
            value.segments[index].end = max(value.segments[index].start, value.segments[index].end + delta)
            shiftWords(&value.segments[index], by: delta)
            if var anchor = value.segments[index].audioAnchor {
                anchor.timelineRange.start += delta; anchor.timelineRange.end += delta
                value.segments[index].audioAnchor = anchor
            }
        }
        value.updatedAt = Date()
        return value
    }

    public static func changingSpeed(in document: TranscriptDocument, clipID: UUID,
                                     timelineStart: Double, oldSpeed: Double, newSpeed: Double) -> TranscriptDocument {
        guard oldSpeed > 0, newSpeed > 0 else { return document }
        var value = document
        let scale = oldSpeed / newSpeed
        for index in value.segments.indices where value.segments[index].audioAnchor?.clipID == clipID {
            value.segments[index].start = timelineStart + (value.segments[index].start - timelineStart) * scale
            value.segments[index].end = timelineStart + (value.segments[index].end - timelineStart) * scale
            for word in value.segments[index].words.indices {
                if let start = value.segments[index].words[word].start {
                    value.segments[index].words[word].start = timelineStart + (start - timelineStart) * scale
                }
                if let end = value.segments[index].words[word].end {
                    value.segments[index].words[word].end = timelineStart + (end - timelineStart) * scale
                }
            }
            if var anchor = value.segments[index].audioAnchor {
                anchor.timelineRange = .init(start: value.segments[index].start, end: value.segments[index].end)
                value.segments[index].audioAnchor = anchor
            }
        }
        value.duration = value.audioTimeline?.duration ?? value.duration
        value.updatedAt = Date()
        return value
    }

    public static func trimming(in document: TranscriptDocument, clipID: UUID,
                                to timelineRange: TranscriptTimeRange) -> TranscriptDocument {
        var value = document
        for index in value.segments.indices where value.segments[index].audioAnchor?.clipID == clipID {
            let segment = value.segments[index]
            if segment.end <= timelineRange.start || segment.start >= timelineRange.end {
                value.segments[index].isDeleted = true
                continue
            }
            if segment.start < timelineRange.start || segment.end > timelineRange.end {
                let timedWords = segment.words.filter { $0.start != nil && $0.end != nil }
                if timedWords.count == segment.words.count, !timedWords.isEmpty {
                    value.segments[index].words = timedWords.filter { ($0.end ?? 0) > timelineRange.start && ($0.start ?? 0) < timelineRange.end }
                    value.segments[index].start = max(segment.start, timelineRange.start)
                    value.segments[index].end = min(segment.end, timelineRange.end)
                } else {
                    value.segments[index].audioAnchor?.state = .stale
                    value.segments[index].timingIsApproximate = true
                }
            }
        }
        value.updatedAt = Date()
        return value
    }

    public static func markingStale(in document: TranscriptDocument, clipID: UUID) -> TranscriptDocument {
        var value = document
        for index in value.segments.indices where value.segments[index].audioAnchor?.clipID == clipID {
            value.segments[index].audioAnchor?.state = .stale
            value.segments[index].timingIsApproximate = true
        }
        value.updatedAt = Date()
        return value
    }

    public static func rippleDeleting(in document: TranscriptDocument, range: TranscriptTimeRange) -> TranscriptDocument {
        var value = document
        let delta = range.end - range.start
        for index in value.segments.indices {
            if value.segments[index].end <= range.start { continue }
            if value.segments[index].start >= range.end {
                value.segments[index].start -= delta; value.segments[index].end -= delta
                shiftWords(&value.segments[index], by: -delta)
                if var anchor = value.segments[index].audioAnchor {
                    anchor.timelineRange.start -= delta; anchor.timelineRange.end -= delta
                    value.segments[index].audioAnchor = anchor
                }
            } else {
                value.segments[index].audioAnchor?.state = .stale
                value.segments[index].timingIsApproximate = true
            }
        }
        value.duration = max(0, value.duration - delta); value.updatedAt = Date()
        return value
    }

    private static func shiftWords(_ segment: inout TranscriptSegment, by delta: Double) {
        for index in segment.words.indices {
            if let start = segment.words[index].start { segment.words[index].start = max(0, start + delta) }
            if let end = segment.words[index].end { segment.words[index].end = max(0, end + delta) }
        }
    }
}
