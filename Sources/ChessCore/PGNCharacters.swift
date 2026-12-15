// MARK: - PGN text as UTF-8 bytes, read one Character at a time
//
// PGN's grammar is ASCII, but the readers were written over `Character`, and
// stored-game identity depends on exactly what they read: a combining mark
// after `(` makes it part of a word, `\r\n` is one newline, U+037E GREEK
// QUESTION MARK is canonically `;` and so opens a comment, and NBSP or U+2028
// separate words. Building a `Character` and asking its Unicode properties for
// every byte of every game is most of the cost of reading a PGN.
//
// `PGNCharacters` walks the UTF-8 bytes and yields the same characters the
// `String` does. A character that is one ASCII byte is decided from that byte
// alone: an ASCII byte followed by another ASCII byte (other than CR LF), or by
// the end of the text, is always a whole character, and nothing but itself is
// canonically equal to it. Every other character (anything non-ASCII, CR LF,
// an ASCII byte followed by a combining mark) is read through the `String`,
// so non-ASCII text in comments, tag values and words passes through as it
// always has.

struct PGNCharacters {
    /// The text's UTF-8 bytes.
    let bytes: UnsafeBufferPointer<UInt8>
    /// The same text, for characters that are not one ASCII byte.
    let text: Substring

    /// The kind of a newline character that is not one byte (CR LF, U+0085,
    /// U+2028, U+2029). Single-byte newlines are their own byte, 0x0A...0x0D.
    static let newline: UInt8 = 0x0A
    /// The kind of a whitespace character that is neither one byte nor a
    /// newline (NBSP, U+3000, a space followed by a combining mark, …).
    static let space: UInt8 = 0x20
    /// The kind of U+2026 HORIZONTAL ELLIPSIS.
    static let ellipsis: UInt8 = 0x80
    /// The kind of every other character that is not one ASCII byte.
    static let other: UInt8 = 0xFF

    /// `Character.isWhitespace` for a kind.
    @inline(__always)
    static func isWhitespace(_ kind: UInt8) -> Bool { kind == 0x20 || (kind >= 0x09 && kind <= 0x0D) }

    /// `Character.isNewline` for a kind.
    @inline(__always)
    static func isNewline(_ kind: UInt8) -> Bool { kind >= 0x0A && kind <= 0x0D }

    /// Runs `body` over `string`'s bytes.
    static func read<R>(_ string: Substring, _ body: (PGNCharacters) -> R) -> R {
        if let result = string.utf8.withContiguousStorageIfAvailable({ body(PGNCharacters(bytes: $0, text: string)) }) {
            return result
        }
        var native = String(string)
        native.makeContiguousUTF8()
        let text = native[...]
        if let result = text.utf8.withContiguousStorageIfAvailable({ body(PGNCharacters(bytes: $0, text: text)) }) {
            return result
        }
        return Array(text.utf8).withUnsafeBufferPointer { body(PGNCharacters(bytes: $0, text: text)) }
    }

    static func read<R>(_ string: String, _ body: (PGNCharacters) -> R) -> R {
        read(string[...], body)
    }

    /// The character that starts at byte `i` and ends at or before `end`:
    /// where it ends, and its kind. `i` must start a character and `end` must
    /// end one, as every offset this type hands out does.
    ///
    /// A character that is one ASCII byte has that byte as its kind. Any other
    /// character has the kind of the ASCII character it is canonically equal
    /// to (only `;`, `K` and `` ` `` have such twins), or else ``newline``,
    /// ``space``, ``ellipsis`` or ``other``.
    @inline(__always)
    func character(at i: Int, end: Int) -> (end: Int, kind: UInt8) {
        let byte = bytes[i]
        let next = i + 1
        if byte < 0x80 {
            if next == end { return (next, byte) }
            let following = bytes[next]
            if following < 0x80 {
                if byte == 0x0D && following == 0x0A { return (next + 1, Self.newline) }
                return (next, byte)
            }
        }
        return slowCharacter(at: i, end: end)
    }

