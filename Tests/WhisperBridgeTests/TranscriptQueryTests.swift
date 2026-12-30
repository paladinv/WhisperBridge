import Foundation
import Testing
@testable import WhisperBridgeCore

@Suite("Transcript query")
struct TranscriptQueryTests {
    @Test("exact phrases, boolean clauses, exclusions, and escaping")
    func queryLanguage() throws {
        let document = makeDocument(texts: [
            "A quick brown fox", "quick blue fox", "literal * star", "brown fox only"
        ])

        let phrase = try evaluate(document, query: "\"quick brown\"")
        #expect(phrase.visibleSegments.map(\.displayText) == ["A quick brown fox"])

        let smartQuotedPhrase = try evaluate(document, query: "“quick brown”")
        #expect(smartQuotedPhrase.visibleSegments.map(\.displayText) == ["A quick brown fox"])

        let and = try evaluate(document, query: "quick fox")
        #expect(and.visibleSegments.count == 2)

        let or = try evaluate(document, query: "blue OR brown")
        #expect(or.visibleSegments.count == 3)

        let excluded = try evaluate(document, query: "fox -blue")
        #expect(excluded.visibleSegments.map(\.displayText) == ["A quick brown fox", "brown fox only"])

        let exclusionOnly = try evaluate(document, query: "-blue")
        #expect(exclusionOnly.visibleSegments.map(\.displayText) == [
            "A quick brown fox", "literal * star", "brown fox only"
        ])
        #expect(exclusionOnly.matches.isEmpty)

        let escaped = try evaluate(document, query: #"\*"#)
        #expect(escaped.visibleSegments.map(\.displayText) == ["literal * star"])
    }

    @Test("wildcards match graphemes without overlapping occurrences")
    func wildcardsAndOccurrences() throws {
        let document = makeDocument(texts: ["cat cot cut", "c🙂t catcat"])
        let single = try evaluate(document, query: "c?t")
        #expect(single.matches.count == 6)
        #expect(single.matches.map(\.length) == [3, 3, 3, 4, 3, 3])

        let many = try evaluate(document, query: "c*t")
        #expect(many.matches.count == 6)
        #expect(many.matches.allSatisfy { $0.length > 0 })

        let repeated = try evaluate(makeDocument(texts: ["test test test"]), query: "test")
        #expect(repeated.matches.map(\.location) == [0, 5, 10])
    }

    @Test("search uses display text, Unicode UTF-16 ranges, case, and word boundaries")
    func displayUnicodeAndOptions() throws {
        var segment = TranscriptSegment(
            start: 0, end: 1, rawText: "raw", editedText: "Um, CAFÉ 🙂 caféine café",
            words: [TranscriptWord(rawText: "Um", isFiller: true)], fillersHidden: true
        )
        // Filler cleanup behavior itself belongs to the transcript model; the
        // query must consume exactly what that model presents.
        segment.editedText = "Um, CAFÉ 🙂 caféine café"
        let document = makeDocument(segments: [segment])
        #expect(!segment.displayText.lowercased().hasPrefix("um"))

        let insensitive = try evaluate(document, query: "café", options: .init(wholeWord: true))
        #expect(insensitive.matches.count == 2)
        #expect(insensitive.matches.last?.location == 16)

        let sensitive = try evaluate(document, query: "café", options: .init(caseSensitive: true, wholeWord: true))
        #expect(sensitive.matches.count == 1)
        #expect(sensitive.matches[0].location == 16)

        let emoji = try evaluate(document, query: "🙂")
        #expect(emoji.matches.first?.length == 2)
    }

    @Test("search can target original, displayed, or both text versions")
    func searchTextScopes() throws {
        let segment = TranscriptSegment(start: 0, end: 1, rawText: "original wording", editedText: "reviewed wording")
        let document = makeDocument(segments: [segment])

        let displayed = try evaluate(document, query: "reviewed", options: .init(textScope: .displayed))
        #expect(displayed.visibleSegments.count == 1)
        #expect(displayed.matches.map(\.source) == [.displayed])

        let original = try evaluate(document, query: "original", options: .init(textScope: .original))
        #expect(original.visibleSegments.count == 1)
        #expect(original.matches.map(\.source) == [.original])

        let both = try evaluate(document, query: "wording", options: .init(textScope: .both))
        #expect(both.matches.map(\.source) == [.displayed, .original])
    }

    @Test("malformed searches report precise parser errors")
    func parserErrors() {
        let document = makeDocument(texts: ["anything"])
        #expect(throws: TranscriptQueryError.unmatchedQuote) { try evaluate(document, query: "\"open") }
        #expect(throws: TranscriptQueryError.danglingEscape) { try evaluate(document, query: "open\\") }
        #expect(throws: TranscriptQueryError.incompleteOperator) { try evaluate(document, query: "thing OR") }
        #expect(throws: TranscriptQueryError.incompleteOperator) { try evaluate(document, query: "-") }
        #expect(throws: TranscriptQueryError.emptyPhrase) { try evaluate(document, query: "\"\"") }
        #expect(throws: TranscriptQueryError.wildcardOnlyTerm) { try evaluate(document, query: "*") }
    }

    @Test("filters combine by intersection and speakers combine by union")
    func filtering() throws {
        let ada = TranscriptSpeaker(name: "Ada")
        let grace = TranscriptSpeaker(name: "Grace")
        let segments = [
            TranscriptSegment(start: 0, end: 2, speakerID: ada.id, rawText: "one", hasOverlappingSpeech: true, isFavorite: true),
            TranscriptSegment(start: 2, end: 4, speakerID: grace.id, rawText: "two", timingIsApproximate: true, isFavorite: true),
            TranscriptSegment(start: 4, end: 6, rawText: "three", isDeleted: true, hasOverlappingSpeech: true, isFavorite: true)
        ]
        let document = makeDocument(speakers: [ada, grace], segments: segments)

        var filter = TranscriptFilterState(
            speakerIDs: [ada.id, grace.id], favoritesOnly: true, status: .active
        )
        #expect(try evaluate(document, filter: filter).visibleSegments.count == 2)

        filter = TranscriptFilterState(includesUnassignedSpeaker: true, status: .deleted, overlappingSpeechOnly: true)
        #expect(try evaluate(document, filter: filter).visibleSegments.map(\.displayText) == ["three"])

        filter = TranscriptFilterState(approximateTimingOnly: true, selectedRangeOnly: true)
        let selected = try evaluate(document, filter: filter, selectedRange: .init(start: 1, end: 3))
        #expect(selected.visibleSegments.map(\.displayText) == ["two"])
        #expect(try evaluate(document, filter: filter, selectedRange: nil).visibleSegments.isEmpty)
    }

    @Test("time, duration, speaker exclusion, and review-state filters combine")
    func reviewAndTimeFiltering() throws {
        let ada = TranscriptSpeaker(name: "Ada")
        let grace = TranscriptSpeaker(name: "Grace")
        let segments = [
            TranscriptSegment(
                start: 0, end: 2, speakerID: ada.id, rawText: "raw first", editedText: "edited first",
                words: [TranscriptWord(start: 0, end: 0.5, rawText: "raw"), TranscriptWord(rawText: "first", isFiller: true)],
                fillersHidden: true
            ),
            TranscriptSegment(
                start: 2, end: 5, speakerID: grace.id, rawText: "second",
                words: [TranscriptWord(start: 2, end: 5, rawText: "second")], isFavorite: true
            ),
            TranscriptSegment(start: 5, end: 9, speakerID: ada.id, rawText: "third", timingIsApproximate: true)
        ]
        let document = makeDocument(speakers: [ada, grace], segments: segments)

        let bounded = try evaluate(document, filter: .init(
            excludedSpeakerIDs: [grace.id], timeRange: .init(start: 1, end: 3),
            minimumDuration: 1, maximumDuration: 2
        ))
        #expect(bounded.visibleSegments.map(\.displayText) == ["edited first"])

        let reviewNeeded = try evaluate(document, filter: .init(
            textEditStatus: .edited, hiddenFillersOnly: true, missingWordTimingOnly: true
        ))
        #expect(reviewNeeded.visibleSegments.map(\.displayText) == ["edited first"])

        let missingTiming = try evaluate(document, filter: .init(missingWordTimingOnly: true))
        #expect(missingTiming.visibleSegments.map(\.displayText) == ["edited first", "third"])

        let facetCounts = try evaluate(document, query: "second", filter: .init(favoritesOnly: true)).filterCounts
        #expect(facetCounts.queryMatchedSegments == 1)
        #expect(facetCounts.favorites == 1)
        #expect(facetCounts.speakers[grace.id] == 1)
    }

    @Test("sort is stable, presentation-only, and keeps unassigned speakers last")
    func sorting() throws {
        let ada = TranscriptSpeaker(name: "Ada")
        let grace = TranscriptSpeaker(name: "Grace")
        let segments = [
            TranscriptSegment(start: 3, end: 4, speakerID: grace.id, rawText: "grace", isFavorite: false),
            TranscriptSegment(start: 1, end: 3, rawText: "none", isFavorite: true),
            TranscriptSegment(start: 2, end: 3, speakerID: ada.id, rawText: "ada first", isFavorite: true),
            TranscriptSegment(start: 4, end: 5, speakerID: ada.id, rawText: "ada second", isFavorite: true)
        ]
        let document = makeDocument(speakers: [ada, grace], segments: segments)

        let speakers = try evaluate(document, sort: .init(field: .speaker, ascending: false))
        #expect(speakers.visibleSegments.map(\.displayText) == ["grace", "ada first", "ada second", "none"])

        let favorites = try evaluate(document, sort: .init(field: .favorite, ascending: false))
        #expect(favorites.visibleSegments.map(\.displayText) == ["none", "ada first", "ada second", "grace"])
        #expect(document.segments.map(\.displayText) == segments.map(\.displayText))
    }

    @Test("options, filters, sorting, and matches are Codable")
    func codableState() throws {
        let speakerID = UUID()
        let values: [Data] = [
            try JSONEncoder().encode(TranscriptQueryOptions(caseSensitive: true, wholeWord: true, textScope: .both)),
            try JSONEncoder().encode(TranscriptFilterState(
                speakerIDs: [speakerID], excludedSpeakerIDs: [UUID()], includesUnassignedSpeaker: true,
                timeRange: .init(start: 1, end: 3), minimumDuration: 0.5, maximumDuration: 2,
                textEditStatus: .edited, hiddenFillersOnly: true, missingWordTimingOnly: true
            )),
            try JSONEncoder().encode(TranscriptSortDescriptor(field: .duration, ascending: false)),
            try JSONEncoder().encode(TranscriptSearchMatch(segmentID: speakerID, location: 4, length: 2, source: .original)),
            try JSONEncoder().encode(TranscriptFilterPreset(
                name: "Review", filterState: .init(missingWordTimingOnly: true),
                searchOptions: .init(textScope: .original), sortDescriptor: .init()
            ))
        ]
        #expect(values.allSatisfy { !$0.isEmpty })
        #expect(TranscriptFilterState().status == .all)
    }

    @Test("older search and filter settings decode with new options defaulted")
    func olderSearchSettingsDecode() throws {
        let options = try JSONDecoder().decode(TranscriptQueryOptions.self, from: Data(#"{"caseSensitive":true,"wholeWord":true}"#.utf8))
        #expect(options.caseSensitive)
        #expect(options.wholeWord)
        #expect(options.textScope == .displayed)

        let filter = try JSONDecoder().decode(TranscriptFilterState.self, from: Data(#"{"favoritesOnly":true,"status":"active"}"#.utf8))
        #expect(filter.favoritesOnly)
        #expect(filter.status == .active)
        #expect(filter.excludedSpeakerIDs.isEmpty)
        #expect(filter.textEditStatus == .all)
    }

    private func evaluate(
        _ document: TranscriptDocument,
        query: String = "",
        options: TranscriptQueryOptions = .init(),
        filter: TranscriptFilterState = .init(),
        sort: TranscriptSortDescriptor = .init(),
        selectedRange: TranscriptTimeRange? = nil
    ) throws -> TranscriptQueryEvaluation {
        try TranscriptQueryEngine.evaluate(
            document: document, query: query, options: options,
            filter: filter, sort: sort, selectedRange: selectedRange
        )
    }

    private func makeDocument(
        texts: [String] = [],
        speakers: [TranscriptSpeaker] = [],
        segments: [TranscriptSegment]? = nil
    ) -> TranscriptDocument {
        makeDocument(
            speakers: speakers,
            segments: segments ?? texts.enumerated().map {
                TranscriptSegment(start: Double($0.offset), end: Double($0.offset + 1), rawText: $0.element)
            }
        )
    }

    private func makeDocument(
        speakers: [TranscriptSpeaker] = [],
        segments: [TranscriptSegment]
    ) -> TranscriptDocument {
        TranscriptDocument(
            title: "Query", sourceFilename: "query.wav", duration: 100,
            modelID: "test", speakers: speakers, segments: segments
        )
    }
}
