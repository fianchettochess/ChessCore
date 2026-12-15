import XCTest
@testable import ChessCore

/// Chess960 (Fischer Random / Freestyle): castling by rook file, X-FEN and
/// Shredder-FEN, king-takes-rook UCI, and the PGN `[Variant]` tag.
///
/// What these gate: a 960 game imported from Lichess or Chess.com replays
/// with its castles, round-trips through FEN, PGN and the autosave snapshot,
/// and talks to an engine in `UCI_Chess960` notation. Each breaks by accident
/// whenever castling code assumes a king on e1 and rooks in the corners; the
/// user would lose the game at its first castle (dropped or truncated import,
/// a snapshot that will not restore, engine moves that do not parse).
final class Chess960Tests: XCTestCase {

    // MARK: - Perft

    private func perft(_ position: Position, _ depth: Int) -> Int {
        let moves = MoveGenerator.legalMoves(for: position)
        if depth <= 1 { return depth <= 0 ? 1 : moves.count }
        var nodes = 0
        for move in moves {
            var next = position
            MoveGenerator.applyMoveUnchecked(&next, move)
            nodes += perft(next, depth - 1)
        }
        return nodes
    }

    /// Published Chess960 perft counts, depths 1-4 (1-5 for positions 1 and 3). Source: Chess Programming
    /// Wiki, "Chess960 Perft Results" (https://www.chessprogramming.org/Chess960_Perft_Results),
    /// positions 1-10 of its table (Reinhard Scharnagl's set, chosen so castles
    /// are reachable at shallow depth). The FENs are Shredder-FEN as published.
    /// Debug builds stop each position at the first depth over a node budget,
    /// as `MoveGeneratorTests` does; `swift test -c release` checks every depth.
    func testPublishedChess960PerftCounts() {
        let table: [(fen: String, counts: [Int])] = [
            ("bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9", [21, 528, 12189, 326672, 8146062]),
            ("2nnrbkr/p1qppppp/8/1ppb4/6PP/3PP3/PPP2P2/BQNNRBKR w HEhe - 1 9", [21, 807, 18002, 667366]),
            ("b1q1rrkb/pppppppp/3nn3/8/P7/1PPP4/4PPPP/BQNNRKRB w GE - 1 9", [20, 479, 10471, 273318, 6417013]),
            ("qbbnnrkr/2pp2pp/p7/1p2pp2/8/P3PP2/1PPP1KPP/QBBNNR1R w hf - 0 9", [22, 593, 13440, 382958]),
            ("1nbbnrkr/p1p1ppp1/3p4/1p3P1p/3Pq2P/8/PPP1P1P1/QNBBNRKR w HFhf - 0 9", [28, 1120, 31058, 1171749]),
            ("qnbnr1kr/ppp1b1pp/4p3/3p1p2/8/2NPP3/PPP1BPPP/QNB1R1KR w HEhe - 1 9", [29, 899, 26578, 824055]),
            ("q1bnrkr1/ppppp2p/2n2p2/4b1p1/2NP4/8/PPP1PPPP/QNB1RRKB w ge - 1 9", [30, 860, 24566, 732757]),
            ("qbn1brkr/ppp1p1p1/2n4p/3p1p2/P7/6PP/QPPPPP2/1BNNBRKR w HFhf - 0 9", [25, 635, 17054, 465806]),
            ("qnnbbrkr/1p2ppp1/2pp3p/p7/1P5P/2NP4/P1P1PPP1/Q1NBBRKR w HFhf - 0 9", [24, 572, 15243, 384260]),
            ("qn1rbbkr/ppp2p1p/1n1pp1p1/8/3P4/P6P/1PP1PPPK/QNNRBB1R w hd - 2 9", [28, 811, 23175, 679699]),
        ]
        #if DEBUG
        let nodeBudget = 200_000
        #else
        let nodeBudget = Int.max
        #endif
        for (fen, counts) in table {
            guard let position = Position(fen: fen, variant: .chess960) else { return XCTFail("unreadable: \(fen)") }
            XCTAssertEqual(position.variant, .chess960, fen)
            for (index, count) in counts.enumerated() where count <= nodeBudget {
                XCTAssertEqual(perft(position, index + 1), count, "perft(\(index + 1)) \(fen)")
            }
            // The castling fast path stays the generator's castles.
            XCTAssertEqual(MoveGenerator.legalCastlingUCIs(for: position),
                           Set(MoveGenerator.legalMoves(for: position).filter(\.isCastling).map(\.uci)), fen)
        }
    }

