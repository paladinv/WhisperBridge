import Foundation
import XCTest
import WhisperBridgeCore

final class TranscriptReaderPerformanceTests: XCTestCase {
    func testTenThousandSegmentSearchFilterAndSortMeetWarmBudget() throws {
        let speakers = [
            TranscriptSpeaker(name: "Ada", colorIndex: 0),
            TranscriptSpeaker(name: "Grace", colorIndex: 1),
            TranscriptSpeaker(name: "Linus", colorIndex: 2),
        ]
        let segments = (0..<10_000).map { index in
            let containsNeedle = index.isMultiple(of: 997)
            return TranscriptSegment(
                start: Double(index),
                end: Double(index) + Double((index % 8) + 1) / 4,
                speakerID: index.isMultiple(of: 13) ? nil : speakers[index % speakers.count].id,
                rawText: containsNeedle
                    ? "Planning notes include the rare exact phrase for milestone \(index)."
                    : "Ordinary transcript content for sequence \(index) and nearby context.",
                isDeleted: index.isMultiple(of: 29),
                hasOverlappingSpeech: index.isMultiple(of: 17),
                timingIsApproximate: index.isMultiple(of: 19),
                isFavorite: index.isMultiple(of: 11)
            )
        }
        let document = TranscriptDocument(
            title: "10k reader benchmark",
            sourceFilename: "fixture.wav",
            duration: 10_000,
            modelID: "performance-fixture",
            speakers: speakers,
            segments: segments
        )

        // Prime Foundation's text machinery and any lazy allocations before
        // collecting warm timings.
        _ = try runWorkload(document: document, speakerID: speakers[1].id)

        var samples: [TimeInterval] = []
        var finalCounts: WorkloadCounts?
        for _ in 0..<5 {
            let start = ContinuousClock.now
            finalCounts = try runWorkload(document: document, speakerID: speakers[1].id)
            samples.append(start.duration(to: .now).testSeconds)
        }

        let counts = try XCTUnwrap(finalCounts)
        let median = samples.sorted()[samples.count / 2]
        XCTAssertEqual(counts.exactMatches, 11)
        XCTAssertEqual(counts.wildcardMatches, 11)
        XCTAssertGreaterThan(counts.filteredSegments, 0)
        XCTAssertTrue(counts.filterWasApplied)
        XCTAssertEqual(counts.sortedSegments, 10_000)
        XCTAssertTrue(counts.sortWasApplied)
        XCTAssertLessThan(
            median,
            5,
            "Warm exact/wildcard/filter/sort workload over 10,000 segments took a median of \(median) seconds"
        )

        try writeEvidence(samples: samples, counts: counts)
    }

    private func runWorkload(document: TranscriptDocument, speakerID: UUID) throws -> WorkloadCounts {
        let exact = try TranscriptQueryEngine.evaluate(
            document: document,
            query: "\"rare exact phrase\"",
            filter: .init(status: .all)
        )
        let wildcard = try TranscriptQueryEngine.evaluate(
            document: document,
            query: "rare*phrase",
            filter: .init(status: .all)
        )
        let filtered = try TranscriptQueryEngine.evaluate(
            document: document,
            query: "",
            filter: .init(
                speakerIDs: [speakerID],
                favoritesOnly: true,
                status: .active,
                overlappingSpeechOnly: true,
                approximateTimingOnly: true
            )
        )
        let sorted = try TranscriptQueryEngine.evaluate(
            document: document,
            query: "",
            filter: .init(status: .all),
            sort: .init(field: .duration, ascending: false)
        )

        let filteredSegments = filtered.visibleSegments
        let filterWasApplied = filteredSegments.allSatisfy {
            $0.speakerID == speakerID && $0.isFavorite && !$0.isDeleted &&
                $0.hasOverlappingSpeech && $0.timingIsApproximate
        }
        let sortWasApplied = zip(sorted.visibleSegments, sorted.visibleSegments.dropFirst()).allSatisfy {
            ($0.0.end - $0.0.start) >= ($0.1.end - $0.1.start)
        }
        return WorkloadCounts(
            exactMatches: exact.matches.count,
            wildcardMatches: wildcard.matches.count,
            filteredSegments: filteredSegments.count,
            sortedSegments: sorted.visibleSegments.count,
            filterWasApplied: filterWasApplied,
            sortWasApplied: sortWasApplied
        )
    }

    private func writeEvidence(samples: [TimeInterval], counts: WorkloadCounts) throws {
        let evidenceDirectory = Self.repositoryRoot
            .appending(path: ".codex-artifacts/performance", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: evidenceDirectory, withIntermediateDirectories: true)
        let evidence: [String: Any] = [
            "segmentCount": 10_000,
            "warmRunsSeconds": samples,
            "warmMedianSeconds": samples.sorted()[samples.count / 2],
            "exactMatchCount": counts.exactMatches,
            "wildcardMatchCount": counts.wildcardMatches,
            "filteredSegmentCount": counts.filteredSegments,
            "sortedSegmentCount": counts.sortedSegments,
        ]
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        try data.write(
            to: evidenceDirectory.appending(path: "transcript-reader-latest.json"),
            options: .atomic
        )
    }

    private static let repositoryRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
}

private struct WorkloadCounts {
    var exactMatches: Int
    var wildcardMatches: Int
    var filteredSegments: Int
    var sortedSegments: Int
    var filterWasApplied: Bool
    var sortWasApplied: Bool
}

private extension Duration {
    var testSeconds: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
