# Parsing PGN

Read multi-game PGN, replay a mainline into board snapshots, and write PGN back
out — including a `Sendable` path that runs off the main actor.

## Overview

ChessCore's PGN support is divided into several cooperating types:

- ``PGNGame`` — one parsed game: ordered tags, the mainline SAN list, the raw
  token stream, and the result.
- ``PGNParser`` — tokenize, parse multi-game text, load a game in one pass
  (``PGNParser/load(_:options:)``), and parse a single SAN move against a
  position.
- ``PGNTree`` and ``PGNLoadReport`` — the `Sendable` move tree a load builds,
  and what rewriting the stored text would lose.
- ``PGNExporter`` — serialize a game's tokens back to movetext.
- ``PGNToken`` — the token alphabet (move / variation / comment / NAG).
- ``PGNDiagnostic`` — structured input issues that lenient parsing cannot
  safely hide.
- ``GameTagCodec`` — an escape-safe `key=value;…` codec for the tag set.
- ``GameTreeSnapshot`` — a versioned, lossless representation of a live tree.

## Parse a PGN string

``PGNParser/parse(_:)`` handles a full multi-game PGN — tag pairs plus
movetext — and returns one ``PGNGame`` per game:

```swift
import ChessCore

let pgn = """
[Event "World Championship"]
[White "Carlsen, Magnus"]
[Black "Nepomniachtchi, Ian"]
[Result "1-0"]

1. e4 e5 2. Nf3 Nc6 3. Bb5 a6 4. Ba4 Nf6 5. O-O 1-0
"""

let games = PGNParser.parse(pgn)
let game = games[0]

print(game.white)       // "Carlsen, Magnus"
print(game.black)       // "Nepomniachtchi, Ian"
print(game.resultText)  // "1-0"
print(game.moveCount)   // full-move count
print(game.moves)       // ["e4", "e5", "Nf3", "Nc6", "Bb5", ...]
```

Records whose movetext exceeds 8 MiB are skipped whole. Use
``PGNParser/parseCounted(_:)`` when an import needs to detect those omissions:
`oversizedRecordsSkipped` gives the count, and `firstRecordSkipped` indicates
that a skipped record preceded the first returned game. `parse(_:)` returns only
the surviving games. Check `firstRecordSkipped` before loading the first game;
a later skipped record does not prevent loading it.

Bracketed note lines can remain in movetext instead of starting a new record;
a preceding blank line still starts a record. A valid unquoted FEN tag is read
when no FEN has already been found, but other unquoted tags are not recovered.
Re-importing a file affected by either change can create a new row if its
tokens or tags differ from the earlier import.

Check `game.diagnostics` before importing. For example, a tag roster with no
movetext is returned for inspection with `.tagsOnlyRecord` rather than being
indistinguishable from a deliberately empty game. A `{` comment that never
closes stops its game's movetext and reports `.unterminatedBraceComment`; a
later `[Event` line after a blank line still starts the next game.

A ``PGNGame`` carries its tags in insertion order via ``PGNGame/OrderedTags``,
which keeps the seven-tag roster first:

```swift
for key in game.tags.orderedKeys {
    print(key, "=", game.tags[key] ?? "")
}
```

## Replay a mainline into board snapshots

To follow the game move by move with full positions, replay it into a
``ParsedMainLine`` — a `Sendable` value with a start ``Position`` and an array of
``MainLineMoveSnapshot``:

```swift
let loaded = PGNParser.load(game, options: PGNLoadOptions(buildsTree: false, mainLinePliesLimit: .max))
let line: ParsedMainLine = loaded.mainLine!

guard line.diagnostics.isEmpty else {
    // Invalid FEN or SAN fails closed: no partial/desynchronised moves escape.
    return
}

for snap in line.moves {
    print(snap.notation, snap.positionBefore.fen, "->", snap.positionAfter.fen)
    if let annotation = snap.annotation { print("  ", annotation.rawValue) }
    if let eval = snap.engineEval       { print("   eval", eval) }
    if let clk = snap.clockSeconds      { print("   clock", clk) }
}
```

Each ``MainLineMoveSnapshot`` carries the parsed ``Move``, its SAN, the position
before and after, the ``MoveAnnotation`` (from `!?`-style suffixes or NAGs), any
inline comment, and engine eval / best-move / clock data extracted from the
comment.

A file-less pawn move such as the last `d5` in `1. e4 d5 2. d5` still
replays as `exd5`. The snapshot's `notices` reports
`.inferredPawnCapture(san: "d5", plyIndex: 2)` without dropping moves or
changing the input tokens. Ply indices start at zero relative to the game's
start position. ``PGNLoadReport`` carries the same ``PGNLoadNotice`` values
in `notices`, including captures inferred in variations; the main-line snapshot
only reports its replayed prefix. Notices never mean a game is unusable and must
not exclude it from mining, scoring, or autosave. `PGNGame.notices` defaults to
empty (tokenization does not replay moves); supplied notices carry into replay
results. Notices do not affect `diagnostics` or stored-text replacement flags.

