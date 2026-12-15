# Changelog

All notable changes to ChessCore are documented here.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
ChessCore is pre-1.0: **under `0.x` the minor is the breaking position**, so
`0.8.0 → 0.9.0` may break source compatibility and `0.7.1 → 0.7.2` may not.
Depend on it with `.upToNextMinor(from:)` rather than `from:` — SwiftPM does not
special-case `0.x`, so `from: "0.9.0"` spans `0.9.0 ..< 1.0.0` and would accept a
breaking `0.10.0`.

Published tags are never moved or re-cut.

## [Unreleased]

## [0.18.0] — 2026-12-15

Breaking under `0.x`: removals and deprecations are listed below.

### Added

- Chess960 (Fischer Random / Freestyle). `ChessVariant` (`.standard`,
  `.chess960`) on `Position.variant` and `Game.variant`; standard is the default
  and standard games are unchanged byte for byte (FEN, UCI, SAN, PGN, snapshots).
  `CastlingRights` stores each right as its rook's file (`…RookFile`; the four
  `Bool`s remain as views). Castling follows the 960 rules (king to g/c, rook to
  f/d, path empty but for the two pieces, king never crosses an attacked square,
  king or rook may already stand on its destination). A 960 castle keeps `to` as
  the king's destination, names its rook in `Move.castlingRookSquare`, and writes
  UCI king-takes-rook (`e1h1`); SAN stays `O-O` / `O-O-O`.
  `Position(fen:variant: .chess960)` reads X-FEN and Shredder-FEN;
  `Position(fen:)` stays standard-only and still rejects castling file letters,
  so 960 is never inferred from a FEN. `strictFENIssue(_:variant:)` and
  `init(strictFEN:variant:)` admit a 960 FEN when the caller passes `.chess960`
  (default `.standard`). `fen` writes X-FEN for 960 and `shredderFEN` the Shredder
  form. `Position.chess960(startPosition:)` builds SP 0…959. PGN reads
  `[Variant "Chess960" | "Fischerandom" | "Chess960 Fischer Random" | "Freestyle"]` (`ChessVariant(pgnVariantTag:)`,
  `nil` for unsupported variants) and new 960 games export `[Variant "Chess960"]`.
  `ChessVariant.classify(pgnVariantTag:)` returns a `TagClassification`
  (`.supported(ChessVariant)` / `.unsupported(name:)`) and is the one list of
  variant names for PGN tags, Lichess `variant` and Chess.com `rules`; a missing,
  empty, whitespace-only or `?` tag is standard; case, spaces, hyphens and
  underscores are ignored, and a tag of punctuation alone is unsupported.
  `GameTreeSnapshot.variant` adds a `"variant"` key only for 960 snapshots;
  `CastlingRights` `Codable` adds a rook-file key only off the corners.
- `PGNParser.load(_:options:)`: one pass over a game's tokens builds the move
  tree (`PGNTree`, a flat `Sendable` value), the loss report (`PGNLoadReport`)
  and, on request, the main-line snapshot (`ParsedMainLine`). `PGNTree` projects
  to a live `Game` (`makeGame()`) and to a `GameTreeSnapshot`
  (`gameTreeSnapshot()`). `PGNLenientLoadReport.report` exposes the same facts
  keyed by node index. Outputs of every existing entry point are unchanged
  (pinned by a literal golden corpus).
- `PlacementSearch`: the pruned, deepenable breadth-first search behind
  `Game.reconcilePath(from:toPlacementOf:maxPly:)`, public so callers can
  deepen several start positions in cost order.

### Changed

- `PGNParser.parseEngineComment(_:)` and the replay's loss accounting read a
  printable-ASCII comment (`[%clk]`, `[%eval]`, `; best`, prose) from its bytes
  instead of regular expressions, with the same results; replay of
  clock-annotated games is about 3.5x faster. Other comments read as before.
- `Game.reconcilePath(from:toPlacementOf:maxPly:)` now keys positions by a
  compact placement key and prunes positions too far from the target to reach
  it in time; results are unchanged (shortest path, first in move-generation
  order among equals).
- `pieceTypeFromChar` is now internal.
- A load reads its tree, report and main line in one walk of the tokens. Nested
  variations no longer cost two extra placement replays, and the report no
  longer replays the main line again. A parenthesized promotion read for a
  snapshot still takes a second walk for its 0.17.1 diagnostics.
- `PGNLenientLoadReport`'s fact properties are now computed from `report`
  (read-only, as before); its internal memberwise initializer is gone.
