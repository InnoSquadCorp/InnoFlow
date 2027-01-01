import Foundation
import InnoFlowSwiftUI
import InnoFlowTesting
import Testing

@testable import InnoFlowSampleAppFeature

@Suite("InnoFlowSampleAppFeature tests")
struct InnoFlowSampleAppFeatureTests {
  @Test("Basics demo records queued follow-up increment")
  @MainActor
  func basicsQueuedFollowUp() async {
    let store = TestStore(reducer: BasicsFeature())

    await store.send(.queueIncrement) {
      $0.eventLog = ["queue increment requested"]
    }

    await store.receive(._applyQueuedIncrement) {
      $0.count = 1
      $0.eventLog = ["queue increment requested", "queued follow-up applied -> count 1"]
    }

    await store.finish()
  }

  @Test("Orchestration demo models parent-child refresh in order")
  @MainActor
  func orchestrationRefreshOrder() async {
    let store = TestStore(reducer: OrchestrationFeature())

    await store.send(.refreshDashboard) {
      $0.isRefreshing = true
      $0.refreshLog = ["refresh requested"]
    }
    await store.receive(.profile(.reset)) {
      $0.profile.isReady = false
      $0.profile.log = []
    }
    await store.receive(.permissions(.reset)) {
      $0.permissions.isReady = false
      $0.permissions.log = []
    }
    await store.receive(.profile(.markReady)) {
      $0.profile.isReady = true
      $0.profile.log = ["profile ready"]
      $0.refreshLog = ["refresh requested", "profile child finished"]
    }
    await store.receive(.permissions(.markReady)) {
      $0.permissions.isReady = true
      $0.permissions.log = ["permissions ready"]
      $0.refreshLog = ["refresh requested", "profile child finished", "permissions child finished"]
    }
    await store.receive(._refreshFinished) {
      $0.isRefreshing = false
      $0.refreshLog = [
        "refresh requested",
        "profile child finished",
        "permissions child finished",
        "refresh finished",
      ]
    }

    await store.finish()
  }

  @Test(
    "Terminal admission preserves an independently running sync",
    arguments: [EffectAdmission.cancelledBeforeStart, .superseded]
  )
  @MainActor
  func orchestrationTerminalAdmissionPreservesActiveSync(admission: EffectAdmission) async {
    var initial = OrchestrationFeature.State()
    initial.isSyncing = true
    initial.syncProgress = 55
    initial.syncLog = ["existing sync"]
    let store = TestStore(reducer: OrchestrationFeature(), initialState: initial)
    let message =
      admission == .cancelledBeforeStart
      ? "sync request cancelled before start" : "sync request superseded"
    await store.send(._syncAdmission(admission)) { $0.syncLog.append(message) }
    await store.finish()
  }

  @Test("Orchestration demo long-running sync reaches completion")
  @MainActor
  func orchestrationSyncPipeline() async {
    let store = TestStore(reducer: OrchestrationFeature())

    await store.send(.startSync)
    await store.receive(._syncAdmission(.started)) {
      $0.isSyncing = true
      $0.syncLog = ["sync started"]
    }
    await store.receive(._syncProgress(10)) {
      $0.syncProgress = 10
      $0.syncLog = ["sync started", "progress 10%"]
    }
    await store.receive(._syncProgress(55)) {
      $0.syncProgress = 55
      $0.syncLog = ["sync started", "progress 10%", "progress 55%"]
    }
    await store.receive(._syncProgress(100)) {
      $0.syncProgress = 100
      $0.syncLog = ["sync started", "progress 10%", "progress 55%", "progress 100%"]
    }
    await store.receive(._syncFinished) {
      $0.isSyncing = false
      $0.syncLog = [
        "sync started", "progress 10%", "progress 55%", "progress 100%", "sync finished",
      ]
    }

    await store.finish()
  }

  @Test("Phase-driven sample follows the documented graph on success")
  @MainActor
  func phaseDrivenSuccess() async {
    let map:
      PhaseMap<
        PhaseDrivenTodoFeature.State, PhaseDrivenTodoFeature.Action,
        PhaseDrivenTodoFeature.State.Phase
      > = PhaseDrivenTodoFeature.phaseMap
    assertValidGraph(
      PhaseDrivenTodoFeature.phaseGraph,
      allPhases: [.idle, .loading, .loaded, .failed],
      root: .idle
    )

    let store = TestStore(
      reducer: PhaseDrivenTodoFeature(
        todoService: MockTodoService()
      )
    )

    await store.send(.loadTodos, through: map) {
      $0.phase = .loading
      $0.errorMessage = nil
    }

    await store.receive(._loaded(MockTodoService.fixtures), through: map) {
      $0.phase = .loaded
      $0.todos = MockTodoService.fixtures
      $0.errorMessage = nil
    }

    await store.finish()
  }

  @Test("Phase-driven sample fails and recovers to idle when dismissing the error")
  @MainActor
  func phaseDrivenFailureRecovery() async {
    let map:
      PhaseMap<
        PhaseDrivenTodoFeature.State, PhaseDrivenTodoFeature.Action,
        PhaseDrivenTodoFeature.State.Phase
      > = PhaseDrivenTodoFeature.phaseMap
    let store = TestStore(
      reducer: PhaseDrivenTodoFeature(
        todoService: MockTodoService(shouldAlwaysFail: true)
      )
    )

    await store.send(.loadTodos, through: map) {
      $0.phase = .loading
      $0.errorMessage = nil
    }

    await store.receive(._failed("Sample network request failed"), through: map) {
      $0.phase = .failed
      $0.errorMessage = "Sample network request failed"
    }

    await store.send(.dismissError) {
      $0.phase = .idle
      $0.errorMessage = nil
    }

    await store.finish()
  }

  @Test("Phase-driven sample routes todo child actions by id")
  @MainActor
  func phaseDrivenTodoChildAction() async {
    let store = TestStore(
      reducer: PhaseDrivenTodoFeature(
        todoService: MockTodoService()
      ),
      initialState: .init(
        phase: .loaded,
        todos: MockTodoService.fixtures,
        errorMessage: nil,
        shouldFail: false
      )
    )

    let targetID = MockTodoService.navigationTodoID
    await store.send(PhaseDrivenTodoFeature.Action.todo(id: targetID, action: .setIsDone(true))) {
      if let index = $0.todos.firstIndex(where: { $0.id == targetID }) {
        $0.todos[index].isDone = true
      }
    }

    await store.finish()
  }

  @Test("Orchestration child actions with parent mutations are asserted through TestStore")
  @MainActor
  func orchestrationParentMutationTesting() async {
    let store = TestStore(reducer: OrchestrationFeature())

    await store.send(.profile(.markReady)) {
      $0.profile.isReady = true
      $0.profile.log = ["profile ready"]
      $0.refreshLog = ["profile child finished"]
    }

    await store.finish()
  }

