import XCTest
@testable import ChessCore

// Gates the UTF-8 byte reader (`PGNCharacters`) under `PGNParser.parseCounted`,
// `scan` and `tokenize` (Fianchetto-c0bfw.1). Tokens, tags and records feed
// stored-game identity in FianchettoKit (canonical move text and content
// keys); a reader that split one text into different characters than `String`
// does, or classed one differently (a combining mark after `(`, CR LF, NBSP,
// U+2028, U+037E which equals `;`), would re-key or re-read stored games.
// Every input must read exactly as `String` iterates it.
final class PGNFastScanTests: XCTestCase {
    private struct Generator {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    private static let pieces: [String] = [
        "1.", "1...", "12.", "e4", "e5", "Nf3", "Nc6", "O-O", "O-O-O", "exd5", "e8=Q+", "Qxf7#", "Rae1!?", "Bb5?!",
        " ", "  ", "\t", "\n", "\r", "\r\n", "\u{0B}", "\u{0C}", "(", ")", "((", "{", "}", "{comment}", "{a}b}",
        ";", "; best Nf3\n", "%", "\n%escape\n", "$1", "$+3", "$-2", "$", "$99999999999999999999", "$x",
        "1-0", "0-1", "1/2-1/2", "*", "½-½", "…", "1…", "e4…", "é", "e\u{0301}", "\u{FEFF}", "\u{00A0}", "\u{2028}",
        "\u{2029}", "\u{0085}", "\u{001C}", "\u{001F}", "\u{0000}", "\u{007F}", "\u{037E}", "\u{212A}", "\u{1FEF}",
        "１", "٣", "\"", "[", "]", "..", "1..", "(\u{0301}", "}\u{0301}", " \u{0301}", "\u{0600}(", "\u{3000}",
        "\u{1F1E6}\u{1F1E8}", "\u{2026}\u{0301}", "[Event \"Ålice\"]",
    ]

    static func corpus(count: Int) -> [String] {
        var generator = Generator(state: 0xFA57)
        var out = ["", " ", "{", "}", "(", ")", ";", "%", "1.", "1. e4 e5 2. Nf3 {unterminated", "%x", "a\n%b\nc"]
        for _ in 0..<count {
            let length = generator.next(24)
            out.append((0..<length).map { _ in pieces[generator.next(pieces.count)] }.joined())
        }
        return out
    }

    /// The characters `PGNCharacters` reads from `text`, or the first way
    /// they differ from `String`'s.
    static func readerDisagreement(_ text: String) -> String? {
        let compared: [UInt8] = Array("(){};%.$[]\"\\K`".utf8)
        let characters = Array(text)
        return PGNCharacters.read(text) { reader -> String? in
            let n = reader.bytes.count
            var offset = 0
            for (index, character) in characters.enumerated() {
                guard offset < n else { return "ended before character \(index)" }
                let (end, kind) = reader.character(at: offset, end: n)
                if end - offset != character.utf8.count { return "character \(index) length" }
                if PGNCharacters.isWhitespace(kind) != character.isWhitespace { return "character \(index) whitespace" }
                if PGNCharacters.isNewline(kind) != character.isNewline { return "character \(index) newline" }
                if (kind == PGNCharacters.ellipsis) != (character == "\u{2026}") { return "character \(index) ellipsis" }
                for ascii in compared where (kind == ascii) != (character == Character(Unicode.Scalar(ascii))) {
                    return "character \(index) vs \(Unicode.Scalar(ascii))"
                }
                offset = end
            }
            if offset != n { return "read past the last character" }
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            if reader.lines().map({ reader.string($0) }) != lines.map(String.init) { return "lines" }
            return nil
        }
    }

    func testByteReaderReadsTheCharactersStringDoesOnAnAdversarialCorpus() {
        var mismatches: [String] = []
        for text in Self.corpus(count: 40_000) where Self.readerDisagreement(text) != nil {
            mismatches.append(text)
        }
        XCTAssertEqual(mismatches.count, 0, "\(mismatches.prefix(10).map { "\(String(reflecting: $0)): \(Self.readerDisagreement($0)!)" })")
    }

    /// Set PGN_FAST_SCAN_CORPUS to a directory to check every *.pgn, *.json
    /// and *.txt file's text (and each JSON string value).
    func testByteReaderMatchesOnAnExternalCorpus() throws {
        guard let root = ProcessInfo.processInfo.environment["PGN_FAST_SCAN_CORPUS"] else {
            throw XCTSkip("Set PGN_FAST_SCAN_CORPUS to a directory of PGN, JSON or text files to run this check.")
        }
        var checked = 0, mismatches = 0
        let enumerator = FileManager.default.enumerator(atPath: root)
        while let path = enumerator?.nextObject() as? String {
            guard ["pgn", "json", "txt"].contains((path as NSString).pathExtension) else { continue }
            guard let data = FileManager.default.contents(atPath: root + "/" + path),
                  let text = String(data: data, encoding: .utf8) else { continue }
            var inputs = [text]
            if path.hasSuffix(".json"), let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
                func walk(_ value: Any) {
                    if let string = value as? String { inputs.append(string) }
                    else if let array = value as? [Any] { array.forEach(walk) }
                    else if let object = value as? [String: Any] { object.values.forEach(walk) }
                }
                walk(json)
            }
            for input in inputs {
                checked += 1
                if Self.readerDisagreement(input) != nil { mismatches += 1 }
            }
        }
        print("PGN_FAST_SCAN_EXTERNAL checked=\(checked) mismatches=\(mismatches)")
        XCTAssertEqual(mismatches, 0)
    }
}