- `PGNImputedMove` is `Sendable`.
- PGN reading works on UTF-8 bytes: `parse` / `parseCounted` (line split,
  trimming, brace and tail tracking), `tokenize` and its scan, and the
  move-word readers read a character that is one ASCII byte from that byte, and
  every other character (non-ASCII, CR LF, a combining mark after a delimiter,
  U+037E which equals `;`) through `String` as before, so games, tags, tokens
  and reports are unchanged. In a release build the golden corpus parses about
  3.5x and replays about 1.7x faster. `tokenize` now uses that one scanner for
  all text.
- `Package.swift` no longer declares `swift-docc-plugin`, so resolving
  ChessCore no longer fetches its dependency chain. Build the API docs with the
  steps in `docs-site/docs/installation.md`.

### Deprecated

- `PGNParser.loadGame(from:)` (both overloads), `loadGameWithReport(from:)`,
  `loadGameWithImputation(from:)`, `loadGame(from:maximumTreeNodes:)`,
  `parseMainLineSnapshot(from:pliesLimit:)` and
  `mainLineSnapshot(fromMoveText:pliesLimit:)`: use `load(_:options:)`. They
  remain for this minor and return what they did before.

### Removed

- `Position.stockfishSafeFEN` (deprecated alias): use `consistentFEN`.
- `tokenizeWithDiagnostics`: use `tokenizeWithVariationDiagnostics`.
- `PGNParser.fastScanAgrees` (SPI `FastScanAudit`): `tokenize` has one byte
  scanner, so there is no second scanner to audit.

## [0.17.5] — 2026-12-02

### Added

- `PGNLexical`: shared PGN lexical line- and byte-scanning helpers
  (`advanceBraceComment`, `isSingleBraceComment`, `nextBraceDisposition`,
  `isStrictTagHeaderLine`, `LeadingTriviaState`, `scanLeadingTrivia`) so
  streaming PGN record splitters and `PGNParser` use one lexical owner.
- `GameState.adjudicate(position:legalMoves:priorRepetitionKeys:)` and
  `GameState.isThreefoldRepetition(currentKey:halfmoveClock:priorRepetitionKeys:)`:
  single FIDE game-state verdict adjudicator shared by move trees (`Game`) and
  value-type play lines.

### Changed

- `GameTagCodec` (`encode`, `decode`, `decodeOrdered`, `firstValue`) now uses a
  byte-level ASCII fast path (no carriage return) while preserving the exact
  Unicode and escape fallback semantics.

## [0.17.4] — 2026-11-20

### Changed

- `PGNParser.tokenize` walks ASCII move text (no carriage return) byte by
  byte instead of by `Character`, for the same tokens. Any other text takes
  the existing path. A test-only audit, `PGNParser.fastScanAgrees` (SPI
  `FastScanAudit`), compares the two.

## [0.17.3] — 2026-11-13

### Fixed

- The test suite builds on Linux and Windows again: a 0.17.2 reader test
  imported Apple-only CryptoKit. The library is unchanged from 0.17.2; this
  release exists because published tags are never re-cut.

### Changed

- CI runs the current toolchain, Swift 6.4.2 (was 6.3.3), on Windows. The
  Linux floor job stays on 6.0, the declared minimum.

## [0.17.2] — 2026-11-13

### Added

- `PGNLoadNotice`: non-fatal observations on parsed games, reports and
  main-line snapshots (`notices`). The first is `.inferredPawnCapture`, when a
  pawn move written without its file letter is read as a capture
  (`1. e4 d5 2. d5`). The game, its tokens and its identity are unchanged, and
  notices never mean a game is unusable.
- `PGNRecordDiagnostic.oversizedRecordsSkipped`: `parse()` now reports a
  record it skipped for size instead of silently replacing a first record with
  the next game.
- `PGNExporter.moveText(for:numberingFrom:)`: opt-in move numbering for games
  that start from a FEN. Numbers follow the FEN's fullmove number and side to
  move, and Black's first move is written `N...`. `moveText(for:)` is
  byte-identical to 0.17.1; stored movetext and identities depend on it.
- `a8(Q)` promotion spelling.

### Fixed

- `GameTreeSnapshot` capture and encoding refuse what the reader refuses:
  more than 4,096 tags, more nodes than `PGNParser.maximumMoveTreeNodes`, or
  an empty tag key. A caller now learns at save time and keeps its previous
  autosave; before, the snapshot was written and then refused on load, losing
  the whole autosaved board. Snapshots 0.17.1 could read are encoded
  byte-identically.

### Unchanged

- `PGNDiagnostic` keeps exactly its 0.17.1 cases. Code that treats any
  diagnostic as "this game is unusable" accepts every game it accepted before.

## [0.17.1] — 2026-11-13

### Changed

