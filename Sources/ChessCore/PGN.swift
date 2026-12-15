import Foundation

// `PGNParser` is split across two files. The pure tokenization /
// snapshot path lives in `PGNTokenizer.swift` for consumers that do not need
// to materialize a live tree. This file carries the `Game`-bound entry points (`loadGame`)
// and the exporter — anything that materialises or walks the live
// `MoveNode` tree.

/// A move inferred in place of an unreadable main-line token.
public struct PGNImputedMove: Sendable {
    public let originalToken: String
    public let notation: String
    public let plyIndex: Int
}

/// The order used to interpret nested variations in a complete movetext.
public enum PGNVariationOrder: Sendable {
    case standard
    case alternativesBeforeContinuation
}

/// Information a storage caller needs before replacing the original movetext.
/// Callers building `PGNGame` by hand must carry diagnostics and written offsets.
///
/// A projection of ``PGNParser/load(_:options:)``: ``report`` holds the facts,
/// keyed by node index; the properties below read them for ``game``.
public struct PGNLenientLoadReport {
    public let game: Game
    /// The facts of this load, with node indexes into its ``PGNTree``.
    public let report: PGNLoadReport
    /// First recognized annotation written for each annotated node, in token order.
    /// The tree's annotation retains its existing last-wins behavior.
    public let firstAnnotationsByNodeID: [UUID: MoveAnnotation]

    init(tree: PGNTree, report: PGNLoadReport) {
        let (game, nodes) = tree.makeGameAndNodes()
        self.game = game
        self.report = report
        var firsts: [UUID: MoveAnnotation] = [:]
        for (index, annotation) in report.firstAnnotationsByNodeIndex { firsts[nodes[index].id] = annotation }
        firstAnnotationsByNodeID = firsts
    }

    /// Input diagnostics, preserved without adding non-fatal load notices.
    public var diagnostics: [PGNDiagnostic] { report.diagnostics }
    /// Non-fatal observations from the input and replay of all branches.
    public var notices: [PGNLoadNotice] { report.notices }
    public var imputedMoves: [PGNImputedMove] { report.imputedMoves }
    public var droppedMoveTokens: [String] { report.droppedMoveTokens }
    /// Text that the tree cannot safely carry through a rewrite.
    public var uncarriedText: [String] { report.uncarriedText }
    /// Subset of uncarriedText before the first non-comment token, in token order and raw token text.
    public var leadingComments: [String] { report.leadingComments }
    /// Prose at variation heads attached to their branch point.
    public var headCommentsMovedToBranchPoint: Int { report.headCommentsMovedToBranchPoint }
    public var hasUnterminatedBraceComment: Bool { report.hasUnterminatedBraceComment }
    /// Whether the loaded main line differs from a replay of depth-zero tokens.
    public var mainLineDiffersFromSnapshot: Bool { report.mainLineDiffersFromSnapshot }
    public var exceedsExportVariationDepth: Bool { report.exceedsExportVariationDepth }
    public var hasUnrecognizedSetupTag: Bool { report.hasUnrecognizedSetupTag }
    public var hasInconsistentMoveNumbers: Bool { report.hasInconsistentMoveNumbers }
    /// Order used by the tree builder. Depth-one variations always use standard placement.
    public var variationOrder: PGNVariationOrder { report.variationOrder }
    /// Placement cannot safely be inferred, contradicts written numbers, or was not checked.
    public var hasUncertainVariationPlacement: Bool { report.hasUncertainVariationPlacement }
    /// Records omitted from the input that produced this surviving game.
    public var oversizedRecordsSkipped: Int { report.oversizedRecordsSkipped }

    /// Whether rewriting loses no text that lacks a tree home.
    /// See ``PGNLoadReport/canReplaceStoredText``.
    public var canReplaceStoredText: Bool { report.canReplaceStoredText }

