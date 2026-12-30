import Foundation

public struct TranscriptQueryOptions: Codable, Equatable, Sendable {
    public var caseSensitive: Bool
    public var wholeWord: Bool
    public var textScope: TranscriptSearchTextScope

    public init(
        caseSensitive: Bool = false,
        wholeWord: Bool = false,
        textScope: TranscriptSearchTextScope = .displayed
    ) {
        self.caseSensitive = caseSensitive
        self.wholeWord = wholeWord
        self.textScope = textScope
    }

    private enum CodingKeys: String, CodingKey { case caseSensitive, wholeWord, textScope }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        caseSensitive = try values.decodeIfPresent(Bool.self, forKey: .caseSensitive) ?? false
        wholeWord = try values.decodeIfPresent(Bool.self, forKey: .wholeWord) ?? false
        textScope = try values.decodeIfPresent(TranscriptSearchTextScope.self, forKey: .textScope) ?? .displayed
    }
}

public enum TranscriptSearchTextScope: String, Codable, CaseIterable, Sendable {
    case displayed
    case original
    case both
}

public enum TranscriptFilterStatus: String, Codable, CaseIterable, Sendable {
    case all
    case active
    case deleted
}

public enum TranscriptTextEditStatus: String, Codable, CaseIterable, Sendable {
    case all
    case edited
    case unedited
}

public struct TranscriptFilterState: Codable, Equatable, Sendable {
    public var speakerIDs: Set<UUID>
    public var excludedSpeakerIDs: Set<UUID>
    public var includesUnassignedSpeaker: Bool
    public var favoritesOnly: Bool
    public var status: TranscriptFilterStatus
    public var overlappingSpeechOnly: Bool
    public var approximateTimingOnly: Bool
    public var selectedRangeOnly: Bool
    public var timeRange: TranscriptTimeRange?
    public var minimumDuration: Double?
    public var maximumDuration: Double?
    public var textEditStatus: TranscriptTextEditStatus
    public var hiddenFillersOnly: Bool
    public var missingWordTimingOnly: Bool

    public init(
        speakerIDs: Set<UUID> = [],
        excludedSpeakerIDs: Set<UUID> = [],
        includesUnassignedSpeaker: Bool = false,
        favoritesOnly: Bool = false,
        status: TranscriptFilterStatus = .all,
        overlappingSpeechOnly: Bool = false,
        approximateTimingOnly: Bool = false,
        selectedRangeOnly: Bool = false,
        timeRange: TranscriptTimeRange? = nil,
        minimumDuration: Double? = nil,
        maximumDuration: Double? = nil,
        textEditStatus: TranscriptTextEditStatus = .all,
        hiddenFillersOnly: Bool = false,
        missingWordTimingOnly: Bool = false
    ) {
        self.speakerIDs = speakerIDs
        self.excludedSpeakerIDs = excludedSpeakerIDs
        self.includesUnassignedSpeaker = includesUnassignedSpeaker
        self.favoritesOnly = favoritesOnly
        self.status = status
        self.overlappingSpeechOnly = overlappingSpeechOnly
        self.approximateTimingOnly = approximateTimingOnly
        self.selectedRangeOnly = selectedRangeOnly
        self.timeRange = timeRange
        self.minimumDuration = minimumDuration
        self.maximumDuration = maximumDuration
        self.textEditStatus = textEditStatus
        self.hiddenFillersOnly = hiddenFillersOnly
        self.missingWordTimingOnly = missingWordTimingOnly
    }

