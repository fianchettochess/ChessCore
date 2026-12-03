import Testing
@testable import ChessCore

@Suite("Shared tag, lexical, and adjudication contracts")
struct SharedConsolidationTests {

    // Gates: GameTagCodec ASCII fast path agrees with the Character-level
    // reference decoder/encoder across escapes, empty keys, CR, and Unicode.
    @Test(arguments: [
        "",
        "Event=Casual;Site=https://lichess.org/abc;White=Alice;Black=Bob",
        #"Key\=1=Val\;2\\3;Trailing=abc\"#,
        "=emptyKey;Valid=ok;;NoEquals;Another=x=y",
        "Event=Café;White=Владимир;Black=名",
        "Event=Line1\r\nLine2;Site=CR\rOnly",
    ])
    func tagCodecFastPathMatchesUnicodeReference(encoded: String) {
        let fastOrdered = GameTagCodec.decodeOrdered(encoded)
        let refPairs = GameTagCodec.walkPairsUnicode(encoded)
        var refOrdered = PGNGame.OrderedTags()
        for (k, v) in refPairs { refOrdered[k] = v }

        #expect(fastOrdered.orderedKeys == refOrdered.orderedKeys)
        for key in refOrdered.orderedKeys {
            #expect(fastOrdered[key] == refOrdered[key], "value mismatch for key \(key)")
            let expectedFirst = refPairs.first(where: { $0.0 == key })?.1
            #expect(GameTagCodec.firstValue(forKey: key, in: encoded) == expectedFirst, "firstValue mismatch for \(key)")
        }
        #expect(GameTagCodec.firstValue(forKey: "MissingKey", in: encoded) == nil)
        #expect(GameTagCodec.encode(fastOrdered) == GameTagCodec.encodeUnicode(fastOrdered))
    }

    // Gates: PGNLexical helpers match the comment, brace, header, and move-1
    // restart rules shared by PGNParser and streaming record splitters.
    @Test func pgnLexicalRules() {
        #expect(PGNLexical.advanceBraceComment(false, across: "1. e4 {open") == true)
        #expect(PGNLexical.advanceBraceComment(true, across: "; still comment }") == false)
        #expect(PGNLexical.advanceBraceComment(false, across: "; {ignored after semicolon") == false)

        #expect(PGNLexical.isSingleBraceComment("{hello}"))
        #expect(!PGNLexical.isSingleBraceComment("{a} {b}"))
        #expect(!PGNLexical.isSingleBraceComment("hello"))

        #expect(PGNLexical.nextBraceDisposition(in: "abc}def".utf8) == .closing(offset: 3))
        #expect(PGNLexical.nextBraceDisposition(in: "abc{def}".utf8) == .opening)
        #expect(PGNLexical.nextBraceDisposition(in: "abcdef".utf8) == nil)

        #expect(PGNLexical.isStrictTagHeaderLine(#"[Event "World Championship"]   "#))
        #expect(!PGNLexical.isStrictTagHeaderLine(#"[Event "Bad\Quote"]"#))
        #expect(!PGNLexical.isStrictTagHeaderLine(#"[Event "Bracket]"]"#))
        #expect(!PGNLexical.isStrictTagHeaderLine("1. e4 e5"))

        var state = PGNLexical.LeadingTriviaState()
        #expect(PGNLexical.scanLeadingTrivia(state, across: "% escape line") == .continueLine(state))
        if case .continueLine(let s1) = PGNLexical.scanLeadingTrivia(state, across: "{comment") {
            state = s1
            #expect(state.inComment)
        } else {
            Issue.record("expected continueLine inside unclosed comment")
        }
        #expect(PGNLexical.scanLeadingTrivia(state, across: "} $1 1. e4") == .restartAtMoveOne)
        #expect(PGNLexical.scanLeadingTrivia(.init(), across: "1... e5") == .otherToken)
        #expect(PGNLexical.scanLeadingTrivia(.init(), across: "2. Nf3") == .otherToken)
    }

    // Gates: GameState.adjudicate enforces exact FIDE precedence and never
    // double-counts a custom FEN start with a nonzero halfmove clock.
    @Test func gameStateAdjudicatePrecedenceAndCustomFENStart() throws {
        // Checkmate beats 75-move rule even when halfmoveClock >= 150.
        let mateAt150 = try #require(Position(fen: "7k/6Q1/6K1/8/8/8/8/8 b - - 150 90"))
        #expect(GameState.adjudicate(
            position: mateAt150,
            legalMoves: MoveGenerator.legalMoves(for: mateAt150),
            priorRepetitionKeys: []
        ) == .checkmate)

        // 75-move automatic draw when legal moves exist.
        let drawAt150 = try #require(Position(fen: "4k3/8/8/8/8/8/4Q3/4K3 w - - 150 90"))
        #expect(GameState.adjudicate(
            position: drawAt150,
            legalMoves: MoveGenerator.legalMoves(for: drawAt150),
            priorRepetitionKeys: []
        ) == .draw)

        // Custom FEN with halfmoveClock == 10 and only 1 prior match (2 total) is NOT repetition.
        let custom = try #require(Position(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 10 20"))
        let moves = MoveGenerator.legalMoves(for: custom)
        #expect(GameState.adjudicate(
            position: custom,
            legalMoves: moves,
            priorRepetitionKeys: [custom.repetitionKey]
        ) == .playing)
        #expect(GameState.adjudicate(
            position: custom,
            legalMoves: moves,
            priorRepetitionKeys: [custom.repetitionKey, custom.repetitionKey]
        ) == .repetition)
    }
}
