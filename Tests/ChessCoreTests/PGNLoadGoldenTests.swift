import XCTest
@testable import ChessCore

/// Literal outputs of every PGN load surface, captured from ChessCore before
/// the single-pass loader (Fianchetto-c0bfw) replaced the separate replays.
///
/// Gates: the lenient tree, the loss/uncertainty report (whose
/// `canReplaceStoredText` flags decide whether a user's stored PGN may be
/// overwritten), imputation, the throwing loader, the main-line snapshot and
/// the exporter's bytes. A refactor of the replay that changes any reading,
/// diagnostic, notice or flag for any of these inputs fails here, and the user
/// would otherwise lose or silently rewrite stored game text.
///
/// Inputs are the PGN-like literals already in this test target, the 0.17.1
/// diagnostics corpus, and hand-written edge cases; no real user data.
/// Regenerate only for an intended behaviour change: set
/// `CHESSCORE_PGN_GOLDEN_OUT` to a path outside ~/Documents (optionally
/// `CHESSCORE_PGN_GOLDEN_INPUTS` to a JSON list of input strings), run this
/// test, copy the file over `Fixtures/PGNLoadGolden.json` and review the diff.
final class PGNLoadGoldenTests: XCTestCase {
    struct Case: Codable {
        let input: String
        let output: String
    }