  @Test("Phase-driven sample collection scope can target a single todo by id")
  @MainActor
  func phaseDrivenScopedTodoTesting() async {
    let store = TestStore(
      reducer: PhaseDrivenTodoFeature(
        todoService: MockTodoService()
      ),
      initialState: .init(
        phase: .loaded,
        todos: MockTodoService.fixtures,
        errorMessage: nil,
        shouldFail: false
      )
    )
    let targetID = MockTodoService.assertionTodoID
    let todo = store.scope(
      collection: \.todos,
      id: targetID,
      action: PhaseDrivenTodoFeature.Action.todoActionPath
    )

    await todo.send(.setIsDone(true)) {
      $0.isDone = true
    }
    #expect(store.state.todos.first(where: { $0.id == targetID })?.isDone == true)
    await store.finish()
  }

  @Test("Router login cancels in-flight submit on logout")
  @MainActor
  func routerLoginLogoutCancelsInFlightSubmit() async {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: RouterLoginFeature(),
      clock: clock
    )

    await store.send(.submit) {
      $0.isSubmitting = true
      $0.log = ["submit login"]
    }

    await store.send(.logout) {
      $0.isSubmitting = false
      $0.isAuthenticated = false
      $0.log = ["submit login", "logout"]
    }

    await clock.advance(by: .milliseconds(200))
    await store.finish()
    #expect(store.state.isAuthenticated == false)
  }

  @Test("Router login emits a typed authenticated output after success")
  @MainActor
  func routerLoginEmitsAuthenticatedOutput() async throws {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: RouterLoginFeature(),
      clock: clock
    )

    await store.send(.submit) {
      $0.isSubmitting = true
      $0.log = ["submit login"]
    }
    try await clock.advance(by: .milliseconds(150), onceSleepersReach: 1)
    await store.receive(._loginSucceeded) {
      $0.isSubmitting = false
      $0.isAuthenticated = true
      $0.log = ["submit login", "login succeeded"]
    }
    await store.receiveOutput(.authenticated)
    await store.finish()
  }

  @Test("Router composition consumes typed login output and replays pending detail")
  @MainActor
  func routerCompositionReplaysPendingRoute() async {
    let protectedDetailID = "invoice-99"
    let coordinator = RouterCompositionCoordinator(protectedDetailID: protectedDetailID)
    coordinator.queueProtectedDetail()
    let login = coordinator.loginStore.send(.submit, capturingOutputs: .unbounded)
    var outputs = login.outputs.makeAsyncIterator()
    await login.finish()
    if let output = await outputs.next() {
      coordinator.handle(output)
    } else {
      Issue.record("Expected the successful login output")
    }

    #expect(coordinator.path == [.dashboard, .detail(id: protectedDetailID)])
    #expect(coordinator.pendingRoute == nil)
  }

  @Test("Router composition ignores a buffered login output after logout")
  @MainActor
  func routerCompositionRejectsStaleAuthenticatedOutput() async {
    let coordinator = RouterCompositionCoordinator(protectedDetailID: "invoice-stale")
    coordinator.queueProtectedDetail()
    let login = coordinator.loginStore.send(.submit, capturingOutputs: .unbounded)
    var outputs = login.outputs.makeAsyncIterator()
    await login.finish()

    coordinator.logout()
    if let output = await outputs.next() {
      coordinator.handle(output)
    } else {
      Issue.record("Expected the buffered successful-login output")
    }

    #expect(coordinator.loginStore.isAuthenticated == false)
    #expect(coordinator.path.isEmpty)
    #expect(coordinator.pendingRoute == nil)
  }

  // MARK: - AuthenticationFlowDemo

  @Test("Authentication flow reaches authenticated on successful credentials")
  @MainActor
  func authenticationFlowSuccess() async {
    let map:
      PhaseMap<
        AuthenticationFlowFeature.State, AuthenticationFlowFeature.Action,
        AuthenticationFlowFeature.State.Phase
      > = AuthenticationFlowFeature.phaseMap
    let store = TestStore(
      reducer: AuthenticationFlowFeature(authService: MockAuthService()),
      initialState: .init(
        phase: .idle,
        username: "user@innosquad.com",
        password: "correct",
        mfaCode: "",
        challengeID: nil,
        sessionID: nil,
        errorMessage: nil
      )
    )

    await store.send(.submitCredentials, through: map) {
      $0.phase = .submitting
      $0.errorMessage = nil
    }

    await store.receive(._authenticated("session-correct"), through: map) {
      $0.phase = .authenticated
      $0.sessionID = "session-correct"
      $0.errorMessage = nil
    }

    await store.finish()
  }

  @Test("Authentication flow transitions through mfaRequired to authenticated")
  @MainActor
  func authenticationFlowMFAPath() async {
    let map:
      PhaseMap<
        AuthenticationFlowFeature.State, AuthenticationFlowFeature.Action,
        AuthenticationFlowFeature.State.Phase
      > = AuthenticationFlowFeature.phaseMap
    let store = TestStore(
      reducer: AuthenticationFlowFeature(authService: MockAuthService()),
      initialState: .init(
        phase: .idle,
        username: "mfa-user@innosquad.com",
        password: "correct",
        mfaCode: "",
        challengeID: nil,
        sessionID: nil,
        errorMessage: nil
      )
    )

    await store.send(.submitCredentials, through: map) {
      $0.phase = .submitting
      $0.errorMessage = nil
    }

    await store.receive(._mfaChallenge("challenge-mfa-user@innosquad.com"), through: map) {
      $0.phase = .mfaRequired
      $0.challengeID = "challenge-mfa-user@innosquad.com"
      $0.lastSubmissionStage = .mfa
    }

    await store.send(.setMFACode("123456")) {
      $0.mfaCode = "123456"
    }

    await store.send(.submitMFA, through: map) {
      $0.phase = .submittingMFA
      $0.errorMessage = nil
    }

    await store.receive(._authenticated("session-mfa-123456"), through: map) {
      $0.phase = .authenticated
      $0.sessionID = "session-mfa-123456"
      $0.challengeID = nil
      $0.mfaCode = ""
      $0.errorMessage = nil
    }

    await store.finish()
  }

  @Test("Authentication flow credential retry returns to submitting")
  @MainActor
  func authenticationFlowFailureThenRetry() async {
    let map:
      PhaseMap<
        AuthenticationFlowFeature.State, AuthenticationFlowFeature.Action,
        AuthenticationFlowFeature.State.Phase
      > = AuthenticationFlowFeature.phaseMap
    let store = TestStore(
      reducer: AuthenticationFlowFeature(authService: MockAuthService()),
      initialState: .init(
        phase: .idle,
        username: "user@innosquad.com",
        password: "wrong",
        mfaCode: "",
        challengeID: nil,
        sessionID: nil,
        errorMessage: nil
      )
    )

    await store.send(.submitCredentials, through: map) {
      $0.phase = .submitting
      $0.errorMessage = nil
    }

    await store.receive(._failed("Invalid credentials"), through: map) {
      $0.phase = .failed
      $0.errorMessage = "Invalid credentials"
    }

    await store.send(.retry, through: map) {
      $0.phase = .submitting
      $0.errorMessage = nil
    }

    await store.receive(._failed("Invalid credentials"), through: map) {
      $0.phase = .failed
      $0.errorMessage = "Invalid credentials"
    }

    await store.finish()
  }

  @Test("Authentication flow accepts corrected credentials after a failure")
  @MainActor
  func authenticationFlowSubmitsCorrectedCredentialsAfterFailure() async {
    let map:
      PhaseMap<
        AuthenticationFlowFeature.State, AuthenticationFlowFeature.Action,
        AuthenticationFlowFeature.State.Phase
      > = AuthenticationFlowFeature.phaseMap
    let store = TestStore(
      reducer: AuthenticationFlowFeature(authService: MockAuthService()),
      initialState: .init(
        phase: .failed,
        username: "user@innosquad.com",
        password: "wrong",
        mfaCode: "",
        challengeID: nil,
        sessionID: nil,
        errorMessage: "Invalid credentials"
      )
    )

    await store.send(.setPassword("correct")) {
      $0.password = "correct"
    }

    await store.send(.submitCredentials, through: map) {
      $0.phase = .submitting
      $0.errorMessage = nil
    }

    await store.receive(._authenticated("session-correct"), through: map) {
      $0.phase = .authenticated
      $0.sessionID = "session-correct"
    }

    await store.finish()
  }

  @Test("Authentication flow MFA retry stays on the MFA path")
  @MainActor
  func authenticationFlowMFAFailureThenRetry() async {
    let map:
      PhaseMap<
        AuthenticationFlowFeature.State, AuthenticationFlowFeature.Action,
        AuthenticationFlowFeature.State.Phase
      > = AuthenticationFlowFeature.phaseMap
    let store = TestStore(
      reducer: AuthenticationFlowFeature(authService: MockAuthService()),
      initialState: .init(
        phase: .mfaRequired,
        username: "mfa-user@innosquad.com",
        password: "correct",
        mfaCode: "000000",
        challengeID: "challenge-mfa-user@innosquad.com",
        sessionID: nil,
        errorMessage: nil,
        lastSubmissionStage: .mfa
      )
    )

    await store.send(.submitMFA, through: map) {
      $0.phase = .submittingMFA
      $0.errorMessage = nil
      $0.lastSubmissionStage = .mfa
    }

    await store.receive(._failed("MFA code rejected"), through: map) {
      $0.phase = .failed
      $0.errorMessage = "MFA code rejected"
    }

    await store.send(.setMFACode("123456")) {
      $0.mfaCode = "123456"
    }

    await store.send(.retry, through: map) {
      $0.phase = .submittingMFA
      $0.errorMessage = nil
    }

    await store.receive(._authenticated("session-mfa-123456"), through: map) {
      $0.phase = .authenticated
      $0.sessionID = "session-mfa-123456"
      $0.challengeID = nil
      $0.mfaCode = ""
      $0.errorMessage = nil
    }

    await store.finish()
  }

  // MARK: - ListDetailPaginationDemo

  @Test("List-detail pagination loads first page and appends results")
  @MainActor
  func listDetailPaginationFirstPage() async {
    let store = TestStore(
      reducer: ListDetailPaginationFeature(articlesService: MockArticlesService())
    )

    await store.send(.loadFirstPage) {
      $0.articles = []
      $0.currentPage = -1
      $0.hasReachedEnd = false
      $0.errorMessage = nil
    }

    await store.receive(.loadNextPage) {
      $0.isLoading = true
      $0.errorMessage = nil
    }

    await store.receive(
      ._loaded(.init(articles: MockArticlesService.page0, page: 0))
    ) {
      $0.isLoading = false
      $0.currentPage = 0
      $0.articles = MockArticlesService.page0
    }

    await store.finish()
  }

  @Test("List-detail pagination detects end of feed when service yields empty page")
  @MainActor
  func listDetailPaginationReachesEnd() async {
    let store = TestStore(
      reducer: ListDetailPaginationFeature(articlesService: MockArticlesService()),
      initialState: .init(
        articles: MockArticlesService.page0,
        currentPage: 0,
        isLoading: false,
        hasReachedEnd: false,
        errorMessage: nil
      )
    )

    await store.send(.loadNextPage) {
      $0.isLoading = true
      $0.errorMessage = nil
    }

    await store.receive(._loaded(.init(articles: [], page: 1))) {
      $0.isLoading = false
      $0.currentPage = 1
      $0.hasReachedEnd = true
    }

    await store.finish()
  }

  @Test("List-detail pagination routes row actions through collection scope")
  @MainActor
  func listDetailPaginationRowScope() async {
    let store = TestStore(
      reducer: ListDetailPaginationFeature(articlesService: MockArticlesService()),
      initialState: .init(
        articles: MockArticlesService.page0,
        currentPage: 0,
        isLoading: false,
        hasReachedEnd: false,
        errorMessage: nil
      )
    )

    let targetID = MockArticlesService.page0[0].id
    let article = store.scope(
      collection: \.articles,
      id: targetID,
      action: ListDetailPaginationFeature.Action.articleActionPath
    )

    await article.send(.toggleFavorite) {
      $0.isFavorite = true
    }
    #expect(store.state.articles.first(where: { $0.id == targetID })?.isFavorite == true)
    await store.finish()
  }

  @Test("List-detail scoped favorite binding updates the parent and refreshed projection")
  @MainActor
  func listDetailFavoriteBinding() {
    let first = SampleArticle(title: "Article #1", summary: "First article")
    let store = Store(
      reducer: ListDetailPaginationFeature(),
      initialState: .init(articles: [first])
    )
    let article = store.scope(
      collection: \.articles,
      action: ListDetailPaginationFeature.Action.articleActionPath
    )[0]
    let favorite = article.binding(
      \.$isFavorite,
      to: SampleArticleRowFeature.Action.setIsFavorite
    )

    #expect(favorite.wrappedValue == false)
    favorite.wrappedValue = true
    #expect(store.state.articles[0].isFavorite)
    #expect(article.isFavorite)
    #expect(
      store.scope(
        collection: \.articles,
        action: ListDetailPaginationFeature.Action.articleActionPath
      )[0].isFavorite
    )
  }

  // MARK: - OfflineFirstDemo

  @Test("Offline-first save confirms optimistic update when repository succeeds")
  @MainActor
  func offlineFirstSaveConfirmed() async {
    let draftID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    let repository = MockDraftRepository()
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: repository, debounceDuration: .milliseconds(1)),
      initialState: .init(
        draft: SampleDraft(id: draftID, title: "Offline-first draft"),
        log: [],
        errorMessage: nil
      )
    )

    await store.send(.saveNow)

    await store.receive(._persistPendingSave)
    // No-op because title matches lastSavedTitle.
    await store.assertNoBufferedActions()

    // Now make the draft dirty and persist.
    await store.send(.titleChanged("Edited title")) {
      $0.draft.title = "Edited title"
      $0.log = ["edit: 'Edited title'"]
    }

    await store.send(.saveNow)

    await store.receive(._persistPendingSave) {
      $0.draft.inFlightTitle = "Edited title"
      $0.log = ["edit: 'Edited title'", "save attempt: 'Edited title'"]
    }

    await store.receive(._saveConfirmed("Edited title")) {
      $0.draft.lastSavedTitle = "Edited title"
      $0.draft.inFlightTitle = nil
      $0.errorMessage = nil
      $0.log = [
        "edit: 'Edited title'",
        "save attempt: 'Edited title'",
        "confirmed: 'Edited title'",
      ]
    }
    await store.finish()
  }

  @Test("Offline-first save rolls back when repository fails")
  @MainActor
  func offlineFirstSaveRolledBack() async {
    let draftID = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    let repository = MockDraftRepository(shouldFail: true)
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: repository, debounceDuration: .milliseconds(1)),
      initialState: .init(
        draft: SampleDraft(id: draftID, title: "Offline-first draft"),
        log: [],
        errorMessage: nil
      )
    )

    await store.send(.titleChanged("Broken edit")) {
      $0.draft.title = "Broken edit"
      $0.log = ["edit: 'Broken edit'"]
    }

    await store.send(.saveNow)

    await store.receive(._persistPendingSave) {
      $0.draft.inFlightTitle = "Broken edit"
      $0.log = ["edit: 'Broken edit'", "save attempt: 'Broken edit'"]
    }

    await store.receive(
      ._saveRolledBack(
        .init(
          previous: "Offline-first draft",
          failedTitle: "Broken edit",
          reason: "mock-rejected"
        )
      )
    ) {
      $0.draft.title = "Offline-first draft"
      $0.draft.inFlightTitle = nil
      $0.errorMessage = "mock-rejected"
      $0.log = [
        "edit: 'Broken edit'",
        "save attempt: 'Broken edit'",
        "rolled back current in-flight 'Broken edit' to 'Offline-first draft': mock-rejected",
      ]
    }
    await store.finish()
  }

  @Test("Offline-first saveNow cancels pending debounce and avoids duplicate saves")
  @MainActor
  func offlineFirstSaveNowCancelsPendingDebounce() async {
    let clock = ManualTestClock()
    let repository = MockDraftRepository(clock: clock)
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: repository, debounceDuration: .milliseconds(100)),
      initialState: .init(),
      clock: clock
    )

    await store.send(.titleChanged("Edited title")) {
      $0.draft.title = "Edited title"
      $0.log = ["edit: 'Edited title'"]
    }

    await store.send(.saveNow)

    await store.receive(._persistPendingSave) {
      $0.draft.inFlightTitle = "Edited title"
      $0.errorMessage = nil
      $0.log = ["edit: 'Edited title'", "save attempt: 'Edited title'"]
    }

    await store.receive(._saveConfirmed("Edited title")) {
      $0.draft.lastSavedTitle = "Edited title"
      $0.draft.inFlightTitle = nil
      $0.errorMessage = nil
      $0.log = [
        "edit: 'Edited title'",
        "save attempt: 'Edited title'",
        "confirmed: 'Edited title'",
      ]
    }

    await clock.advance(by: .milliseconds(100))
    await store.finish()
    #expect(await repository.saveCount == 1)
  }

  @Test("Offline-first stale save failure keeps the latest local edit")
  @MainActor
  func offlineFirstStaleSaveFailureKeepsLatestEdit() async throws {
    let clock = ManualTestClock()
    let repository = MockDraftRepository(
      failureMode: .alwaysReject,
      saveDelay: .milliseconds(20),
      clock: clock
    )
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: repository, debounceDuration: .seconds(1)),
      initialState: .init(),
      clock: clock
    )

    await store.send(.titleChanged("Broken edit")) {
      $0.draft.title = "Broken edit"
      $0.log = ["edit: 'Broken edit'"]
    }

    await store.send(.saveNow)

    await store.receive(._persistPendingSave) {
      $0.draft.inFlightTitle = "Broken edit"
      $0.errorMessage = nil
      $0.log = ["edit: 'Broken edit'", "save attempt: 'Broken edit'"]
    }
    try await clock.waitForSleepers(atLeast: 1)

    await store.send(.titleChanged("Newer local edit")) {
      $0.draft.title = "Newer local edit"
      $0.log = ["edit: 'Broken edit'", "save attempt: 'Broken edit'", "edit: 'Newer local edit'"]
    }

    await clock.advance(by: .milliseconds(20))

    await store.receive(
      ._saveRolledBack(
        .init(
          previous: "Offline-first draft",
          failedTitle: "Broken edit",
          reason: "mock-rejected"
        )
      )
    ) {
      $0.draft.inFlightTitle = nil
      $0.errorMessage = "mock-rejected"
      $0.log = [
        "edit: 'Broken edit'",
        "save attempt: 'Broken edit'",
        "edit: 'Newer local edit'",
        "cleared stale in-flight 'Broken edit': mock-rejected",
      ]
    }

    #expect(store.state.draft.title == "Newer local edit")
    #expect(store.state.draft.lastSavedTitle == "Offline-first draft")
    await store.cancelAllEffects()
    await store.finish()
  }

  /// Sends an edit of `second` whose debounce ends while the save of "B" is still running, then
  /// lets that save answer and drains the store. Every later save answers at once.
  @MainActor
  private func overlapOfflineSaves(
    second: String,
    repository: MockDraftRepository,
    clock: ManualTestClock
  ) async throws -> OfflineFirstFeature.State {
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: repository, debounceDuration: .milliseconds(100)),
      initialState: .init(),
      clock: clock
    )
    store.exhaustivity = .off

    await store.send(.titleChanged("B"))
    await store.send(.saveNow)
    await store.receive(._persistPendingSave)
    try await clock.waitForSleepers(atLeast: 1)

    await store.send(.titleChanged(second))
    try await clock.waitForSleepers(atLeast: 2)
    await clock.advance(by: .milliseconds(100))
    await store.receive(._persistPendingSave)

    await clock.advance(by: .milliseconds(400))
    await store.finish()
    return store.state
  }

  @Test("Offline-first saves a title typed back to the last saved one during a save")
  @MainActor
  func offlineFirstRevertDuringSaveIsSaved() async throws {
    let clock = ManualTestClock()
    let repository = MockDraftRepository(
      saveDelay: .milliseconds(500), delayedTitles: ["B"], clock: clock)

    let state = try await overlapOfflineSaves(
      second: "Offline-first draft", repository: repository, clock: clock)

    #expect(state.draft.title == "Offline-first draft")
    #expect(!state.draft.isDirty)
    #expect(await repository.serverTitle == "Offline-first draft")
  }

  @Test("Offline-first rollback restores the title the server confirmed during the overlap")
  @MainActor
  func offlineFirstRollbackAfterOverlapRestoresServerTitle() async throws {
    let clock = ManualTestClock()
    let repository = MockDraftRepository(
      failureMode: .reject(["C"]),
      saveDelay: .milliseconds(500),
      delayedTitles: ["B"],
      clock: clock
    )

    let state = try await overlapOfflineSaves(second: "C", repository: repository, clock: clock)

    #expect(await repository.serverTitle == "B")
    #expect(state.draft.title == "B")
    #expect(!state.draft.isDirty)
    #expect(state.errorMessage == "mock-rejected")
  }

  @Test("Offline-first saves the newer edit after the running save is rejected")
  @MainActor
  func offlineFirstNewerEditIsSavedAfterRejection() async throws {
    let clock = ManualTestClock()
    let repository = MockDraftRepository(
      failureMode: .reject(["B"]),
      saveDelay: .milliseconds(500),
      delayedTitles: ["B"],
      clock: clock
    )

    let state = try await overlapOfflineSaves(second: "C", repository: repository, clock: clock)

    #expect(await repository.serverTitle == "C")
    #expect(state.draft.title == "C")
    #expect(!state.draft.isDirty)
    #expect(state.errorMessage == nil)
    #expect(
      state.log == [
        "edit: 'B'",
        "save attempt: 'B'",
        "edit: 'C'",
        "cleared stale in-flight 'B': mock-rejected",
        "save attempt: 'C'",
        "confirmed: 'C'",
      ])
  }

  @Test("Offline-first rolls back when the repository gives up with a cancellation error")
  @MainActor
  func offlineFirstRepositoryCancellationRollsBack() async {
    let store = TestStore(
      reducer: OfflineFirstFeature(repository: MockDraftRepository(failureMode: .alwaysCancel)),
      clock: ManualTestClock()
    )
    store.exhaustivity = .off

    await store.send(.titleChanged("B"))
    await store.send(.saveNow)
    await store.finish()

    #expect(store.state.draft.title == "Offline-first draft")
    #expect(!store.state.draft.isDirty)
    #expect(store.state.errorMessage != nil)
  }

  // MARK: - RealtimeStreamDemo

  @Test("Realtime stream emits ticks when the clock advances")
  @MainActor
  func realtimeStreamAdvancesClock() async throws {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: RealtimeStreamFeature(tickInterval: .milliseconds(100)),
      clock: clock
    )

    await store.send(.subscribe) {
      $0.isSubscribed = true
    }

    try await clock.waitForSleepers(atLeast: 1)

    await clock.advance(by: .milliseconds(100))
    await store.receive(._tick(1)) {
      $0.ticks = [1]
      $0.totalTicksReceived = 1
    }

    try await clock.waitForSleepers(atLeast: 1)
    await clock.advance(by: .milliseconds(100))
    await store.receive(._tick(2)) {
      $0.ticks = [1, 2]
      $0.totalTicksReceived = 2
    }

    await store.send(.unsubscribe) {
      $0.isSubscribed = false
    }

    await store.finish()
  }

  @Test("Realtime stream unsubscribe stops delivering ticks")
  @MainActor
  func realtimeStreamUnsubscribeStopsTicks() async {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: RealtimeStreamFeature(tickInterval: .milliseconds(100)),
      clock: clock
    )

    await store.send(.subscribe) {
      $0.isSubscribed = true
    }
    await store.send(.unsubscribe) {
      $0.isSubscribed = false
    }

    await clock.advance(by: .seconds(1))
    await store.finish()
    #expect(store.state.ticks.isEmpty)
  }

  @Test("Realtime stream subscribe restarts the loop without duplicating tick emitters")
  @MainActor
  func realtimeStreamSubscribeRestartsLoop() async throws {
    let clock = ManualTestClock()
    let store = TestStore(
      reducer: RealtimeStreamFeature(tickInterval: .milliseconds(100)),
      clock: clock
    )

    await store.send(.subscribe) {
      $0.isSubscribed = true
    }
    try await clock.waitForSleepers(atLeast: 1)
    let registrationsBeforeFirstTick = await clock.sleepRegistrationCount

    await clock.advance(by: .milliseconds(100))
    await store.receive(._tick(1)) {
      $0.ticks = [1]
      $0.totalTicksReceived = 1
    }

    // Ensure the original loop has parked its next sleep before measuring the
    // replacement boundary. Otherwise that follow-up registration can satisfy
    // the restart wait and let the test advance a sleeper that is being
    // cancelled instead of the replacement loop.
    try await clock.waitForSleepRegistrations(toReach: registrationsBeforeFirstTick + 1)

    // Restarting a cancellable sleep can keep `sleeperCount` at 1 across the
    // cancel + re-register boundary, so a sleeper-count wait cannot prove the
    // replacement loop is ready. The cumulative registration count can:
    // capture it before the restart and wait for the next registration.
    let registrationsBeforeRestart = await clock.sleepRegistrationCount
    await store.send(.subscribe) {
      $0.isSubscribed = true
    }
    try await clock.waitForSleepRegistrations(toReach: registrationsBeforeRestart + 1)

    await clock.advance(by: .milliseconds(100))
    await store.receive(._tick(1)) {
      $0.ticks = [1, 1]
      $0.totalTicksReceived = 2
    }

    await store.send(.unsubscribe) {
      $0.isSubscribed = false
    }
    await store.finish()
  }

  @Test("Realtime stream retains only the displayed tick window and preserves totals")
  @MainActor
  func realtimeStreamBoundsRetainedTicks() async {
    let store = Store(reducer: RealtimeStreamFeature())

    for value in 1...20 {
      store.send(._tick(value))
    }

    #expect(store.state.ticks == Array(9...20))
    #expect(store.state.totalTicksReceived == 20)

    store.send(.clearTicks)
    #expect(store.state.ticks.isEmpty)
    #expect(store.state.totalTicksReceived == 0)
  }

  // MARK: - FormValidationDemo

  @Test("Form validation blocks submit until cross-field rules pass")
  @MainActor
  func formValidationBlocksInvalidSubmit() async {
    let store = TestStore(reducer: FormValidationFeature())

    await store.send(.setFullName("Ada")) {
      $0.fullName = "Ada"
    }
    await store.send(.setEmail("ada@innosquad.com")) {
      $0.email = "ada@innosquad.com"
    }
    await store.send(.setConfirmEmail("different@innosquad.com")) {
      $0.confirmEmail = "different@innosquad.com"
    }
    await store.send(.submit) {
      $0.validationMessages = [
        "Full name must include at least two words.",
        "Confirmation email must match the primary email.",
        "Accept the terms before submitting.",
      ]
      $0.diagnostics = ["blocked submit with 3 validation issue(s)"]
      $0.hasAttemptedSubmit = true
    }

    await store.finish()
  }

  @Test("Form validation submits cleanly and reset clears bindable fields")
  @MainActor
  func formValidationSubmitsAndResets() async {
    let store = TestStore(reducer: FormValidationFeature())

    await store.send(.setFullName("Ada Lovelace")) {
      $0.fullName = "Ada Lovelace"
    }
    await store.send(.setEmail("ada@innosquad.com")) {
      $0.email = "ada@innosquad.com"
    }
    await store.send(.setConfirmEmail("ada@innosquad.com")) {
      $0.confirmEmail = "ada@innosquad.com"
    }
    await store.send(.setAcceptsTerms(true)) {
      $0.acceptsTerms = true
    }
    await store.send(.submit) {
      $0.validationMessages = []
      $0.diagnostics = ["submitted form successfully"]
      $0.submittedSummary = "Ada Lovelace <ada@innosquad.com>"
      $0.hasAttemptedSubmit = true
    }
    await store.send(.reset) {
      $0.fullName = ""
      $0.email = ""
      $0.confirmEmail = ""
      $0.acceptsTerms = false
      $0.validationMessages = []
      $0.diagnostics = [
        "submitted form successfully",
        "reset form",
      ]
      $0.submittedSummary = nil
      $0.hasAttemptedSubmit = false
    }

    await store.finish()
  }

  @Test("Form validation submits the normalized values it validated")
  @MainActor
  func formValidationSubmitsNormalizedValues() async {
    let store = TestStore(
      reducer: FormValidationFeature(),
      initialState: .init(
        fullName: "  Ada Lovelace ",
        email: " ada@innosquad.com",
        confirmEmail: "ada@innosquad.com ",
        acceptsTerms: true
      )
    )

    await store.send(.submit) {
      $0.diagnostics = ["submitted form successfully"]
      $0.submittedSummary = "Ada Lovelace <ada@innosquad.com>"
      $0.hasAttemptedSubmit = true
    }

    await store.finish()
  }

  // MARK: - BidirectionalWebSocketDemo

  @Test("Bidirectional websocket bounds transcript rows and oversized payloads")
  @MainActor
  func bidirectionalWebSocketBoundsTranscript() async throws {
    let store = Store(
      reducer: BidirectionalWebSocketFeature(
        socketClient: ScriptedBidirectionalSocketClient(),
        integrationNote: "Test transport"
      )
    )

    for value in 0..<11 {
      store.send(._transportEvent(.received("message \(value)")))
    }

    #expect(
      store.state.transcript.count == BidirectionalWebSocketFeature.State.retainedTranscriptLimit)
    #expect(store.state.transcript.first == "inbound: message 1")
    #expect(store.state.transcript.last == "inbound: message 10")

    let oversizedPayload = String(repeating: "물", count: 2_000)
    store.send(._transportEvent(.received(oversizedPayload)))
    let retainedPayload = try #require(store.state.transcript.last)
    #expect(
      retainedPayload.utf8.count <= BidirectionalWebSocketFeature.State.maximumTranscriptRowBytes)
    #expect(retainedPayload.hasSuffix(BidirectionalWebSocketFeature.State.truncationMarker))
  }

  @Test("Bidirectional websocket demo connects, sends, and disconnects through the adapter")
  @MainActor
  func bidirectionalWebSocketConnectSendDisconnect() async {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: ScriptedBidirectionalSocketClient(),
        integrationNote: "Test transport"
      )
    )

    await store.send(.connectTapped) {
      $0.connectionState = .connecting
      $0.statusNote = "Connecting via adapter"
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.connected("sample-echo"))) {
      $0.connectionState = .connected
      $0.statusNote = "Connected via sample-echo"
      $0.transcript = ["system: Connected via sample-echo"]
      $0.canReconnect = false
    }

    await store.send(.setDraftMessage("hello")) {
      $0.draftMessage = "hello"
    }
    await store.send(.sendTapped) {
      $0.sendingMessage = "hello"
    }
    await store.receive(._sendSucceeded) {
      $0.draftMessage = ""
      $0.sendingMessage = nil
    }
    await store.receive(._transportEvent(.sent("hello"))) {
      $0.statusNote = "Sent message"
      $0.transcript = [
        "system: Connected via sample-echo",
        "outbound: hello",
      ]
    }
    await store.receive(._transportEvent(.received("echo: hello"))) {
      $0.statusNote = "Received message"
      $0.transcript = [
        "system: Connected via sample-echo",
        "outbound: hello",
        "inbound: echo: hello",
      ]
    }

    await store.send(.disconnectTapped) {
      $0.connectionState = .disconnected
      $0.statusNote = "Disconnected by sample action"
      $0.canReconnect = true
    }

    await store.finish()
  }

  @Test("Bidirectional websocket preserves the draft when send fails")
  @MainActor
  func bidirectionalWebSocketPreservesDraftOnSendFailure() async {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: ThrowingSendBidirectionalSocketClient(),
        integrationNote: "Test transport"
      ),
      initialState: .init(
        draftMessage: "retry me",
        connectionState: .connected,
        statusNote: "Connected",
        transcript: [],
        lastError: nil,
        canReconnect: false
      )
    )

    await store.send(.sendTapped) {
      $0.sendingMessage = "retry me"
    }
    await store.receive(._transportEvent(.transportFailure("mock send failure"))) {
      $0.sendingMessage = nil
      $0.connectionState = .disconnected
      $0.statusNote = "Transport error"
      $0.draftMessage = "retry me"
      $0.lastError = "mock send failure"
      $0.canReconnect = true
      $0.transcript = ["system: transport error mock send failure"]
    }

    await store.finish()
  }

  @Test("Bidirectional websocket ignores send while disconnected")
  @MainActor
  func bidirectionalWebSocketSendWhileDisconnectedIsNoOp() async {
    let socketClient = CountingBidirectionalSocketClient()
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: socketClient,
        integrationNote: "Test transport"
      ),
      initialState: .init(
        draftMessage: "do not send",
        connectionState: .disconnected,
        statusNote: "Disconnected",
        transcript: [],
        lastError: nil,
        canReconnect: true
      ),
      effectTimeout: .milliseconds(20)
    )

    await store.send(.sendTapped)
    for _ in 0..<20 {
      await Task.yield()
    }

    #expect(await socketClient.sendCount == 0)
    await store.finish()
  }

  /// A connected store whose draft is "one" and whose sends take 100 ms of `clock` time.
  @MainActor
  private func slowSendWebSocketStore(
    socketClient: SlowSendBidirectionalSocketClient,
    clock: ManualTestClock
  ) -> TestStore<BidirectionalWebSocketFeature> {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: socketClient,
        integrationNote: "Test transport"
      ),
      initialState: .init(draftMessage: "one", connectionState: .connected),
      clock: clock
    )
    store.exhaustivity = .off
    return store
  }

  @Test(
    "Bidirectional websocket keeps text typed while a send is pending",
    arguments: ["two", "one", "one "])
  @MainActor
  func bidirectionalWebSocketKeepsTextTypedDuringSend(draft: String) async throws {
    let clock = ManualTestClock()
    let store = slowSendWebSocketStore(
      socketClient: SlowSendBidirectionalSocketClient(clock: clock), clock: clock)

    await store.send(.sendTapped)
    try await clock.waitForSleepers(atLeast: 1)
    await store.send(.setDraftMessage(""))
    await store.send(.setDraftMessage(draft))
    await clock.advance(by: .milliseconds(100))
    await store.finish()

    #expect(store.state.draftMessage == draft)
    #expect(!store.state.editedDuringSend)
    #expect(store.state.canSendMessage)
    #expect(store.state.transcript == ["outbound: one", "inbound: echo: one"])
  }

  @Test("Bidirectional websocket sends a message once when Send is tapped twice")
  @MainActor
  func bidirectionalWebSocketRepeatedSendTapSendsOnce() async throws {
    let clock = ManualTestClock()
    let socketClient = SlowSendBidirectionalSocketClient(clock: clock)
    let store = slowSendWebSocketStore(socketClient: socketClient, clock: clock)

    await store.send(.sendTapped)
    try await clock.waitForSleepers(atLeast: 1)
    #expect(!store.state.canSendMessage)
    await store.send(.sendTapped)
    await clock.advance(by: .milliseconds(100))
    await store.finish()

    #expect(await socketClient.sentTexts == ["one"])
    #expect(store.state.draftMessage.isEmpty)
  }

  @Test(
    "Bidirectional websocket drops a pending send when the connection ends or is replaced",
    arguments: [
      BidirectionalWebSocketFeature.Action.disconnectTapped,
      ._transportEvent(.disconnected("peer closed")),
      ._transportEvent(.transportFailure("transport failed")),
      ._transportEvent(.reconnecting("link lost")),
    ])
  @MainActor
  func bidirectionalWebSocketDropsPendingSendAtConnectionEnd(
    ending: BidirectionalWebSocketFeature.Action
  ) async throws {
    let clock = ManualTestClock()
    let store = slowSendWebSocketStore(
      socketClient: SlowSendBidirectionalSocketClient(clock: clock), clock: clock)

    await store.send(.sendTapped)
    try await clock.waitForSleepers(atLeast: 1)
    await store.send(ending)
    let ended = store.state
    await clock.advance(by: .milliseconds(100))
    await store.finish()

    // The late answer of the old connection changes nothing.
    #expect(store.state == ended)
    #expect(store.state.connectionState != .connected)
    #expect(store.state.sendingMessage == nil)
    #expect(store.state.draftMessage == "one")

    // The unsent draft can be sent on the next connection.
    await store.send(._transportEvent(.connected(nil)))
    #expect(store.state.canSendMessage)
    await store.finish()
  }

  @Test("Bidirectional websocket demo reconnects through the adapter boundary")
  @MainActor
  func bidirectionalWebSocketReconnects() async {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: ScriptedBidirectionalSocketClient(),
        integrationNote: "Test transport"
      ),
      initialState: .init(
        draftMessage: "",
        connectionState: .disconnected,
        statusNote: "Disconnected",
        transcript: ["system: Transport adapter closed the sample connection."],
        lastError: nil,
        canReconnect: true
      )
    )

    await store.send(.reconnectTapped) {
      $0.connectionState = .reconnecting
      $0.statusNote = "Requesting adapter reconnect"
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.connected("sample-echo"))) {
      $0.connectionState = .connected
      $0.statusNote = "Connected via sample-echo"
      $0.transcript = [
        "system: Transport adapter closed the sample connection.",
        "system: Connected via sample-echo",
      ]
      $0.canReconnect = false
    }

    await store.send(.disconnectTapped) {
      $0.connectionState = .disconnected
      $0.statusNote = "Disconnected by sample action"
      $0.canReconnect = true
    }
    await store.finish()
  }

  @Test("Bidirectional websocket failure resets connection state and surfaces reconnect")
  @MainActor
  func bidirectionalWebSocketFailureResetsConnectionState() async {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: FailingBidirectionalSocketClient(),
        integrationNote: "Test transport"
      )
    )

    await store.send(.connectTapped) {
      $0.connectionState = .connecting
      $0.statusNote = "Connecting via adapter"
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.transportFailure("mock transport failure"))) {
      $0.connectionState = .disconnected
      $0.statusNote = "Transport error"
      $0.lastError = "mock transport failure"
      $0.canReconnect = true
      $0.transcript = ["system: transport error mock transport failure"]
    }

    await store.finish()
  }

  @Test("Bidirectional websocket reconnecting event keeps manual reconnect disabled")
  @MainActor
  func bidirectionalWebSocketAutoRetrySurfacesReconnectingState() async {
    let store = TestStore(
      reducer: BidirectionalWebSocketFeature(
        socketClient: ReconnectingBidirectionalSocketClient(),
        integrationNote: "Test transport"
      )
    )

    await store.send(.connectTapped) {
      $0.connectionState = .connecting
      $0.statusNote = "Connecting via adapter"
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.connected("sample-echo"))) {
      $0.connectionState = .connected
      $0.statusNote = "Connected via sample-echo"
      $0.transcript = ["system: Connected via sample-echo"]
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.reconnecting("mock retryable transport failure"))) {
      $0.connectionState = .reconnecting
      $0.statusNote = "Reconnecting"
      $0.transcript = [
        "system: Connected via sample-echo",
        "system: reconnecting via transport adapter mock retryable transport failure",
      ]
      $0.canReconnect = false
    }
    await store.receive(._transportEvent(.connected("sample-echo"))) {
      $0.connectionState = .connected
      $0.statusNote = "Connected via sample-echo"
      $0.transcript = [
        "system: Connected via sample-echo",
        "system: reconnecting via transport adapter mock retryable transport failure",
        "system: Connected via sample-echo",
      ]
      $0.canReconnect = false
    }

    await store.finish()
  }

  @Test("Bidirectional websocket adapter mapper surfaces reconnecting for retryable errors")
  func bidirectionalWebSocketAdapterMapperMapsRetryableTransportError() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .failure("ping timeout"),
      adapterState: .reconnecting,
      willRetry: true
    )

    #expect(mapped == .reconnecting("ping timeout"))
  }

  @Test("Bidirectional websocket adapter mapper surfaces terminal failures while reconnecting")
  func bidirectionalWebSocketAdapterMapperMapsTerminalFailureWhileReconnecting() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .failure("retry budget exhausted"),
      adapterState: .reconnecting,
      willRetry: false
    )

    #expect(mapped == .transportFailure("retry budget exhausted"))
  }

  @Test("Bidirectional websocket adapter mapper surfaces reconnecting for retryable peer closes")
  func bidirectionalWebSocketAdapterMapperMapsRetryablePeerClose() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .disconnected(nil),
      adapterState: .disconnected,
      willRetry: true
    )

    #expect(mapped == .reconnecting("Socket disconnected."))
  }

  @Test("Bidirectional websocket adapter mapper keeps terminal peer closes disconnected")
  func bidirectionalWebSocketAdapterMapperMapsTerminalPeerClose() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .disconnected(nil),
      adapterState: .disconnected,
      willRetry: false
    )

    #expect(mapped == .disconnected("Socket disconnected."))
  }

  @Test("Bidirectional websocket adapter mapper requires retry metadata for reconnecting")
  func bidirectionalWebSocketAdapterMapperRequiresRetryMetadata() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .disconnected(nil),
      adapterState: .disconnected,
      willRetry: false
    )

    #expect(mapped == .disconnected("Socket disconnected."))
  }

  @Test("Bidirectional websocket adapter mapper keeps exhausted retry budgets disconnected")
  func bidirectionalWebSocketAdapterMapperKeepsExhaustedRetryBudgetDisconnected() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .disconnected(nil),
      adapterState: .disconnected,
      willRetry: false
    )

    #expect(mapped == .disconnected("Socket disconnected."))
  }

  @Test(
    "Bidirectional websocket adapter mapper keeps auto-reconnect disabled peer closes disconnected")
  func bidirectionalWebSocketAdapterMapperKeepsAutoReconnectDisabledPeerCloseDisconnected() {
    let mapped = BidirectionalSocketAdapterEventMapper.map(
      .disconnected(nil),
      adapterState: .disconnected,
      willRetry: false
    )

    #expect(mapped == .disconnected("Socket disconnected."))
  }
}

