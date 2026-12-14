import AppKit
import ApplicationServices
import Carbon.HIToolbox
import os

// Private HIServices, for windows on other Spaces: see `offSpaceWindows`.
@_silgen_name("_AXUIElementCreateWithRemoteToken")
nonisolated private func _AXUIElementCreateWithRemoteToken(_ token: CFData)
  -> Unmanaged<AXUIElement>?
@_silgen_name("_AXUIElementGetWindow")
nonisolated private func _AXUIElementGetWindow(
  _ element: AXUIElement, _ window: UnsafeMutablePointer<CGWindowID>
) -> AXError

/// The Accessibility layer for the `desktop` surface: read a window's element
/// tree, address a control, press it.
///
/// Knows nothing about MCP, exactly as `ScreenCapture` knows nothing about
/// `ScreenServer`. Everything here is measured in
/// [docs/desktop.md](../../../docs/desktop.md) rather than assumed, because this
/// repo closed this lane three times on numbers that were measuring something
/// else.
///
/// ## Why this is not osascript
///
/// Every Accessibility measurement this project took before 2026-09-05 went
/// through `osascript` + JXA + System Events — one APPLE EVENT per attribute.
/// That is where "33.6 ms a round trip" and "~14 s" came from. Natively the same
/// walks cost **1.24 ms a round trip**, and the Maps place card that priced at
/// ~14 s walks in **0.177 s**. The transport was the cost, not the API.
///
/// ## The three bounds, and why a node cap is not enough
///
/// Per-round-trip cost varies **206x between applications** on one machine:
/// Safari answers at 0.022 ms, Contacts at 4.537 ms. So node count does not
/// predict time — Contacts' 2401 nodes cost 65 s while Notes' 9770 cost 37 s.
/// Every walk therefore carries THREE bounds and reports which one stopped it:
/// depth, node count, and a wall-clock budget. The budget is the only one that
/// actually protects a caller.
///
/// ## Handles are the performance design
///
/// Resolving an element is what costs; reading an attribute off one already held
/// does not — 2000 `kAXRole` reads on a held element ran at 0.015 ms each. So a
/// walk hands back opaque handles into `HandleStore` and every follow-up press,
/// read or set is nearly free. A fork-per-call CLI cannot do this, which is half
/// the reason this surface is served in-process.
nonisolated enum AccessibilityDriver {

  // ─── errors: only two of them are worth a caller's attention ───────────────

  /// docs/desktop.md: a healthy 13,960-node walk produced 19,903
  /// `attributeUnsupported` and 12,893 `noValue`. Those are an element without
  /// that attribute and a leaf without children — structural absences that
  /// outnumber the nodes. Surfacing them as failures makes every working tree
  /// look broken, so they never reach this type.
  enum Failure: LocalizedError {
    case notTrusted
    case outOfScope(String)
    case appNotRunning(String)
    case noWindows(String)
    case staleHandle(String)
    case busy(String)
    /// A write that timed out. Kept apart from `busy` because its retry is not
    /// safe — see `failure(for:doing:wrote:)`.
    case unconfirmed(String)
    case refused(String)
    /// The process behind a handle is gone. Kept apart from `busy`, which is
    /// what a dead application's element answers with — see `quitFailure`.
    case appQuit(name: String, pid: pid_t, report: String?)

    var errorDescription: String? {
      switch self {
      case .notTrusted:
        return
          "Accessibility is not granted to Cupertino. System Settings › Privacy & Security › "
          + "Accessibility. If Cupertino is already listed and switched on, the grant is a stale "
          + "duplicate: run `tccutil reset Accessibility io.mgcrea.cupertino` and grant it once "
          + "from the running copy."
      case .outOfScope(let bundleId) where Scope.isCupertino(bundleId):
        return
          "'\(bundleId)' is Cupertino itself, which no surface drives — its Settings hold the "
          + "switches that bound this one."
      case .outOfScope(let bundleId):
        return
          "'\(bundleId)' is not one of the applications Cupertino brokers, and this surface is "
          + "scoped to those. Switch on \"Reach any application\" for Desktop in Cupertino to "
          + "address it."
      case .appNotRunning(let name):
        return "\(name) is not running."
      case .noWindows(let name):
        return "\(name) is running but has no window this surface can address."
      case .staleHandle(let handle):
        return
          "Element '\(handle)' no longer exists — the window changed since it was read. Take a "
          + "fresh ui_tree."
      case .busy(let what):
        return "\(what) did not answer in time. The app may be busy; retry."
      case .unconfirmed(let what):
        return
          "\(what) got no answer within 2 s, so it may already have happened: the application "
          + "holds the answer while the action runs, and an action that opens a modal alert runs "
          + "until the alert closes. Read the window before repeating it, because a repeat waits "
          + "behind the first and can do it twice."
      case .refused(let what):
        return what
      case .appQuit(let name, let pid, let report?):
        return
          "\(name) quit (pid \(pid)). Crash report: \(report). Its handles are gone; relaunch it "
          + "and take a fresh tree."
      case .appQuit(let name, let pid, nil):
        return
          "\(name) quit (pid \(pid)). No crash report from the last ten minutes yet: ReportCrash "
          + "writes one into ~/Library/Logs/DiagnosticReports a few seconds after a crash, and "
          + "none when the app quit on its own. Its handles are gone; relaunch it and take a "
          + "fresh tree."
      }
    }
  }

  /// The only two AX codes worth turning into an error. Everything else is
  /// either success or an absence the walker skips.
  ///
  /// `wrote` is for an action or an attribute set, whose timeout is not a
  /// read's. Measured 2026-11-01 on a scratch AppKit button whose action held
  /// the main thread for 4 s, as a runModal alert does: the press landed and
  /// still answered `kAXErrorCannotComplete` at 2.01 s, and a second press sent
  /// straight after waited behind the first and landed too. Telling the caller
  /// to retry was telling it to press twice.
  ///
  /// `handle` is the handle the call addressed, when it addressed one: a stale
  /// element is named by it. It used to be named by `what`, which read "Element
  /// 'Pressing 'e5'' no longer exists". It also tells a busy application from
  /// one that quit while the call was in flight, which answer the same code —
  /// see `quitFailure`; `resolveEntry` asks the same before the call.
  static func failure(
    for err: AXError, doing what: String, handle: String? = nil, wrote: Bool = false
  ) -> Failure? {
    switch err {
    case .success, .attributeUnsupported, .noValue, .actionUnsupported: return nil
    case .apiDisabled: return .notTrusted
    case .invalidUIElement: return gone(what, handle: handle)
    case .cannotComplete:
      if let handle, let quit = quitFailure(handle: handle) { return quit }
      return wrote ? .unconfirmed(what) : .busy(what)
    default: return .refused("\(what) failed (AXError \(err.rawValue)).")
    }
  }

  private static func gone(_ what: String, handle: String?) -> Failure {
    guard let handle else {
      return .refused("\(what) failed: what it addressed no longer exists.")
    }
    return .staleHandle(handle)
  }

  /// `quitFailure` for the process behind a handle, when the store still has it.
  private static func quitFailure(handle: String) -> Failure? {
    guard let entry = handles.get(handle) else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(entry.element, &pid) == .success else { return nil }
    return quitFailure(pid: pid, bundleId: entry.bundleId)
  }

  // ─── permission ────────────────────────────────────────────────────────────

  /// Cheap and local — a lookup, not an IPC. Never prompts: asking would attach
  /// the prompt to whatever is responsible for this process, and
  /// `Permissions.requestAccessibility()` is the one place allowed to do that.
  static func isTrusted() -> Bool { AXIsProcessTrusted() }

  // ─── handles ───────────────────────────────────────────────────────────────

  /// Opaque handles onto resolved elements.
  ///
  /// `@unchecked Sendable` for the same reason `InProcessRPC.ResultBox` is: the
  /// lock is the invariant, stated rather than shrugged at. `AXUIElement` is a
  /// CFType and safe to hold across threads; what is not safe is the dictionary.
  final class HandleStore: @unchecked Sendable {
    /// The element AND which application it came from.
    ///
    /// The bundle id is not bookkeeping: a handle minted while the scope gate
    /// was ON must not keep working after it is switched off, or the gate is a
    /// suggestion. Every read of a handle re-checks scope against this, so
    /// turning the switch off takes effect on the next call rather than at the
    /// next restart — the same guarantee `ServerHost` gives by re-reading
    /// `isEnabled` per request.
    /// Keyed by the number in the handle rather than by its spelling, so that
    /// age is an ordering rather than a lookup: eviction is "everything below
    /// this number", which a dictionary of strings cannot answer.
    private var elements: [Int: (element: AXUIElement, bundleId: String)] = [:]
    private var next = 0
    private let lock = NSLock()

    /// Bounded so a long session cannot grow without limit. Handles are cheap to
    /// re-mint — a stale one is an error a caller recovers from with a fresh
    /// tree, which is the same contract a WebDriver element id has.
    static let capacity = 20000

    /// Evicting the oldest half rather than everything, because the walk that
    /// trips the bound is minting handles INTO it: a full wipe would strand
    /// handles minted earlier in the very answer being composed, and the caller
    /// would be told to take a fresh tree for the tree it just took.
    /// apple_desktop_find_elements reaches the cap fastest, since it walks with
    /// detail `all`.
    func put(_ element: AXUIElement, bundleId: String) -> String {
      lock.lock()
      defer { lock.unlock() }
      next += 1
      elements[next] = (element, bundleId)
      if elements.count > Self.capacity {
        let floor = next - Self.capacity / 2
        elements = elements.filter { $0.key >= floor }
      }
      return "e\(next)"
    }

    func get(_ handle: String) -> (element: AXUIElement, bundleId: String)? {
      lock.lock()
      defer { lock.unlock() }
      guard handle.hasPrefix("e"), let number = Int(handle.dropFirst()) else { return nil }
      return elements[number]
    }
  }

  static let handles = HandleStore()

  /// Resolve a handle, refusing one whose application is now out of scope.
  /// Every verb that takes a handle goes through here rather than touching the
  /// store, so a new verb cannot forget the check.
  private static func resolve(_ handle: String, scope: Scope) throws -> AXUIElement {
    try resolveEntry(handle, scope: scope).element
  }

  /// The same check, keeping the bundle id. `focus` needs it to ask the
  /// APPLICATION which element holds the keyboard, which is the only honest
  /// answer available — see the note there.
  private static func resolveEntry(
    _ handle: String, scope: Scope
  ) throws -> (element: AXUIElement, bundleId: String) {
    guard let entry = handles.get(handle) else { throw Failure.staleHandle(handle) }
    guard inScope(entry.bundleId, scope: scope) else {
      throw Failure.outOfScope(entry.bundleId)
    }
    var pid: pid_t = 0
    if AXUIElementGetPid(entry.element, &pid) == .success,
      let gone = quitFailure(pid: pid, bundleId: entry.bundleId)
    {
      throw gone
    }
    return entry
  }

  // ─── an application that quit ──────────────────────────────────────────────

  /// `.appQuit` when `pid` is no longer running, else nil.
  ///
  /// Measured 2026-10-30 on a SIGKILLed SwiftUI app: every read, press and
  /// write on an element it had answered before came back
  /// `kAXErrorCannotComplete` at once, which `failure(for:)` maps to `busy`. An
  /// agent testing Drakar was told "did not answer in time. The app may be
  /// busy; retry" while Drakar had crashed, and found out with `pgrep`. The
  /// element still answers `AXUIElementGetPid`, so asking the kernel is two
  /// system calls, cheap enough to run before every verb that takes a handle.
  ///
  /// `EPERM` is a live process this one may not signal, so only `ESRCH` counts.
  static func quitFailure(pid: pid_t, bundleId: String) -> Failure? {
    guard pid > 0, kill(pid, 0) != 0, errno == ESRCH else { return nil }
    let executable = executableName(of: bundleId)
    return .appQuit(
      name: executable, pid: pid,
      report: recentCrashReport(executable: executable, in: crashReports))
  }

  /// The executable's name, which is what a crash report is filed under. Read
  /// from the bundle because the process is gone; the last component of the
  /// bundle id when LaunchServices does not know it.
  static func executableName(of bundleId: String) -> String {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
      .flatMap { Bundle(url: $0)?.executableURL?.lastPathComponent }
      ?? bundleId.split(separator: ".").last.map(String.init) ?? bundleId
  }

  static let crashReports = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Logs/DiagnosticReports")

  /// The newest `<executable>-<date>.ips` (or `.crash`) in `folder` modified in
  /// the last `within` seconds, or nil.
  ///
  /// The date has to follow the dash, so `Drakar` does not pick up a
  /// `Drakar-Helper` report. Ten minutes because a report is about the crash an
  /// agent just ran into, and an older one is somebody else's.
  static func recentCrashReport(
    executable: String, in folder: URL, within: TimeInterval = 600, now: Date = Date()
  ) -> String? {
    let prefix = executable + "-"
    let files =
      (try? FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    return
      files
      .filter { url in
        let name = url.lastPathComponent
        return ["ips", "crash"].contains(url.pathExtension) && name.hasPrefix(prefix)
          && name.dropFirst(prefix.count).first?.isNumber == true
      }
      .compactMap { url -> (path: String, modified: Date)? in
        guard
          let modified = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate,
          now.timeIntervalSince(modified) <= within
        else { return nil }
        return (url.path, modified)
      }
      .max { $0.modified < $1.modified }?.path
  }

  /// The application a handle belongs to, with the same scope check.
  ///
  /// For `type` and `key`, which post into the SESSION rather than at an
  /// element: the handle is not what receives the event, it names which
  /// application has to be frontmost when the event arrives. Taken from the
  /// store rather than from the caller for the reason `hover` gives — the store
  /// knows where the handle came from, and a caller can be wrong.
  static func owner(of handle: String, scope: Scope) throws -> String {
    try resolveEntry(handle, scope: scope).bundleId
  }

  /// The same, with the process the element belongs to: a handle reaches the
  /// copy it was read from, never another copy of the application.
  static func ownerProcess(of handle: String, scope: Scope) throws -> (
    bundleId: String, pid: pid_t?
  ) {
    let entry = try resolveEntry(handle, scope: scope)
    return (entry.bundleId, process(of: entry.element))
  }

  /// The process an element belongs to, or nil when it cannot say. A store
  /// read, with no round trip to the application.
  static func process(of element: AXUIElement) -> pid_t? {
    var pid: pid_t = 0
    return AXUIElementGetPid(element, &pid) == .success && pid > 0 ? pid : nil
  }

  /// The process a handle's element belongs to, without the scope check: for
  /// an argument check that decides only which lane a verb will take.
  static func process(ofHandle handle: String) -> pid_t? {
    handles.get(handle).flatMap { process(of: $0.element) }
  }

  // ─── raw reads ─────────────────────────────────────────────────────────────

  /// A hung app must not hang a tool call. Measured as available; without it
  /// there is no upper bound on a read and a caller cannot tell a slow app from
  /// a dead one. Two seconds is well past the slowest thing measured (Contacts
  /// at 4.5 ms a round trip) and far short of a client timeout.
  private static let messagingTimeout: Float = 2.0

  /// Internal rather than private for `AXComposerWindow`, which reads Mail through
  /// the same bound.
  static func element(for pid: pid_t) -> AXUIElement {
    let el = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(el, messagingTimeout)
    return el
  }

  private static func copy(_ el: AXUIElement, _ key: String) -> AnyObject? {
    var value: AnyObject?
    guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else { return nil }
    return value
  }

  /// Several attributes in one round trip, through
  /// `AXUIElementCopyMultipleAttributeValues`: always one entry per key, in
  /// order, nil wherever `copy` would have answered nil.
  ///
  /// The batch answers an attribute it could not read with an `AXValue` of
  /// type `.axError` in its slot rather than failing the call, so each slot is
  /// unboxed: a missing or unsupported attribute is nil, as a single read
  /// would be, and only `.notImplemented` / `.cannotComplete` — the two a
  /// single read might still answer — are asked again alone. A call that fails
  /// as a whole (an application that does not implement the batch, a short or
  /// malformed answer) falls back to one read per key, except for a dead
  /// element, which every single read would also find dead.
  private static func values(_ el: AXUIElement, _ keys: [String]) -> [AnyObject?] {
    guard keys.count > 1 else { return keys.map { copy(el, $0) } }
    var raw: CFArray?
    let err = AXUIElementCopyMultipleAttributeValues(el, keys as CFArray, [], &raw)
    if err == .invalidUIElement { return keys.map { _ in nil } }
    guard err == .success, let answered = raw as? [AnyObject], answered.count == keys.count
    else { return keys.map { copy(el, $0) } }
    return zip(keys, answered).map { key, value -> AnyObject? in
      if value is NSNull { return nil }
      guard CFGetTypeID(value) == AXValueGetTypeID() else { return value }
      let boxed = value as! AXValue
      guard AXValueGetType(boxed) == .axError else { return value }
      var slotError = AXError.success
      guard AXValueGetValue(boxed, .axError, &slotError) else { return nil }
      switch slotError {
      case .notImplemented, .cannotComplete: return copy(el, key)
      default: return nil
      }
    }
  }

  /// A string attribute as the tree reports it: trimmed, and nil when empty.
  private static func text(_ raw: AnyObject?) -> String? {
    guard let text = raw as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func string(_ el: AXUIElement, _ key: String) -> String? {
    text(copy(el, key))
  }

  private static func children(_ el: AXUIElement) -> [AXUIElement] {
    (copy(el, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
  }

  // ─── orphans: children the parent will not name ────────────────────────────

  /// The Simulator's tab bar, measured 2026-09-07 (docs/simulator.md): an
  /// `AXGroup` whose `AXChildren`, `AXVisibleChildren`, `AXContents`, `AXTabs`,
  /// `AXSelectedChildren` and `AXChildrenInNavigationOrder` all answer 0 — and
  /// whose frame, hit-tested, returns four `AXRadioButton`s that each name that
  /// very group as their `AXParent`, and that take `AXPress`. The edge is
  /// one-way: the children know their parent, the parent does not list them.
  /// A walk that descends only `AXChildren` stops there and reports the walk
  /// complete, which is worse than a truncated one because nothing says so.
  ///
  /// So when a container's children link is empty, its frame is swept with
  /// `AXUIElementCopyElementAtPosition` and every distinct hit whose ancestor
  /// chain leads back to the container is walked as one of its children. The
  /// hit is the DEEPEST element at the point, so the chain is climbed to the
  /// element directly under the container, and that is what is kept — the tree
  /// stays a tree.
  ///
  /// Cost, measured across seven Mac apps and the Simulator: one hit-test is
  /// 0.3–3 ms, and a whole tree holds between zero and five childless
  /// containers that pass the gate below. Probe points inside a child already
  /// found are skipped, so the tab bar's four tabs cost about ten round trips
  /// rather than the grid's full count. That is why this runs on every walk
  /// rather than behind a switch: the price is a few milliseconds where it does
  /// nothing, and where it does something there was no answer before.
  ///
  /// What it does not recover: children of a container that is scrolled or
  /// covered — a hit-test sees what is on screen. That is the same limit a
  /// finger has, and `recovered` in the answer says how many came this way.
  private static let sweepRoles: Set<String> = [
    "AXGroup", "AXToolbar", "AXTabGroup", "AXRadioGroup", "AXList", "AXScrollArea",
    "AXSplitGroup", "AXLayoutArea", "AXGenericElement",
  ]
  /// Coarser than the smallest control that matters (a tab item is 95x54) and
  /// fine enough that nothing a finger can hit falls between two probes.
  private static let sweepStep = 24.0
  private static let sweepMaxProbes = 48

  /// Whether an element with no `AXChildren` is worth sweeping: a container by
  /// role, drawn at a size a child could hide in, and not itself a control — a
  /// childless button is a leaf, and there are hundreds per window.
  private static func sweepWorthy(role: String, rect: [Double]?, pressable: Bool) -> Bool {
    guard sweepRoles.contains(role), !pressable, let rect else { return false }
    return rect[2] >= sweepStep && rect[3] >= sweepStep
  }

  /// `AXUIElement` compares by identity through `CFEqual`, not by Swift `==`;
  /// this is the wrapper that lets a `Set` do the de-duplication.
  private struct ElementKey: Hashable {
    let element: AXUIElement
    static func == (a: ElementKey, b: ElementKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }
  }

  /// The hit-test sweep. Returns the recovered children in reading order
  /// (top-to-bottom, then left-to-right, by their own frames rather than by
  /// which probe found them), each one a direct child of `el` by its own
  /// `AXParent` chain. `deadline` is the walk's wall-clock bound; a sweep that
  /// would cross it stops and returns what it has.
  private static func orphans(of el: AXUIElement, rect: [Double], deadline: Date)
    -> [AXUIElement]
  {
    var pid: pid_t = 0
    guard AXUIElementGetPid(el, &pid) == .success else { return [] }
    // Scoped to the application rather than system-wide, so a window of another
    // app lying over this one cannot answer for it.
    let app = element(for: pid)

    let columns = max(1, min(Int(rect[2] / sweepStep), sweepMaxProbes))
    let rows = max(1, min(Int(rect[3] / sweepStep), sweepMaxProbes / columns))
    var found: [(element: AXUIElement, origin: CGPoint)] = []
    var seen = Set<ElementKey>()
    var covered: [CGRect] = []
    func ordered() -> [AXUIElement] {
      found.sorted {
        $0.origin.y != $1.origin.y ? $0.origin.y < $1.origin.y : $0.origin.x < $1.origin.x
      }.map(\.element)
    }

    for row in 0..<rows {
      let y = rect[1] + rect[3] * (Double(row) + 0.5) / Double(rows)
      for column in 0..<columns {
        if Date() > deadline { return ordered() }
        let x = rect[0] + rect[2] * (Double(column) + 0.5) / Double(columns)
        let point = CGPoint(x: x, y: y)
        if covered.contains(where: { $0.contains(point) }) { continue }

        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(x), Float(y), &hit) == .success,
          let deepest = hit, !CFEqual(deepest, el)
        else { continue }

        // Climb to the element directly under `el`. A chain that never reaches
        // `el` is something else drawn at that point — a sibling, a sheet —
        // and is not a child, however well it overlaps.
        var child = deepest
        var reached = false
        for _ in 0..<12 {
          guard let parent = copy(child, kAXParentAttribute as String) else { break }
          let parentElement = parent as! AXUIElement
          if CFEqual(parentElement, el) {
            reached = true
            break
          }
          child = parentElement
        }
        guard reached else { continue }

        let key = ElementKey(element: child)
        var origin = point
        if let childRect = frame(child) {
          origin = CGPoint(x: childRect[0], y: childRect[1])
          covered.append(
            CGRect(x: childRect[0], y: childRect[1], width: childRect[2], height: childRect[3]))
        }
        if seen.insert(key).inserted { found.append((child, origin)) }
      }
    }
    return ordered()
  }

  private static func actions(_ el: AXUIElement) -> [String] {
    var names: CFArray?
    guard AXUIElementCopyActionNames(el, &names) == .success else { return [] }
    return (names as? [String]) ?? []
  }

  /// AX reports position and size as `AXValue` boxes, and both use the SAME
  /// top-left global origin `CGEvent` posts into. That is worth stating: the
  /// AppKit habit is a bottom-left origin, and flipping these — as code ported
  /// from `NSScreen` arithmetic does — puts every synthetic click on the wrong
  /// half of the screen while every number still looks plausible.
  private static func frame(_ el: AXUIElement) -> [Double]? {
    let read = values(el, [kAXPositionAttribute as String, kAXSizeAttribute as String])
    return frame(position: read[0], size: read[1])
  }

  /// The frame from an `AXPosition` and an `AXSize` already read, by `frame(_:)`
  /// or as part of a larger batch. Anything other than the two boxes is nil.
  private static func frame(position: AnyObject?, size: AnyObject?) -> [Double]? {
    guard let position, let size,
      CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
      AXValueGetValue(size as! AXValue, .cgSize, &extent)
    else { return nil }
    return frame(point: point, size: extent)
  }

  /// nil for a frame with a NaN or infinite component, the same as an
  /// unreadable one. DeviceHub publishes NaN frames (docs/simulator.md), and
  /// one reaching `JSONSerialization` raises an Objective-C exception that
  /// `try?` does not catch: it ends the app, every surface's connection with it.
  static func frame(point: CGPoint, size: CGSize) -> [Double]? {
    let rect: [Double] = [point.x, point.y, size.width, size.height]
    return rect.allSatisfy(\.isFinite) ? rect : nil
  }

  // ─── discovery, which needs no grant ───────────────────────────────────────

  struct RunningApp {
    let name: String
    let bundleId: String
    let pid: pid_t
    let active: Bool
    /// Where its bundle lives: what tells two copies of one app apart, the
    /// Debug build in a worktree from the one in the main checkout.
    let path: String?
  }

  /// `NSWorkspace.runningApplications` is not TCC-gated — it reads the launch
  /// services list. So this answers even with no Accessibility grant at all,
  /// which is what lets the surface say "here is what is running, and here is
  /// why I cannot read it" instead of failing blank.
  /// The brokered set, when the scope gate is off.
  ///
  /// Read from `Surface.all` rather than restated, for the reason
  /// docs/distribution.md gives about every other closed table: "a caller names
  /// a surface, never a path". `desktop` itself has no bundleId — it is a
  /// capability — so it cannot address itself, which is correct.
  static let brokeredBundleIds: Set<String> = Set(Surface.all.compactMap(\.bundleID))

  /// How far a caller may reach.
  ///
  /// A value rather than the `anyApp` boolean this started as, because a third
  /// reach appeared that is neither of the two the gate expresses. The internal
  /// channel (`ServerHost`, `for=<surface>`) lends this driver to a node surface
  /// that needs Accessibility for its own app — Mail's composer — and what that
  /// caller may touch is ONE bundle id, narrower than either user-facing
  /// setting and unaffected by them. A boolean could only have widened.
  ///
  /// Kept as a closed enum rather than a set with a `nil` meaning "all", so the
  /// widest reach has to be written down at the call site. `.any` is greppable;
  /// an empty optional is not.
  enum Scope: Hashable {
    /// The applications Cupertino brokers. What the surface reaches with its
    /// scope gate off.
    case brokered
    /// Every running application. What `allowAnyApp` widens to.
    case any
    /// Exactly these, and nothing else. Never widened by a gate.
    case only(Set<String>)

    /// Never Cupertino itself, whatever the reach.
    ///
    /// `.any` used to mean literally any, which included the app holding the
    /// gates: an agent given "Reach any application" could open Cupertino's own
    /// Settings and switch on the writes it had been refused. Here rather than in
    /// a verb so it holds for every verb, a handle minted before this existed
    /// included. Both identities, and the debug one, so a dev build cannot drive
    /// the installed copy either.
    static func isCupertino(_ bundleId: String) -> Bool {
      bundleId == Bundle.main.bundleIdentifier || bundleId == "io.mgcrea.cupertino"
        || bundleId.hasPrefix("io.mgcrea.cupertino.")
    }

    func admits(_ bundleId: String) -> Bool {
      if Scope.isCupertino(bundleId) { return false }
      switch self {
      case .brokered: return AccessibilityDriver.brokeredBundleIds.contains(bundleId)
      case .any: return true
      case .only(let ids): return ids.contains(bundleId)
      }
    }

    /// The phrase a refusal and the guide both use, so they cannot drift.
    var described: String {
      switch self {
      case .brokered:
        return
          "the \(AccessibilityDriver.brokeredBundleIds.count) applications Cupertino brokers"
      case .any: return "any running application"
      case .only(let ids): return ids.sorted().joined(separator: ", ")
      }
    }
  }

  static func inScope(_ bundleId: String, scope: Scope) -> Bool { scope.admits(bundleId) }

  static func runningApps(scope: Scope) -> [RunningApp] {
    NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular }
      .filter { scope.admits($0.bundleIdentifier ?? "") }
      .compactMap { app in
        guard let bundleId = app.bundleIdentifier else { return nil }
        return RunningApp(
          name: app.localizedName ?? bundleId, bundleId: bundleId,
          pid: pid(of: app), active: app.isActive, path: app.bundleURL?.path)
      }
      .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  /// The pid to address an application by, which `processIdentifier` does not
  /// always give.
  ///
  /// Measured on macOS 27 with Xcode 27.0 (27A266a): DeviceHub, which now hosts
  /// the simulator's window, comes back from `NSWorkspace` — and from
  /// `NSRunningApplication(processIdentifier:)` given its real pid — with a
  /// `processIdentifier` of -1, on a fresh launch too, while LaunchServices
  /// (`lsappinfo`) and the window server have the real one. Every AX call on -1
  /// answers `kAXErrorInvalidUIElement`, which reads exactly like an app with no
  /// accessibility at all. The executable path is still right, so the process
  /// running it is looked up instead.
  static func pid(of app: NSRunningApplication) -> pid_t {
    if app.processIdentifier > 0 { return app.processIdentifier }
    guard let executable = app.executableURL?.resolvingSymlinksInPath().path else {
      return app.processIdentifier
    }
    return pids(runningExecutable: executable).first ?? app.processIdentifier
  }

  static func pids(runningExecutable executable: String) -> [pid_t] {
    let count = proc_listallpids(nil, 0)
    guard count > 0 else { return [] }
    // Doubled: processes started between the two calls must not be cut off.
    var all = [pid_t](repeating: 0, count: Int(count) * 2)
    let listed = proc_listallpids(&all, Int32(all.count * MemoryLayout<pid_t>.size))
    guard listed > 0 else { return [] }
    var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    return all.prefix(Int(listed)).filter { candidate in
      candidate > 0 && proc_pidpath(candidate, &path, UInt32(path.count)) > 0
        && String(cString: path) == executable
    }
  }

  /// The running copy of `bundleId` a verb reaches: the process `pid` when the
  /// caller named one, else the only copy.
  ///
  /// **Several copies and no pid is a refusal, never a guess.** A worktree's
  /// Debug build runs beside the one from the main checkout under one bundle
  /// id, and this used to take the first of them: a check by eye of the one
  /// read, pressed or typed into the other. The refusal lists each copy, so
  /// the caller can pass `pid`. With one copy, nothing changes.
  ///
  /// Asked of Launch Services rather than of `NSWorkspace.runningApplications`,
  /// which the main run loop keeps current: a process without one, or a thread
  /// asking just after a launch, missed a copy started a moment earlier.
  static func app(forBundleId bundleId: String, pid: pid_t? = nil) throws
    -> NSRunningApplication
  {
    if let pid {
      guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
        app.bundleIdentifier == bundleId
      else {
        throw Failure.refused(
          "No copy of \(bundleId) is running as pid \(pid), so nothing was done. "
            + "apple_desktop_list_apps lists each copy with its pid.")
      }
      return app
    }
    let running = copies(of: bundleId)
    guard let only = running.first else { throw Failure.appNotRunning(bundleId) }
    guard running.count == 1 else { throw severalCopies(bundleId, running) }
    return only
  }

  /// The application running as `pid`, or nil when none does.
  static func runningProcess(_ pid: pid_t) -> (bundleId: String?, name: String)? {
    guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else {
      return nil
    }
    return (app.bundleIdentifier, app.localizedName ?? "pid \(pid)")
  }

  /// Every running copy of `bundleId`, one per process.
  static func copies(of bundleId: String) -> [NSRunningApplication] {
    var seen = Set<pid_t>()
    return NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
      .filter { !$0.isTerminated && seen.insert(pid(of: $0)).inserted }
  }

  /// One copy of an application, as the refusal below names it.
  struct Copy {
    let pid: pid_t
    let path: String?
    /// This Cupertino launched it with a driving channel.
    let channel: Bool
  }

  /// The refusal for a verb named by a bundle id alone while several copies run.
  static func severalCopies(_ bundleId: String, _ running: [NSRunningApplication]) -> Failure {
    severalCopies(
      bundleId,
      running.map {
        Copy(
          pid: pid(of: $0), path: $0.bundleURL?.path,
          channel: AppChannel.launchedWithChannel($0))
      })
  }

  static func severalCopies(_ bundleId: String, _ copies: [Copy]) -> Failure {
    let listed = copies.map { copy in
      "pid \(copy.pid) at \(copy.path ?? "an unknown path")"
        + (copy.channel ? ", launched here with a driving channel" : "")
    }
    return .refused(
      "\(copies.count) copies of \(bundleId) are running, and a bundle identifier alone does not "
        + "say which one is meant, so nothing was done. Pass 'pid' to name one: "
        + listed.joined(separator: "; ") + ".")
  }

  // ─── windows ───────────────────────────────────────────────────────────────

  struct WindowRef {
    let handle: String
    let index: Int
    let title: String?
    let role: String
    let rect: [Double]?
    let main: Bool
  }

  /// EVERY window, never `windows[0]`.
  ///
  /// docs/maps.md: a place card's overflow control opens a POPOVER, and AppKit
  /// models a popover as its own `AXWindow`. A spike that walked `windows[0]`
  /// reported a confident zero pressable controls where there were 236.
  ///
  /// **And no filter, deliberately.** docs/screen.md had to derive one —
  /// `windowLayer == 0`, at least 100x100, `isOnScreen || title != nil` —
  /// because "a raw enumeration is not a target list": `CGWindowListCopyWindowInfo`
  /// hands back shadows, toolbars and helper layers, and Mail enumerated 16
  /// windows while having 3. Carrying that filter over here looked obviously
  /// right and is not: `kAXWindowsAttribute` is already curated by the
  /// application. Measured across six surface apps, the AX count and the
  /// FILTERED CGWindowList count agree on every one. A filter here would only be
  /// able to drop real windows.
  ///
  /// **`kAXWindows` alone is not the window list.** Finder answers it with an
  /// EMPTY array — `.success`, `__NSArray0`, not an error — while a standard
  /// window is open and on screen, and hands the same window back through
  /// `kAXFocusedWindow`, `kAXMainWindow` and `kAXChildren`. Read on 2026-09-14
  /// against Finder pid 1458: `AXWindows` 0, `AXChildren` AXWindow
  /// "mac-share-test" + AXMenuBar + AXScrollArea (the desktop), CGWindowList one
  /// layer-0 3008x831 window. The six apps the paragraph above measured did not
  /// include it, so every desktop call against Finder — `list_windows`,
  /// `ui_tree`, `find_elements`, all of which funnel through here — failed with
  /// `noWindows` whatever was open.
  ///
  /// So the list is the UNION of `kAXWindows` and the app element's children
  /// whose role is `AXWindow`, deduped by element. The children are where the
  /// filter ban above gets its one exception, and it is a role check rather than
  /// a geometry one: Finder's other two children are a menu bar and the desktop
  /// scroll area, neither of which is a window. `kAXWindows` still leads, so an
  /// app that answers it properly keeps the order and the indices it had.
  static func windows(bundleId: String, pid: pid_t? = nil, scope: Scope) throws -> [WindowRef] {
    try windowElements(bundleId: bundleId, pid: pid, scope: scope).enumerated().map {
      index, window in
      WindowRef(
        handle: handles.put(window, bundleId: bundleId),
        index: index,
        title: string(window, kAXTitleAttribute as String),
        role: string(window, kAXRoleAttribute as String) ?? "AXWindow",
        rect: frame(window),
        main: (copy(window, kAXMainAttribute as String) as? Bool) ?? false)
    }
  }

  /// The elements behind `windows`, minting no handles: for a caller that keeps
  /// its own, as `AXComposerWindow` does. Read through an application element
  /// carrying `messagingTimeout`, so a hung application answers `busy` rather
  /// than holding the connection thread.
  static func windowElements(bundleId: String, pid: pid_t? = nil, scope: Scope) throws
    -> [AXUIElement]
  {
    try windowSnapshot(bundleId: bundleId, pid: pid, scope: scope).windows
  }

  private static func windowSnapshot(bundleId: String, pid: pid_t?, scope: Scope) throws
    -> (pid: pid_t, app: AXUIElement, windows: [AXUIElement])
  {
    guard isTrusted() else { throw Failure.notTrusted }
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    let running = try app(forBundleId: bundleId, pid: pid)
    let target = Self.pid(of: running)
    let appElement = element(for: target)

    var raw: AnyObject?
    let err = AXUIElementCopyAttributeValue(
      appElement, kAXWindowsAttribute as CFString, &raw)
    if let problem = failure(for: err, doing: "Reading \(bundleId) windows") { throw problem }

    var list = (raw as? [AXUIElement]) ?? []
    for child in (copy(appElement, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
    where string(child, kAXRoleAttribute as String) == (kAXWindowRole as String) {
      // CFEqual, not `===`: two AXUIElements for one window are distinct objects
      // that compare equal, so identity would double-count every app that
      // answers both attributes.
      if !list.contains(where: { CFEqual($0, child) }) { list.append(child) }
    }

    guard !list.isEmpty else {
      throw Failure.noWindows(running.localizedName ?? bundleId)
    }
    return (target, appElement, list)
  }

  // ─── windows on other Spaces ───────────────────────────────────────────────

  /// The window server's number for a window element; nil when it has none.
  /// For Mail this is also its scripting window `id` (MEASURED 2026-11-02).
  static func windowNumber(of window: AXUIElement) -> CGWindowID? {
    var number: CGWindowID = 0
    return _AXUIElementGetWindow(window, &number) == .success && number != 0 ? number : nil
  }

  /// The app's real windows by the window server's count, every Space: its
  /// layer-0 windows of at least 100 points each way. MEASURED 2026-11-02 on
  /// Mail: of 15 layer-0 windows, that leaves the viewer, two composers and
  /// one hidden panel; the rest are 30- to 88-point strips and icons.
  static func windowCandidates(_ info: [[String: Any]], pid: pid_t) -> Set<CGWindowID> {
    Set(
      info.compactMap { window -> CGWindowID? in
        guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
          (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
          let bounds = window[kCGWindowBounds as String] as? [String: Any],
          ((bounds["Width"] as? NSNumber)?.doubleValue ?? 0) >= 100,
          ((bounds["Height"] as? NSNumber)?.doubleValue ?? 0) >= 100,
          let number = (window[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        else { return nil }
        return number
      })
  }

  /// What one element number turned out to be.
  enum ElementProbe: Equatable {
    case none
    case element
    case window(CGWindowID)
  }

  /// Walk element numbers from 0 for the windows `wanted`, keeping each one's
  /// element number. Ends when all are found; when `deadRun` numbers in a row
  /// answered nothing, which is past the last element the app has (`complete`,
  /// so what was not found is no window); or when `budget` runs out, which is
  /// not complete. MEASURED on Mail: 140 live elements below 4099, the longest
  /// dead run between them 2487, so a run of 8000 is well past the end, and
  /// costs about 120 ms there.
  static func scanElements(
    for wanted: Set<CGWindowID>, deadRun: UInt64 = 8_000, budget: TimeInterval,
    probe: (UInt64) -> ElementProbe
  ) -> (found: [CGWindowID: UInt64], complete: Bool) {
    var remaining = wanted
    var found: [CGWindowID: UInt64] = [:]
    var dead: UInt64 = 0
    var number: UInt64 = 0
    let deadline = Date().addingTimeInterval(budget)
    while !remaining.isEmpty {
      if number % 256 == 0, Date() >= deadline { return (found, false) }
      switch probe(number) {
      case .none:
        dead += 1
        if dead >= deadRun { return (found, true) }
      case .element:
        dead = 0
      case .window(let window):
        dead = 0
        if remaining.remove(window) != nil { found[window] = number }
      }
      number += 1
    }
    return (found, true)
  }

  /// Per process: the element number of each window found, and the windows a
  /// complete walk showed are none (Mail's hidden panel), so a listing walks
  /// again only for a window it has not met. Keyed by pid: a relaunched app
  /// starts over. `nonisolated(unsafe)` is vouched for by `offSpaceLock`.
  private nonisolated(unsafe) static var offSpaceMemory:
    (pid: pid_t, elements: [CGWindowID: UInt64], none: Set<CGWindowID>) = (0, [:], [])
  private static let offSpaceLock = NSLock()

  /// Windows that `windowElements` cannot list, found by their numbers.
  ///
  /// **`kAXWindows` and `AXChildren` list only the windows on the active
  /// Space.** With Mail full screen, or a composer on another desktop, both
  /// answer nothing for it, so every verb here read Mail as having no window
  /// while it had three (scripts/spike-mail-other-space.swift, and the report
  /// that found it: a customer whose drafts never opened, 2026-11-02).
  ///
  /// An element can still be made for any of the app's elements from its pid
  /// and element number (`_AXUIElementCreateWithRemoteToken`, private, the
  /// lookup window switchers use), and one whose role is `AXWindow` is a full
  /// element: its tree reads, and its body takes text-marker selections, with
  /// the app in the background and its Space not shown. Element numbers are
  /// not window numbers, so they are walked (`scanElements`), about 30 ms per
  /// thousand; a window met once is remembered. A number not found is simply
  /// not returned.
  static func offSpaceWindows(
    bundleId: String, scope: Scope, numbers: Set<CGWindowID>, budget: TimeInterval = 1.5
  ) throws -> [AXUIElement] {
    guard isTrusted() else { throw Failure.notTrusted }
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    guard !numbers.isEmpty else { return [] }
    let owner = pid(of: try app(forBundleId: bundleId))

    // pid, 0, "coco", then the element number: the layout AltTab uses.
    var token = Data(count: 20)
    token.replaceSubrange(0..<4, with: withUnsafeBytes(of: owner) { Data($0) })
    token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f_636f)) { Data($0) })
    let element = { (number: UInt64) -> AXUIElement? in
      token.replaceSubrange(12..<20, with: withUnsafeBytes(of: number) { Data($0) })
      return _AXUIElementCreateWithRemoteToken(token as CFData)?.takeRetainedValue()
    }

    offSpaceLock.lock()
    if offSpaceMemory.pid != owner { offSpaceMemory = (owner, [:], []) }
    let memory = offSpaceMemory
    offSpaceLock.unlock()

    // Remembered elements first, each checked to be that window still.
    var found: [AXUIElement] = []
    var wanted = numbers.subtracting(memory.none)
    for (window, number) in memory.elements where wanted.contains(window) {
      guard let candidate = element(number), windowNumber(of: candidate) == window else { continue }
      found.append(candidate)
      wanted.remove(window)
    }
    guard !wanted.isEmpty else { return found }

    let scan = scanElements(for: wanted, budget: budget) { number in
      guard let candidate = element(number),
        let role = string(candidate, kAXRoleAttribute as String)
      else { return .none }
      guard role == (kAXWindowRole as String), let window = windowNumber(of: candidate) else {
        return .element
      }
      return .window(window)
    }
    for number in scan.found.values {
      if let candidate = element(number) { found.append(candidate) }
    }
    offSpaceLock.lock()
    if offSpaceMemory.pid == owner {
      offSpaceMemory.elements.merge(scan.found) { _, new in new }
      if scan.complete { offSpaceMemory.none.formUnion(wanted.subtracting(scan.found.keys)) }
    }
    offSpaceLock.unlock()
    return found
  }

  /// Every window of the app the window server counts that `listed` does not
  /// hold: what `windowElements` misses on other Spaces.
  static func offSpaceWindows(bundleId: String, scope: Scope, besides listed: [AXUIElement])
    throws -> [AXUIElement]
  {
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    let owner = pid(of: try app(forBundleId: bundleId))
    let info =
      (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]]) ?? []
    let missing = windowCandidates(info, pid: owner).subtracting(
      listed.compactMap(windowNumber(of:)))
    return try offSpaceWindows(bundleId: bundleId, scope: scope, numbers: missing)
  }

  // ─── the tree ──────────────────────────────────────────────────────────────

  /// What a caller can ask to see. Ported from the reasoning in
  /// `mcp-ios-core/src/ui-tree.ts`: a raw hierarchy is not merely expensive, it
  /// makes the model walk a tree to find a clickable point, which is a join it
  /// can silently get wrong.
  enum Detail: String {
    /// Anything a press can land on. The default.
    case interactive
    /// Anything carrying an identifier, title or description — the readable
    /// surface of the window, for "what does this say".
    case labelled
    case all
  }

  /// A tree belongs to one synchronous request. Only published elements
  /// consume store entries, even if the walk exceeds the store's capacity.
  /// Copies of the same element share the handle.
  final class TreeHandle {
    private let issue: () -> String
    init(_ issue: @escaping () -> String) { self.issue = issue }
    private(set) lazy var value = issue()
  }

  struct Element {
    let reference: TreeHandle
    var handle: String { reference.value }
    let role: String
    let subrole: String?
    let identifier: String?
    let name: String?
    let value: String?
    let rect: [Double]?
    /// The point to click, precomputed. Without it every caller re-derives
    /// `x + width / 2` and the one that gets it wrong clicks a neighbour with
    /// nothing looking wrong.
    let point: [Double]?
    let pressable: Bool
    let depth: Int
    /// Reached by hit-testing a container that did not list it — see
    /// `orphans(of:)`. Emitted as `via: "hit-test"` only when true, the way
    /// `pressable` is, so a tree that told the truth looks as it always did.
    var recovered = false
    /// Carries `AXShowMenu`, so `show_menu` opens its context menu. Emitted
    /// only when true, as `pressable` is.
    var showsMenu = false
    /// A row whose `AXSelected` is settable, so `select` can choose it. Emitted
    /// only when true, as `pressable` is.
    var selectable = false

    var json: [String: Any] {
      var out: [String: Any] = ["handle": handle, "role": role, "depth": depth]
      if let subrole { out["subrole"] = subrole }
      if let identifier { out["id"] = identifier }
      if let name { out["name"] = name }
      if let value { out["value"] = value }
      if let rect { out["rect"] = rect }
      if let point { out["point"] = point }
      if pressable { out["pressable"] = true }
      if showsMenu { out["showsMenu"] = true }
      if selectable { out["selectable"] = true }
      if recovered { out["via"] = "hit-test" }
      return out
    }
  }

  /// Which bound stopped the walk, named rather than implied. A truncated answer
  /// that does not say so is worse than a slow one.
  struct Tree {
    let elements: [Element]
    let visited: Int
    let seconds: Double
    let stoppedBy: String?
    /// How many nodes arrived by hit-testing a container whose children link
    /// was empty — see `orphans(of:)`. Zero on a tree that told the truth.
    let recovered: Int
    /// How many open menus the walk started from — see `openMenus`. Their
    /// items come first in `elements`, ahead of every window.
    var menus = 0
  }

  struct Bounds {
    var depth = 12
    var nodes = 4000
    /// The bound that actually protects a caller — see the 206x spread in
    /// docs/desktop.md. Node count does not predict time.
    var seconds = 5.0
  }

  /// What a search tests a node against, before the node earns a handle.
  ///
  /// A search visits everything and returns almost nothing, so minting a handle
  /// per visited node spends the store's whole capacity on elements the caller
  /// will never be given. This is the same four fields the search filters on,
  /// and the subrole the simulator surface finds a device screen by.
  struct Candidate {
    let role: String
    let identifier: String?
    let name: String?
    let pressable: Bool
    /// `AXValue`, read only for a walk asked to (`readValue`): one more round
    /// trip per node, which a search that does not test it should not pay.
    var value: String?
    /// Read only when a test asks for it, and a test that checks the role
    /// first asks only of the nodes that pass: a round trip per visited node
    /// would cost a walk that nothing else asks it of.
    private let readSubrole: () -> String?
    var subrole: String? { readSubrole() }

    init(
      role: String, identifier: String?, name: String?, pressable: Bool, value: String? = nil,
      subrole: @escaping () -> String? = { nil }
    ) {
      self.role = role
      self.identifier = identifier
      self.name = name
      self.pressable = pressable
      self.value = value
      self.readSubrole = subrole
    }
  }

  /// What `find_elements`, `wait_for` and a `run` step's `match` look for. `id`
  /// and `role` match exactly, `name` and `value` by case-insensitive
  /// substring. `value` is how a static text is found by what it says: its
  /// text is its `AXValue`, and it usually carries no title or description.
  struct Matcher {
    var identifier: String?
    var role: String?
    var name: String?
    var value: String?
    var pressableOnly = false

    init(
      identifier: String? = nil, role: String? = nil, name: String? = nil, value: String? = nil,
      pressableOnly: Bool = false
    ) {
      self.identifier = identifier
      self.role = role
      self.name = name?.lowercased()
      self.value = value?.lowercased()
      self.pressableOnly = pressableOnly
    }

    var isEmpty: Bool {
      identifier == nil && role == nil && name == nil && value == nil && !pressableOnly
    }

    func accepts(_ candidate: Candidate) -> Bool {
      if pressableOnly && !candidate.pressable { return false }
      if let identifier, candidate.identifier != identifier { return false }
      if let role, candidate.role != role { return false }
      if let name, candidate.name?.lowercased().contains(name) != true { return false }
      if let value, candidate.value?.lowercased().contains(value) != true { return false }
      return true
    }
  }

  static func tree(
    bundleId: String, pid: pid_t? = nil, windowIndex: Int?, detail: Detail, bounds: Bounds,
    scope: Scope, match: ((Candidate) -> Bool)? = nil, readValue: Bool = false,
    matchIndex: Int? = nil
  ) throws -> Tree {
    // One clock from here: listing windows and menus spends the same seconds
    // bound the walk does.
    let started = Date()
    // The raw elements, not `windows`: that mints a handle and reads five
    // attributes per window, none of which the walk uses, and a wait paid it
    // on every walk.
    let (owner, appElement, all) = try windowSnapshot(bundleId: bundleId, pid: pid, scope: scope)
    let chosen: [AXUIElement]
    if let windowIndex {
      guard windowIndex >= 0, windowIndex < all.count else {
        throw Failure.refused(
          "Window \(windowIndex) does not exist; \(bundleId) has \(all.count).")
      }
      chosen = [all[windowIndex]]
    } else {
      chosen = all
    }
    // An open menu leads, whichever window was asked for. It is modal, so it is
    // what the next press has to deal with, and it walks first so the byte cap
    // can only cut a window short, never the menu. Skipped where the walk
    // reaches it again from below, or every item would carry two handles.
    let menus = openMenus(pid: owner, app: appElement)
    let roots = menus + chosen
    let tree = walk(
      roots: roots, detail: detail, bounds: bounds, bundleId: bundleId, match: match,
      readValue: readValue, skipping: menus, started: started, matchIndex: matchIndex)
    var answer = tree
    answer.menus = menus.count
    return answer
  }

  /// Children of one already-resolved element — the lazy half.
  ///
  /// This is what makes a 9770-node window usable: docs/desktop.md measured
  /// Notes at 37 s for a full walk, and depth 3 for its first 500 nodes. A
  /// default tree plus this verb is not a degraded whole tree; it is the product.
  static func expand(
    handle: String, detail: Detail, bounds: Bounds, scope: Scope,
    match: ((Candidate) -> Bool)? = nil
  ) throws -> Tree {
    // One clock for the children read, the recovery sweep and the walk.
    let started = Date()
    guard isTrusted() else { throw Failure.notTrusted }
    let owner = handles.get(handle)?.bundleId ?? ""
    let element = try resolve(handle, scope: scope)
    // Read loudly, unlike every read inside the walk. The handle is the one
    // thing here the caller chose, and the silent read turned a closed window
    // into an empty tree that looked complete: no error, no `stoppedBy`.
    var raw: AnyObject?
    let err = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &raw)
    if let problem = failure(for: err, doing: "Expanding '\(handle)'", handle: handle) {
      throw problem
    }
    // The same recovery the walk applies below: expanding the Simulator's tab
    // bar by handle used to answer nothing for the same reason walking into it
    // did.
    var roots = (raw as? [AXUIElement]) ?? []
    var recovered = 0
    if roots.isEmpty {
      let role = string(element, kAXRoleAttribute as String) ?? "AXUnknown"
      let rect = frame(element)
      let pressable = actions(element).contains(kAXPressAction as String)
      if sweepWorthy(role: role, rect: rect, pressable: pressable), let rect {
        roots = orphans(
          of: element, rect: rect, deadline: started.addingTimeInterval(bounds.seconds))
        recovered = roots.count
      }
    }
    let tree = walk(
      roots: roots, detail: detail, bounds: bounds, bundleId: owner, match: match,
      rootsRecovered: recovered > 0, started: started)
    return Tree(
      elements: tree.elements, visited: tree.visited, seconds: tree.seconds,
      stoppedBy: tree.stoppedBy, recovered: tree.recovered + recovered)
  }

  /// `started` is when the caller's call began, not the walk: the seconds
  /// bound covers the caller's own setup (listing windows, open menus, an
  /// expand's children and recovery) along with the walk, and so does the
  /// `seconds` it reports.
  ///
  /// `matchIndex`, given with `match`, ends the walk once it has kept
  /// `matchIndex + 1` matches: a caller that takes the match at that index
  /// has what it needs, and the elements it gets are the first ones a whole
  /// walk would have kept, in the same order. Not a bound, so `stoppedBy`
  /// does not name it.
  private static func walk(
    roots: [AXUIElement], detail: Detail, bounds: Bounds, bundleId: String,
    match: ((Candidate) -> Bool)? = nil, readValue: Bool = false, rootsRecovered: Bool = false,
    skipping skipped: [AXUIElement] = [], started: Date = Date(), matchIndex: Int? = nil
  ) -> Tree {
    let skip = Set(skipped.map(ElementKey.init))
    var out: [Element] = []
    var visited = 0
    var stoppedBy: String?
    var enough = false
    // Kept apart from `stoppedBy` on purpose. The depth cap is reported like
    // the other two bounds, but it must not STOP the walk: the first branch to
    // reach the cap used to set `stoppedBy`, and the guard below then skipped
    // every sibling after it — a depth-1 listing of a window with twenty
    // children answered one child and named `depth(1)` as the reason, which is
    // true and useless. Measured on the Simulator's window, 2026-09-07.
    var depthCapped = false
    var recovered = 0
    let deadline = started.addingTimeInterval(bounds.seconds)

    func visit(_ el: AXUIElement, depth: Int, recovered viaHitTest: Bool = false) {
      if stoppedBy != nil || enough { return }
      if depth > 0, !skip.isEmpty, skip.contains(ElementKey(element: el)) { return }
      if visited >= bounds.nodes {
        stoppedBy = "nodes(\(bounds.nodes))"
        return
      }
      // Checked per node rather than per level: the whole point of a wall-clock
      // bound is that node count does not predict how long a level costs.
      if Date() > deadline {
        stoppedBy = "seconds(\(bounds.seconds))"
        return
      }
      visited += 1

      // One round trip for what every node is tested on, and for its children
      // when the walk will descend: those are read for every visited node
      // whatever it is, so batching them costs nothing a rejected node did not
      // already pay. AXValue, AXSubrole and the frame stay out of it — a long
      // text's value is the costliest attribute there is, and most nodes are
      // rejected before anything asks for them.
      let descends = depth < bounds.depth
      var keys = [
        kAXRoleAttribute as String, kAXIdentifierAttribute as String,
        kAXTitleAttribute as String, kAXDescriptionAttribute as String,
      ]
      if descends { keys.append(kAXChildrenAttribute as String) }
      let read = values(el, keys)
      let role = text(read[0]) ?? "AXUnknown"
      let identifier = text(read[1])
      let title = text(read[2])
      let description = text(read[3])
      let readChildren: [AXUIElement]? = descends ? ((read[4] as? [AXUIElement]) ?? []) : nil

      // AXSubrole and AXValue are each read at most once per node: whichever of
      // the match and the kept element asks first reads it, the other reuses it.
      var subroleRead: String??
      var valueRead: String??
      func subrole() -> String? {
        if let subroleRead { return subroleRead }
        let fresh = string(el, kAXSubroleAttribute as String)
        subroleRead = .some(fresh)
        return fresh
      }

      // docs/maps.md, re-measured across seven apps in docs/desktop.md: ASK WHAT
      // HAS AXPress, NEVER WHAT CALLS ITSELF A BUTTON. A `role == AXButton`
      // filter misses 86% of Maps' pressable elements and 80% of Calendar's,
      // because Catalyst and SwiftUI report controls as AXGenericElement,
      // AXStaticText and AXImage at least as often as AXButton.
      let offered = actions(el)
      let pressable = offered.contains(kAXPressAction as String)
      let showsMenu = offered.contains(kAXShowMenuAction as String)
      // Asked of rows only, so the walk pays one more round trip per row and
      // none per anything else. Device Hub's sidebar rows offer no AXPress, so
      // without this the default tree left out the very thing to choose.
      let selectable = role == (kAXRowRole as String) && isSettable(el, kAXSelectedAttribute)

      var keep: Bool
      switch detail {
      // Not widened to `showsMenu`: every element the Simulator bridges from
      // iOS offers AXShowMenu, containers included (docs/simulator.md's tab
      // bar), so the default tree would fill with groups nobody can press.
      case .interactive: keep = pressable || selectable
      case .labelled: keep = identifier != nil || title != nil || description != nil
      case .all: keep = true
      }
      // `visited` still counts every node, so the walk's own bounds and the
      // `stoppedBy` it reports mean what they did before.
      if keep, let match {
        if readValue { valueRead = .some(string(el, kAXValueAttribute as String)) }
        keep = match(
          Candidate(
            role: role, identifier: identifier, name: title ?? description, pressable: pressable,
            value: valueRead ?? nil,
            subrole: subrole))
      }

      if keep {
        // The kept node's remaining attributes in one more round trip: the
        // frame, and the subrole and value unless the match already read them.
        var more = [kAXPositionAttribute as String, kAXSizeAttribute as String]
        if subroleRead == nil { more.append(kAXSubroleAttribute as String) }
        if valueRead == nil { more.append(kAXValueAttribute as String) }
        let extra = values(el, more)
        var slot = 2
        if subroleRead == nil {
          subroleRead = .some(text(extra[slot]))
          slot += 1
        }
        if valueRead == nil { valueRead = .some(text(extra[slot])) }
        let rect = frame(position: extra[0], size: extra[1])
        out.append(
          Element(
            reference: TreeHandle { handles.put(el, bundleId: bundleId) },
            role: role,
            subrole: subroleRead ?? nil,
            identifier: identifier,
            name: title ?? description,
            value: valueRead ?? nil,
            rect: rect,
            point: rect.map { [$0[0] + $0[2] / 2, $0[1] + $0[3] / 2] },
            pressable: pressable,
            depth: depth,
            recovered: viaHitTest,
            showsMenu: showsMenu,
            selectable: selectable))
      }

      if let matchIndex, match != nil, out.count > matchIndex {
        enough = true
        return
      }

      if depth >= bounds.depth {
        // Not a stop condition for the whole walk — one deep branch must not
        // truncate its siblings — but the caller still has to know it happened.
        depthCapped = true
        return
      }
      let next = readChildren ?? children(el)
      if !next.isEmpty {
        for child in next { visit(child, depth: depth + 1) }
        return
      }
      // Role and action are already in hand; the frame is read only for the few
      // childless containers that get this far, since a node the caller did
      // not keep has not paid for one yet.
      if sweepRoles.contains(role), !pressable,
        let rect = keep ? out.last?.rect : frame(el),
        sweepWorthy(role: role, rect: rect, pressable: pressable)
      {
        let found = orphans(of: el, rect: rect, deadline: deadline)
        recovered += found.count
        for child in found { visit(child, depth: depth + 1, recovered: true) }
      }
    }

    for root in roots { visit(root, depth: 0, recovered: rootsRecovered) }
    // A hit-test sweep can exhaust the deadline without finding another
    // child. No subsequent visit would flag that incomplete search.
    if !enough, stoppedBy == nil, Date() > deadline {
      stoppedBy = "seconds(\(bounds.seconds))"
    }
    if stoppedBy == nil, depthCapped { stoppedBy = "depth(\(bounds.depth))" }
    return Tree(
      elements: out, visited: visited, seconds: Date().timeIntervalSince(started),
      stoppedBy: stoppedBy, recovered: recovered)
  }

  // ─── waiting ───────────────────────────────────────────────────────────────

  enum WaitState: String, CaseIterable {
    case present, absent
  }

  struct WaitOutcome {
    let satisfied: Bool
    let cancelled: Bool
    /// The last walk, whose elements are the matches: what held, or what was
    /// still there when the wait gave up.
    let tree: Tree
    let walks: Int
    let seconds: Double
    /// The last refusal a walk met and waited through, such as `busy`.
    let lastError: String?
  }

  /// How long a wait sleeps between two walks when nothing wakes it.
  static let waitRecheck: TimeInterval = 0.25
  /// The least time between two walks, however often the application posts.
  /// An AppKit window mid-animation posts layout changes continuously, and a
  /// walk per notification would keep both processes busy for nothing.
  static let waitMinimumGap: TimeInterval = 0.1

  /// Walk until `matcher` finds something (`present`) or finds nothing
  /// (`absent`), or `timeout` passes.
  ///
  /// **The re-check is the mechanism; notifications only wake it early.**
  /// Measured 2026-10-30 on a SwiftUI window over 3 s in which a `Text` changed
  /// six times and a `Button` came and went three times: an observer for ten
  /// notifications on the application received six `AXRowCountChanged` from a
  /// `List` and nothing else — no value change, no creation, no destruction.
  /// A wait that slept until notified would never wake on a SwiftUI app. AppKit
  /// applications do post, so an observer is attached and ends the sleep the
  /// moment one arrives, but the walk every `waitRecheck` is what is relied on.
  ///
  /// **Absence needs a whole walk.** A walk cut short by its node or time bound
  /// that found nothing has not shown that nothing is there, so `absent` holds
  /// only on a walk that ended on its own (or at the depth cap, which every
  /// other answer here treats as an ordinary bound rather than a truncation).
  ///
  /// An application with no window holds `absent` and not `present`, rather
  /// than failing: a sheet closing can take the last window with it. A walk
  /// that meets `busy` is retried, and named if the wait times out. The
  /// application quitting ends the wait with `.appQuit`.
  ///
  /// Every walk reads the copy found at the start, so a second copy started
  /// while it waits does not make the wait ambiguous part way.
  static func waitFor(
    bundleId: String, pid: pid_t? = nil, windowIndex: Int?, matcher: Matcher, state: WaitState,
    timeout: TimeInterval, bounds: Bounds, scope: Scope, cancelled: () -> Bool = { false },
    matchIndex: Int? = nil
  ) throws -> WaitOutcome {
    // The timeout runs from the call, so finding the application spends it too.
    let started = Date()
    let deadline = started.addingTimeInterval(timeout)
    guard isTrusted() else { throw Failure.notTrusted }
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    let target = Self.pid(of: try app(forBundleId: bundleId, pid: pid))
    // Attached only after a walk misses: a match already there, the usual case
    // for a `run` step, then costs no observer and no registrations.
    var wake: Wake?
    var walks = 0
    var lastError: String?
    var last = Tree(elements: [], visited: 0, seconds: 0, stoppedBy: nil, recovered: 0)

    func outcome(satisfied: Bool, cancelled: Bool, _ tree: Tree) -> WaitOutcome {
      WaitOutcome(
        satisfied: satisfied, cancelled: cancelled, tree: tree, walks: walks,
        seconds: Date().timeIntervalSince(started), lastError: satisfied ? nil : lastError)
    }

    while true {
      if let gone = quitFailure(pid: target, bundleId: bundleId) { throw gone }
      let walkStarted = Date()
      var walkBounds = bounds
      walkBounds.seconds = min(bounds.seconds, max(0.05, deadline.timeIntervalSinceNow))
      do {
        last = try tree(
          bundleId: bundleId, pid: target, windowIndex: windowIndex, detail: .all,
          bounds: walkBounds, scope: scope, match: matcher.accepts,
          readValue: matcher.value != nil, matchIndex: matchIndex)
        lastError = nil
      } catch Failure.noWindows {
        last = Tree(elements: [], visited: 0, seconds: 0, stoppedBy: nil, recovered: 0)
        lastError = nil
      } catch Failure.busy(let what) {
        lastError = Failure.busy(what).errorDescription
      } catch {
        // Gone from Launch Services before the kernel check above saw it.
        if let gone = quitFailure(pid: target, bundleId: bundleId) { throw gone }
        if case Failure.appNotRunning = error { throw Failure.appNotRunning(bundleId) }
        throw error
      }
      walks += 1

      if cancelled() { return outcome(satisfied: false, cancelled: true, last) }

      if lastError == nil {
        let holds: Bool
        switch state {
        case .present:
          holds = !last.elements.isEmpty
        case .absent:
          holds =
            last.elements.isEmpty && (last.stoppedBy.map { $0.hasPrefix("depth") } ?? true)
        }
        if holds { return outcome(satisfied: true, cancelled: false, last) }
      }

      let left = deadline.timeIntervalSinceNow
      if left <= 0 { return outcome(satisfied: false, cancelled: false, last) }
      if wake == nil { wake = Wake(pid: target) }
      let remaining = deadline.timeIntervalSinceNow
      if remaining <= 0 { return outcome(satisfied: false, cancelled: false, last) }
      wake?.sleep(min(waitRecheck, remaining))
      let gap = waitMinimumGap - Date().timeIntervalSince(walkStarted)
      if gap > 0 { Thread.sleep(forTimeInterval: min(gap, max(0, deadline.timeIntervalSinceNow))) }
      // Checked again before spending a walk on a caller that has gone.
      if cancelled() {
        return outcome(satisfied: false, cancelled: true, last)
      }
    }
  }

  /// An `AXObserver` on one application, attached to the waiting thread's run
  /// loop, so a sleep ends early when the application posts something.
  ///
  /// The callback does nothing: the notification's only job is to make
  /// `CFRunLoopRunInMode` return, and the walk that follows reads what changed.
  /// Without an observer (an application that refuses every notification) the
  /// sleep is a plain one, because a run loop with no source returns at once
  /// and the wait would spin.
  private final class Wake {
    static let notifications = [
      kAXValueChangedNotification, kAXCreatedNotification, kAXUIElementDestroyedNotification,
      kAXLayoutChangedNotification, kAXTitleChangedNotification, kAXWindowCreatedNotification,
      kAXMenuOpenedNotification, kAXMenuClosedNotification, kAXRowCountChangedNotification,
      kAXFocusedUIElementChangedNotification, kAXSelectedChildrenChangedNotification,
    ]

    private var observer: AXObserver?
    private let runLoop = CFRunLoopGetCurrent()

    init(pid: pid_t) {
      var created: AXObserver?
      guard AXObserverCreate(pid, { _, _, _, _ in }, &created) == .success, let created else {
        return
      }
      let app = AccessibilityDriver.element(for: pid)
      var listening = false
      for name in Self.notifications
      where AXObserverAddNotification(created, app, name as CFString, nil) == .success {
        listening = true
      }
      guard listening else { return }
      CFRunLoopAddSource(runLoop, AXObserverGetRunLoopSource(created), .defaultMode)
      observer = created
    }

    deinit {
      if let observer {
        CFRunLoopRemoveSource(runLoop, AXObserverGetRunLoopSource(observer), .defaultMode)
      }
    }

    func sleep(_ seconds: TimeInterval) {
      guard observer != nil,
        CFRunLoopRunInMode(.defaultMode, seconds, true) != .finished
      else {
        Thread.sleep(forTimeInterval: seconds)
        return
      }
    }
  }

  // ─── driving ───────────────────────────────────────────────────────────────

  /// Press by ELEMENT, never by coordinate, whenever the element offers it.
  ///
  /// docs/desktop.md: 86% of pressable elements across seven apps carry an
  /// identifier, title or description, and Maps' controls carry unlocalised
  /// developer-set identifiers (`FavoriteButton`, `AddButton`). A verb built on
  /// position breaks on every layout change and every non-English Mac; this one
  /// does not.
  static func press(handle: String, scope: Scope) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)
    try announce(handle, lane: .accessibility)
    let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if err == .actionUnsupported {
      // A row's label is what a search by name finds, and pressing it is the
      // obvious thing to try. Pointing at select keeps that from becoming a
      // click, which would take the focus to do what select does without.
      if enclosingRow(of: element) != nil {
        throw Failure.refused(
          "That element has no AXPress, but it is in a list row: use select with this handle.")
      }
      throw Failure.refused("That element has no AXPress. Use click with its point instead.")
    }
    if let problem = failure(for: err, doing: "Pressing '\(handle)'", handle: handle, wrote: true) {
      throw problem
    }
  }

  // ─── rows ──────────────────────────────────────────────────────────────────

  /// Select a table or outline row by its handle, or by the handle of anything
  /// inside it, without a click.
  ///
  /// Measured 2026-10-25 on Device Hub's device sidebar (SwiftUI, an
  /// `AXOutline`): its rows offer only `AXShowDefaultUI` and `AXShowAlternateUI`,
  /// carry no name or identifier of their own (both sit on the `AXStaticText`
  /// inside), and the only way to choose a device was a click at its point,
  /// which brought Device Hub forward. Setting the row's `AXSelected`, or the
  /// outline's `AXSelectedRows`, selected it: the window retitled to the device,
  /// the row read back selected at once, and the frontmost application did not
  /// change. Three of three on each path.
  ///
  /// `AXSelected` first because it names the row alone. `AXSelectedRows` is the
  /// fallback for a row that will not take it, and replaces the selection, which
  /// is what a click does too.
  static func select(handle: String, scope: Scope) throws -> (row: String, confirmed: Bool) {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    guard let row = enclosingRow(of: entry.element) else {
      throw Failure.refused(
        "That element is not a list row or inside one. Use press, or click with its point.")
    }
    try announce(handle, lane: .accessibility)

    let err: AXError
    if isSettable(row, kAXSelectedAttribute) {
      err = AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue)
    } else if let list = enclosingList(of: row), isSettable(list, kAXSelectedRowsAttribute) {
      err = AXUIElementSetAttributeValue(
        list, kAXSelectedRowsAttribute as CFString, [row] as CFArray)
    } else {
      throw Failure.refused(
        "The application does not let that row be selected through Accessibility. Click its "
          + "point instead.")
    }
    if let problem = failure(for: err, doing: "Selecting '\(handle)'", handle: handle, wrote: true)
    {
      throw problem
    }

    // The row's own handle, so the caller can tell which row a label resolved
    // to. Not re-minted when the handle already was the row.
    let rowHandle =
      CFEqual(row, entry.element) ? handle : handles.put(row, bundleId: entry.bundleId)
    return (rowHandle, (copy(row, kAXSelectedAttribute as String) as? Bool) ?? false)
  }

  /// The nearest `AXRow` at or above `element`, a few parents up at most: far
  /// enough for a label inside a cell inside a row, not so far that a control
  /// in a row's detail view selects the row it happens to sit in.
  private static func enclosingRow(of element: AXUIElement) -> AXUIElement? {
    var current: AXUIElement? = element
    for _ in 0..<4 {
      guard let node = current else { return nil }
      if string(node, kAXRoleAttribute as String) == (kAXRowRole as String) { return node }
      current = copy(node, kAXParentAttribute as String).map { $0 as! AXUIElement }
    }
    return nil
  }

  /// The table or outline that holds `row`.
  private static func enclosingList(of row: AXUIElement) -> AXUIElement? {
    var current = copy(row, kAXParentAttribute as String).map { $0 as! AXUIElement }
    for _ in 0..<3 {
      guard let node = current else { return nil }
      let role = string(node, kAXRoleAttribute as String)
      if role == (kAXOutlineRole as String) || role == (kAXTableRole as String) { return node }
      current = copy(node, kAXParentAttribute as String).map { $0 as! AXUIElement }
    }
    return nil
  }

  private static func isSettable(_ el: AXUIElement, _ key: String) -> Bool {
    var settable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(el, key as CFString, &settable) == .success
      && settable.boolValue
  }

  // ─── context menus ─────────────────────────────────────────────────────────

  /// Open an element's context menu by its handle — a right-click without the
  /// pointer, through `AXShowMenu`.
  ///
  /// Measured 2026-10-12 on TextEdit's text area: the action returns in under a
  /// millisecond rather than blocking for the menu's tracking loop, and the
  /// menu is then an `AXMenu` child of the element, its items pressable. The
  /// same menu `click` with the right button opens.
  static func showMenu(handle: String, scope: Scope) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)
    try announce(handle)
    let err = AXUIElementPerformAction(element, kAXShowMenuAction as CFString)
    if err == .actionUnsupported {
      throw Failure.refused(
        "That element has no AXShowMenu. Use click with button \"right\" at its point instead.")
    }
    if let problem = failure(
      for: err, doing: "Opening the menu of '\(handle)'", handle: handle, wrote: true)
    {
      throw problem
    }
  }

  /// The menus `pid` has open right now: a context menu, a pop-up button's
  /// list, a submenu of either.
  ///
  /// Found through the window server rather than the tree, because where the
  /// menu hangs is up to the application. TextEdit's is a child of the text
  /// area that was right-clicked; Calque's sidebar's, of its outline. A view
  /// that is not an accessibility element — Calque's plan canvas — has nothing
  /// for its menu to hang from, so a walk from the windows cannot be trusted to
  /// reach one.
  ///
  /// An open menu is always a window of its own, on the pop-up menu layer and
  /// owned by the application, so the cure is the one `orphans(of:)` uses:
  /// hit-test inside it. Measured on TextEdit: every point down the middle of
  /// the menu answered an `AXMenuItem` whose parent is the `AXMenu`. A separator
  /// is an item too, so landing on one still finds the menu.
  private static func openMenus(pid: pid_t, app: AXUIElement) -> [AXUIElement] {
    guard
      let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID)
        as? [[String: Any]]
    else { return [] }
    let menuLayer = Int(CGWindowLevelForKey(.popUpMenuWindow))
    var found: [AXUIElement] = []
    for window in listed {
      guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
        window[kCGWindowLayer as String] as? Int == menuLayer,
        let raw = window[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: raw as CFDictionary)
      else { continue }
      // A few points rather than one: the first row of a menu can be a
      // header or a gap, and a hit that answers nothing costs a round trip.
      for dy in [8.0, 20.0, 32.0, rect.height / 2] where dy < rect.height {
        var hit: AXUIElement?
        guard
          AXUIElementCopyElementAtPosition(app, Float(rect.midX), Float(rect.minY + dy), &hit)
            == .success,
          let menu = enclosingMenu(of: hit)
        else { continue }
        if !found.contains(where: { CFEqual($0, menu) }) { found.append(menu) }
        break
      }
    }
    return found
  }

  /// The nearest `AXMenu` at or above `element`, a few parents up at most.
  private static func enclosingMenu(of element: AXUIElement?) -> AXUIElement? {
    var current = element
    for _ in 0..<4 {
      guard let node = current else { return nil }
      if string(node, kAXRoleAttribute as String) == (kAXMenuRole as String) { return node }
      current = copy(node, kAXParentAttribute as String).map { $0 as! AXUIElement }
    }
    return nil
  }

  // ─── the menu bar ──────────────────────────────────────────────────────────

  /// One row of a menu, as `menu` reports it. Separators are not rows.
  struct MenuEntry {
    let title: String
    let enabled: Bool
    let checked: Bool
    let shortcut: String?
    let submenu: Bool

    var json: [String: Any] {
      var out: [String: Any] = ["title": title, "enabled": enabled]
      if checked { out["checked"] = true }
      if let shortcut { out["shortcut"] = shortcut }
      if submenu { out["submenu"] = true }
      return out
    }
  }

  /// The items of a menu, read by title path, with nothing opened.
  ///
  /// `windows` keeps only `AXWindow` children, so the menu bar never reached a
  /// tree, a search or a handle, and the click guard refuses a point on it.
  /// The menu bar was out of reach of every verb. It is not a window: it is the
  /// application element's `AXMenuBar`, and a CLOSED menu's items are readable
  /// beneath it. Measured 2026-10-04 on six running applications, all in the
  /// background: the whole bar in 45-52 ms, frontmost application unchanged.
  ///
  /// An empty path lists the bar itself.
  static func menu(bundleId: String, pid: pid_t? = nil, path: [String], scope: Scope) throws
    -> (path: [String], entries: [MenuEntry])
  {
    let (element, resolved) = try menuElement(
      bundleId: bundleId, pid: pid, path: path, scope: scope)
    if !path.isEmpty && !opensMenu(element) {
      throw Failure.refused(
        "'\(resolved.joined(separator: " > "))' is a menu item, not a menu. Press it with "
          + "apple_desktop_press_menu.")
    }
    return (resolved, menuItems(of: element).compactMap(menuEntry))
  }

  /// Press a menu item by its title path, without opening the menu or bringing
  /// the application forward.
  ///
  /// **Refuses a disabled item, because the application would not.** Measured
  /// on Finder in the background: `AXPress` on an item reporting
  /// `AXEnabled = false` returned `.success` and did nothing. Trusting the
  /// return would report a press that never happened.
  ///
  /// The cost of that refusal falls on AppKit applications. They validate
  /// their menus against the key window, and a background application has
  /// none, so most of Finder's View menu reads disabled until Finder is in
  /// front. Opening the menu through `AXPress` on its title did not revalidate
  /// it either. SwiftUI keeps its command state current: Pupitre's toggles
  /// read enabled with live checkmarks in the background, and a press there
  /// flipped one and the next flipped it back, with the editor still in front.
  ///
  /// **No read-back.** The checkmark moved 0.1 s after one press and 1.0 s
  /// after another, and an unchecked toggle looks exactly like a plain command,
  /// so polling for a change would wait out its whole timeout on every
  /// ordinary press. `wasChecked` says which way a toggle went; the caller
  /// reads the menu again if it needs to see it land.
  static func pressMenuItem(bundleId: String, pid: pid_t? = nil, path: [String], scope: Scope)
    throws -> (path: [String], wasChecked: Bool)
  {
    let (element, resolved) = try menuElement(
      bundleId: bundleId, pid: pid, path: path, scope: scope)
    let shown = resolved.joined(separator: " > ")
    guard !opensMenu(element) else {
      throw Failure.refused(
        "'\(shown)' opens a submenu. Name one of its items, which apple_desktop_menu lists.")
    }
    guard (copy(element, kAXEnabledAttribute as String) as? Bool) ?? true else {
      throw Failure.refused(
        "'\(shown)' is disabled, so nothing was pressed. An AppKit application validates its "
          + "menus against its key window, so many items read disabled while it is in the "
          + "background: bring it forward with apple_desktop_activate, then check "
          + "apple_desktop_menu again before pressing.")
    }
    let wasChecked = !(string(element, kAXMenuItemMarkCharAttribute as String) ?? "").isEmpty
    // Admitted after every check, as `announce` is for a handle: a refused
    // press puts no card on screen. The item's own process, which is the copy
    // `pid` named or the only one running.
    try announce(bundleId, pid: process(of: element), lane: .accessibility)
    let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
    if let problem = failure(for: err, doing: "Pressing '\(shown)'", wrote: true) { throw problem }
    return (resolved, wasChecked)
  }

  /// Walk a title path down from the menu bar. Titles match exactly first,
  /// then ignoring case and a trailing ellipsis, so "Settings" finds
  /// "Settings…". A miss names what was there, which is what the caller needs
  /// to correct the path.
  private static func menuElement(
    bundleId: String, pid: pid_t?, path: [String], scope: Scope
  ) throws -> (AXUIElement, [String]) {
    guard isTrusted() else { throw Failure.notTrusted }
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    let running = try app(forBundleId: bundleId, pid: pid)
    guard
      let raw = copy(element(for: Self.pid(of: running)), kAXMenuBarAttribute as String),
      CFGetTypeID(raw) == AXUIElementGetTypeID()
    else {
      throw Failure.refused("\(running.localizedName ?? bundleId) publishes no menu bar.")
    }
    var current = raw as! AXUIElement
    var resolved: [String] = []
    for wanted in path {
      let titled = menuItems(of: current).compactMap { item in
        string(item, kAXTitleAttribute as String).map { (item, $0) }
      }
      let loose = { (title: String) in
        title.lowercased().replacingOccurrences(of: "…", with: "")
          .replacingOccurrences(of: "...", with: "")
          .trimmingCharacters(in: .whitespaces)
      }
      guard
        let (item, title) = titled.first(where: { $0.1 == wanted })
          ?? titled.first(where: { loose($0.1) == loose(wanted) })
      else {
        let place = resolved.isEmpty ? "the menu bar" : "'\(resolved.joined(separator: " > "))'"
        throw Failure.refused(
          "No '\(wanted)' in \(place). It holds: "
            + titled.map(\.1).joined(separator: ", ") + ".")
      }
      current = item
      resolved.append(title)
    }
    return (current, resolved)
  }

  /// Whether an item opens a submenu. Asked of the `AXMenu` child rather than
  /// of the items under it: File > Open Recent in Pupitre carries an empty
  /// submenu until it has something to list, and counting items made it a
  /// pressable leaf.
  private static func opensMenu(_ item: AXUIElement) -> Bool {
    children(item).contains {
      string($0, kAXRoleAttribute as String) == (kAXMenuRole as String)
    }
  }

  /// A menu bar's items are its children. A menu bar item's, or a submenu
  /// item's, are one level further down, under the `AXMenu` it carries.
  private static func menuItems(of element: AXUIElement) -> [AXUIElement] {
    children(element).flatMap { child in
      string(child, kAXRoleAttribute as String) == (kAXMenuRole as String)
        ? children(child) : [child]
    }
  }

  /// nil for a separator, which has no title.
  private static func menuEntry(_ item: AXUIElement) -> MenuEntry? {
    guard let title = string(item, kAXTitleAttribute as String) else { return nil }
    var shortcut: String?
    if let key = string(item, kAXMenuItemCmdCharAttribute as String) {
      // kAXMenuItemModifier*: shift 1, option 2, control 4, and 8 for NO
      // command, which is otherwise implied.
      let mods = (copy(item, kAXMenuItemCmdModifiersAttribute as String) as? Int) ?? 0
      shortcut =
        (mods & 4 != 0 ? "⌃" : "") + (mods & 2 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "")
        + (mods & 8 == 0 ? "⌘" : "") + key
    }
    return MenuEntry(
      title: title,
      enabled: (copy(item, kAXEnabledAttribute as String) as? Bool) ?? true,
      checked: !(string(item, kAXMenuItemMarkCharAttribute as String) ?? "").isEmpty,
      shortcut: shortcut,
      submenu: opensMenu(item))
  }

  /// Set a value, and report the trap rather than hiding it.
  ///
  /// `packages/mail/src/client/jxa/core.ts:299` records a value that "reports
  /// itself settable first and then does nothing". `AXUIElementIsAttributeSettable`
  /// returned true on the first text field of all seven apps probed, which proves
  /// the write path is PERMITTED and not that any given app honours it. So this
  /// reads the value back and tells the caller when it did not take.
  ///
  /// **A text element is focused first, or SwiftUI never hears the write.**
  /// Measured 2026-10-30 on SwiftUI `TextField`s, one-line and
  /// `axis: .vertical` (Drakar's composer): an `AXValue` write on an unfocused
  /// field read back as written at once, while a `Text` bound to the same
  /// `@State` stayed empty at 0 ms, 100 ms and 1.1 s. The read-back proved the
  /// field showed the text, not that the app had it, and an agent pressed Send
  /// on a prompt Drakar never received. Setting `AXFocused` first installs the
  /// field editor, and the same write then reached the binding six times in six
  /// with no settle between the two, without bringing the app forward.
  /// `focused` is nil for anything that is not a text element, which is written
  /// exactly as before.
  ///
  /// Returns whether it confirmed and what was read back, as `scalar` renders
  /// it, so a caller told "not as written" can see what is there instead.
  static func setValue(
    handle: String, value: String, scope: Scope
  ) throws -> (confirmed: Bool, focused: Bool?, actual: Any?) {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)
    try announce(handle, lane: .accessibility)

    var settable: DarwinBoolean = false
    let check = AXUIElementIsAttributeSettable(
      element, kAXValueAttribute as CFString, &settable)
    if let problem = failure(for: check, doing: "Checking '\(handle)'", handle: handle) {
      throw problem
    }
    guard settable.boolValue else {
      throw Failure.refused("That element's value is not settable.")
    }

    var focused: Bool?
    if let role = string(element, kAXRoleAttribute as String), textRoles.contains(role),
      isSettable(element, kAXFocusedAttribute)
    {
      _ = AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      focused = (copy(element, kAXFocusedAttribute as String) as? Bool) ?? false
    }

    let err = AXUIElementSetAttributeValue(
      element, kAXValueAttribute as CFString, value as CFTypeRef)
    if let problem = failure(for: err, doing: "Setting '\(handle)'", handle: handle, wrote: true) {
      throw problem
    }

    // The raw value, not `string()`: that trims and calls an empty field no
    // value, which is right for a tree and wrong for checking a write.
    let readBack = copy(element, kAXValueAttribute as String)
    return (valueConfirms(written: value, readBack: readBack), focused, scalar(readBack))
  }

  /// Whether what an element reads back is what `set_value` wrote.
  ///
  /// The comparison this replaced was `string(element) == value`, and every
  /// part of it was wrong for a write. `string()` trims and answers nil for an
  /// empty value, so clearing a field and a value ending in a space never
  /// confirmed; and it reads strings only, so a slider (an `NSNumber`) and a
  /// checkbox (a `CFBoolean`) never confirmed either. Each was reported as a
  /// write the application dropped, when it had landed.
  ///
  /// The boolean is tested before the number because a `CFBoolean` bridges to
  /// `NSNumber` too, and `"true"` is not a number. Line endings are compared as
  /// `\n`, since a text view hands back `\r\n` for what it was given as either;
  /// nothing else is forgiven.
  static func valueConfirms(written: String, readBack: Any?) -> Bool {
    guard let readBack else { return written.isEmpty }
    if let text = readBack as? String {
      func normal(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").precomposedStringWithCanonicalMapping
      }
      return normal(text) == normal(written)
    }
    if let flag = readBack as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
      let wanted = written.lowercased()
      return flag.boolValue
        ? ["1", "true", "yes"].contains(wanted) : ["0", "false", "no"].contains(wanted)
    }
    if let number = readBack as? NSNumber, let wanted = Double(written) {
      let actual = number.doubleValue
      return actual == wanted
        || abs(actual - wanted) <= 1e-9 * max(abs(actual), abs(wanted))
    }
    return false
  }

  /// A value read off an element, as something JSON can carry: a string or a
  /// number as itself, anything else described.
  ///
  /// Only the scalars a caller can act on. An `AXUIElement` answer would need a
  /// handle minted for it, and returning one would make this a second and
  /// undocumented way to walk the tree — `expand` is that, and it carries the
  /// bounds this does not. A non-finite number is described too: one reaching
  /// `JSONSerialization` raises an exception `try?` does not catch, for the
  /// reason `frame(point:size:)` gives.
  static func scalar(_ raw: Any?) -> Any? {
    switch raw {
    case let value as String: return value
    case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID():
      return value
    case let value as NSNumber where !value.doubleValue.isFinite: return "\(value)"
    case let value as NSNumber: return value
    case let value as [Any]: return "<\(value.count) values>"
    case .some(let other): return "<\(Swift.type(of: other))>"
    case nil: return nil
    }
  }

  /// The roles that edit through a field editor. A search field is an
  /// `AXTextField` with a subrole, so it is covered.
  private static let textRoles: Set<String> = [
    kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String,
  ]

  static func raise(handle: String, scope: Scope) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)
    try announce(handle)
    let err = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    if let problem = failure(for: err, doing: "Raising '\(handle)'", handle: handle, wrote: true) {
      throw problem
    }
  }

  /// Move or resize a window, and report what the window actually did.
  ///
  /// `windows` has always returned a `rect` that nothing could write back, and
  /// `setValue` cannot stand in for this: it hardcodes `kAXValueAttribute` and
  /// takes a `String`, where position and size are `AXValue` boxes.
  ///
  /// **The read-back is the point.** AppKit enforces a window's `contentMinSize`
  /// SILENTLY — a window with a 900pt minimum asked for 600 lands at 900 and
  /// every AX call along the way returns `.success`. That is the same fact
  /// `setValue` and `focus` report rather than throw: the write was permitted
  /// and the application did not honour it in full, which a caller has to be
  /// able to tell apart from a refusal. A caller that believed its own request
  /// would go on to measure a window it does not have.
  ///
  /// Screen points, top-left origin — the space every `rect` and `point` here is
  /// already in. `frame` above has the warning about flipping them.
  static func setFrame(
    handle: String, x: Double?, y: Double?, width: Double?, height: Double?, scope: Scope
  ) throws -> (requested: [Double], actual: [Double]) {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)
    try announce(handle)

    guard let current = frame(element) else {
      throw Failure.refused(
        "That element reports no position and size, so it cannot be moved or resized. This verb "
          + "takes a window handle from list_windows.")
    }
    var origin = CGPoint(x: x ?? current[0], y: y ?? current[1])
    var size = CGSize(width: width ?? current[2], height: height ?? current[3])

    // Position before size: a window being GROWN is clamped by the screen space
    // left of where it currently sits, so moving first is what makes room for
    // the size that follows. Shrinking does not care about the order.
    if x != nil || y != nil {
      guard let box = AXValueCreate(.cgPoint, &origin) else {
        throw Failure.refused("Could not express that position as an AXValue.")
      }
      try set(box, kAXPositionAttribute as String, on: element, handle: handle, what: "position")
    }
    if width != nil || height != nil {
      guard let box = AXValueCreate(.cgSize, &size) else {
        throw Failure.refused("Could not express that size as an AXValue.")
      }
      try set(box, kAXSizeAttribute as String, on: element, handle: handle, what: "size")
    }

    return (
      requested: [origin.x, origin.y, size.width, size.height],
      actual: frame(element) ?? current
    )
  }

  /// Write one boxed geometry attribute, refusing by name.
  ///
  /// The settable check is not ceremony: a window with no resize control in its
  /// style mask reports its size unsettable, and a caller needs to hear THAT
  /// rather than watch a write succeed and change nothing. It also covers the
  /// unsupported-attribute case, which `failure(for:)` deliberately treats as an
  /// absence rather than an error.
  private static func set(
    _ value: AXValue, _ attribute: String, on element: AXUIElement, handle: String, what: String
  ) throws {
    var settable: DarwinBoolean = false
    let check = AXUIElementIsAttributeSettable(element, attribute as CFString, &settable)
    if let problem = failure(for: check, doing: "Checking '\(handle)'", handle: handle) {
      throw problem
    }
    guard settable.boolValue else {
      throw Failure.refused(
        "That window's \(what) is not settable. A window with no resize control reports this, and "
          + "so does a full-screen one.")
    }
    let err = AXUIElementSetAttributeValue(element, attribute as CFString, value)
    if let problem = failure(
      for: err, doing: "Setting '\(handle)' \(what)", handle: handle, wrote: true)
    {
      throw problem
    }
  }

  /// Give an element the keyboard focus, and read it back.
  ///
  /// Raising a window is NOT this, and the difference is what makes a paste land
  /// somewhere else. `kAXRaiseAction` orders a window forward inside its
  /// application; the keystroke that follows goes wherever the focus actually
  /// is. `packages/mail` sets `focused` on the composer's web area for exactly
  /// this reason before pressing command-V.
  ///
  /// Read back for the same reason `setValue` is: settable is a claim about the
  /// API, not about the app. Returns whether the focus took, and never reports
  /// success on the strength of the write having been accepted.
  ///
  /// ## Which read back, though — and the bug that answered it
  ///
  /// Asking the element `AXFocused` is the obvious check and it is WRONG on the
  /// one control this verb was written for. MEASURED on Mail's composer web
  /// area, macOS 26.6, French layout: after a set that returns `.success`, the
  /// element's own `AXFocused` reads **false** for as long as it is polled — 24
  /// samples over 1.2 s, never flipping — while the application's
  /// `AXFocusedUIElement` is **that very element from the first read, +0 ms**.
  /// A command-V posted in that state lands in the composer.
  ///
  /// So the element's own flag is not slow, it is untrue, in the same family as
  /// the trap this file already records: reports itself settable and then does
  /// nothing. Here it accepts the focus, holds it, takes the keystrokes, and
  /// still answers no.
  ///
  /// The cost of believing it was not theoretical. `MailAxLane.paste` refuses to
  /// press command-V unless this returns true, so every native reply and forward
  /// came back `bodyVerified: false` — "Nothing landed in it" — while refusing
  /// to paste a body that would have gone in. The tool was wrong in the safe
  /// direction, which is why it survived a release: it under-reported a success
  /// rather than inventing one.
  ///
  /// The application's answer is authoritative because it is the same one the
  /// window server routes keystrokes by, so it cannot disagree with where a
  /// keystroke will land. The element's flag is still consulted as a fallback,
  /// for the case where the app element cannot be reached at all.
  static func focus(handle: String, scope: Scope) throws -> Bool {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    try announce(handle, lane: .accessibility)
    return try takeFocus(entry.element, in: entry.bundleId, handle: handle)
  }

  /// `focus`'s write and read-back, without its admission, for a caller that
  /// admits on its own terms (`typeInBackground`).
  private static func takeFocus(_ target: AXUIElement, in bundleId: String, handle: String)
    throws -> Bool
  {
    var settable: DarwinBoolean = false
    let check = AXUIElementIsAttributeSettable(
      target, kAXFocusedAttribute as CFString, &settable)
    if let problem = failure(for: check, doing: "Checking focus on '\(handle)'", handle: handle) {
      throw problem
    }
    guard settable.boolValue else {
      throw Failure.refused("That element cannot take the keyboard focus.")
    }

    let err = AXUIElementSetAttributeValue(
      target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    if let problem = failure(for: err, doing: "Focusing '\(handle)'", handle: handle, wrote: true) {
      throw problem
    }

    if holdsFocus(target, in: bundleId) { return true }

    var raw: AnyObject?
    let read = AXUIElementCopyAttributeValue(target, kAXFocusedAttribute as CFString, &raw)
    if read != .success { return false }
    return (raw as? Bool) ?? false
  }

  /// Does the application say this element is the one holding the keyboard?
  ///
  /// `CFEqual` rather than `==`: two `AXUIElement`s naming the same control are
  /// distinct objects, and reference equality answers no for a match.
  ///
  /// False when the application cannot be reached, which sends `focus` to the
  /// element's own flag rather than reporting a failure it did not establish.
  /// Asked of the element's own process, never looked up by bundle id, which
  /// another copy of the application shares.
  private static func holdsFocus(_ target: AXUIElement, in bundleId: String) -> Bool {
    var owner: pid_t = 0
    guard AXUIElementGetPid(target, &owner) == .success else { return false }
    var raw: AnyObject?
    let read = AXUIElementCopyAttributeValue(
      element(for: owner), kAXFocusedUIElementAttribute as CFString, &raw)
    guard read == .success, let focused = raw else { return false }
    return CFEqual(focused, target)
  }

  /// Make an application frontmost.
  ///
  /// Synthetic keyboard events are posted to the session and land in whatever is
  /// frontmost, so every `type` and `key` against a specific app has to be
  /// preceded by this or it types into someone else's window. It is a write in
  /// the sense that matters — it rearranges the user's screen — which is why it
  /// sits behind `allowWrites` with the rest of the driving verbs.
  ///
  /// `NSRunningApplication.activate()` rather than an AX action: there is no
  /// `AXRaise` on an application element, and the window-level raise above
  /// deliberately does something narrower. There is, however, a settable
  /// `AXFrontmost` on it, and this needs both.
  ///
  /// LaunchServices arbitrates `activate()`, and since macOS 14 it refuses a
  /// caller the user has not interacted with. This app is an `LSUIElement`
  /// broker that nobody ever clicks, so it is refused for EVERY target — not
  /// for want of a permission, and not because of anything about the target.
  /// MEASURED on macOS 26.6.2: `apple_desktop_activate` was refused for
  /// com.apple.mail and com.apple.finder alike, from Cupertino, while the same
  /// `activate()` on Mail from a command-line process launched seconds earlier
  /// returned true and moved the foreground. The difference is the caller.
  ///
  /// `.activateIgnoringOtherApps` is not the way out: it is deprecated since
  /// macOS 14 and the compiler is explicit that it "will have no effect".
  ///
  /// So when LaunchServices says no, ask Accessibility — a different subsystem,
  /// arbitrated differently, and the one this driver is built on top of anyway.
  /// MEASURED, same session: setting `AXFrontmost` raised Mail from behind
  /// VS Code with `err=0` in the moment after `activate()` had been refused.
  ///
  /// The answer is then read back off the window server rather than taken from
  /// either call's return value, because activation is asynchronous and a
  /// `true` that did not actually move the foreground is precisely how a
  /// synthetic keystroke ends up in somebody else's window.
  ///
  /// With `pid`, that copy, and the read-back asks for that process: with two
  /// copies of one application, the other one in front is not this one.
  static func activate(bundleId: String, pid: pid_t? = nil, scope: Scope) throws {
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    let running = try app(forBundleId: bundleId, pid: pid)
    // Before anything moves, so the person is warned or asked while their own
    // window is still in front. A no here means nothing was activated.
    try DrivingSession.admit(bundleId)
    // Not gated on `isTrusted`: activation is LaunchServices, not Accessibility,
    // and refusing it for want of a grant it does not use would be a confusing
    // lie. Scope still applies — it is this surface's bound, not the system's.
    let asked = running.activate()

    // Without the grant there is no second route to try and nothing to read the
    // truth back with, so the boolean is all there is. Unchanged behaviour for
    // a caller that never had Accessibility in the first place.
    guard isTrusted() else {
      guard asked else { throw Failure.refused("\(bundleId) refused to come to the front.") }
      DriveActivity.record(bundleId)
      return
    }

    if !asked {
      AXUIElementSetAttributeValue(
        element(for: Self.pid(of: running)), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    guard frontmostSettled(on: bundleId, pid: pid.map { _ in Self.pid(of: running) }) else {
      throw Failure.refused("\(bundleId) refused to come to the front.")
    }
    // Recorded only once the screen has actually changed. Announcing first put
    // "Cupertino is driving X" on screen for four seconds after a refusal that
    // told the caller X was not even running.
    DriveActivity.record(bundleId)
  }

  /// Wait for the window server to agree that `bundleId` is frontmost.
  ///
  /// Both routes above are asynchronous — about 105 ms, measured on the
  /// Simulator and recorded on `activateAndWait` below — so the call that asked
  /// for the foreground returns before the screen has it. This is the only
  /// place that decides whether activation happened.
  private static func frontmostSettled(
    on bundleId: String, pid: pid_t? = nil, timeout: TimeInterval = 2
  ) -> Bool {
    let settled = { pid.map { frontmostPid() == $0 } ?? (frontmostBundleId() == bundleId) }
    let started = Date()
    repeat {
      if settled() { return true }
      usleep(20_000)
    } while Date().timeIntervalSince(started) < timeout
    return settled()
  }

  /// Poll `holds` until it has answered yes for `stable` seconds running, or
  /// `timeout` has passed. A `stable` of zero returns at the first yes.
  static func holdsSteadily(
    for stable: TimeInterval, within timeout: TimeInterval, every poll: TimeInterval = 0.02,
    _ holds: () -> Bool
  ) -> Bool {
    let started = Date()
    var since: Date?
    while true {
      let now = Date()
      if holds() {
        let first = since ?? now
        since = first
        if now.timeIntervalSince(first) >= stable { return true }
      } else {
        since = nil
      }
      if now.timeIntervalSince(started) >= timeout { return false }
      usleep(useconds_t(poll * 1_000_000))
    }
  }

  /// How long an unanswered front read is given to clear before a post is refused.
  static let frontmostGrace: TimeInterval = 1

  /// What the front check found. `first` is the first read that did not name
  /// the target: nil when the read had no answer, else that bundle id.
  enum FrontCheck: Equatable {
    /// The first read named the target.
    case held
    /// The target held the front after a wait of `waited` seconds.
    case heldAfter(first: String?, waited: TimeInterval)
    /// Never held: `last` is the final read.
    case refused(first: String?, last: String?, waited: TimeInterval)
  }

  /// Whether `bundleId` is frontmost, as `read` (the window server) says,
  /// waiting a moment ONLY when the read did not name a real application.
  ///
  /// - A first read naming the target is taken at once, as it always was.
  /// - A read naming another REGULAR application (`isRegularApp`) refuses at
  ///   once, whether it is the first read or comes during a wait. That is
  ///   somebody's app in front, and waiting for the target to come back would
  ///   post into the app of a person who went and came back.
  /// - A read with no answer, or naming a background or helper process (WebKit's
  ///   WebContent, a view service), is read again for up to `grace`, and only
  ///   the target holding for 100 ms then counts, so a flicker never does.
  ///
  /// MEASURED, LIVE RUN 1 (2026-10-26, macOS 27): a forward's paste was refused
  /// as "Mail is no longer frontmost" while LaunchServices had Mail in front for
  /// the whole edit (SETFRONT Mail at 15:46:00.090, the next SETFRONT 14.8 s
  /// later, after the run had ended), a tenth of a second after this same read
  /// had said Mail, right after an activation and a focus change into a
  /// freshly opened web view. Which wrong answer it gave was not recorded; the
  /// slow path now logs it (`confirmFront`).
  static func checkFront(
    _ bundleId: String, grace: TimeInterval = frontmostGrace, read: () -> String?,
    isRegularApp: (String) -> Bool, every poll: TimeInterval = 0.02
  ) -> FrontCheck {
    let first = read()
    if first == bundleId { return .held }
    if let first, isRegularApp(first) { return .refused(first: first, last: first, waited: 0) }
    let started = Date()
    var since: Date?
    var last = first
    while true {
      usleep(useconds_t(poll * 1_000_000))
      let now = Date()
      let seen = read()
      last = seen
      let waited = now.timeIntervalSince(started)
      if seen == bundleId {
        let from = since ?? now
        since = from
        if now.timeIntervalSince(from) >= 0.1 { return .heldAfter(first: first, waited: waited) }
      } else {
        since = nil
        if let seen, isRegularApp(seen) {
          return .refused(first: first, last: seen, waited: waited)
        }
      }
      if waited >= grace { return .refused(first: first, last: last, waited: waited) }
    }
  }

  /// `checkFront` as a yes or no, for a gate with nothing else to re-check.
  static func frontmostHolds(
    _ bundleId: String, grace: TimeInterval = frontmostGrace, read: () -> String?,
    isRegularApp: (String) -> Bool
  ) -> Bool {
    if case .refused = checkFront(bundleId, grace: grace, read: read, isRegularApp: isRegularApp) {
      return false
    }
    return true
  }

  /// Whether a running application with this bundle id is an ordinary one, with
  /// a Dock icon and windows a person works in, rather than a helper process.
  static func isRegularApp(_ bundleId: String) -> Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).contains {
      $0.activationPolicy == .regular
    }
  }

  /// The check right before a post, for `announceSessionInput`. Throws unless
  /// the event may go out.
  ///
  /// After a WAIT, what held when the wait began is asked again: `stillDriving`
  /// (the person may have pressed Stop meanwhile) and `still`, the caller's own
  /// condition (the composer must still be Mail's focused window). Without them
  /// a wait would be a window in which a verb checked once posts into a state
  /// nobody checked.
  ///
  /// Every wait is logged through `log`, the first wrong read and how long it
  /// lasted, EVEN WHEN the post then goes ahead: a passing run is the evidence
  /// that the wait was needed, and nothing else would record it.
  static func confirmFront(
    _ who: String, grace: TimeInterval = frontmostGrace, read: () -> String?,
    isRegularApp: (String) -> Bool, still: () -> Bool, stillDriving: () throws -> Void,
    log: (String) -> Void
  ) throws {
    func named(_ seen: String?) -> String { seen.map { "\($0)" } ?? "no answer" }
    func ms(_ t: TimeInterval) -> Int { Int((t * 1000).rounded()) }
    switch checkFront(who, grace: grace, read: read, isRegularApp: isRegularApp) {
    case .held:
      return
    case .heldAfter(let first, let waited):
      let found =
        "front read for \(who) first answered \(named(first)); \(who) held the front after "
        + "\(ms(waited)) ms"
      do {
        try stillDriving()
      } catch {
        log(found + ", but driving was stopped meanwhile; refused")
        throw error
      }
      guard still() else {
        log(found + ", but the caller's target no longer held; refused")
        throw Failure.refused(
          "\(DrivingSession.appName(who)) was not reported in front at first (\(named(first))), "
            + "and by the time it was, \(ms(waited)) ms later, the window this was meant for no "
            + "longer had the focus, so nothing was posted.")
      }
      log(found + ", posting")
    case .refused(let first, let last, let waited):
      if waited > 0 {
        log(
          "front read for \(who) first answered \(named(first)), last \(named(last)), after "
            + "\(ms(waited)) ms; refused")
      }
      let seen =
        first.map { " Accessibility reported \(DrivingSession.appName($0)) (\($0)) in front" }
        ?? " Accessibility could not say which application was in front"
      let after =
        last == first
        ? "." : ", then \(last.map { "\(DrivingSession.appName($0)) (\($0))" } ?? "no answer")."
      throw Failure.refused(
        "\(DrivingSession.appName(who)) is no longer frontmost, so nothing was posted — the "
          + "event would have landed in whatever replaced it. Name the application with "
          + "'bundleId' and it is brought back to the front first." + seen + after)
    }
  }

  /// Where `confirmFront` logs: the app's Log pane, stderr, and the unified log
  /// under subsystem `io.mgcrea.cupertino`, category `front`, which outlives
  /// the process and is what a live run is read back from.
  static func frontLog(_ text: String) {
    hostLog("desktop", .info, text)
    frontLogger.notice("\(text, privacy: .public)")
  }

  private static let frontLogger = Logger(subsystem: "io.mgcrea.cupertino", category: "front")

  /// The application that holds the focus RIGHT NOW, asked of the window
  /// server through Accessibility rather than of `NSWorkspace`.
  ///
  /// `NSWorkspace.frontmostApplication` is fed by KVO and refreshes with the
  /// run loop, so a thread that has just called `activate()` reads the answer
  /// from before it — and a process with no run loop reads the answer from
  /// when it started. MEASURED, docs/simulator.md: six activation trials all
  /// reported "frontmost after 0.0 ms" because the value never moved. The
  /// system-wide element's focused application is the window server's own
  /// answer, and it is where a synthetic keystroke is about to land.
  ///
  /// Nil without a grant, which is an answer: the caller cannot post anyway.
  static func frontmostBundleId() -> String? {
    frontmostPid().flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
  }

  /// The process behind `frontmostBundleId`: which copy is in front, when two
  /// copies of one application run.
  static func frontmostPid() -> pid_t? {
    var raw: AnyObject?
    let systemWide = AXUIElementCreateSystemWide()
    guard
      AXUIElementCopyAttributeValue(
        systemWide, kAXFocusedApplicationAttribute as CFString, &raw) == .success,
      let focused = raw
    else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(focused as! AXUIElement, &pid) == .success else { return nil }
    return pid
  }

  /// `activate`, then WAIT until the window server agrees.
  ///
  /// Activation is asynchronous, and a click posted in the same millisecond
  /// lands in whatever was in front before — measured on the Simulator, where
  /// a click before activation reached nothing and a click after it opened
  /// the row it was aimed at. About 105 ms on every trial. Returns whether the
  /// application became frontmost within `timeout`; a caller that posts
  /// anyway on `false` is typing into somebody else's window.
  static func activateAndWait(bundleId: String, scope: Scope, timeout: TimeInterval = 2)
    throws -> Bool
  {
    // Scope before the early return. It used to come after, inside `activate`,
    // so an application outside this surface's reach passed unrefused whenever
    // it happened to be in front — and the caller then posted into it.
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    // The grant before anything else moves. Every caller of this posts input
    // next, which needs Accessibility, and so does the read-back below: without
    // it `frontmostBundleId` answers nil whatever is in front. Ungated, a call
    // with no grant opened a session — card, countdown — activated the app,
    // waited two seconds and then blamed the APPLICATION for not coming to the
    // front. `activate` itself stays ungated; it is LaunchServices, see there.
    guard isTrusted() else { throw Failure.notTrusted }
    // Admitted before the early return and after the lookup. Before, because
    // the application already being in front does not mean nobody is typing
    // into it. After, because a countdown for an application that is not
    // running warns somebody about nothing and then fails anyway — and a
    // refused verb must put nothing on screen.
    _ = try app(forBundleId: bundleId)
    try DrivingSession.admit(bundleId)
    if frontmostBundleId() == bundleId { return true }
    try activate(bundleId: bundleId, scope: scope)
    let started = Date()
    while Date().timeIntervalSince(started) < timeout {
      if frontmostBundleId() == bundleId { return true }
      usleep(20_000)
    }
    return frontmostBundleId() == bundleId
  }

  /// Bring back the application the person was using before a driving session.
  ///
  /// The two routes `activate` takes, and the same read-back, but with no
  /// admission and no notice: this is the end of driving, not more of it.
  ///
  /// **Not scope-checked, on purpose.** Scope bounds what an AGENT may reach, and
  /// no agent chose this application. `DrivingSession` read it off the window
  /// server when the session opened, so it is whatever the person had in front,
  /// which is very often an editor outside the brokered set. Refusing to give
  /// that back would leave the driven app in front, which is the complaint this
  /// exists to answer.
  ///
  /// Returns whether it actually came to the front. Given one second rather
  /// than two: nothing is waiting to post into it.
  static func handBack(to bundleId: String) -> Bool { handBack(to: bundleId, pid: nil) }

  /// `handBack(to:)` for one copy: `pid` names it when several share the
  /// bundle id. Without it, an application with several copies is not handed
  /// back to, since which one the person was in is not known.
  static func handBack(to bundleId: String, pid: pid_t?) -> Bool {
    // A copy that has quit since leaves the bundle id, which is right when
    // one copy is left.
    guard
      let running = (try? app(forBundleId: bundleId, pid: pid))
        ?? (pid == nil ? nil : try? app(forBundleId: bundleId))
    else { return false }
    let asked = running.activate()
    guard isTrusted() else { return asked }
    if !asked {
      AXUIElementSetAttributeValue(
        element(for: Self.pid(of: running)), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    return frontmostSettled(on: bundleId, pid: pid.map { _ in Self.pid(of: running) }, timeout: 1)
  }

  // ─── launching ─────────────────────────────────────────────────────────────

  /// What `launch` did.
  struct Launched {
    /// False when the application was already running, and nothing was done.
    let launched: Bool
    /// It finished launching and its application element answered within the
    /// wait. Without the Accessibility grant, finished launching is all of it.
    var ready = false
    /// Nil without the grant, which is the only way to count them.
    var windows: Int?
    /// It came to the front although it was started with `activates = false`.
    var tookFront = false
    /// And the application in front before it was given the front back.
    var handedBack = false
    /// The process it started, for a driving channel to be trusted by.
    var pid: pid_t?
    /// Where the copy already running lives, when nothing was started.
    var runningAt: String?
    /// And its process. Both nil when several copies run, since naming one of
    /// them would be a guess; `runningCopies` says how many.
    var runningPid: pid_t?
    var runningCopies = 0
    /// It was started as a new instance beside other copies of the same
    /// application, which only a driving channel makes worth having.
    var besideOthers = false
    /// What `startedByLaunch` checks `pid` against: when the launch began,
    /// the copies running before it, and the bundle it opened.
    var launchStarted: Date?
    var copiesBefore: Set<pid_t> = []
    var openedPath: String?
  }

  /// The bundle identifier of the application at `path`, which a launch by path
  /// is scope-checked by: a path names a copy, never a way round the reach.
  static func bundleId(atPath path: String) throws -> String {
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) else {
      throw Failure.refused("No application at \(path).")
    }
    let url = URL(fileURLWithPath: path)
    guard isFolder.boolValue, url.pathExtension == "app",
      let id = Bundle(url: url)?.bundleIdentifier
    else { throw Failure.refused("\(path) is not an application bundle.") }
    return id
  }

  /// Start an application that is not running, behind whatever is in front.
  ///
  /// Scope first, before LaunchServices is even asked, so an application out of
  /// reach is refused without anything learning whether it is installed. A
  /// running application is left alone and answers `launched: false`, which
  /// keeps the verb as safe to repeat as `activate`.
  ///
  /// **No admission.** Nothing is typed or clicked, so there is nobody to warn
  /// about input: the notice is the `.launching` one a Notes write lights when
  /// it starts Notes, and for the same reason. Bringing the application forward
  /// afterwards is `activate`, which admits as it always has.
  ///
  /// **A bundle id and nothing else.** No arguments, documents or URLs: opening
  /// a URL or a document is a different power, and an application given one
  /// does whatever its handler does with it.
  ///
  /// Blocks for up to `timeout`, so it runs on a connection's own thread like
  /// every other verb here.
  ///
  /// `path` starts that copy rather than the one Launch Services would pick: an App
  /// Store app's Debug build shares its bundle identifier with the installed copy,
  /// so a launch by bundle id can start the one without a driving channel.
  ///
  /// `beside` starts it while other copies run, a new instance, and is refused
  /// only by a copy already running from that same path: a repeat is then as
  /// safe as it was. Every verb after it names the copy by its `pid`.
  static func launch(
    bundleId: String, path: String? = nil, scope: Scope, timeout: TimeInterval = 10,
    arguments: [String] = [], beside: Bool = false
  ) throws -> Launched {
    guard inScope(bundleId, scope: scope) else { throw Failure.outOfScope(bundleId) }
    // Asked of Launch Services directly: `NSWorkspace.runningApplications` is kept
    // current by the main run loop, and from a thread or a process without one it
    // missed a copy started a moment earlier, which then got a second launch.
    let running = copies(of: bundleId)
    let wanted = path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    let blocking =
      beside
      ? running.first { $0.bundleURL?.resolvingSymlinksInPath().path == wanted }
      : running.first
    if let blocking {
      var already = Launched(launched: false)
      already.runningCopies = beside ? 1 : running.count
      if already.runningCopies == 1 {
        already.runningAt = blocking.bundleURL?.path
        already.runningPid = pid(of: blocking)
      }
      return already
    }
    let url: URL
    if let path {
      url = URL(fileURLWithPath: path)
    } else if let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
      url = installed
    } else {
      throw Failure.refused("No application with bundle identifier '\(bundleId)' is installed.")
    }
    // Starting it would stop at Gatekeeper's "downloaded from the Internet"
    // dialog, in front of the person, about an application they never opened.
    // `promptsUserIfNeeded = false` below is the system's own guard against the
    // same thing; this one refuses with a reason instead of an opaque error.
    if awaitsFirstOpen(url) {
      throw Failure.refused(
        "\(url.deletingPathExtension().lastPathComponent) has never been opened on this Mac, so "
          + "starting it would put a Gatekeeper dialog in front of the person. Ask them to open "
          + "it once themselves.")
    }

    // The window server's answer, else LaunchServices'. MEASURED 2026-10-30: the
    // first read in a fresh process came back nil with VS Code in front, and
    // without a "before" there is nothing to hand back to. The app's main run
    // loop keeps `frontmostApplication` current enough for a fallback.
    let before = frontmostBundleId() ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let beforePid = frontmostPid()
    let config = NSWorkspace.OpenConfiguration()
    config.activates = false
    config.addsToRecentItems = false
    config.promptsUserIfNeeded = false
    config.arguments = arguments
    // Without it, opening an application that is running hands back the copy
    // already there.
    config.createsNewApplicationInstance = beside && !running.isEmpty
    let launchStarted = Date()
    let done = DispatchSemaphore(value: 0)
    let box = ResultBox<pid_t?>()
    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
      box.result = error.map { .failure($0) } ?? .success(app?.processIdentifier)
      done.signal()
    }
    let deadline = Date().addingTimeInterval(timeout)
    if done.wait(timeout: .now() + timeout) == .timedOut {
      throw Failure.busy("Starting \(bundleId)")
    }
    if case .failure(let error) = box.result {
      throw Failure.refused("\(bundleId) did not start: \(error.localizedDescription)")
    }
    // Once it is known to have started, so a refusal lights nothing. The
    // completion fires when the application registers, which is before its
    // first window, so the notice is still up first.
    DriveActivity.inform(bundleId, .launching)

    // Registered as running and ready to be read are different moments, and the
    // completion above reports only the first. Polled rather than slept, for the
    // reason `Permissions.launchAndRequestAutomation` gives: a cold launch off a
    // slow disk is much slower than a warm one.
    var result = Launched(launched: true)
    if case .success(let pid) = box.result { result.pid = pid }
    result.besideOthers = config.createsNewApplicationInstance
    result.launchStarted = launchStarted
    result.copiesBefore = Set(running.map { pid(of: $0) })
    result.openedPath = url.path
    var readyAt: Date?
    // By the pid it started when there is one: beside another copy, a lookup
    // by bundle id is ambiguous.
    let started = { () -> NSRunningApplication? in
      if let pid = result.pid { return NSRunningApplication(processIdentifier: pid) }
      return try? app(forBundleId: bundleId)
    }
    while Date() < deadline {
      if let running = started(), running.isFinishedLaunching {
        if !isTrusted() {
          result.ready = true
          break
        }
        if let count = windowCount(pid: pid(of: running)) {
          result.ready = true
          result.windows = count
          readyAt = readyAt ?? Date()
          // Most applications answer with no window a moment before their first
          // one appears. Waited for briefly, since some never open one at all.
          if count > 0 || Date().timeIntervalSince(readyAt!) > launchWindowGrace { break }
        }
      }
      usleep(50_000)
    }

    // Some applications take the front whatever they were asked. The person did
    // not choose that, so it goes back to whatever they had, the way a driving
    // session hands back when it ends.
    // Beside another copy, the person may be in that copy: same bundle id,
    // another process, and the front goes back to that process.
    let inFront = result.pid.map { frontmostPid() == $0 } ?? (frontmostBundleId() == bundleId)
    if let before, inFront, before != bundleId || (beforePid != nil && beforePid != result.pid) {
      result.tookFront = true
      // `handBack(to:pid:)` falls back to the bundle id if that process quit.
      result.handedBack = handBack(to: before, pid: beforePid)
    }
    return result
  }

  /// Whether `pid` is the process this launch started, and not only the pid
  /// Launch Services handed back: a real pid, none of the copies running
  /// before the launch, started no earlier than it, from the bundle it
  /// opened.
  ///
  /// What it guards is a force-quit, and a channel believed. Launch Services
  /// handing back a copy already running despite `createsNewApplicationInstance`,
  /// or the started copy dying and its pid going to another process before
  /// the quit, would otherwise point both at a process the person owns. Neither
  /// has been seen; a wrong quit is the worst this surface can do.
  static func startedByLaunch(
    pid: pid_t, processStart: Date?, bundlePath: String?, launchStarted: Date,
    copiesBefore: Set<pid_t>, path: String
  ) -> Bool {
    guard pid > 0, !copiesBefore.contains(pid), let processStart, let bundlePath else {
      return false
    }
    let resolved = { (path: String) in URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    return processStart >= launchStarted && resolved(bundlePath) == resolved(path)
  }

  /// `startedByLaunch` for what `launch` answered, read off the running process.
  static func startedByLaunch(_ launched: Launched) -> Bool {
    guard let pid = launched.pid, let launchStarted = launched.launchStarted,
      let path = launched.openedPath
    else { return false }
    return startedByLaunch(
      pid: pid, processStart: processStart(pid),
      bundlePath: NSRunningApplication(processIdentifier: pid)?.bundleURL?.path,
      launchStarted: launchStarted, copiesBefore: launched.copiesBefore, path: path)
  }

  /// When the kernel started `pid`, to the microsecond. Not
  /// `NSRunningApplication.launchDate`, which is nil for an application
  /// Launch Services did not launch.
  static func processStart(_ pid: pid_t) -> Date? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return Date(
      timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
  }

  enum QuitOutcome: Equatable {
    /// It is gone.
    case quit
    /// It was asked to quit and is still running.
    case askedToQuit
    /// It could not be vouched for as the process the launch started, so
    /// nothing was sent to it.
    case notConfirmed
  }

  /// Quit a process `launch` just started, which holds nothing of the
  /// person's yet: asked first, then forced after two seconds.
  ///
  /// `vouches` (`startedByLaunch`) is asked again just before each of the
  /// two, not only when the launch answered: the channel's wait runs between
  /// the two, and a copy that died in it could have left its pid to a process
  /// the person owns. A wrong quit is the worst this surface can do.
  static func quitLaunched(
    _ launched: Launched, vouches: (Launched) -> Bool = startedByLaunch
  ) -> QuitOutcome {
    guard let pid = launched.pid, vouches(launched) else { return .notConfirmed }
    guard let app = NSRunningApplication(processIdentifier: pid) else {
      return AppChannel.isRunning(pid) ? .notConfirmed : .quit
    }
    app.terminate()
    let deadline = Date().addingTimeInterval(2)
    while !app.isTerminated && AppChannel.isRunning(pid) && Date() < deadline { usleep(50_000) }
    if !app.isTerminated && AppChannel.isRunning(pid) {
      guard vouches(launched) else { return .askedToQuit }
      app.forceTerminate()
      usleep(200_000)
    }
    return AppChannel.isRunning(pid) ? .askedToQuit : .quit
  }

  /// How long a launched application that answers with no window is given to
  /// open one before `launch` reports it as it is.
  static let launchWindowGrace: TimeInterval = 2

  private static func windowCount(pid: pid_t) -> Int? {
    var raw: AnyObject?
    guard
      AXUIElementCopyAttributeValue(element(for: pid), kAXWindowsAttribute as CFString, &raw)
        == .success
    else { return nil }
    return (raw as? [AXUIElement])?.count ?? 0
  }

  /// Whether starting the bundle at `url` would stop at Gatekeeper's first-open
  /// dialog: it carries a quarantine flag nobody has approved.
  static func awaitsFirstOpen(_ url: URL) -> Bool {
    let name = "com.apple.quarantine"
    let size = getxattr(url.path, name, nil, 0, 0, 0)
    guard size > 0 else { return false }
    var buffer = [UInt8](repeating: 0, count: size)
    guard getxattr(url.path, name, &buffer, size, 0, 0) == size else { return true }
    return quarantineAwaitsApproval(String(decoding: buffer, as: UTF8.self))
  }

  /// The flags are the first field, in hex; 0x0040 is set once the person has
  /// approved the first open. Its presence alone says nothing: MEASURED
  /// 2026-10-30 on this Mac, 19 applications in /Applications carried the
  /// attribute, 18 of them with 0x0040 (`01c1`, `01c3`, `03c1`) and only the
  /// one never opened without it (`0181`). An unreadable value counts as
  /// awaiting approval, since the cost of a wrong yes is a dialog in front of
  /// somebody.
  static func quarantineAwaitsApproval(_ value: String) -> Bool {
    guard let flags = UInt32(value.prefix(while: { $0 != ";" }), radix: 16) else { return true }
    return flags & 0x0040 == 0
  }

  /// Type by KEY CODE, one character at a time, resolved against the layout
  /// the Mac is actually using.
  ///
  /// `type(text:)` puts the unicode string on one event, which every Mac
  /// application reads. The Simulator does not: it forwards the HID key code
  /// to the device and ignores the string — MEASURED, docs/simulator.md: the
  /// string "acc" on virtual key 0 arrived in Settings' search field as a
  /// single "Q", which is key 0 on the AZERTY layout it was typed from. So a
  /// simulated device is typed into the way a person types, one key at a
  /// time, with shift where the layout puts the character on shift.
  ///
  /// Returns the characters this layout has no key for, so the caller can say
  /// which part of the text did not arrive rather than reporting a success it
  /// did not have. Nothing is posted for those characters.
  static func typeByKeyCodes(_ text: String, scope: Scope, announcing target: String? = nil) throws
    -> [Character]
  {
    guard isTrusted() else { throw Failure.notTrusted }
    let source = CGEventSource(stateID: .hidSystemState)
    var unmapped: [Character] = []
    var events: [(CGEvent, CGEvent)] = []
    for character in text {
      // The exact character, shift included — see `strokes(layout:)` for the
      // uppercase guess this replaced and what it typed on AZERTY.
      guard let stroke = stroke(for: character) else {
        unmapped.append(character)
        continue
      }
      guard
        let down = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: stroke.code, keyDown: false)
      else { throw Failure.refused("Could not synthesise typing.") }
      if !stroke.flags.isEmpty {
        down.flags = stroke.flags
        up.flags = stroke.flags
      }
      events.append((down, up))
    }
    guard !events.isEmpty else { return unmapped }
    let who = try announceSessionInput(target, scope: scope)
    for (down, up) in events {
      // Between keys, never between a key's down and its up.
      try DrivingSession.checkStillDriving(who)
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
      // A device keyboard drops keys that arrive faster than a person could
      // press them; 20 ms a key is well inside what a typist manages.
      usleep(20_000)
    }
    DriveActivity.postedInput()
    return unmapped
  }

  /// Read ONE named attribute off an element.
  ///
  /// The tree carries a fixed field set, chosen because it is what a driver
  /// needs to address a control. Verifying a write often needs one more:
  /// `packages/mail` confirms its quote strip by reading `AXBlockQuoteLevel`,
  /// which is meaningless to every other caller and would be dead weight on
  /// every node of every walk.
  ///
  /// **`attributeUnsupported` and `noValue` return nil rather than throwing**,
  /// which is the rule the census in docs/desktop.md established: a healthy
  /// 13,960-node walk produced 19,903 of the first and 12,893 of the second, so
  /// they outnumber the nodes and are structural rather than failures. An
  /// element that does not carry the attribute is an answer.
  static func attribute(handle: String, name: String, scope: Scope) throws -> Any? {
    guard isTrusted() else { throw Failure.notTrusted }
    let element = try resolve(handle, scope: scope)

    var raw: AnyObject?
    let err = AXUIElementCopyAttributeValue(element, name as CFString, &raw)
    if err == .attributeUnsupported || err == .noValue { return nil }
    if let problem = failure(for: err, doing: "Reading \(name) of '\(handle)'", handle: handle) {
      throw problem
    }

    return scalar(raw)
  }

  /// Tell the app that something on somebody's screen is being driven.
  ///
  /// Here rather than in `DesktopServer` so a driving verb added later cannot
  /// forget to do it, and keyed off the HANDLE because that is what every verb
  /// already has — the handle store knows which application it came from, so
  /// nothing has to be threaded through.
  ///
  /// Fire-and-forget onto the main actor: this sits on the path of a press, and
  /// a press that waited for a menu bar icon to redraw would be a worse trade
  /// than no icon at all.
  ///
  /// Admission first. `DrivingSession.admit` is where the person is warned or
  /// asked before the first verb of a session, and it throws when they said no,
  /// so the verb that called this never acts.
  ///
  /// A handle that is gone by now is a refusal, not a skip. Every caller
  /// resolved it a moment ago, so this only bites when the store evicted it in
  /// between — and returning quietly there let the verb act with no admission
  /// at all, which is failing open on the one check that asks the person.
  ///
  /// `lane` is how the verb reaches the app once admitted. `.accessibility`
  /// is for a verb that only performs an action or writes an attribute, and
  /// into an app behind the person's it is background, with no countdown, and
  /// leaves the card blue (`DrivingPolicy.leavesInputAlone`). By process, so the
  /// copy behind the person's own copy of the app is behind. Verbs that move or
  /// raise a window, or open a menu that then takes the keyboard while it is
  /// open, stay on the session lane.
  private static func announce(_ handle: String, lane: DrivingPolicy.Lane = .session) throws {
    guard let bundleId = handles.get(handle)?.bundleId else {
      throw Failure.staleHandle(handle)
    }
    try announce(bundleId, pid: process(ofHandle: handle), lane: lane)
  }

  /// The same, for a verb that names its application rather than a handle.
  private static func announce(_ bundleId: String, pid: pid_t?, lane: DrivingPolicy.Lane) throws {
    let behind =
      lane != .session
      && pid.map { DrivingPolicy.isBackground(target: $0, frontmost: frontmostPid()) }
        ?? false
    let alone = DrivingPolicy.leavesInputAlone(lane, behind: behind)
    try DrivingSession.admit(bundleId, pid: pid, background: alone, leavesInputAlone: alone)
    DriveActivity.record(bundleId, leavesInputAlone: alone)
  }

  /// The same notice, for the verbs that address the SESSION rather than an
  /// element: `click`, `type` and `key`.
  ///
  /// These three lit nothing at all, which was exactly backwards. They are the
  /// most invasive things here — a click lands at a screen point and a keystroke
  /// goes to whatever is frontmost, so they are the verbs that actually collide
  /// with the person at the keyboard, and they were the only ones that did it
  /// silently. They were skipped because they take no bundle id to report.
  ///
  /// The frontmost application IS the honest answer: it is where the event is
  /// about to land. Read on this thread rather than hopped to the main actor,
  /// because `NSWorkspace.frontmostApplication` is safe to read from anywhere
  /// and a press that waited on the UI would be the worse trade this file
  /// already refuses elsewhere.
  ///
  /// `target` is for a caller that knows better than the frontmost read: the
  /// simulator surface posts into a window it has just activated, and the
  /// notice should name the Simulator rather than whatever `NSWorkspace` still
  /// reports as frontmost in the same millisecond.
  ///
  /// **The scope check lives here, for every session verb.** It used to live
  /// only in `activateAndWait`, which a caller reached by naming a target — so
  /// a `type` that named none admitted whatever was in front, and with the
  /// default reach `{"text": "rm -rf ~\n"}` went into Terminal if Terminal was
  /// frontmost. The lent channel had the same hole under its one-app scope.
  /// Checked BEFORE admission, so a card never names an application this
  /// surface may not touch, and read off the window server rather than
  /// `NSWorkspace`, because that is where the event is about to land.
  ///
  /// And again AFTER: admission can hold the verb for a countdown, which is
  /// exactly when the person is at the keyboard and may switch applications.
  /// What was admitted must still be in front when the event goes out.
  ///
  /// Returns the application it admitted, for a verb that posts in several
  /// steps and has to check between them that it still holds the screen.
  @discardableResult
  private static func announceSessionInput(
    _ target: String?, scope: Scope, still: (() -> Bool)? = nil
  ) throws -> String {
    let who: String
    if let target {
      guard scope.admits(target) else { throw Failure.outOfScope(target) }
      who = target
    } else {
      who = try frontmostInReach(scope)
    }
    try DrivingSession.admit(who)
    // Waits only for a read that named no regular application, and re-checks
    // Stop and the caller's own condition after any wait: see `confirmFront`.
    // Only a yes posts.
    try confirmFront(
      who, read: frontmostBundleId, isRegularApp: isRegularApp, still: still ?? { true },
      stillDriving: { try DrivingSession.checkStillDriving(who) }, log: frontLog)
    DriveActivity.record(who)
    return who
  }

  /// The frontmost application, refused unless `scope` admits it.
  ///
  /// For a session verb that names no target, where the frontmost application
  /// IS the target. Split from the read so `desktop-check` can pin the refusal
  /// without a grant and without anything in front.
  static func frontmostInReach(_ scope: Scope) throws -> String {
    // Without a grant the read below is nil, and "could not tell" would hide
    // the reason that matters.
    guard isTrusted() else { throw Failure.notTrusted }
    return try sessionReach(frontmost: frontmostBundleId(), scope: scope)
  }

  static func sessionReach(frontmost: String?, scope: Scope) throws -> String {
    guard let frontmost else {
      throw Failure.refused(
        "Cupertino could not tell which application is frontmost, so nothing was posted. Pass "
          + "'bundleId' (or a 'handle' from that application) to name where this is meant to go.")
    }
    guard scope.admits(frontmost) else {
      let why =
        Scope.isCupertino(frontmost)
        ? "no surface drives Cupertino itself"
        : "this surface reaches \(scope.described) and not it"
      throw Failure.refused(
        "\(DrivingSession.appName(frontmost)) (\(frontmost)) is frontmost and \(why), so nothing "
          + "was posted. Pass 'bundleId' (or a 'handle' from that application) to name where "
          + "this is meant to go; it is brought to the front first.")
    }
    return frontmost
  }

  /// Whether a click or a sweep at `point` lands on one of `bundleId`'s windows.
  ///
  /// Bringing an application forward does not put it under a point. A click
  /// goes to whichever window is on top THERE, and naming Mail then clicking
  /// where Terminal sits clicked Terminal — with a notice that said Mail.
  ///
  /// `CGWindowListCopyWindowInfo` for `DrivingOverlay.screenShowing`'s reasons:
  /// no handle, no AX round trip, and its bounds are already in the top-left
  /// space a click is posted in. Walked front to back. The first window under
  /// the point that belongs to the application answers yes; a NORMAL window
  /// (layer 0) of anybody else above it answers no, because that is what the
  /// click would hit. Higher layers — the menu bar, the Dock, a notice — are
  /// stepped over rather than trusted either way: the list cannot say whether
  /// they take clicks, and refusing on every one would refuse most of the screen.
  static func pointOnWindow(of bundleId: String, at point: CGPoint) -> Bool {
    let pids = Set(
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).map(pid(of:)))
    guard !pids.isEmpty,
      let listed = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return false }
    for window in listed {
      guard let raw = window[kCGWindowBounds as String] as? [String: Any],
        let rect = CGRect(dictionaryRepresentation: raw as CFDictionary),
        rect.contains(point)
      else { continue }
      if let owner = window[kCGWindowOwnerPID as String] as? pid_t, pids.contains(owner) {
        return true
      }
      if (window[kCGWindowLayer as String] as? Int) == 0 { return false }
    }
    return false
  }

  // ─── the other direction: what the PERSON is doing ─────────────────────────

  /// Seconds since a human last touched this machine.
  ///
  /// The counterpart to the synthetic input below: that is what this app posts,
  /// this is what somebody else did. Needed because driving an interface is the
  /// one thing here that COMPETES with the user — a keystroke goes to whatever
  /// is frontmost and a click goes to a screen point, so a person typing during
  /// a sequence does not slow it down, it corrupts it.
  ///
  /// The value is a duration rather than a flag so a caller can compare it
  /// against how long its own sequence took: a sequence that ran for five
  /// seconds and finds two seconds since the last input knows the input landed
  /// INSIDE it. That comparison is the whole point — an absolute "is the user
  /// active" reading cannot distinguish before from during.
  ///
  /// `combinedSessionState` rather than `hidSystemState`, so events synthesised
  /// by other software count too: something else driving the machine disturbs a
  /// sequence exactly as a person does.
  ///
  /// **Needs no permission.** It reports WHEN, never what — no key, no
  /// position, no content — which is why it can be read on a machine that has
  /// granted nothing, and why it is registered as a read rather than gated.
  static func secondsSinceUserInput() -> Double {
    // `~0` is the documented "any event type" wildcard for this call.
    guard let any = CGEventType(rawValue: ~0) else { return .infinity }
    return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
  }

  // ─── synthetic input, for what AX cannot express ───────────────────────────

  /// `CGEvent` posting rides the SAME Accessibility grant as everything above —
  /// there is no separate TCC service for it, and constructing an event needs no
  /// permission at all. Only posting does.
  ///
  /// This is the fallback, not the default. A click at a point is what a driver
  /// does when an element offers no action; it is not how a driver should
  /// normally reach a control.
  /// One constructor for every synthetic mouse event below.
  ///
  /// `click`, `drag` and `hover` agree on the two things that are easy to get
  /// wrong separately: the `.hidSystemState` source, and a point in the SAME
  /// top-left global space `frame` reports — see the origin note there. The
  /// source is passed in rather than made here so one sequence's events all
  /// come from one source, as `drag` has always built them.
  private static func mouseEvent(
    _ type: CGEventType, at point: CGPoint, from source: CGEventSource?, doing what: String,
    button: CGMouseButton = .left
  ) throws -> CGEvent {
    guard
      let made = CGEvent(
        mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button)
    else { throw Failure.refused("Could not synthesise \(what).") }
    return made
  }

  /// Which button a `click` presses.
  ///
  /// The right button is for what `showMenu` cannot reach: a context menu drawn
  /// by a view that is not an accessibility element at all. Calque's plan canvas
  /// is one — its walls and dimensions carry a right-click menu
  /// (`PlanCanvasView.menu(for:)`) and the canvas has no element to ask for it.
  enum MouseButton: String, CaseIterable {
    case left, right

    var events: (down: CGEventType, up: CGEventType, button: CGMouseButton) {
      switch self {
      case .left: return (.leftMouseDown, .leftMouseUp, .left)
      case .right: return (.rightMouseDown, .rightMouseUp, .right)
      }
    }
  }

  /// Refuses a pointer event at `point` when it is on Cupertino's Shell window or one of the
  /// sheets that lower its bar (`ShellPanels`). Those sit above every other window, and
  /// `pointOnWindow` steps over higher levels, so a point checked as "on" the named app's window
  /// can be on Run once. No surface clicks the window where a person decides whether a script
  /// runs. Asked first by `click` and `drag`, before the grant, so `desktop-check` can pin it.
  static func refuseUnderShellPanel(_ point: CGPoint) throws {
    guard ShellPanels.covers(point) else { return }
    throw Failure.refused(
      "(\(Int(point.x)), \(Int(point.y))) is on Cupertino's Shell window, so nothing was "
        + "posted. No surface clicks the window where a person decides whether a script runs; "
        + "wait for them to answer it.")
  }

  /// The presses and releases of `count` clicks in a row at `point`, each pair
  /// carrying its place in the run as its click state: 1, then 2 for a double
  /// click, 3 for a triple. That field, not the timing, is what an application
  /// reads as `NSEvent.clickCount`.
  ///
  /// All built before any is posted, so a failure to synthesise one cannot
  /// leave the button held down — the property `drag` states below.
  static func clickEvents(
    at point: CGPoint, button: MouseButton, count: Int, source: CGEventSource? = nil
  ) throws -> [CGEvent] {
    let kind = button.events
    return try (1...max(1, count)).flatMap { n -> [CGEvent] in
      let pair = [
        try mouseEvent(kind.down, at: point, from: source, doing: "a click", button: kind.button),
        try mouseEvent(kind.up, at: point, from: source, doing: "a click", button: kind.button),
      ]
      for event in pair { event.setIntegerValueField(.mouseEventClickState, value: Int64(n)) }
      return pair
    }
  }

  /// `count` is 1 to 3, which `apple_desktop_click` checks before this.
  static func click(
    x: Double, y: Double, button: MouseButton = .left, count: Int = 1, scope: Scope,
    announcing target: String? = nil
  ) throws {
    try refuseUnderShellPanel(CGPoint(x: x, y: y))
    guard isTrusted() else { throw Failure.notTrusted }
    let events = try clickEvents(
      at: CGPoint(x: x, y: y), button: button, count: count,
      source: CGEventSource(stateID: .hidSystemState))
    try announceSessionInput(target, scope: scope)
    DrivingOverlay.postingPointer {
      for event in events { event.post(tap: .cghidEventTap) }
    }
    DriveActivity.postedInput()
  }

  /// Press, move along the segment, release.
  ///
  /// Interpolated `leftMouseDragged` events at ~60 Hz, so whatever is under
  /// the pointer sees a pan with a velocity rather than a jump. Written for the
  /// simulator surface, where the Simulator turns a mouse drag into a touch
  /// pan — MEASURED, docs/simulator.md: a 400-point drag over 400 ms scrolled
  /// Settings' root list a full screen, and the same drag over 120 ms did too.
  /// The duration is honoured as wall-clock, so a caller asking for a fling
  /// gets fewer, faster steps rather than the same steps spaced closer.
  static func drag(
    from: CGPoint, to: CGPoint, durationMs: Int, scope: Scope, announcing target: String? = nil
  ) throws {
    // Both ends: a press or a release on the Shell window is a click on it.
    try refuseUnderShellPanel(from)
    try refuseUnderShellPanel(to)
    guard isTrusted() else { throw Failure.notTrusted }
    let source = CGEventSource(stateID: .hidSystemState)
    func event(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
      try mouseEvent(type, at: point, from: source, doing: "a drag")
    }
    let steps = max(2, durationMs / 16)
    let moved = try event(.mouseMoved, at: from)
    let down = try event(.leftMouseDown, at: from)
    var drags: [CGEvent] = []
    for step in 1...steps {
      let t = Double(step) / Double(steps)
      drags.append(
        try event(
          .leftMouseDragged,
          at: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)))
    }
    let up = try event(.leftMouseUp, at: to)
    // Every event is built before the first is posted, so a failure to
    // synthesise one cannot leave the button held down.
    try announceSessionInput(target, scope: scope)
    // Not cut short by a Stop, unlike `hover` and `type`: leaving here between
    // the down and the up would leave the button held, and a drag is over in
    // well under a second.
    DrivingOverlay.postingPointer {
      moved.post(tap: .cghidEventTap)
      down.post(tap: .cghidEventTap)
      let pause = UInt32(max(1, durationMs * 1000 / steps))
      for drag in drags {
        drag.post(tap: .cghidEventTap)
        usleep(pause)
      }
      up.post(tap: .cghidEventTap)
    }
    DriveActivity.postedInput()
  }

  // ─── hover, which is not a click without the button ────────────────────────

  /// Where the pointer is now, in the same top-left global space `frame`
  /// reports and `click` posts into.
  ///
  /// `CGEvent(source: nil)?.location` answers there already.
  /// `NSEvent.mouseLocation` does NOT — it is bottom-left, and mixing the two is
  /// the origin flip this file warns about above: it puts a sweep on the wrong
  /// half of the screen while every number still looks plausible.
  static func cursorLocation() -> CGPoint {
    CGEvent(source: nil)?.location ?? .zero
  }

  /// The live centre of a handle's element, re-read at call time.
  ///
  /// The point in a `ui_tree` answer was true when the walk ran. A window that
  /// has moved since — and one being driven moves often — leaves every one of
  /// those points aimed at bare desktop, where a hover MISSES IN SILENCE: there
  /// is no control to fail to press and nothing to report, just a readout that
  /// never appears. Re-reading the frame is what makes the handle form worth
  /// preferring over two numbers, and it is the failure that motivated this verb.
  ///
  /// `pid` is the process the element belongs to, so a verb sent through a
  /// driving channel reaches that copy's, never another copy's.
  static func hoverPoint(handle: String, scope: Scope) throws -> (
    point: CGPoint, bundleId: String, pid: pid_t?
  ) {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    guard let rect = frame(entry.element) else {
      throw Failure.refused(
        "That element reports no position, so there is no point to move the pointer to.")
    }
    return (
      CGPoint(x: rect[0] + rect[2] / 2, y: rect[1] + rect[3] / 2), entry.bundleId,
      process(of: entry.element)
    )
  }

  /// Walk the pointer to a point, posting real `mouseMoved` events along the way.
  ///
  /// The verb for everything that only exists under the cursor — a tooltip, a
  /// hover readout, SwiftUI's `onContinuousHover`. None of them answer to
  /// `click`, and the reason is visible in `click` above: it posts a press and a
  /// release and NOTHING ELSE, so a tracking area sees a button go down inside
  /// it having never seen the pointer arrive.
  ///
  /// Walked rather than teleported because that is the shape proven by hand
  /// against a SwiftUI chart: 24 steps, 25 ms apart. Whether a single move would
  /// have done is NOT known — it was never tried — so the default reproduces
  /// what worked and `durationMs` is how a caller buys it back. Measuring that
  /// is open, docs/desktop.md.
  ///
  /// Steps are derived as `drag` derives them, at ~60 Hz, so a duration means
  /// wall-clock in both and the two read the same.
  static func hover(
    to point: CGPoint, durationMs: Int = 600, settleMs: Int = 0, scope: Scope,
    announcing target: String? = nil
  ) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    // Admitted BEFORE the pointer's position is read. If the person is using
    // the Mac they get a countdown, which is seconds in which they can move the
    // pointer, and a sweep starting from where it used to be would jump.
    //
    // This replaced a refusal of its own: hover used to throw whenever somebody
    // had touched the Mac in the last two seconds, which put no card on screen
    // at all. The admission every verb now shares warns them instead.
    let who = try announceSessionInput(target, scope: scope)
    let source = CGEventSource(stateID: .hidSystemState)
    let from = cursorLocation()
    let steps = max(2, durationMs / 16)
    var moves: [CGEvent] = []
    for step in 1...steps {
      let t = Double(step) / Double(steps)
      moves.append(
        try mouseEvent(
          .mouseMoved,
          at: CGPoint(x: from.x + (point.x - from.x) * t, y: from.y + (point.y - from.y) * t),
          from: source, doing: "a pointer move"))
    }
    // Every event built before the first is posted, for `drag`'s reason: a sweep
    // that threw half way would leave the pointer stranded mid-path.
    let pause = UInt32(max(1, durationMs * 1000 / steps))
    try DrivingOverlay.postingPointer {
      for move in moves {
        try DrivingSession.checkStillDriving(who)
        move.post(tap: .cghidEventTap)
        usleep(pause)
      }
    }
    DriveActivity.postedInput()
    // The hover state is drawn by the OTHER application, so a caller that reads
    // the tree in the same breath reads it from before the redraw.
    // `Thread.sleep` rather than `usleep`, which is only specified below a
    // second and can decline a longer settle by returning EINVAL — a silent
    // no-wait, which here reads as an application that did not redraw.
    if settleMs > 0 { Thread.sleep(forTimeInterval: Double(settleMs) / 1000) }
  }

  /// Type text as unicode rather than as key codes.
  ///
  /// `jxa/core.ts:301` measured keystroke-by-keystroke typing at "minutes" for a
  /// 4 KB body and noted it "mangles accented characters" — both are properties
  /// of driving System Events with a per-character Apple Event. Setting the
  /// unicode string on one event carries any character correctly and costs one
  /// round trip, so neither the pasteboard borrow nor a key-code table is needed.
  static func type(text: String, scope: Scope, announcing target: String? = nil) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    let source = CGEventSource(stateID: .hidSystemState)
    let who = try announceSessionInput(target, scope: scope)
    // Chunked: the unicode string on a single event is not meant for unbounded
    // input, and a long paste-like burst is better delivered as several events.
    for chunk in text.chunked(into: 20) {
      try DrivingSession.checkStillDriving(who)
      guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
      else { throw Failure.refused("Could not synthesise typing.") }
      var utf16 = Array(chunk.utf16)
      down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
      up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
      down.post(tap: .cghidEventTap)
      up.post(tap: .cghidEventTap)
      // Inside the loop: a later chunk can throw, and what already went out
      // still counts as ours.
      DriveActivity.postedInput()
    }
  }

  /// Type into a field WITHOUT bringing its application forward, and say
  /// whether it landed. Nil when the field is not a candidate, or would not
  /// take the focus, which leaves the caller to type in front as before.
  ///
  /// MEASURED 2026-11-11 (`scripts/spike-background-input.swift`): keys posted
  /// to an application's pid reach the first responder of a window that is not
  /// key, in an application that is not active, and never activate it. AppKit,
  /// a SwiftUI field focused through `AXFocused`, and TextEdit all took them.
  /// What they do not take is a shortcut: the menu bar of an application in the
  /// background is not the one in use, which is why `key` keeps the front.
  ///
  /// Admitted as `background`, so a countdown does not hold back a verb that
  /// cannot reach the person's keyboard. If this returns nil or nothing landed
  /// and the caller then types in front, that admission is asked again: a
  /// session opened quietly does not wave a front verb through.
  ///
  /// The read-back is what makes the fallback safe, and `BackgroundTyping`
  /// holds its rules: a field that changed at all is not typed again.
  static func typeInBackground(text: String, handle: String, scope: Scope) throws
    -> (verdict: BackgroundTyping.Verdict, before: String)?
  {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    let field = entry.element
    let before = copy(field, kAXValueAttribute as String)
    guard
      BackgroundTyping.eligible(
        role: copy(field, kAXRoleAttribute as String) as? String,
        subrole: copy(field, kAXSubroleAttribute as String) as? String, value: before),
      let before = before as? String
    else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(field, &pid) == .success else { return nil }
    // Into the app the person is in, this would move their caret and mix with
    // their keystrokes without a warning: that is the front path's job, with
    // its countdown.
    // By process: the other copy of the application in front is behind it.
    guard DrivingPolicy.isBackground(target: pid, frontmost: frontmostPid()) else { return nil }

    // Background, so no countdown, but orange: these are `CGEvent`s
    // (`DrivingPolicy.Lane.processKeys`).
    try DrivingSession.admit(entry.bundleId, background: true)
    DriveActivity.record(entry.bundleId)
    guard (try? takeFocus(field, in: entry.bundleId, handle: handle)) == true else { return nil }
    // Read after the focus, which can select the whole field: typing then
    // replaces the selection, and the range moving is how that shows.
    let selectionBefore = selectedRange(field)

    let source = CGEventSource(stateID: .hidSystemState)
    for chunk in text.chunked(into: 20) {
      try DrivingSession.checkStillDriving(entry.bundleId)
      guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
      else { throw Failure.refused("Could not synthesise typing.") }
      var utf16 = Array(chunk.utf16)
      down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
      up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: &utf16)
      down.postToPid(pid)
      up.postToPid(pid)
      DriveActivity.postedInput()
    }

    // Polled until the whole text reads back or the deadline passes: the
    // application handles the chunks on its own main thread, one at a time, and
    // a read made before it has is the "nothing landed" that types twice.
    let deadline = Date().addingTimeInterval(0.5)
    var verdict = BackgroundTyping.Verdict.nothingLanded
    repeat {
      usleep(25_000)
      // A failed read is nil, which the verdict takes as unknown, never as
      // nothing landed.
      let after = copy(field, kAXValueAttribute as String) as? String
      verdict = BackgroundTyping.verdict(
        before: before, after: after, typed: text,
        selectionMoved: selectionBefore.flatMap { was in selectedRange(field).map { $0 != was } }
          ?? false)
    } while verdict != .landed(verified: true) && Date() < deadline
    return (verdict, before)
  }

  // ─── a field in a window another process draws ─────────────────────────────

  /// The process the window server says owns the window `element` is drawn
  /// in, or nil when either cannot be read.
  ///
  /// Asked of the whole list: the panel service's window behind a sandboxed
  /// app's open panel is off screen to the window server, and a lookup of that
  /// one window number (`.optionIncludingWindow`) answered nothing for it
  /// (MEASURED 2026-11-16 on TextEdit's Open panel).
  static func windowOwner(of element: AXUIElement) -> pid_t? {
    guard let number = windowNumber(of: element),
      let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
      let window = info.first(where: {
        ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == number
      })
    else { return nil }
    return (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
  }

  /// Whether a handle's element is in a window its process does not own: an
  /// open or save panel of a sandboxed app, which the panel service draws.
  /// See `DrivingPolicy.inForeignWindow`. A store read and one window list,
  /// with no round trip to the application.
  static func inForeignWindow(handle: String, scope: Scope) throws -> Bool {
    let entry = try resolveEntry(handle, scope: scope)
    return DrivingPolicy.inForeignWindow(
      windowOwner: windowOwner(of: entry.element), process: process(of: entry.element))
  }

  /// Type into a field by writing its value, for a field no key reaches: one
  /// in a window another process draws (`inForeignWindow`). The text goes
  /// where typing would have put it, over the selection or at the caret
  /// (`BackgroundTyping.inserting`), the caret is put after it, and the field
  /// is read back.
  ///
  /// Nothing is posted, so nothing can land in another field: keys posted to
  /// the app's pid go to its own first responder, which is not this field,
  /// and the driving channel delivers to the app's own windows only. Measured
  /// in Maquette's check (2026-11-16): `set_value` on its Open panel's Search
  /// field, then a press on the field's search button, found the fixture.
  ///
  /// Admitted as background behind the person's app, as the background type
  /// is; in front, with the countdown.
  static func typeByValue(text: String, handle: String, scope: Scope) throws -> (
    verified: Bool, value: String?
  ) {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    let field = entry.element
    // An empty field answers no value at all, an open panel's Search field
    // among them (MEASURED 2026-11-16, TextEdit), so a text role is enough,
    // with no value read as empty. A secure one is not: it reads back nothing
    // whatever it holds.
    let role = copy(field, kAXRoleAttribute as String) as? String
    let current = copy(field, kAXValueAttribute as String)
    guard let role, textRoles.contains(role),
      BackgroundTyping.eligible(
        role: role, subrole: copy(field, kAXSubroleAttribute as String) as? String,
        value: current ?? "")
    else {
      throw Failure.refused(
        "That element is in a window its application does not draw, an open or save panel, "
          + "which no driving channel or posted key reaches, and it is not a text field whose "
          + "value can be read back, so nothing was typed. Set it with apple_desktop_set_value, "
          + "or ask the person.")
    }
    guard isSettable(field, kAXValueAttribute) else {
      throw Failure.refused(
        "That field is in a window its application does not draw, an open or save panel, which "
          + "no driving channel or posted key reaches, and its value is not settable, so nothing "
          + "was typed.")
    }
    let pid = process(of: field)
    try DrivingSession.admit(
      entry.bundleId,
      background: pid.map { DrivingPolicy.isBackground(target: $0, frontmost: frontmostPid()) }
        ?? false)
    DriveActivity.record(entry.bundleId)
    if isSettable(field, kAXFocusedAttribute) {
      _ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }
    // Read after the focus, which can select the whole field.
    let before = copy(field, kAXValueAttribute as String) as? String ?? ""
    let selection = selectedRange(field)
    let (wanted, caretAt) = BackgroundTyping.insertion(
      text, into: before, at: selection.map { (location: $0.location, length: $0.length) })
    let err = AXUIElementSetAttributeValue(
      field, kAXValueAttribute as CFString, wanted as CFTypeRef)
    if let problem = failure(
      for: err, doing: "Typing into '\(handle)'", handle: handle, wrote: true)
    {
      throw problem
    }
    if selection != nil {
      var caret = CFRange(location: caretAt, length: 0)
      if let range = AXValueCreate(.cfRange, &caret) {
        _ = AXUIElementSetAttributeValue(
          field, kAXSelectedTextRangeAttribute as CFString, range)
      }
    }
    let after = copy(field, kAXValueAttribute as String)
    return (valueConfirms(written: wanted, readBack: after), after as? String)
  }

  /// Perform `action` (`AXConfirm`, `AXCancel`) on a handle's element, the
  /// key a field in a window another process draws cannot be sent. Refused
  /// when the element does not offer it, naming what it does offer.
  static func performKeyAction(_ action: String, key: String, handle: String, scope: Scope)
    throws
  {
    guard isTrusted() else { throw Failure.notTrusted }
    let entry = try resolveEntry(handle, scope: scope)
    let offered = actions(entry.element)
    guard offered.contains(action) else {
      throw Failure.refused(
        "That field is in a window its application does not draw, an open or save panel, which "
          + "no driving channel or posted key reaches, and it offers no \(action) for \(key) "
          + "(it offers \(offered.isEmpty ? "nothing" : offered.joined(separator: ", "))), so "
          + "nothing was sent. Press the panel's own button by handle instead.")
    }
    let pid = process(of: entry.element)
    try DrivingSession.admit(
      entry.bundleId,
      background: pid.map { DrivingPolicy.isBackground(target: $0, frontmost: frontmostPid()) }
        ?? false)
    DriveActivity.record(entry.bundleId)
    let err = AXUIElementPerformAction(entry.element, action as CFString)
    if let problem = failure(for: err, doing: "\(action) on '\(handle)'", handle: handle) {
      throw problem
    }
  }

  /// A field's selected range as (location, length), or nil when unreadable.
  private struct TextRange: Equatable {
    let location: Int
    let length: Int
  }

  private static func selectedRange(_ field: AXUIElement) -> TextRange? {
    guard let raw = copy(field, kAXSelectedTextRangeAttribute as String),
      CFGetTypeID(raw) == AXValueGetTypeID()
    else { return nil }
    var range = CFRange()
    guard AXValueGetValue(raw as! AXValue, .cfRange, &range) else { return nil }
    return TextRange(location: range.location, length: range.length)
  }

  /// A field's string value, read again before typing in front what did not
  /// land in the background: keys the app had not yet handled when the
  /// read-back gave up would otherwise arrive twice.
  static func stringValue(handle: String, scope: Scope) -> String? {
    guard let entry = try? resolveEntry(handle, scope: scope) else { return nil }
    return copy(entry.element, kAXValueAttribute as String) as? String
  }

  /// A named key with modifiers — what `type` cannot express.
  ///
  /// `still` is the caller's own condition for the key to go out, asked again
  /// if the front check had to wait (the composer passes "this window still has
  /// Mail's focus").
  static func key(
    _ name: String, modifiers: [String], scope: Scope, announcing target: String? = nil,
    still: (() -> Bool)? = nil
  ) throws {
    guard isTrusted() else { throw Failure.notTrusted }
    let (code, flags) = try keyStroke(name, modifiers: modifiers)
    let source = CGEventSource(stateID: .hidSystemState)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
    else { throw Failure.refused("Could not synthesise a key press.") }
    down.flags = flags
    up.flags = flags
    try announceSessionInput(target, scope: scope, still: still)
    down.post(tap: .cghidEventTap)
    up.post(tap: .cghidEventTap)
    DriveActivity.postedInput()
  }

  /// A key name and modifier names as the code and flags `key` posts, or the
  /// refusal naming what is unknown. Its own function so a caller can check a
  /// key before bringing an application forward for it — `apple_desktop_key`
  /// and every `run` step do — with the very test `key` applies. The layout is
  /// read from the cache, so this is safe off the main thread.
  static func keyStroke(_ name: String, modifiers: [String]) throws -> (
    code: CGKeyCode, flags: CGEventFlags
  ) {
    guard let code = keyCode(for: name) else {
      throw Failure.refused(
        "Unknown key '\(name)'. Known: \(knownKeys().joined(separator: ", ")).")
    }
    var flags: CGEventFlags = []
    for modifier in modifiers.map({ $0.lowercased() }) {
      switch modifier {
      case "command", "cmd": flags.insert(.maskCommand)
      case "shift": flags.insert(.maskShift)
      case "option", "alt": flags.insert(.maskAlternate)
      case "control", "ctrl": flags.insert(.maskControl)
      case "function", "fn": flags.insert(.maskSecondaryFn)
      default: throw Failure.refused("Unknown modifier '\(modifier)'.")
      }
    }
    return (code, flags)
  }

  /// Deliberately small. These are the keys a driver needs to get unstuck —
  /// dismiss a sheet, commit a field, move a selection. Anything typeable goes
  /// through `type` instead, which needs no table and gets accents right.
  /// Keys whose code is a position rather than a character, so a layout cannot
  /// move them. Return is 36 on every Mac ever sold.
  private static let keyCodes: [String: CGKeyCode] = [
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
  ]

  /// Which key produces this character on the layout the user is ACTUALLY typing
  /// on, asked of the system rather than assumed.
  ///
  /// **This is a correctness fix, not a completeness one, and the failure it
  /// prevents is destructive.** A `CGKeyCode` names a physical position, not a
  /// letter. The table above was letter-free, so a caller could not express
  /// command-V at all; the obvious repair — pasting in the US table, where `a`
  /// is 0 and `v` is 9 — is wrong on any layout that moves them. On a French
  /// AZERTY Mac the key at US-`a` is **Q**, so "select all before pasting a
  /// reply" would have sent **command-Q** and quit Mail with an unsaved
  /// composer open. Silently, and only for people not typing on a US layout.
  ///
  /// So the map is built by asking `UCKeyTranslate` what each of the 128 codes
  /// produces on the current input source, and inverting that. Cached, because
  /// it costs 128 translations and the layout rarely changes — and keyed on the
  /// input source id so switching layouts rebuilds it rather than serving a map
  /// for the previous one.
  /// `NSLock` rather than `OSAllocatedUnfairLock`, matching `HandleStore` above:
  /// this file guards its own state and does not import `os` for it.
  ///
  /// **The Text Input Services half runs on the main thread and nowhere else,
  /// and that is a crash fix rather than a convention.** MEASURED: four
  /// `EXC_BREAKPOINT` reports between 1.18.0 and 1.20.0, every one on a
  /// `cupertino.session` thread inside `TSMCurrentKeyboardInputSourceRefCreate`
  /// or `TSMGetInputSourceProperty`. HIToolbox enumerates the input source list
  /// under a `dispatch_assert_queue`, so a lookup answered on the thread the
  /// RPC arrived on takes the whole app down — every surface's connection at
  /// once, not just the one that asked. It was intermittent because the
  /// assertion sits in the branch that REBUILDS the current source ref rather
  /// than the one serving a cached one, which is how it survived three releases
  /// of constant driving. `command-V` into the Mail composer is the call that
  /// found it, being the first single-character key anything sends.
  ///
  /// Hence the split: `refreshLayout` touches TIS and is main-thread-only,
  /// `layoutTables` reads the cache and never touches TIS at all.
  ///
  /// `nonisolated(unsafe)` is vouched for by `layoutLock` below: every read and
  /// every write of this var happens while holding it.
  private nonisolated(unsafe) static var layoutCache:
    (id: String, map: [String: CGKeyCode], strokes: [Character: Stroke])?
  private static let layoutLock = NSLock()

  /// Ask TIS which layout is current, and rebuild the map if it moved.
  ///
  /// MAIN THREAD ONLY — see above. The precondition is the point: a later
  /// caller on the wrong thread fails here, loudly and in its own stack frame,
  /// rather than inside HIToolbox on a machine that is only sometimes unlucky.
  ///
  /// Cheap on the common path — the id compare is one TIS call, and the 128
  /// `UCKeyTranslate` calls run only when the layout actually changed.
  @MainActor static func refreshLayout() {
    dispatchPrecondition(condition: .onQueue(.main))
    guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return }
    let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
    let id =
      idPointer.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""

    layoutLock.lock()
    let cached = layoutCache
    layoutLock.unlock()
    if let cached, cached.id == id { return }

    var map: [String: CGKeyCode] = [:]
    var strokes: [Character: Stroke] = [:]
    if let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) {
      let data = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
      strokes = Self.strokes(layout: data)
      data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
        for code in 0..<128 as Range<UInt16> {
          // Reset per key. `UCKeyTranslate` carries dead-key state forward in
          // this variable, and sharing it across the scan means a dead key
          // swallows whatever is translated next: on the AZERTY layout this was
          // written against, the circumflex key ate `i`, which then had no code
          // and could not be typed. Each key is asked in isolation.
          var deadKeys: UInt32 = 0
          var chars = [UniChar](repeating: 0, count: 4)
          var length = 0
          let err = UCKeyTranslate(
            layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, 4, &length, &chars)
          guard err == noErr, length > 0 else { continue }
          let produced = String(utf16CodeUnits: chars, count: length).lowercased()
          // First code wins. A character reachable from two keys — the numeric
          // keypad — should resolve to the main one, which comes first.
          if produced.count == 1, map[produced] == nil { map[produced] = CGKeyCode(code) }
        }
      }
    }
    layoutLock.lock()
    layoutCache = (id: id, map: map, strokes: strokes)
    layoutLock.unlock()
  }

  /// Warm the map and keep it current, so no lookup ever has to reach for TIS.
  ///
  /// MAIN THREAD ONLY, and called once at launch BEFORE the host opens its
  /// socket: after that a client can arrive at any moment, and arriving ahead of
  /// the first warm is exactly what leaves a session thread with nothing to
  /// read.
  ///
  /// The notification is what keeps a switched layout from being served stale,
  /// which matters more than it sounds. A map for the previous layout does not
  /// fail — it presses a DIFFERENT PHYSICAL KEY, which is the destructive
  /// failure this whole lookup exists to prevent.
  @MainActor static func watchLayout() {
    dispatchPrecondition(condition: .onQueue(.main))
    refreshLayout()
    DistributedNotificationCenter.default.addObserver(
      forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
      object: nil, queue: .main
    ) { _ in MainActor.assumeIsolated { refreshLayout() } }
  }

  /// The maps, read from the cache. Touches nothing that asserts a queue.
  private static func layoutTables() -> (map: [String: CGKeyCode], strokes: [Character: Stroke]) {
    layoutLock.lock()
    let cached = layoutCache
    layoutLock.unlock()

    if let cached {
      // Belt to the notification's braces, and off this thread. If the
      // notification is ever missed, a stale map survives ONE lookup rather
      // than until the next time the layout changes.
      DispatchQueue.main.async { refreshLayout() }
      return (cached.map, cached.strokes)
    }

    // Cold, which in the app means something asked before `watchLayout` ran.
    // Inline when this already IS the main thread, because the standalone check
    // binaries have no run loop to service a hop. Otherwise a BOUNDED wait: the
    // alternative to waiting is refusing a key the caller can name, and the
    // alternative to bounding it is parking a session thread on a main thread
    // that may be busy.
    if Thread.isMainThread {
      MainActor.assumeIsolated { refreshLayout() }
    } else {
      let ready = DispatchSemaphore(value: 0)
      DispatchQueue.main.async {
        refreshLayout()
        ready.signal()
      }
      _ = ready.wait(timeout: .now() + 0.25)
    }

    layoutLock.lock()
    let filled = layoutCache
    layoutLock.unlock()
    // Empty rather than fatal: `key` turns this into its "Unknown key" refusal,
    // which is a bad answer where the trap was a dead app.
    return (filled?.map ?? [:], filled?.strokes ?? [:])
  }

  /// The code for a named key, position-keyed first and layout-resolved second.
  static func keyCode(for name: String) -> CGKeyCode? {
    let wanted = name.lowercased()
    if let fixed = keyCodes[wanted] { return fixed }
    guard wanted.count == 1 else { return nil }
    return layoutTables().map[wanted]
  }

  /// One key press that types a character: the key, and shift or nothing.
  struct Stroke: Equatable {
    let code: CGKeyCode
    let flags: CGEventFlags
  }

  /// Which keystroke types each character on a layout, keyed by the EXACT
  /// character the key produces.
  ///
  /// `typeByKeyCodes` used to lowercase a character, look it up in the
  /// unshifted map above and add shift when the character had changed —
  /// assuming shift on a key gives that key's uppercase. On AZERTY it gives
  /// the digit row: É went out as "2", È as "7", À as "0", Ç as "9" and Ù as
  /// "%", each counted as typed. And a character only shift produces, `@ ! ?`
  /// on a US layout, had no unshifted key and was never typeable at all.
  ///
  /// So both states are asked, and what each key produces in each is kept as
  /// produced. Unshifted is asked first and the first key wins, so a character
  /// is typed with the fewest modifiers and from the main block before the
  /// keypad, whose codes come later. A dead key is left out: on the device it
  /// starts a composition rather than typing its own mark. What no key in
  /// either state produces — É on AZERTY, which takes caps lock — is absent,
  /// and the caller reports it untyped.
  ///
  /// Pure over the layout's data, so a check can build it for a layout this
  /// Mac is not using. `refreshLayout` builds it for the one it is.
  static func strokes(layout data: Data) -> [Character: Stroke] {
    var out: [Character: Stroke] = [:]
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      let layout = base.assumingMemoryBound(to: UCKeyboardLayout.self)
      // `UCKeyTranslate` takes the Carbon modifier bits shifted down a byte.
      let shift = UInt32(shiftKey >> 8) & 0xFF
      for (state, flags) in [(UInt32(0), CGEventFlags()), (shift, CGEventFlags.maskShift)] {
        for code in 0..<128 as Range<UInt16> {
          var deadKeys: UInt32 = 0
          var chars = [UniChar](repeating: 0, count: 4)
          var length = 0
          let err = UCKeyTranslate(
            layout, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()), 0,
            &deadKeys, 4, &length, &chars)
          // A dead key produces nothing and leaves state behind.
          guard err == noErr, deadKeys == 0, length > 0 else { continue }
          let produced = String(utf16CodeUnits: chars, count: length)
          guard produced.count == 1, let character = produced.first, out[character] == nil
          else { continue }
          out[character] = Stroke(code: CGKeyCode(code), flags: flags)
        }
      }
    }
    return out
  }

  /// The keystroke that types `character` on the Mac's layout, or nil when
  /// none does. Read from the cache, so safe off the main thread.
  ///
  /// The whitespace keys are positions, like `keyCodes`, and answer whatever
  /// the cache holds. A line break is return, which no layout produces as `\n`.
  static func stroke(for character: Character) -> Stroke? {
    switch character {
    case " ": return Stroke(code: 49, flags: [])
    case "\t": return Stroke(code: 48, flags: [])
    case "\n", "\r", "\r\n": return Stroke(code: 36, flags: [])
    default: return layoutTables().strokes[character]
    }
  }

  /// Every key this driver can name right now, for a refusal that is worth
  /// reading. Layout-dependent, which is the point.
  static func knownKeys() -> [String] {
    (Set(keyCodes.keys).union(layoutTables().map.keys)).sorted()
  }
}

nonisolated extension String {
  fileprivate func chunked(into size: Int) -> [String] {
    guard size > 0, count > size else { return isEmpty ? [] : [self] }
    var out: [String] = []
    var index = startIndex
    while index < endIndex {
      let next = self.index(index, offsetBy: size, limitedBy: endIndex) ?? endIndex
      out.append(String(self[index..<next]))
      index = next
    }
    return out
  }
}
