# ``ChessCore``

A portable, Foundation-only chess core: the position model, legal move
generation, FEN, SAN↔UCI, PGN, and UCI engine-output parsing — with no
Apple UI framework dependencies.

## Overview

`ChessCore` is a pure-Swift chess library. It is **Foundation-only**: no
SwiftData, CloudKit, GameKit, CoreML, UIKit, AppKit, SwiftUI, Combine, or
CoreBluetooth, and no networking. Presentation and engine access sit behind
protocol seams, so the value types are `Sendable` and build everywhere down to
**iOS 13 / macOS 10.15** (and on Linux/Android).

It provides the core chess machinery: ``Position``/``Move``/``Square``,
``MoveGenerator`` (with perft), FEN, ``UCIParser`` (SAN↔UCI), ``Game`` (the move
tree), ``PGNParser`` / ``PGNExporter``, and ``UCIOutputParser`` /
``UCIInfo``. Storage and presentation concerns stay out of the library.

The ``ChessEngine`` protocol and ``EngineAnalysis`` types describe an engine
abstraction without binding to any concrete engine. Connect
[SwiftStockfish](https://github.com/fianchettochess/SwiftStockfish) or a neural engine
behind it.

### Example

```swift
import ChessCore

// Start from the initial position and play 1. e4.
var position = Position.initial()
let e4 = UCIParser.uciToMove("e2e4", in: position)!
MoveGenerator.applyMoveUnchecked(&position, e4)

// How many legal replies does Black have?
let replies = MoveGenerator.legalMoves(for: position)   // 20

// Render a move as SAN, and read the FEN back out.
let san = MoveGenerator.algebraicNotation(for: e4, in: .initial())  // "e4"
print(position.fen)  // "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1"
```

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:WorkingWithPositionsAndMoves>
- <doc:ParsingPGN>

### Guides

- <doc:MoveGeneration>
- <doc:FENs>
- <doc:ConvertingMoveNotation>
- <doc:IntegratingAnEngine>

### The board model

- ``Position``
- ``Square``
- ``Piece``
- ``PieceColor``
- ``PieceType``
- ``Move``
- ``MoveRecord``
- ``CastlingRights``
- ``GameState``
- ``MoveAnnotation``
- ``MoveQuality``

### Move generation & perft

- ``MoveGenerator``

### FEN

- ``Position/init(fen:)``
- ``Position/fen``
- ``Position/positionKey``
- ``Position/consistentFEN``
- ``Position/capturableEnPassantTarget``
- ``Position/hasInsufficientMaterial``
- ``Position/init(strictFEN:variant:)``
- ``Position/strictFENIssue(_:variant:)``
- ``Position/structuralIssues``
- ``Position/FENAdmissionIssue``
- ``Position/StructuralIssue``

### SAN ↔ UCI

- ``UCIParser``

### PGN

- ``PGNGame``
- ``PGNParser``
- ``PGNExporter``
- ``PGNToken``
- ``ParsedMainLine``
- ``MainLineMoveSnapshot``
- ``GameTagCodec``

### Engine output (UCI)

- ``UCIInfo``
- ``UCIOutputParser``

### The engine abstraction

- ``ChessEngine``
- ``EngineAnalysis``
- ``EngineError``

### The game tree

- ``Game``
- ``MoveNode``