    @inline(never)
    private func slowCharacter(at i: Int, end: Int) -> (end: Int, kind: UInt8) {
        let utf8 = text.utf8
        let lower = utf8.index(utf8.startIndex, offsetBy: i)
        let upper = utf8.index(utf8.startIndex, offsetBy: end)
        let slice = text[lower..<upper]
        let character = slice[slice.startIndex]
        let after = slice.index(after: slice.startIndex)
        return (i + utf8.distance(from: lower, to: after), Self.kind(of: character))
    }

    static func kind(of character: Character) -> UInt8 {
        if character.isNewline { return newline }
        if character.isWhitespace { return space }
        let scalars = character.unicodeScalars
        // A character canonically equal to one scalar is one scalar: either
        // that scalar or a singleton decomposition to it, and every singleton
        // is a full composition exclusion.
        guard scalars.count == 1, let scalar = scalars.first else { return other }
        if scalar.value < 0x80 { return UInt8(scalar.value) }
        if scalar == "\u{2026}" { return ellipsis }
        if scalar.properties.isFullCompositionExclusion {
            if character == "\u{2026}" { return ellipsis }
            for ascii in UInt8(0x21)...UInt8(0x7E) where character == Character(Unicode.Scalar(ascii)) {
                return ascii
            }
        }
        return other
    }

    /// The text of bytes `range` (which start and end characters).
    @inline(__always)
    func string(_ range: Range<Int>) -> String {
        String(decoding: UnsafeBufferPointer(rebasing: bytes[range]), as: UTF8.self)
    }

    /// The text of bytes `range` as a slice of ``text``.
    func substring(_ range: Range<Int>) -> Substring {
        let utf8 = text.utf8
        return text[utf8.index(utf8.startIndex, offsetBy: range.lowerBound)..<utf8.index(utf8.startIndex, offsetBy: range.upperBound)]
    }

    /// Whether every byte in `range` is ASCII.
    @inline(__always)
    func isASCII(_ range: Range<Int>) -> Bool {
        for index in range where bytes[index] >= 0x80 { return false }
        return true
    }

    /// The end of the run of whitespace characters from `i`.
    @inline(__always)
    func skipWhitespace(from i: Int, end: Int) -> Int {
        var i = i
        while i < end {
            let (next, kind) = character(at: i, end: end)
            guard Self.isWhitespace(kind) else { break }
            i = next
        }
        return i
    }

    /// The byte ranges of `split(omittingEmptySubsequences: false,
    /// whereSeparator: \.isNewline)`: a newline character is one of
    /// U+000A...U+000D, U+0085, U+2028, U+2029, or CR LF, and none ever joins
    /// a neighbouring character.
    func lines() -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        var i = 0
        let n = bytes.count
        while i < n {
            let byte = bytes[i]
            var separator = 0
            if byte >= 0x0A && byte <= 0x0D {
                separator = byte == 0x0D && i + 1 < n && bytes[i + 1] == 0x0A ? 2 : 1
            } else if byte == 0xC2, i + 1 < n, bytes[i + 1] == 0x85 {
                separator = 2
            } else if byte == 0xE2, i + 2 < n, bytes[i + 1] == 0x80, bytes[i + 2] == 0xA8 || bytes[i + 2] == 0xA9 {
                separator = 3
            }
            if separator > 0 {
                lines.append(start..<i)
                i += separator
                start = i
            } else {
                i += 1
            }
        }
        lines.append(start..<n)
        return lines
    }
}

/// One movetext word. An all-ASCII word is read from its bytes; any other
/// word by `PGNParser`'s `String` readers, as before. In ASCII a byte is a
/// character, `Character.isNumber` is exactly the ASCII digits, and no other
/// character equals `.`, `…` or `$`, so both readings agree.
struct MoveTextWord {
    private let ascii: UnsafeBufferPointer<UInt8>?
    private let text: String?

    /// An all-ASCII word: bytes `range` of `characters`.
    init(_ characters: PGNCharacters, _ range: Range<Int>) {
        ascii = UnsafeBufferPointer(rebasing: characters.bytes[range])
        text = nil
    }

    init(_ word: String) {
        ascii = nil
        text = word
    }