    private enum CodingKeys: String, CodingKey {
        case speakerIDs, excludedSpeakerIDs, includesUnassignedSpeaker, favoritesOnly, status
        case overlappingSpeechOnly, approximateTimingOnly, selectedRangeOnly, timeRange
        case minimumDuration, maximumDuration, textEditStatus, hiddenFillersOnly, missingWordTimingOnly
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        speakerIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .speakerIDs) ?? []
        excludedSpeakerIDs = try values.decodeIfPresent(Set<UUID>.self, forKey: .excludedSpeakerIDs) ?? []
        includesUnassignedSpeaker = try values.decodeIfPresent(Bool.self, forKey: .includesUnassignedSpeaker) ?? false
        favoritesOnly = try values.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? false
        status = try values.decodeIfPresent(TranscriptFilterStatus.self, forKey: .status) ?? .all
        overlappingSpeechOnly = try values.decodeIfPresent(Bool.self, forKey: .overlappingSpeechOnly) ?? false
        approximateTimingOnly = try values.decodeIfPresent(Bool.self, forKey: .approximateTimingOnly) ?? false
        selectedRangeOnly = try values.decodeIfPresent(Bool.self, forKey: .selectedRangeOnly) ?? false
        timeRange = try values.decodeIfPresent(TranscriptTimeRange.self, forKey: .timeRange)
        minimumDuration = try values.decodeIfPresent(Double.self, forKey: .minimumDuration)
        maximumDuration = try values.decodeIfPresent(Double.self, forKey: .maximumDuration)
        textEditStatus = try values.decodeIfPresent(TranscriptTextEditStatus.self, forKey: .textEditStatus) ?? .all
        hiddenFillersOnly = try values.decodeIfPresent(Bool.self, forKey: .hiddenFillersOnly) ?? false
        missingWordTimingOnly = try values.decodeIfPresent(Bool.self, forKey: .missingWordTimingOnly) ?? false
    }

    public func validated(duration: Double? = nil) throws -> Self {
        if let timeRange { _ = try timeRange.validated(duration: duration) }
        guard minimumDuration.map({ $0.isFinite && $0 >= 0 }) ?? true,
              maximumDuration.map({ $0.isFinite && $0 >= 0 }) ?? true else {
            throw TranscriptCoreError.invalidTimeRange
        }
        if let minimumDuration, let maximumDuration, minimumDuration > maximumDuration {
            throw TranscriptCoreError.invalidTimeRange
        }
        return self
    }
}

public struct TranscriptFilterPreset: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var filterState: TranscriptFilterState
    public var searchOptions: TranscriptQueryOptions
    public var sortDescriptor: TranscriptSortDescriptor

    public init(
        id: UUID = UUID(),
        name: String,
        filterState: TranscriptFilterState,
        searchOptions: TranscriptQueryOptions,
        sortDescriptor: TranscriptSortDescriptor
    ) {
        self.id = id
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        self.filterState = filterState
        self.searchOptions = searchOptions
        self.sortDescriptor = sortDescriptor
    }
}

public enum TranscriptSortField: String, Codable, CaseIterable, Sendable {
    case time
    case speaker
    case duration
    case favorite
}

public struct TranscriptSortDescriptor: Codable, Equatable, Sendable {
    public var field: TranscriptSortField
    public var ascending: Bool

    public init(field: TranscriptSortField = .time, ascending: Bool = true) {
        self.field = field
        self.ascending = ascending
    }
}

/// A non-overlapping match range expressed in the UTF-16 coordinate space used
/// by AppKit text controls and `NSRange`.
public struct TranscriptSearchMatch: Codable, Equatable, Sendable {
    public var segmentID: UUID
    public var location: Int
    public var length: Int
    public var source: TranscriptSearchTextScope

    public init(segmentID: UUID, location: Int, length: Int, source: TranscriptSearchTextScope = .displayed) {
        self.segmentID = segmentID
        self.location = location
        self.length = length
        self.source = source
    }

    private enum CodingKeys: String, CodingKey { case segmentID, location, length, source }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        segmentID = try values.decode(UUID.self, forKey: .segmentID)
        location = try values.decode(Int.self, forKey: .location)
        length = try values.decode(Int.self, forKey: .length)
        source = try values.decodeIfPresent(TranscriptSearchTextScope.self, forKey: .source) ?? .displayed
    }
}

public struct TranscriptFilterCounts: Equatable, Sendable {
    public var queryMatchedSegments: Int
    public var activeSegments: Int
    public var deletedSegments: Int
    public var favorites: Int
    public var overlappingSpeech: Int
    public var approximateTiming: Int
    public var editedText: Int
    public var uneditedText: Int
    public var hiddenFillers: Int
    public var missingWordTiming: Int
    public var speakers: [UUID: Int]
    public var unassignedSpeaker: Int

    public init(
        queryMatchedSegments: Int = 0,
        activeSegments: Int = 0,
        deletedSegments: Int = 0,
        favorites: Int = 0,
        overlappingSpeech: Int = 0,
        approximateTiming: Int = 0,
        editedText: Int = 0,
        uneditedText: Int = 0,
        hiddenFillers: Int = 0,
        missingWordTiming: Int = 0,
        speakers: [UUID: Int] = [:],
        unassignedSpeaker: Int = 0
    ) {
        self.queryMatchedSegments = queryMatchedSegments
        self.activeSegments = activeSegments
        self.deletedSegments = deletedSegments
        self.favorites = favorites
        self.overlappingSpeech = overlappingSpeech
        self.approximateTiming = approximateTiming
        self.editedText = editedText
        self.uneditedText = uneditedText
        self.hiddenFillers = hiddenFillers
        self.missingWordTiming = missingWordTiming
        self.speakers = speakers
        self.unassignedSpeaker = unassignedSpeaker
    }

