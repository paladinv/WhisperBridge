import XCTest
@testable import WhisperBridgeCore

final class DiarizationTests: XCTestCase {
    func testMeetingTunedClusteringThresholdSeparatesMoreSpeakersThanCommunityDefault() {
        XCTAssertEqual(DiarizationService.clusteringThreshold, 0.7)
    }

    func testOutputDropsInvalidIntervalsAndNamesSpeakersByFirstAppearance() {
        let output = DiarizationService.makeOutput(segments: [
            (4, 5, "cluster-b"),
            (0, 1, "cluster-a"),
            (2, 3, "cluster-b"),
            (3, 3, "ignored-zero"),
            (.nan, 8, "ignored-invalid"),
            (6, 7, "")
        ])

        XCTAssertEqual(output.speakers.map(\.name), ["Speaker 1", "Speaker 2"])
        let namesByID = Dictionary(uniqueKeysWithValues: output.speakers.map { ($0.id, $0.name) })
        XCTAssertEqual(output.intervals.map { namesByID[$0.speakerID] }, ["Speaker 1", "Speaker 2", "Speaker 2"])
        XCTAssertEqual(output.intervals.map(\.sourceLabel), ["cluster-a", "cluster-b", "cluster-b"])
    }

    func testMapperChoosesGreatestAggregateOverlapAndFlagsMultipleSpeakers() {
        let a = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let b = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let output = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 2.5, speakerID: a, sourceLabel: "a"),
            DiarizationInterval(start: 2.5, end: 4, speakerID: a, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 5, speakerID: b, sourceLabel: "b")
        ])
        let mapped = DiarizationService.applying(output, to: [
            TranscriptSegment(start: 0, end: 4, rawText: "overlap"),
            TranscriptSegment(start: 4, end: 5, rawText: "only b"),
            TranscriptSegment(start: 7, end: 7, speakerID: a, rawText: "invalid")
        ])

        XCTAssertEqual(mapped[0].speakerID, a)
        XCTAssertTrue(mapped[0].hasOverlappingSpeech)
        XCTAssertEqual(mapped[1].speakerID, b)
        XCTAssertFalse(mapped[1].hasOverlappingSpeech)
        XCTAssertNil(mapped[2].speakerID)
        XCTAssertFalse(mapped[2].hasOverlappingSpeech)
    }

    func testMapperIsDeterministicForEqualOverlap() {
        let lower = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let higher = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let segment = TranscriptSegment(start: 0, end: 2, rawText: "tie")
        let first = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 1, speakerID: lower, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 2, speakerID: higher, sourceLabel: "b")
        ])
        let reversed = DiarizationOutput(speakers: [], intervals: Array(first.intervals.reversed()))

        XCTAssertEqual(DiarizationService.applying(first, to: [segment]), DiarizationService.applying(reversed, to: [segment]))
    }

    func testMapperSplitsTimedWordsAtSpeakerChanges() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let output = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 1, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 2, speakerID: second, sourceLabel: "b")
        ])
        let segment = TranscriptSegment(start: 0, end: 2, rawText: "Hello there. General Kenobi.", words: [
            TranscriptWord(start: 0.1, end: 0.5, rawText: "Hello"),
            TranscriptWord(start: 0.5, end: 0.9, rawText: " there."),
            TranscriptWord(start: 1.1, end: 1.5, rawText: "General"),
            TranscriptWord(start: 1.5, end: 1.9, rawText: " Kenobi.")
        ])

        let mapped = DiarizationService.applying(output, to: [segment])

        XCTAssertEqual(mapped.count, 2)
        XCTAssertEqual(mapped.map(\.speakerID), [first, second])
        XCTAssertEqual(mapped.map(\.rawText), ["Hello there.", "General Kenobi."])
        XCTAssertEqual(mapped.map(\.words.count), [2, 2])
    }

    func testRangeReconciliationPreservesRenamedSpeakersAndAddsUniqueNames() {
        let host = TranscriptSpeaker(name: "Host", colorIndex: 4)
        let existingAnonymous = TranscriptSpeaker(name: "Speaker 1", colorIndex: 1)
        let document = TranscriptDocument(
            title: "Meeting", sourceFilename: "meeting.wav", duration: 20, modelID: "test",
            speakers: [host, existingAnonymous],
            segments: [
                TranscriptSegment(start: 0, end: 6, speakerID: host.id, rawText: "host"),
                TranscriptSegment(start: 6, end: 10, speakerID: existingAnonymous.id, rawText: "guest")
            ]
        )
        let detectedHost = UUID()
        let detectedGuest = UUID()
        let detectedNew = UUID()
        let output = DiarizationOutput(
            speakers: [
                TranscriptSpeaker(id: detectedHost, name: "Speaker 1"),
                TranscriptSpeaker(id: detectedGuest, name: "Speaker 2"),
                TranscriptSpeaker(id: detectedNew, name: "Speaker 3")
            ],
            intervals: [
                DiarizationInterval(start: 1, end: 5, speakerID: detectedHost, sourceLabel: "a"),
                DiarizationInterval(start: 6, end: 9, speakerID: detectedGuest, sourceLabel: "b"),
                DiarizationInterval(start: 10, end: 12, speakerID: detectedNew, sourceLabel: "c")
            ]
        )

        let reconciled = DiarizationService.reconciling(
            output, replacing: TranscriptTimeRange(start: 0, end: 12), in: document
        )
        XCTAssertEqual(reconciled.speakers.map(\.id), [host.id, existingAnonymous.id, detectedNew])
        XCTAssertEqual(reconciled.speakers.map(\.name), ["Host", "Speaker 1", "Speaker 2"])
        XCTAssertEqual(reconciled.intervals.map(\.speakerID), [host.id, existingAnonymous.id, detectedNew])
    }
}