- `MoveNode.isOnMainLine` now includes only the game's first root child and
  its first-child chain. Alternative first moves and all their descendants
  are variations. Stored snapshots and PGN text formats are unchanged.

## [0.17.0] — 2026-11-07

### Added

- Strict admission for new positions: `Position.strictFENIssue(_:)`,
  `Position.init?(strictFEN:)` and `Position.structuralIssues`, reporting
  `Position.FENAdmissionIssue` and `Position.StructuralIssue`. Use them only
  where a position enters from outside the library (board setup, a pasted FEN,
  a new PGN import); `Position(fen:)`, PGN loading and snapshot restore are
  unchanged and still read every FEN they read before.
- `StructuralIssue` cases: `missingKing`, `duplicateKing`, `pawnOnBackRank`,
  `sideNotToMoveInCheck`, `unsupportedCastlingRight`, `invalidEnPassantTarget`
  and `occupiedEnPassantOrigin`. `FENAdmissionIssue` adds `unreadable` and
  `emptyRankSegment` (a `//` or a leading or trailing slash). New cases may be
  added in a minor release.

### Changed

- A move word with an attached NAG too large for `Int` keeps its move and the
  rest of its line; previously both were dropped. The word is reported as
  uncarried, so it is not safe to replace using the lenient report alone.
  Tokens, `tokenText` and game identity are unchanged.
- `UCIOutputParser.parseInfo` and `parseBestMove` ignore a trailing CR, LF or
  CRLF, so engines that write CRLF line endings report scores and best moves.
  `UCIParser.uciToMove` is unchanged and still refuses a move with any
  trailing character.
- Score negation and White-POV conversion saturate: an engine score of
  `Int.min` negates to `Int.max` instead of trapping, and `displayText`
  formats it without trapping.

## [0.16.0] — 2026-11-02

### Added

- `PGNParser.parseCounted(_:)` reports oversized records skipped and whether
  one preceded the first returned game. `parse(_:)` continues to return games
  alone. `loadGame(from: String)` returns `nil` if the first record was skipped.
- `PGNParser.parseMoveWord(_:in:)` reads movetext words with attached notation;
  `parseMove(_:in:)` remains the strict single-move entry point.

### Changed

- PGN reading keeps bracketed note lines within their game when the record
  boundary rules permit it, and accepts a valid unquoted FEN tag. A blank line
  before a bracketed note can still split a game. Re-importing affected files
  can produce a new row when the resulting tokens or tags differ.
- Replay reads attached ellipses, NAGs, evaluation glyphs and certain promotion
  spellings, including in variations. Respelled words are reported as
  uncarried, so they are not safe to replace using the lenient report alone.
  Main-line snapshots also skip the same notation noise as the loader.
- Two dots now identify Black's move number. This can change rewrite eligibility
  in either direction. In nested variations eligibility alone does not guarantee
  unchanged identity; callers must compare stored and exported identity before
  replacing an unpinned row. The tokenizer and `tokenText` are unchanged.
- A pawn capture inferred without its source file remains readable, but the
  lenient report refuses replacing its original text.

### Fixed

- An occupied en-passant target in a FEN is dropped, preventing duplicate or
  illegal captures. For these positions, which cannot arise from legal play,
  FEN and `positionKey` now contain `-` for en passant. FianchettoKit’s
  endgame `sourceDigest` and continuity fingerprint also change, causing
  re-extraction and cross-version fingerprint differences; extraction can change
  between completed and rejected. Repertoire root `anchorFEN` changes too,
  so re-import can produce a different companion chapter ID. An older build can
  miss a lookup made with the new key if it stored the former occupied target.

## [0.15.0] — 2026-11-02

### Changed

- Positions with only kings and bishops on squares of one color are dead
  positions. `gameState` can now report a draw, changing an exported Result.

### Added

- Lenient load reports expose `leadingComments` and
  `canReplaceStoredTextKeepingLeadingComments` for callers preserving those
  comments separately.
- Perft regressions cover mirrored positions and special moves.

### Fixed

- PGN parsing accepts a leading byte order mark; default PGN dates use a fixed
  locale and calendar; pasted FEN fields accept whitespace separators.
- Tag recovery remains compatible with stored rows. The `½-½` spelling stays a
  move token, preserving existing replay behavior.
- Exported fractional clock readings carry rounding into minutes and hours.

## [0.14.1] — 2026-11-01

### Added

- Lenient load reports expose the first written annotation for each node, while
  retaining the tree's existing annotation behavior.

### Fixed

- PGN escape lines beginning with `%` no longer produce move tokens.

## [0.14.0] — 2026-11-01

### Changed