`PGNDiagnostic` and snapshot diagnostics retain their 0.17.1 behavior, including
for repaired parenthesized promotions: the improved replay can return moves
while diagnostics still report the original unreadable promotion token.

Adding `notices` changes the stored layout of `PGNGame`, `ParsedMainLine`, and
`PGNLenientLoadReport`. `PGNGame()` remains source-compatible; the other structs
have no public initializer. Their internal synthesized memberwise initializers
now require `notices` (relevant to `@testable` clients). Relative to 0.17.1,
`recordDiagnostics` on `PGNGame`, and `diagnostics` and `oversizedRecordsSkipped`
on the report, are also added stored properties; the report's internal initializer
also gains those parameters. No existing public initializer gains a required
parameter. Switches over `PGNDiagnostic` retain exactly the 0.17.1 cases.

### What a comment yields

``PGNParser/parseEngineComment(_:)`` splits a `{ … }` comment into the engine
data it carries and the prose left over. It reads the `[%key value]` command
syntax the PGN specification reserves — `[%clk H:MM:SS]` for a clock reading and
`[%eval …]` for an evaluation, either a signed decimal in pawns (`[%eval -1.42]`)
or a mate distance (`[%eval #-3]`, reported as `"-M3"`) — and the dialect
``PGNExporter/export(game:tags:)`` writes: an evaluation, then `best <SAN>`, then
free prose, separated by semicolons (`{+0.34; best Nf3; solid}`). That dialect is
this library's own format rather than a standard.

Everything else comes back untouched as prose. An evaluation token must contain a
digit, so the Informant symbols (`+-`, `-+`, `+/-`) survive in a reader's comment
rather than being consumed as evaluations. A `[%eval …]` tag wins over a bare
token in the same comment.

### Off the main actor

Both ``ParsedMainLine`` and ``MainLineMoveSnapshot`` are `Sendable`, so the
parse can run on a detached task and the result returned to the UI:

```swift
let snapshot = await Task.detached(priority: .userInitiated) {
    var game = PGNGame()
    game.moveTokens = PGNParser.tokenize(rawMoveText)
    return PGNParser.load(game, options: PGNLoadOptions(buildsTree: false, mainLinePliesLimit: .max)).mainLine!
}.value
```

## Load a game in one pass

``PGNParser/load(_:options:)`` reads everything a caller needs from one game
in a single pass over its tokens: the move tree as a `Sendable` ``PGNTree``,
the ``PGNLoadReport`` of what rewriting the stored text would lose, and, when
``PGNLoadOptions/mainLinePliesLimit`` is set, the ``ParsedMainLine`` snapshot.
Ask for all of them at once rather than loading the same text twice.

```swift
let result = PGNParser.load(parsedGame, options: PGNLoadOptions(mainLinePliesLimit: .max))
if let tree = result.tree, let report = result.report {
    let game = tree.makeGame()          // a live Game, at the end of the main line
    if report.canReplaceStoredText {
        // Safe to store PGNExporter.export(game:tags:) in place of the text.
    }
}
```

The tree is lenient by default, so stored games stay openable: a main-line
token that cannot be played is passed over and listed in
``PGNLoadReport/droppedMoveTokens``. Code that needs a specific budget and an
explicit failure reason sets ``PGNLoadOptions/maximumTreeNodes`` and
``PGNLoadOptions/rejectsUnparseableMainLine`` and reads `treeError`:

```swift
let strict = PGNParser.load(parsedGame, options: PGNLoadOptions(
    maximumTreeNodes: 10_000, rejectsUnparseableMainLine: true, reportsLoss: false))
switch strict.treeError {
case .moveTreeNodeLimitExceeded(let maximumNodes)?:
    print("PGN tree exceeds the \(maximumNodes)-node budget")
case .unparseableMainlineMove(let san, let plyIndex)?:
    print("Could not read \(san) at ply \(plyIndex)")
default:
    break
}
```

``PGNTree/gameTreeSnapshot()`` gives the ``GameTreeSnapshot`` that capturing
the live game would, without building it.

`loadGame(from:)`, `loadGameWithReport(from:)`, `loadGameWithImputation(from:)`,
`loadGame(from:maximumTreeNodes:)`, `parseMainLineSnapshot(from:pliesLimit:)`
and `mainLineSnapshot(fromMoveText:pliesLimit:)` are deprecated shims over
`load(_:options:)` and return exactly what they did before.

## Parse a single move

To turn one SAN token into a ``Move`` against a position — useful when driving
a board directly — use ``PGNParser/parseMove(_:in:)``. It handles
castling (`O-O` / `0-0`), promotion (`=Q`), disambiguation, and captures.
Parsing fails when the supplied SAN does not identify exactly one legal move;
in particular, required piece disambiguation and promotion suffixes are never
inferred from move-generator order. Tokens that are not SAN, such as a lowercase
piece letter (`nf3`), are rejected rather than read as a pawn move:

```swift
var position = Position.initial()
if let move = PGNParser.parseMove("e4", in: position) {
    MoveGenerator.applyMoveUnchecked(&position, move)
}
```