    fileprivate init(segments: [TranscriptSegment]) {
        queryMatchedSegments = segments.count
        activeSegments = segments.filter { !$0.isDeleted }.count
        deletedSegments = segments.count - activeSegments
        favorites = segments.filter(\.isFavorite).count
        overlappingSpeech = segments.filter(\.hasOverlappingSpeech).count
        approximateTiming = segments.filter(\.timingIsApproximate).count
        editedText = segments.filter { $0.editedText != $0.rawText }.count
        uneditedText = segments.count - editedText
        hiddenFillers = segments.filter(\.fillersHidden).count
        missingWordTiming = segments.filter(Self.hasMissingWordTiming).count
        speakers = segments.reduce(into: [:]) { counts, segment in
            if let speakerID = segment.speakerID { counts[speakerID, default: 0] += 1 }
        }
        unassignedSpeaker = segments.filter { $0.speakerID == nil }.count
    }

    fileprivate static func hasMissingWordTiming(_ segment: TranscriptSegment) -> Bool {
        segment.words.isEmpty || segment.words.contains { word in
            guard let start = word.start, let end = word.end else { return true }
            return !start.isFinite || !end.isFinite || start < 0 || end < start
        }
    }
}

public struct TranscriptQueryEvaluation: Equatable, Sendable {
    public var visibleSegments: [TranscriptSegment]
    public var matches: [TranscriptSearchMatch]
    public var filterCounts: TranscriptFilterCounts

    public init(
        visibleSegments: [TranscriptSegment],
        matches: [TranscriptSearchMatch],
        filterCounts: TranscriptFilterCounts = .init()
    ) {
        self.visibleSegments = visibleSegments
        self.matches = matches
        self.filterCounts = filterCounts
    }
}

public enum TranscriptQueryError: Error, Equatable, Sendable, LocalizedError {
    case unmatchedQuote
    case danglingEscape
    case incompleteOperator
    case emptyPhrase
    case wildcardOnlyTerm

    public var errorDescription: String? {
        switch self {
        case .unmatchedQuote: "The search contains an unmatched quote."
        case .danglingEscape: "The search ends with an incomplete escape."
        case .incompleteOperator: "The search contains an incomplete OR or exclusion."
        case .emptyPhrase: "Exact phrases cannot be empty."
        case .wildcardOnlyTerm: "A wildcard term must contain searchable text."
        }
    }
}

public enum TranscriptQueryEngine {
    /// Filters, searches, then stably sorts a transcript without mutating the
    /// document's canonical segment order.
    public static func evaluate(
        document: TranscriptDocument,
        query: String,
        options: TranscriptQueryOptions = TranscriptQueryOptions(),
        filter: TranscriptFilterState = TranscriptFilterState(),
        sort: TranscriptSortDescriptor = TranscriptSortDescriptor(),
        selectedRange: TranscriptTimeRange? = nil
    ) throws -> TranscriptQueryEvaluation {
        let parsed = try Parser.parse(query)
        let speakerNames = Dictionary(uniqueKeysWithValues: document.speakers.map { ($0.id, $0.name) })
        let searched = document.segments.enumerated().compactMap { item -> (item: (offset: Int, element: TranscriptSegment), ranges: [(CharacterRange, TranscriptSearchTextScope)])? in
            guard !parsed.groups.isEmpty else { return (item, []) }
            guard let ranges = matchedRanges(parsed, in: item.element, options: options) else { return nil }
            return (item, ranges)
        }
        let counts = TranscriptFilterCounts(segments: searched.map { $0.item.element })
        var candidates = searched.filter {
            includes($0.item.element, filter: filter, selectedRange: selectedRange)
        }

        candidates.sort { left, right in
            ordered(left.item, before: right.item, using: sort, speakerNames: speakerNames)
        }

        var matches: [TranscriptSearchMatch] = []
        for item in candidates {
            for (range, source) in item.ranges {
                matches.append(TranscriptSearchMatch(
                    segmentID: item.item.element.id,
                    location: range.location,
                    length: range.length,
                    source: source
                ))
            }
        }
        return TranscriptQueryEvaluation(
            visibleSegments: candidates.map { $0.item.element }, matches: matches,
            filterCounts: counts
        )
    }

