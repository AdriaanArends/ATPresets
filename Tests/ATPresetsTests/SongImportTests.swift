import AppKit
import CoreText
import Foundation
import Testing
@testable import ATPresets

private func k(_ pc: Int, _ minor: Bool = false) -> SongKey { SongKey(pitchClass: pc, minor: minor) }
private let A = 9, Bb = 10, C = 0, D = 2, Eb = 3, E = 4, Fs = 6, G = 7

/// name → key of every included song.
private func parsed(_ text: String) -> [String] {
    SongListParser.parse(text).filter(\.include).map { s in
        guard let key = s.key else { return "\(s.name) | —" }
        return "\(s.name) | \(key.pitchClass)\(key.minor ? "m" : "")"
    }
}

@Suite("Song list parsing")
struct SongListParserTests {
    @Test("key names: sharps, flats, unicode accidentals, quality words")
    func keys() {
        #expect(SongListParser.parseKey("Am") == k(A, true))
        #expect(SongListParser.parseKey("A") == k(A))
        #expect(SongListParser.parseKey("F#m") == k(Fs, true))
        #expect(SongListParser.parseKey("Gb") == k(Fs))
        #expect(SongListParser.parseKey("B♭") == k(Bb))
        #expect(SongListParser.parseKey("E♭ minor") == k(Eb, true))
        #expect(SongListParser.parseKey("C major") == k(C))
        #expect(SongListParser.parseKey("D Minor") == k(D, true))
        #expect(SongListParser.parseKey("Dmin") == k(D, true))
        #expect(SongListParser.parseKey("CM") == k(C))           // capital M = major
        #expect(SongListParser.parseKey("a-moll") == nil)         // root must be a capital letter
        #expect(SongListParser.parseKey("A-moll") == k(A, true))
        #expect(SongListParser.parseKey("Key: G") == k(G))
        #expect(SongListParser.parseKey("key of E") == k(E))
        #expect(SongListParser.parseKey("(Bb)") == k(Bb))
        #expect(SongListParser.parseKey("Cb") == k(11))           // enharmonic wrap-around
        #expect(SongListParser.parseKey("B#") == k(0))
    }

    @Test("things that are not keys", arguments: ["Am7", "H", "am", "Amazing", "C#m7b5", "G/B", "", "Key"])
    func notKeys(text: String) {
        #expect(SongListParser.parseKey(text) == nil)
    }

