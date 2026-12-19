// Features in a target whose default isolation is MainActor. Only the feature
// opts out; its nested types inherit `nonisolated`.
import InnoFlow
import InnoFlowSwiftUI
import SwiftUI

@InnoFlow
nonisolated struct StepperFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case busy
    }

    var phase: Phase = .idle
    @BindableField var step = 1
  }

  enum Action: Equatable, Sendable {
    case start
    case setStep(Int)
  }

  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase) {
    From(.idle) {
      On(.start, to: .busy)
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      if case .setStep(let step) = action {
        state.step = max(1, step)
      }
      return .none
    }
    .phaseMap(Self.phaseMap)
  }
}

@InnoFlow
nonisolated struct ParentFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    var stepper = StepperFeature.State()
    var sheet: StepperFeature.State?
    var loaded = 0
  }

  enum Action: Equatable, Sendable {
    case stepper(StepperFeature.Action)
    case sheet(StepperFeature.Action)
    case load
    case _loaded(Int)
  }

  var body: some Reducer<State, Action, Never> {
    CombineReducers {
      Scope(state: \.stepper, action: Action.stepperCasePath, reducer: StepperFeature())
      IfLet(state: \.sheet, action: Action.sheetCasePath, reducer: StepperFeature())
      Reduce { state, action in
        switch action {
        case .load:
          return .run { send in await send(._loaded(1)) }
        case ._loaded(let value):
          state.loaded = value
          return .none
        case .stepper, .sheet:
          return .none
        }
      }
    }
    .onChange(of: \.stepper.phase) { _, _ in .send(.load) }
  }
}

@InnoFlow(phaseManaged: true)
nonisolated struct ManagedFeature {
  struct State: Equatable, Sendable, DefaultInitializable {
    enum Phase: Hashable, Sendable {
      case idle
      case loading
    }

    var phase: Phase = .idle
  }

  enum Action: Equatable, Sendable {
    case load
  }

  static let phaseMap: PhaseMap<State, Action, State.Phase> = PhaseMap(\.phase) {
    From(.idle) {
      On(.load, to: .loading)
    }
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { _, _ in .none }
  }
}

// Main-actor code, the target's default.
func useStores() async {
  let parent = Store(reducer: ParentFeature(), initialState: .init())
  await parent.send(.stepper(.start)).finish()
  let stepper = parent.scope(state: \.stepper, action: ParentFeature.Action.stepperCasePath)
  stepper.send(.setStep(2))
  let managed = Store(reducer: ManagedFeature(), initialState: .init())
  managed.send(.load)
}

struct StepperView: View {
  @State private var store = Store(reducer: StepperFeature(), initialState: .init())

  var body: some View {
    Stepper("Step: \(store.step)", value: store.binding(\.$step, to: StepperFeature.Action.setStep))
  }
}
