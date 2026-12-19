// MARK: - ScopedStoreIdentityTests.swift
// InnoFlow - A Hybrid Architecture Framework for SwiftUI
// Copyright © 2025 InnoSquad. All rights reserved.

import Foundation
import InnoFlowSwiftUI
import Testing
import os
@testable import InnoFlowAuthoringTestSupport
@testable import InnoFlowCore
@testable import InnoFlowCoreTestSupport
@testable import InnoFlowSwiftUITestSupport
@testable import InnoFlowTesting

@Suite("ScopedStore identity", .timeLimit(.minutes(1)))
@MainActor
struct ScopedStoreIdentityTests {
  @Test("A single scope of an Identifiable child reports the child's current id")
  func singleScopeReportsChildID() {
    struct Detail: Equatable, Identifiable, Sendable {
      var id: Int
      var title = ""
    }
    struct DetailFeature: Reducer {
      struct State: Equatable, Sendable {
        var detail = Detail(id: 1)
      }
      enum DetailAction: Equatable, Sendable {
        case retitle(String)
      }
      enum Action: Equatable, Sendable {
        case detail(DetailAction)
        case replace(Int)

        static var detailCasePath: CasePath<Self, DetailAction> {
          CasePath(
            embed: Self.detail,
            extract: { action in
              guard case .detail(let detailAction) = action else { return nil }
              return detailAction
            }
          )
        }
      }

      func reduce(into state: inout State, action: Action) -> EffectTask<Action> {
        switch action {
        case .detail(.retitle(let title)):
          state.detail.title = title
        case .replace(let id):
          state.detail = Detail(id: id)
        }
        return .none
      }
    }

    let store = Store(reducer: DetailFeature(), initialState: .init())
    let detail = store.scope(state: \.detail, action: DetailFeature.Action.detailCasePath)
    // Reading the id of a single scope trapped: only collection rows store one.
    #expect(detail.id == 1)
    detail.send(.retitle("renamed"))
    #expect(detail.id == 1)
    store.send(.replace(2))
    #expect(detail.id == 2)
  }
}