- Reading: text written by 0.11.4, which places a sub-variation before the next
  move of its line, now reads as written when move numbers decide it. Standard
  PGN reads as before. Numberless text legal in both orders reads standard.

### Added

- `PGNLenientLoadReport`: uncertain variation placement and `uncarriedText`, both
  included in `canReplaceStoredText`. A row with text the exporter can't carry,
  such as a pre-game comment or an unmapped NAG, is not safe to rewrite.
- `PGNGame.variationWrittenOffsets`, and a labelled accessor carrying them for
  callers that build a `PGNGame` by hand.

## [0.13.2] — 2026-11-01

### Added

- `PGNParser.isMoveTextNotation(_:)`: whether a move-text word is notation rather
  than a move, for callers that replay tokens by hand.

## [0.13.1] — 2026-10-31

### Fixed

- Black's move marker written as its own word (`1. ... e5`, `1 ... e5`) no
  longer reads as an inconsistent move number.

## [0.13.0] — 2026-10-31

### Added

- Lenient loading reports dropped moves, replay differences and export limits;
  opt-in imputation reports inferred moves, and tokenization exposes diagnostics.

### Changed

- Default export includes setup and FEN tags for nonstandard starts.
- Tag values are normalized to one line; tag names are skipped only if empty,
  containing a line break, or containing a double quote.

## [0.12.0] — 2026-10-31

Source-breaking only in a new public `PGNDiagnostic` case. Stored PGN stays
readable; some generated text and some lenient parsing change, as noted.

### Added

- **`PGNDiagnostic.unterminatedBraceComment`**, set when a `{` comment never
  closes, including one that runs to the end of the file.

### Changed

- **Generated SAN marks castling that gives check or mate** (`O-O+`, `O-O-O#`).
  Text a consumer regenerates can therefore differ from text it stored, so
  compare moves rather than raw tokens.
- **Nested variations export after their move**, so a depth-2 or deeper tree
  round-trips. Old-order text still reads correctly when its nested line replays
  only from the old position; a line legal from both stays in the standard place.
- **`PGNParser.parseMove` follows a strict grammar.** Lowercase or unknown piece
  letters, stray `x`, and junk after `=` no longer resolve to a move. An explicit
  `P`, ChessUp coordinates and hyphenated long algebraic still parse.
- **The throwing `loadGame` reports an unreadable main-line move** as
  `unparseableMainlineMove`. The lenient overloads still skip it and continue.
  A bad token in a variation now drops the rest of that variation.
- **Detached markup is passed over on every path**: `!`, `...`, `e.p.`, `+=`,
  `+-`, `=`, `N`, `±` and `ep`. The snapshot path used to discard such games.

### Fixed

- A column-0 `[Event` line after a blank line ends a comment that never closes,
  so later records are no longer swallowed.
- Non-finite, negative or absurd clock readings are dropped on parse and restore
  and omitted on export, instead of trapping.
- Huge FEN counters no longer trap. They stay as written, and moves saturate.
- `Game.exportPGN` and `MoveNode.isOnMainLine` no longer overflow the stack on
  a line at the node limit.

## [0.11.3] — 2026-10-07

A behaviour fix only; no source break.

### Fixed

- **PGN Result headers agree with the closing movetext token.** Rules endings
  take precedence over contradictory supplied results; decided off-board
  results still apply when the board cannot decide. Supplied sparse tags remain
  sparse, preserving the lossless game-tree snapshot contract.

## [0.11.2] — 2026-09-22

A behaviour fix only; no source break.

### Fixed

- **An engine best move wrapped onto its own line is still the best move.**
  The exporter wraps movetext at any space, inside comments too, so
  `{+0.34; best Qh5}` could export with `best` and `Qh5` on two lines, and
  `parseEngineComment` only recognised `best` followed by a literal space.
  0.11.1's trim reaches the ends of each `;` part, not a break in the middle
  of one, so a reader handed movetext directly (rather than through `parse`,
  which joins lines) lost the move. Any whitespace now separates `best` from
  its move. Reported by the Fianchetto Windows face.

## [0.11.1] — 2026-09-22

Additive and behaviour fixes only; no source break.

### Fixed

- **A game that ended off the board exports its real result.** `GameState`
  has no case for resignation, time forfeit or an agreed draw, so the
  exporter closed such a game's movetext with `*` even when the Result tag
  said `1-0` — a document whose token and tag disagree. The closing token now
  comes from the board when it can decide, and otherwise from a decided
  Result tag.
- **The reader no longer lets a `*` token override a decided Result tag.**
  `PGNGame.resultText` prefers a decided closing token, then a decided tag,
  then `*`.
