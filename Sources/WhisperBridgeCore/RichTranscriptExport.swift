import AppKit
import CoreGraphics
import Foundation
import ZIPFoundation

public enum RichTranscriptExportFormat: String, CaseIterable, Codable, Sendable {
    case txt, md, html, json, csv, xlsx, docx, pdf, srt, vtt, tst
}

public enum RichTranscriptExporter {
    public static func write(_ document: TranscriptDocument, format: RichTranscriptExportFormat, to url: URL) throws {
        switch format {
        case .txt, .md:
            try TranscriptFormatting.renderedSegments(document, compact: false).write(to: url, atomically: true, encoding: .utf8)
        case .html:
            try html(document).write(to: url, atomically: true, encoding: .utf8)
        case .json:
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(document).write(to: url, options: .atomic)
        case .csv:
            try CSVTranscriptCodec.serialize(document).write(to: url, atomically: true, encoding: .utf8)
        case .srt, .vtt:
            try SubtitleCodec.serialize(document.segments, format: format == .srt ? .srt : .vtt).write(to: url, atomically: true, encoding: .utf8)
        case .docx: try writeDOCX(document, to: url)
        case .xlsx: try writeXLSX(document, to: url)
        case .pdf: try writePDF(document, to: url)
        case .tst: throw TranscriptCoreError.invalidSetting("TST export requires the project media URL.")
        }
    }