// MARK: - Test doubles

private struct MockAuthService: AuthServiceProtocol {
  func submitCredentials(
    username: String, password: String
  ) async throws -> AuthServiceChallenge {
    if username.contains("mfa") {
      return .mfaRequired(challengeID: "challenge-\(username)")
    }
    if password == "wrong" {
      throw AuthServiceError(errorDescription: "Invalid credentials")
    }
    return .authenticated(sessionID: "session-\(password)")
  }

  func submitMFA(code: String) async throws -> AuthServiceResult {
    if code == "000000" {
      throw AuthServiceError(errorDescription: "MFA code rejected")
    }
    return .authenticated(sessionID: "session-mfa-\(code)")
  }
}

private struct MockArticlesService: ArticlesServiceProtocol {
  static let page0: [SampleArticle] = [
    SampleArticle(
      id: UUID(uuidString: "00000000-0000-0000-0000-0000000B0001")!,
      title: "Mock Article #1",
      summary: "Mock summary 1"
    ),
    SampleArticle(
      id: UUID(uuidString: "00000000-0000-0000-0000-0000000B0002")!,
      title: "Mock Article #2",
      summary: "Mock summary 2"
    ),
  ]

  var pageCount: Int { 1 }

  func loadPage(_ page: Int, pageSize: Int) async throws -> [SampleArticle] {
    if page == 0 { return Self.page0 }
    return []
  }
}

