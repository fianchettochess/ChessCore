import Foundation

/// Structured issues discovered while parsing or materializing PGN input.
///
/// Lenient warnings can travel on parsed values; failures that cannot safely
/// produce a value also conform to `Error` for throwing APIs.
public enum PGNDiagnostic: Error, Equatable, Sendable {
    /// A tag roster was present but the record contained no movetext at all.
    case tagsOnlyRecord
    /// A `{` comment was never closed, so the record's movetext stops at it.
    case unterminatedBraceComment
    /// A supplied FEN tag could not be parsed, so no moves were interpreted.
    case invalidFEN(String)
    /// A main-line SAN token could not be applied at the expected ply.
    case unparseableMainlineMove(san: String, plyIndex: Int)
    /// Materializing the complete move tree would exceed its resource budget.
    case moveTreeNodeLimitExceeded(maximumNodes: Int)
}

/// Non-fatal observations made while loading PGN. Notices never mean that a
/// game is unusable and must not be used to exclude it from downstream work.
/// They do not change diagnostics or the report's stored-text replacement flags.
public enum PGNLoadNotice: Equatable, Sendable {
    /// A file-less pawn move was read as a capture. The game is retained;
    /// `plyIndex` is zero-based relative to its start, including in variations.
    case inferredPawnCapture(san: String, plyIndex: Int)
}

/// Issues affecting record selection rather than interpretation of its moves.
/// Kept separate from diagnostics about interpreting a record's moves.
public enum PGNRecordDiagnostic: Equatable, Sendable {
    /// Attached to the first surviving record; use `parseCounted` when none survive.
    case oversizedRecordsSkipped(count: Int, beforeFirstGame: Bool)
}

// MARK: - PGN Game model

public struct PGNGame: Identifiable, Sendable {
    public let id = UUID()
    public var tags: OrderedTags = OrderedTags()
    public var moves: [String] = []
    public var result: String? = nil
    public var moveTokens: [PGNToken] = []
    public var diagnostics: [PGNDiagnostic] = []
    /// Carried into replay results. Tokenization alone does not infer captures.
    public var notices: [PGNLoadNotice] = []
    public var recordDiagnostics: [PGNRecordDiagnostic] = []
    /// Written main-line move numbers disagree with the intervening moves.
    public var hasInconsistentMoveNumbers: Bool = false
    /// Written head position minus the enclosing line’s preceding move position.
    public var variationWrittenOffsets: [Int: Int] = [:]

    public init() {}

    public var white: String { tags["White"] ?? "?" }
    public var black: String { tags["Black"] ?? "?" }
    public var date: String { tags["Date"] ?? "?" }
    public var event: String { tags["Event"] ?? "" }
    /// The game's result: the movetext's closing token, unless that token is
    /// `*` and the Result tag records a decided game — then the tag. A `*`
    /// closing a decided game is an exporter that could not see how it ended
    /// (see `PGNExporter.terminationToken`), not a claim that it is unfinished.
    public var resultText: String {
        if let result, result != "*" { return result }
        if let tagged = tags["Result"], Self.decidedResults.contains(tagged) { return tagged }
        return result ?? tags["Result"] ?? "*"
    }

    /// The three decided PGN results.
    public static let decidedResults: Set<String> = ["1-0", "0-1", "1/2-1/2"]
    public var opening: String { tags["Opening"] ?? tags["ECO"] ?? "" }
    public var moveCount: Int { (moves.count + 1) / 2 }

    // Equatable is synthesized over (keys, values) — key ORDER participates in
    // equality, which is what tag-mirror change detection wants: any edit,
    // including a pure reorder, reads as "changed". (Game-wrap Stage 2 prep)
    public struct OrderedTags: Sendable, Equatable {
        private var keys: [String] = []
        private var values: [String: String] = [:]

        public init() {}

        public static let sevenTagRoster = ["Event", "Site", "Date", "Round", "White", "Black", "Result"]

        public subscript(key: String) -> String? {
            get { values[key] }
            set {
                if let newValue {
                    if values[key] == nil { keys.append(key) }
                    values[key] = newValue
                } else {
                    keys.removeAll { $0 == key }
                    values[key] = nil
                }
            }
        }

        public var orderedKeys: [String] {
            let roster = Self.sevenTagRoster.filter { values[$0] != nil }
            let rest = keys.filter { !Self.sevenTagRoster.contains($0) }
            return roster + rest
        }

        /// Raw insertion order used by lossless model snapshots. PGN export
        /// intentionally continues to use `orderedKeys`, which projects the
        /// canonical Seven Tag Roster ahead of supplemental tags.
        var insertionOrderedKeys: [String] { keys }

        public var isEmpty: Bool { keys.isEmpty }
    }
}

// MARK: - PGN Tokens

public enum PGNToken: Sendable {
    case move(String)
    case variationStart
    case variationEnd
    case comment(String)
    case nag(Int)
}

// MARK: - Sendable game-tree snapshots

/// A `Sendable` representation of a parsed PGN mainline. Carries everything
/// downstream consumers need without the main-actor-bound `Game` /
/// `MoveNode` class graph. Build this from a `Task.detached` on PGN text;
/// hop back to main only if you need to construct a live `Game` from it.
public struct MainLineMoveSnapshot: Sendable {
    public let move: Move
    public let notation: String
    public let positionBefore: Position
    public let positionAfter: Position
    public let annotation: MoveAnnotation?
    public let comment: String?
    public let engineEval: String?
    public let engineBestMoveUCI: String?
    public let clockSeconds: TimeInterval?
}

public struct ParsedMainLine: Sendable {
    public let startPosition: Position
    public let moves: [MainLineMoveSnapshot]
    public let diagnostics: [PGNDiagnostic]
    /// Non-fatal observations from the input and the replayed main-line prefix.
    public let notices: [PGNLoadNotice]
}

// MARK: - PGN Parser (tokenize / parse / snapshot)
//
// `PGNParser` is split across two files. This one carries the pure
// tokenization and `Sendable`-snapshot path — used by anything that
// works off a PGN string but doesn't need to materialise a live `Game`
// tree. The companion file `PGN.swift` keeps the
// `Game`-bound `loadGame` overloads and the exporter.

/// Parsed records and the oversized records discarded while reading them.
public struct PGNParseResult: Sendable {
    public let games: [PGNGame]
    public let oversizedRecordsSkipped: Int
    /// Whether an oversized record occurred before the first returned game.
    public let firstRecordSkipped: Bool
}

public enum PGNParser {

    /// Parse surviving records. The first survivor carries a diagnostic when
    /// records were skipped; `parseCounted` also reports loss with no survivors.
    public static func parse(_ pgn: String) -> [PGNGame] {
        parseCounted(pgn).games
    }

    /// Parses complete records, reporting those discarded for exceeding the movetext limit.
    public static func parseCounted(_ pgn: String) -> PGNParseResult {
        parseCounted(pgn, maximumMoveTextBytes: 8 * 1024 * 1024)
    }

    /// Internal limit seam keeps oversized-input behavior directly testable
    /// without allocating multi-megabyte fixtures in the package test suite.
    static func parse(
        _ pgn: String,
        maximumMoveTextBytes: Int
    ) -> [PGNGame] {
        parseCounted(pgn, maximumMoveTextBytes: maximumMoveTextBytes).games
    }

    static func parseCounted(
        _ pgn: String,
        maximumMoveTextBytes: Int
    ) -> PGNParseResult {
        precondition(maximumMoveTextBytes > 0)
        // A BOM belongs to the document encoding, not the first tag or move.
        let start = pgn.unicodeScalars.first == "\u{FEFF}"
            ? pgn.unicodeScalars.index(after: pgn.startIndex) : pgn.startIndex
        return PGNCharacters.read(pgn[start...]) {
            parseCounted($0, maximumMoveTextBytes: maximumMoveTextBytes)
        }
    }