    private static func matchedRanges(
        _ query: ParsedQuery,
        in segment: TranscriptSegment,
        options: TranscriptQueryOptions
    ) -> [(CharacterRange, TranscriptSearchTextScope)]? {
        let displayed = segment.displayText
        var result: [(CharacterRange, TranscriptSearchTextScope)] = []
        switch options.textScope {
        case .displayed:
            guard let ranges = Matcher.match(query, in: displayed, options: options) else { return nil }
            result.append(contentsOf: ranges.map { ($0, .displayed) })
        case .original:
            guard let ranges = Matcher.match(query, in: segment.rawText, options: options) else { return nil }
            result.append(contentsOf: ranges.map { ($0, .original) })
        case .both:
            let displayedRanges = Matcher.match(query, in: displayed, options: options)
            let originalRanges = segment.rawText == displayed
                ? nil
                : Matcher.match(query, in: segment.rawText, options: options)
            guard displayedRanges != nil || originalRanges != nil else { return nil }
            result.append(contentsOf: (displayedRanges ?? []).map { ($0, .displayed) })
            result.append(contentsOf: (originalRanges ?? []).map { ($0, .original) })
        }
        return result
    }

    private static func includes(
        _ segment: TranscriptSegment,
        filter: TranscriptFilterState,
        selectedRange: TranscriptTimeRange?
    ) -> Bool {
        switch filter.status {
        case .all: break
        case .active where segment.isDeleted: return false
        case .deleted where !segment.isDeleted: return false
        default: break
        }

        if let speakerID = segment.speakerID, filter.excludedSpeakerIDs.contains(speakerID) { return false }
        if !filter.speakerIDs.isEmpty || filter.includesUnassignedSpeaker {
            if let speakerID = segment.speakerID {
                guard filter.speakerIDs.contains(speakerID) else { return false }
            } else if !filter.includesUnassignedSpeaker {
                return false
            }
        }
        if filter.favoritesOnly, !segment.isFavorite { return false }
        if filter.overlappingSpeechOnly, !segment.hasOverlappingSpeech { return false }
        if filter.approximateTimingOnly, !segment.timingIsApproximate { return false }
        if let timeRange = filter.timeRange,
           !(segment.start < timeRange.end && segment.end > timeRange.start) { return false }
        let duration = max(0, segment.end - segment.start)
        if let minimumDuration = filter.minimumDuration, duration < minimumDuration { return false }
        if let maximumDuration = filter.maximumDuration, duration > maximumDuration { return false }
        switch filter.textEditStatus {
        case .all: break
        case .edited where segment.editedText == segment.rawText: return false
        case .unedited where segment.editedText != segment.rawText: return false
        default: break
        }
        if filter.hiddenFillersOnly, !segment.fillersHidden { return false }
        if filter.missingWordTimingOnly, !TranscriptFilterCounts.hasMissingWordTiming(segment) { return false }
        if filter.selectedRangeOnly {
            guard let selectedRange,
                  segment.start < selectedRange.end,
                  segment.end > selectedRange.start else { return false }
        }
        return true
    }

    private static func ordered(
        _ left: (offset: Int, element: TranscriptSegment),
        before right: (offset: Int, element: TranscriptSegment),
        using descriptor: TranscriptSortDescriptor,
        speakerNames: [UUID: String]
    ) -> Bool {
        let comparison: ComparisonResult
        switch descriptor.field {
        case .time:
            comparison = compare(left.element.start, right.element.start)
        case .duration:
            comparison = compare(left.element.end - left.element.start, right.element.end - right.element.start)
        case .favorite:
            comparison = compare(left.element.isFavorite ? 1 : 0, right.element.isFavorite ? 1 : 0)
        case .speaker:
            let leftName = left.element.speakerID.flatMap { speakerNames[$0] }
            let rightName = right.element.speakerID.flatMap { speakerNames[$0] }
            switch (leftName, rightName) {
            case (nil, nil): comparison = .orderedSame
            case (nil, _): comparison = .orderedDescending // Unassigned is always last.
            case (_, nil): comparison = .orderedAscending
            case let (.some(lhs), .some(rhs)):
                comparison = lhs.compare(rhs, options: [.caseInsensitive, .diacriticInsensitive])
            }
        }

        if comparison == .orderedSame { return left.offset < right.offset }
        if descriptor.field == .speaker,
           (left.element.speakerID.flatMap({ speakerNames[$0] }) == nil ||
            right.element.speakerID.flatMap({ speakerNames[$0] }) == nil) {
            return comparison == .orderedAscending
        }
        return descriptor.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
    }