    @Test("common separators between song and key")
    func separators() {
        #expect(parsed("""
        Halo - Am
        Royals – D
        Rolling in the Deep — Cm
        Someone Like You | A
        Hello, Fm
        Shallow: G
        Perfect (Ab)
        Skyfall [Cm]
        Bad Guy\tGm
        Thinking Out Loud    D
        """) == [
            "Halo | 9m", "Royals | 2", "Rolling in the Deep | 0m", "Someone Like You | 9", "Hello | 5m",
            "Shallow | 7", "Perfect | 8", "Skyfall | 0m", "Bad Guy | 7m", "Thinking Out Loud | 2",
        ])
    }

    @Test("numbering, bullets, tempo and durations are removed")
    func numbering() {
        #expect(parsed("""
        1. Halo - Am
        02) Royals - D 85 bpm
        3 - Skyfall - Cm
        • Perfect - Ab
        - Bad Guy - Gm (3:14)
        #6 Shallow - G
        """) == ["Halo | 9m", "Royals | 2", "Skyfall | 0m", "Perfect | 8", "Bad Guy | 7m", "Shallow | 7"])
    }

    @Test("song names that begin with a number are kept whole")
    func numericTitles() {
        #expect(parsed("7 Rings - C#m\n22 - G\n99 Problems - Bb") == ["7 Rings | 1m", "22 | 7", "99 Problems | 10"])
    }

    @Test("key written in words, with labels, and in Dutch/German")
    func wordsAndLabels() {
        #expect(parsed("""
        Halo, key: A minor
        Royals (key of D)
        Skyfall - toonsoort Cm
        Perfect - Ab major
        Hallelujah - C dur
        Zombie - E-moll
        """) == ["Halo | 9m", "Royals | 2", "Skyfall | 0m", "Perfect | 8", "Hallelujah | 0", "Zombie | 4m"])
    }

    @Test("key first, then the song")
    func keyFirst() {
        #expect(parsed("Am - Halo\nD\tRoyals\n(Cm) Skyfall") == ["Halo | 9m", "Royals | 2", "Skyfall | 0m"])
    }

    @Test("a single space is enough when most lines end with a key")
    func singleSpaceDocument() {
        #expect(parsed("Halo Am\nRoyals D\nSkyfall Cm\nPlan B Eb") == ["Halo | 9m", "Royals | 2", "Skyfall | 0m", "Plan B | 3"])
    }

    @Test("…but a lone 'Plan B' in a list without keys is a song name, not a key")
    func singleSpaceNoKeys() {
        #expect(parsed("Plan B\nHey Jude\nLet It Be\nI Am") == ["Plan B | —", "Hey Jude | —", "Let It Be | —", "I Am | —"])
    }

    @Test("words that end in a capital A–G are not keys")
    func wordEndings() {
        let all = SongListParser.parse("LOVE\nDISCO - Am\nDANCE")
        #expect(all.map(\.name) == ["LOVE", "DISCO", "DANCE"])
        #expect(all.map(\.key) == [nil, k(A, true), nil])
    }

    @Test("headers are skipped; headings without a key are unticked when most lines have keys")
    func headers() {
        let songs = SongListParser.parse("""
        Song\tKey
        SET 1
        Halo\tAm
        Royals\tD
        ENCORE
        Skyfall\tCm
        """)
        #expect(songs.map(\.name) == ["SET 1", "Halo", "Royals", "ENCORE", "Skyfall"])
        #expect(songs.filter(\.include).map(\.name) == ["Halo", "Royals", "Skyfall"])
    }

    @Test("numbered lines without a key are songs, so they stay ticked")
    func numberedWithoutKey() {
        let songs = SongListParser.parse("SET 1\n1. Halo - Am\n2. Royals - D\n3. Shallow\nENCORE")
        #expect(songs.filter(\.include).map(\.name) == ["Halo", "Royals", "Shallow"])
    }

    @Test("a list without keys keeps every song ticked")
    func noKeys() {
        let songs = SongListParser.parse("Halo\nRoyals\nSkyfall")
        #expect(songs.allSatisfy { $0.include && $0.key == nil } && songs.count == 3)
    }

    @Test("CSV with quotes")
    func csv() {
        #expect(parsed("\"Title\",\"Key\"\n\"Halo\",\"Am\"\n\"Hello, Goodbye\",\"C\"") == ["Halo | 9m", "Hello, Goodbye | 0"])
    }

    @Test("key on the line after the song")
    func alternating() {
        #expect(parsed("Halo\nAm\nRoyals\nD\nSkyfall\nCm") == ["Halo | 9m", "Royals | 2", "Skyfall | 0m"])
    }

    @Test("a column of songs followed by a column of keys is paired up")
    func columns() {
        #expect(parsed("Song\nHalo\nRoyals\nSkyfall\nKey\nAm\nD\nCm") == ["Halo | 9m", "Royals | 2", "Skyfall | 0m"])
    }

    @Test("names keep their inner punctuation; long names are capped")
    func names() {
        #expect(parsed("Halo (Beyoncé cover) - Am") == ["Halo (Beyoncé cover) | 9m"])
        #expect(parsed("Song - Artist - D") == ["Song - Artist | 2"])
        let long = String(repeating: "x", count: 80) + " - C"
        #expect(SongListParser.parse(long).first?.name.count == Preset.maxNameLength)
    }

    @Test("blank lines, punctuation-only lines and Windows line endings are fine")
    func messyText() {
        #expect(parsed("\r\n\r\nHalo - Am\r\n----\r\n  \r\nRoyals - D\r\n") == ["Halo | 9m", "Royals | 2"])
    }

    @Test("page numbers and number-only lines are not songs")
    func pageNumbers() {
        #expect(parsed("Halo - Am\n1\nRoyals - D\n2 / 3\n") == ["Halo | 9m", "Royals | 2"])
    }

    @Test("empty input gives no songs")
    func empty() {
        #expect(SongListParser.parse("").isEmpty)
        #expect(SongListParser.parse("\n\n  \n---").isEmpty)
    }
}

// MARK: - Reading real files

private func tempFile(_ name: String) -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ATPresetsImport-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent(name)
}

private let sampleLines = ["Halo - Am", "Royals - D", "Skyfall - Cm", "Perfect - Ab"]
private let sampleExpected = ["Halo | 9m", "Royals | 2", "Skyfall | 0m", "Perfect | 8"]

/// Draws lines of text as a picture (like a photo or scan of a printed setlist).
private func renderImage(_ lines: [String]) -> CGImage {
    let w = 1400, h = 140 + lines.count * 110
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let font = CTFontCreateWithName("Helvetica" as CFString, 64, nil)
    for (i, line) in lines.enumerated() {
        let attr = NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: CGColor.black])
        ctx.textPosition = CGPoint(x: 80, y: CGFloat(h - 140 - i * 110))
        CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
    }
    return ctx.makeImage()!
}

/// A PDF page with either real text or only a picture of the text (a scan).
private func writePDF(_ lines: [String], to url: URL, scanned: Bool) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    ctx.beginPDFPage(nil)
    if scanned {
        let img = renderImage(lines)
        let hgt = 612 * CGFloat(img.height) / CGFloat(img.width)
        ctx.draw(img, in: CGRect(x: 0, y: 792 - hgt, width: 612, height: hgt))
    } else {
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for (i, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: 72, y: 700 - CGFloat(i) * 28)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font])), ctx)
        }
    }
    ctx.endPDFPage()
    ctx.closePDF()
}

@Suite("Reading song-list files")
struct SongListReaderTests {
    private func songs(_ url: URL) throws -> (songs: [String], ocr: Bool) {
        let r = try SongListReader.read(url)
        return (parsed(r.text), r.usedOCR)
    }

    @Test("plain text (UTF-8 and Windows encodings)")
    func text() throws {
        let u = tempFile("set.txt")
        try sampleLines.joined(separator: "\n").write(to: u, atomically: true, encoding: .utf8)
        #expect(try songs(u).songs == sampleExpected)
        let w = tempFile("set-win.txt")
        try "Beyoncé – Halo - Am\r\nRoyals - D".data(using: .windowsCP1252)!.write(to: w)
        #expect(try songs(w).songs == ["Beyoncé – Halo | 9m", "Royals | 2"])
    }

    @Test("CSV")
    func csv() throws {
        let u = tempFile("set.csv")
        try "Title,Key\nHalo,Am\nRoyals,D".write(to: u, atomically: true, encoding: .utf8)
        #expect(try songs(u).songs == ["Halo | 9m", "Royals | 2"])
    }

    @Test("RTF (as saved by TextEdit or Word)")
    func rtf() throws {
        let u = tempFile("set.rtf")
        let doc = NSAttributedString(string: sampleLines.joined(separator: "\n"))
        try doc.data(from: NSRange(location: 0, length: doc.length),
                     documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: u)
        #expect(try songs(u).songs == sampleExpected)
    }

    @Test("Word .docx")
    func docx() throws {
        let u = tempFile("set.docx")
        let doc = NSAttributedString(string: sampleLines.joined(separator: "\n"))
        try doc.data(from: NSRange(location: 0, length: doc.length),
                     documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]).write(to: u)
        #expect(try songs(u).songs == sampleExpected)
    }

    @Test("PDF with text uses the text directly")
    func pdfText() throws {
        let u = tempFile("set.pdf")
        writePDF(sampleLines, to: u, scanned: false)
        let r = try songs(u)
        #expect(r.songs == sampleExpected && r.ocr == false)
    }

    @Test("scanned PDF (picture only) falls back to text recognition")
    func pdfScanned() throws {
        let u = tempFile("scan.pdf")
        writePDF(sampleLines, to: u, scanned: true)
        let r = try songs(u)
        #expect(r.ocr == true)
        #expect(r.songs == sampleExpected)
    }

    @Test("photo / screenshot (PNG) is read with text recognition, table columns stay on one line")
    func image() throws {
        let u = tempFile("set.png")
        let rep = NSBitmapImageRep(cgImage: renderImage(["Halo          Am", "Royals          D", "Skyfall          Cm"]))
        try rep.representation(using: .png, properties: [:])!.write(to: u)
        let r = try songs(u)
        #expect(r.ocr == true)
        #expect(r.songs == ["Halo | 9m", "Royals | 2", "Skyfall | 0m"])
    }

    @Test("unsupported, unreadable and empty files give a clear error")
    func errors() throws {
        let zip = tempFile("set.zip")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: zip)
        #expect(throws: SongListReader.ReadError.self) { try SongListReader.read(zip) }

        let badPDF = tempFile("bad.pdf")
        try Data("not a pdf".utf8).write(to: badPDF)
        #expect(throws: SongListReader.ReadError.self) { try SongListReader.read(badPDF) }

        let empty = tempFile("empty.txt")
        try "  \n 123 \n".write(to: empty, atomically: true, encoding: .utf8)
        #expect(throws: SongListReader.ReadError.self) { try SongListReader.read(empty) }
    }
}
