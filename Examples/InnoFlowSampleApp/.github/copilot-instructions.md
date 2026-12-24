# Copilot instructions for InnoFlowSampleApp

- This is the canonical InnoFlow sample app. Read [CLAUDE.md](../CLAUDE.md) in
  this folder first; it says where code and tests live, how to build and run
  them, and which compilers are supported.
- Write features as `@InnoFlow` reducers, as the repository's
  [CLAUDE.md](../../../CLAUDE.md) requires: compose `Reduce`, `CombineReducers`
  and `Scope`, let the view own a `Store`, and bind with
  `store.binding(\.$field, to:)`. Do not keep business state in views,
  view models or `@Observable` services.
- Add features and their tests to `InnoFlowSampleAppPackage`, not to the app
  target. Test features with `TestStore` in Swift Testing.
- A demo that the hub pushes must not contain a `NavigationStack`.
- Give tested controls a stable `accessibilityIdentifier`, and a VoiceOver label
  or hint where the control's text is too short.
