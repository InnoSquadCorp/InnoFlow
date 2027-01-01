// Explicitly labeled cross-framework transport sample.
//
// The reducer owns business-facing connection status and transcript entries.
// The websocket adapter owns protocol details, event streams, and reconnect
// mechanics. The default sample dependency is scripted for deterministic UI
// tests; apps can provide a live adapter at the app boundary.

import Foundation
import InnoFlow
import InnoFlowSwiftUI
import SwiftUI

public protocol BidirectionalSocketClient: Sendable {
  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent>
  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent>
  func disconnect() async
  func send(text: String) async throws -> [BidirectionalSocketTransportEvent]
}

public enum BidirectionalSocketTransportEvent: Equatable, Sendable {
  case connected(String?)
  case disconnected(String)
  case reconnecting(String)
  case received(String)
  case sent(String)
  case transportFailure(String)
}

private enum ScriptedBidirectionalSocketError: LocalizedError, Equatable, Sendable {
  case notConnected

  var errorDescription: String? {
    switch self {
    case .notConnected:
      "Connect the sample transport before sending a message."
    }
  }
}

public struct BidirectionalWebSocketDemoDependencies: Sendable {
  public static let defaultIntegrationNote =
    "Default sample transport is scripted for deterministic UI tests. Swap the dependency at the app boundary to talk to a live websocket backend that keeps protocol state, retry budget, and reconnect policy outside InnoFlow."

  public let socketClient: any BidirectionalSocketClient
  public let integrationNote: String

  public init(
    socketClient: any BidirectionalSocketClient,
    integrationNote: String
  ) {
    self.socketClient = socketClient
    self.integrationNote = integrationNote
  }

  public static var scripted: Self {
    .init(
      socketClient: ScriptedBidirectionalSocketClient(),
      integrationNote: Self.defaultIntegrationNote
    )
  }
}

actor ScriptedBidirectionalSocketClient: BidirectionalSocketClient {
  private var continuation: AsyncStream<BidirectionalSocketTransportEvent>.Continuation?
  private var isConnected = false

  func connect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    continuation?.finish()
    isConnected = true

    return AsyncStream<BidirectionalSocketTransportEvent> { continuation in
      self.continuation = continuation
      continuation.yield(BidirectionalSocketTransportEvent.connected("sample-echo"))
      continuation.onTermination = { _ in
        Task { await self.clearContinuationIfNeeded() }
      }
    }
  }

  func reconnect() async -> AsyncStream<BidirectionalSocketTransportEvent> {
    await disconnect()
    return await connect()
  }

  func disconnect() async {
    guard isConnected else { return }
    isConnected = false
    continuation?.yield(.disconnected("Transport adapter closed the sample connection."))
    continuation?.finish()
    continuation = nil
  }

  func send(text: String) async throws -> [BidirectionalSocketTransportEvent] {
    guard isConnected else { throw ScriptedBidirectionalSocketError.notConnected }
    return [
      .sent(text),
      .received("echo: \(text)"),
    ]
  }

  private func clearContinuationIfNeeded() {
    if !isConnected {
      continuation = nil
    }
  }
}

enum BidirectionalSocketAdapterState: Equatable, Sendable {
  case disconnected
  case connected
  case reconnecting
}

enum BidirectionalSocketAdapterEvent: Equatable, Sendable {
  case connected(String?)
  case disconnected(String?)
  case string(String)
  case data(Data)
  case failure(String)
  case heartbeat
}

enum BidirectionalSocketAdapterEventMapper {
  static func map(
    _ event: BidirectionalSocketAdapterEvent,
    adapterState: BidirectionalSocketAdapterState,
    willRetry: Bool
  ) -> BidirectionalSocketTransportEvent? {
    switch event {
    case .connected(let subprotocol):
      return .connected(subprotocol)

    case .disconnected(let reason):
      let reason = reason ?? "Socket disconnected."
      if willRetry {
        return .reconnecting(reason)
      }
      return .disconnected(reason)

    case .string(let value):
      return .received(value)

    case .data(let data):
      guard let text = String(data: data, encoding: .utf8) else { return nil }
      return .received(text)

    case .failure(let reason):
      if willRetry {
        return .reconnecting(reason)
      }
      return .transportFailure(reason)

    case .heartbeat:
      return nil
    }
  }
}

@InnoFlow
struct BidirectionalWebSocketFeature {
  struct Dependencies: Sendable {
    let socketClient: any BidirectionalSocketClient
    let integrationNote: String
  }

  struct State: Equatable, Sendable, DefaultInitializable {
    static let retainedTranscriptLimit = 10
    static let maximumTranscriptRowBytes = 4 * 1_024
    static let truncationMarker = " …[truncated]"

    enum ConnectionState: String, Equatable, Sendable {
      case idle
      case connecting
      case connected
      case reconnecting
      case disconnected
    }

    @BindableField var draftMessage = ""
    var connectionState: ConnectionState = .idle
    var statusNote = "Idle"
    var transcript: [String] = []
    var lastError: String?
    var canReconnect = false
    /// The text whose send has not been answered yet.
    var sendingMessage: String?
    // Editing and then restoring the original text still creates a new draft.
    var editedDuringSend = false