    /// How a physical line reads once `CharacterSet.whitespaces` is trimmed
    /// from both ends: empty, and whether it starts with `[` and ends with `]`.
    /// `nil` when a non-ASCII character is at either trimmed end or touches a
    /// bracket, which the `String` reader decides.
    private static func lineShape(_ text: PGNCharacters, _ line: Range<Int>) -> (empty: Bool, trimmed: Range<Int>, bracketed: Bool)? {
        let bytes = text.bytes
        // The only ASCII members of `CharacterSet.whitespaces` are space and tab.
        var lower = line.lowerBound
        while lower < line.upperBound, bytes[lower] == 0x20 || bytes[lower] == 0x09 { lower += 1 }
        guard lower < line.upperBound else { return (true, lower..<lower, false) }
        var upper = line.upperBound
        while bytes[upper - 1] == 0x20 || bytes[upper - 1] == 0x09 { upper -= 1 }
        guard bytes[lower] < 0x80, bytes[upper - 1] < 0x80 else { return nil }
        var opens = false, closes = false
        if bytes[lower] == 0x5B /* [ */ {
            if lower + 1 < upper, bytes[lower + 1] >= 0x80 { return nil }
            opens = true
        }
        if bytes[upper - 1] == 0x5D /* ] */ {
            if upper - 1 > lower, bytes[upper - 2] >= 0x80 { return nil }
            closes = true
        }
        return (false, lower..<upper, opens && closes)
    }

    private static func parseCounted(
        _ text: PGNCharacters,
        maximumMoveTextBytes: Int
    ) -> PGNParseResult {
        var games: [PGNGame] = []
        var oversizedRecordsSkipped = 0
        var firstRecordSkipped = false
        var current = PGNGame()
        // The move text read so far: its lines joined with "\n".
        var moveTextBytes: [UInt8] = []
        var moveTextLineCount = 0

        // Defensive upper bound on a single game's move-text accumulation.
        // No real PGN reaches anywhere near 8 MB of moves (a 1000-move game is
        // a few KB). Accumulate lines and join once so a near-limit game stays
        // linear rather than repeatedly copying/recounting a growing String.
        // An overflowed game is discarded whole; returning its truncated prefix
        // would manufacture a valid-looking but incomplete game.
        var moveTextOverflow = false
        var inBraceComment = false
        var previousLineWasBlank = false
        var commentClosesOnLine = -1
        var mainLineTail = MainLineTailState()

        // Split at newline characters, normalizing physical newline dialects
        // while retaining the boundaries required by semicolon comments.
        let lineRanges = text.lines()
        // The same lines as text, for the rarely taken readers that look ahead.
        let lines = lineRanges.map { text.substring($0) }

        func finishGame() {
            let scanned = scan(String(decoding: moveTextBytes, as: UTF8.self))
            let tokens = scanned.tokens
            current.moves = flatMoves(from: tokens)
            current.moveTokens = tokens
            current.result = scanned.result
            current.hasInconsistentMoveNumbers = scanned.hasInconsistentMoveNumbers
            current.variationWrittenOffsets = scanned.variationWrittenOffsets
            current.diagnostics.append(contentsOf: scanned.diagnostics)
            games.append(current)
        }

        for (lineIndex, range) in lineRanges.enumerated() {
            let line = lines[lineIndex]
            let shape = lineShape(text, range)
            let trimmedIsEmpty: Bool
            let isBracketed: Bool
            // Built at most once, and only for the lines that read it.
            lazy var trimmed: String = shape.map { text.string($0.trimmed) }
                ?? line.trimmingCharacters(in: CharacterSet.whitespaces)
            if let shape {
                trimmedIsEmpty = shape.empty
                isBracketed = shape.bracketed
            } else {
                let slow = trimmed
                trimmedIsEmpty = slow.isEmpty
                isBracketed = slow.hasPrefix("[") && slow.hasSuffix("]")
            }
            defer { previousLineWasBlank = trimmedIsEmpty }
            let startsWithPercent = !range.isEmpty && text.character(at: range.lowerBound, end: range.upperBound).kind == 0x25

            // Escape lines are ignored only in column one and outside comments.
            if !inBraceComment && startsWithPercent { continue }

            // A stray `{` must not swallow every later game. A record opening
            // after a blank line ends the comment, unless the comment does go
            // on to close: then that record is quoted prose. Remembering the
            // closing line keeps a comment quoting many records linear.
            if inBraceComment, previousLineWasBlank, lineIndex > commentClosesOnLine,
               line.hasPrefix("[Event "), trimmed.hasSuffix("]") {
                if let closingLine = closingBraceLine(in: lines, from: lineIndex) {
                    commentClosesOnLine = closingLine
                } else {
                    inBraceComment = false
                }
            }

            if !inBraceComment && isBracketed
                && ((moveTextLineCount == 0 && !moveTextOverflow) || previousLineWasBlank
                    || isRecordHeaderLine(trimmed) || mainLineTail.endsWithResult(in: text)
                    || nextLineIsHeaderOrEOF(lines, after: lineIndex)
                    || nextLineRestartsAtMoveOne(lines, after: lineIndex)) {
                if moveTextLineCount > 0 || moveTextOverflow {
                    if !moveTextOverflow {
                        finishGame()
                    } else {
                        oversizedRecordsSkipped += 1
                        if games.isEmpty { firstRecordSkipped = true }
                    }
                    current = PGNGame()
                    moveTextBytes.removeAll(keepingCapacity: true)
                    moveTextLineCount = 0
                    moveTextOverflow = false
                    mainLineTail = MainLineTailState()
                }
                let header = trimmed
                let pairs = parseTags(header)
                for (key, value) in pairs {
                    current.tags[key] = value
                }
                if pairs.isEmpty, current.tags["FEN"] == nil, let fen = unquotedFEN(header) {
                    current.tags["FEN"] = fen
                }
            } else if trimmedIsEmpty && moveTextLineCount == 0 {
                continue
            } else {
                // A non-empty, non-tag line ends the tag section even without
                // the spec's blank separator line — hand-edited / concatenated
                // PGNs often omit it. Previously such movetext was silently
                // dropped (tags-only games) and consecutive games merged.
                // A tag-shaped line inside a brace comment is prose. Track
                // delimiters even after overflow so an embedded tag cannot
                // manufacture a new record from a discarded game's comment.
                // Semicolons end a physical line only outside brace comments;
                // opening braces inside a brace comment do not nest.
                if !inBraceComment && startsWithPercent {
                    // Escape line in column one outside a comment leaves comment state unchanged.
                } else {
                    inBraceComment = PGNLexical.advanceBraceComment(inBraceComment, across: text, range)
                }
                if moveTextOverflow { continue }
                let separatorBytes = moveTextLineCount == 0 ? 0 : 1
                let nextLineBytes = range.count
                if moveTextBytes.count + separatorBytes + nextLineBytes > maximumMoveTextBytes {
                    moveTextOverflow = true
                    moveTextBytes.removeAll(keepingCapacity: false)
                    moveTextLineCount = 0
                    mainLineTail = MainLineTailState()
                    continue
                }
                if separatorBytes > 0 { moveTextBytes.append(0x0A) }
                moveTextBytes.append(contentsOf: UnsafeBufferPointer(rebasing: text.bytes[range]))
                moveTextLineCount += 1
                mainLineTail.advance(text, across: range)
            }
        }

        if moveTextOverflow {
            oversizedRecordsSkipped += 1
            if games.isEmpty { firstRecordSkipped = true }
        } else if moveTextLineCount > 0 || !current.tags.isEmpty {
            if moveTextLineCount == 0 && !current.tags.isEmpty {
                current.diagnostics.append(.tagsOnlyRecord)
            }
            finishGame()
        }

        if oversizedRecordsSkipped > 0, !games.isEmpty {
            games[0].recordDiagnostics.append(.oversizedRecordsSkipped(
                count: oversizedRecordsSkipped, beforeFirstGame: firstRecordSkipped))
        }
        return PGNParseResult(games: games, oversizedRecordsSkipped: oversizedRecordsSkipped,
                              firstRecordSkipped: firstRecordSkipped)
    }

    /// Incrementally tracks the last mainline token across appended movetext
    /// lines so bracketed non-header lines (`[Diagram]`, bare `[%clk ...]`)
    /// never trigger O(n^2) full-buffer rescans (`Fianchetto-gqsvt`).
    ///
    /// The last word is kept as a byte range of the text being parsed and
    /// read only when a bracketed line asks whether it was a result.
    private struct MainLineTailState {
        var inBraceComment = false
        var variationDepth = 0
        var lastMainLineWord: Range<Int>?

