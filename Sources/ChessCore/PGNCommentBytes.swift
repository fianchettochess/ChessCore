import Foundation

// MARK: - Comment commands on bytes (Fianchetto-c0bfw.2)
//
// `parseEngineComment(_:)` and `commentLosesText(_:node:)` read a comment with
// regular expressions and Foundation splitting, which dominated replay of
// clock-annotated games. When every byte of the comment is printable ASCII,
// tab, line feed or carriage return, the readers below give the same answers
// from the bytes. Any other comment goes to the `String` readers, unchanged.
//
// What makes them the same: on those bytes a `Character` is one byte (or the
// pair CR LF, which every test here treats like its two bytes), ICU's `\s` and
// `\d` are {space, tab, LF, CR} and the ASCII digits, and
// `CharacterSet.whitespacesAndNewlines` and `Character.isWhitespace` are the
// same four bytes. Each pattern the `String` readers use has exactly one way
// to match, so it is read without backtracking.

extension PGNParser {
    typealias EngineComment = (eval: String?, bestMove: String?, comment: String?, clockSeconds: TimeInterval?)

    /// The comment's bytes when the byte readers apply, else `nil`.
    static func plainCommentBytes(_ text: String) -> [UInt8]? {
        for byte in text.utf8 where !PlainComment.isPlain(byte) { return nil }
        return Array(text.utf8)
    }

    /// ``parseEngineComment(_:)`` on bytes ``plainCommentBytes(_:)`` accepted.
    static func plainEngineComment(_ input: [UInt8]) -> EngineComment {
        var remaining = input
        var clockSeconds: TimeInterval?
        var taggedEval: String?

        if let clock = PlainComment.clockCommand(in: remaining) {
            if let hours = PlainComment.integer(remaining[clock.hours]) {
                let minutes = Double(PlainComment.integer(remaining[clock.minutes])!)
                clockSeconds = usableClockSeconds(Double(hours) * 3600 + minutes * 60
                    + PlainComment.seconds(remaining[clock.seconds]))
            }
            remaining.removeSubrange(clock.whole)
            PlainComment.trim(&remaining)
        }

        if let command = PlainComment.evalCommand(in: remaining) {
            let value = remaining[command.value]
            if value.first == PlainComment.hash {
                let distance = value.dropFirst()
                taggedEval = distance.first == PlainComment.minus
                    ? "-M" + PlainComment.string(distance.dropFirst())
                    : "M" + PlainComment.string(distance.drop(while: { $0 == PlainComment.plus }))
            } else {
                taggedEval = PlainComment.string(value)
            }
            remaining.removeSubrange(command.whole)
            PlainComment.trim(&remaining)
        }

        var eval = taggedEval
        var bestMove: String?
        var comment: [UInt8] = []
        var hasComment = false
        for part in PlainComment.parts(of: remaining) {
            if let move = PlainComment.bestMove(remaining, part) {
                bestMove = PlainComment.string(remaining[move])
                continue
            }
            let first = remaining[part.lowerBound]
            if first == PlainComment.plus || first == PlainComment.minus || first == 0x30 || first == 0x4D {
                let bytes = remaining[part]
                let isBareMate = bytes.elementsEqual([0x4D]) || bytes.elementsEqual([PlainComment.minus, 0x4D])
                    || bytes.elementsEqual([PlainComment.plus, 0x4D])
                let isEval = isBareMate || (bytes.contains(where: PlainComment.isDigit)
                    && bytes.allSatisfy { PlainComment.isDigit($0) || $0 == 0x2E || $0 == PlainComment.plus
                        || $0 == PlainComment.minus || $0 == 0x4D })
                if isEval {
                    if taggedEval == nil { eval = PlainComment.string(bytes) }
                    continue
                }
            }
            if hasComment { comment.append(0x3B); comment.append(0x20) }
            comment.append(contentsOf: remaining[part])
            hasComment = true
        }
        return (eval, bestMove, hasComment ? String(decoding: comment, as: UTF8.self) : nil, clockSeconds)
    }

