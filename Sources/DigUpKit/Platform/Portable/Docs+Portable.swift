// Word-processor files without the Cocoa text system (Linux, Windows): docx and odt from the XML inside their zip
// (miniz, Vendor/miniz), rtf stripped of its control words. Legacy .doc isn't read here.
#if !canImport(AppKit)
import CMiniz
import Foundation

extension DocExtractor {
    static func richText(of url: URL, type ext: String) throws -> String {
        switch ext {
        case "docx":
            return plainText(fromHTML: asHTML(try Zip.entry("word/document.xml", in: url), paragraphs: ["w:p"],
                                              breaks: ["w:br", "w:cr"], spaces: ["w:tab"]))
        case "odt":
            return plainText(fromHTML: asHTML(try Zip.entry("content.xml", in: url), paragraphs: ["text:p", "text:h"],
                                              breaks: ["text:line-break"], spaces: ["text:tab", "text:s"]))
        case "rtf":
            return RTF.text(try readText(url))
        default:
            throw ExtractError.unreadable("legacy Word (.doc) files aren't read on this system")
        }
    }

    /// Word-processing XML as the little HTML `plainText` reads: paragraph ends become `</p>`, breaks `<br>`, tabs and
    /// spaces a space; every other tag is stripped there.
    static func asHTML(_ xml: String, paragraphs: [String], breaks: [String], spaces: [String]) -> String {
        var text = xml
        for tag in paragraphs { text = text.replacingOccurrences(of: "</\(tag)>", with: "</p>") }
        for tag in breaks {
            text = text.replacingOccurrences(of: "<\(tag)\\b[^>]*/?>", with: "<br>", options: .regularExpression)
        }
        for tag in spaces {
            text = text.replacingOccurrences(of: "<\(tag)\\b[^>]*/?>", with: " ", options: .regularExpression)
        }
        return text
    }
}

/// One entry of a zip file, as text.
enum Zip {
    /// The most an entry may declare (`ZipArchive.maxEntrySize`). The indexer keeps at most 5,000 chunks of a document
    /// (about 9 M characters), so 64 MB of XML is already far more than it can use.
    static let maxEntryBytes = UInt64(ZipArchive.maxEntrySize)

    static func entry(_ name: String, in url: URL) throws -> String {
        String(decoding: try ZipArchive(url).required(name), as: UTF8.self)
    }
}

/// A zip file's entries, through miniz (reading through `FileReader`, so any file name opens). Platform/Apple has the
/// same name.
final class ZipArchive {
    private let reader: FileReader
    private let zip = UnsafeMutablePointer<mz_zip_archive>.allocate(capacity: 1)
    private var open = false

    init(_ url: URL) throws {
        reader = try FileReader(url)
        // miniz reads a bad central directory from a broken or truncated file (a .docx that is really an OLE2
        // compound document — magic D0 CF 11 E0 —, or a zip cut short by a half-synced cloud file) and can crash
        // rather than fail. Reject anything that isn't a well-formed zip before miniz sees it: the local header and,
        // crucially, the end-of-central-directory record ("PK\x05\x06" in the last 64 KiB; a zip without one is
        // truncated, and that's exactly what trips miniz's reader).
        var header = [UInt8](repeating: 0, count: 4)
        guard reader.size >= 22, reader.read(at: 0, into: &header, count: 4) == 4,
              header[0] == 0x50, header[1] == 0x4B else {
            throw ExtractError.unreadable("not a zip file")
        }
        let eocdStart = reader.size > 65_536 ? reader.size - 65_536 : 0
        var tail = [UInt8](repeating: 0, count: Int(reader.size - eocdStart))
        _ = reader.read(at: eocdStart, into: &tail, count: tail.count)
        guard zipHasEndOfCentralDirectory(tail) else {
            throw ExtractError.unreadable("not a zip file (truncated)")
        }
        zip.initialize(to: mz_zip_archive())
        zip.pointee.m_pIO_opaque = reader.opaque
        zip.pointee.m_pRead = { opaque, offset, buffer, count in
            guard let buffer else { return 0 }
            return FileReader.from(opaque).read(at: offset, into: buffer, count: count)
        }
        guard mz_zip_reader_init(zip, reader.size, 0) != 0 else { throw ExtractError.unreadable("not a zip file") }
        open = true
    }

    deinit {
        if open { mz_zip_reader_end(zip) }   // miniz reads through `reader` until here
        zip.deinitialize(count: 1)
        zip.deallocate()
    }

    /// The entry's bytes, or nil when the zip has no such entry. Its declared size is checked first, before anything is
    /// allocated for it: a zip of a few KB can declare gigabytes, and extracting allocates the declared size whole.
    func data(_ name: String) throws -> [UInt8]? {
        let index = mz_zip_reader_locate_file(zip, name, nil, 0)
        guard index >= 0 else { return nil }
        var stat = mz_zip_archive_file_stat()
        guard mz_zip_reader_file_stat(zip, mz_uint(index), &stat) != 0 else {
            throw ExtractError.unreadable("can't read \(name)")
        }
        guard stat.m_uncomp_size <= UInt64(Self.maxEntrySize) else {
            throw ExtractError.unreadable("\(name) is \(stat.m_uncomp_size >> 20) MB, more than is read")
        }
        var size = 0
        guard let bytes = mz_zip_reader_extract_to_heap(zip, mz_uint(index), &size, 0) else {
            throw ExtractError.unreadable("can't read \(name)")
        }
        defer { mz_free(bytes) }
        return Array(UnsafeRawBufferPointer(start: bytes, count: size).bindMemory(to: UInt8.self))
    }
}