    // MARK: - Castling rules

    private func castles(_ fen: String) throws -> [Move] {
        let position = try XCTUnwrap(Position(fen: fen, variant: .chess960))
        return MoveGenerator.legalMoves(for: position).filter(\.isCastling)
    }

    /// The cases the 960 rules add over standard chess, one row each:
    /// king already on its destination, king and rook swapping squares,
    /// a rook between the king and its destination, and a castling rook
    /// that shields the king's destination from an enemy rook (only the
    /// after-move check sees that one).
    func testChess960CastlingRules() throws {
        let rows: [(fen: String, uci: Set<String>, note: String)] = [
            ("4k3/8/8/8/8/8/8/6KR w K - 0 1", ["g1h1"], "king already on g1"),
            ("4k3/8/8/8/8/8/8/5KR1 w K - 0 1", ["f1g1"], "king and rook swap"),
            ("4k3/8/8/8/8/8/8/1KR5 w K - 0 1", ["b1c1"], "rook passes the king's destination"),
            ("4k3/8/8/8/8/8/8/RK6 w Q - 0 1", ["b1a1"], "queenside from b1"),
            ("4k3/8/8/8/8/8/8/rR4K1 w Q - 0 1", [], "rook b1 shields c1 from the a1 rook"),
            ("4k3/8/8/8/8/8/8/R1n1K2R w KQ - 0 1", ["e1h1"], "a piece on the path blocks O-O-O only"),
            ("4k3/8/8/8/8/8/8/R3K1NR w KQ - 0 1", ["e1a1"], "a piece on g1 blocks O-O only"),
            ("2r1k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", ["e1h1"], "king may not cross attacked c1"),
            ("1r2k3/8/8/8/8/8/8/R3K2R w KQ - 0 1", ["e1a1", "e1h1"], "b1 may be attacked"),
        ]
        for row in rows {
            XCTAssertEqual(Set(try castles(row.fen).map(\.uci)), row.uci, row.note)
        }
    }

    func testCastleAppliesKingAndRookAndUCIAndSANRoundTrip() throws {
        // King f1, rook h1, g1 empty: Kg1 (f1g1) and O-O (f1h1) both land on g1.
        let position = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/8/5K1R w K - 0 1"))
        XCTAssertEqual(position.variant, .standard, "KQkq alone does not imply Chess960")
        let chess960 = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/8/5K1R w K - 0 1", variant: .chess960))

        let castle = try XCTUnwrap(UCIParser.uciToMove("f1h1", in: chess960))
        XCTAssertTrue(castle.isCastling)
        XCTAssertEqual(castle.to, Square(algebraic: "g1"))
        XCTAssertEqual(MoveGenerator.algebraicNotation(for: castle, in: chess960), "O-O")
        XCTAssertEqual(PGNParser.parseMove("O-O", in: chess960), castle)

        let step = try XCTUnwrap(UCIParser.uciToMove("f1g1", in: chess960))
        XCTAssertFalse(step.isCastling)
        XCTAssertEqual(PGNParser.parseMove("Kg1", in: chess960), step)

        var after = chess960
        MoveGenerator.applyMoveUnchecked(&after, castle)
        XCTAssertEqual(after.fen, "4k3/8/8/8/8/8/8/5RK1 b - - 1 1")
        XCTAssertEqual(after.whiteKingSquare, Square(algebraic: "g1"))

        // The swap: king f1 and rook g1 exchange squares without losing either.
        var swap = try XCTUnwrap(Position(fen: "4k3/8/8/8/8/8/8/5KR1 w K - 0 1", variant: .chess960))
        MoveGenerator.applyMoveUnchecked(&swap, try XCTUnwrap(UCIParser.uciToMove("f1g1", in: swap)))
        XCTAssertEqual(swap.fen, "4k3/8/8/8/8/8/8/5RK1 b - - 1 1")

        // The standard reading of the same FEN never castles from f1.
        XCTAssertTrue(MoveGenerator.legalMoves(for: position).filter(\.isCastling).isEmpty)
    }

