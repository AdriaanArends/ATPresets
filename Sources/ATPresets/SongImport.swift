import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers
import Vision

// MARK: - Data

/// A musical key read from a song list: pitch class (0 = C … 11 = B) and major/minor.
struct SongKey: Equatable, Hashable, Sendable {
    var pitchClass: Int
    var minor: Bool
}

/// One line of an imported song list, as shown in the review sheet.
struct ImportedSong: Identifiable, Equatable {
    var id = UUID()
    var name: String
    var key: SongKey?
    var include = true
    /// The text it came from (shown small in the review sheet).
    var line: String
}

enum ImportTarget: Hashable {
    /// Added at the end of the current setlist.
    case currentSetlist
    /// A new setlist named after the file, which becomes the current one.
    case newSetlist
    /// Only into All Presets.
    case libraryOnly
}

/// A file being imported: what was found, and how it should be added.
struct SongImport: Identifiable {
    var id = UUID()
    var fileName: String
    var songs: [ImportedSong]
    /// true = text was read with text recognition (photo / scan) — worth double-checking names.
    var usedOCR: Bool
    /// Where the songs go.
    var target: ImportTarget = .currentSetlist
    /// Whose songs these are ("" = not set). Every new preset gets it.
    var artist = ""
    /// Preset whose other settings (retune speed, humanize, …) the new presets copy; nil = defaults.
    var templateID: UUID?

    var includedCount: Int { songs.filter { $0.include && !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }.count }
}

// MARK: - Parsing (pure, unit-tested)