        func endsWithResult(in text: PGNCharacters) -> Bool {
            guard let range = lastMainLineWord else { return false }
            var normalized = text.string(range)
            let trailingPunctuation = CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "-/*½"))
            while let last = normalized.unicodeScalars.last, trailingPunctuation.contains(last) {
                normalized.removeLast()
            }
            return PGNParser.isResult(normalized) || normalized == "½-½" || normalized == "1/2"
        }

        mutating func advance(_ text: PGNCharacters, across line: Range<Int>) {
            let end = line.upperBound
            var i = line.lowerBound
            if !inBraceComment, i < end, text.character(at: i, end: end).kind == 0x25 /* % */ { return }
            while i < end {
                if inBraceComment {
                    while i < end {
                        let (next, kind) = text.character(at: i, end: end)
                        i = next
                        if kind == 0x7D /* } */ { inBraceComment = false; break }
                    }
                    if inBraceComment { return }
                    continue
                }
                let (next, kind) = text.character(at: i, end: end)
                if kind == 0x28 /* ( */ {
                    variationDepth += 1
                    i = next
                } else if kind == 0x29 /* ) */ {
                    variationDepth = max(0, variationDepth - 1)
                    i = next
                } else if kind == 0x7B /* { */ {
                    i = next
                    inBraceComment = true
                } else if kind == 0x3B /* ; */ {
                    return
                } else if PGNCharacters.isWhitespace(kind) {
                    i = next
                } else {
                    let start = i
                    var isASCII = true
                    while i < end {
                        let (after, kind) = text.character(at: i, end: end)
                        if PGNCharacters.isWhitespace(kind) || kind == 0x28 || kind == 0x29 || kind == 0x7B || kind == 0x3B { break }
                        if after != i + 1 || text.bytes[i] >= 0x80 { isASCII = false }
                        i = after
                    }
                    let word = isASCII ? MoveTextWord(text, start..<i) : MoveTextWord(text.string(start..<i))
                    if word.nag != nil {
                        continue
                    } else if word.isResult {
                        if variationDepth == 0 { lastMainLineWord = start..<i }
                    } else if variationDepth == 0 {
                        // The stripped word is what follows the move number.
                        let strippedStart = start + word.moveNumberPrefixByteCount
                        if strippedStart < i { lastMainLineWord = strippedStart..<i }
                    }
                }
            }
        }
    }

    private static func nextLineIsHeaderOrEOF(_ lines: [Substring], after index: Int) -> Bool {
        for next in lines[(index + 1)...] {
            let line = next.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || next.hasPrefix("%") || line.hasPrefix(";")
                || PGNLexical.isSingleBraceComment(line) { continue }
            return isResult(line) || (line.hasPrefix("[") && line.hasSuffix("]") && isRecordHeaderLine(line))
        }
        return true
    }

    private static func nextLineRestartsAtMoveOne(_ lines: [Substring], after index: Int) -> Bool {
        var state = PGNLexical.LeadingTriviaState()
        for line in lines[(index + 1)...] {
            switch PGNLexical.scanLeadingTrivia(state, across: line) {
            case .continueLine(let next): state = next
            case .restartAtMoveOne: return true
            case .otherToken: return false
            }
        }
        return false
    }

    private static func isRecordHeaderLine(_ line: String) -> Bool {
        if !parseTags(line).isEmpty { return true }
        let inner = line.dropFirst().dropLast()
        guard !inner.contains("["), !inner.contains("]"), !inner.isEmpty,
              let gap = inner.firstIndex(where: \.isWhitespace) else { return false }
        return gap != inner.startIndex && inner[..<gap].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
            && !inner[gap...].allSatisfy(\.isWhitespace)
    }

    /// Other unquoted tags remain unread to preserve existing content identities.
    private static func unquotedFEN(_ line: String) -> String? {
        let inner = line.dropFirst().dropLast()
        guard inner.hasPrefix("FEN"), let separator = inner.dropFirst(3).first, separator.isWhitespace,
              !inner.contains("\"") else { return nil }
        let value = inner.dropFirst(3).trimmingCharacters(in: .whitespaces)
        return Position(fen: value) == nil ? nil : value
    }

    /// The line holding the next brace from `start` if that brace closes a
    /// comment. Nil if the next brace opens one or no brace follows, which
    /// means the comment already open at `start` is never closed.
    private static func closingBraceLine(in lines: [Substring], from start: Int) -> Int? {
        for index in start..<lines.count {
            switch PGNLexical.nextBraceDisposition(in: lines[index].utf8) {
            case .closing?: return index
            case .opening?: return nil
            case nil: continue
            }
        }
        return nil
    }

    public static func tokenize(_ moveText: String) -> [PGNToken] {
        scan(moveText).tokens
    }

    /// Tokenize move text, returning the diagnostics discovered while scanning it
    /// and the written variation offsets, for loss-aware game loading.
    /// Carry the diagnostics, move-number consistency and variation offsets into a
    /// manually constructed `PGNGame` so loading can report loss or uncertainty.
    public static func tokenizeWithVariationDiagnostics(
        _ moveText: String
    ) -> (tokens: [PGNToken], diagnostics: [PGNDiagnostic], hasInconsistentMoveNumbers: Bool, variationWrittenOffsets: [Int: Int]) {
        let scanned = scan(moveText)
        return (scanned.tokens, scanned.diagnostics, scanned.hasInconsistentMoveNumbers, scanned.variationWrittenOffsets)
    }

    // Result markers must be read by the same lexer as moves: prose in either
    // comment syntax, or a result inside a variation, cannot end the mainline.
    //
    // Reads UTF-8 bytes through `PGNCharacters`, which yields exactly the
    // `Character`s the text iterates as; a word that is all ASCII is read from
    // its bytes, any other word by the `String` readers it always used.
    private static func scan(
        _ moveText: String
    ) -> (tokens: [PGNToken], result: String?, diagnostics: [PGNDiagnostic], hasInconsistentMoveNumbers: Bool, variationWrittenOffsets: [Int: Int]) {
        PGNCharacters.read(moveText) { scan($0) }
    }

    private static func scan(
        _ text: PGNCharacters
    ) -> (tokens: [PGNToken], result: String?, diagnostics: [PGNDiagnostic], hasInconsistentMoveNumbers: Bool, variationWrittenOffsets: [Int: Int]) {
        var tokens: [PGNToken] = []
        var result: String?
        var diagnostics: [PGNDiagnostic] = []
        var variationDepth = 0
        var previousWrittenPosition: Int?
        var interveningMoves = 0
        var hasInconsistentMoveNumbers = false
        struct WrittenLine {
            var open: Int?
            var parentPosition: Int?
            var firstPosition: Int?
            var moveCount = 0
            var pendingPosition: Int?
            var inconsistent = false
        }
        let bytes = text.bytes
        let n = bytes.count
        // Whether a variation can open. Any non-ASCII byte may spell a
        // character equal to "(", so it counts too; tracking with no variation
        // to track changes nothing but the work done.
        let trackWrittenLines = bytes.contains { $0 == 0x28 || $0 >= 0x80 }
        var writtenLines = [WrittenLine()]
        var offsets: [Int: Int] = [:]
        func recordOffset(_ line: WrittenLine) {
            if !line.inconsistent, let open = line.open, let first = line.firstPosition,
               let parent = line.parentPosition, line.moveCount > 0 {
                let (offset, overflow) = first.subtractingReportingOverflow(parent)
                if overflow { hasInconsistentMoveNumbers = true } else { offsets[open] = offset }
            }
        }
        // `"1. ... e5"` writes Black's marker as its own word: whether the
        // next word after `from` starts with `...` or `…`.
        func ellipsisFollows(_ from: Int) -> Bool {
            let start = text.skipWhitespace(from: from, end: n)
            guard start < n else { return false }
            let (second, kind) = text.character(at: start, end: n)
            if kind == PGNCharacters.ellipsis { return true }
            guard kind == 0x2E, second < n else { return false }
            let (third, kind2) = text.character(at: second, end: n)
            guard kind2 == 0x2E, third < n else { return false }
            return text.character(at: third, end: n).kind == 0x2E
        }
        // The previous character was a newline, or there was none.
        var atLineStart = true
        var i = 0

        while i < n {
            let (next, kind) = text.character(at: i, end: n)

            if kind == 0x25 /* % */ && atLineStart {
                i = next
                while i < n {
                    let (after, kind) = text.character(at: i, end: n)
                    if PGNCharacters.isNewline(kind) { break }
                    i = after
                }
                atLineStart = false
            } else if kind == 0x28 /* ( */ {
                if writtenLines.count <= maximumVariationDepth {
                    let parent = writtenLines[writtenLines.count - 1]
                    var lastPosition: Int?
                    if parent.moveCount > 0, let first = parent.firstPosition {
                        let (last, overflow) = first.addingReportingOverflow(parent.moveCount - 1)
                        if overflow { hasInconsistentMoveNumbers = true } else { lastPosition = last }
                    }
                    writtenLines.append(WrittenLine(open: tokens.count, parentPosition: lastPosition))
                }
                tokens.append(.variationStart)
                variationDepth += 1
                i = next
                atLineStart = false
            } else if kind == 0x29 /* ) */ {
                tokens.append(.variationEnd)
                if variationDepth <= maximumVariationDepth && writtenLines.count > 1 {
                    recordOffset(writtenLines.removeLast())
                }
                variationDepth = max(0, variationDepth - 1)
                i = next
                atLineStart = false
            } else if kind == 0x7B /* { */ {
                let start = next
                var end = start
                var closed = false
                while end < n {
                    let (after, kind) = text.character(at: end, end: n)
                    if kind == 0x7D /* } */ { closed = true; i = after; break }
                    end = after
                }
                if closed {
                    tokens.append(.comment(text.string(start..<end)))
                } else {
                    diagnostics.append(.unterminatedBraceComment)
                    i = n
                }
                atLineStart = false
            } else if kind == 0x3B /* ; */ {
                let start = next
                i = start
                while i < n {
                    let (after, kind) = text.character(at: i, end: n)
                    if PGNCharacters.isNewline(kind) { break }
                    i = after
                }
                tokens.append(.comment(text.string(start..<i)))
                atLineStart = false
            } else if PGNCharacters.isWhitespace(kind) {
                i = next
                atLineStart = PGNCharacters.isNewline(kind)
            } else {
                atLineStart = false
                let start = i
                var isASCII = true
                while i < n {
                    let (after, kind) = text.character(at: i, end: n)
                    if PGNCharacters.isWhitespace(kind) || kind == 0x28 || kind == 0x29 || kind == 0x7B || kind == 0x3B { break }
                    if after != i + 1 || bytes[i] >= 0x80 { isASCII = false }
                    i = after
                }
                let word = isASCII ? MoveTextWord(text, start..<i) : MoveTextWord(text.string(start..<i))
                let writtenPosition = word.writtenMovePosition
                if variationDepth == 0, var position = writtenPosition {
                    if position == Int.max { hasInconsistentMoveNumbers = true }
                    // "1. ... e5" and "1 ... e5" write Black's marker as its own word.
                    else if word.isDigitsAndDots && ellipsisFollows(i) { position += 1 }
                    if let previous = previousWrittenPosition,
                       position - previous != interveningMoves {
                        hasInconsistentMoveNumbers = true
                    }
                    previousWrittenPosition = position
                    interveningMoves = 0
                }
                if trackWrittenLines, variationDepth <= maximumVariationDepth, var position = writtenPosition, position != Int.max {
                    // A foreign two-dot White variation head used to be read as White.
                    // Preserve that reading when its parent is at that White ply.
                    let line = writtenLines[writtenLines.count - 1]
                    if variationDepth > 0, line.moveCount == 0, word.hasTwoDotMarks,
                       line.parentPosition == position - 1 { position -= 1 }
                    if word.isDigitsAndDots && ellipsisFollows(i) { position += 1 }
                    writtenLines[writtenLines.count - 1].pendingPosition = position
                }
                // Every `$n` that `Int` reads stays `.nag(n)`, in or out of the
                // standard 0...255 range: tokens feed stored-row identity.
                // A digit run too long for `Int` stays a word; the loader keeps
                // the game and reports the word as a dropped token.
                if let nagNumber = word.nag {
                    tokens.append(.nag(nagNumber))
                } else if word.isResult {
                    if variationDepth == 0 { result = word.string }
                } else {
                    let stripped = word.strippingMoveNumberPrefix
                    if !stripped.isEmpty {
                        tokens.append(.move(stripped))
                        if trackWrittenLines && variationDepth <= maximumVariationDepth && !isReportNoise(stripped) {
                            let index = writtenLines.count - 1
                            if let position = writtenLines[index].pendingPosition {
                                let first = position - writtenLines[index].moveCount
                                if let previous = writtenLines[index].firstPosition, previous != first {
                                    writtenLines[index].inconsistent = true
                                } else { writtenLines[index].firstPosition = first }
                            }
                            writtenLines[index].pendingPosition = nil
                            writtenLines[index].moveCount += 1
                        }
                        if variationDepth == 0 && !isReportNoise(stripped) { interveningMoves += 1 }
                    }
                }
            }
        }

        for line in writtenLines.dropFirst() { recordOffset(line) }
        return (tokens, result, diagnostics, hasInconsistentMoveNumbers, offsets)
    }

    public static func flatMoves(from tokens: [PGNToken]) -> [String] {
        var moves: [String] = []
        var depth = 0
        for token in tokens {
            switch token {
            case .variationStart: depth += 1
            case .variationEnd: depth = max(0, depth - 1)
            case .move(let san): if depth == 0 { moves.append(san) }
            default: break
            }
        }
        return moves
    }

    public static func parseMove(_ san: String, in position: Position) -> Move? {
        parseMove(san, in: position, legalMoves: MoveGenerator.legalMoves(for: position))
    }

    /// SAN → Move against a PRECOMPUTED legal-move list, so a decoder that has
    /// already generated the list (e.g. for `algebraicNotation`) does not
    /// regenerate it. Identical result to `parseMove(_:in:)`, which delegates
    /// here with a freshly generated list.
    public static func parseMove(_ san: String, in position: Position, legalMoves: [Move]) -> Move? {
        // Check and quality marks only ever trail a move. A word that starts
        // and ends with an ASCII byte other than space or tab (the only ASCII
        // members of `CharacterSet.whitespaces`) has nothing to trim.
        var cleaned = san.utf8.first.map(Self.isUntrimmedASCII) == true && san.utf8.last.map(Self.isUntrimmedASCII) == true
            ? san : san.trimmingCharacters(in: CharacterSet.whitespaces)
        while let last = cleaned.last, "+#!?".contains(last) {
            cleaned.removeLast()
        }

        if cleaned == "O-O" || cleaned == "0-0" {
            let rank = position.activeColor == .white ? 0 : 7
            let target = Square(file: 6, rank: rank)
            return legalMoves.first { $0.piece == .king && $0.to == target && $0.isCastling }
        }
        if cleaned == "O-O-O" || cleaned == "0-0-0" {
            let rank = position.activeColor == .white ? 0 : 7
            let target = Square(file: 2, rank: rank)
            return legalMoves.first { $0.piece == .king && $0.to == target && $0.isCastling }
        }

        var remaining = cleaned
        var promotion: PieceType? = nil
        var pieceType: PieceType = .pawn
        var disambigFile: Int? = nil
        var disambigRank: Int? = nil

        if let eqIdx = remaining.firstIndex(of: "=") {
            let afterEq = remaining.index(after: eqIdx)
            guard afterEq < remaining.endIndex else {
                // Truncated promotion like "e8=": no piece letter after the
                // equals sign. Reject the move rather than crash on the
                // out-of-bounds subscript.
                return nil
            }
            // Exactly one piece letter; "e4=Z" and "a8=Qxyz" are not moves.
            guard remaining.index(after: afterEq) == remaining.endIndex,
                  let promoted = pieceTypeFromChar(remaining[afterEq]) else {
                return nil
            }
            promotion = promoted
            remaining = String(remaining[remaining.startIndex..<eqIdx])
        }

        // Promotion written WITHOUT '=' — PGN-lenient "exd8Q" and the
        // coordinate dialect the ChessUp mobile app exports ("a7b8q"). Safe to
        // strip here: a valid SAN token otherwise always ends in a rank digit
        // at this point (castling returned above; +/#/!? suffixes already
        // filtered), so a trailing piece letter can only be a promotion. The
        // candidate filter still requires an exact promotion match, so a
        // misread can never silently select a non-promotion move.
        if promotion == nil,
           remaining.count >= 3,
           let last = remaining.last {
            // `Character.uppercased()` returns a String; for a character whose
            // uppercase is multiple graphemes (e.g. "ß" → "SS"), `Character(_:)`
            // would trap on its single-grapheme precondition. Only a
            // single-scalar uppercase can be a promotion letter, so gate on that.
            let upper = last.uppercased()
            if upper.count == 1,
               let promoted = pieceTypeFromChar(Character(upper)),
               promoted != .king {
                promotion = promoted
                remaining = String(remaining.dropLast())
            }
        }

        var namesPawn = false
        guard let firstChar = remaining.first else { return nil }
        if firstChar.isUppercase {
            // An explicit "P" names a pawn, which some older tools write. An
            // unknown letter must not fall through to a pawn: that would replay
            // a different game from the one the PGN describes.
            if firstChar == "P" {
                namesPawn = true
            } else {
                guard let piece = pieceTypeFromChar(firstChar) else { return nil }
                pieceType = piece
            }
            remaining = String(remaining.dropFirst())
        }

        guard remaining.count >= 2 else { return nil }

        guard let target = Square(algebraic: String(remaining.suffix(2))) else { return nil }

        // Between the piece letter and the target: an optional origin file,
        // an optional origin rank, then an optional "x" or long-algebraic "-".
        // Nothing else is skipped, so a lowercase piece letter ("nf3") or
        // other junk fails here instead of reading as a pawn move to the
        // same square.
        var origin = remaining.dropLast(2)
        let separator = origin.last == "x" || origin.last == "-" ? origin.popLast() : nil
        let hasOrigin = !origin.isEmpty
        if let ascii = origin.first?.asciiValue, ascii >= 97, ascii <= 104 {
            disambigFile = Int(ascii) - 97
            origin.removeFirst()
        }
        if let ascii = origin.first?.asciiValue, ascii >= 49, ascii <= 56 {
            disambigRank = Int(ascii) - 49
            origin.removeFirst()
        }
        guard origin.isEmpty else { return nil }
        if separator == "-", disambigFile == nil || disambigRank == nil { return nil }
        // Without a "P", a file is what names a pawn: "2e4" and "xe4" are not moves.
        if pieceType == .pawn, !namesPawn, hasOrigin || separator != nil, disambigFile == nil { return nil }

        let candidates = legalMoves.filter { move in
            guard move.piece == pieceType, move.to == target else { return false }
            // A Chess960 castle is written O-O / O-O-O, never as a king move:
            // "Kg1" from f1 is the king step, though the castle also lands on g1.
            guard move.castlingRookSquare == nil else { return false }
            // A promotion piece is part of SAN, not an optional hint. An
            // omitted suffix must not silently select the queen from the
            // otherwise-identical legal promotion moves.
            guard move.promotion == promotion else { return false }

            if let df = disambigFile {
                guard move.from.file == df else { return false }
            }
            if let dr = disambigRank {
                guard move.from.rank == dr else { return false }
            }

            return true
        }

        if candidates.count == 1 {
            return candidates[0]
        }

        // Under-specified SAN is not deterministic. Choosing generator order
        // here would make a malformed PGN describe a different game.
        return nil
    }

    @inline(__always)
    private static func isUntrimmedASCII(_ byte: UInt8) -> Bool {
        byte < 0x80 && byte != 0x20 && byte != 0x09
    }

    /// Parse a word from PGN movetext, accepting notation attached to the move that
    /// the lexer keeps in one word: `...e5`, `1\u{2026}e5`, `e4$1`, `Nf3+-`, `a8=q`, `a8/Q`.
    /// Also accepts `a8(Q)` when replay has reassembled its legacy tokens.
    /// `parseMove` stays strict for SAN that did not come from movetext.
    public static func parseMoveWord(_ word: String, in position: Position) -> Move? {
        parseMove(readableMoveWord(word).san, in: position)
    }

    private static let attachedGlyphs = ["+/-", "-/+", "+/=", "=/+", "+-", "-+", "+=", "=+", "\u{221E}", "\u{00B1}", "\u{2213}", "\u{2A72}", "\u{2A71}", "\u{25A1}"]

    /// The move inside a movetext word. Never changes a word `parseMove` reads:
    /// every rewrite needs a prefix or suffix that no readable SAN has.
    static func readableMoveWord(_ word: String, repairParenthesizedPromotions: Bool = true) -> (san: String, nag: Int?, altered: Bool) {
        if let ascii = asciiReadableMoveWord(word, repairParenthesizedPromotions: repairParenthesizedPromotions) {
            return ascii
        }
        var san = Substring(word)
        let digits = san.prefix { $0.isASCII && $0.isNumber }
        if san.dropFirst(digits.count).first == "\u{2026}" { san = san.dropFirst(digits.count) }
        san = san.drop { $0 == "." || $0 == "\u{2026}" }
        var nag: Int?
        var stripping = true
        while stripping {
            stripping = false
            if let dollar = san.lastIndex(of: "$"), dollar > san.startIndex {
                let digits = san[san.index(after: dollar)...]
                if let value = Int(digits), value >= 0 {
                    nag = nag ?? value
                    san = san[..<dollar]
                    stripping = true
                } else if !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    // A NAG too large for `Int` is out of range: drop it and
                    // keep the move. Unread, the word stayed unparseable and
                    // cost the move and the rest of its line.
                    san = san[..<dollar]
                    stripping = true
                }
            }
            if let glyph = attachedGlyphs.first(where: { san.hasSuffix($0) && san.count > $0.count }) {
                san = san.dropLast(glyph.count)
                stripping = true
            }
        }
        var result = String(san)
        var marks = ""
        while let last = result.last, "+#!?".contains(last) { marks.insert(result.removeLast(), at: marks.startIndex) }
        if repairParenthesizedPromotions, result.count >= 5, result.last == ")" {
            let suffix = Array(result.suffix(3))
            let stem = String(result.dropLast(3))
            if suffix[0] == "(", "QRBNqrbn".contains(suffix[1]), isPromotionStem(stem) {
                result = stem + "=" + suffix[1].uppercased()
            }
        }
        if result.count >= 4, let piece = result.last, "qrbnQRBN".contains(piece) {
            let separator = result[result.index(result.endIndex, offsetBy: -2)]
            let rank = result[result.index(result.endIndex, offsetBy: -3)]
            if (separator == "=" || separator == "/"), rank == "1" || rank == "8" {
                result = result.dropLast(2) + "=" + piece.uppercased()
            }
        }
        result += marks
        return (result, nag, result != word)
    }

    /// The ASCII-only glyphs of ``attachedGlyphs``, in order: no other can
    /// end an ASCII word.
    private static let asciiAttachedGlyphs: [[UInt8]] = attachedGlyphs.filter(\.utf8.isASCIIBytes).map { Array($0.utf8) }

    /// ``readableMoveWord(_:repairParenthesizedPromotions:)`` read from the
    /// bytes of a word whose every character is one ASCII byte, or `nil` for
    /// any other word. There a byte is a character, so each step below is the
    /// `Character` step it replaces.
    private static func asciiReadableMoveWord(_ word: String, repairParenthesizedPromotions: Bool) -> (san: String, nag: Int?, altered: Bool)? {
        let read = word.utf8.withContiguousStorageIfAvailable { bytes -> (san: String, nag: Int?, altered: Bool)? in
            // CR LF is one character of two bytes.
            for byte in bytes where byte >= 0x80 || byte == 0x0D { return nil }
            var lower = 0
            var upper = bytes.count
            // A word cannot hold "…", so only the leading dots go.
            while lower < upper, bytes[lower] == 0x2E { lower += 1 }
            var nag: Int?
            var stripping = true
            while stripping {
                stripping = false
                if let dollar = (lower..<upper).last(where: { bytes[$0] == 0x24 }), dollar > lower {
                    let digits = UnsafeBufferPointer(rebasing: bytes[(dollar + 1)..<upper])
                    if let value = Int(String(decoding: digits, as: UTF8.self)), value >= 0 {
                        nag = nag ?? value
                        upper = dollar
                        stripping = true
                    } else if !digits.isEmpty, digits.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) {
                        // A NAG too large for `Int` is out of range: drop it and
                        // keep the move.
                        upper = dollar
                        stripping = true
                    }
                }
                if let glyph = asciiAttachedGlyphs.first(where: {
                    upper - lower > $0.count && bytes[(upper - $0.count)..<upper].elementsEqual($0)
                }) {
                    upper -= glyph.count
                    stripping = true
                }
            }
            var result = Array(bytes[lower..<upper])
            var markCount = 0
            while markCount < result.count, Self.isQualityOrCheckMark(result[result.count - 1 - markCount]) { markCount += 1 }
            let marks = result.suffix(markCount)
            result.removeLast(markCount)
            if repairParenthesizedPromotions, result.count >= 5, result[result.count - 1] == 0x29 /* ) */ {
                let open = result[result.count - 3], piece = result[result.count - 2]
                let stem = result.dropLast(3)
                if open == 0x28 /* ( */, Self.isPromotionPieceByte(piece), Self.isPromotionStem(stem) {
                    result = Array(stem) + [0x3D /* = */, Self.uppercased(piece)]
                }
            }
            if result.count >= 4, Self.isPromotionPieceByte(result[result.count - 1]) {
                let separator = result[result.count - 2]
                let rank = result[result.count - 3]
                if separator == 0x3D || separator == 0x2F, rank == 0x31 || rank == 0x38 {
                    let piece = result[result.count - 1]
                    result.removeLast(2)
                    result += [0x3D, Self.uppercased(piece)]
                }
            }
            result += marks
            let altered = !result.elementsEqual(bytes)
            return (altered ? String(decoding: result, as: UTF8.self) : word, nag, altered)
        }
        return read ?? nil
    }

    @inline(__always)
    private static func isQualityOrCheckMark(_ byte: UInt8) -> Bool {
        byte == 0x2B || byte == 0x23 || byte == 0x21 || byte == 0x3F // + # ! ?
    }

    /// One of `QRBNqrbn`.
    @inline(__always)
    private static func isPromotionPieceByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x51, 0x52, 0x42, 0x4E, 0x71, 0x72, 0x62, 0x6E: true
        default: false
        }
    }

    @inline(__always)
    private static func uppercased(_ byte: UInt8) -> UInt8 {
        byte >= 0x61 && byte <= 0x7A ? byte - 0x20 : byte
    }

    /// ``isPromotionStem(_:)`` for ASCII bytes.
    private static func isPromotionStem(_ word: ArraySlice<UInt8>) -> Bool {
        let chars = Array(word)
        func isFile(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x68 }
        guard let rank = chars.last, rank == 0x31 || rank == 0x38,
              let file = chars.first, isFile(file) else { return false }
        return chars.count == 2 || (chars.count == 4 && chars[1] == 0x78 && isFile(chars[2]))
    }

    private static func isPromotionStem(_ word: String) -> Bool {
        let chars = Array(word)
        guard let rank = chars.last, rank == "1" || rank == "8",
              let file = chars.first, ("a"..."h").contains(String(file)) else { return false }
        return chars.count == 2 || (chars.count == 4 && chars[1] == "x"
            && ("a"..."h").contains(String(chars[2])))
    }

    /// Parenthesized promotion letters used to look like an unreadable pawn
    /// move followed by an unreadable variation. Repair only that lossy shape
    /// for replay. The public tokens MUST remain unchanged: downstream stored
    /// content identities hash them, including the parentheses and piece word.
    static func replayInput(_ input: PGNGame) -> PGNGame {
        let source = input.moveTokens
        guard source.count >= 4, source.contains(where: {
            if case .move(let word) = $0 { return isPromotionStem(readableMoveWord(word).san) }
            return false
        }) else { return input }
        var tokens: [PGNToken] = []
        var offsets: [Int: Int] = [:]
        var index = 0
        var changed = false
        while index < source.count {
            if let offset = input.variationWrittenOffsets[index] { offsets[tokens.count] = offset }
            if index + 3 < source.count,
               case .move(let stem) = source[index], isPromotionStem(readableMoveWord(stem).san),
               case .variationStart = source[index + 1],
               case .move(let piece) = source[index + 2], piece.count == 1,
               let letter = piece.first, "QRBNqrbn".contains(letter),
               case .variationEnd = source[index + 3] {
                tokens.append(.move(stem + "(" + piece + ")"))
                index += 4
                changed = true
            } else {
                tokens.append(source[index])
                index += 1
            }
        }
        guard changed else { return input }
        var replay = input
        replay.moveTokens = tokens
        replay.moves = flatMoves(from: tokens)
        replay.variationWrittenOffsets = offsets
        return replay
    }

    /// Whether a movetext word, with any quality mark already removed, marks up
    /// the previous move rather than being one: a detached `!`, the `...` of
    /// `1. ... e5`, `e.p.` after an en passant capture, or an evaluation glyph
    /// such as `+=` or the novelty `N`, which annotated books write as words.
    /// Passing over these leaves the replay on the right board, unlike an
    /// unreadable move.
    static func isMoveTextNoise(_ cleanedSan: String) -> Bool {
        cleanedSan.isEmpty || cleanedSan.allSatisfy { $0 == "." } || moveTextMarkup.contains(cleanedSan)
    }

    static let moveTextMarkup: Set<String> = [
        "e.p.", "e.p", "ep", "\u{2026}",
        "+", "#", "=", "+=", "=+", "+/=", "=/+", "+/-", "-/+", "+-", "-+",
        "\u{221E}", "\u{00B1}", "\u{2213}", "\u{2A72}", "\u{2A71}", "\u{25A1}",
        "N", "D",
    ]

    /// Resolve the starting position shared by snapshot and live-tree PGN
    /// materialization. `nil` means a non-empty FEN tag was invalid.
    ///
    /// A `[Variant]` tag naming Chess960 (``ChessVariant/init(pgnVariantTag:)``)
    /// reads the FEN as X-FEN, or starts from the standard setup under Chess960
    /// rules when there is no FEN. Any other tag, including variants this
    /// package does not play, reads as standard chess, as it always has.
    static func startingPosition(for pgnGame: PGNGame) -> Position? {
        let variant = ChessVariant(pgnVariantTag: pgnGame.tags["Variant"]) ?? .standard
        guard let fen = pgnGame.tags["FEN"], !fen.isEmpty else {
            var initial = Position.initial()
            initial.variant = variant
            return initial
        }
        return Position(fen: fen, variant: variant)
    }

    /// Tokenize raw move text and parse its main line in one step.
    ///
    /// Equivalent to building a `PGNGame`, assigning `tokenize(moveText)` to
    /// its `moveTokens`, and calling ``parseMainLineSnapshot(from:pliesLimit:)``.
    ///
    /// - Parameters:
    ///   - moveText: PGN move text, without the tag pair section.
    ///   - pliesLimit: Stop collecting after this many plies. Useful when only
    ///     an opening prefix is wanted, since it avoids paying the full parse
    ///     cost of a long game. Defaults to no limit.
    @available(*, deprecated, message: "Tokenize into a PGNGame and use load(_:options:) with mainLinePliesLimit")
    public static func mainLineSnapshot(
        fromMoveText moveText: String,
        pliesLimit: Int = Int.max
    ) -> ParsedMainLine {
        var pgnGame = PGNGame()
        pgnGame.moveTokens = tokenize(moveText)
        return load(pgnGame, options: PGNLoadOptions(buildsTree: false, mainLinePliesLimit: pliesLimit)).mainLine!
    }

    /// Build a `Sendable` main-line snapshot from a parsed PGN game.
    ///
    /// Variations and tags are dropped; positions, comments, engine metadata
    /// and annotations are carried over. Because the result is a value type,
    /// this is the entry point for walking a game off the main actor — no
    /// `Game` object, and none of its reference-type confinement rules.
    ///
    /// - Parameters:
    ///   - pgnGame: A tokenized game. An invalid `FEN` tag fails closed: the
    ///     snapshot comes back with no moves rather than silently reinterpreted
    ///     against the initial position.
    ///   - pliesLimit: Stop collecting after this many plies. Defaults to no
    ///     limit.
    ///
    /// Deprecated shim for `load` with `buildsTree: false` and `mainLinePliesLimit`.
    @available(*, deprecated, message: "Use load(_:options:) with mainLinePliesLimit; read mainLine")
    public static func parseMainLineSnapshot(
        from pgnGame: PGNGame,
        pliesLimit: Int = Int.max
    ) -> ParsedMainLine {
        // A snapshot is always requested here, so the result always carries one.
        load(pgnGame, options: PGNLoadOptions(buildsTree: false, mainLinePliesLimit: pliesLimit)).mainLine!
    }

    /// The `[%clk H:MM:SS(.f)]` pattern, compiled ONCE. Broadcast PGNs carry a
    /// clock tag on every ply, and recompiling this ICU pattern per ply is
    /// measurable on a whole-library replay. Sharing one instance across plies
    /// and threads is sound — NSRegularExpression is documented immutable and
    /// thread-safe for matching, and is `Sendable`, so a plain `static let`
    /// needs no annotation.
    private static let clockRegex = try! NSRegularExpression(
        pattern: #"\[%clk\s+(\d+):(\d{2}):(\d{2}(?:\.\d+)?)\]"#
    )

    /// The longest clock reading the library keeps: about 115 days, far beyond
    /// any real time control.
    private static let maxClockSeconds: TimeInterval = 10_000_000

    /// The reading when a clock could really show it, otherwise `nil`. Hours in
    /// `[%clk]` are unbounded and snapshots store raw bits, so NaN, infinities,
    /// negatives and values too large for `Int` all arrive here, and the
    /// exporter's `Int` conversion traps on the ones it cannot hold.
    static func usableClockSeconds(_ seconds: TimeInterval) -> TimeInterval? {
        (0...maxClockSeconds).contains(seconds) ? seconds : nil
    }

    /// The `[%eval …]` pattern: a signed decimal (`-1.42`) or a mate distance
    /// (`#-3`). Same sharing rationale as `clockRegex`.
    private static let evalRegex = try! NSRegularExpression(
        pattern: #"\[%eval\s+(#?[-+]?\d+(?:\.\d+)?)\]"#
    )

    /// Spell an evaluation the way the `[%eval …]` command wants it, or answer
    /// `nil` when it cannot be spelled that way at all.
    ///
    /// This is the INVERSE of the `[%eval …]` branch of ``parseEngineComment(_:)``
    /// and lives beside it so the pair cannot drift: `parseEngineComment`
    /// reports a mate distance as `M3` / `-M3` and a decimal exactly as
    /// written, and this turns those back into `#3` / `#-3` and the decimal.
    /// ``PGNExporter`` used to write the evaluation BARE (`{+0.34}`) next to a
    /// perfectly standard `[%clk 0:03:00]` in the same comment, so this
    /// library could re-read its own output while Lichess, ChessBase and
    /// python-chess could not see the evaluation at all.
    ///
    /// A decimal is required to have a decimal point with one or two places —
    /// which is what FianchettoKit's `EvalFormat` produces and what the readers in the field
    /// accept (python-chess's pattern is `[+-]?\d{0,10}\.\d{1,2}`). A leading
    /// `+` is kept: it is inside every one of those patterns.
    ///
    /// Returns `nil` for a mate with NO distance (the bare `M` / `-M` this
    /// app's annotation-restore path stores when the distance was not
    /// recoverable). `[%eval #]` is not a thing, and inventing a distance to
    /// fill the slot would publish a fact about the position that nothing
    /// measured — so callers emit those bare, exactly as before.
    public static func evalCommandArgument(for eval: String) -> String? {
        let trimmed = eval.trimmingCharacters(in: CharacterSet.whitespaces)
        guard !trimmed.isEmpty else { return nil }

        var body = Substring(trimmed)
        var sign = ""
        if body.hasPrefix("-") {
            sign = "-"
            body = body.dropFirst()
        } else if body.hasPrefix("+") {
            body = body.dropFirst()
        }

        if body.hasPrefix("M") {
            let distance = body.dropFirst()
            // Bare `M` / `-M`: a mate is known, its distance is not.
            guard !distance.isEmpty, distance.allSatisfy({ $0.isNumber }) else { return nil }
            return "#\(sign)\(distance)"
        }

        // A decimal in pawns: digits, one point, one or two places.
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty, parts[0].allSatisfy({ $0.isNumber }),
              (1...2).contains(parts[1].count), parts[1].allSatisfy({ $0.isNumber })
        else { return nil }
        return trimmed
    }

    /// Split a PGN move comment into the engine annotations it carries and the
    /// prose that is left over.
    ///
    /// Two comment vocabularies are understood.
    ///
    /// **The `[%key value]` command syntax the PGN specification reserves.**
    /// ``PGNParser`` reads two of these: `[%clk H:MM:SS]` for a clock reading
    /// and `[%eval …]` for an evaluation, which is either a signed decimal in
    /// pawns (`[%eval -1.42]`) or a mate distance (`[%eval #-3]`). A mate
    /// distance is reported as `"M3"` / `"-M3"`; a decimal is reported exactly
    /// as written.
    ///
    /// **This library's own export format**, which
    /// ``PGNExporter/export(game:tags:)`` writes: an evaluation, then
    /// `best <SAN>`, then free prose, separated by semicolons —
    /// `{+0.34; best Nf3; solid}`. It round-trips what this library exports.
    ///
    /// Everything a comment carries that is neither of those comes back
    /// untouched in `comment`. In particular an evaluation token must contain a
    /// digit, so the Informant symbols (`+-`, `-+`, `+/-`) survive as prose
    /// rather than being read as evaluations.
    ///
    /// - Returns: the evaluation, the best move (SAN or UCI, as written), the
    ///   remaining prose, and the clock reading in seconds — each `nil` when
    ///   the comment did not carry it.
    public static func parseEngineComment(_ text: String) -> (eval: String?, bestMove: String?, comment: String?, clockSeconds: TimeInterval?) {
        // Printable-ASCII comments (nearly all of them) are read from their bytes.
        if let bytes = plainCommentBytes(text) { return plainEngineComment(bytes) }
        return textEngineComment(text)
    }

    /// ``parseEngineComment(_:)`` for comments the byte reader leaves to `String`.
    static func textEngineComment(_ text: String) -> EngineComment {
        var remaining = text
        var clockSeconds: TimeInterval?
        var taggedEval: String?

        // Fast-path: the `[%clk ...]` clock tag appears only in imported
        // broadcast/Lichess PGNs, never in engine eval / `; best` annotations.
        // `contains` is a cheap necessary condition for the regex to match, so
        // skipping it avoids compiling + scanning the regular expression on
        // every move comment during a full-library replay. Behavior is
        // identical — when the literal is absent the regex cannot match.
        if remaining.contains("[%clk") {
            let ns = remaining as NSString
            if let match = Self.clockRegex.firstMatch(
                in: remaining, range: NSRange(location: 0, length: ns.length)
            ) {
                // Groups 1/2/3 are h / mm / ss(.f) — read them directly instead
                // of re-scanning with a Foundation Scanner. Because the regex
                // already matched \d+:\d{2}:\d{2}(\.\d+)?, these always parse.
                if let h = Int(ns.substring(with: match.range(at: 1))),
                   let m = Int(ns.substring(with: match.range(at: 2))),
                   let s = Double(ns.substring(with: match.range(at: 3))) {
                    clockSeconds = usableClockSeconds(Double(h) * 3600 + Double(m) * 60 + s)
                }
                if let r = Range(match.range, in: remaining) {
                    remaining.removeSubrange(r)
                    remaining = remaining.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                }
            }
        }

        // The PGN-reserved `[%eval …]` command. Same `contains` fast path as
        // the clock tag above: absent literal ⇒ the regex cannot match.
        if remaining.contains("[%eval") {
            let ns = remaining as NSString
            if let match = Self.evalRegex.firstMatch(
                in: remaining, range: NSRange(location: 0, length: ns.length)
            ) {
                let value = ns.substring(with: match.range(at: 1))
                if value.hasPrefix("#") {
                    // Mate distance. `#-3` is mate against the side to move.
                    let distance = value.dropFirst()
                    taggedEval = distance.hasPrefix("-")
                        ? "-M\(distance.dropFirst())"
                        : "M\(distance.drop(while: { $0 == "+" }))"
                } else {
                    taggedEval = value
                }
                if let r = Range(match.range, in: remaining) {
                    remaining.removeSubrange(r)
                    remaining = remaining.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
                }
            }
        }

        // Newlines as well as spaces: an exporter that wraps long comments
        // puts a line break after the ";", and a part left starting "\n+0.34"
        // failed every prefix test below and read as prose.
        let parts = remaining.components(separatedBy: ";").map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines) }
        var eval: String? = taggedEval
        var bestMove: String?
        var commentParts: [String] = []

        for part in parts where !part.isEmpty {
            if let move = bestMoveText(part) {
                bestMove = move
            } else if part.hasPrefix("+") || part.hasPrefix("-") || part.hasPrefix("0") || part.hasPrefix("M") {
                // An evaluation is made only of digits, a decimal point, a
                // sign, and the mate marker — AND must contain a digit. Without
                // the digit requirement the Informant symbols `+-` and `-+`
                // satisfy the character test and are silently eaten out of the
                // reader's prose.
                //
                // A bare `M` / `-M` is the exception: a forced mate whose
                // distance the writer did not know. FianchettoKit writes it,
                // and without this it could not be read back as an evaluation.
                let isBareMate = part == "M" || part == "-M" || part == "+M"
                let isEval = isBareMate || (part.contains(where: { $0.isNumber })
                    && part.allSatisfy { $0.isNumber || $0 == "." || $0 == "+" || $0 == "-" || $0 == "M" })
                if isEval {
                    // A `[%eval …]` tag, being the standardized spelling, wins
                    // over a bare token in the same comment.
                    if taggedEval == nil { eval = part }
                } else {
                    commentParts.append(part)
                }
            } else {
                commentParts.append(part)
            }
        }

        let comment = commentParts.isEmpty ? nil : commentParts.joined(separator: "; ")
        return (eval, bestMove, comment, clockSeconds)
    }

    /// The move after a leading `best`, or nil when `part` is not a best move.
    ///
    /// Any whitespace may separate the two, a line break included. The
    /// exporter wraps movetext at any space, inside braces too, so
    /// `{+0.34; best Qh5}` can come out as `best` and `Qh5` on two lines, and
    /// trimming the ends of each part cannot reach a break in the middle of
    /// one. A word that only starts with `best` ("bestiary") stays prose.
    private static func bestMoveText(_ part: String) -> String? {
        guard part.hasPrefix("best") else { return nil }
        let rest = part.dropFirst(4)
        guard let separator = rest.first, separator.isWhitespace else { return nil }
        let move = rest.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        return move.isEmpty ? nil : move
    }

    // Internal (not private) so the companion `PGN.swift` file's
    // `loadGame` path can reuse it without duplicating the table.
    static func pieceTypeFromChar(_ char: Character) -> PieceType? {
        switch char {
        case "K": .king
        case "Q": .queen
        case "R": .rook
        case "B": .bishop
        case "N": .knight
        default: nil
        }
    }

    /// Split at brackets outside quoted values; keep the existing lenient tag
    /// decoder for each pair, including its handling of trailing junk.
    private static func parseTags(_ line: String) -> [(String, String)] {
        var tags: [(String, String)] = []
        var start = line.startIndex
        var index = start
        var quoted = false
        var closedValue = false
        var escaped = false
        while index < line.endIndex {
            let character = line[index]
            if quoted && escaped {
                escaped = false
            } else if quoted && character == "\\" {
                escaped = true
            } else if character == "\"" {
                quoted.toggle()
                if !quoted { closedValue = true }
            } else if character == "]" && !quoted && closedValue {
                let end = line.index(after: index)
                let part = String(line[start..<end]).trimmingCharacters(in: .whitespaces)
                if let tag = parseTag(part) { tags.append(tag) }
                start = end
                closedValue = false
            }
            index = line.index(after: index)
        }
        // A stray quote after a closed value can leave the final bracket
        // quoted. Preserve the legacy single-line recovery in that case.
        if start == line.startIndex, let tag = parseTag(line) { return [tag] }
        return tags
    }

    private static func parseTag(_ line: String) -> (String, String)? {
        // A well-formed PGN tag is `[Key "value"]`. Reject anything that
        // can't possibly satisfy that shape before chopping brackets, so
        // truncated inputs like `[` or `[]` don't crash `removeFirst` /
        // `removeLast`.
        guard line.count >= 2, line.first == "[", line.last == "]" else { return nil }
        var content = line
        content.removeFirst() // [
        content.removeLast()  // ]
        content = content.trimmingCharacters(in: CharacterSet.whitespaces)

        // §8.1 string token: the value starts after the first quote and ends
        // at the first UNESCAPED quote that follows — NOT the last quote on
        // the line. First/last-quote pairing folded any trailing junk after
        // the intended close (including junk containing quotes) into the
        // value. The scan unescapes as it goes: `\\` → `\`, `\"` → `"`; any
        // other backslash is kept literally (lenient — matches real-world
        // PGN that never escaped anything). Counterpart of the exporter's
        // escaping so export → import round-trips preserve values exactly.
        guard let quoteStart = content.firstIndex(of: "\"") else { return nil }

        var value = String()
        var idx = content.index(after: quoteStart)
        var closed = false
        while idx < content.endIndex {
            let ch = content[idx]
            if ch == "\\" {
                let next = content.index(after: idx)
                if next < content.endIndex, content[next] == "\\" || content[next] == "\"" {
                    value.append(content[next])
                    idx = content.index(after: next)
                    continue
                }
                value.append(ch)
                idx = next
                continue
            }
            if ch == "\"" {
                closed = true
                break
            }
            value.append(ch)
            idx = content.index(after: idx)
        }
        // No closing quote → not a well-formed tag pair (same rejection the
        // old two-quote requirement gave unterminated values).
        guard closed else { return nil }

        let key = content[content.startIndex..<quoteStart].trimmingCharacters(in: CharacterSet.whitespaces)
        return (key, value)
    }

    static func isResult(_ token: String) -> Bool {
        ["1-0", "0-1", "1/2-1/2", "*"].contains(token)
    }

    // Bare numbers and dotted prefixes are accepted by the existing lexer.
    static func writtenMovePosition(_ word: String) -> Int? {
        let digits = word.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty else { return nil }
        let rest = word.dropFirst(digits.count)
        guard rest.isEmpty || rest.first == "." || rest.first == "…" else { return nil }
        // An unrepresentable or zero number cannot establish a safe position.
        guard let number = Int(digits), number > 0, number <= Int.max / 2 else { return Int.max }
        let marks = rest.prefix { $0 == "." || $0 == "…" }
        return 2 * (number - 1) + (marks.count >= 2 || marks.first == "…" ? 1 : 0)
    }

    static func stripMoveNumberPrefix(_ word: String) -> String {
        var idx = word.startIndex
        while idx < word.endIndex && word[idx].isNumber {
            idx = word.index(after: idx)
        }
        guard idx > word.startIndex else { return word }
        let dotStart = idx
        while idx < word.endIndex && word[idx] == "." {
            idx = word.index(after: idx)
        }
        guard idx > dotStart else { return word }
        return String(word[idx...])
    }
}