    func testStandardCastlesKeepTheirStandardEncoding() throws {
        let position = try XCTUnwrap(Position(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"))
        let ucis = Set(MoveGenerator.legalMoves(for: position).filter(\.isCastling).map(\.uci))
        XCTAssertEqual(ucis, ["e1g1", "e1c1"])
        XCTAssertTrue(MoveGenerator.legalMoves(for: position).allSatisfy { $0.castlingRookSquare == nil })

        let chess960 = try XCTUnwrap(Position(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", variant: .chess960))
        let ucis960 = Set(MoveGenerator.legalMoves(for: chess960).filter(\.isCastling).map(\.uci))
        XCTAssertEqual(ucis960, ["e1h1", "e1a1"])
    }

    func testARookLeavingOrCapturedEndsOnlyItsRight() throws {
        // Rooks on b1 (queenside) and g1 (kingside), king d1.
        var position = try XCTUnwrap(Position(fen: "1r1k2r1/8/8/8/8/8/8/1R1K2R1 w BGbg - 0 1", variant: .chess960))
        XCTAssertEqual(position.castlingRights, CastlingRights(
            whiteKingsideRookFile: 6, whiteQueensideRookFile: 1,
            blackKingsideRookFile: 6, blackQueensideRookFile: 1))
        MoveGenerator.applyMoveUnchecked(&position, try XCTUnwrap(UCIParser.uciToMove("g1g8", in: position)))
        XCTAssertEqual(position.castlingRights, CastlingRights(
            whiteKingsideRookFile: nil, whiteQueensideRookFile: 1,
            blackKingsideRookFile: nil, blackQueensideRookFile: 1))
        XCTAssertEqual(position.fen, "1r1k2R1/8/8/8/8/8/8/1R1K4 b Qq - 0 1")
    }

    // MARK: - FEN

    func testFENReadsAndWritesXFENAndShredderFEN() throws {
        let rows: [(input: String, variant: ChessVariant, xfen: String, shredder: String)] = [
            // Standard FENs are untouched; Shredder spells the corners.
            ("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1", .standard,
             "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
             "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w HAha - 0 1"),
            ("r3k2r/8/8/8/8/8/8/R3K2R w Kq - 3 20", .standard,
             "r3k2r/8/8/8/8/8/8/R3K2R w Kq - 3 20", "r3k2r/8/8/8/8/8/8/R3K2R w Ha - 3 20"),
            // Shredder in, X-FEN out: outermost rooks are K/Q.
            ("bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9", .chess960,
             "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w KQkq - 2 9",
             "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9"),
            // X-FEN in, read under Chess960.
            ("bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w KQkq - 2 9", .chess960,
             "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w KQkq - 2 9",
             "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9"),
            // An inner rook keeps its file letter in X-FEN.
            ("4k3/8/8/8/8/8/8/1K1RR3 w D - 0 1", .chess960,
             "4k3/8/8/8/8/8/8/1K1RR3 w D - 0 1", "4k3/8/8/8/8/8/8/1K1RR3 w D - 0 1"),
            ("4k3/8/8/8/8/8/8/1K1RR3 w K - 0 1", .chess960,
             "4k3/8/8/8/8/8/8/1K1RR3 w K - 0 1", "4k3/8/8/8/8/8/8/1K1RR3 w E - 0 1"),
        ]
        for row in rows {
            let position = try XCTUnwrap(Position(fen: row.input, variant: row.variant), row.input)
            XCTAssertEqual(position.fen, row.xfen, row.input)
            XCTAssertEqual(position.shredderFEN, row.shredder, row.input)
            XCTAssertEqual(Position(fen: position.fen, variant: position.variant), position, row.input)
            // Shredder-FEN reads back under Chess960 with the same rights.
            let reread = try XCTUnwrap(Position(fen: position.shredderFEN, variant: .chess960), row.input)
            XCTAssertEqual(reread.variant, .chess960, row.input)
            XCTAssertEqual(reread.castlingRights, position.castlingRights, row.input)
        }
    }

    func testFENRejectsContradictoryCastlingFields() {
        for fen in [
            "4k3/8/8/8/8/8/8/R3K2R w KH - 0 1",   // two kingside rights
            "4k3/8/8/8/8/8/8/R3K2R w AQ - 0 1",   // two queenside rights
            "4k3/8/8/8/8/8/8/R3K2R w E - 0 1",    // the king's own file
            "4k3/8/8/8/8/8/8/R3K2R w KX - 0 1",   // not a castling letter
        ] {
            XCTAssertNil(Position(fen: fen, variant: .chess960), fen)
            XCTAssertNil(Position(fen: fen), fen)
        }
    }

    /// Gates: a FEN read without a variant stays standard-only, as before
    /// Chess960. If `Position(fen:)` inferred 960 from file letters again, the
    /// kit's FEN paste, board setup and PGN import would silently start
    /// accepting positions they rejected, and play them under 960 castling.
    func testFENWithoutAVariantNeverReadsChess960() throws {
        for fen in [
            "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9",   // Shredder-FEN
            "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w HAha - 0 1",            // Shredder corners
            "4k3/8/8/8/8/8/8/1K1RR3 w D - 0 1",                                    // X-FEN inner rook
        ] {
            XCTAssertNil(Position(fen: fen), fen)
            XCTAssertNil(Position(strictFEN: fen), fen)
            XCTAssertEqual(Position.strictFENIssue(fen), .unreadable, fen)
            XCTAssertFalse(Game().loadFEN(fen), fen)
            XCTAssertEqual(try XCTUnwrap(Position(fen: fen, variant: .chess960), fen).variant, .chess960)
            XCTAssertTrue(Game().loadFEN(fen, variant: .chess960), fen)
        }
        // A PGN with that FEN and no Variant tag stays unreadable; with one, it loads as 960.
        let fen = "bqnb1rkr/pp3ppp/3ppn2/2p5/5P2/P2P4/NPP1P1PP/BQ1BNRKR w HFhf - 2 9"
        let bare = "[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n*\n"
        XCTAssertNil(PGNParser.startingPosition(for: try XCTUnwrap(PGNParser.parse(bare).first)))
        let tagged = "[Variant \"Chess960\"]\n" + bare
        XCTAssertEqual(PGNParser.startingPosition(for: try XCTUnwrap(PGNParser.parse(tagged).first))?.variant, .chess960)
    }

    /// Gates: admission of a 960 X-FEN when the caller chooses 960. `KQkq`
    /// with the king on g1 names rooks that standard chess cannot back (it
    /// needs e1), so without the variant parameter board setup or a paste
    /// could never admit an ordinary 960 position.
    func testStrictAdmissionReadsChess960WhenChosen() throws {
        let xfen = "bbqnnrkr/pppppppp/8/8/8/8/PPPPPPPP/BBQNNRKR w KQkq - 0 1"
        XCTAssertNil(Position.strictFENIssue(xfen, variant: .chess960))
        let admitted = try XCTUnwrap(Position(strictFEN: xfen, variant: .chess960))
        XCTAssertEqual(admitted.variant, .chess960)
        XCTAssertEqual(admitted.castlingRights, CastlingRights(
            whiteKingsideRookFile: 7, whiteQueensideRookFile: 5,
            blackKingsideRookFile: 7, blackQueensideRookFile: 5))
        // Standard admission still refuses it: the king is not on e1/e8.
        XCTAssertEqual(Position.strictFENIssue(xfen), .structure(.unsupportedCastlingRight(Square(file: 7, rank: 0))))
        XCTAssertNil(Position(strictFEN: xfen))
    }

    func testStartPositionNumbering() throws {
        let standard = try XCTUnwrap(Position.chess960(startPosition: 518))
        XCTAssertEqual(standard.fen, Position.initial().fen)
        XCTAssertEqual(standard.variant, .chess960)
        XCTAssertEqual(try XCTUnwrap(Position.chess960(startPosition: 0)).shredderFEN,
                       "bbqnnrkr/pppppppp/8/8/8/8/PPPPPPPP/BBQNNRKR w HFhf - 0 1")
        XCTAssertNil(Position.chess960(startPosition: 960))
        XCTAssertNil(Position.chess960(startPosition: -1))

        var seen = Set<String>()
        for number in 0..<960 {
            let position = try XCTUnwrap(Position.chess960(startPosition: number))
            let rank = (0..<8).map { position[Square(file: $0, rank: 0)]!.type }
            let bishops = rank.indices.filter { rank[$0] == .bishop }
            let rooks = rank.indices.filter { rank[$0] == .rook }
            let king = try XCTUnwrap(rank.firstIndex(of: .king))
            XCTAssertEqual(bishops.count, 2)
            XCTAssertNotEqual(bishops[0] % 2, bishops[1] % 2, "bishops on opposite colours, SP \(number)")
            XCTAssertTrue(rooks[0] < king && king < rooks[1], "king between rooks, SP \(number)")
            XCTAssertEqual(position.consistentFEN, position.fen, "every right is backed, SP \(number)")
            seen.insert(position.fen)
        }
        XCTAssertEqual(seen.count, 960)
    }

    // MARK: - Variant tag

    /// The one list of variant names: FianchettoKit's importers skip games
    /// by it, so a name moving between rows changes which games import and
    /// which skip notice the user sees.
    func testPGNVariantTagNames() {
        let rows: [(String?, ChessVariant.TagClassification)] = [
            (nil, .supported(.standard)), ("", .supported(.standard)), (" \t\n", .supported(.standard)),
            ("?", .supported(.standard)), (" ? ", .supported(.standard)), ("Standard", .supported(.standard)),
            ("chess", .supported(.standard)), ("Normal", .supported(.standard)),
            ("From Position", .supported(.standard)), ("from_position", .supported(.standard)),
            ("Chess960", .supported(.chess960)), ("chess 960", .supported(.chess960)),
            ("\tChess960\r\n", .supported(.chess960)), ("Fischerandom", .supported(.chess960)),
            ("Fischer Random", .supported(.chess960)), ("Fischer Random Chess", .supported(.chess960)),
            ("Chess960 Fischer Random", .supported(.chess960)), ("chess960_fischer-random", .supported(.chess960)),
            ("Freestyle", .supported(.chess960)), ("Freestyle Chess", .supported(.chess960)),
            ("960", .supported(.chess960)),
            ("Crazyhouse", .unsupported(name: "Crazyhouse")), ("\tKing of the Hill\n", .unsupported(name: "King of the Hill")),
            ("??", .unsupported(name: "??")),
            // Punctuation alone names no variant, and only spaces, hyphens and
            // underscores are ignored inside a name (the kit's import rule).
            ("-", .unsupported(name: "-")), ("_", .unsupported(name: "_")), ("- _", .unsupported(name: "- _")),
            ("chess\t960", .unsupported(name: "chess\t960")),
        ]
        for (tag, expected) in rows {
            XCTAssertEqual(ChessVariant.classify(pgnVariantTag: tag), expected, tag ?? "nil")
            XCTAssertEqual(ChessVariant(pgnVariantTag: tag), expected.variant, tag ?? "nil")
        }
    }

    // MARK: - PGN

    /// A Lichess-style export of Chess960 start position 0: X-FEN `KQkq`, the
    /// king on g1, and both sides castling short with the king staying put.
    static let lichessStylePGN = """
        [Event "Casual"]
        [Result "*"]
        [Variant "Chess960"]
        [SetUp "1"]
        [FEN "bbqnnrkr/pppppppp/8/8/8/8/PPPPPPPP/BBQNNRKR w KQkq - 0 1"]

        1. f4 f5 2. Rf3 Rf6 3. O-O O-O *

        """

    func testChess960PGNLoadsReplaysAndExportsByteIdentically() throws {
        for name in ["Chess960", "Fischerandom", "Freestyle"] {
            let pgn = Self.lichessStylePGN.replacingOccurrences(of: "Chess960", with: name)
            let game = Game()
            XCTAssertTrue(game.loadPGN(pgn), name)
            XCTAssertEqual(game.variant, .chess960, name)
            XCTAssertEqual(game.mainLine.map(\.move.uci), ["f2f4", "f7f5", "f1f3", "f8f6", "g1h1", "g8h8"], name)
            XCTAssertEqual(game.position.fen, "bbqnnrk1/ppppp1pp/5r2/5p2/5P2/5R2/PPPPP1PP/BBQNNRK1 w - - 4 4", name)
            XCTAssertEqual(game.exportPGN(), pgn, name)
        }
    }

    func testANewChess960GameExportsVariantAndFEN() throws {
        let game = Game()
        let start = try XCTUnwrap(Position.chess960(startPosition: 0))
        XCTAssertTrue(game.loadFEN(start.fen, variant: .chess960))
        let tags = PGNExporter.defaultTags(for: game, date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(tags["Variant"], "Chess960")
        XCTAssertEqual(tags["SetUp"], "1")
        XCTAssertEqual(tags["FEN"], "bbqnnrkr/pppppppp/8/8/8/8/PPPPPPPP/BBQNNRKR w KQkq - 0 1")

        // Standard 518 under Chess960 rules is still a Chess960 game.
        let sp518 = Game()
        XCTAssertTrue(sp518.loadFEN(Position.initial().fen, variant: .chess960))
        XCTAssertEqual(PGNExporter.defaultTags(for: sp518)["Variant"], "Chess960")
        XCTAssertNil(PGNExporter.defaultTags(for: Game())["Variant"])
    }

    // MARK: - Stored formats

    /// STORED FORMAT golden: the autosave snapshot of the Lichess-style game.
    /// Standard snapshots write no `variant` key (their goldens live in
    /// GameTreeSnapshotTests); a Chess960 one must, or it restores as standard.
    static let snapshotGolden = #"{"currentNodeIndex":5,"nodes":[{"moveUCI":"f2f4"},{"moveUCI":"f7f5","parentIndex":0},{"moveUCI":"f1f3","parentIndex":1},{"moveUCI":"f8f6","parentIndex":2},{"moveUCI":"g1h1","parentIndex":3},{"moveUCI":"g8h8","parentIndex":4}],"schemaVersion":2,"startFEN":"bbqnnrkr\/pppppppp\/8\/8\/8\/8\/PPPPPPPP\/BBQNNRKR w KQkq - 0 1","variant":"chess960"}"#

    func testChess960SnapshotGolden() throws {
        let game = Game()
        XCTAssertTrue(game.loadPGN(Self.lichessStylePGN))
        game.loadedTags = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(GameTreeSnapshot(capturing: game))
        XCTAssertEqual(String(decoding: bytes, as: UTF8.self), Self.snapshotGolden)

        // The one-pass loader's own projection writes the same bytes.
        let parsed = try XCTUnwrap(PGNParser.parseCounted(Self.lichessStylePGN).games.first)
        let tree = try XCTUnwrap(PGNParser.load(parsed, options: PGNLoadOptions(reportsLoss: false)).tree)
        XCTAssertEqual(String(decoding: try encoder.encode(tree.gameTreeSnapshot()), as: UTF8.self), Self.snapshotGolden)

        let decoded = try JSONDecoder().decode(GameTreeSnapshot.self, from: Data(Self.snapshotGolden.utf8))
        let restored = Game()
        try restored.restore(from: decoded)
        XCTAssertEqual(restored.variant, .chess960)
        XCTAssertEqual(restored.position, game.position)
    }

    /// STORED FORMAT golden for `CastlingRights`: standard rights encode the
    /// four keys synthesized `Codable` always wrote; an off-corner rook adds
    /// its file.
    func testCastlingRightsCodableGolden() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let standard = #"{"blackKingside":true,"blackQueenside":false,"whiteKingside":true,"whiteQueenside":true}"#
        let rights = CastlingRights(whiteKingside: true, whiteQueenside: true, blackKingside: true, blackQueenside: false)
        XCTAssertEqual(String(decoding: try encoder.encode(rights), as: UTF8.self), standard)
        XCTAssertEqual(try JSONDecoder().decode(CastlingRights.self, from: Data(standard.utf8)), rights)

        let chess960 = #"{"blackKingside":false,"blackQueenside":true,"blackQueensideRookFile":1,"whiteKingside":true,"whiteKingsideRookFile":6,"whiteQueenside":true}"#
        let rights960 = CastlingRights(whiteKingsideRookFile: 6, whiteQueensideRookFile: 0,
                                       blackKingsideRookFile: nil, blackQueensideRookFile: 1)
        XCTAssertEqual(String(decoding: try encoder.encode(rights960), as: UTF8.self), chess960)
        XCTAssertEqual(try JSONDecoder().decode(CastlingRights.self, from: Data(chess960.utf8)), rights960)
    }
}
