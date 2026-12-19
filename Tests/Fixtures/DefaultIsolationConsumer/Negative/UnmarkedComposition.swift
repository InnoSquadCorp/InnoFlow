// Without `nonisolated`, default MainActor isolation makes the nested State
// main-actor isolated, so the key path that Scope requires is not Sendable.
import InnoFlow

@InnoFlow
struct UnmarkedChild {
  struct State: Equatable, Sendable, DefaultInitializable {
    var count = 0
  }

  enum Action: Equatable, Sendable {
    case tap
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, _ in
      state.count += 1
      return .none
    }
  }
}

@InnoFlow
struct UnmarkedParent {
  struct State: Equatable, Sendable, DefaultInitializable {
    var child = UnmarkedChild.State()
  }

  enum Action: Equatable, Sendable {
    case child(UnmarkedChild.Action)
  }

  var body: some Reducer<State, Action, Never> {
    Scope(state: \.child, action: Action.childCasePath, reducer: UnmarkedChild())
  }
}
