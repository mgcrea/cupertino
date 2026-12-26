import AppKit
import Foundation
import os

/// Reads one connection for the activity log.
///
/// MCP over stdio is newline-delimited JSON, so frames can be picked off the
/// wire without interpreting them. One instance per connection.
///
/// **Both directions now, and they are different threads.** `saw` is driven by
/// the client→server pump and `answered` by the server→client one, which is why
/// the id table below is behind a lock where nothing here used to need one. The
/// line buffers are not shared — each direction owns its own `LineReader`, and
/// each is touched by exactly one thread.
///
/// Best effort, and strictly non-blocking: this must never slow or break a
/// pump. It records method names, the name of whatever a request reached for —
/// a tool name, a prompt name, a resource URI — and, for a surface that records
/// them, the arguments. Prose is blanked unless the surface asks for it. See
/// `CallCapture`, which owns both rules.
///
/// It is also where a Node call that changes the screen lights the notice,
/// because it is the one place the app sees every such call before the child
/// acts on it. `VisibleTools` says which calls those are.
///
/// A surface served in-process feeds it too, one whole frame at a time from the
/// thread serving the connection — see `ServerHost.serveInProcess`. Without that
/// Desktop, Simulator, Screen and Sound calls reached neither the Activity log
/// nor the audit file, and their sessions read zero calls however hard they
/// were driven.
///
/// `@unchecked` because the checker cannot see the arrangement that makes it true: state
/// both pumps and the renewal timer touch is behind `waiting`, `visible` and `connect`, and each
/// `FrameSplitter` is fed by one thread at a time — `requests` by `saw`, `responses` by
/// `answered`, or both by the one in-process serving thread — so neither is ever reached
/// from two threads at once. A deferred node session hands `saw` over once: the session
/// thread feeds it until the server starts, and the client→server pump from then on, a
/// thread that session thread starts. `pushes` is the same kind of state as `responses`: touched
/// only by whichever thread calls `answered` (the pump, or the in-process serving thread).
nonisolated final class RequestObserver: @unchecked Sendable {
  private let surface: Surface
  private let session: UUID

  private var requests = FrameSplitter(outlining: true)
  private var responses = FrameSplitter()
  private var pushes = PushScanner()

  /// JSON-RPC id → the log row that call was recorded in.
  ///
  /// Cupertino passes client ids through untouched — one child per connection,
  /// so there is no numbering to own and nothing that already correlates a
  /// reply with its request. Bastion gets this for free from the id remapping
  /// its supervisor has to do anyway; here it is a table of its own.
  ///
  /// Locked because the two pumps are two dedicated threads: `saw` inserts and
  /// `answered` removes. Bounded, because a server that never answers would
  /// otherwise grow it for the life of the connection — and the cap is the
  /// oldest-out kind rather than a refusal, since losing the correlation for a
  /// stale request is better than losing it for a live one.
  ///
  /// The tool name rides along, so `CallCapture.result` can apply the one per-tool rule it has.
  private let waiting = OSAllocatedUnfairLock<[(key: String, row: UUID, tool: String?)]>(
    initialState: [])
  private static let waitingLimit = 256

  /// Visible calls still running, and whether a renewal is already scheduled.
  ///
  /// Locked for the same two-thread reason as `waiting`. Kept apart from it
  /// because this one is filled whatever the capture mode: the notice is not
  /// part of the log, and switching recording off must not switch it off.
  private let visible = OSAllocatedUnfairLock(initialState: VisibleState())

  private struct VisibleState {
    var flight = VisibleTools.InFlight()
    var renewing = false
  }

  /// Under the linger, so a held notice never flickers between renewals.
  private static let renewEvery: TimeInterval = 1

  /// Whether this surface records anything beyond names, resolved once per
  /// connection rather than per frame — a `UserDefaults` read on a pump thread
  /// for every line is a cost with no payoff, and a setting changed mid-session
  /// applying at the next connection is the same rule the write gate follows.
  private let mode: CallCapture.Mode
  private let content: Bool

  /// Who the socket says is calling, for the connect line. Nil when it was not told.
  private let wiredClient: String?

  /// What the session sent before its first call, until the line saying so is
  /// logged; nil after, so a session past its connect phase parses nothing
  /// more for it. Locked because `closed()` is called from the thread that
  /// waited on the pumps, not from the one that feeds `note`.
  ///
  /// Nil from the start unless `tracesConnect`: only a node-hosted session has
  /// a spawn to defer, and only `run` calls `closed()`.
  private let connect: OSAllocatedUnfairLock<ConnectTraffic?>

  init(surface: Surface, session: UUID, wiredClient: String? = nil, tracesConnect: Bool = false) {
    self.surface = surface
    self.session = session
    self.wiredClient = wiredClient
    self.connect = OSAllocatedUnfairLock(initialState: tracesConnect ? ConnectTraffic() : nil)
    self.mode = SurfaceSettings.captureMode(surface)
    self.content = SurfaceSettings.capturesContent(surface)
  }

  /// Client → server.
  func saw(_ chunk: Data) {
    for line in requests.lines(chunk) { note(line) }
    for outline in requests.takeOutlines() { note(outline.frame, oversized: outline.bytes) }
  }

  /// Server → client.
  ///
  /// Only ever looked at when the surface records results — parsing every
  /// response to throw it away would be the most expensive thing on the hot
  /// path, and responses are the big frames.
  ///
  /// The cost of that: a tool that FAILED is only marked as such when results
  /// are on, because an `isError` result is a normal-looking response and the
  /// only way to know is to parse it. That is not a regression — nothing read
  /// this direction at all before — but it is the reason the red marker in the
  /// log is quiet on a surface set to arguments only. Making it always-on means
  /// paying the parse on every response, which is a trade worth making
  /// deliberately rather than by accident.
  ///
  /// The one other reason to parse: a visible call is waiting for its reply, so
  /// the notice it holds up can be let go. That is rare and brief, so the parse
  /// is paid only while it is true.
  ///
  /// A chunk that is not parsed is still handed to the splitter. Returning
  /// without it left a partial frame behind, the first chunk fed once a notice
  /// was held was glued onto it, and the reply that should have let the notice
  /// go never parsed — so it ran to its thirty-second cap.
  ///
  /// **A pushed update is the exception, and it is looked for first.** Which
  /// resources a server pushed into this session is as much a record of what
  /// Cupertino did as which tools were called, in every capture mode. The cost
  /// is one byte search per chunk (`CallCapture.pushMarker`), done before any
  /// splitting or parsing so a chunk without one still takes `skip` exactly as
  /// before. `PushScanner` decides, and carries what a read boundary would
  /// otherwise lose: a marker cut in two, and a push frame still open.
  func answered(_ chunk: Data) {
    let holding = !visible.withLock { $0.flight.isEmpty }
    let parsing = mode >= .argumentsAndResults || holding
    guard pushes.needsSplit(chunk, parsing: parsing) else {
      responses.skip(chunk)
      return
    }
    for line in responses.lines(chunk) {
      push(line)
      if parsing { reply(line) }
    }
  }

  /// Record one pushed update as a call of its own, with no arguments.
  ///
  /// The cheap byte test first, because a chunk being split may hold many
  /// frames and only the matching ones are worth a parse.
  private func push(_ line: Data) {
    guard line.range(of: CallCapture.pushMarker) != nil,
      let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let uri = CallCapture.pushedUri(object)
    else { return }
    hostCall(surface.id, "pushed \(uri)", arguments: nil)
  }

  private func reply(_ line: Data) {
    guard
      let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      CallCapture.isResponse(object),
      let key = CallCapture.idKey(object["id"])
    else { return }

    visible.withLock { $0.flight.answered(key) }
    guard mode >= .argumentsAndResults else { return }

    let waited = waiting.withLock { table -> (row: UUID, tool: String?)? in
      guard let index = table.firstIndex(where: { $0.key == key }) else { return nil }
      let entry = table.remove(at: index)
      return (entry.row, entry.tool)
    }
    guard let waited else { return }

    hostCallResult(
      waited.row,
      CallCapture.result(object, mode: mode, content: content, tool: waited.tool),
      failed: CallCapture.isFailure(object))
  }

  /// The connection is over: log the connect line if no call ever ended the phase.
  func closed() {
    let line = connect.withLock { traffic -> String? in
      defer { traffic = nil }
      return traffic?.atClose()
    }
    if let line { logConnect(line) }
  }

  /// To the Activity log, and to the unified log, which keeps a day of them
  /// where the Activity log keeps its last thousand rows and the stderr mirror
  /// goes nowhere for an app started with `open`. Read them back with
  /// `log show --style compact --last 1d --predicate 'subsystem == "io.mgcrea.cupertino"
  /// AND category == "connect" AND process == "Cupertino"'`; the process term leaves out
  /// what `make host-check` logs under the same subsystem.
  ///
  /// Public, because the line holds method names, `_meta` key names, hashes
  /// and the wired client's id only, never a param's value or `clientInfo`
  /// (see `ConnectTraffic`). Notice, not info: info is not kept on disk.
  private func logConnect(_ line: String) {
    let text = "\(line) (client \(wiredClient ?? "unknown"))"
    hostLog(surface.id, .info, text)
    Self.connectLog.notice("\(self.surface.id, privacy: .public): \(text, privacy: .public)")
  }

  private static let connectLog = Logger(subsystem: "io.mgcrea.cupertino", category: "connect")

  /// Feed the connect phase, while it is open.
  private func trace(_ line: Data) {
    let said = connect.withLock { traffic -> String? in
      guard traffic != nil else { return nil }
      let said = traffic?.saw(McpFrame.parse(line))
      if said != nil { traffic = nil }
      return said
    }
    if let said { logConnect(said) }
  }

  /// `oversized` is the size of the frame `line` stands for, when that was too
  /// large to keep: the call is recorded like any other, without its arguments.
  private func note(_ line: Data, oversized: Int? = nil) {
    trace(line)
    guard
      let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
      let method = object["method"] as? String
    else { return }

    let params = object["params"] as? [String: Any]

    // A subscription is opened here and, for `subscriptions/listen`, answered only
    // when it ends, so remembering it as a call would show a row that never
    // returns for as long as the session watches anything. It is logged once and
    // kept out of `waiting`. The response that ends a listen is not logged as an
    // unsubscribe: correlating it would need a table of open listens beside
    // `waiting`, for a line that says nothing the missing pushes do not.
    if CallCapture.isSubscription(method) {
      let uris = CallCapture.subscribedUris(params)
      hostLog(
        surface.id, .info, uris.isEmpty ? method : "subscribed \(uris.joined(separator: ", "))")
      return
    }

    // The three ways a client asks a server to DO something, each identified by
    // the one param that names what was asked for.
    //
    // Reading that param is not a widening of what this records. The claim on
    // screen is "method and tool names, and the arguments each was called with",
    // and a prompt name and a resource URI are identities in exactly the way a
    // tool name is: `apple_mail_draft_reply` and `cupertino://mail/inventory`
    // say WHICH capability was reached, never what was passed to it or what
    // came back. The alternative is worse than verbose — before this, expanding
    // a prompt logged a bare `prompts/get` and counted as nothing, so the
    // Activity window under-reported an agent that had just been handed a
    // write workflow.
    //
    // A surface serving its tools lazily wraps the real call one level down.
    // Both the identity below and the arguments further down have to be read
    // from the inner frame, or the row names the dispatcher and carries the
    // dispatcher's own two fields as if they were what was sent.
    var callParams = params
    if method == "tools/call", let outer = params?["name"] as? String,
      let unwrapped = CallCapture.unwrapFacade(name: outer, params: params)
    {
      // The inner frame already carries the real name under the same key, so
      // everything below reads it exactly as it reads an ordinary call.
      callParams = unwrapped.params
    }

    let identifier: String? =
      switch method {
      case "tools/call": callParams?["name"] as? String
      case "prompts/get": (params?["name"] as? String).map { "prompt: \($0)" }
      case "resources/read": (params?["uri"] as? String).map { "read: \($0)" }
      default: nil
      }

    if let identifier {
      if method == "tools/call" { light(identifier, id: object["id"]) }

      let id = session
      Task(priority: Sessions.priority) { @MainActor in Sessions.shared.counted(id: id) }

      let arguments =
        method == "tools/call"
        ? oversized.map { CallCapture.oversized(bytes: $0, mode: mode) }
          ?? CallCapture.arguments(params: callParams, mode: mode, content: content)
        : nil
      let row = hostCall(surface.id, identifier, arguments: arguments)

      // Only a request can be answered. A notification carries no id, and
      // remembering one would be a row waiting for a reply that cannot come.
      if mode >= .argumentsAndResults, let key = CallCapture.idKey(object["id"]) {
        waiting.withLock { table in
          table.append((key: key, row: row, tool: method == "tools/call" ? identifier : nil))
          if table.count > Self.waitingLimit { table.removeFirst(table.count - Self.waitingLimit) }
        }
      }
      return
    }

    // The peer is accepted with a nil address and never identified, so the
    // handshake is the only place a client says who it is.
    if method == "initialize", let info = params?["clientInfo"] as? [String: Any],
      let name = info["name"] as? String
    {
      let id = session
      Sessions.noteClient(id: id, name)
      Task(priority: Sessions.priority) { @MainActor in Sessions.shared.named(id: id, name) }
    }

    hostLog(surface.id, .info, method)
  }

  // ─── the notice ────────────────────────────────────────────────────────────

  /// Light the notice for a call that changes the screen, and hold it until
  /// the call is answered.
  ///
  /// Before the child sees the request, which is the point: the notice is
  /// meant to be up by the time Mail comes forward, not after.
  private func light(_ tool: String, id: Any?) {
    guard let listed = VisibleTools.notice(forTool: tool), let bundleId = surface.bundleID
    else { return }
    // Asked only for a launching tool, so an ordinary call pays no AppKit call.
    let running =
      listed == .launching
      ? !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty
      : true
    guard let notice = VisibleTools.notice(forTool: tool, appRunning: running) else { return }

    DriveActivity.inform(bundleId, notice)

    guard let key = CallCapture.idKey(id) else { return }
    let schedule = visible.withLock { state -> Bool in
      state.flight.started(key, bundleId: bundleId, notice: notice, at: Date())
      guard !state.renewing else { return false }
      state.renewing = true
      return true
    }
    if schedule { renewLater() }
  }

  private func renewLater() {
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.renewEvery) {
      [weak self] in self?.renew()
    }
  }

  /// Push every held notice forward, or stop once nothing is held.
  private func renew() {
    let now = Date()
    let held = visible.withLock { state -> [(bundleId: String, notice: VisibleTools.Notice)]? in
      state.flight.prune(at: now)
      guard !state.flight.isEmpty else {
        state.renewing = false
        return nil
      }
      return state.flight.live(at: now)
    }
    guard let held else { return }
    for call in held { DriveActivity.inform(call.bundleId, call.notice) }
    renewLater()
  }
}