enum SongListParser {
    /// Pitch class of a note name like "C", "F#", "Bb", "E♭" (nil if it isn't one).
    static func pitchClass(of note: String) -> Int? {
        let s = note.trimmingCharacters(in: .whitespaces)
        guard let root = s.first, let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][String(root)] else { return nil }
        switch s.dropFirst() {
        case "": return base
        case "#", "♯": return (base + 1) % 12
        case "b", "♭": return (base + 11) % 12
        default: return nil
        }
    }

    // Root (capital letter, so "a"/"am" as ordinary words never count) + accidental + optional quality.
    private static let keyCore = #"([A-G])([#♯b♭]?)(?:\s?-?((?i:major|majeur|maj|dur|minor|mineur|min|moll)|M|m))?"#
    private static let keyLabel = #"(?:(?i:key|toonsoort|tonart)(?:\s+(?i:of))?\s*[:=]?\s*)"#
    private static let trailingRegex = try! NSRegularExpression(pattern: "\(keyLabel)?\(keyCore)$")
    private static let leadingRegex = try! NSRegularExpression(pattern: "^\(keyLabel)?\(keyCore)(?=$|[\\s|,;:\\-–—/)\\]])")
    private static let noiseRegexes = [
        try! NSRegularExpression(pattern: #"\b\d{2,3}\s?(?i:bpm)\b"#),        // tempo
        try! NSRegularExpression(pattern: #"\b\d{1,2}:\d{2}\b"#),              // durations 3:45
        try! NSRegularExpression(pattern: #"[(\[]\s*[)\]]"#),                  // brackets left empty
    ]
    private static let numbering = try! NSRegularExpression(
        pattern: #"^\s*(?:[•·*●▪◦‣>]+|[-–—]\s|\d{1,3}\s*[.)\]:]|\d{1,3}\s+[-–—]|#\d{1,3}\s)\s*"#)
    private static let delimiters = CharacterSet(charactersIn: "\t|-–—,;:([/")
    private static let headerWords: Set<String> = [
        "song", "songs", "title", "titel", "titles", "key", "keys", "toonsoort", "tonart", "setlist", "set list",
        "songlist", "song list", "song key", "title key", "songs key", "nr", "#",
    ]

    private static func key(from m: NSTextCheckingResult, in s: NSString) -> SongKey? {
        guard let pc = pitchClass(of: s.substring(with: m.range(at: 1)) + s.substring(with: m.range(at: 2))) else { return nil }
        var minor = false
        if m.range(at: 3).location != NSNotFound {
            let q = s.substring(with: m.range(at: 3))
            minor = q == "m" || ["min", "minor", "mineur", "moll"].contains(q.lowercased())
        }
        return SongKey(pitchClass: pc, minor: minor)
    }

    /// A whole cell/line that is only a key ("Am", "F# minor", "Key: Bb").
    static func parseKey(_ text: String) -> SongKey? {
        var s = text.trimmingCharacters(in: .whitespaces)
        if (s.hasPrefix("(") && s.hasSuffix(")")) || (s.hasPrefix("[") && s.hasSuffix("]")) {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        let ns = s as NSString
        guard let m = trailingRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              m.range.location == 0 else { return nil }
        return key(from: m, in: ns)
    }

    /// How sure we are that a key belongs to the line: "strong" = set off by a tab, 2+ spaces,
    /// a dash, bar, comma, colon, brackets or the word "key"; "weak" = just one space ("Plan B").
    struct Candidate { var name: String; var key: SongKey; var strong: Bool }

    static func trailingKey(_ line: String) -> Candidate? {
        var s = line.trimmingCharacters(in: .whitespaces)
        var bracketed = false
        if let last = s.last, last == ")" || last == "]" {
            s.removeLast(); bracketed = true
            s = s.trimmingCharacters(in: .whitespaces)
        }
        let ns = s as NSString
        guard let m = trailingRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              let k = key(from: m, in: ns) else { return nil }
        let prefix = ns.substring(to: m.range.location)
        if let c = prefix.unicodeScalars.last, CharacterSet.letters.union(.decimalDigits).contains(c) {
            return nil   // the "key" is the end of a word ("LOVE", "Dance")
        }
        let labelled = ns.substring(with: m.range).first.map { !"ABCDEFG".contains($0) } ?? false
        let trimmed = prefix.trimmingCharacters(in: .whitespaces)
        let gap = prefix.reversed().prefix { $0 == " " || $0 == "\t" }.count
        let strong = labelled || prefix.hasSuffix("\t") || gap >= 2
            || (trimmed.unicodeScalars.last.map { delimiters.contains($0) } ?? true)
            || (bracketed && trimmed.contains(where: { $0 == "(" || $0 == "[" }))
        let name = trimmed.trimmingCharacters(in: delimiters.union(.whitespaces))
        return Candidate(name: name, key: k, strong: strong)
    }

    static func leadingKey(_ line: String) -> Candidate? {
        var s = line.trimmingCharacters(in: .whitespaces)
        var bracketed = false
        if let first = s.first, first == "(" || first == "[" { s.removeFirst(); bracketed = true }
        let ns = s as NSString
        guard let m = leadingRegex.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)),
              let k = key(from: m, in: ns) else { return nil }
        let rest = ns.substring(from: m.range.location + m.range.length)
        let gap = rest.prefix { $0 == " " || $0 == "\t" }.count
        let trimmed = rest.trimmingCharacters(in: .whitespaces)
        let strong = bracketed || rest.hasPrefix("\t") || gap >= 2
            || (trimmed.unicodeScalars.first.map { CharacterSet(charactersIn: "|-–—,;:/)]").contains($0) } ?? true)
        let name = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "|-–—,;:/)]").union(.whitespaces))
        return Candidate(name: name, key: k, strong: strong)
    }

    static func isNumbered(_ raw: String) -> Bool {
        numbering.firstMatch(in: raw, range: NSRange(location: 0, length: (raw as NSString).length)) != nil
            && raw.trimmingCharacters(in: .whitespaces).first?.isNumber == true
    }

    private static func clean(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\u{00A0}", with: " ").replacingOccurrences(of: "\"", with: "")
        for r in noiseRegexes {
            s = r.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: "")
        }
        s = s.trimmingCharacters(in: .whitespaces)
        let unnumbered = numbering.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length),
                                                            withTemplate: "").trimmingCharacters(in: .whitespaces)
        // "22 - G" is the song "22" in G, not item 22 of a list: keep the number when only a key would be left.
        if parseKey(unnumbered) != nil, parseKey(s) == nil { return s }
        return unnumbered
    }

    private static func isHeader(_ s: String) -> Bool {
        let words = s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted.subtracting(CharacterSet(charactersIn: "#")))
            .filter { !$0.isEmpty }
        return !words.isEmpty && (headerWords.contains(words.joined(separator: " ")) || words.allSatisfy { headerWords.contains($0) })
    }

    /// Turns the text of a song list into songs. Lines are read one by one; the document as a whole
    /// decides whether a key separated by only one space counts (it does when most lines end that way).
    static func parse(_ text: String) -> [ImportedSong] {
        struct Line { var raw: String; var text: String; var keyOnly: SongKey?; var end: Candidate?; var start: Candidate? }
        var numberedSongs = Set<Int>()   // indexes into `songs`
        var lines: [Line] = []
        for raw in text.components(separatedBy: .newlines) {
            let t = clean(raw)
            guard t.rangeOfCharacter(from: .letters) != nil, !isHeader(t) else { continue }   // skips page numbers too
            if let k = parseKey(t) {
                lines.append(Line(raw: raw, text: t, keyOnly: k))
            } else {
                lines.append(Line(raw: raw, text: t, end: trailingKey(t), start: leadingKey(t)))
            }
        }
        let content = lines.filter { $0.keyOnly == nil }
        let mostlyEnd = content.count >= 2 && Double(content.filter { $0.end != nil }.count) >= 0.6 * Double(content.count)
        let mostlyStart = content.count >= 2 && Double(content.filter { $0.start != nil }.count) >= 0.6 * Double(content.count)

        // Keys on their own lines: either right after each song (alternating), or a whole column of keys
        // after a column of names — two key-only lines in a row means the latter.
        let keyColumn = zip(lines, lines.dropFirst()).contains { $0.keyOnly != nil && $1.keyOnly != nil }

        var songs: [ImportedSong] = []
        var pendingKeys: [(key: SongKey, line: String)] = []
        var lastWasSongWithoutKey = false
        for l in lines {
            if let k = l.keyOnly {
                // "Song" on one line and its key on the next.
                if !keyColumn, lastWasSongWithoutKey, !songs.isEmpty {
                    songs[songs.count - 1].key = k
                    songs[songs.count - 1].line += "  ·  " + l.raw.trimmingCharacters(in: .whitespaces)
                } else {
                    pendingKeys.append((k, l.raw.trimmingCharacters(in: .whitespaces)))
                }
                lastWasSongWithoutKey = false
                continue
            }
            var name = l.text, key: SongKey?
            if let c = l.end, c.strong || mostlyEnd, !c.name.isEmpty { name = c.name; key = c.key }
            else if let c = l.start, c.strong || mostlyStart, !c.name.isEmpty { name = c.name; key = c.key }
            name = name.trimmingCharacters(in: delimiters.union(.whitespaces))
            guard !name.isEmpty else { continue }
            if isNumbered(l.raw) { numberedSongs.insert(songs.count) }
            songs.append(ImportedSong(name: Preset.clampName(name), key: key, line: l.raw.trimmingCharacters(in: .whitespaces)))
            lastWasSongWithoutKey = key == nil
        }
        // A column of names followed by a column of keys: pair them up when the counts match.
        let missing = songs.indices.filter { songs[$0].key == nil }
        if !pendingKeys.isEmpty, pendingKeys.count == missing.count {
            for (i, k) in zip(missing, pendingKeys) { songs[i].key = k.key; songs[i].line += "  ·  " + k.line }
        }
        // Lines without a key are probably headings ("SET 1", "Encore") when most lines have a key, or
        // when the songs are numbered and the line isn't. Numbered lines are always songs.
        let keyed = songs.filter { $0.key != nil }.count
        let usesNumbering = numberedSongs.count >= 2
        if (keyed > 0 && keyed * 2 >= songs.count) || usesNumbering {
            for i in songs.indices where songs[i].key == nil && !numberedSongs.contains(i) { songs[i].include = false }
        }
        return songs
    }
}

