import Foundation

/// Shared PGN lexical line- and byte-scanning helpers owned by ChessCore so
/// `PGNParser` and streaming record splitters apply identical comment, tag,
/// and move-1 restart rules without duplicating lexical code.
public enum PGNLexical {

    /// Outcome of scanning a byte slice for the next brace delimiter.
    public enum BraceDisposition: Equatable, Sendable {
        /// Found `}` at `offset` bytes from the start of the scanned sequence.
        case closing(offset: Int)
        /// Found `{` before any `}`, meaning an open comment was never closed.
        case opening
    }

    /// State carried across physical lines while scanning leading movetext
    /// trivia (comments, variations, NAGs, `%` escape lines) ahead of the first
    /// real token.
    public struct LeadingTriviaState: Hashable, Sendable {
        public var inComment: Bool
        public var variationDepth: Int

        public init(inComment: Bool = false, variationDepth: Int = 0) {
            self.inComment = inComment
            self.variationDepth = variationDepth
        }
    }

    /// Result of scanning one physical line of leading trivia.
    public enum LeadingTriviaOutcome: Equatable, Sendable {
        /// Line contained only trivia; continue with the updated state.
        case continueLine(LeadingTriviaState)
        /// First real token is a move-1 indicator (`1.` not `1..`, or `1 `).
        case restartAtMoveOne
        /// First real token is something else.
        case otherToken
    }

    /// Advance brace-comment state across one physical line.
    /// Semicolons end a physical line only outside brace comments; opening
    /// braces inside a brace comment do not nest.
    public static func advanceBraceComment<S: StringProtocol>(_ inComment: Bool, across line: S) -> Bool {
        var comment = inComment
        for character in line {
            if comment {
                if character == "}" { comment = false }
            } else if character == "{" {
                comment = true
            } else if character == ";" {
                break
            }
        }
        return comment
    }

    /// ``advanceBraceComment(_:across:)`` over bytes `line` of `text`.
    static func advanceBraceComment(_ inComment: Bool, across text: PGNCharacters, _ line: Range<Int>) -> Bool {
        var comment = inComment
        var i = line.lowerBound
        while i < line.upperBound {
            let (next, kind) = text.character(at: i, end: line.upperBound)
            if comment {
                if kind == 0x7D /* } */ { comment = false }
            } else if kind == 0x7B /* { */ {
                comment = true
            } else if kind == 0x3B /* ; */ {
                break
            }
            i = next
        }
        return comment
    }

    /// Whether `trimmed` is a single self-contained `{...}` brace comment with
    /// no closing brace before its final character.
    public static func isSingleBraceComment<S: StringProtocol>(_ trimmed: S) -> Bool {
        guard trimmed.hasPrefix("{"), trimmed.hasSuffix("}") else { return false }
        let end = trimmed.index(before: trimmed.endIndex)
        return trimmed.dropFirst().firstIndex(of: "}") == end
    }

    /// Scan bytes for the first brace delimiter: `}` closes an open comment,
    /// while `{` before `}` means the prior comment was unclosed.
    public static func nextBraceDisposition<Bytes: Sequence>(in bytes: Bytes) -> BraceDisposition? where Bytes.Element == UInt8 {
        for (index, byte) in bytes.enumerated() {
            if byte == 0x7D /* } */ { return .closing(offset: index) }
            if byte == 0x7B /* { */ { return .opening }
        }
        return nil
    }

    /// Conservative check for a strict single-line PGN tag header
    /// `[TagName "value"]` (no control bytes, `[`, `]`, or `\` in value;
    /// optional trailing spaces or tabs only). Used by streaming record
    /// splitters to identify safe region boundaries.
    public static func isStrictTagHeaderLine<S: StringProtocol>(_ line: S) -> Bool {
        let bytes = Array(line.utf8)
        var i = 0
        guard bytes.first == 0x5B /* [ */ else { return false }
        i += 1
        let begin = i
        while i < bytes.count && (
            (0x41...0x5A).contains(bytes[i]) ||
            (0x61...0x7A).contains(bytes[i]) ||
            (0x30...0x39).contains(bytes[i]) ||
            bytes[i] == 0x5F /* _ */
        ) { i += 1 }
        guard i > begin, i < bytes.count, bytes[i] == 0x20 else { return false }
        while i < bytes.count && bytes[i] == 0x20 { i += 1 }
        guard i < bytes.count, bytes[i] == 0x22 /* " */ else { return false }
        i += 1
        while i < bytes.count && bytes[i] != 0x22 {
            if bytes[i] < 0x20 || bytes[i] == 0x5B || bytes[i] == 0x5D || bytes[i] == 0x5C {
                return false
            }
            i += 1
        }
        guard i + 1 < bytes.count, bytes[i] == 0x22, bytes[i + 1] == 0x5D /* ] */ else { return false }
        i += 2
        return bytes[i...].allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    /// Scan one physical line of leading trivia ahead of the next main-line
    /// token, matching `PGNParser`'s move-1 restart detection.
    public static func scanLeadingTrivia<S: StringProtocol>(
        _ initial: LeadingTriviaState,
        across line: S
    ) -> LeadingTriviaOutcome {
        if line.hasPrefix("%") { return .continueLine(initial) }
        var state = initial
        var word = Substring(line).drop(while: \.isWhitespace)
        while !word.isEmpty {
            if state.inComment {
                guard let end = word.firstIndex(of: "}") else { break }
                word = word[word.index(after: end)...].drop(while: \.isWhitespace)
                state.inComment = false
            } else if word.first == "{" {
                state.inComment = true
                word = word.dropFirst()
            } else if word.first == ";" {
                break
            } else if word.first == "(" {
                state.variationDepth += 1
                word = word.dropFirst().drop(while: \.isWhitespace)
            } else if state.variationDepth > 0 {
                if word.first == ")" { state.variationDepth -= 1 }
                word = word.dropFirst().drop(while: \.isWhitespace)
            } else if word.first == "$" {
                let rest = word.dropFirst().drop(while: { $0.isASCII && $0.isNumber })
                guard rest.count < word.count - 1 else { return .otherToken }
                word = rest.drop(while: \.isWhitespace)
            } else {
                if word.hasPrefix("1.") {
                    return word.dropFirst(2).first != "." ? .restartAtMoveOne : .otherToken
                }
                return (word.first == "1" && word.dropFirst().first?.isWhitespace == true)
                    ? .restartAtMoveOne : .otherToken
            }
        }
        return .continueLine(state)
    }
}
