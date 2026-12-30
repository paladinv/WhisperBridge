import XCTest
@testable import WhisperBridgeCore

final class DiarizationTests: XCTestCase {
    func testMeetingTunedClusteringThresholdSeparatesMoreSpeakersThanCommunityDefault() {
        XCTAssertEqual(DiarizationService.clusteringThreshold, 0.7)
        XCTAssertEqual(DiarizationSensitivity.fewerSpeakers.clusteringThreshold, 0.65)
        XCTAssertEqual(DiarizationSensitivity.moreSpeakers.clusteringThreshold, 0.75)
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

    func testMapperAbstainsWhenSpeakerEvidenceIsAmbiguousAndMarksOnlyRealOverlap() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let sequential = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 1, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 2, speakerID: second, sourceLabel: "b")
        ])
        let simultaneous = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 2, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 3, speakerID: second, sourceLabel: "b")
        ])
        let segment = TranscriptSegment(start: 0, end: 2, rawText: "Ambiguous attribution")

        let sequentialResult = DiarizationService.mapping(sequential, to: [segment])
        XCTAssertNil(sequentialResult.segments[0].speakerID)
        XCTAssertFalse(sequentialResult.segments[0].hasOverlappingSpeech)
        XCTAssertEqual(sequentialResult.uncertainSegmentCount, 1)
        XCTAssertEqual(sequentialResult.segments[0].speakerAssignmentConfidence, 0)

        let simultaneousSegment = TranscriptSegment(start: 0, end: 3, rawText: "Concurrent voices")
        let simultaneousResult = DiarizationService.mapping(simultaneous, to: [simultaneousSegment])
        XCTAssertNil(simultaneousResult.segments[0].speakerID)
        XCTAssertTrue(simultaneousResult.segments[0].hasOverlappingSpeech)
        XCTAssertTrue(simultaneousResult.segments[0].speakerAssignmentConfidence! < DiarizationService.minimumAssignmentConfidence)
    }

    func testAssignmentConfidenceIsClampedWhenDecodedFromOldOrMalformedData() throws {
        let source = TranscriptSegment(start: 0, end: 1, rawText: "hello", speakerAssignmentConfidence: 1.4)
        XCTAssertEqual(source.speakerAssignmentConfidence, 1)
        let data = Data(#"{"start":0,"end":1,"rawText":"hello","speakerAssignmentConfidence":-0.5}"#.utf8)
        let decoded = try JSONDecoder().decode(TranscriptSegment.self, from: data)
        XCTAssertEqual(decoded.speakerAssignmentConfidence, 0)
        XCTAssertFalse(decoded.transcriptionNeedsReview)
    }

    func testLabeledFixtureScoringIsPermutationInvariantAndReportsConfusion() throws {
        let first = UUID(uuidString: "10000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "10000000-0000-0000-0000-000000000002")!
        let reference = [
            DiarizationReferenceInterval(start: 0, end: 2, speaker: "A"),
            DiarizationReferenceInterval(start: 2, end: 4, speaker: "B")
        ]
        let swapped = [
            DiarizationInterval(start: 0, end: 2, speakerID: second, sourceLabel: "second"),
            DiarizationInterval(start: 2, end: 4, speakerID: first, sourceLabel: "first")
        ]
        let score = try DiarizationAccuracyMetrics.score(reference: reference, hypothesis: swapped)
        XCTAssertEqual(score.diarizationErrorRate, 0, accuracy: 0.000_001)
        XCTAssertEqual(score.jaccardErrorRate, 0, accuracy: 0.000_001)

        let merged = [DiarizationInterval(start: 0, end: 4, speakerID: first, sourceLabel: "merged")]
        let mergedScore = try DiarizationAccuracyMetrics.score(reference: reference, hypothesis: merged)
        XCTAssertEqual(mergedScore.confusionSpeakerSeconds, 2, accuracy: 0.000_001)
        XCTAssertEqual(mergedScore.diarizationErrorRate, 0.5, accuracy: 0.000_001)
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

    func testMapperKeepsAnAmbiguousWordUnassignedInsideASplitUtterance() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let output = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 1, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 2, speakerID: second, sourceLabel: "b")
        ])
        let source = TranscriptSegment(start: 0, end: 2, rawText: "left uncertain right", words: [
            TranscriptWord(start: 0.1, end: 0.7, rawText: "left"),
            TranscriptWord(start: 0.9, end: 1.1, rawText: "uncertain"),
            TranscriptWord(start: 1.3, end: 1.8, rawText: "right")
        ])

        let mapped = DiarizationService.applying(output, to: [source])

        XCTAssertEqual(mapped.count, 3)
        XCTAssertEqual(mapped[0].speakerID, first)
        XCTAssertNil(mapped[1].speakerID)
        XCTAssertNotNil(mapped[1].speakerAssignmentConfidence)
        XCTAssertEqual(mapped[1].rawText, "uncertain")
        XCTAssertEqual(mapped[2].speakerID, second)
    }

    func testMapperLeavesUncoveredWordUnassignedBetweenDetectedSpeakers() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let output = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 0.6, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1.4, end: 2, speakerID: second, sourceLabel: "b")
        ])
        let source = TranscriptSegment(start: 0, end: 2, rawText: "left gap right", words: [
            TranscriptWord(start: 0.1, end: 0.4, rawText: "left"),
            TranscriptWord(start: 0.8, end: 1.2, rawText: "gap"),
            TranscriptWord(start: 1.6, end: 1.9, rawText: "right")
        ])

        let mapped = DiarizationService.applying(output, to: [source])

        XCTAssertEqual(mapped.count, 3)
        XCTAssertEqual(mapped[0].speakerID, first)
        XCTAssertNil(mapped[1].speakerID)
        XCTAssertEqual(mapped[1].rawText, "gap")
        XCTAssertEqual(mapped[2].speakerID, second)
    }

    func testMapperDoesNotResegmentEditedTranscriptText() {
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        let output = DiarizationOutput(speakers: [], intervals: [
            DiarizationInterval(start: 0, end: 1, speakerID: first, sourceLabel: "a"),
            DiarizationInterval(start: 1, end: 2, speakerID: second, sourceLabel: "b")
        ])
        let source = TranscriptSegment(
            start: 0, end: 2, rawText: "Hello there. General Kenobi.",
            editedText: "User-edited sentence", words: [
                TranscriptWord(start: 0.1, end: 0.5, rawText: "Hello"),
                TranscriptWord(start: 0.5, end: 0.9, rawText: " there."),
                TranscriptWord(start: 1.1, end: 1.5, rawText: "General"),
                TranscriptWord(start: 1.5, end: 1.9, rawText: " Kenobi.")
            ]
        )

        let mapped = DiarizationService.applying(output, to: [source])

        XCTAssertEqual(mapped.count, 1)
        XCTAssertEqual(mapped[0].editedText, "User-edited sentence")
        XCTAssertNil(mapped[0].speakerID)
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

    func testRangeReconciliationMaximizesTotalOverlapAcrossSpeakerClusters() {
        let firstExisting = TranscriptSpeaker(name: "Host", colorIndex: 0)
        let secondExisting = TranscriptSpeaker(name: "Guest", colorIndex: 1)
        let document = TranscriptDocument(
            title: "Meeting", sourceFilename: "meeting.wav", duration: 20, modelID: "test",
            speakers: [firstExisting, secondExisting],
            segments: [
                TranscriptSegment(start: 0, end: 10, speakerID: firstExisting.id, rawText: "host"),
                TranscriptSegment(start: 10, end: 19, speakerID: secondExisting.id, rawText: "guest")
            ]
        )
        let detectedA = UUID()
        let detectedB = UUID()
        let output = DiarizationOutput(
            speakers: [
                TranscriptSpeaker(id: detectedA, name: "Speaker 1"),
                TranscriptSpeaker(id: detectedB, name: "Speaker 2")
            ],
            intervals: [
                DiarizationInterval(start: 0, end: 10, speakerID: detectedA, sourceLabel: "a"),
                DiarizationInterval(start: 10, end: 19, speakerID: detectedA, sourceLabel: "a"),
                DiarizationInterval(start: 0, end: 8, speakerID: detectedB, sourceLabel: "b")
            ]
        )

        let reconciled = DiarizationService.reconciling(
            output, replacing: TranscriptTimeRange(start: 0, end: 20), in: document
        )

        XCTAssertEqual(reconciled.speakers.map(\.id), [secondExisting.id, firstExisting.id])
        XCTAssertEqual(reconciled.speakers.map(\.name), ["Guest", "Host"])
        XCTAssertEqual(reconciled.intervals.map(\.speakerID), [secondExisting.id, secondExisting.id, firstExisting.id])
    }
}