// MARK: - Reading files

enum SongListReader {
    struct Result { var text: String; var usedOCR: Bool }

    enum ReadError: LocalizedError {
        case unsupported(String), unreadable(String), empty(String)
        var errorDescription: String? {
            switch self {
            case .unsupported(let n): return "“\(n)” isn't a file type that can be imported. Use a text, Word, RTF, CSV, PDF or image file."
            case .unreadable(let n): return "“\(n)” could not be read."
            case .empty(let n): return "No text was found in “\(n)”."
            }
        }
    }

    static var supportedTypes: [UTType] {
        var t: [UTType] = [PresetExportFile.contentType, .plainText, .text, .commaSeparatedText, .tabSeparatedText, .utf8PlainText, .rtf, .rtfd,
                           .html, .pdf, .image]
        for ext in ["docx", "doc", "odt", "md", "markdown"] {
            if let u = UTType(filenameExtension: ext) { t.append(u) }
        }
        return t
    }

    /// Reads the text of a song-list file. Blocking (text recognition can take a moment) — call off the main thread.
    static func read(_ url: URL) throws -> Result {
        let name = url.lastPathComponent
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType) ?? UTType(filenameExtension: url.pathExtension)
        guard let type else { throw ReadError.unsupported(name) }

        let result: Result
        if type.conforms(to: .pdf) {
            result = try readPDF(url)
        } else if type.conforms(to: .image) {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ReadError.unreadable(name) }
            result = Result(text: try recognizeText(img), usedOCR: true)
        } else if type.conforms(to: .rtf) || type.conforms(to: .rtfd) || type.conforms(to: .html)
                    || ["docx", "doc", "odt"].contains(url.pathExtension.lowercased()) {
            guard let s = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else { throw ReadError.unreadable(name) }
            result = Result(text: s.string, usedOCR: false)
        } else if type.conforms(to: .text) || type.conforms(to: .plainText) || type.conforms(to: .commaSeparatedText) {
            var enc = String.Encoding.utf8
            guard let s = (try? String(contentsOf: url, usedEncoding: &enc)) ?? (try? String(contentsOf: url, encoding: .windowsCP1252))
            else { throw ReadError.unreadable(name) }
            result = Result(text: s, usedOCR: false)
        } else {
            throw ReadError.unsupported(name)
        }
        guard result.text.rangeOfCharacter(from: .letters) != nil else { throw ReadError.empty(name) }
        return result
    }

    /// PDFs made from a document carry text; scans don't. Use the text when it yields songs with keys,
    /// otherwise (or when it has no text at all) read the rendered pages with text recognition.
    private static func readPDF(_ url: URL) throws -> Result {
        guard let doc = PDFDocument(url: url) else { throw ReadError.unreadable(url.lastPathComponent) }
        let pages = (0..<doc.pageCount).compactMap { doc.page(at: $0) }
        let text = pages.compactMap(\.string).joined(separator: "\n")
        let fromText = SongListParser.parse(text)
        let keyedText = fromText.filter { $0.key != nil }.count
        if !fromText.isEmpty, keyedText * 2 >= fromText.count { return Result(text: text, usedOCR: false) }

        var ocr: [String] = []
        for page in pages {
            let box = page.bounds(for: .mediaBox)
            let scale = min(3, 2400 / max(box.width, box.height, 1))
            let img = page.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil), let t = try? recognizeText(cg) {
                ocr.append(t)
            }
        }
        let ocrText = ocr.joined(separator: "\n")
        let keyedOCR = SongListParser.parse(ocrText).filter { $0.key != nil }.count
        return keyedOCR > keyedText ? Result(text: ocrText, usedOCR: true) : Result(text: text, usedOCR: false)
    }

    /// Text recognition (Vision). Pieces of text on the same row (e.g. table cells) are joined with a tab,
    /// so "Song" and "Am" in two columns stay together as one line.
    static func recognizeText(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false   // would "fix" keys like F#m and song titles
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let items = (request.results ?? []).compactMap { o -> (text: String, box: CGRect)? in
            o.topCandidates(1).first.map { ($0.string, o.boundingBox) }
        }.sorted { $0.box.midY > $1.box.midY }

        var rows: [[(text: String, box: CGRect)]] = []
        for item in items {
            if let last = rows.last?.last,
               abs(item.box.midY - last.box.midY) < min(item.box.height, last.box.height) * 0.6 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: "\t") }
            .joined(separator: "\n")
    }
}