    private static func compare<T: Comparable>(_ lhs: T, _ rhs: T) -> ComparisonResult {
        lhs < rhs ? .orderedAscending : (lhs > rhs ? .orderedDescending : .orderedSame)
    }
}

private struct ParsedQuery {
    var groups: [[Clause]]
}

private struct Clause {
    var pattern: [PatternAtom]
    var excluded: Bool
}

private enum PatternAtom {
    case literal(Character)
    case anyOne
    case anyMany
}

private enum Parser {
    private struct Token {
        var atoms: [PatternAtom]
        var excluded: Bool
        var isOperator: Bool
    }

    static func parse(_ query: String) throws -> ParsedQuery {
        let characters = Array(query)
        var tokens: [Token] = []
        var index = 0
        while index < characters.count {
            while index < characters.count, characters[index].isWhitespace { index += 1 }
            guard index < characters.count else { break }

            var excluded = false
            if characters[index] == "-" {
                excluded = true
                index += 1
                guard index < characters.count, !characters[index].isWhitespace else {
                    throw TranscriptQueryError.incompleteOperator
                }
            }

            var atoms: [PatternAtom] = []
            var quoted = false
            var escaped = false
            var hadEscape = false
            if characters[index] == "\"" || characters[index] == "“" {
                quoted = true
                let openingQuote = characters[index]
                index += 1
                var closed = false
                while index < characters.count {
                    let character = characters[index]
                    index += 1
                    if escaped {
                        atoms.append(.literal(character))
                        escaped = false
                    } else if character == "\\" {
                        hadEscape = true
                        escaped = true
                    } else if character == "\"" || (openingQuote == "“" && character == "”") {
                        closed = true
                        break
                    } else {
                        atoms.append(.literal(character))
                    }
                }
                if escaped { throw TranscriptQueryError.danglingEscape }
                if !closed { throw TranscriptQueryError.unmatchedQuote }
                if atoms.isEmpty { throw TranscriptQueryError.emptyPhrase }
                if index < characters.count, !characters[index].isWhitespace {
                    throw TranscriptQueryError.incompleteOperator
                }
            } else {
                while index < characters.count, escaped || !characters[index].isWhitespace {
                    let character = characters[index]
                    index += 1
                    if escaped {
                        atoms.append(.literal(character))
                        escaped = false
                    } else if character == "\\" {
                        hadEscape = true
                        escaped = true
                    } else if character == "*" {
                        if case .anyMany? = atoms.last { continue }
                        atoms.append(.anyMany)
                    } else if character == "?" {
                        atoms.append(.anyOne)
                    } else {
                        atoms.append(.literal(character))
                    }
                }
                if escaped { throw TranscriptQueryError.danglingEscape }
            }

            let literal = String(atoms.compactMap { atom -> Character? in
                if case let .literal(character) = atom { return character }
                return nil
            })
            let isOperator = !quoted && !excluded && !hadEscape && literal == "OR" && atoms.count == 2
            if !isOperator, !atoms.contains(where: {
                if case .literal = $0 { return true }
                return false
            }) {
                throw TranscriptQueryError.wildcardOnlyTerm
            }
            tokens.append(Token(atoms: atoms, excluded: excluded, isOperator: isOperator))
        }

        guard tokens.first?.isOperator != true,
              tokens.last?.isOperator != true else {
            throw TranscriptQueryError.incompleteOperator
        }
        var groups: [[Clause]] = [[]]
        var previousWasOperator = false
        for token in tokens {
            if token.isOperator {
                if previousWasOperator { throw TranscriptQueryError.incompleteOperator }
                groups.append([])
                previousWasOperator = true
            } else {
                groups[groups.count - 1].append(Clause(pattern: token.atoms, excluded: token.excluded))
                previousWasOperator = false
            }
        }
        return ParsedQuery(groups: tokens.isEmpty ? [] : groups)
    }
}

private struct CharacterRange: Equatable {
    var lower: Int
    var upper: Int
    var location: Int
    var length: Int
}

