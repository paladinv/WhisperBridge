import Foundation
import Testing
import ZIPFoundation
@testable import WhisperBridgeCore

struct ExportTests {
    @Test("Rich exports preserve transcript text")
    func richFormats() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: ".codex-artifacts/test-runtime/exports", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let document = TranscriptDocument(title: "Interview", sourceFilename: "source.wav", duration: 2, modelID: "test", segments: [TranscriptSegment(start: 0, end: 2, rawText: "Hello & welcome", isFavorite: true)])
        for format in [RichTranscriptExportFormat.html, .docx, .xlsx, .pdf] {
            let url = root.appending(path: "transcript.\(format.rawValue)")
            try RichTranscriptExporter.write(document, format: format, to: url)
            #expect((try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0)
        }
        #expect(try String(contentsOf: root.appending(path: "transcript.html"), encoding: .utf8).contains("Hello &amp; welcome"))
        let docx = try Archive(url: root.appending(path: "transcript.docx"), accessMode: .read)
        #expect(docx["word/document.xml"] != nil)
        let xlsx = try Archive(url: root.appending(path: "transcript.xlsx"), accessMode: .read)
        #expect(xlsx["xl/worksheets/sheet1.xml"] != nil)
    }
}