    /// ``commentLosesText(_:node:)`` on bytes ``plainCommentBytes(_:)`` accepted.
    static func plainCommentLosesText(_ text: [UInt8], node: PGNTree.Node) -> Bool {
        let parsed = plainEngineComment(text)
        let evalCommands = PlainComment.occurrences(PlainComment.evalLiteral, in: text)
        if evalCommands > 1 || PlainComment.occurrences(PlainComment.clockLiteral, in: text) > 1 { return true }
        if PlainComment.clockCommand(in: text) != nil && parsed.clockSeconds == nil { return true }
        if let best = parsed.bestMove, !PlainComment.isMoveShaped(Array(best.utf8)) { return true }
        if commentContradicts(node, parsed) { return true }
        let withoutTags = PlainComment.removingCommands(text)
        var evals: [String] = []
        var bests: [String] = []
        for part in PlainComment.splitTrimmed(withoutTags) {
            let value = plainEngineComment(Array(withoutTags[part]))
            if let eval = value.eval {
                if !PlainComment.isEvalShaped(Array(eval.utf8)) { return true }
                evals.append(eval)
            }
            if let best = value.bestMove {
                if !PlainComment.isMoveShaped(Array(best.utf8)) { return true }
                bests.append(best)
            }
        }
        if Set(evals).count > 1 || Set(bests).count > 1 { return true }
        if evalCommands > 0, let tagged = parsed.eval, evals.contains(where: { $0 != tagged }) { return true }
        return false
    }
}

/// Byte helpers for the plain-comment readers.
enum PlainComment {
    static let plus: UInt8 = 0x2B, minus: UInt8 = 0x2D, hash: UInt8 = 0x23
    static let clockLiteral = Array("[%clk".utf8)
    static let evalLiteral = Array("[%eval".utf8)

