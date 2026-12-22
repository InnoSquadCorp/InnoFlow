// MARK: - CollectionScopeCacheRetentionTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import Observation
import Testing
import os

@testable import InnoFlowCore

// Locks that a collection key path keeps no cache entry once it has no row.
// A store can scope collections at ever new key paths — one per section
// through an identity subscript — so its row families and structure signals
// must not grow with every key path it ever scoped. A reader of a scope whose
// rows go is still notified, also a reader that scopes the collection again
// while it is notified.

private struct RetentionRow: Equatable, Identifiable, Sendable {
  let id: Int
}

private struct RetentionFeature: Reducer {
  struct State: Equatable, Sendable {
    var rowsBySection: [Int: [RetentionRow]] = [:]

    /// The rows of one section; a section without rows has no entry.
    subscript(section section: Int) -> [RetentionRow] {
      get { rowsBySection[section] ?? [] }
      set { rowsBySection[section] = newValue.isEmpty ? nil : newValue }
    }
  }

  enum RowAction: Equatable, Sendable {
    case tap
  }

  enum Action: Equatable, Sendable {
    case remove(section: Int, row: Int)
    case clear(sections: [Int])
    case row(section: Int, id: Int, action: RowAction)
  }

  func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
    switch action {
    case .remove(let section, let row):
      state[section: section].removeAll { $0.id == row }
    case .clear(let sections):
      for section in sections {
        state[section: section] = []
      }
    case .row:
      break
    }
    return .none
  }
}

private typealias RetentionRowPath = CollectionActionPath<
  RetentionFeature.Action, Int, RetentionFeature.RowAction
>

private func rowPath(section: Int) -> RetentionRowPath {
  RetentionRowPath(
    embed: { .row(section: section, id: $0, action: $1) },
    extract: {
      guard case .row(let rowSection, let id, let action) = $0, rowSection == section else {
        return nil
      }
      return (id, action)
    }
  )
}

@MainActor
private func makeStore(sections: Range<Int>, rowsPerSection: Int) -> Store<RetentionFeature> {
  var state = RetentionFeature.State()
  for section in sections {
    state[section: section] = (0..<rowsPerSection).map(RetentionRow.init(id:))
  }
  return Store(reducer: RetentionFeature(), initialState: state)
}

/// Reads the rows of section 0 and, when notified, reads them again at once,
/// as an observation callback that scopes the collection again does.
@MainActor
private final class RescopingReader {
  let store: Store<RetentionFeature>
  let path: RetentionRowPath
  private(set) var notifications = 0
  private(set) var rowIDs: [Int] = []

  init(store: Store<RetentionFeature>, path: RetentionRowPath) {
    self.store = store
    self.path = path
  }

  func track() {
    rowIDs = withObservationTracking {
      store.scope(collection: \.[section: 0], action: path).map(\.id)
    } onChange: { [self] in
      MainActor.assumeIsolated {
        notifications += 1
        track()
      }
    }
  }
}

/// The row families and structure signals a store's collection scopes keep.
@MainActor
private func cacheEntries(of store: Store<RetentionFeature>) -> [Int] {
  let counts = store.collectionScopeCache.entryCounts
  return [counts.families, counts.structureSignals]
}

@Suite(
  "A collection key path without rows keeps no cache entry", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct CollectionScopeCacheRetentionTests {
  private func track(_ read: () -> Void) -> OSAllocatedUnfairLock<Int> {
    let notifications = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking(read) {
      notifications.withLock { $0 += 1 }
    }
    return notifications
  }

  @Test("Scoping collections at many key paths and emptying them leaves no family or signal")
  func emptiedKeyPathsLeaveNoEntries() {
    let sections = 0..<64
    let store = makeStore(sections: sections, rowsPerSection: 2)
    let paths = sections.map { rowPath(section: $0) }
    // The first scope creates the rows; a second one returns them and makes
    // its reader depend on the section's structure alone.
    var readers: [OSAllocatedUnfairLock<Int>] = []
    for section in sections {
      _ = store.scope(collection: \.[section: section], action: paths[section])
      readers.append(
        track { _ = store.scope(collection: \.[section: section], action: paths[section]) })
    }
    // Control: a key path with rows keeps its family and its signal.
    #expect(cacheEntries(of: store) == [64, 64])

    // Half the sections are emptied by an action each, the rest by one action.
    for section in sections.prefix(32) {
      store.send(.clear(sections: [section]))
    }
    store.send(.clear(sections: Array(sections.suffix(32))))

    #expect(readers.map { $0.withLock { $0 } } == Array(repeating: 1, count: 64))
    #expect(cacheEntries(of: store) == [0, 0])

    // A scope of an empty collection returns no row and keeps no entry.
    for section in sections {
      #expect(store.scope(collection: \.[section: section], action: paths[section]).isEmpty)
    }
    #expect(cacheEntries(of: store) == [0, 0])
  }

  @Test("A reader that scopes again while it is notified is notified by the next change")
  func rescopingReaderIsNotifiedAgain() {
    let store = makeStore(sections: 0..<1, rowsPerSection: 3)
    let path = rowPath(section: 0)
    _ = store.scope(collection: \.[section: 0], action: path)
    let reader = RescopingReader(store: store, path: path)
    reader.track()
    #expect(reader.rowIDs == [0, 1, 2])

    store.send(.remove(section: 0, row: 0))
    #expect(reader.notifications == 1)
    #expect(reader.rowIDs == [1, 2])
    #expect(cacheEntries(of: store) == [1, 1])

    store.send(.remove(section: 0, row: 1))
    #expect(reader.notifications == 2)
    #expect(reader.rowIDs == [2])

    store.send(.remove(section: 0, row: 2))
    #expect(reader.notifications == 3)
    #expect(reader.rowIDs == [])
    #expect(cacheEntries(of: store) == [0, 0])
  }
}