private enum Matcher {
    static func match(
        _ query: ParsedQuery,
        in text: String,
        options: TranscriptQueryOptions
    ) -> [CharacterRange]? {
        let characters = Array(text)
        let normalized = characters.map { normalize($0, caseSensitive: options.caseSensitive) }
        var utf16Offsets = [0]
        utf16Offsets.reserveCapacity(characters.count + 1)
        for character in characters {
            utf16Offsets.append(utf16Offsets[utf16Offsets.count - 1] + String(character).utf16.count)
        }
        var successfulRanges: [CharacterRange] = []
        var matchedAGroup = false

        for group in query.groups {
            var groupRanges: [CharacterRange] = []
            var accepted = true
            for clause in group {
                let occurrences = occurrences(
                    of: clause.pattern,
                    in: characters,
                    normalized: normalized,
                    options: options
                )
                if clause.excluded {
                    if !occurrences.isEmpty { accepted = false; break }
                } else if occurrences.isEmpty {
                    accepted = false
                    break
                } else {
                    groupRanges.append(contentsOf: occurrences)
                }
            }
            if accepted {
                matchedAGroup = true
                successfulRanges.append(contentsOf: groupRanges)
            }
        }

        guard matchedAGroup else { return nil }

        let sorted = Set(successfulRanges.map { RangeKey(lower: $0.lower, upper: $0.upper) }).sorted {
            $0.lower != $1.lower ? $0.lower < $1.lower : $0.upper < $1.upper
        }
        var result: [CharacterRange] = []
        var previousEnd = -1
        for key in sorted where key.lower >= previousEnd {
            let location = utf16Offsets[key.lower]
            let end = utf16Offsets[key.upper]
            result.append(CharacterRange(lower: key.lower, upper: key.upper, location: location, length: end - location))
            previousEnd = key.upper
        }
        return result
    }

    private struct RangeKey: Hashable {
        var lower: Int
        var upper: Int
    }

    private static func occurrences(
        of pattern: [PatternAtom],
        in characters: [Character],
        normalized: [String],
        options: TranscriptQueryOptions
    ) -> [CharacterRange] {
        let normalizedPattern = pattern.map { atom -> NormalizedAtom in
            switch atom {
            case let .literal(character): .literal(normalize(character, caseSensitive: options.caseSensitive))
            case .anyOne: .anyOne
            case .anyMany: .anyMany
            }
        }
        var result: [CharacterRange] = []
        var start = 0
        while start < characters.count {
            if let end = firstEnd(pattern: normalizedPattern, text: normalized, start: start), end > start,
               (!options.wholeWord || isWholeWord(characters, start: start, end: end)) {
                result.append(CharacterRange(lower: start, upper: end, location: 0, length: 0))
                start = end
            } else {
                start += 1
            }
        }
        return result
    }

    private enum NormalizedAtom {
        case literal(String)
        case anyOne
        case anyMany
    }

    /// Finds the shortest successful match at a given start using a small NFA.
    /// This avoids recursive wildcard backtracking and its pathological cases.
    private static func firstEnd(pattern: [NormalizedAtom], text: [String], start: Int) -> Int? {
        func closure(_ input: Set<Int>) -> Set<Int> {
            var result = input
            var pending = Array(input)
            while let position = pending.popLast() {
                if position < pattern.count, case .anyMany = pattern[position],
                   result.insert(position + 1).inserted {
                    pending.append(position + 1)
                }
            }
            return result
        }

        var states = closure([0])
        if states.contains(pattern.count) { return start }
        var textIndex = start
        while textIndex < text.count, !states.isEmpty {
            var next: Set<Int> = []
            for position in states where position < pattern.count {
                switch pattern[position] {
                case let .literal(value) where value == text[textIndex]: next.insert(position + 1)
                case .anyOne: next.insert(position + 1)
                case .anyMany: next.insert(position)
                default: break
                }
            }
            textIndex += 1
            states = closure(next)
            if states.contains(pattern.count) { return textIndex }
        }
        return nil
    }

    private static func normalize(_ character: Character, caseSensitive: Bool) -> String {
        let value = String(character)
        return caseSensitive ? value : value.folding(options: [.caseInsensitive], locale: nil)
    }

    private static func isWholeWord(_ characters: [Character], start: Int, end: Int) -> Bool {
        (start == 0 || !isWord(characters[start - 1])) &&
            (end == characters.count || !isWord(characters[end]))
    }

    private static func isWord(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "_" }
    }
}