    static func isPlain(_ byte: UInt8) -> Bool {
        (byte >= 0x20 && byte < 0x7F) || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }
    static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }
    static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }

    static func string(_ bytes: ArraySlice<UInt8>) -> String { String(decoding: bytes, as: UTF8.self) }

    static func trimmed(_ bytes: [UInt8], _ range: Range<Int>) -> Range<Int> {
        var lower = range.lowerBound, upper = range.upperBound
        while lower < upper, isSpace(bytes[lower]) { lower += 1 }
        while upper > lower, isSpace(bytes[upper - 1]) { upper -= 1 }
        return lower..<upper
    }

    static func trim(_ bytes: inout [UInt8]) {
        let range = trimmed(bytes, bytes.indices)
        if range.count == bytes.count { return }
        bytes = Array(bytes[range])
    }

    static func hasLiteral(_ literal: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
        guard index + literal.count <= bytes.count else { return false }
        for offset in literal.indices where bytes[index + offset] != literal[offset] { return false }
        return true
    }

    /// `components(separatedBy: literal).count - 1`.
    static func occurrences(_ literal: [UInt8], in bytes: [UInt8]) -> Int {
        var count = 0, index = 0
        while index + literal.count <= bytes.count {
            if hasLiteral(literal, in: bytes, at: index) { count += 1; index += literal.count } else { index += 1 }
        }
        return count
    }

    /// The `;`-separated parts, each trimmed; empty ones are skipped.
    static func parts(of bytes: [UInt8]) -> [Range<Int>] { splitTrimmed(bytes) }

    static func splitTrimmed(_ bytes: [UInt8]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start = 0
        for index in 0...bytes.count where index == bytes.count || bytes[index] == 0x3B {
            let part = trimmed(bytes, start..<index)
            if !part.isEmpty { result.append(part) }
            start = index + 1
        }
        return result
    }

    /// A run of ASCII digits read as `Int(_:)` reads it: `nil` on overflow.
    static func integer(_ digits: ArraySlice<UInt8>) -> Int? {
        var value = 0
        for byte in digits {
            let (times, overflow1) = value.multipliedReportingOverflow(by: 10)
            let (sum, overflow2) = times.addingReportingOverflow(Int(byte - 0x30))
            if overflow1 || overflow2 { return nil }
            value = sum
        }
        return value
    }

    /// `ss` or `ss.f…` read as `Double(_:)` reads it.
    static func seconds(_ bytes: ArraySlice<UInt8>) -> Double {
        if bytes.count == 2 { return Double(integer(bytes)!) }
        return Double(string(bytes))!
    }

    /// `\[%clk\s+(\d+):(\d{2}):(\d{2}(?:\.\d+)?)\]`, leftmost match.
    static func clockCommand(in bytes: [UInt8]) -> (whole: Range<Int>, hours: Range<Int>, minutes: Range<Int>, seconds: Range<Int>)? {
        let count = bytes.count
        var start = 0
        while start + clockLiteral.count <= count {
            defer { start += 1 }
            guard hasLiteral(clockLiteral, in: bytes, at: start) else { continue }
            var index = start + clockLiteral.count
            let spaceStart = index
            while index < count, isSpace(bytes[index]) { index += 1 }
            guard index > spaceStart else { continue }
            let hoursStart = index
            while index < count, isDigit(bytes[index]) { index += 1 }
            guard index > hoursStart, index < count, bytes[index] == 0x3A else { continue }
            let hours = hoursStart..<index
            index += 1
            guard index + 2 < count, isDigit(bytes[index]), isDigit(bytes[index + 1]), bytes[index + 2] == 0x3A else { continue }
            let minutes = index..<(index + 2)
            index += 3
            guard index + 2 < count, isDigit(bytes[index]), isDigit(bytes[index + 1]) else { continue }
            let secondsStart = index
            index += 2
            if bytes[index] == 0x5D {
                return (start..<(index + 1), hours, minutes, secondsStart..<index)
            }
            guard bytes[index] == 0x2E else { continue }
            let fractionStart = index + 1
            index = fractionStart
            while index < count, isDigit(bytes[index]) { index += 1 }
            guard index > fractionStart, index < count, bytes[index] == 0x5D else { continue }
            return (start..<(index + 1), hours, minutes, secondsStart..<index)
        }
        return nil
    }

    /// `\[%eval\s+(#?[-+]?\d+(?:\.\d+)?)\]`, leftmost match.
    static func evalCommand(in bytes: [UInt8]) -> (whole: Range<Int>, value: Range<Int>)? {
        let count = bytes.count
        var start = 0
        while start + evalLiteral.count <= count {
            defer { start += 1 }
            guard hasLiteral(evalLiteral, in: bytes, at: start) else { continue }
            var index = start + evalLiteral.count
            let spaceStart = index
            while index < count, isSpace(bytes[index]) { index += 1 }
            guard index > spaceStart else { continue }
            let valueStart = index
            if index < count, bytes[index] == hash { index += 1 }
            if index < count, bytes[index] == plus || bytes[index] == minus { index += 1 }
            let digitsStart = index
            while index < count, isDigit(bytes[index]) { index += 1 }
            guard index > digitsStart, index < count else { continue }
            if bytes[index] == 0x2E {
                let fractionStart = index + 1
                index = fractionStart
                while index < count, isDigit(bytes[index]) { index += 1 }
                guard index > fractionStart, index < count else { continue }
            }
            guard bytes[index] == 0x5D else { continue }
            return (start..<(index + 1), valueStart..<index)
        }
        return nil
    }

    /// Every `\[%(?:eval|clk)[^\]]*\]` removed, as `replacingOccurrences` does.
    static func removingCommands(_ bytes: [UInt8]) -> [UInt8] {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            let literal = hasLiteral(evalLiteral, in: bytes, at: index) ? evalLiteral.count
                : hasLiteral(clockLiteral, in: bytes, at: index) ? clockLiteral.count : 0
            if literal > 0, let close = bytes[(index + literal)...].firstIndex(of: 0x5D) {
                index = close + 1
                continue
            }
            result.append(bytes[index])
            index += 1
        }
        return result
    }

    /// `PGNParser.bestMoveText`: the move after a leading `best` and whitespace.
    static func bestMove(_ bytes: [UInt8], _ part: Range<Int>) -> Range<Int>? {
        guard part.count > 4, bytes[part.lowerBound] == 0x62, bytes[part.lowerBound + 1] == 0x65,
              bytes[part.lowerBound + 2] == 0x73, bytes[part.lowerBound + 3] == 0x74,
              isSpace(bytes[part.lowerBound + 4]) else { return nil }
        let move = trimmed(bytes, (part.lowerBound + 4)..<part.upperBound)
        return move.isEmpty ? nil : move
    }

    /// `^(?:[+-]?\d+\.\d{1,2}|[+-]?M\d*)$`.
    static func isEvalShaped(_ bytes: [UInt8]) -> Bool {
        var index = 0
        if index < bytes.count, bytes[index] == plus || bytes[index] == minus { index += 1 }
        if index < bytes.count, bytes[index] == 0x4D {
            return bytes[(index + 1)...].allSatisfy(isDigit)
        }
        let digitsStart = index
        while index < bytes.count, isDigit(bytes[index]) { index += 1 }
        guard index > digitsStart, index < bytes.count, bytes[index] == 0x2E else { return false }
        let places = bytes.count - index - 1
        return (1...2).contains(places) && bytes[(index + 1)...].allSatisfy(isDigit)
    }

    /// `^(?:[KQRBN]?[a-h]?[1-8]?x?[a-h][1-8](?:=?[QRBNqrbn])?|O-O(?:-O)?|0-0(?:-0)?|[a-h][1-8][a-h][1-8][qrbn]?)[+#]?[!?]*$`.
    ///
    /// No move body ends in `+`, `#`, `!` or `?`, so the suffix comes off first.
    static func isMoveShaped(_ bytes: [UInt8]) -> Bool {
        var end = bytes.count
        while end > 0, bytes[end - 1] == 0x21 || bytes[end - 1] == 0x3F { end -= 1 }
        if end > 0, bytes[end - 1] == plus || bytes[end - 1] == hash { end -= 1 }
        let body = Array(bytes[0..<end])
        func file(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x68 }
        func rank(_ byte: UInt8) -> Bool { byte >= 0x31 && byte <= 0x38 }
        func piece(_ byte: UInt8) -> Bool { byte == 0x4B || byte == 0x51 || byte == 0x52 || byte == 0x42 || byte == 0x4E }
        func promotion(_ byte: UInt8) -> Bool {
            byte == 0x51 || byte == 0x52 || byte == 0x42 || byte == 0x4E
                || byte == 0x71 || byte == 0x72 || byte == 0x62 || byte == 0x6E
        }
        for castle in ["O-O", "O-O-O", "0-0", "0-0-0"] where body.elementsEqual(castle.utf8) { return true }
        if body.count == 4 || body.count == 5, file(body[0]), rank(body[1]), file(body[2]), rank(body[3]),
           body.count == 4 || [0x71, 0x72, 0x62, 0x6E].contains(body[4]) { return true }
        // `[KQRBN]?[a-h]?[1-8]?x?` then a square, then nothing, a piece, or `=` and a piece.
        func prefixMatches(_ count: Int) -> Bool {
            var index = 0
            if index < count, piece(body[index]) { index += 1 }
            if index < count, file(body[index]) { index += 1 }
            if index < count, rank(body[index]) { index += 1 }
            if index < count, body[index] == 0x78 { index += 1 }
            return index == count
        }
        func squareEnds(at end: Int) -> Bool { end >= 2 && file(body[end - 2]) && rank(body[end - 1]) && prefixMatches(end - 2) }
        let count = body.count
        if squareEnds(at: count) { return true }
        if count >= 1, promotion(body[count - 1]) {
            if squareEnds(at: count - 1) { return true }
            if count >= 2, body[count - 2] == 0x3D, squareEnds(at: count - 2) { return true }
        }
        return false
    }
}