For words taken directly from movetext, use
``PGNParser/parseMoveWord(_:in:)``. It also reads attached ellipses, NAGs,
evaluation glyphs, and supported promotion spellings. It returns a move; use
the full loader and its report when annotations and rewrite safety matter.

## Write PGN

``PGNExporter/tokenText(from:)`` serializes a game's `moveTokens` (or falls back
to its flat `moves` list) — including `{}` comments and `$n` NAGs:

```swift
let movetext = PGNExporter.tokenText(from: game)
```

`PGNExporter.moveText(for:)` keeps legacy numbering starting at `1.` even for
FEN starts, preserving stored movetext bytes and hashes. To opt in to the FEN's
fullmove number and side to move, pass the live game's start position:

```swift
let movetext = PGNExporter.moveText(
    for: liveGame.rootChildren, numberingFrom: liveGame.startPosition)
```

A Black first move at fullmove 23 is written as `23...`. Adopting this overload
changes movetext hashes for FEN starts and requires a caller's storage migration.
The full `export(game:tags:)` API continues to use FEN numbering as before.

## Preserve a live tree losslessly

PGN is the interchange and presentation format. It is not a lossless object
graph for an editing session: comments share one text namespace with embedded
metadata, and deeply hostile variation trees may be bounded during export.
Use ``GameTreeSnapshot`` when a crash-recovery journal or another storage layer
must preserve the authored tree, cursor, node metadata, and ordered tags:

```swift
let snapshot = try GameTreeSnapshot(capturing: liveGame)
let bytes = try JSONEncoder().encode(snapshot)

let decoded = try JSONDecoder().decode(GameTreeSnapshot.self, from: bytes)
let restored = Game()
try restored.restore(from: decoded)

// The restored core model remains fully interoperable with PGN.
let pgn = restored.exportPGN()
```

Snapshot schema 2 stores tags as ordered key/value pairs and preserves the
model's exact insertion order; PGN export still projects the canonical Seven
Tag Roster first. The decoder accepts canonical schema-1 snapshots whose tags
used ``GameTagCodec``, so existing recovery data can be read and rewritten
without making the legacy string encoding the new storage contract. Restore
validates the FEN and replays every UCI move through the legal move generator
before replacing the receiving ``Game``. Decode also bounds node and tag-array
counts before materializing a hostile snapshot.

Capture throws `GameTreeSnapshotError.tagLimitExceeded` above 4,096 tag pairs,
and `nodeLimitExceeded` above 65,536 nodes. A custom `maximumNodes` can lower
that ceiling but cannot raise the deployed reader's limit. Encoding directly
constructed snapshots enforces the same count limits. No tags or nodes are
truncated: capture and encode before replacing a previous autosave, and retain
that autosave if either step throws. Comments and other authored strings have
no snapshot length limit; annotations are a single ``MoveAnnotation`` value.

## Round-trip the tag set

``GameTagCodec`` encodes a full PGN tag set as one escape-safe
`key=value;key=value` string, suitable for persisting a game's tags as a single
value:

```swift
let encoded = GameTagCodec.encode(game.tags)          // "Event=...;White=...;..."
let tags    = GameTagCodec.decodeOrdered(encoded)     // back to OrderedTags
let white   = GameTagCodec.firstValue(forKey: "White", in: encoded)
```

`decode(_:)` returns an unordered `[String: String]` for analytics that don't
care about order; `decodeOrdered(_:)` preserves the original key order for
faithful re-export.

### Nested variation placement and stored text

When constructing a `PGNGame` from `tokenizeWithVariationDiagnostics`, also copy
`variationWrittenOffsets` from the result. Move numbers can distinguish standard
nested variation placement from the order written by ChessCore 0.11.4. The
lenient report exposes the selected `variationOrder` for other token walkers and
sets `hasUncertainVariationPlacement` when replacement is unsafe. Callers should
retain the original text when `canReplaceStoredText` is false. A rewrite using
`canReplaceStoredTextKeepingLeadingComments` must preserve `leadingComments`
from the row being replaced, never from a tree. Empty variations
do not by themselves cause uncertainty. Nested texts exceeding the replay budget
are read in standard order and refused for replacement.

The decision replays the entire text. An unrelated unreadable token can prevent
an old-order replay and change the displayed placement of other variations; such
texts are refused for replacement. An interactive overwrite that saves the
visible tree must account for this separately. Numberless text legal in both
orders is displayed in standard order and refused; the original order cannot be
recovered from those bytes. `tokenText` removes move numbers, including when
importing numbered text, so an import can discard the evidence used to resolve
placement and create a row that later displays differently or is refused.

The reader reports respelled move words and pawn captures inferred without a
source file as uncarried text, preventing replacement through the report. Two
dots now count as Black's move number, which can change eligibility in either
direction. In particular, nested two-dot text can pass the report while a
rewrite changes tokens; check stored and exported identity before replacing an
unpinned row. Tokenization and `tokenText` themselves have not changed.