    /// Whether rewriting is safe if the caller preserves the leading comments from the stored row.
    public var canReplaceStoredTextKeepingLeadingComments: Bool { report.canReplaceStoredTextKeepingLeadingComments }
}

extension PGNParser {

    // A bare destination can be read as a pawn capture, but exporting it
    // adds the origin file and changes the stored token. Notices also recognize
    // explicit P prefixes; loss accounting keeps 0.17.1's narrower detection.
    static func isInferredPawnCapture(_ san: String, _ move: Move, includingPawnPrefix: Bool = true) -> Bool {
        guard move.piece == .pawn, move.from.file != move.to.file else { return false }
        var word = san
        while let last = word.last, "+#!?".contains(last) { word.removeLast() }
        if includingPawnPrefix, word.first == "P" { word.removeFirst() }
        guard word.count >= 2, Square(algebraic: String(word.prefix(2))) != nil else { return false }
        let rest = word.dropFirst(2)
        return rest.isEmpty || rest.first == "=" || (rest.count == 1 && rest.first.map { "QRBNqrbn".contains($0) } == true)
    }

    /// Maximum number of `MoveNode` objects materialized for one PGN game,
    /// including variations. This is deliberately far above practical game
    /// trees while bounding adversarial, compact repetition input.
    public static let maximumMoveTreeNodes = 65_536
    static let maximumVariationDepth = 1_024

    /// Deprecated shim: the first record of `parseCounted(pgn)`, unless an
    /// oversized record was skipped before it, loaded leniently.
    @available(*, deprecated, message: "Use parseCounted(_:) and load(_:options:), then PGNTree.makeGame()")
    public static func loadGame(from pgn: String) -> Game? {
        let parsed = parseCounted(pgn)
        guard !parsed.firstRecordSkipped, let pgnGame = parsed.games.first else { return nil }
        return load(pgnGame, options: PGNLoadOptions(reportsLoss: false)).tree?.makeGame()
    }

    /// Lenient materialization, which stored games rely on to stay openable.
    ///
    /// A main-line token that cannot be played is passed over without a
    /// diagnostic, so the result may not be the game that was written; a game
    /// holding only the flat `moves` list stops at that token instead. Use
    /// ``loadGame(from:maximumTreeNodes:)`` or ``parseMainLineSnapshot(from:pliesLimit:)``
    /// to learn that a game has such a token.
    ///
    /// Deprecated shim for `load(pgnGame, options: PGNLoadOptions(reportsLoss: false)).tree?.makeGame()`.
    @available(*, deprecated, message: "Use load(_:options:) and PGNTree.makeGame()")
    public static func loadGame(from pgnGame: PGNGame) -> Game? {
        load(pgnGame, options: PGNLoadOptions(reportsLoss: false)).tree?.makeGame()
    }

    /// Load with the compatibility behavior and report moves absent from its tree.
    /// Preserve the original text whenever this report indicates loss or uncertainty.
    ///
    /// Deprecated shim for `load(pgnGame)`, whose `report` holds the same facts.
    @available(*, deprecated, message: "Use load(_:options:); its report holds the same facts")
    public static func loadGameWithReport(from pgnGame: PGNGame) -> PGNLenientLoadReport? {
        lenientReport(load(pgnGame))
    }

    /// Opt in to conservative main-line repair. An unreadable token is replaced
    /// only if exactly one legal move permits every subsequent main-line move.
    /// Retain the original movetext: every substitution is reported, and legal
    /// continuation alone cannot establish the move that was actually played.
    /// An imputation is a reading for display, never to be stored. A stray
    /// well-formed move or a legally corrupted move can yield a wrong unique
    /// reading, for example `...19. Qd1 Qb3 20. Qb1 Nc3` with an extra Qd1.
    ///
    /// Deprecated shim for `load` with `imputesUnreadableMainLineMoves`.
    @available(*, deprecated, message: "Use load(_:options:) with imputesUnreadableMainLineMoves")
    public static func loadGameWithImputation(from pgnGame: PGNGame) -> PGNLenientLoadReport? {
        lenientReport(load(pgnGame, options: PGNLoadOptions(imputesUnreadableMainLineMoves: true)))
    }

