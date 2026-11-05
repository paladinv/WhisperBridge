import Foundation
import XCTest

final class NemotronEngineTests: XCTestCase {
    func testPinnedCLIWordsAndSpeakerLabels() throws {
        let data = Data(#"{"text":"Hello, world!","languages":["en"],"words":[{"word":"Hello","start":0.2,"end":0.5,"speaker":1},{"word":"world","start":0.6,"end":0.9,"speaker":2}]}"#.utf8)
        let result = try NemotronEngine.parse(data, diarize: true, wordTimestamps: true)
        XCTAssertEqual(result.text, "Hello, world!")
        XCTAssertEqual(result.detectedLanguage, "en")
        XCTAssertEqual(result.segments.count, 2)
        XCTAssertEqual(result.segments[0].speaker, "Speaker 1")
        XCTAssertEqual(result.segments[1].speaker, "Speaker 2")
        XCTAssertEqual(result.segments[0].start, 0.2)
        XCTAssertEqual(result.segments[1].end, 0.9)
    }

    func testUnavailableAlignmentKeepsTranscriptWithoutFabricatedTimes() throws {
        let data = Data(#"{"text":"Recognized speech.","languages":["und"],"words":[]}"#.utf8)
        let result = try NemotronEngine.parse(data, diarize: true, wordTimestamps: true)
        XCTAssertEqual(result.text, "Recognized speech.")
        XCTAssertNil(result.detectedLanguage)
        XCTAssertTrue(result.segments.isEmpty)
    }

    func testMismatchedAlignmentKeepsTranscriptWithoutFabricatedTimes() throws {
        let data = Data(#"{"text":"Hello, world!","languages":["en"],"words":[{"word":"Hello","start":0.2,"end":0.5,"speaker":1},{"word":"missing","start":0.6,"end":0.9,"speaker":1}]}"#.utf8)
        let result = try NemotronEngine.parse(data, diarize: true, wordTimestamps: true)
        XCTAssertEqual(result.text, "Hello, world!")
        XCTAssertTrue(result.segments.isEmpty)
    }
}
