import Foundation
import Testing

struct MediaWorkflowTests {
    @Test("Drag and batch import accepts all advertised audio and video formats")
    func supportedFormats() {
        let expected = Set(["mp3", "wav", "m4a", "aac", "flac", "ogg", "opus", "mov", "mp4"])
        #expect(ExternalMediaImporter.supportedExtensions == expected)
        for item in expected {
            #expect(ExternalMediaImporter.supportsImport(URL(fileURLWithPath: "/fixture/media.\(item.uppercased())")))
        }
        #expect(!ExternalMediaImporter.supportsImport(URL(fileURLWithPath: "/fixture/media.txt")))
    }

    @Test("Finder file URL payloads decode for drag and drop")
    func finderFileURLPayload() {
        let expected = URL(fileURLWithPath: "/fixture/recording.m4a")
        let payload = expected.dataRepresentation
        #expect(ExternalMediaImporter.fileURL(from: payload as NSData) == expected)
        #expect(ExternalMediaImporter.fileURL(from: expected as NSURL) == expected)
    }

    @Test("YouTube intake is HTTPS and host restricted")
    func youtubeValidation() {
        #expect(ExternalMediaImporter.isYouTubeURL(URL(string: "https://youtu.be/fixture")!))
        #expect(ExternalMediaImporter.isYouTubeURL(URL(string: "https://www.youtube.com/watch?v=fixture")!))
        #expect(!ExternalMediaImporter.isYouTubeURL(URL(string: "http://youtube.com/watch?v=fixture")!))
        #expect(!ExternalMediaImporter.isYouTubeURL(URL(string: "https://youtube.com.example.test/watch")!))
    }
}
