import AppKit
import Foundation

/// Whether Cupertino holds the screen right now, as a session with a start and an end.
///
/// ## Why a session came back
///
/// `DriveActivity` used to argue against one. A driving sequence is a burst of
/// calls with gaps, the app never hears "the agent is finished", and an explicit
/// end would leave the card lit forever the first time a client disconnected
/// mid-sequence. So the notice was a deadline that each verb pushed four seconds
/// forward.
///
/// Both halves of that argument turned out to have answers. The end is a tool the
/// agent can call, `apple_desktop_release`. The disconnect is visible after all:
/// `ServerHost.serveInProcess` runs one thread per connection, and its `defer`
/// fires when the connection goes. Idle release is the last net under both, so
/// nothing can leave a session open.
///
/// What the deadline could not give the person, and this does:
///
///   * **A warning before the first event lands**, rather than in the same
///     instant. `DrivingPolicy` decides whether that is a countdown, a question
///     or nothing.
///   * **A card that stays up while the agent holds the screen**, rather than
///     lapsing four seconds after each verb while the model thinks. Somebody
///     looking at the driven app in front could not tell a pause from the end.
///   * **The app they were in, brought back** when the session ends.
///
/// ## One session for the Mac, not one per connection
///
/// There is one person at the keyboard. A Desktop client, a Simulator client and
/// Mail's borrowed driver all compete with the same person, so all of them share
/// this state. The session records which connections drove in it and ends when
/// the last of them has gone.
///
/// ## Where it is called from
///
/// `admit` runs inside every `AccessibilityDriver` driving verb, AFTER the
/// verb's own checks (grant, reach, a stale handle, an application that is not
/// running) and BEFORE it acts. A refused verb therefore opens no session and
/// shows no countdown, which is the property `desktop-check` pins for the notice.
///
/// ## Blocking, and why it is safe
///
/// A countdown or a question blocks the calling thread until it resolves. Every
/// RPC is answered on its connection's own `cupertino.session` thread, the same
/// arrangement `InProcessRPC.blocking` relies on, so the wait holds up nothing
/// but the caller. The main thread never waits: only a check calls from there,
/// and a main thread blocked on a card it is also meant to draw would hang.
nonisolated enum DrivingSession {

  struct Open {
    /// What the card names: the application the latest verb addressed.
    var target: String
    /// Every application driven in this session, so handing back can tell the
    /// person's own switch from the agent's.
    var driven: Set<String>
    let since: Date
    var lastCall: Date
    /// The application in front when the session opened, or when a quiet one
    /// first took the front. Nil when that was the target itself, Cupertino, or
    /// unreadable.
    var handsBackTo: String?
    var connections: Set<UUID>
    /// When the last connection that drove in this session closed.
    var orphanedAt: Date?
    /// Opened, and so far driven, only by verbs that cannot take the focus. The
    /// first verb that does take it is still put to `DrivingPolicy.decide`, or a
    /// background type that fell back to the front would skip the countdown.
    var quiet: Bool = false
    /// Which copy `handsBackTo` names, read with it: two copies of one
    /// application share a bundle id, and handing back to the other copy, or
    /// to none for want of knowing which, would leave the person somewhere
    /// they were not.
    var handsBackToPid: pid_t? = nil
    /// Which card the session shows. Kept apart from `quiet`, which is about
    /// admission: a background `type` skips the countdown and still posts
    /// `CGEvent`s, so it is quiet and orange. Sticky, see `DrivingPolicy.tier`.
    var tier: DrivingPolicy.Tier = .handsOff
    /// The processes reached by calls that left the person's input alone,
    /// watched by the sweep so that one of them coming in front turns the card
    /// orange. Pids, not bundle ids: the person's own copy of the app in front
    /// shares the driven copy's bundle id.
    var reached: Set<pid_t> = []

    /// This session once `target` is admitted into it.
    ///
    /// A quiet session took nothing from the person, so the app to hand back to
    /// is the one in front when it first takes the front, not when it opened:
    /// they may have moved in between.
    func admitting(
      _ target: String, connection: UUID?, front: String?, frontPid: pid_t? = nil, at now: Date,
      background: Bool, leavesInputAlone: Bool = false, pid: pid_t? = nil
    ) -> Open {
      var next = self
      if quiet && !background, let front {
        next.handsBackTo = DrivingSession.handBack(front: front, target: target)
        next.handsBackToPid = next.handsBackTo == nil ? nil : frontPid
      }
      next.quiet = quiet && background
      next.target = target
      next.driven.insert(target)
      next.lastCall = now
      next.note(leavesInputAlone: leavesInputAlone, pid: pid)
      if let connection {
        next.connections.insert(connection)
        next.orphanedAt = nil
      }
      return next
    }

    /// One more call's lane, on the card.
    mutating func note(leavesInputAlone: Bool, pid: pid_t?) {
      tier = DrivingPolicy.tier(tier, admitting: leavesInputAlone)
      if leavesInputAlone, let pid { reached.insert(pid) }
    }
  }

  /// Who a session hands back to: the app that was in front, unless that was
  /// the target itself or Cupertino.
  static func handBack(front: String?, target: String) -> String? {
    (front == target || front == Bundle.main.bundleIdentifier) ? nil : front
  }

  enum Prompt: Equatable, Sendable {
    case countdown(target: String, endsAt: Date)
    case asking(target: String)

    var target: String {
      switch self {
      case .countdown(let target, _), .asking(let target): target
      }
    }
  }

  enum Answer: Sendable {
    case go
    case stop
  }

  enum Reason: String, Sendable {
    /// `apple_desktop_release`, `apple_simulator_release`, or `run` with `releaseAfter`.
    case agent
    /// Stop, on the card's cross or in the menu bar.
    case person
    case idle
    case disconnected
  }

  struct Released: Sendable {
    let target: String
    let restored: String?
    let drivenFor: TimeInterval
    let reason: Reason
    /// The card it ended on, so "done" does not say the keyboard and mouse are
    /// the person's again when they never stopped being.
    var tier: DrivingPolicy.Tier = .handsOff
  }

  /// The key `ServerHost.serveInProcess` stores its connection id under, in the
  /// thread dictionary of the thread serving that connection. A thread-local
  /// rather than a parameter, so no signature between the host and the driver
  /// had to change to carry it.
  static let connectionKey = "io.mgcrea.cupertino.connection"

  /// How long a session outlives the last connection that drove in it. The same
  /// four seconds `DriveActivity.linger` bridges between two verbs, so a client
  /// that reconnects straight away keeps its session.
  static let disconnectGrace: TimeInterval = 4

  /// How long the "done" card stays up.
  static let handBackLinger: TimeInterval = 3

  private nonisolated(unsafe) static var open: Open?
  private nonisolated(unsafe) static var callsRunning = 0
  private nonisolated(unsafe) static var pending: Pending?
  private nonisolated(unsafe) static var declinedUntil: Date?
  /// What the person stopped, when the cooldown above came from a Stop in the
  /// middle of a session rather than from a cancelled countdown or a no. The
  /// refusal has to say which: "they turned you away" tells an agent that it
  /// never started, and this one had.
  private nonisolated(unsafe) static var stopped: String?
  private nonisolated(unsafe) static var sweeper: DispatchSourceTimer?
  /// The display assertion, `caffeinate -d`, held from the moment a session opens
  /// until it ends, whichever way it ends.
  ///
  /// A press through the accessibility API is not input, so the idle timer runs
  /// on through a session as if nobody were there, and on a Mac set to ask for
  /// its password after the screen sleeps the agent is then driving a locked
  /// screen: presses fail and every capture is of the lock screen. The display is
  /// what has to stay up, so that is the assertion, and nothing wider. It lasts
  /// exactly as long as the session, which idle release already ends 45 seconds
  /// after the last verb, so a forgotten session cannot keep a screen lit for long.
  /// The other place the project touches power is `SoundCapture`, for a recording.
  private nonisolated(unsafe) static var awake: NSObjectProtocol?
  /// What `pmset -g assertions` prints beside Cupertino while a session is open.
  static let awakeReason = "An agent is driving the screen"
  private static let lock = NSLock()

  // ─── admission ─────────────────────────────────────────────────────────────

  /// Let a driving verb through, opening the session if none is open.
  ///
  /// Returns at once when a session is already open, which is what lets a burst
  /// of presses pay for one countdown. Throws a refusal the model can read when
  /// the person cancelled, said no, did not answer, or said no a moment ago.
  ///
  /// `settings` and `secondsSinceInput` are for the checks. The app passes
  /// neither, so both are read fresh on each call.
  /// `background` is for a verb that cannot take the focus; see
  /// `DrivingPolicy.decide`. It opens the session without a countdown.
  ///
  /// `leavesInputAlone` is for a call whose lane posts nothing the person's
  /// input can mix with (`DrivingPolicy.leavesInputAlone`), and `pid` is the
  /// process it reaches. Every one so far, and the card says "You can keep
  /// working"; any other, and it says hands off until the session ends. It
  /// needs the pid, so that process coming in front can be seen, and it needs
  /// `background`: a call that may take the front contends by definition.
  static func admit(
    _ target: String, pid: pid_t? = nil, background: Bool = false,
    leavesInputAlone: Bool = false, settings: DrivingPolicy.Settings? = nil,
    secondsSinceInput: Double? = nil
  ) throws {
    let leavesInputAlone = leavesInputAlone && background && pid != nil
    let connection = Thread.current.threadDictionary[connectionKey] as? UUID
    while true {
      // Read outside the lock, because it is an Accessibility round trip and a
      // slow application must not stall every other reader of this state.
      // Wasted only on the call that finds a session already open.
      let front = needsFront() ? frontmostCopy() : (bundleId: nil, pid: nil)

      lock.lock()
      // A quiet session does not let a front verb through, and does not
      // outlast a no: while one is fresh, its verbs go to the decision too,
      // which refuses them.
      let declinedNow = declinedUntil.map { Date() < $0 } ?? false
      if var session = open, background || !session.quiet, !(session.quiet && declinedNow) {
        let renamed = session.target != target
        session.target = target
        session.driven.insert(target)
        session.lastCall = Date()
        session.note(leavesInputAlone: leavesInputAlone, pid: pid)
        if let connection {
          session.connections.insert(connection)
          session.orphanedAt = nil
        }
        open = session
        lock.unlock()
        if renamed { announce(target) }
        return
      }

      // Somebody else is already warning the person. Wait for that answer
      // rather than stacking a second card on the first.
      if let waiting = pending {
        lock.unlock()
        if waiting.wait() == .stop { throw refusal(for: waiting) }
        continue
      }

      let now = Date()
      let decision = DrivingPolicy.decide(
        settings ?? DrivingPolicy.current,
        secondsSinceInput: secondsSinceInput ?? AccessibilityDriver.secondsSinceUserInput(),
        declinedUntil: declinedUntil, now: now, background: background)

      let waiting: Pending
      switch decision {
      case .open:
        admitLocked(
          target, connection: connection, front: front.bundleId, frontPid: front.pid, at: now,
          background: background, leavesInputAlone: leavesInputAlone, pid: pid)
        lock.unlock()
        announce(target)
        return

      case .declined(let retryIn):
        let wasStopped = stopped
        lock.unlock()
        let ago = Int((DrivingPolicy.declineCooldown - retryIn).rounded())
        let wait = Int(retryIn.rounded(.up))
        if let wasStopped {
          throw AccessibilityDriver.Failure.refused(
            "The person at the keyboard stopped Cupertino driving \(appName(wasStopped)) \(ago) s "
              + "ago, in the middle of the session, so nothing was posted to \(appName(target)). "
              + "Do not carry on from where you were: what you did before the stop may be half "
              + "done. Ask them in the conversation what they want. Cupertino will not drive for "
              + "another \(wait) s.")
        }
        throw AccessibilityDriver.Failure.refused(
          "The person at the keyboard turned Cupertino away \(ago) s ago, so nothing was "
            + "posted to \(appName(target)) and they were not asked again. Cupertino will not ask "
            + "for another \(wait) s. Ask them in the conversation first.")

      case .countdown, .ask:
        if Thread.isMainThread {
          admitLocked(
            target, connection: connection, front: front.bundleId, frontPid: front.pid, at: now,
            background: background, leavesInputAlone: leavesInputAlone, pid: pid)
          lock.unlock()
          announce(target)
          return
        }
        if case .countdown(let seconds) = decision {
          let endsAt = now.addingTimeInterval(seconds)
          waiting = Pending(
            .countdown(target: target, endsAt: endsAt), deadline: endsAt, silence: .go)
        } else {
          waiting = Pending(
            .asking(target: target), deadline: now.addingTimeInterval(DrivingPolicy.askTimeout),
            silence: .stop)
        }
        pending = waiting
      }
      lock.unlock()

      show(waiting.prompt)
      let answer = waiting.wait()
      // Re-read: the person had the countdown to switch to what they wanted to
      // finish, and THAT is the application to hand back to.
      let frontNow = answer == .go ? frontmostCopy() : (bundleId: nil, pid: nil)
      var endedQuiet: Open?

      lock.lock()
      if pending === waiting {
        pending = nil
        switch answer {
        case .go:
          if open == nil || open?.quiet == true {
            admitLocked(
              target, connection: connection, front: frontNow.bundleId, frontPid: frontNow.pid,
              at: Date(), background: false)
          } else {
            // Opened by another verb meanwhile. This one was put to the
            // decision, so it may take the front: the card says hands off.
            open?.tier = .handsOff
          }
        case .stop:
          // Silence on a question is not a no. Nobody was there to say it.
          if !waiting.silent {
            declinedUntil = Date().addingTimeInterval(DrivingPolicy.declineCooldown)
            stopped = nil
            // A no to the first front verb of a quiet session is a no to the
            // agent, so its background verbs end with it. Nothing was brought
            // forward, so nothing is handed back.
            if let session = open, session.quiet {
              closeLocked()
              endedQuiet = session
            }
          }
        }
      }
      let opened = open != nil
      lock.unlock()
      if let endedQuiet { _ = finish(endedQuiet, .person, handBack: false, now: Date()) }
      show(nil)

      guard answer == .go else { throw refusal(for: waiting) }
      if opened {
        announce(target)
        return
      }
      // Released between the answer and here, by the person pressing Stop.
      // Go round again, which asks afresh.
    }
  }

  /// Answer the card on screen. Called by its buttons, and by the menu bar's.
  static func respond(_ answer: Answer) {
    lock.lock()
    let waiting = pending
    lock.unlock()
    waiting?.resolve(answer)
  }

  /// Any call on a connection, reads included. An agent reading the tree between
  /// two presses is still driving, and so is one whose call is still running: a
  /// `wait_for`, a long `type` or a `run` can outlast the idle limit by itself,
  /// so `sweep` ends no session as idle until every call has returned.
  static func during<T>(_ call: () -> T) -> T {
    lock.lock()
    callsRunning += 1
    lock.unlock()
    defer {
      lock.lock()
      callsRunning -= 1
      open?.lastCall = Date()
      lock.unlock()
    }
    return call()
  }

  /// Input that can mix with the person's went out while a session is open:
  /// the card says hands off until it ends. Called by `DriveActivity.record`,
  /// so a lane that lights the orange notice without passing admission here,
  /// Mail's System Events compose path, cannot leave a blue card up over it.
  static func contended() {
    lock.lock()
    defer { lock.unlock() }
    open?.tier = .handsOff
  }

  /// The card the open session shows, nil when none is open.
  static func tier() -> DrivingPolicy.Tier? {
    lock.lock()
    defer { lock.unlock() }
    return open?.tier
  }

  /// From `ServerHost.serveInProcess`, when a connection ends.
  static func connectionClosed(_ id: UUID, now: Date = Date()) {
    lock.lock()
    defer { lock.unlock() }
    guard var session = open, session.connections.remove(id) != nil else { return }
    if session.connections.isEmpty { session.orphanedAt = now }
    open = session
  }

  // ─── ending ────────────────────────────────────────────────────────────────

  /// End the session now, and hand the Mac back. Nil when none was open.
  ///
  /// A release by the person is also a no, for `DrivingPolicy.declineCooldown`.
  /// Without it Stop only ended the session: the agent's next verb found none
  /// open and started another, behind a countdown at best and with no warning
  /// at all under a policy of `.none`, so the person who said stop watched it
  /// carry on.
  ///
  /// `handBack: false` ends it leaving the screen as it is: Mail's lane, after a
  /// draft the person is about to read. `drivenOnly` ends it only when nothing
  /// but that application was driven in it, so a lane that drives one
  /// application cannot end a session another client is using; nil then.
  @discardableResult
  static func release(
    _ reason: Reason, handBack: Bool = true, drivenOnly: String? = nil, now: Date = Date()
  ) -> Released? {
    lock.lock()
    let session = open
    if let only = drivenOnly, let session, session.driven != [only] {
      lock.unlock()
      return nil
    }
    closeLocked()
    if reason == .person, let session {
      declinedUntil = now.addingTimeInterval(DrivingPolicy.declineCooldown)
      stopped = session.target
    }
    lock.unlock()
    guard let session else { return nil }
    return finish(session, reason, handBack: handBack, now: now)
  }

  /// End a session nobody is using: every connection that drove in it has
  /// gone, or no call has run for the idle limit. Runs every second while a
  /// session is open, and directly from the checks with a chosen `now`.
  ///
  /// While the card says "You can keep working" it also looks at what is in
  /// front, and turns the card orange for good once a process the session
  /// reached is there (`DrivingPolicy.tier(_:frontmost:driven:)`). That covers
  /// an app that brought itself forward after a press and a person who
  /// switched to the driven copy, neither of which any call sees. A second is
  /// the most a blue card can be stale by. `frontmost` is for the checks; the
  /// app reads the window server's answer.
  @discardableResult
  static func sweep(
    now: Date = Date(), settings: DrivingPolicy.Settings? = nil,
    frontmost: (() -> pid_t?)? = nil
  ) -> Released? {
    let idleLimit = (settings ?? DrivingPolicy.current).idleRelease
    // Read outside the lock, as admission reads it: an Accessibility round trip.
    let front: pid_t?? =
      tier() == .keepWorking ? .some((frontmost ?? AccessibilityDriver.frontmostPid)()) : nil
    lock.lock()
    guard var session = open else {
      lock.unlock()
      return nil
    }
    if let front, session.tier == .keepWorking {
      session.tier = DrivingPolicy.tier(session.tier, frontmost: front, driven: session.reached)
      open = session
    }
    // Decided and taken under one lock, so a verb arriving in between cannot
    // renew a session that is then ended anyway.
    let reason: Reason?
    if let orphaned = session.orphanedAt, now.timeIntervalSince(orphaned) >= disconnectGrace {
      reason = .disconnected
    } else if callsRunning == 0, now.timeIntervalSince(session.lastCall) >= idleLimit {
      reason = .idle
    } else {
      reason = nil
    }
    if reason != nil { closeLocked() }
    lock.unlock()
    guard let reason else { return nil }
    return finish(session, reason, now: now)
  }

  /// Hand the Mac back, off the lock.
  ///
  /// **Only when the driven application is still in front.** If the person has
  /// already switched to something themselves, pulling their previous app
  /// forward would undo a choice they just made, so the rule is: bring it back
  /// when the screen is still the way the agent left it, otherwise leave it.
  /// And never when the release asked for the screen to be left as it is.
  private static func finish(
    _ session: Open, _ reason: Reason, handBack: Bool = true, now: Date
  ) -> Released {
    DriveActivity.clearDriving()
    var restored: String?
    if handBack, let back = session.handsBackTo, !session.driven.contains(back),
      let front = frontmost(), session.driven.contains(front),
      AccessibilityDriver.handBack(to: back, pid: session.handsBackToPid)
    {
      restored = back
    }
    let target = session.target
    let tier = session.tier
    Task(priority: .userInitiated) { @MainActor in
      DriveActivity.shared.sessionEnded(target, restored: restored, tier: tier)
    }
    return Released(
      target: target, restored: restored, drivenFor: now.timeIntervalSince(session.since),
      reason: reason, tier: tier)
  }

  // ─── reading ───────────────────────────────────────────────────────────────

  /// What the open session is driving, for callers on any thread.
  static func target() -> String? {
    lock.lock()
    defer { lock.unlock() }
    return open?.target
  }

  static func isOpen() -> Bool { target() != nil }

  /// Whether admission has to read the front: no session yet, or a quiet one
  /// whose first front verb sets who it hands back to.
  private static func needsFront() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return open.map(\.quiet) ?? true
  }

  /// For a verb that posts in several steps: refuse the rest once the session
  /// it was admitted into has ended.
  ///
  /// Admission is checked once, before the first event, so without this a long
  /// `type` or a pointer sweep went on to the end after the person pressed Stop.
  /// The events already posted are not taken back, and the refusal says so.
  static func checkStillDriving(_ target: String) throws {
    guard !isOpen() else { return }
    throw AccessibilityDriver.Failure.refused(
      "Cupertino stopped driving \(appName(target)) part of the way through this call, most "
        + "likely because the person at the keyboard pressed Stop. Some of it was posted and the "
        + "rest was not. Do not carry on or retry: ask them in the conversation what they want.")
  }

  /// What `diagnostics` reports while a session is open.
  static func diagnostics(now: Date = Date()) -> [String: Any]? {
    lock.lock()
    let session = open
    lock.unlock()
    guard let session else { return nil }
    var out: [String: Any] = [
      "target": session.target,
      "sinceSeconds": (now.timeIntervalSince(session.since) * 10).rounded() / 10,
      "idleSeconds": (now.timeIntervalSince(session.lastCall) * 10).rounded() / 10,
      "idleReleaseSeconds": DrivingPolicy.current.idleRelease,
      // Which card the person is looking at: "handsOff" asks them not to use
      // the keyboard or mouse, "keepWorking" says nothing here can reach them.
      "notice": session.tier.rawValue,
    ]
    if let back = session.handsBackTo { out["handsBackTo"] = back }
    return out
  }

  /// The answer `apple_desktop_release` and `apple_simulator_release` give.
  static func answer(_ released: Released?) -> [String: Any] {
    guard let released else {
      return [
        "released": NSNull(), "restored": NSNull(),
        "note": "Nothing was being driven, so there was nothing to hand back.",
      ]
    }
    let nothingBack =
      released.tier == .keepWorking
      ? "Session ended. Nothing needed handing back: every call reached an application behind "
        + "the one the person was using, which stayed in front."
      : "Session ended. Nothing was brought forward, because the person had already moved on "
        + "from what was driven, or nothing else was in front when the session began."
    return [
      "released": released.target,
      "restored": released.restored ?? NSNull(),
      "drivenForSeconds": (released.drivenFor * 10).rounded() / 10,
      "note": released.restored.map {
        "Handed back: \(appName($0)) is in front again, as it was before Cupertino started driving."
      } ?? nothingBack,
    ]
  }

  /// The name a person would use. Falls back to the bundle id rather than to
  /// "an application": a card asking someone to stop typing has to say what for.
  static func appName(_ bundleId: String) -> String {
    Surface.all.first { $0.bundleID == bundleId }?.displayName
      ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first?
      .localizedName
      ?? bundleId
  }

  // ─── internals ─────────────────────────────────────────────────────────────

  private static func frontmost() -> String? { frontmostCopy().bundleId }

  /// The application in front and its process: which copy, when two share a
  /// bundle id.
  private static func frontmostCopy() -> (bundleId: String?, pid: pid_t?) {
    if let pid = AccessibilityDriver.frontmostPid(),
      let bundleId = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
    {
      return (bundleId, pid)
    }
    let app = NSWorkspace.shared.frontmostApplication
    return (app?.bundleIdentifier, app?.processIdentifier)
  }

  /// Under the lock.
  /// Under the lock. Open a session, or let a quiet one through to a verb that
  /// passed the decision, keeping what it already holds: who to hand back to,
  /// what it drove, and the connections that drove in it.
  private static func admitLocked(
    _ target: String, connection: UUID?, front: String?, frontPid: pid_t?, at now: Date,
    background: Bool, leavesInputAlone: Bool = false, pid: pid_t? = nil
  ) {
    guard let session = open else {
      openLocked(target, connection: connection, front: front, frontPid: frontPid, at: now)
      open?.quiet = background
      open?.tier = DrivingPolicy.tier(nil, admitting: leavesInputAlone)
      if leavesInputAlone, let pid { open?.reached = [pid] }
      return
    }
    open = session.admitting(
      target, connection: connection, front: front, frontPid: frontPid, at: now,
      background: background, leavesInputAlone: leavesInputAlone, pid: pid)
  }

  private static func openLocked(
    _ target: String, connection: UUID?, front: String?, frontPid: pid_t?, at now: Date
  ) {
    let back = handBack(front: front, target: target)
    open = Open(
      target: target, driven: [target], since: now, lastCall: now, handsBackTo: back,
      connections: connection.map { [$0] } ?? [], orphanedAt: nil,
      handsBackToPid: back == nil ? nil : frontPid)
    if awake == nil {
      awake = ProcessInfo.processInfo.beginActivity(
        options: .idleDisplaySleepDisabled, reason: awakeReason)
    }
    guard sweeper == nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler { sweep() }
    timer.resume()
    sweeper = timer
  }

  /// Under the lock.
  private static func closeLocked() {
    open = nil
    sweeper?.cancel()
    sweeper = nil
    if let token = awake { ProcessInfo.processInfo.endActivity(token) }
    awake = nil
  }

  private static func announce(_ target: String) {
    Task(priority: .userInitiated) { @MainActor in DriveActivity.shared.sessionOpened(target) }
  }

  private static func show(_ prompt: Prompt?) {
    Task(priority: .userInitiated) { @MainActor in DriveActivity.shared.prompting(prompt) }
  }

  private static func refusal(for waiting: Pending) -> AccessibilityDriver.Failure {
    let name = appName(waiting.prompt.target)
    switch (waiting.prompt, waiting.silent) {
    case (.asking, true):
      return .refused(
        "Nobody answered the request to drive \(name) within \(Int(DrivingPolicy.askTimeout)) s, "
          + "so nothing was posted. The person was using this Mac a moment ago and may have "
          + "stepped away. Ask them before trying again.")
    case (.asking, false):
      return .refused(
        "The person at the keyboard said no to Cupertino driving \(name). Nothing was posted. "
          + "Do not retry on your own: ask them in the conversation first.")
    case (.countdown, _):
      return .refused(
        "The person at the keyboard cancelled: Cupertino was about to drive \(name) while they "
          + "were using this Mac. Nothing was posted. Do not retry on your own: tell them what "
          + "you were about to do and let them say when.")
    }
  }

  /// One card on screen, and everyone waiting on its answer.
  ///
  /// `@unchecked Sendable` is honest: every field that changes is read and
  /// written under `condition`, and the others are set once in `init`.
  private final class Pending: @unchecked Sendable {
    let prompt: Prompt
    private let deadline: Date
    /// What the deadline answers: go for a countdown, stop for a question.
    private let silence: Answer
    private let condition = NSCondition()
    private var answer: Answer?
    private var timedOut = false

    init(_ prompt: Prompt, deadline: Date, silence: Answer) {
      self.prompt = prompt
      self.deadline = deadline
      self.silence = silence
    }

    /// Whether the answer came from the deadline rather than from a person.
    var silent: Bool {
      condition.lock()
      defer { condition.unlock() }
      return timedOut
    }

    func wait() -> Answer {
      condition.lock()
      defer { condition.unlock() }
      while answer == nil {
        if !condition.wait(until: deadline) { break }
      }
      if answer == nil {
        answer = silence
        timedOut = true
        condition.broadcast()
      }
      return answer ?? silence
    }

    func resolve(_ given: Answer) {
      condition.lock()
      defer { condition.unlock() }
      guard answer == nil else { return }
      answer = given
      condition.broadcast()
    }
  }
}
