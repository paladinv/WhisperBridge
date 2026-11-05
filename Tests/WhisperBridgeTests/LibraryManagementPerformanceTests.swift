import Foundation
import XCTest
import WhisperBridgeCore

final class LibraryManagementPerformanceTests: XCTestCase {
    func testIndexedListSortFilterTrashAndRestoreMeetWarmBudget() throws {
        let workloadRoot = Self.evidenceDirectory
            .appending(path: "library-management-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: workloadRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workloadRoot) }

        let store = try TranscriptStore(directory: workloadRoot)
        let entryCount = 320
        var trashedIDs: [UUID] = []

        for index in 0..<entryCount {
            let document = TranscriptDocument(
                title: index.isMultiple(of: 8) ? "Needle Session \(index)" : "Studio Session \(index)",
                sourceFilename: "fixture-\(index).wav",
                duration: Double(index + 1),
                modelID: "performance-fixture",
                segments: [TranscriptSegment(start: 0, end: 1, rawText: "Bounded library fixture \(index)")]
            )
            try store.save(document)
            if index.isMultiple(of: 4) {
                try store.setFavorite(true, for: document.id)
            }
            if index.isMultiple(of: 10) {
                trashedIDs.append(document.id)
            }
        }

        let filteredQuery = LibraryQuery(
            scope: .active,
            searchText: "Needle",
            favoritesOnly: true,
            sort: .init(field: .name, direction: .ascending),
            limit: 200
        )
        let sortedQuery = LibraryQuery(
            scope: .active,
            sort: .init(field: .duration, direction: .descending),
            limit: 500
        )

        _ = try store.list(filteredQuery)
        _ = try store.list(sortedQuery)

        var listSamples: [TimeInterval] = []
        var filtered: [TranscriptSummary] = []
        var sorted: [TranscriptSummary] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            filtered = try store.list(filteredQuery)
            sorted = try store.list(sortedQuery)
            listSamples.append(start.duration(to: .now).libraryTestSeconds)
        }

        XCTAssertEqual(filtered.count, 40)
        XCTAssertTrue(filtered.allSatisfy { $0.isFavorite && $0.title.localizedCaseInsensitiveContains("needle") })
        XCTAssertTrue(zip(filtered, filtered.dropFirst()).allSatisfy {
            $0.0.title.localizedCaseInsensitiveCompare($0.1.title) != .orderedDescending
        })
        XCTAssertEqual(sorted.count, entryCount)
        XCTAssertTrue(zip(sorted, sorted.dropFirst()).allSatisfy { $0.0.duration >= $0.1.duration })

        let mutationStart = ContinuousClock.now
        for id in trashedIDs {
            try store.moveToTrash(id: id)
        }
        let trash = try store.list(.init(scope: .trash, limit: 500))
        for id in trashedIDs {
            try store.restore(id: id)
        }
        let mutationElapsed = mutationStart.duration(to: .now).libraryTestSeconds

        XCTAssertEqual(Set(trash.map(\.id)), Set(trashedIDs))
        XCTAssertEqual(try store.list(.init(scope: .trash, limit: 500)).count, 0)
        XCTAssertEqual(try store.list(.init(scope: .active, limit: 500)).count, entryCount)

        let median = listSamples.sorted()[listSamples.count / 2]
        XCTAssertLessThan(median, 0.75, "Warm indexed list/sort/filter workload took \(median) seconds")
        XCTAssertLessThan(mutationElapsed, 3, "Trash and restore workload took \(mutationElapsed) seconds")

        try writeEvidence(
            entryCount: entryCount,
            filteredCount: filtered.count,
            trashCount: trash.count,
            listSamples: listSamples,
            mutationSeconds: mutationElapsed
        )
    }

    private func writeEvidence(
        entryCount: Int,
        filteredCount: Int,
        trashCount: Int,
        listSamples: [TimeInterval],
        mutationSeconds: TimeInterval
    ) throws {
        try FileManager.default.createDirectory(at: Self.evidenceDirectory, withIntermediateDirectories: true)
        let evidence: [String: Any] = [
            "entryCount": entryCount,
            "filteredCount": filteredCount,
            "trashCount": trashCount,
            "warmListRunsSeconds": listSamples,
            "warmListMedianSeconds": listSamples.sorted()[listSamples.count / 2],
            "trashRestoreSeconds": mutationSeconds,
        ]
        let data = try JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys])
        try data.write(
            to: Self.evidenceDirectory.appending(path: "library-management-latest.json"),
            options: .atomic
        )
    }

    private static let evidenceDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: ".codex-artifacts/performance", directoryHint: .isDirectory)
}

private extension Duration {
    var libraryTestSeconds: TimeInterval {
        let parts = components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1_000_000_000_000_000_000
    }
}
