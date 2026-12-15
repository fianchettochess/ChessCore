# FENs

Parse and serialize standard FEN, and select the appropriate one of ChessCore's
three FEN-shaped accessors for a given consumer.

## Overview

A ``Position`` round-trips through standard FEN and exposes three FEN-shaped
accessors — ``Position/fen``, ``Position/positionKey``, and
``Position/consistentFEN`` — each tuned for a different consumer: display and
storage, cache and transposition keys, and a strict UCI engine, respectively.

## Parsing

```swift
let position = Position(fen:
    "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1")
```

``Position/init(fen:)`` is failable. It requires at least the four core fields
(placement, side, castling, en passant) and eight ranks, and it recomputes the
king squares. It returns `nil` on malformed input.

## Admitting a new position

``Position/init(fen:)`` is a lenient reader, and it stays that way: a backup,
a synced row, a snapshot or a stored PGN `[FEN]` tag must keep restoring to
the board it always restored to. It therefore accepts boards no legal game can
reach, such as a missing or extra king, a pawn on the back rank, or castling
rights with no king or rook behind them.

Where a new position enters the library from outside (board setup, a pasted
FEN, a new PGN import), check it with the strict admission API instead:

```swift
switch Position.strictFENIssue(pasted) {
case nil: break                                  // admit it
case .unreadable?: break                         // not a FEN at all
case .emptyRankSegment?: break                   // "//" or a stray slash
case .structure(let issue)?: print(issue)        // e.g. .duplicateKing(.white)
}
let admitted = Position(strictFEN: pasted)       // nil unless it passes
```

Both read standard chess unless told otherwise. A Chess960 position is only
ever read when the caller chooses it: pass `variant: .chess960` to
``Position/init(fen:variant:)``, ``Position/strictFENIssue(_:variant:)`` or
``Position/init(strictFEN:variant:)``. Under that variant the castling field
may be X-FEN (`KQkq` naming the outermost rooks, a file letter for an inner
rook) or Shredder-FEN (`HAha`). Without it, a castling field with file letters
is unreadable, so a standard paste or import never turns into Chess960.

``Position/structuralIssues`` lists every ``Position/StructuralIssue`` in a
position, so a caller can choose which to enforce. Never use these checks on
stored data: restore, sync and re-import use ``Position/init(fen:)``.

## FEN accessors

| Accessor | What it contains | Use for |
|---|---|---|
| ``Position/fen`` | full standard FEN, including the halfmove and fullmove counters | display, storage, round-tripping |
| ``Position/positionKey`` | FEN **without** the move counters (board + side + castling + EP) | the legality / transposition key |
| ``Position/consistentFEN`` | metadata fields made consistent with the placement | any FEN leaving for a parser you don't control |

```swift
print(position.fen)          // "...b KQkq e3 0 1"
print(position.positionKey)  // "...b KQkq e3"     (no counters)
```

## Sending a FEN to a UCI engine

Stockfish's FEN parser asserts on inconsistent metadata and aborts the process
(`assert(is_ok(s))`). ``Position/consistentFEN`` zeros out castling rights
that don't match the placement and drops phantom en-passant targets, so it is
always safe to hand to a strict UCI engine.

> Warning: Always send ``Position/consistentFEN`` — not ``Position/fen`` —
> when a FEN crosses into a UCI engine. A FEN with inconsistent metadata can
> crash Stockfish's parser and take the engine process down with it.

```swift
engine.send("position fen \(position.consistentFEN)")
engine.send("go depth 20")
```

Use the plain ``Position/fen`` for storage and display.

## Real en passant

``Position/enPassantTarget`` is the raw FEN field.
``Position/capturableEnPassantTarget`` reports the EP square **only when a
capture is genuinely available** — the X-FEN / Polyglot "real en passant" rule.
This is used for transposition matching, because two positions that differ only
in a phantom EP target should be treated as the same position.

```swift
if let ep = position.capturableEnPassantTarget {
    print("a real en-passant capture is possible on", ep.algebraic)
}
```

## Insufficient material

``Position/hasInsufficientMaterial`` reports the drawn material configurations:

```swift
if position.hasInsufficientMaterial {
    // K vs K, K + single minor vs K, or bishops all on the same square color
}
```

## See Also

- <doc:MoveGeneration>
- <doc:IntegratingAnEngine>
- ``Position``