    mutating func appendTranscript(_ entry: String) {
      let storedEntry: String
      if entry.utf8.count <= Self.maximumTranscriptRowBytes {
        storedEntry = entry
      } else {
        let payloadBudget = Self.maximumTranscriptRowBytes - Self.truncationMarker.utf8.count
        var payload = ""
        var usedBytes = 0
        for scalar in entry.unicodeScalars {
          let scalarText = String(scalar)
          let scalarBytes = scalarText.utf8.count
          if usedBytes + scalarBytes > payloadBudget {
            break
          }
          payload.unicodeScalars.append(scalar)
          usedBytes += scalarBytes
        }
        storedEntry = payload + Self.truncationMarker
      }

      transcript.append(storedEntry)
      let overflow = transcript.count - Self.retainedTranscriptLimit
      if overflow > 0 {
        transcript.removeFirst(overflow)
      }
    }

    var canSendMessage: Bool {
      connectionState == .connected
        && sendingMessage == nil
        && !draftMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
  }

  enum Action: Equatable, Sendable {
    case setDraftMessage(String)
    case connectTapped
    case reconnectTapped
    case disconnectTapped
    case sendTapped
    case clearTranscript
    case _sendSucceeded
    case _transportEvent(BidirectionalSocketTransportEvent)
  }

  private enum StreamMode {
    case connect
    case reconnect
  }

  private static let streamCancellationID: StaticEffectID = "bidirectional-websocket-stream"
  private static let sendCancellationID: StaticEffectID = "bidirectional-websocket-send"
  static let defaultIntegrationNote = BidirectionalWebSocketDemoDependencies.defaultIntegrationNote

  let dependencies: Dependencies

  init(
    dependencies: Dependencies = .init(
      socketClient: ScriptedBidirectionalSocketClient(),
      integrationNote: Self.defaultIntegrationNote
    )
  ) {
    self.dependencies = dependencies
  }

  init(demoDependencies: BidirectionalWebSocketDemoDependencies) {
    self.init(
      dependencies: .init(
        socketClient: demoDependencies.socketClient,
        integrationNote: demoDependencies.integrationNote
      )
    )
  }

  init(
    socketClient: any BidirectionalSocketClient,
    integrationNote: String
  ) {
    self.init(
      dependencies: .init(
        socketClient: socketClient,
        integrationNote: integrationNote
      )
    )
  }

  var body: some Reducer<State, Action, Never> {
    Reduce { state, action in
      switch action {
      case .setDraftMessage(let value):
        if state.sendingMessage != nil { state.editedDuringSend = true }
        state.draftMessage = value
        state.lastError = nil
        return .none

      case .connectTapped:
        state.connectionState = .connecting
        state.statusNote = "Connecting via adapter"
        state.lastError = nil
        state.canReconnect = false
        return .concatenate(
          cancelPendingSend(state: &state),
          transportStreamEffect(mode: .connect)
        )

      case .reconnectTapped:
        state.connectionState = .reconnecting
        state.statusNote = "Requesting adapter reconnect"
        state.lastError = nil
        state.canReconnect = false
        return .concatenate(
          cancelPendingSend(state: &state),
          transportStreamEffect(mode: .reconnect)
        )

      case .disconnectTapped:
        state.connectionState = .disconnected
        state.statusNote = "Disconnected by sample action"
        state.canReconnect = true
        return .concatenate(
          .cancel(Self.streamCancellationID),
          cancelPendingSend(state: &state),
          .run { _, _ in
            await dependencies.socketClient.disconnect()
          }
        )

      case .sendTapped:
        let text = state.draftMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state.canSendMessage, !text.isEmpty else { return .none }
        state.sendingMessage = text
        let socketClient = dependencies.socketClient
        return .run { send, _ in
          do {
            let transportEvents = try await socketClient.send(text: text)
            await send(._sendSucceeded)
            for event in transportEvents {
              await send(._transportEvent(event))
            }
          } catch {
            await send(._transportEvent(.transportFailure(error.localizedDescription)))
          }
        }
        .cancellable(Self.sendCancellationID)

      case .clearTranscript:
        state.transcript = []
        return .none

      case ._sendSucceeded:
        // Text typed while the send was pending is the next draft.
        guard state.sendingMessage != nil else { return .none }
        if !state.editedDuringSend {
          state.draftMessage = ""
        }
        state.sendingMessage = nil
        state.editedDuringSend = false
        return .none

      case ._transportEvent(let event):
        switch event {
        case .connected(let subprotocol):
          let connectionLabel = subprotocol.map { "Connected via \($0)" } ?? "Connected"
          state.connectionState = .connected
          state.statusNote = connectionLabel
          state.lastError = nil
          state.canReconnect = false
          state.appendTranscript("system: \(connectionLabel)")
          return .none

        case .disconnected(let reason):
          state.connectionState = .disconnected
          state.statusNote = "Disconnected"
          state.lastError = nil
          state.canReconnect = true
          state.appendTranscript("system: \(reason)")
          return cancelPendingSend(state: &state)

        case .reconnecting(let reason):
          state.connectionState = .reconnecting
          state.statusNote = "Reconnecting"
          state.lastError = nil
          state.canReconnect = false
          state.appendTranscript("system: reconnecting via transport adapter \(reason)")
          // The adapter replaces the connection: a send that is still pending
          // belongs to the old one, and its draft stays for the new one.
          return cancelPendingSend(state: &state)

        case .received(let text):
          state.statusNote = "Received message"
          state.appendTranscript("inbound: \(text)")
          return .none

        case .sent(let text):
          state.statusNote = "Sent message"
          state.appendTranscript("outbound: \(text)")
          return .none

        case .transportFailure(let reason):
          state.connectionState = .disconnected
          state.statusNote = "Transport error"
          state.lastError = reason
          state.canReconnect = true
          state.appendTranscript("system: transport error \(reason)")
          return cancelPendingSend(state: &state)
        }
      }
    }
  }