    func testEveryLoadSurfaceMatchesLiteralGolden() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PGNLoadGolden", withExtension: "json", subdirectory: "Fixtures"))
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
        if let path = ProcessInfo.processInfo.environment["CHESSCORE_PGN_GOLDEN_OUT"] {
            // Inputs come from the fixture unless a JSON list of strings replaces them.
            let corpus = try ProcessInfo.processInfo.environment["CHESSCORE_PGN_GOLDEN_INPUTS"].map {
                try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: $0)))
            } ?? cases.map(\.input)
            let cases = corpus.map { Case(input: $0, output: Self.dump($0)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(cases).write(to: URL(fileURLWithPath: path))
            throw XCTSkip("wrote \(cases.count) golden cases to \(path)")
        }
        XCTAssertGreaterThan(cases.count, 500)
        var failures = 0
        for expected in cases {
            let actual = Self.dump(expected.input)
            if actual != expected.output {
                failures += 1
                if failures <= 5 {
                    XCTFail("golden mismatch for \(expected.input.debugDescription)\n--- expected\n\(expected.output)\n--- actual\n\(actual)")
                }
            }
        }
        XCTAssertEqual(failures, 0, "\(failures) of \(cases.count) golden cases differ")
    }

    // MARK: - Dump

    static func dump(_ input: String) -> String {
        var out: [String] = []
        let counted = PGNParser.parseCounted(input)
        out.append("parse games=\(counted.games.count) oversized=\(counted.oversizedRecordsSkipped) firstSkipped=\(counted.firstRecordSkipped)")
        out.append("loadGame(String): " + (PGNParser.loadGame(from: input).map { "\n" + gameDump($0, tags: counted.games.first?.tags) } ?? "nil"))
        out.append("mainLineSnapshot(fromMoveText): " + snapshotDump(PGNParser.mainLineSnapshot(fromMoveText: input)))
        out.append("mainLineSnapshot(fromMoveText, 2): " + snapshotDump(PGNParser.mainLineSnapshot(fromMoveText: input, pliesLimit: 2), detailed: false))
        for (index, parsed) in counted.games.prefix(3).enumerated() {
            for flat in [false, true] {
                var game = parsed
                if flat {
                    if game.moveTokens.isEmpty { continue }
                    game.moveTokens = []
                }
                out.append("== game \(index) flat=\(flat)")
                out.append(pgnGameDump(game))
                out.append(contentsOf: loadDump(game))
            }
        }
        return out.joined(separator: "\n")
    }

    static func loadDump(_ game: PGNGame) -> [String] {
        var out: [String] = []
        let lenient = PGNParser.loadGame(from: game).map { gameDump($0, tags: game.tags) }
        out.append("loadGame: " + (lenient.map { "\n" + $0 } ?? "nil"))
        out.append("report: " + (PGNParser.loadGameWithReport(from: game).map { reportDump($0, tags: game.tags, lenient: lenient) } ?? "nil"))
        out.append("imputation: " + (PGNParser.loadGameWithImputation(from: game).map { reportDump($0, tags: game.tags, lenient: lenient) } ?? "nil"))
        for limit in [PGNParser.maximumMoveTreeNodes, 3, 0] {
            do {
                let loaded = try PGNParser.loadGame(from: game, maximumTreeNodes: limit)
                out.append("throwing(\(limit)): moves=\(nodes(loaded).count) main=\(loaded.mainLine.map(\.move.uci).joined(separator: " "))")
            } catch {
                out.append("throwing(\(limit)): error \(error)")
            }
        }
        for limit in [Int.max, 0, 1, 3] {
            out.append("snapshot(\(limit == Int.max ? "max" : String(limit))): " + snapshotDump(PGNParser.parseMainLineSnapshot(from: game, pliesLimit: limit), detailed: limit == Int.max))
        }
        return out
    }

    static func pgnGameDump(_ game: PGNGame) -> String {
        let tags = game.tags.orderedKeys.map { "\($0)=\(game.tags[$0] ?? "")" }.joined(separator: "|")
        let offsets = game.variationWrittenOffsets.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        return "tags[\(tags)] moves=\(game.moves.count) tokens=\(game.moveTokens.count) result=\(game.result ?? "nil") diagnostics=\(game.diagnostics) record=\(game.recordDiagnostics) inconsistent=\(game.hasInconsistentMoveNumbers) offsets[\(offsets)]"
    }

    static func fen(_ position: Position) -> String {
        position == .initial() ? "initial" : position.fen
    }

    static func nodes(_ game: Game) -> [MoveNode] {
        var result: [MoveNode] = []
        var pending = Array(game.rootChildren.reversed())
        while let node = pending.popLast() {
            result.append(node)
            pending.append(contentsOf: node.children.reversed())
        }
        return result
    }

    static func gameDump(_ game: Game, tags: PGNGame.OrderedTags?) -> String {
        let all = nodes(game)
        var lines: [String] = []
        let current = game.currentNode.flatMap { node in all.firstIndex { $0 === node } }.map(String.init) ?? "nil"
        lines.append("  start=\(fen(game.startPosition)) position=\(fen(game.position)) current=\(current) treeMutations=\(game.treeMutationCount) propertyVersion=\(game.nodePropertyVersion) loadedTags=\(game.loadedTags == nil ? "nil" : "set")")
        for (index, node) in all.enumerated() {
            let parent = node.parent.flatMap { p in all.firstIndex { $0 === p } }.map(String.init) ?? "-"
            var fields = ["#\(index)", "parent=\(parent)", "ply=\(node.plyIndex)", node.move.uci, node.notation]
            if let value = node.annotation { fields.append("ann=\(value.rawValue)") }
            if let value = node.comment { fields.append("comment=\(value.debugDescription)") }
            if let value = node.engineEval { fields.append("eval=\(value)") }
            if let value = node.engineBestMoveUCI { fields.append("best=\(value)") }
            if let value = node.clockSeconds { fields.append("clock=\(value)") }
            if node.positionBefore != (node.parent?.positionAfter ?? game.startPosition) { fields.append("BAD-POSITION") }
            lines.append("  " + fields.joined(separator: " "))
        }
        lines.append("  export: " + PGNExporter.export(game: game, tags: tags ?? PGNGame.OrderedTags()).debugDescription)
        lines.append("  moveText: " + PGNExporter.moveText(for: game.rootChildren).debugDescription)
        let numbered = PGNExporter.moveText(for: game.rootChildren, numberingFrom: game.startPosition)
        lines.append("  moveText(numbered): " + (numbered == PGNExporter.moveText(for: game.rootChildren) ? "same" : numbered.debugDescription))
        // Only capture success here: the projection test compares whole values.
        if let snapshot = try? GameTreeSnapshot(capturing: game) {
            lines.append("  treeSnapshot: nodes=\(snapshot.nodes.count) current=\(snapshot.currentNodeIndex.map(String.init) ?? "nil")")
        } else {
            lines.append("  treeSnapshot: capture-failed")
        }
        return lines.joined(separator: "\n")
    }

    static func reportDump(_ report: PGNLenientLoadReport, tags: PGNGame.OrderedTags, lenient: String?) -> String {
        let game = gameDump(report.game, tags: tags)
        let all = nodes(report.game)
        let firsts = report.firstAnnotationsByNodeID.map { id, annotation -> String in
            let index = all.firstIndex { $0.id == id }.map(String.init) ?? "missing"
            return "\(index):\(annotation.rawValue)"
        }.sorted().joined(separator: ",")
        let imputed = report.imputedMoves.map { "\($0.originalToken)->\($0.notation)@\($0.plyIndex)" }.joined(separator: ",")
        return [
            "",
            game == lenient ? "  game: as loadGame" : game,
            "  diagnostics=\(report.diagnostics) notices=\(report.notices)",
            "  firstAnnotations[\(firsts)] imputed[\(imputed)]",
            "  dropped=\(report.droppedMoveTokens) uncarried=\(report.uncarriedText) leading=\(report.leadingComments) headComments=\(report.headCommentsMovedToBranchPoint)",
            "  unterminated=\(report.hasUnterminatedBraceComment) differs=\(report.mainLineDiffersFromSnapshot) depth=\(report.exceedsExportVariationDepth) setupTag=\(report.hasUnrecognizedSetupTag) inconsistent=\(report.hasInconsistentMoveNumbers) order=\(report.variationOrder) uncertain=\(report.hasUncertainVariationPlacement) oversized=\(report.oversizedRecordsSkipped)",
            "  canReplace=\(report.canReplaceStoredText) canReplaceKeepingLeading=\(report.canReplaceStoredTextKeepingLeadingComments)",
        ].joined(separator: "\n")
    }

    /// Full detail for an unlimited replay; a limited one lists its moves.
    static func snapshotDump(_ line: ParsedMainLine, detailed: Bool = true) -> String {
        var lines = ["start=\(fen(line.startPosition)) diagnostics=\(line.diagnostics) notices=\(line.notices)"]
        guard detailed else {
            lines[0] += " moves=" + line.moves.map(\.move.uci).joined(separator: " ")
            return lines[0]
        }
        var previous = line.startPosition
        for move in line.moves {
            var fields = [move.move.uci, move.notation, move.positionAfter.fen]
            if move.positionBefore != previous { fields.append("BAD-POSITION") }
            previous = move.positionAfter
            if let value = move.annotation { fields.append("ann=\(value.rawValue)") }
            if let value = move.comment { fields.append("comment=\(value.debugDescription)") }
            if let value = move.engineEval { fields.append("eval=\(value)") }
            if let value = move.engineBestMoveUCI { fields.append("best=\(value)") }
            if let value = move.clockSeconds { fields.append("clock=\(value)") }
            lines.append("  " + fields.joined(separator: " "))
        }
        return lines.joined(separator: "\n")
    }
}