    @inline(__always)
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    /// The count of leading ASCII digits.
    private static func digitCount(_ bytes: UnsafeBufferPointer<UInt8>) -> Int {
        var count = 0
        while count < bytes.count, isDigit(bytes[count]) { count += 1 }
        return count
    }

    var string: String {
        if let ascii { return String(decoding: ascii, as: UTF8.self) }
        return text!
    }

    /// `PGNParser.writtenMovePosition(_:)`.
    var writtenMovePosition: Int? {
        guard let bytes = ascii else { return PGNParser.writtenMovePosition(text!) }
        let digits = Self.digitCount(bytes)
        guard digits > 0 else { return nil }
        guard digits == bytes.count || bytes[digits] == 0x2E else { return nil }
        var number = 0
        for index in 0..<digits {
            let (times, overflow) = number.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = times.addingReportingOverflow(Int(bytes[index] - 0x30))
            if overflow || overflow2 { return Int.max }
            number = sum
        }
        guard number > 0, number <= Int.max / 2 else { return Int.max }
        var marks = 0
        while digits + marks < bytes.count, bytes[digits + marks] == 0x2E { marks += 1 }
        return 2 * (number - 1) + (marks >= 2 ? 1 : 0)
    }

    /// `word.allSatisfy { $0.isNumber || $0 == "." }`.
    var isDigitsAndDots: Bool {
        guard let bytes = ascii else { return text!.allSatisfy { $0.isNumber || $0 == "." } }
        return bytes.allSatisfy { Self.isDigit($0) || $0 == 0x2E }
    }

    /// The marks after the move number are exactly `..`.
    var hasTwoDotMarks: Bool {
        guard let bytes = ascii else {
            let rest = text!.drop(while: { $0.isASCII && $0.isNumber })
            return rest.prefix(while: { $0 == "." || $0 == "\u{2026}" }) == ".."
        }
        let digits = Self.digitCount(bytes)
        var marks = 0
        while digits + marks < bytes.count, bytes[digits + marks] == 0x2E { marks += 1 }
        return marks == 2
    }

    /// The number of a `$n` word that `Int` reads.
    var nag: Int? {
        guard let bytes = ascii else {
            let word = text!
            return word.hasPrefix("$") ? Int(word.dropFirst()) : nil
        }
        guard bytes.first == 0x24 /* $ */ else { return nil }
        return Int(String(decoding: UnsafeBufferPointer(rebasing: bytes.dropFirst()), as: UTF8.self))
    }

    /// `PGNParser.isResult(_:)`.
    var isResult: Bool {
        guard let bytes = ascii else { return PGNParser.isResult(text!) }
        switch bytes.count {
        case 1: return bytes[0] == 0x2A
        case 3: return (bytes[0] == 0x31 && bytes[1] == 0x2D && bytes[2] == 0x30)
            || (bytes[0] == 0x30 && bytes[1] == 0x2D && bytes[2] == 0x31)
        case 7: return bytes.elementsEqual("1/2-1/2".utf8)
        default: return false
        }
    }

    /// The bytes `PGNParser.stripMoveNumberPrefix(_:)` removes: a move
    /// number and the dots after it, or nothing.
    var moveNumberPrefixByteCount: Int {
        guard let bytes = ascii else {
            let word = text!
            return word.utf8.count - PGNParser.stripMoveNumberPrefix(word).utf8.count
        }
        let digits = Self.digitCount(bytes)
        var end = digits
        while end < bytes.count, bytes[end] == 0x2E { end += 1 }
        return digits > 0 && end > digits ? end : 0
    }

    /// `PGNParser.stripMoveNumberPrefix(_:)`.
    var strippingMoveNumberPrefix: String {
        guard let bytes = ascii else { return PGNParser.stripMoveNumberPrefix(text!) }
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[moveNumberPrefixByteCount...]), as: UTF8.self)
    }
}

extension Sequence where Element == UInt8 {
    /// Whether every byte is ASCII.
    var isASCIIBytes: Bool { allSatisfy { $0 < 0x80 } }
}