private actor MockDraftRepository: DraftRepositoryProtocol {
  enum FailureMode: Equatable, Sendable {
    case never
    case alwaysReject
    case alwaysCancel
    case reject(Set<String>)

    func rejects(_ title: String) -> Bool {
      switch self {
      case .never: false
      case .alwaysReject, .alwaysCancel: true
      case .reject(let titles): titles.contains(title)
      }
    }
  }

  private let failureMode: FailureMode
  private let saveDelay: Duration
  private let delayedTitles: Set<String>?
  private let clock: ManualTestClock?
  private(set) var saveCount = 0
  /// Changes when an accepted request arrives, before its delayed answer.
  private(set) var serverTitle = "Offline-first draft"

  init(
    shouldFail: Bool = false,
    failureMode: FailureMode? = nil,
    saveDelay: Duration = .zero,
    delayedTitles: Set<String>? = nil,
    clock: ManualTestClock? = nil
  ) {
    self.failureMode = failureMode ?? (shouldFail ? .alwaysReject : .never)
    self.saveDelay = saveDelay
    self.delayedTitles = delayedTitles
    self.clock = clock
  }

  func save(id: UUID, title: String) async throws {
    saveCount += 1
    let isRejected = failureMode.rejects(title)
    if !isRejected { serverTitle = title }
    if saveDelay > .zero, delayedTitles?.contains(title) ?? true {
      if let clock {
        try await clock.sleep(for: saveDelay)
      } else {
        try await Task.sleep(for: saveDelay)
      }
    }
    if failureMode == .alwaysCancel {
      throw CancellationError()
    }
    if isRejected {
      throw DraftRepositoryError(errorDescription: "mock-rejected")
    }
  }
}