// MARK: - PGN Exporter (token-level part)
//
// The `Game`/`MoveNode`-bound exporter methods (`export(game:)`,
// `moveText(for:)`, etc.) live in `PGN.swift`. The token-level
// serialization here is split out so value-oriented consumers can use it
// without dragging in the live Game tree.

public enum PGNExporter {

    /// Keep tag strings on one header line, then escape PGN string delimiters.
    static func pgnEscapedTagValue(_ value: String) -> String {
        value.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
            .joined(separator: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Brace comments cannot escape a closing brace. Such prose is safe in a
    /// semicolon comment on its own line; keep its terminating newline so the
    /// next move or variation delimiter cannot become part of the comment.
    static func commentText(_ text: String) -> String {
        guard text.contains("}") else { return "{\(text)}" }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline })
        return "\n" + lines.map { ";" + $0 }.joined(separator: "\n") + "\n"
    }

    public static func tokenText(from pgnGame: PGNGame) -> String {
        if !pgnGame.moveTokens.isEmpty {
            return pgnGame.moveTokens.map { token in
                switch token {
                case .move(let san): san
                case .variationStart: "("
                case .variationEnd: ")"
                case .comment(let text): commentText(text)
                case .nag(let n): "$\(n)"
                }
            }.joined(separator: " ")
        }
        return pgnGame.moves.joined(separator: " ")
    }
}