- **Engine comments tolerate line breaks.** `parseEngineComment` trimmed
  spaces but not newlines, so an evaluation after a wrapped `;` read as prose.
- **A bare mate marker reads back as an evaluation.** `M` / `-M` (a forced
  mate whose distance was not known) was written by FianchettoKit and read
  back as a comment; it is now an evaluation.

### Added

- `PGNGame.decidedResults` — the three decided result strings.

## [0.11.0] — 2026-09-03

Breaking. Phase 2 of the `PieceColor`/`PieceType` serialization migration —
phase 1 (0.10.3) taught the decoder to read the string form ahead of anything
writing it; this flips the encoder to write it.

### Changed

- **`PieceColor` and `PieceType` now encode as a bare string** —
  `PieceColor.white` writes `"white"`, `PieceType.knight` writes `"knight"` —
  matching `persistenceKey`, instead of the keyed container synthesized
  `Codable` used to produce (`{"white":{}}`, `{"knight":{}}`). A `Piece`
  encodes accordingly: `{"color":"white","type":"knight"}` rather than
  `{"color":{"white":{}},"type":{"knight":{}}}`.

  The decoder is unchanged and unaffected: it has accepted both forms since
  0.10.3 and keeps doing so, so blobs written before this release still load.
  Only the shape of newly-written blobs changes. Nothing else in this package
  persists a `PieceColor` or `PieceType` outside `persistenceKey`/`Codable`,
  so no other symbol moves.

## [0.9.1] — 2026-08-19

Additive. No source-compatibility change.

### Added

- `Position.hasMatingMaterial(for:)` — whether ONE named side retains material
  that could deliver mate.

  This is not the question `hasInsufficientMaterial` answers. That property asks
  whether NEITHER side can mate (a dead position) and therefore returns `false`
  as soon as any pawn, rook or queen is on the board, whichever colour owns it.
  A flag fall needs the per-colour question: FIDE 6.9 draws the game when the
  player who did NOT run out of time cannot checkmate. Without this, a player
  holding a bare king is awarded the win when the opponent's clock expires —
  and because a queen on the board makes the position "not dead", the bilateral
  property never intervenes.

  **Which definition.** FIDE 6.9 says the opponent must be unable to mate "by
  any possible series of legal moves", and *any* series includes the flagged
  player cooperating — so the literal test is whether a helpmate exists, under
  which K+N against K+P is a win on time. This implements the common convention
  instead (Lichess, chess.com, most engines): judge the would-be winner's
  material alone. That choice is deliberate and documented on the property; a
  reader comparing it with the rulebook will find it diverges, and that
  divergence is the decision rather than a defect.

## [0.9.0] — 2026-08-01

Breaking. A pre-publication pass over the public surface, removing symbols that
named product concepts rather than chess ones. Entries below give the
replacement to write.

### Removed

- **`Game.restoreDrillSnapshot(_:)`.** The body was `isEmpty ? newGame() :
  loadPGN(_:)`, and both of those are public. Write the branch at the call site:

  ```swift
  if savedPGN.isEmpty {
      game.newGame()
  } else {
      _ = game.loadPGN(savedPGN)
  }
  ```

- **`Game.finishAnnotationRestore()`.** It was a byte-identical alias of
  `bumpNodeProperty()`, whose own documentation covers the batched-write case.
  Call `game.bumpNodeProperty()` instead — same effect, same coalesced bump.

- **`EngineAnalysis.Evaluation.displayText` and `.scoreText`.** Two spellings of
  one number (`"+1.30"` vs `"+1.3"`) in a library whose stated scope excludes
  presentation. How many decimal places to show is the caller's decision. Both
  bodies move downstream unchanged:

  ```swift
  extension EngineAnalysis.Evaluation {
      var displayText: String {
          switch self {
          case .winDrawLoss(let w, let d, let l):
              return String(format: "W %.0f%% D %.0f%% L %.0f%%", w * 100, d * 100, l * 100)
          case .centipawns(let cp):
              return String(format: "%+.2f", Double(cp) / 100.0)
          case .mate(let m):
              return "M\(abs(m))"
          }
      }
  }
  ```

  `UCIInfo.displayText` and `UCIInfo.Score.displayText` are unaffected and remain
  public — those spell a parsed UCI score, not an `Evaluation`.

