# Contributing to InnoFlow

## Before you change code

Read these files first:

- `README.md`
- `ARCHITECTURE_REVIEW.md`
- `CLAUDE.md`
- `AGENTS.md`
- `GOVERNANCE.md`
- `SUPPORT.md`
- `docs/OSS_POLICY.md`
- `docs/SWIFT_PACKAGE_INDEX.md` when changing package-index metadata or DocC
- `docs/MACRO_OPERATIONS.md` when changing macros, package topology, or CI

Those files define the current framework contract.

The core package and the canonical sample in the current development checkout
require Swift 6.2 or newer; the published 6.0.2 release and the 6.1.0 tag
require Swift 6.3 or newer. The `Tools`, benchmark and consumer fixture packages
still require Swift 6.3. Required CI runs Swift 6.3 and 6.4, so run validation
with Swift 6.3 or newer before committing changes. An advisory lane
(`.github/workflows/swift-6-2.yml`) builds and tests the core and sample
packages with Swift 6.2 after a source change reaches `main`, not on pull
requests. When a change touches a `#if compiler(>=6.3)` branch or uses a newer
language or Swift Testing feature, build and test the package it changes with
Swift 6.2 before it merges: locally, or with
`gh workflow run swift-6-2.yml --ref <branch>`.

## Non-negotiable rules

- `@InnoFlow` features declare the third reducer generic explicitly: use
  `var body: some Reducer<State, Action, Never>` without app-boundary output,
  or the feature's typed `Output` when it emits one.
- Public feature authoring does not use explicit `reduce(into:action:)`.
- Reducer composition should use `Reduce`, `CombineReducers`, and `Scope`.
- Binding must stay explicit through `@BindableField`, and SwiftUI entry points should use projected key paths like `\.$field`.
- Concrete navigation ownership belongs to the app boundary or another navigation layer, not InnoFlow.
- Transport and session lifecycle belong outside InnoFlow.
- Dependency graph construction belongs outside InnoFlow and should enter reducers as explicit bundles.

## When changing framework rules

If you change the framework surface or architectural rules, update all of these together:

1. source code
2. tests
3. docs
4. `scripts/principle-gates.sh`
5. `.github/workflows/ci.yml`

The repository should fail fast if the new rule is violated.

## Package layout

InnoFlow is intentionally split across three Swift packages so the core
library does not carry the build cost of the canonical sample or the
Swift-compiler reproducer:

- `./Package.swift` — core library, macros, and `InnoFlowTesting`. This is
  what consumers depend on.
- `./Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage/Package.swift` —
  the canonical sample app feature module. Lives behind its own package so
  sample-only changes do not invalidate consumer build caches.
- `./Repro/SILCrashRepro/Package.swift` — minimal reproducer for the
  Swift 6.3 SIL inliner regression tracked in `CHANGELOG.md`. Not exercised
  by CI; only used when re-validating the toolchain workaround.

The split is what `scripts/principle-gates.sh` enforces: it builds and tests
the core package, then separately exercises the sample package and the
canonical sample Xcode project. CI mirrors that separation by running core
package tests and sample package tests in parallel jobs.

## Validation

Run all of these before proposing the change:

```bash
swift test --package-path .
swift test --package-path Examples/InnoFlowSampleApp/InnoFlowSampleAppPackage --jobs 1
xcodebuild -jobs 1 -project Examples/InnoFlowSampleApp/InnoFlowSampleApp.xcodeproj -scheme InnoFlowSampleApp -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
./scripts/principle-gates.sh
```

Macro and package-topology changes must also pass
`./scripts/check-macro-operations.sh`. The full principle gate includes this
check and the external consumer compile contract.

Community-health and repository-operation changes must pass
`./scripts/check-community-health.sh`.

## Change quality

- Fix root causes, not just failing tests.
- Keep public APIs small and explicit.
- Keep ownership boundaries between InnoFlow and app-owned navigation, transport, and dependency systems clear.
- Prefer observer-style diagnostics over middleware that changes reducer behavior.

## Validation prerequisites

Repository validation requires Ruby 2.7 or newer on PATH. macOS system Ruby 2.6 is not sufficient. `scripts/principle-gates.sh` checks this before loading validation scripts; use a maintained Ruby installation rather than changing the system interpreter. Tagged releases require a real YYYY-MM-DD CHANGELOG date. Set the approved candidate date before the CI preflight; it does not itself approve a tag or publication. Published 6.0.2 is dated 2026-10-08 in development metadata; immutable tag metadata retains its original candidate date.