  /// A send belongs to the connection it started on: when that connection ends
  /// or is replaced, a late answer must not reach the state.
  private func cancelPendingSend(state: inout State) -> EffectTask<Action> {
    state.sendingMessage = nil
    state.editedDuringSend = false
    return .cancel(Self.sendCancellationID)
  }

  private func transportStreamEffect(mode: StreamMode) -> EffectTask<Action> {
    let socketClient = dependencies.socketClient
    return .run { send, context in
      let stream: AsyncStream<BidirectionalSocketTransportEvent>
      switch mode {
      case .connect:
        stream = await socketClient.connect()
      case .reconnect:
        stream = await socketClient.reconnect()
      }

      do {
        for await event in stream {
          try await context.checkCancellation()
          await send(._transportEvent(event))
        }
      } catch is CancellationError {
        return
      } catch {
        return
      }
    }
    .cancellable(Self.streamCancellationID, cancelInFlight: true)
  }
}

struct BidirectionalWebSocketDemoView: View {
  @State private var store: Store<BidirectionalWebSocketFeature>
  private let integrationNote: String

  @MainActor
  init(
    dependencies: BidirectionalWebSocketDemoDependencies = .scripted
  ) {
    self.init(
      store: Store(
        reducer: BidirectionalWebSocketFeature(demoDependencies: dependencies)
      ),
      integrationNote: dependencies.integrationNote
    )
  }

  @MainActor
  init(
    store: Store<BidirectionalWebSocketFeature>,
    integrationNote: String
  ) {
    _store = State(initialValue: store)
    self.integrationNote = integrationNote
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 16) {
        DemoCard(
          title: "What this demonstrates",
          summary:
            "A reducer attached to a websocket adapter boundary. The reducer owns business-facing status and transcript state; the adapter owns connect, disconnect, retry, and raw transport events, including automatic reconnect transitions for retryable transport failures and peer closes."
        )

        DemoCard(
          title: "Transport ownership",
          summary: integrationNote
        )

        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("Status")
              .font(.headline)
            Spacer()
            Text(store.connectionState.rawValue.capitalized)
              .font(.subheadline.monospaced())
              .foregroundStyle(store.connectionState == .connected ? .green : .secondary)
              .accessibilityIdentifier("websocket.status")
          }

          Text(store.statusNote)
            .font(.footnote)
            .foregroundStyle(.secondary)

          TextField(
            "Message",
            text: store.binding(
              \.$draftMessage, to: BidirectionalWebSocketFeature.Action.setDraftMessage)
          )
          .sampleTextFieldStyle()
          .autocorrectionDisabled()
          .accessibilityIdentifier("websocket.message")

          HStack {
            Button("Connect") {
              store.send(.connectTapped)
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("websocket.connect")

            Button("Reconnect") {
              store.send(.reconnectTapped)
            }
            .buttonStyle(.bordered)
            .disabled(!store.canReconnect)
            .accessibilityIdentifier("websocket.reconnect")

            Button("Disconnect") {
              store.send(.disconnectTapped)
            }
            .buttonStyle(.bordered)
            .disabled(store.connectionState == .idle)
            .accessibilityIdentifier("websocket.disconnect")
          }

          HStack {
            Button("Send") {
              store.send(.sendTapped)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.canSendMessage)
            .accessibilityIdentifier("websocket.send")

            Button("Clear Log") {
              store.send(.clearTranscript)
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("websocket.clear")
          }

          if let lastError = store.lastError {
            Text(lastError)
              .font(.footnote)
              .foregroundStyle(.red)
              .accessibilityIdentifier("websocket.error")
          }

          Text(
            store.transcript.isEmpty
              ? "No websocket events yet."
              : store.transcript.suffix(10).joined(separator: "\n")
          )
          .font(.footnote.monospaced())
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(Color.primary.opacity(0.04))
          .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .accessibilityIdentifier("websocket.transcript")
        }
        .padding()
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      .padding()
    }
    .navigationTitle("Bidirectional WebSocket")
  }
}

#if !INNOFLOW_DISABLE_PREVIEWS
  #Preview("Bidirectional WebSocket") {
    NavigationStack {
      BidirectionalWebSocketDemoView()
    }
  }
// PreviewsMacros is unavailable in the Swift 6.3 command-line SDK.
#endif