private struct MockTodoService: SampleTodoServiceProtocol {
  static let fixtures: [SampleTodo] = [
    SampleTodo(
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000101")!,
      title: "Document legal transitions"
    ),
    SampleTodo(
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000102")!,
      title: "Keep navigation out of the phase graph"
    ),
    SampleTodo(
      id: UUID(uuidString: "00000000-0000-0000-0000-000000000103")!,
      title: "Assert transitions with TestStore"
    ),
  ]
  static let navigationTodoID =
    fixtures.first { $0.title == "Keep navigation out of the phase graph" }!.id
  static let assertionTodoID =
    fixtures.first { $0.title == "Assert transitions with TestStore" }!.id

  var shouldAlwaysFail = false

  func loadTodos(shouldFail: Bool) async throws -> [SampleTodo] {
    if shouldFail || shouldAlwaysFail {
      throw SampleTodoServiceError(errorDescription: "Sample network request failed")
    }
    return Self.fixtures
  }
}

private actor FailingBidirectionalSocketClient: BidirectionalSocketClient {
  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    AsyncStream { continuation in
      continuation.yield(.transportFailure("mock transport failure"))
      continuation.finish()
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await connect()
  }

  func disconnect() async {}

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    [.sent(text)]
  }
}

private actor ReconnectingBidirectionalSocketClient: BidirectionalSocketClient {
  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    AsyncStream { continuation in
      continuation.yield(.connected("sample-echo"))
      continuation.yield(.reconnecting("mock retryable transport failure"))
      continuation.yield(.connected("sample-echo"))
      continuation.finish()
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await connect()
  }

  func disconnect() async {}

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    [.sent(text)]
  }
}

private actor CountingBidirectionalSocketClient: BidirectionalSocketClient {
  private(set) var sendCount = 0

  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    AsyncStream { continuation in
      continuation.yield(.connected("counting"))
      continuation.finish()
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await connect()
  }

  func disconnect() async {}

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    sendCount += 1
    return [.sent(text)]
  }
}

private actor SlowSendBidirectionalSocketClient: BidirectionalSocketClient {
  private let clock: ManualTestClock
  private(set) var sentTexts: [String] = []

  init(clock: ManualTestClock) {
    self.clock = clock
  }

  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    AsyncStream { continuation in
      continuation.yield(.connected("slow"))
      continuation.finish()
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await connect()
  }

  func disconnect() async {}

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    sentTexts.append(text)
    try await clock.sleep(for: .milliseconds(100))
    return [.sent(text), .received("echo: \(text)")]
  }
}

private actor ThrowingSendBidirectionalSocketClient: BidirectionalSocketClient {
  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    AsyncStream { continuation in
      continuation.yield(.connected("sample-echo"))
      continuation.finish()
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await connect()
  }

  func disconnect() async {}

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    throw MockSendFailure()
  }
}

private struct MockSendFailure: LocalizedError {
  var errorDescription: String? {
    "mock send failure"
  }
}