- **`Piece.descriptiveName`** and **`MoveNode.spokenLabel(isCurrent:)`.**
  Composed English sentences, one of them carrying a list-selection flag. Copy
  them into the consumer, where they can be localized:

  ```swift
  extension Piece {
      var descriptiveName: String {
          let colorWord = color == .white ? "White" : "Black"
          return "\(colorWord) \(type.displayName)"
      }
  }

  extension MoveNode {
      func spokenLabel(isCurrent: Bool) -> String {
          let moveNumber = positionBefore.fullmoveNumber
          let isBlack = positionBefore.activeColor == .black
          let prefix = isBlack ? "\(moveNumber)..." : "\(moveNumber)."
          var label = "\(prefix) \(notation)"
          if let annotation { label += ", \(annotation.rawValue)" }
          if isCurrent { label += ", current" }
          return label
      }
  }
  ```

  `PieceType.displayName` stays: it is the noun that algebraic notation
  abbreviates. It is documented as English and explicitly not localized.

### Changed

- **`Game+ReplayInfo` is now `Game+PGNMetadata`**, with typed accessors named
  for the PGN tags they read rather than for the screen they fed:

  | Removed | Write instead |
  |---|---|
  | `game.hasReplayClockData` | `game.hasClockAnnotations` |
  | `game.replayClockTimes` | `game.clockTimes` |
  | `game.replayInitialClockTime` | `game.initialClockSeconds` |
  | `game.replayPlayerName(for:)` | `game.playerName(for:)` |
  | `game.replayPlayerELO(for:) -> String?` | `game.elo(for:) -> Int?` |
  | `game.hasReplayPlayerInfo(for:)` | *(removed — see below)* |

  `elo(for:)` returns `Int?`. It still filters the PGN placeholders (absent,
  empty, `"?"`, `"0"`), so the nil-ness contract is unchanged; only the type
  moved. To recover the old string:

  ```swift
  let text: String? = game.elo(for: color).map(String.init)
  ```

  `hasReplayPlayerInfo(for:)` was a render gate — it answered "should this panel
  appear", which is not a question about PGN. Ask it where the decision is made:

  ```swift
  func hasPlayerInfo(_ game: Game, for color: PieceColor) -> Bool {
      if let name = game.playerName(for: color), !name.isEmpty, name != "?" { return true }
      return game.elo(for: color) != nil
  }
  ```

- **`initialClockSeconds` parses the `TimeControl` forms the PGN specification
  defines**, not just base-plus-increment. `replayInitialClockTime` split on
  `"+"` and took the first field, so every form below except the first two
  returned `nil` or a wrong number. Behaviour change, not just a rename — a
  consumer that worked around the old parser should drop the workaround.

  | Tag | Meaning | Result |
  |---|---|---|
  | `600` | sudden death | `600` |
  | `300+5` | base plus increment | `300` |
  | `40/5400` | moves per period | `5400` |
  | `40/5400+30` | moves per period with increment | `5400` |
  | `*180` | hourglass / sandclock | `180` |
  | `40/5400:1800:*60` | multi-period | `5400` (first period) |
  | `-` / `?` | none / unknown | `nil` |

- **`EngineAnalysis.ScoredMove.probability` is `Double?`**, defaulting to `nil`.
  It is a policy network's output; a search engine had to invent a value, and
  `0` was indistinguishable from a genuine zero-probability move. A UCI engine
  now omits the argument at construction, and a reader unwraps:

  ```swift
  if let p = move.probability { show(p) } else { rankBy(move.score) }
  ```

- **`EngineError` cases are engine-neutral.** Rename at the switch:

  | Removed | Write instead |
  |---|---|
  | `.modelNotLoaded` | `.engineUnavailable` |
  | `.invalidInput` | `.invalidPosition` |
  | `.predictionFailed(String)` | `.analysisFailed(String)` |
  | `.noLegalMoves` | `.noLegalMoves` (unchanged) |

  `errorDescription` text is unchanged except for `.analysisFailed`, which now
  reads `"Analysis failed: …"` rather than `"Prediction failed: …"`.

- **`Position.stockfishSafeFEN` is now `Position.consistentFEN`** — named for
  the invariant it enforces rather than the one engine that asserts without it.
  The old name remains as a deprecated alias, so this is the one rename in this
  release that still compiles; you will get a warning, and Xcode's fix-it
  applies the rename. `stockfishSafeFEN` will be removed in a future minor.

### Fixed

- **`PGNParser.parseEngineComment` no longer eats Informant symbols out of
  prose.** An evaluation token must now contain a digit. Without that
  requirement `{+-}` and `{-+}` satisfied the character test — every character
  was in `+-.M0123456789` — and were parsed as evaluations, deleting them from
  the comment a reader had written. `{White is much better, +-}` now comes back
  with its prose intact.

- **`PGNParser.parseEngineComment` reads the PGN-reserved `[%eval …]` command**,
  in both its decimal (`[%eval -1.42]`) and mate (`[%eval #-3]`, reported as
  `"-M3"`) forms, alongside the existing `[%clk …]`. A `[%eval …]` tag wins over
  a bare evaluation token in the same comment, being the standardized spelling.

