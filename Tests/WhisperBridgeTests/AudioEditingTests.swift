import Foundation
import Testing
@testable import WhisperBridgeCore

struct AudioEditingTests {
    @Test("Timeline validates professional control bounds")
    func validation() throws {
        let source = AudioSource(displayName: "Interview", duration: 60, sampleRate: 48_000, channelCount: 2)
        let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 2, end: 20), timelineStart: 4,
                             gainDB: 3, fadeIn: 1, fadeOut: 2, speed: 1.25, pitchSemitones: -2)
        let timeline = AudioTimeline(sources: [source], tracks: [AudioTrack(name: "Voice", clips: [clip])])
        #expect(try timeline.validated() == timeline)

        var invalid = timeline; invalid.tracks[0].clips[0].speed = 4.01
        #expect(throws: (any Error).self) { try invalid.validated() }
        invalid = timeline; invalid.tracks[0].clips[0].fadeIn = 10; invalid.tracks[0].clips[0].fadeOut = 10
        #expect(throws: (any Error).self) { try invalid.validated() }
        invalid = timeline; invalid.tracks[0].pan = 1.01
        #expect(throws: (any Error).self) { try invalid.validated() }
    }

    @Test("Split preserves source coverage and timeline timing")
    func split() throws {
        let fixture = makeFixture()
        let result = try AudioTimelineEditor.split(fixture.timeline, trackID: fixture.trackID, clipID: fixture.clipID, at: 5)
        let clips = result.tracks[0].clips
        #expect(clips.count == 2)
        #expect(clips[0].sourceRange == TranscriptTimeRange(start: 0, end: 5))
        #expect(clips[1].sourceRange == TranscriptTimeRange(start: 5, end: 10))
        #expect(clips[1].timelineStart == 5)
        #expect(clips[0].timelineEnd == clips[1].timelineStart)
    }

    @Test("Ripple delete and silence insertion move all later tracks and markers")
    func rippleAndSilence() throws {
        let fixture = makeFixture()
        var timeline = fixture.timeline
        let later = AudioClip(sourceID: fixture.sourceID, sourceRange: .init(start: 0, end: 2), timelineStart: 12)
        timeline.tracks.append(AudioTrack(name: "Second", clips: [later]))
        timeline.markers = [AudioMarker(time: 14, name: "Review")]
        timeline = try AudioTimelineEditor.delete(timeline, trackID: fixture.trackID, clipID: fixture.clipID, ripple: true)
        #expect(timeline.tracks[1].clips[0].timelineStart == 2)
        #expect(timeline.markers[0].time == 4)
        timeline = try AudioTimelineEditor.insertSilence(timeline, at: 1, duration: 3)
        #expect(timeline.tracks[1].clips[0].timelineStart == 5)
        #expect(timeline.markers[0].time == 7)
    }

    @Test("Transcript anchors retime and stale only affected speech")
    func transcriptSynchronization() {
        let fixture = makeFixture()
        let anchor = TranscriptAudioAnchor(trackID: fixture.trackID, clipID: fixture.clipID,
                                           sourceRange: .init(start: 1, end: 3), timelineRange: .init(start: 1, end: 3))
        let segment = TranscriptSegment(start: 1, end: 3, rawText: "hello world",
                                        words: [TranscriptWord(start: 1, end: 2, rawText: "hello"), TranscriptWord(start: 2, end: 3, rawText: "world")],
                                        audioAnchor: anchor)
        let document = TranscriptDocument(title: "T", sourceFilename: "a.wav", duration: 10, modelID: "test",
                                          segments: [segment], audioTimeline: fixture.timeline)
        let moved = AudioTranscriptSynchronizer.movingClip(in: document, clipID: fixture.clipID, by: 4)
        #expect(moved.segments[0].start == 5)
        #expect(moved.segments[0].words[0].start == 5)
        let stretched = AudioTranscriptSynchronizer.changingSpeed(in: moved, clipID: fixture.clipID,
                                                                  timelineStart: 4, oldSpeed: 1, newSpeed: 2)
        #expect(stretched.segments[0].start == 4.5)
        let stale = AudioTranscriptSynchronizer.markingStale(in: stretched, clipID: fixture.clipID)
        #expect(stale.segments[0].audioAnchor?.state == .stale)
        #expect(stale.segments[0].timingIsApproximate)
    }

    @Test("Native export settings reject unsupported combinations")
    func exportSettings() throws {
        #expect(try AudioExportSettings().validated().container == .wav)
        #expect(try AudioExportSettings(container: .aiff, sampleRate: 96_000, pcmDepth: .int24).validated().sampleRate == 96_000)
        #expect(try AudioExportSettings(container: .m4a, pcmDepth: .int16).validated().aacBitRate == 256_000)
        #expect(throws: (any Error).self) { try AudioExportSettings(container: .m4a, pcmDepth: .float32).validated() }
        #expect(throws: (any Error).self) { try AudioExportSettings(sampleRate: 22_050).validated() }
    }

    private func makeFixture() -> (timeline: AudioTimeline, sourceID: UUID, trackID: UUID, clipID: UUID) {
        let source = AudioSource(displayName: "Fixture", duration: 30)
        let clip = AudioClip(sourceID: source.id, sourceRange: .init(start: 0, end: 10))
        let track = AudioTrack(name: "Voice", clips: [clip])
        return (AudioTimeline(sources: [source], tracks: [track]), source.id, track.id, clip.id)
    }
}