    private static func lenientReport(_ result: PGNLoadResult) -> PGNLenientLoadReport? {
        guard let tree = result.tree, let report = result.report else { return nil }
        return PGNLenientLoadReport(tree: tree, report: report)
    }

    static func hasImputationShape(_ token: String) -> Bool {
        guard let first = token.utf8.first,
              (65...90).contains(first) || (97...122).contains(first) else { return false }
        return token.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0)
            || (48...57).contains($0) || [61, 45, 43].contains($0) }
    }

    /// Materialize one parsed PGN with an explicit whole-tree resource budget.
    ///
    /// Unlike the compatibility overload, this surface reports a limit breach
    /// as ``PGNDiagnostic/moveTreeNodeLimitExceeded(maximumNodes:)`` and a
    /// main-line token it cannot play as
    /// ``PGNDiagnostic/unparseableMainlineMove(san:plyIndex:)``, the same
    /// diagnostic the snapshot path reports. No partial game escapes.
    ///
    /// Deprecated shim for `load` with `maximumTreeNodes` and `rejectsUnparseableMainLine`.
    @available(*, deprecated, message: "Use load(_:options:) with maximumTreeNodes and rejectsUnparseableMainLine; read treeError")
    public static func loadGame(
        from pgnGame: PGNGame,
        maximumTreeNodes: Int
    ) throws -> Game {
        let result = load(pgnGame, options: PGNLoadOptions(maximumTreeNodes: maximumTreeNodes,
                                                           rejectsUnparseableMainLine: true, reportsLoss: false))
        if let error = result.treeError { throw error }
        // A requested tree always yields a tree or an error.
        return result.tree!.makeGame()
    }

    // The compatibility loader also skips these unplayable main-line words.
    // They are notation, not moves, even where the legacy variation loader
    // abandons a line on encountering them.
    /// True for a word in move text that is notation, not a move: markup such as
    /// `N`, `+=` or `e.p.`, a detached glyph, a bare move number, or a result.
    /// A caller replaying tokens by hand skips these, as the loaders do.
    public static func isMoveTextNotation(_ san: String) -> Bool {
        isReportNoise(san)
    }

    static func isReportNoise(_ san: String) -> Bool {
        if let ascii = asciiIsReportNoise(san) { return ascii }
        let cleaned = MoveAnnotation.extract(from: san).cleaned
        return isMoveTextNoise(cleaned) || (!cleaned.isEmpty && cleaned.allSatisfy { $0.isASCII && $0.isNumber })
            || isNumberedEllipsis(cleaned)
            || cleaned == "1/2" || cleaned == "½-½"
    }

    /// The ASCII-only words of ``moveTextMarkup``: no other can equal an
    /// ASCII word.
    private static let asciiMoveTextMarkup: [[UInt8]] = moveTextMarkup.filter(\.utf8.isASCIIBytes).map { Array($0.utf8) }

    /// ``isReportNoise(_:)`` read from the bytes of a word whose every
    /// character is one ASCII byte, or `nil` for any other word. There the
    /// annotation suffixes are bytes, `isNumber` is the ASCII digits, and the
    /// ellipsis and `½` forms cannot occur.
    private static func asciiIsReportNoise(_ san: String) -> Bool? {
        let read = san.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            for byte in bytes where byte >= 0x80 || byte == 0x0D { return nil }
            // `MoveAnnotation.extract(from:)`: two-mark suffixes first.
            var count = bytes.count
            if count >= 2, (bytes[count - 1] == 0x21 || bytes[count - 1] == 0x3F),
               (bytes[count - 2] == 0x21 || bytes[count - 2] == 0x3F) {
                count -= 2
            } else if count >= 1, bytes[count - 1] == 0x21 || bytes[count - 1] == 0x3F {
                count -= 1
            }
            let cleaned = UnsafeBufferPointer(rebasing: bytes[0..<count])
            if cleaned.isEmpty || cleaned.allSatisfy({ $0 == 0x2E }) { return true }
            if asciiMoveTextMarkup.contains(where: { $0.elementsEqual(cleaned) }) { return true }
            if cleaned.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) { return true }
            return cleaned.elementsEqual("1/2".utf8)
        }
        return read ?? nil
    }

    static func isNumberedEllipsis(_ word: String) -> Bool {
        guard word.last == "…" else { return false }
        let number = word.dropLast()
        return !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    // Mirrors the comment reader only for loss accounting; it never changes what it reads.
    // Its verdict gates `canReplaceStoredText`; the byte reader gives the same verdicts.
    static func commentLosesText(_ text: String, node: PGNTree.Node) -> Bool {
        if let bytes = plainCommentBytes(text) { return plainCommentLosesText(bytes, node: node) }
        return textCommentLosesText(text, node: node)
    }

    /// Whether a comment's evaluation, clock or best move differs from what the node already holds.
    static func commentContradicts(_ node: PGNTree.Node, _ parsed: EngineComment) -> Bool {
        if let eval = parsed.eval, let old = node.engineEval, eval != old { return true }
        if let clock = parsed.clockSeconds, let old = node.clockSeconds, clock != old { return true }
        if let best = parsed.bestMove, let old = node.engineBestMoveUCI,
           (UCIParser.sanToUCI(best, in: node.positionBefore) ?? best) != old { return true }
        return false
    }

    /// ``commentLosesText(_:node:)`` for comments the byte reader leaves to `String`.
    static func textCommentLosesText(_ text: String, node: PGNTree.Node) -> Bool {
        func matches(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        func count(_ marker: String) -> Int { text.components(separatedBy: marker).count - 1 }
        let parsed = parseEngineComment(text)
        if count("[%eval") > 1 || count("[%clk") > 1 { return true }
        if matches(text, #"\[%clk\s+\d+:\d{2}:\d{2}(?:\.\d+)?\]"#) && parsed.clockSeconds == nil { return true }
        if let best = parsed.bestMove, !matches(best, #"^(?:[KQRBN]?[a-h]?[1-8]?x?[a-h][1-8](?:=?[QRBNqrbn])?|O-O(?:-O)?|0-0(?:-0)?|[a-h][1-8][a-h][1-8][qrbn]?)[+#]?[!?]*$"#) { return true }
        if commentContradicts(node, parsed) { return true }
        // Strip tags first: a clock and a bare mate can share a semicolon part.
        let withoutTags = text.replacingOccurrences(of: #"\[%(?:eval|clk)[^\]]*\]"#, with: "", options: .regularExpression)
        var evals: [String] = []
        var bests: [String] = []
        for part in withoutTags.components(separatedBy: ";") {
            let value = parseEngineComment(part.trimmingCharacters(in: .whitespacesAndNewlines))
            if let eval = value.eval {
                if !matches(eval, #"^(?:[+-]?\d+\.\d{1,2}|[+-]?M\d*)$"#) { return true }
                evals.append(eval)
            }
            if let best = value.bestMove {
                if !matches(best, #"^(?:[KQRBN]?[a-h]?[1-8]?x?[a-h][1-8](?:=?[QRBNqrbn])?|O-O(?:-O)?|0-0(?:-0)?|[a-h][1-8][a-h][1-8][qrbn]?)[+#]?[!?]*$"#) { return true }
                bests.append(best)
            }
        }
        if Set(evals).count > 1 || Set(bests).count > 1 { return true }
        if count("[%eval") > 0, let tagged = parsed.eval, evals.contains(where: { $0 != tagged }) { return true }
        return false
    }
}

// MARK: - PGN Exporter (Game-tree part)
//
// The token-level `tokenText(from:)` lives in `PGNTokenizer.swift`
// so value-oriented consumers can use it without depending on `Game` or
// `MoveNode`.

extension PGNExporter {

    public static func export(game: Game, tags: PGNGame.OrderedTags? = nil) -> String {
        var lines: [String] = []

        var exportTags = tags ?? defaultTags(for: game)
        // Resolve once for both header and movetext. Rules endings take
        // precedence over contradictory supplied adjudication metadata;
        // off-board endings retain a decided Result when the board is live.
        let result = terminationToken(for: game, tags: exportTags)
        // Supplied sparse tags stay sparse (lossless snapshot contract).
        // Normalize an existing Result rather than fabricating a new header.
        if exportTags["Result"] != nil { exportTags["Result"] = result }

        for key in exportTags.orderedKeys {
            if isValidTagName(key), let value = exportTags[key] {
                lines.append("[\(key) \"\(pgnEscapedTagValue(value))\"]")
            }
        }

        lines.append("")

        // Derive the base ply from the start position so FEN-setup games
        // (including those that begin with black to move at mid-game move
        // numbers) produce correct move indicators like "5... O-O" rather
        // than "1. O-O". Standard-start games produce basePly = 0 and
        // behave identically to before.
        let basePly = startPlyOffset(for: game.startPosition)
        var moveText = String()
        writeNodes(game.rootChildren, basePly: basePly, into: &moveText)
        moveText += result
        lines.append(wrapMoveText(moveText.trimmingCharacters(in: .whitespaces)))

        return lines.joined(separator: "\n")
    }

    private static func isValidTagName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains(where: { $0.isNewline || $0 == "\"" })
    }

    /// Legacy numbering always starts at `1.`. Stored movetext and its hashes
    /// depend on these bytes, including for games starting from a FEN.
    public static func moveText(for rootChildren: [MoveNode]) -> String {
        moveText(for: rootChildren, basePly: 0)
    }

    /// Opt in to numbering from the FEN's fullmove number and side to move.
    /// A Black first move is written as `N...`. Pass the game's start position;
    /// adopting this overload changes stored movetext hashes for FEN starts.
    public static func moveText(for rootChildren: [MoveNode], numberingFrom startPosition: Position) -> String {
        moveText(for: rootChildren, basePly: startPlyOffset(for: startPosition))
    }

    private static func moveText(for rootChildren: [MoveNode], basePly: Int) -> String {
        var result = String()
        writeNodes(rootChildren, basePly: basePly, into: &result)
        if result.hasSuffix(" ") { result.removeLast() }
        return result
    }

    /// Compute the ply offset from a FEN start position so the exporter
    /// generates correct move numbers and white/black indicators.
    ///
    /// For a standard-start game (white to move, fullmoveNumber = 1) this
    /// returns 0 and the exporter behaves identically to before. For a
    /// position where it is black to move at fullmoveNumber N, it returns
    /// (N−1)×2 + 1 so plyIndex 0 maps to "N... <black move>".
    private static func startPlyOffset(for position: Position) -> Int {
        // A FEN can hold any Int here. Past this bound the printed number stops
        // growing, and adding a tree's plies to the offset cannot overflow.
        let base = (min(position.fullmoveNumber, Int.max / 4) - 1) * 2
        return position.activeColor == .white ? base : base + 1
    }

    /// Maximum variation nesting depth `writeLine` will honor. Real
    /// PGN tooling rarely exceeds 10–15 plies of variation nesting;
    /// the cap protects against crafted / corrupted files that nest
    /// variations to depths the call stack can't handle. Past the cap
    /// we emit a balanced sentinel comment and stop descending into
    /// that branch — the rest of the document still exports cleanly.
    static let maxVariationDepth = 64

    /// Loops down the main line rather than recursing: a line can be
    /// `maximumMoveTreeNodes` long, and exports run on background threads with
    /// small stacks.
    private static func writeNodes(_ children: [MoveNode], basePly: Int, into result: inout String) {
        var siblings = children
        while let mainNode = siblings.first {
            writeSingleNode(mainNode, basePly: basePly, into: &result, afterVariation: false)

            for variation in siblings.dropFirst() {
                result += "( "
                writeLine(from: variation, basePly: basePly, into: &result, depth: 1)
                result += ") "
            }

            siblings = mainNode.children
        }
    }

    private static func writeLine(from node: MoveNode, basePly: Int, into result: inout String, depth: Int) {
        if depth >= Self.maxVariationDepth {
            result += "{ truncated: variation depth limit } "
            return
        }
        writeSingleNode(node, basePly: basePly, into: &result, afterVariation: false)

        // The move first, then its alternatives: a reader branches a variation
        // from the parent of the move just written.
        var afterVariation = false
        var current = node
        while let next = current.children.first {
            writeSingleNode(next, basePly: basePly, into: &result, afterVariation: afterVariation)
            for variation in current.children.dropFirst() {
                result += "( "
                writeLine(from: variation, basePly: basePly, into: &result, depth: depth + 1)
                result += ") "
            }
            afterVariation = current.children.count > 1
            current = next
        }
    }

    private static func writeSingleNode(_ node: MoveNode, basePly: Int, into result: inout String, afterVariation: Bool) {
        let ply = node.plyIndex + basePly
        let annotationSuffix = node.annotation?.pgnSuffix ?? ""
        let moveNum = ply / 2 + 1
        if ply % 2 == 0 {
            result += "\(moveNum). \(node.notation)\(annotationSuffix) "
        } else {
            let needsMoveNumber = node.parent?.children.first !== node || afterVariation
            if needsMoveNumber {
                result += "\(moveNum)... \(node.notation)\(annotationSuffix) "
            } else {
                result += "\(node.notation)\(annotationSuffix) "
            }
        }

        appendComment(for: node, into: &result)
    }

    private static func appendComment(for node: MoveNode, into result: inout String) {
        let hasEval = node.engineEval != nil
        let hasBest = node.engineBestMoveUCI != nil
        let hasComment = node.comment != nil
        let clockSeconds = node.clockSeconds.flatMap(PGNParser.usableClockSeconds)
        let hasClock = clockSeconds != nil
        guard hasEval || hasBest || hasComment || hasClock else { return }

        var body = ""

        if let seconds = clockSeconds {
            // Use the original seconds-field formatting to retain its rounding
            // at halfway values, then carry its rounded tenths across fields.
            let wholeMinutes = Int(seconds) / 60
            let secondsField = seconds - Double(wholeMinutes * 60)
            let roundedField = Double(String(format: "%.1f", secondsField))!
            let tenths = wholeMinutes * 600 + Int((roundedField * 10).rounded())
            let h = tenths / 36000
            let m = (tenths % 36000) / 600
            let s = (tenths % 600) / 10
            if seconds.truncatingRemainder(dividingBy: 1) > 0 {
                body += String(format: "[%%clk %d:%02d:%02d.%d]", h, m, s, tenths % 10)
            } else {
                body += String(format: "[%%clk %d:%02d:%02d]", h, m, s)
            }
        }

        var needsSeparator = hasClock

        if let eval = node.engineEval {
            if needsSeparator { body += " " }
            // THE SAME COMMAND SYNTAX THE CLOCK ABOVE ALREADY USES. This wrote
            // the evaluation bare — `{[%clk 0:03:00] +0.34}` — so the clock was
            // legible to every tool and the evaluation to none of them: Lichess,
            // ChessBase and python-chess all read `[%eval …]` and nothing else,
            // and `PGNParser.parseEngineComment`'s bare-token branch was the
            // only reader in the world that recovered it.
            //
            // `evalCommandArgument` answers nil only for a mate with no
            // distance (`M` / `-M`), which the command has no spelling for;
            // those keep the bare form rather than being dropped or invented.
            // The reader accepts both spellings, so files exported before today
            // — and every already-stored `moveText` — still parse unchanged.
            if let command = PGNParser.evalCommandArgument(for: eval) {
                body += "[%eval \(command)]"
            } else {
                body += eval
            }
            needsSeparator = true
        }

        if let bestUCI = node.engineBestMoveUCI {
            if needsSeparator { body += "; " }
            let bestSAN = UCIParser.uciToSAN(bestUCI, in: node.positionBefore)
            body += "best \(bestSAN ?? bestUCI)"
            needsSeparator = true
        }

        if let userComment = node.comment {
            if needsSeparator { body += "; " }
            body += userComment
        }

        result += commentText(body) + " "
    }

    /// PGN `Date` formatter, built ONCE. `DateFormatter()` sets up locale +
    /// calendar + ICU — expensive to instantiate (worse on swift-corelibs /
    /// SkipFoundation), and it was rebuilt on every export. Immutable after
    /// configuration and used only for formatting, so sharing is safe.
    private static let pgnDateFormatter: DateFormatter = {
        let f = DateFormatter()
        configurePGNDateFormatter(f)
        return f
    }()

    // Use the device's local date, including timezone changes after startup.
    static func configurePGNDateFormatter(_ formatter: DateFormatter) {
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy.MM.dd"
    }

    static func defaultTags(for game: Game, date: Date = Date()) -> PGNGame.OrderedTags {
        var tags = PGNGame.OrderedTags()
        // Neutral placeholders for a general-purpose kernel; callers that want
        // real metadata pass their own tags to `export(game:tags:)`.
        tags["Event"] = "Casual Game"
        tags["Site"] = "?"

        tags["Date"] = Self.pgnDateFormatter.string(from: date)

        tags["Round"] = "-"
        tags["White"] = "Player 1"
        tags["Black"] = "Player 2"
        tags["Result"] = resultString(for: game)
        if let variant = game.variant.pgnVariantTag {
            tags["Variant"] = variant
        }
        if game.startPosition != .initial() {
            tags["SetUp"] = "1"
            tags["FEN"] = game.startPosition.fen
        }
        return tags
    }

    /// The movetext's closing token, which PGN requires to equal the Result
    /// tag.
    ///
    /// The board decides when it can — mate and the automatic draws. When it
    /// cannot, because the game ended off the board (a resignation, a flag,
    /// an agreed draw — `GameState` has no case for any of them), a decided
    /// Result tag is the answer. This used to write `*` for those, so a
    /// resigned game exported `[Result "1-0"]` over movetext ending `*`, and a
    /// reader that trusts the token read the game back as unfinished.
    static func terminationToken(for game: Game, tags: PGNGame.OrderedTags) -> String {
        let fromBoard = resultString(for: game)
        if fromBoard != "*" { return fromBoard }
        if let tagged = tags["Result"], PGNGame.decidedResults.contains(tagged) { return tagged }
        return "*"
    }

    private static func resultString(for game: Game) -> String {
        switch game.gameState {
        case .checkmate:
            return game.position.activeColor == .white ? "0-1" : "1-0"
        case .stalemate, .draw, .insufficientMaterial, .repetition:
            return "1/2-1/2"
        default:
            return "*"
        }
    }

    private static func wrapMoveText(_ text: String, lineLength: Int = 80) -> String {
        var lines: [String] = []
        var currentLine = ""

        for line in text.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }) {
            // Wrapping a semicolon comment would turn its continuation into
            // moves. commentText always puts these comments on their own line.
            if line.hasPrefix(";") {
                lines.append(String(line))
                continue
            }
            for word in line.split(separator: " ") {
                if currentLine.isEmpty {
                    currentLine = String(word)
                } else if currentLine.count + 1 + word.count > lineLength {
                    lines.append(currentLine)
                    currentLine = String(word)
                } else {
                    currentLine += " " + word
                }
            }
            if !currentLine.isEmpty {
                lines.append(currentLine)
                currentLine = ""
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }
}
