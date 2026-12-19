// MARK: - EffectCancellationIndexTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Testing

@testable import InnoFlowCore

// An ID cancellation visits only the cancellation scopes and debounce states
// indexed under its ID. These tests lock what the indexes must hold: every
// scope or state that can still carry the ID, and nothing once none can.

@MainActor
@Suite("Effect cancellation index", .serialized, .timeLimit(.minutes(1)))
struct EffectCancellationIndexTests {
  private let x = AnyEffectID(StaticEffectID("index.x"))
  private let y = AnyEffectID(StaticEffectID("index.y"))
  private let z = AnyEffectID(StaticEffectID("index.z"))

  @Test("An ID cancellation reaches every scope that declares the ID, up to its sequence")
  func idCancellationReachesEveryDeclaringScope() {
    let boundaries = EffectCancellationBoundaries()
    func declaring(_ ids: Set<AnyEffectID>) -> EffectExecutionContext {
      boundaries.makeContext(sequence: boundaries.nextSequence(), potentialCancellationIDs: ids)
    }
    let onlyX = declaring([x])
    let xAndY = declaring([x, y])
    let onlyY = declaring([y])
    let laterX = declaring([x])

    boundaries.markCancelled(id: x, upTo: xAndY.sequence)

    #expect(EffectExecutionContext.withCancellation(x, on: onlyX).shouldProceed == false)
    #expect(EffectExecutionContext.withCancellation(x, on: xAndY).shouldProceed == false)
    #expect(EffectExecutionContext.withCancellation(y, on: xAndY).shouldProceed)
    #expect(EffectExecutionContext.withCancellation(y, on: onlyY).shouldProceed)
    #expect(EffectExecutionContext.withCancellation(x, on: laterX).shouldProceed)
  }

  @Test("A scope stays indexed under an ID while its token lives, and leaves every ID after")
  func scopeLeavesTheIndexOnceItCarriesNoID() {
    let boundaries = EffectCancellationBoundaries()
    let sequence = boundaries.nextSequence()
    var keeper: EffectExecutionContext?
    var token: EffectExecutionContext?
    declareAndEndInterpretation(
      boundaries: boundaries,
      sequence: sequence,
      keeper: &keeper,
      token: &token
    )

    // Only `x` keeps a token, and the frozen token still receives its
    // cancellation after the interpreter ended.
    #expect(boundaries.liveInterpreterCount == 0)
    #expect(boundaries.indexedCancellationIDCount == 1)
    boundaries.markCancelled(id: x, upTo: sequence)
    #expect(token?.shouldProceed == false)

    token = nil
    #expect(boundaries.liveScopeCount == 1)
    #expect(boundaries.indexedCancellationIDCount == 0)
    #expect(keeper?.shouldProceed == true)

    keeper = nil
    #expect(boundaries.liveScopeCount == 0)
  }

  @Test("Scopes released on other threads leave no index entry behind")
  func concurrentReleaseLeavesNoIndexEntry() async {
    let registry = EffectCancellationScopeRegistry()
    let ids = [x, y, z]

    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for round in 0..<20_000 {
          registry.cancel(id: ids[round % ids.count], upTo: .max)
        }
      }
      for worker in 0..<4 {
        group.addTask {
          for sequence in 0..<10_000 {
            let owned = registry.makeScopeAndInterpreterLease(
              sequence: UInt64(sequence),
              potentialCancellationIDs: Set(ids)
            )
            let token = owned.scope.token(for: ids[(worker + sequence) % ids.count])
            _ = token.isCancelled
          }
        }
      }
    }

    #expect(registry.liveScopeCount == 0)
    #expect(registry.indexedIDCount == 0)
  }

  @Test("A replaced debounce state is cleared only through the IDs of its replacement")
  func replacedDebounceStateFollowsItsReplacementIDs() {
    let bridge = StoreEffectBridge<Int, Never>()
    let owner = AnyEffectID(StaticEffectID("index.debounce"))

    _ = bridge.beginDebounce(
      DelayedEffectScope(ownerID: owner, inheritedCancellationIDs: [x], sequence: 1)
    )
    _ = bridge.beginDebounce(
      DelayedEffectScope(ownerID: owner, inheritedCancellationIDs: [y], sequence: 2)
    )
    #expect(bridge.indexedDebounceIDCount == 2)

    bridge.cancelEffects(id: x, upTo: .max)
    #expect(bridge.debounceScope(for: owner)?.sequence == 2)

    bridge.cancelEffects(id: y, upTo: .max)
    #expect(bridge.debounceScope(for: owner) == nil)
    #expect(bridge.indexedDebounceIDCount == 0)
  }

  @Test("A debounce state leaves the index when it finishes")
  func finishedDebounceStateLeavesTheIndex() throws {
    let bridge = StoreEffectBridge<Int, Never>()
    let owner = AnyEffectID(StaticEffectID("index.finished"))

    let generation = try #require(
      bridge.beginDebounce(
        DelayedEffectScope(ownerID: owner, inheritedCancellationIDs: [x, y], sequence: 1)
      )
    )
    #expect(bridge.indexedDebounceIDCount == 3)

    #expect(bridge.finishDebounceState(for: owner, generation: generation))
    #expect(bridge.indexedDebounceIDCount == 0)
  }

  // The Release optimizer may keep a released local alive until its function
  // returns; a non-inlined frame makes the releases happen before the checks.
  @inline(never)
  private func declareAndEndInterpretation(
    boundaries: EffectCancellationBoundaries,
    sequence: UInt64,
    keeper: inout EffectExecutionContext?,
    token: inout EffectExecutionContext?
  ) {
    let interpreter = boundaries.makeContext(
      sequence: sequence,
      potentialCancellationIDs: [x, y, z]
    )
    #expect(boundaries.indexedCancellationIDCount == 3)
    keeper = interpreter.frozenForExecution()
    token = EffectExecutionContext.withCancellation(x, on: interpreter).frozenForExecution()
  }
}