/// A zip always ends with its end-of-central-directory record, "PK\x05\x06", the anchor miniz needs to read the central
/// directory. Without it the file is cut short and miniz can crash; a scan of the tail catches that.
private func zipHasEndOfCentralDirectory(_ tail: [UInt8]) -> Bool {
    guard tail.count >= 4 else { return false }
    for i in stride(from: tail.count - 4, through: 0, by: -1) {
        if tail[i] == 0x50, tail[i + 1] == 0x4B, tail[i + 2] == 0x05, tail[i + 3] == 0x06 { return true }
    }
    return false
}

/// Rich Text Format, read for its words: control words dropped (paragraphs and lines kept as line breaks), escapes
/// decoded, destination groups (fonts, colors, styles, info, pictures) skipped. Enough for search.
enum RTF {
    private static let skippedGroups: Set<String> = [
        "fonttbl", "colortbl", "stylesheet", "info", "pict", "header", "footer", "headerl", "headerr", "footerl",
        "footerr", "listtable", "listoverridetable", "rsidtbl", "generator", "themedata", "colorschememapping",
        "datastore", "xmlnstbl", "latentstyles", "pgdsctbl", "filetbl", "revtbl", "mmathPr", "fldinst", "object",
    ]

    static func text(_ rtf: String) -> String {
        let chars = Array(rtf.unicodeScalars)
        var out = String.UnicodeScalarView()
        var i = 0
        var skipDepth = 0        // inside a skipped group: its nesting depth
        var unicodeSkip = 1      // \ucN: characters after \uN to skip
        var pendingSkip = 0
        func isLetter(_ c: Unicode.Scalar) -> Bool { ("a"..."z").contains(c) || ("A"..."Z").contains(c) }
        func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
        while i < chars.count {
            let c = chars[i]
            if skipDepth > 0 {
                if c == "{" { skipDepth += 1 } else if c == "}" { skipDepth -= 1 } else if c == "\\" { i += 1 }
                i += 1
                continue
            }
            switch c {
            case "{":
                var j = i + 1
                if j < chars.count, chars[j] == "\\" {
                    j += 1
                    if j < chars.count, chars[j] == "*" {   // {\* …}: a destination readers may ignore
                        skipDepth = 1
                        i = j + 1
                        continue
                    }
                    var word = ""
                    while j < chars.count, isLetter(chars[j]), word.count < 32 {
                        word.unicodeScalars.append(chars[j])
                        j += 1
                    }
                    if skippedGroups.contains(word) {
                        skipDepth = 1
                        i = j
                        continue
                    }
                }
                i += 1
            case "}":
                i += 1
            case "\\":
                i += 1
                guard i < chars.count else { break }
                let next = chars[i]
                if next == "'" {   // \'hh: a byte in the document's code page (Windows-1252 here)
                    if i + 2 < chars.count, let byte = UInt8(String(String.UnicodeScalarView(chars[(i + 1)...(i + 2)])), radix: 16) {
                        if pendingSkip > 0 { pendingSkip -= 1 } else { out.append(windows1252(byte)) }
                        i += 3
                    } else {
                        i += 1
                    }
                } else if isLetter(next) {
                    var word = "", number = ""
                    var j = i
                    while j < chars.count, isLetter(chars[j]) { word.unicodeScalars.append(chars[j]); j += 1 }
                    if j < chars.count, chars[j] == "-" { number = "-"; j += 1 }
                    while j < chars.count, isDigit(chars[j]) { number.unicodeScalars.append(chars[j]); j += 1 }
                    if j < chars.count, chars[j] == " " { j += 1 }   // the space ending a control word is part of it
                    switch word {
                    case "par", "line", "sect", "page", "row": out.append("\n")
                    case "tab", "cell": out.append("\t")
                    case "emdash": out.append("—")
                    case "endash": out.append("–")
                    case "lquote": out.append("‘")
                    case "rquote": out.append("’")
                    case "ldblquote": out.append("“")
                    case "rdblquote": out.append("”")
                    case "bullet": out.append("•")
                    case "uc": unicodeSkip = Int(number) ?? 1
                    case "u":
                        // \uN is a signed 16-bit value (negative ones wrap); anything past that is a broken file, not a trap.
                        if let value = Int(number), (-65536..<65536).contains(value),
                           let scalar = Unicode.Scalar(UInt32(value < 0 ? value + 65536 : value)) {
                            out.append(scalar)
                        }
                        pendingSkip = unicodeSkip
                    default: break
                    }
                    i = j
                } else {
                    switch next {
                    case "\\", "{", "}": out.append(next)
                    case "~": out.append(" ")
                    case "\n", "\r": out.append("\n")
                    default: break   // \-, \_, \:, \| and other symbols
                    }
                    i += 1
                }
            case "\r", "\n":
                i += 1
            default:
                if pendingSkip > 0 { pendingSkip -= 1 } else { out.append(c) }
                i += 1
            }
        }
        return String(out)
    }

    /// Windows-1252's upper half; the rest is Latin-1.
    private static func windows1252(_ byte: UInt8) -> Unicode.Scalar {
        let specials: [UInt8: UInt32] = [
            0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
            0x88: 0x02C6, 0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018,
            0x92: 0x2019, 0x93: 0x201C, 0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC,
            0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A, 0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
        ]
        return Unicode.Scalar(specials[byte] ?? UInt32(byte)) ?? " "
    }
}
#endif
