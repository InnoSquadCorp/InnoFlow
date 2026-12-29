# InnoFlowSampleApp

The canonical InnoFlow sample: one iOS app whose hub opens ten demos. It uses
this checkout's InnoFlow through the local package path `../../../`, so a change
in the root `Sources/` reaches it directly. The demos and their accessibility
identifiers are listed in [README.md](README.md).

Features here follow the authoring rules in the repository's
[CLAUDE.md](../../CLAUDE.md), and readers copy them. That file wins over general
SwiftUI advice.

## Where things live

- `InnoFlowSampleAppPackage/Sources/InnoFlowSampleAppFeature/`: all feature and
  view code, one file per demo. `SampleCatalog.swift` holds each demo's title,
  launch tokens and identifiers. `InnoFlowSampleAppRootView.swift` holds the hub.
- `InnoFlowSampleAppPackage/Tests/InnoFlowSampleAppFeatureTests/`: Swift Testing
  tests of the features.
- `InnoFlowSampleAppUITests/`: XCTest UI tests of the app.
- `InnoFlowSampleApp/`: the app target, only the entry point.

## Rules

- Put business and domain state in an `@InnoFlow` feature composed from `Reduce`,
  `CombineReducers`, `Scope` and the other reducer primitives. A view owns a
  `Store`, reads its state, sends actions and binds with
  `store.binding(\.$field, to:)`. `@State` holds the `Store` and view-only state.
- Return side effects as `EffectTask` from the reducer. Pass services in through
  the feature's `Dependencies` bundle.
- Navigation belongs to the app boundary. The hub pushes a demo onto its own
  `NavigationStack`, so a demo view must not add a second one: that breaks every
  hub link until relaunch. Only a demo with `prefersModalPresentation: true` and
  the content of a sheet own a stack. Give each `#Preview` its own
  `NavigationStack`.
- Test features with `TestStore` from `InnoFlowTesting`. Cover hub navigation with
  a UI test that starts from the hub: `INNOFLOW_SAMPLE_DEMO` skips the hub.
- Keep the `accessibilityIdentifier` values stable; the UI tests use them.
- After changing the sample package's manifest or its tests, regenerate
  `docs/contracts/sample-test-inventory.json` with
  `scripts/report-swift-test-inventory.sh --sample` and update its count and hash
  in `docs/contracts/release-evidence-policy.json`.

## Build, test and run

The sample supports Swift 6.2 (Xcode 26.3) and newer in Swift 6 language mode, and
iOS 18.4 and newer. Pull request CI builds and tests it with Swift 6.3, Release
Preflight also with Swift 6.4, and the advisory `swift-6-2.yml` lane runs the
package tests with Swift 6.2.

From the repository root:

```bash
swift test --package-path Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage --jobs 1
```

```bash
xcodebuild -project Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj -scheme InnoFlowSampleApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

Run the UI tests on a simulator by name:

```bash
xcodebuild -project Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj -scheme InnoFlowSampleApp -destination 'platform=iOS Simulator,name=iPhone 17 Pro' -only-testing:InnoFlowSampleAppUITests CODE_SIGNING_ALLOWED=NO test
```

To launch straight into one demo, set `INNOFLOW_SAMPLE_DEMO` to one of its launch
tokens in `SampleCatalog.swift`, in the scheme's environment or, for an installed
app, with `simctl`:

```bash
SIMCTL_CHILD_INNOFLOW_SAMPLE_DEMO=phase-driven-fsm xcrun simctl launch booted com.innosquad.innoflowsampleapp
```