### Documentation

- Type documentation no longer explains itself by reference to a codebase the
  reader cannot see. Where that boundary information was load-bearing — `Game`
  holds no interaction state; `PieceColor`'s string forms are the web APIs' and
  FEN's — it is restated in general terms.
- Fixed a stacked comment block above `PGNParser.startingPosition(for:)`: three
  doc paragraphs for three different functions had collapsed onto one internal
  helper, leaving `mainLineSnapshot` and `parseMainLineSnapshot` undocumented.
- `MoveAnnotation` now states that four of its ten cases are review vocabulary
  with no PGN suffix, and that `pgnSuffix` is how to ask for only what the
  standard defines.
- The comment dialect `PGNExporter` writes is documented as this library's own
  format rather than as a standard.

## [0.8.0] — 2026-07-28

Breaking. Scoreless engine output and the fifty-move rule were both being
reported as something more definite than they are.

### Added

- `Game.canClaimDrawByFiftyMoveRule` — `true` while the halfmove clock is in
  `100 ..< 150` and the game is still playing. FIDE 9.3 makes fifty moves
  *claimable*; it does not end the game.

### Changed

- **The fifty-move rule no longer ends a game automatically.** `gameState`
  returns `.draw` at 150 halfmoves (the seventy-five-move rule, FIDE 9.6.2)
  rather than at 100. A consumer that surfaced the automatic draw at 100 should
  now offer a claim by reading `canClaimDrawByFiftyMoveRule`. Checkmate takes
  precedence over the automatic threshold.
- **`UCIInfo` reports an absent score as absent.** UCI permits useful scoreless
  lines such as `info depth 12 pv e2e4`, and those were being flattened into
  `cp 0` — a principal variation misread as an equal evaluation. Four members
  became optional:

  | Member | Was | Now |
  |---|---|---|
  | `UCIInfo.score` | `Score` | `Score?` |
  | `UCIInfo.centipawns` | `Int` | `Int?` |
  | `UCIInfo.whitePovCentipawns(sideToMoveIsWhite:)` | `Int` | `Int?` |
  | `UCIInfo.displayText` | `String` | `String?` |

  Unwrap rather than defaulting to zero — the whole point of the change is that
  "no score" and "equal" are different claims.

## [0.7.2] — 2026-07-21

### Fixed

- Restored Swift 6.0 compatibility (the declared toolchain floor).

### Changed

- CI: added an on-push Linux test gate on `ubuntu-latest`; updated the checkout
  action runtime.

### Documentation

- Dropped the private-repository installation caveat, corrected audited claims,
  and harmonized the README badge row across the package repositories.

## [0.7.1] — 2026-07-17

### Fixed

Pre-public hardening pass:

- A kingless FEN no longer crashes: it yields no legal moves and a safe game
  state.
- A SAN token ending in a multi-grapheme uppercase character parses to `nil`
  rather than trapping.
- A phantom en-passant target in a FEN no longer produces an illegal EP move.
- Added draw-state coverage across the fifty-move, seventy-five-move,
  repetition, and insufficient-material rules.

## [0.7.0] — 2026-07-17

### Added

- `Game.reconcilePath(from:toPlacementOf:maxPly:)` (static) — retract-aware path
  correction toward a target placement, without needing a live `Game`.
- CI publishes a GitHub Release automatically on a version-tag push.

### Fixed

- PGN: promotions written without `=` (the ChessUp coordinate dialect) now
  parse.

## [0.6.1] — 2026-07-15

### Changed

- Dropped a now-redundant `nonisolated(unsafe)` from the PGN statics.

## [0.6.0] — 2026-07-15

A benchmark-driven pass over the hot paths, each change measured on both macOS
and arm64 Linux. Perft node counts are the correctness oracle; all parsing and
export output is byte-identical to 0.5.1.

### Changed

Measured wins (Linux / Apple, best of five):

- `positionKey` / `repetitionKey` roughly 2.6× faster — the key is built from
  the four identity fields directly, and `MoveNode` caches its repetition key.
- `loadPGN` 12–14% faster on Linux — one legal-move list per ply, stdlib newline
  splitting instead of Foundation, and a lazily generated `MoveNode.id`.
- PGN export 51% faster on Linux — the `DateFormatter` is hoisted to a static.
- `UCIOutputParser.parseInfo` 6% faster on Linux — split tokens stay
  `[Substring]`.
- `perft` 5% faster on Linux, 7% on Apple — pseudo-legal moves are filtered to
  legal in one buffer.