    public static func html(_ document: TranscriptDocument) -> String {
        let body = document.segments.filter { !$0.isDeleted }.map { segment in
            let speaker = document.speakers.first { $0.id == segment.speakerID }?.name
            let favorite = segment.isFavorite ? " data-favorite=\"true\"" : ""
            return "<section\(favorite)><time>\(escape(TranscriptFormatting.timestamp(segment.start)))</time>" +
                (speaker.map { "<strong>\(escape($0))</strong>" } ?? "") + "<p>\(escape(segment.displayText))</p></section>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html lang="\(escape(document.detectedLanguage ?? "en"))"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width"><title>\(escape(document.title))</title>
        <style>body{font:16px -apple-system,BlinkMacSystemFont,sans-serif;max-width:52rem;margin:3rem auto;padding:0 1.5rem;line-height:1.55}h1{font-size:2rem}section{display:grid;grid-template-columns:7rem 9rem 1fr;gap:1rem;border-top:1px solid #ddd;padding:.8rem 0}time{font-variant-numeric:tabular-nums;color:#555}p{margin:0}@media(max-width:600px){section{grid-template-columns:1fr;gap:.2rem}}</style></head>
        <body><h1>\(escape(document.title))</h1><p>\(escape(document.sourceFilename))</p>\(body)</body></html>
        """
    }

    private static func writeDOCX(_ document: TranscriptDocument, to url: URL) throws {
        let temporary = siblingTemporary(url)
        try? FileManager.default.removeItem(at: temporary)
        let archive: Archive
        do { archive = try Archive(url: temporary, accessMode: .create) }
        catch { throw TranscriptCoreError.invalidSetting("The DOCX container could not be created.") }
        let rows = document.segments.filter { !$0.isDeleted }.map { segment in
            let speaker = document.speakers.first { $0.id == segment.speakerID }?.name ?? ""
            return paragraph("\(TranscriptFormatting.timestamp(segment.start))  \(speaker)  \(segment.displayText)")
        }.joined()
        let documentXML = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?><w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:body>\(paragraph(document.title, style: "Title"))\(rows)<w:sectPr><w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgMar w:top=\"1080\" w:right=\"1080\" w:bottom=\"1080\" w:left=\"1080\"/></w:sectPr></w:body></w:document>"
        try add("<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>", path: "[Content_Types].xml", archive: archive)
        try add("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>", path: "_rels/.rels", archive: archive)
        try add(documentXML, path: "word/document.xml", archive: archive)
        try replace(temporary, at: url)
    }

    private static func writeXLSX(_ document: TranscriptDocument, to url: URL) throws {
        let temporary = siblingTemporary(url)
        try? FileManager.default.removeItem(at: temporary)
        let archive: Archive
        do { archive = try Archive(url: temporary, accessMode: .create) }
        catch { throw TranscriptCoreError.invalidSetting("The XLSX container could not be created.") }
        let headers = ["Start", "End", "Speaker", "Text", "Favorite"]
        let values = [headers] + document.segments.filter { !$0.isDeleted }.map { segment in
            [String(format: "%.3f", segment.start), String(format: "%.3f", segment.end), document.speakers.first { $0.id == segment.speakerID }?.name ?? "", segment.displayText, segment.isFavorite ? "Yes" : "No"]
        }
        let rows = values.enumerated().map { row, values in
            let cells = values.enumerated().map { column, value in "<c r=\"\(columnName(column))\(row + 1)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escape(value))</t></is></c>" }.joined()
            return "<row r=\"\(row + 1)\">\(cells)</row>"
        }.joined()
        try add("<?xml version=\"1.0\"?><Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/worksheets/sheet1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>", path: "[Content_Types].xml", archive: archive)
        try add("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>", path: "_rels/.rels", archive: archive)
        try add("<?xml version=\"1.0\"?><workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets><sheet name=\"Transcript\" sheetId=\"1\" r:id=\"rId1\"/></sheets></workbook>", path: "xl/workbook.xml", archive: archive)
        try add("<?xml version=\"1.0\"?><Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet1.xml\"/></Relationships>", path: "xl/_rels/workbook.xml.rels", archive: archive)
        try add("<?xml version=\"1.0\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetPr><pageSetUpPr fitToPage=\"1\"/></sheetPr><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><cols><col min=\"1\" max=\"2\" width=\"11\" customWidth=\"1\"/><col min=\"3\" max=\"3\" width=\"16\" customWidth=\"1\"/><col min=\"4\" max=\"4\" width=\"50\" customWidth=\"1\"/><col min=\"5\" max=\"5\" width=\"9\" customWidth=\"1\"/></cols><sheetData>\(rows)</sheetData><autoFilter ref=\"A1:E\(values.count)\"/><pageMargins left=\"0.25\" right=\"0.25\" top=\"0.5\" bottom=\"0.5\" header=\"0.2\" footer=\"0.2\"/><pageSetup paperSize=\"9\" orientation=\"landscape\" fitToWidth=\"1\" fitToHeight=\"0\"/></worksheet>", path: "xl/worksheets/sheet1.xml", archive: archive)
        try replace(temporary, at: url)
    }

    private static func writePDF(_ document: TranscriptDocument, to url: URL) throws {
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &mediaBox, nil) else { throw TranscriptCoreError.invalidSetting("The PDF could not be created.") }
        let style = NSMutableParagraphStyle(); style.lineSpacing = 3
        let titleAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.boldSystemFont(ofSize: 22), .foregroundColor: NSColor.black]
        let bodyAttributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.black, .paragraphStyle: style]
        var y: CGFloat = 744
        func page() { context.beginPDFPage(nil); NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false); y = 744 }
        page()
        NSAttributedString(string: document.title, attributes: titleAttributes).draw(in: CGRect(x: 54, y: y - 30, width: 504, height: 30)); y -= 46
        for segment in document.segments where !segment.isDeleted {
            let speaker = document.speakers.first { $0.id == segment.speakerID }?.name ?? ""
            let value = "\(TranscriptFormatting.timestamp(segment.start))  \(speaker)\n\(segment.displayText)"
            let attributed = NSAttributedString(string: value, attributes: bodyAttributes)
            let height = ceil(attributed.boundingRect(with: CGSize(width: 504, height: 10_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 14
            if y - height < 48 { context.endPDFPage(); page() }
            attributed.draw(in: CGRect(x: 54, y: y - height, width: 504, height: height)); y -= height
        }
        context.endPDFPage(); context.closePDF()
    }

    private static func paragraph(_ text: String, style: String? = nil) -> String {
        let property = style.map { "<w:pPr><w:pStyle w:val=\"\($0)\"/></w:pPr>" } ?? ""
        return "<w:p>\(property)<w:r><w:t xml:space=\"preserve\">\(escape(text))</w:t></w:r></w:p>"
    }
    private static func escape(_ value: String) -> String { value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
    private static func columnName(_ index: Int) -> String { String(UnicodeScalar(65 + index)!) }
    private static func siblingTemporary(_ url: URL) -> URL { url.deletingLastPathComponent().appending(path: ".\(url.lastPathComponent).partial-\(UUID().uuidString)") }
    private static func replace(_ temporary: URL, at destination: URL) throws { if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }; try FileManager.default.moveItem(at: temporary, to: destination) }
    private static func add(_ string: String, path: String, archive: Archive) throws {
        let data = Data(string.utf8)
        try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { position, size in data.subdata(in: Int(position)..<Int(position) + size) }
    }
}