- The `[%clk]` regex is compiled once and skipped entirely when the literal is
  absent.

Two candidates were measured and rejected rather than shipped: struct-of-arrays
magic tables (a ~6% perft regression on Linux) and packing `Square` to `Int8` (a
platform-split wash).

### Added

- `ChessCoreBench`, a release-only perft/parse harness, and an opt-in
  `PerfGuard` test gate. Neither is visible to library consumers.

### Changed

- Organization migration: `jaredbrewer` references retargeted to
  `fianchettochess`.

## [0.5.1] — 2026-07-14

### Fixed

- PGN rejects ambiguous SAN rather than picking a candidate.
- Player-identity matching rejects ambiguous matches.

## [0.5.0] — 2026-07-13

### Added

- **`GameTreeSnapshot`** — lossless game-tree snapshots with a stable schema,
  ordered structured tags, and enforced decode bounds.
- `PGNParser` diagnostics for tags-only records.

### Fixed

- `PGNParser` bounds live move-tree materialization and fails closed on snapshot
  desync.
- PGN tag values are escaped per §8.1 on export and unescaped on parse; the
  tag-value scanner is escape-aware (the first unescaped quote closes).
- `parseMainLineSnapshot` honors the `[FEN]` tag.
- `MoveNode` derives `moverColor` from `positionBefore.activeColor` rather than
  ply parity, and anchors move numbers to FEN state.
- `MoveNode` deinitializes iteratively, so a long chain no longer overflows the
  stack.
- Castling generation requires a friendly corner rook, with defense in depth in
  both `isLegal` and apply.
- Threefold detection no longer double-counts the start position.
- Move text that is missing the blank line after the tag pairs is no longer
  dropped.
- Bounded move text parses in linear time.

## [0.4.0] — 2026-07-10

### Added

- `MoveGenerator.legalCastlingUCIs` — castling-only legality without full move
  generation.

### Fixed

- Hardened chess-state and UCI validation.
- `PGNExporter` honors the start-position ply offset (FEN-setup numbering fix).

## [0.3.0] — 2026-07-06

### Added

- `Game`: a node-property invalidation counter, `reconcilePath`, and public
  `legalMoves`.

## [0.2.0] — 2026-07-05

Breaking. The scope boundary was drawn: analysis heuristics, opening data, and
application-specific engine types left the package.

### Removed

- Win-probability and `PositionEval` analysis heuristics.
- `OpeningBook` — ChessCore keeps foundational chess-game logic only.
- Application-specific analysis types formerly in `EngineTypes`.

### Added

- `UCIEngine`, the multi-engine transport seam.
- `Game.retractLastPlies` — deleting undone plies so a take-back's next move is
  main line rather than a variation.
- `PGNParser.loadGame` honors `[SetUp]` / `[FEN]` start positions.
- Shared spoken-label phrasing on `MoveNode` / `Piece` / `PieceType`. *(Removed
  again in 0.9.0 — see above.)*

### Fixed

- PGN comment-brace sanitization and `pliesLimit` prefix parsing.
- `parseInfo` rejects score-less, pv-less progress noise.
- Duplicate position-key serialization collapsed to one implementation.

## [0.1.1] — 2026-06-29

### Changed

- **`StockfishInfo` is now `UCIInfo`** — the generic UCI layer no longer names
  one engine.
- `EngineAnalysis`, `ScoredMove`, and `Evaluation` conform to `Sendable`.

### Added

- `Game.reconcile(toPlacementOf:)` — history-preserving correction toward a
  target position.
- CI workflow and Swift Package Index manifest.

## [0.1.0] — 2026-06-24

First tagged release: the position model, perft-verified magic-bitboard move
generation, FEN, SAN/UCI conversion, PGN parsing and export, the `Game` move
tree, and UCI engine-output parsing.

[0.9.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.9.0
[0.8.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.8.0
[0.7.2]: https://github.com/fianchettochess/ChessCore/releases/tag/0.7.2
[0.7.1]: https://github.com/fianchettochess/ChessCore/releases/tag/0.7.1
[0.7.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.7.0
[0.6.1]: https://github.com/fianchettochess/ChessCore/releases/tag/0.6.1
[0.6.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.6.0
[0.5.1]: https://github.com/fianchettochess/ChessCore/releases/tag/0.5.1
[0.5.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.5.0
[0.4.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.4.0
[0.3.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.3.0
[0.2.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.2.0
[0.1.1]: https://github.com/fianchettochess/ChessCore/releases/tag/0.1.1
[0.1.0]: https://github.com/fianchettochess/ChessCore/releases/tag/0.1.0
