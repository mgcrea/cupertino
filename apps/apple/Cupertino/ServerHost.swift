import Foundation
import os

/// Hosts the MCP servers, so that Cupertino — not the MCP client — is the
/// process macOS holds responsible for reading Mail and driving Apple Events.
///
/// Measured in `scripts/spike-app-tcc`: Full Disk Access and Automation granted
/// to a signed `.app` are inherited by the processes it spawns, two levels
/// deep, and do not leak to identical binaries run from a shell. That is what
/// `native/launcher.c` used a private SPI to obtain, and why the SPI is no
/// longer needed.
///
/// One accepted connection maps to one server process. There is no session
/// multiplexing because there is no need for any: MCP clients open one stdio
/// connection each, and a process per connection keeps their state, their
/// crashes and their write permissions separate.
nonisolated final class ServerHost: @unchecked Sendable {
  static let shared = ServerHost()

  /// Where `serve` finds a node surface's server, in place of
  /// `ServerLocator.locate`. `host-check` only, which points it at a stub
  /// before serving anything; nil in the app.
  nonisolated(unsafe) static var locateOverride: ((Surface) throws -> ServerBinaries)?

  /// The port and token store the HTTP listener starts with, in place of
  /// `HTTPListener.configuredPort` and `HTTPTokens.shared`. `host-check` only:
  /// it must never bind 8830 or 8831 or read the real Keychain. nil in the app.
  nonisolated(unsafe) static var httpOverride: (port: Int, tokens: HTTPTokens)?

  /// The loopback HTTP listener, and why it is not listening if it is not.
  ///
  /// Apart from `Listener` on purpose: the unix socket is what every bridge,
  /// the Chat pane and the store lane reach, and an HTTP port somebody else
  /// holds must not take any of that down. A failure here is logged and kept,
  /// and the socket goes on serving.
  private struct HTTPState {
    var listener: HTTPListener?
    /// The port the listener was last started on, so a move that fails can
    /// put it back.
    var port: Int?
    var startupError: String?
  }
  private let http = OSAllocatedUnfairLock(uncheckedState: HTTPState())

  /// The running HTTP listener, nil while it is not listening.
  var httpListener: HTTPListener? { http.withLock { $0.listener } }

  /// Why the HTTP listener is not listening, if it tried and failed. Kept for
  /// the window, as `startupError` is.
  var httpStartupError: String? { http.withLock { $0.startupError } }

  /// Held for the lifetime of the process. `flock` releases on close, and on
  /// death — which is the whole reason it can replace the unlink dance below.
  /// Main thread only: `start` and `stop` are its only readers and writers.
  private var lockFD: Int32 = -1

  /// The listener, and everything about it that more than one thread reads.
  ///
  /// Locked because it is genuinely shared: `stop` and the Settings window run
  /// on the main thread, `acceptLoop` on its own, and `checkStillBound` on
  /// `queue`. The watch used to share a serial queue with `acceptLoop`, which
  /// blocks in `accept` forever — so the timer never fired, no race was ever
  /// observed, and the eviction it exists to catch went uncaught.
  private struct Listener {
    var fd: Int32 = -1
    /// The socket we actually bound, by inode. Anything else answering on our
    /// path means we were evicted, and `socketWatch` is what notices.
    var boundIdentity: (dev: dev_t, ino: ino_t)?
    var socketWatch: DispatchSourceTimer?
    /// Why the socket never came up, or stopped serving. See `startupError`.
    var startupError: String?
  }
  private let listener = OSAllocatedUnfairLock(uncheckedState: Listener())

  /// The socket watch's queue, and nothing else's. `acceptLoop` is a thread of
  /// its own for the reason `onDedicatedThread` gives; on this queue it starved
  /// the timer of the only thread a serial queue has.
  private let queue = DispatchQueue(label: "io.mgcrea.cupertino.host", qos: .userInitiated)

  /// Servers admitted on a trial, so the window can actually close on them.
  ///
  /// The host otherwise keeps no state — a connection lives on the stack inside
  /// `serve`/`run` and dies with it, which `Sessions` documents as the reason it
  /// exists. This is the one exception, and it is deliberately a set of pids
  /// rather than a reach back into `Sessions`: that type is observation for the
  /// Activity window, nothing in the host reads from it, and making the reaper
  /// the first thing that does would quietly turn a view model into a registry.
  private let trialPIDs = OSAllocatedUnfairLock<Set<Int32>>(initialState: [])

  /// Every live server, by pid, with the settings it was spawned with — so
  /// `stopSessions(for:)` can find one surface's, and `settingsChanged` the ones
  /// holding a setting that has since been switched off.
  ///
  /// The second exception to "the host keeps no state", and it exists for the
  /// same reason `trialPIDs` does: a preference changed in the UI has to reach
  /// connections that were admitted before it changed. Deliberately not a reach
  /// into `Sessions` — that type is observation for the Activity window, and the
  /// comment above says why the host must not start reading from it.
  private let serverPIDs = OSAllocatedUnfairLock<[Int32: SpawnConfig]>(initialState: [:])

  /// The one observer that turns a preference switched off into servers
  /// stopped. Main thread only, like `lockFD`: `start` adds it, `stop` removes it.
  private var defaultsObserver: (any NSObjectProtocol)?

  /// The same servers as `Process` objects, for `terminateChildren`, which has
  /// to ask whether each is still running before it escalates to SIGKILL. A
  /// bare pid cannot answer that safely: once the child is reaped, the number
  /// belongs to whatever process the kernel hands it to next.
  private let serverProcesses = OSAllocatedUnfairLock<[Int32: Process]>(initialState: [:])

  /// In-process connections admitted on a trial, by session, with the socket
  /// each is served on.
  ///
  /// `trialPIDs`' counterpart for the surfaces that have no pid of their own to
  /// signal. Without it `endTrialSessions` reaped every Node server and left a
  /// Desktop, Simulator, Screen or Sound session admitted on the same trial
  /// running for the life of the editor — the exact "thirty minutes that close
  /// whenever somebody next quits Cursor" the reaper was written to prevent.
  ///
  /// The descriptor is only ever touched under this lock, and `serveInProcess`
  /// removes its entry before `serve` closes it, so a `shutdown` here can never
  /// land on a number `accept` has since handed to somebody else.
  private let trialClients = OSAllocatedUnfairLock<[UUID: (surface: String, fd: Int32)]>(
    initialState: [:])

  /// Node sessions whose server has not started, by session: `serverPIDs`'
  /// counterpart for a session that has no pid yet.
  ///
  /// Such a session answers its client from the lists it had at connect, so a
  /// switch turned off since has to reach it as it reaches a running server.
  /// It has no process to stop, so its socket is shut down instead, and the
  /// client sees the end of stream a stopped server gives it and reconnects
  /// under the settings as they now are.
  ///
  /// The descriptor rule is `trialClients`': only ever shut down under this
  /// lock, and `run` takes its entry out before it returns to `serve`, which
  /// closes the descriptor. A session that starts its server is taken out
  /// before its pid goes into `serverPIDs`; the re-check after that covers the
  /// moment it is in neither.
  private let deferredSessions = OSAllocatedUnfairLock<[UUID: DeferredEntry]>(initialState: [:])

  nonisolated private struct DeferredEntry {
    let fd: Int32
    let surface: String
    /// The settings the session's environment was built from at connect,
    /// compared as a running server's are.
    let config: SpawnConfig
    let onTrial: Bool
  }

  /// Takes the entries `pick` chooses out of `deferredSessions` and shuts each
  /// one's socket down, in the same critical section, for the reason given
  /// there. Returns what it closed.
  private func closeDeferred(
    _ pick: @Sendable (UUID, DeferredEntry) -> Bool
  ) -> [(session: UUID, surface: String)] {
    deferredSessions.withLock { live in
      let chosen = live.filter { pick($0.key, $0.value) }
      for (session, entry) in chosen {
        shutdown(entry.fd, SHUT_RDWR)
        live.removeValue(forKey: session)
      }
      return chosen.map { (session: $0.key, surface: $0.value.surface) }
    }
  }

  /// Why the socket never came up, if it did not. Kept rather than only logged:
  /// a host that failed to listen is the one state where nothing will ever
  /// work, and stderr is invisible to someone who launched the app from Finder.
  var startupError: String? { listener.withLock { $0.startupError } }

  enum HostError: LocalizedError {
    case pathTooLong(String)
    case socketFailed(String)
    case alreadyServing(String)
    /// The lock was taken, and by whom if the holder wrote itself down.
    case lockHeld(by: String?)

    var errorDescription: String? {
      switch self {
      case .pathTooLong(let path):
        return "socket path exceeds the unix address limit: \(path)"
      case .socketFailed(let detail):
        return "could not listen: \(detail)"
      case .alreadyServing(let path):
        return """
          another copy of Cupertino is already serving \(path). \
          Quit it before starting this one — most often it is a development \
          build from a checkout and the copy in /Applications, both launched \
          by bridges from different MCP entries.
          """
      case .lockHeld(let holder):
        // Naming the holder is the point. "Another copy is already serving" was
        // true and useless: the two copies share a bundle identifier, so the
        // only way to tell which one answered was to go reading `lsof`. The
        // holder writes its own path into the lock file precisely so this
        // sentence can name it.
        let who = holder.map { "\n\nIt is: \($0)" } ?? ""
        return """
          another copy of Cupertino holds the host lock. Quit it before \
          starting this one — most often it is a development build from a \
          checkout and the copy in /Applications, both launched by bridges \
          from different MCP entries.\(who)
          """
      }
    }
  }

  // MARK: - Lifecycle

  func start() throws {
    // SIGPIPE's default action is to kill the process, and this app writes to
    // descriptors whose far end routinely disappears: a client socket whose
    // bridge exited because its editor window closed, or a server's stdin
    // after the server crashed. Unhandled, one client quitting mid-request
    // took Cupertino down and every *other* client's session with it — which
    // read as "the server cannot handle multiple connections", because the
    // surviving clients are the ones who report the failure.
    //
    // Ignored rather than trapped: `writeAll` already checks every return
    // value, so EPIPE arrives as a failed write on the one connection that
    // deserves it. This must be set before the first connection is served.
    _ = signal(SIGPIPE, SIG_IGN)
    Self.raiseDescriptorLimit()

    do {
      try openSocket()
      listener.withLock { $0.startupError = nil }
    } catch {
      listener.withLock { $0.startupError = error.localizedDescription }
      throw error
    }
    // After the socket, and only once it is ours: a second copy that lost the
    // host lock must not take the port either.
    startHTTP()

    // One observer for every switch, rather than a call from each toggle. The
    // toggles are `@AppStorage` views spread over several panes, and the bug this closes
    // lived in the gap between them: the enable switch called `stopSessions`,
    // while "Allow writes" and every gate called nothing, so a node server kept
    // `send_message` or `find_codes` until its editor restarted. A defaults
    // write from anywhere arrives here, including one no view has been
    // written for yet.
    //
    // Posted for every defaults write in the process, window frames included,
    // which is fine: `settingsChanged` is a few reads per live server and
    // signals nothing unless a setting actually narrowed.
    if defaultsObserver == nil {
      defaultsObserver = NotificationCenter.default.addObserver(
        forName: UserDefaults.didChangeNotification, object: nil, queue: nil
      ) { [weak self] _ in self?.settingsChanged() }
    }
  }

  /// Raises the soft descriptor limit to 8192, or the hard limit if that is
  /// lower. An app starts at 256, and each HTTP session costs its connection,
  /// two socketpair ends, a wake pipe per held stream and, past its first
  /// call, a child's pipes: the 266 sessions of one busy Mac would run out.
  /// Logged either way, so a refusal is diagnosable.
  private static func raiseDescriptorLimit() {
    var limit = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &limit) == 0 else {
      hostLog("cupertino", .error, "descriptor limit unread: \(String(cString: strerror(errno)))")
      return
    }
    let wanted = min(limit.rlim_max, 8192)
    guard limit.rlim_cur < wanted else {
      hostLog("cupertino", .info, "descriptor limit \(limit.rlim_cur), at least 8192 already")
      return
    }
    let was = limit.rlim_cur
    limit.rlim_cur = wanted
    if setrlimit(RLIMIT_NOFILE, &limit) == 0 {
      hostLog("cupertino", .info, "descriptor limit raised from \(was) to \(wanted)")
    } else {
      hostLog(
        "cupertino", .error,
        "descriptor limit left at \(was), not raised to \(wanted): "
          + String(cString: strerror(errno)))
    }
  }

  /// Is another host answering on this path right now?
  ///
  /// `connect(2)` is the only honest test: the file outlives the process that
  /// made it, and `stat` cannot tell a live socket from wreckage.
  ///
  /// Kept ONLY as the courtesy check in `openSocket`, never again as the way
  /// two hosts exclude each other — that is the lock's job. The distinction is
  /// the whole lesson: this answers "is anyone there *right now*", which stops
  /// being true the instant it returns.
  ///
  /// Closed immediately: a probe, not a session. The far end sees a connection
  /// that hangs up before the handshake, which `serve` already tolerates.
  private func socketIsLive(_ address: sockaddr_un) -> Bool {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return address.withSockaddr { connect(fd, $0, $1) } == 0
  }

  /// Where the single-instance lock lives. A sibling of the socket, so the two
  /// cannot end up in different directories.
  private static var lockPath: String {
    (BridgeProtocol.socketDirectory as NSString).appendingPathComponent("cupertino.lock")
  }

  /// Take the host lock, or fail saying who has it.
  ///
  /// This replaces a `connect`-probe followed by `unlink`, and the reason is
  /// that check-then-act is not an exclusion mechanism. The probe asked "is
  /// anyone answering?" and the answer was only true at the instant it was
  /// asked: an incumbent that was restarting, paused under a debugger, or busy
  /// enough to not accept in time read as absent — and the loser then UNLINKED
  /// a live socket and bound its own over the top.
  ///
  /// MEASURED, in the wild: two hosts, both holding
  /// `…/io.mgcrea.cupertino/cupertino.sock` in `lsof`, one with 62 live
  /// sessions and one with 36. The evicted host kept accepting on an inode no
  /// path pointed at any more, so every NEW bridge reached the other copy — a
  /// development build with no Full Disk Access — and every mail tool reported
  /// the grant as missing while System Settings showed it granted.
  ///
  /// `flock` cannot be raced: the kernel owns it, `LOCK_NB` fails instead of
  /// waiting, and it is released on close AND on death. That last part is what
  /// the unlink was really for — clearing the wreckage of a crash — and the
  /// kernel does it correctly, which a heuristic cannot.
  ///
  /// `closeOnExec` matters as much as the lock. Without it every spawned server
  /// inherits this descriptor, and a wedged server would go on holding the lock
  /// after Cupertino quit — locking out the next launch with no process anyone
  /// could see. Same argument as the listening socket below.
  private func claimHostLock() throws {
    let path = Self.lockPath
    let fd = open(path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else {
      throw HostError.socketFailed("could not open \(path): \(errnoText())")
    }
    closeOnExec(fd)

    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      // Read before closing: the holder's note is readable by anyone, the lock
      // only stops a second *writer* of the socket.
      let holder = Self.lockHolder()
      close(fd)
      throw HostError.lockHeld(by: holder)
    }

    // Write down who we are, so the next loser gets a sentence naming a path
    // instead of "another copy". Truncate first: a longer previous line would
    // otherwise leave a tail behind this one.
    ftruncate(fd, 0)
    lseek(fd, 0, SEEK_SET)
    let identity = "\(getpid())\t\(Bundle.main.bundlePath)\n"
    _ = writeAll(fd, Data(identity.utf8))

    lockFD = fd
  }

  /// The path the current lock holder wrote down, if it wrote one.
  ///
  /// Best effort by construction — a holder that died mid-write, or an older
  /// build that never wrote anything, both yield nil and the caller says less
  /// rather than saying something wrong.
  private static func lockHolder() -> String? {
    guard let data = FileManager.default.contents(atPath: lockPath),
      let line = String(data: data, encoding: .utf8)?
        .split(separator: "\n").first
    else { return nil }
    let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    return "\(parts[1]) (pid \(parts[0]))"
  }

  private func openSocket() throws {
    let path = BridgeProtocol.socketPath
    guard let address = unixAddress(path) else { throw HostError.pathTooLong(path) }

    // Through the helper, which sets 0700 and chmods an existing directory to
    // match. This runs first at launch, so a bare createDirectory here is what
    // decided the mode for everything else that lives beside the socket — the
    // audit log included — and it was leaving the default 0755.
    try AppSupport.ensureDirectory()

    // Exclusion first, and everything below is safe because of it.
    try claimHostLock()

    // Belt and braces, for one specific case: a copy that predates the lock.
    //
    // An older build never opens the lock file, so ours is uncontended and we
    // would sail past it and unlink a socket that a running host is still
    // serving — reintroducing the exact eviction this change exists to stop,
    // for as long as both versions are installed. That window is not
    // hypothetical: the `-dev` entries and the installed copy are routinely
    // different builds.
    //
    // So ask the socket too. This is NOT the exclusion mechanism — the lock is,
    // and a probe on its own is the check-then-act that failed. It is a
    // one-way courtesy to a version that cannot answer for itself: if somebody
    // is serving, stand down and say so.
    if socketIsLive(address) {
      close(lockFD)
      lockFD = -1
      throw HostError.alreadyServing(path)
    }

    // NOW the unlink is unconditional and correct. A socket file is a
    // filesystem entry that outlives the process that made it, so a stale one
    // would fail `bind` with EADDRINUSE forever — but holding the lock is proof
    // that whatever left this entry behind is gone, so there is nothing live to
    // destroy.
    unlink(path)

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw HostError.socketFailed(errnoText()) }

    // bind() creates the socket file with the process umask applied, so between
    // it and the chmod below there is a window where the mode is whatever the
    // launching environment happened to set. One syscall wide, and it brokers
    // whole-disk access, so close it rather than reason about how narrow it is.
    // Process-wide, briefly: everything this app writes is meant to be private.
    let inheritedMask = umask(0o077)
    let bindResult = address.withSockaddr({ bind(fd, $0, $1) })
    umask(inheritedMask)
    guard bindResult == 0 else {
      let detail = errnoText()
      close(fd)
      throw HostError.socketFailed(detail)
    }
    // Only this user may connect. The socket brokers whole-disk access; it is
    // not something to leave group- or world-writable.
    chmod(path, 0o600)

    guard listen(fd, 8) == 0 else {
      let detail = errnoText()
      close(fd)
      throw HostError.socketFailed(detail)
    }

    // Every server this host spawns would otherwise inherit the listening
    // socket, so a wedged server would keep the socket alive after Cupertino
    // quit and later connections would hang against a listener nobody is
    // accepting on.
    closeOnExec(fd)

    // Remember which inode we bound, so `socketWatch` can tell our socket from
    // somebody else's file at the same path.
    var bound = stat()
    let identity = stat(path, &bound) == 0 ? (dev: bound.st_dev, ino: bound.st_ino) : nil
    listener.withLock {
      $0.fd = fd
      $0.boundIdentity = identity
    }
    hostLog("cupertino", .info, "listening at \(path)")
    onDedicatedThread("cupertino.accept") { [weak self] in self?.acceptLoop(fd) }
    startSocketWatch()
  }

  /// Starts the loopback HTTP listener, on `port` or the configured one. A
  /// port somebody else holds is logged and kept in `httpStartupError`, and
  /// the bind's own reason is returned; the unix socket is unaffected.
  @discardableResult
  private func startHTTP(port: Int? = nil) -> String? {
    let (configured, tokens) =
      Self.httpOverride ?? (HTTPListener.configuredPort, HTTPTokens.shared)
    let port = port ?? configured
    let listener = HTTPListener(port: port, tokens: tokens, host: self)
    do {
      try listener.start()
      http.withLock {
        $0.listener = listener
        $0.port = port
        $0.startupError = nil
      }
      return nil
    } catch {
      let detail =
        "HTTP endpoint not listening on 127.0.0.1:\(port): \(error.localizedDescription). "
        + "Clients wired over a bridge are unaffected."
      hostLog("cupertino", .error, detail)
      http.withLock {
        $0.listener = nil
        $0.startupError = detail
      }
      return error.localizedDescription
    }
  }

  /// Ends every HTTP session `client`'s token opened, as a hang-up would,
  /// for Reset token. The revoke already refuses its next request; this is
  /// what closes a GET stream that would otherwise go on delivering.
  func endHTTPSessions(of client: String) {
    httpListener?.endSessions(where: { $0.client == client })
  }

  /// Moves the HTTP listener to `port`, for the Settings field: a listener is
  /// bound there first, and only once it is does the old one stop, ending the
  /// HTTP sessions open on it as a restart ends them. A port that cannot be
  /// bound changes nothing at all, no session ends, and the reason is
  /// returned; the caller writes the setting only on nil, so the stored port
  /// always names the one being served.
  ///
  /// It never touches a client config itself: the Settings field asks
  /// `ClientWiring.rewireAll` afterwards, where that runs, and elsewhere
  /// entries naming the old port read as stale until Update rewrites them.
  ///
  /// Refused on a copy that is not the host, one that lost the lock or was
  /// evicted: `start` leaves HTTP off there, and two copies each answering half
  /// the clients is what that prevents.
  func moveHTTP(to port: Int) -> String? {
    guard listener.withLock({ $0.fd >= 0 }) else {
      return "This copy of Cupertino is not serving, so its port was not changed. "
        + "See the main window."
    }
    let tokens = Self.httpOverride?.tokens ?? HTTPTokens.shared
    let next = HTTPListener(port: port, tokens: tokens, host: self)
    do {
      try next.start()
    } catch {
      let (serving, previous) = http.withLock { ($0.listener != nil, $0.port) }
      let refused = "Could not listen on 127.0.0.1:\(port): \(error.localizedDescription)."
      hostLog("cupertino", .info, "HTTP endpoint not moved. " + refused)
      // The refusal is the pane's to show, not the window's: nothing is
      // wrong with what is being served.
      guard serving, let previous else {
        return refused + " The HTTP endpoint is still not listening; see the main window."
      }
      return refused + " Cupertino is still on \(previous)."
    }
    let old = http.withLock { state -> HTTPListener? in
      defer {
        state.listener = next
        state.port = port
        state.startupError = nil
      }
      return state.listener
    }
    old?.stop()
    return nil
  }

  /// Ends every HTTP session and stops listening, before the unix socket goes,
  /// so no HTTP session is admitted on the way down.
  private func stopHTTP() {
    let listener = http.withLock { state -> HTTPListener? in
      defer { state.listener = nil }
      return state.listener
    }
    listener?.stop()
  }

  /// Serves one internal connection exactly as an accepted socket is served:
  /// `fd` is one end of a socketpair the HTTP listener holds the other end
  /// of, and it goes through the same handshake, admission, licence gate,
  /// deferral and teardown. `serve` owns `fd` from here and closes it once.
  func serveInternal(_ fd: Int32) {
    closeOnExec(fd)
    onDedicatedThread("cupertino.session") { self.serve(fd, transport: "http") }
  }

  func stop() {
    stopHTTP()
    if let defaultsObserver {
      NotificationCenter.default.removeObserver(defaultsObserver)
      self.defaultsObserver = nil
    }

    // Taken out under the lock and closed outside it, so the watch and this
    // cannot both close the same descriptor.
    let (fd, watch, identity) = listener.withLock { state in
      let taken = (state.fd, state.socketWatch, state.boundIdentity)
      state.fd = -1  // read by acceptLoop to tell a deliberate stop from a failure
      state.socketWatch = nil
      state.boundIdentity = nil
      return taken
    }
    watch?.cancel()
    if fd >= 0 { close(fd) }

    // Only OUR socket, and only while it is still ours. This used to unlink the
    // path unconditionally, so quitting a second copy — one whose `start` threw
    // `lockHeld` and never bound anything — deleted the running copy's socket on
    // the way out, and every bridge after that found nothing to connect to. Not
    // holding the lock means we never bound; a different inode at the path means
    // somebody bound over us and the file is theirs.
    if lockFD >= 0, let identity {
      var now = stat()
      if stat(BridgeProtocol.socketPath, &now) == 0, now.st_dev == identity.dev,
        now.st_ino == identity.ino
      {
        unlink(BridgeProtocol.socketPath)
      }
    }

    // Closing releases the flock. The file itself stays: unlinking a lock file
    // is how two processes end up locking two different inodes and both winning.
    if lockFD >= 0 {
      close(lockFD)
      lockFD = -1
    }
  }

  /// Stop every server process this host spawned, for a quit or an update
  /// relaunch: SIGTERM, then SIGKILL for any still there after a short grace.
  /// Blocks for at most the grace and a second; see `ChildTermination`.
  ///
  /// Call `stop` first, so no new connection spawns a server after the sweep.
  /// A session already connected and still deferred would spawn one at its
  /// first call, during the grace below, so those are closed here first, as a
  /// narrowing closes them: the client sees the end of stream and reconnects
  /// to whichever copy comes next. One between the two maps, starting its
  /// server at this instant, can still land after the snapshot; that server
  /// exits on the end of its stdin when this process does.
  ///
  /// From the host's own table, never from `Sessions`. That list is observation
  /// for the Activity window, and an in-process session is filed there under the
  /// app's OWN pid — so signalling everything in it had Cupertino SIGTERM itself
  /// partway through the loop, before `stop` ran. A demo-seeded session's pid is
  /// a number somebody made up, which is worse. In-process sessions need no
  /// signal: they are threads of this process and end with it.
  func terminateChildren() {
    // An HTTP session's internal stream is shut down, as a socket hang-up
    // would be: its node child gets the end of its stdin, or its in-process
    // session tears down. `stop` normally ended them already.
    httpListener?.endSessions(where: { _ in true })
    for (_, surface) in closeDeferred({ _, _ in true }) {
      hostLog(surface, .info, "session closed before its server started, for the quit")
    }
    let me = getpid()
    let processes = serverProcesses.withLock { Array($0.values) }
      .filter { $0.processIdentifier != me }
    for process in processes {
      hostLog("cupertino", .info, "stopping server (pid \(process.processIdentifier))")
    }
    // Shell's windows and runs first, so each call ends now and records how it ended while the
    // servers below are given their grace.
    ShellServer.stopAll()
    ChildTermination.terminateAll(processes, grace: 3)
    // A run's group, backgrounded children and all: one left behind keeps every grant this app
    // holds with nothing supervising it.
    ChildTermination.terminateGroups(ShellRunner.live.map(\.pid), grace: 3)
    // Each Shell call writes its line on the way out, and the line is written on a queue of its
    // own. Wait briefly for the calls, then for the queue, or a refusal recorded just before
    // quit goes with the process.
    let calls = Date().addingTimeInterval(1)
    while ShellServer.openCalls > 0, Date() < calls { Thread.sleep(forTimeInterval: 0.02) }
    // Again: a call that passed its last cancel check just before `stopAll` can spawn after the
    // snapshot above, and its own kill comes after a grace longer than that wait.
    ChildTermination.terminateGroups(ShellRunner.live.map(\.pid), grace: 3)
    ShellRecord.drain()
  }

  // MARK: - Noticing eviction

  /// Watch for our socket being replaced underneath us.
  ///
  /// The lock makes this nearly impossible between two builds that both have
  /// it — but "nearly" is doing real work: an older build predating the lock,
  /// or a stray `rm` of the socket, can still leave this host accepting on an
  /// inode that no path points at. That state is invisible from the inside,
  /// which is exactly what made it cost 3½ hours of a working day: the host
  /// looked healthy, kept its existing sessions, and quietly took no new ones.
  ///
  /// Five seconds because the cost is one `stat` and the thing being caught is
  /// measured in hours.
  private func startSocketWatch() {
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 5, repeating: 5)
    timer.setEventHandler { [weak self] in self?.checkStillBound() }
    listener.withLock { $0.socketWatch = timer }
    timer.resume()
  }

  private func checkStillBound() {
    guard let want = listener.withLock({ $0.fd >= 0 ? $0.boundIdentity : nil }) else { return }

    var now = stat()
    let lost: String?
    if stat(BridgeProtocol.socketPath, &now) != 0 {
      lost = "the socket file was removed"
    } else if now.st_dev != want.dev || now.st_ino != want.ino {
      lost = "another process replaced the socket file"
    } else {
      lost = nil
    }
    guard let reason = lost else { return }

    // Stop rather than re-bind. Re-binding is how two hosts take turns evicting
    // each other forever, and the honest state to be in is "not serving, and
    // saying so" — `startupError` is what the Settings window reads.
    let detail =
      "\(reason) — this copy is no longer reachable and has stopped serving. "
      + "Quit any other copy of Cupertino, then reopen this one."
    // `boundIdentity` is kept: `stop` compares the path against it, and a path
    // that now names somebody else's socket is not ours to unlink.
    let taken = listener.withLock { state -> (fd: Int32, watch: DispatchSourceTimer?)? in
      // `stop` got here first, and there is nothing left to retire.
      guard state.fd >= 0 else { return nil }
      let taken = (fd: state.fd, watch: state.socketWatch)
      state.fd = -1  // read by acceptLoop to tell a deliberate stop from a failure
      state.socketWatch = nil
      state.startupError = detail
      return taken
    }
    guard let taken else { return }
    hostLog("cupertino", .error, detail)
    taken.watch?.cancel()
    close(taken.fd)
    // The HTTP port too: whichever copy evicted this one serves HTTP as well,
    // and two copies each answering half the clients is the state this stops.
    stopHTTP()
  }

  /// Accept forever, and treat "forever" literally.
  ///
  /// Returning from here retires the socket for the lifetime of the app: the
  /// path stays bound, so `connect` still succeeds and a bridge sits waiting on
  /// a handshake reply that will never come. Every transient reason `accept`
  /// can fail — a peer that hung up between connect and accept, a momentary
  /// descriptor shortage — is therefore recovered from rather than fatal.
  private func acceptLoop(_ fd: Int32) {
    while true {
      let client = accept(fd, nil, nil)
      if client < 0 {
        let failure = errno  // read before hostLog, which may clobber it
        // Stopped deliberately. Compared with `fd` rather than with -1, so a
        // listener retired and replaced never keeps this loop alive.
        if listener.withLock({ $0.fd }) != fd { return }
        switch failure {
        case EINTR, ECONNABORTED:
          continue
        case EMFILE, ENFILE, ENOMEM, ENOBUFS:
          // The listener is fine; the machine is out of something. Back off so
          // this does not spin, and let whatever is holding the descriptors
          // release them.
          hostLog("cupertino", .error, "accept deferred: \(String(cString: strerror(failure)))")
          usleep(100_000)
          continue
        default:
          hostLog("cupertino", .error, "accept failed: \(String(cString: strerror(failure)))")
          return
        }
      }
      // Not inherited by the servers: a connection belongs to the host, and a
      // server holding a copy of some *other* client's socket keeps that client
      // from ever seeing EOF.
      closeOnExec(client)
      onDedicatedThread("cupertino.session") { [weak self] in
        self?.serve(client, transport: "socket")
      }
    }
  }

  // MARK: - One connection

  /// `transport` is how the client came in, `"socket"` or `"http"`, for the
  /// Activity row: past this point the two are the same kind of descriptor.
  private func serve(_ client: Int32, transport: String) {
    defer { close(client) }

    // The bridge protects ITSELF with the same deadline on the same phase. This
    // is the other end of it: any process running as this user can connect, and
    // one that then sends nothing used to pin a session thread and a descriptor
    // here until it exited.
    var deadline = timeval(tv_sec: BridgeProtocol.handshakeTimeoutSeconds, tv_usec: 0)
    setsockopt(
      client, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size))

    let handshake = readLine(client, max: 256)

    // Cleared before anything else reads this descriptor, and that is
    // load-bearing rather than tidy: `InProcessRPC.nextLine` and `pump` both
    // keep reading it and both treat a negative read as end of stream, so a
    // deadline left in place would kill every session that idled 15 seconds —
    // which is most of them. Past the handshake, blocking forever is correct.
    var forever = timeval(tv_sec: 0, tv_usec: 0)
    setsockopt(
      client, SOL_SOCKET, SO_RCVTIMEO, &forever, socklen_t(MemoryLayout<timeval>.size))

    let line: String
    switch handshake {
    case .line(let text):
      line = text
    case .timedOut:
      hostLog(
        "cupertino", .error,
        "refused a connection that sent no handshake within "
          + "\(BridgeProtocol.handshakeTimeoutSeconds)s")
      reply(
        client,
        "err no handshake within \(BridgeProtocol.handshakeTimeoutSeconds)s — connected but "
          + "sent nothing")
      return
    case .closed, .failed, .tooLong:
      reply(client, "err malformed handshake")
      return
    }
    let parts = line.split(separator: " ").map(String.init)
    guard parts.count == 2 || parts.count == 3, parts[0] == BridgeProtocol.version else {
      reply(client, "err unsupported protocol '\(line)'")
      return
    }

    // Over HTTP the line is the listener's own, `<surface> client=<id>`, and
    // the peer of a socketpair is this very process, so the pid checks below
    // would pass `self` and judge a lend against this app. Defence in depth:
    // the branches the unix socket alone may reach are refused outright here.
    if transport == "http",
      parts[1] == BridgeProtocol.storeLane
        || (parts.count == 3 && !parts[2].hasPrefix(BridgeProtocol.clientPrefix))
    {
      hostLog(
        "cupertino", .error,
        "refused an internal HTTP session: self, for= and the store lane are socket-only")
      reply(client, "err self, for= and the store lane are not served over HTTP")
      return
    }

    // ─── the store lane ──────────────────────────────────────────────────────
    //
    // `cupertino/1 store for=voice-memos` — the node server this app spawned for
    // a surface, asking to save into that app's own store. `store` is a verb in
    // the place a surface goes, so it is read before the table below and never
    // comes back as an unknown server.
    //
    // It is admitted the way the lend below is, and for the same reason: the
    // line is a claim, the peer pid is the check. `StoreLane.admit` refuses
    // unless `for=` names a surface with a lane AND the process that connected
    // is the server this host spawned for that very surface. Without the pid,
    // any process running as this user could rename or delete somebody's
    // recordings through the app's Full Disk Access grant.
    //
    // Past admission the borrower is the surface for the enablement gate that
    // follows, so a store connection is refused when its own surface is
    // switched off. The licence gate is skipped: the server's own connection
    // already answered it — see the gate. No gate of its own.
    var storeFor: Surface?
    if parts[1] == BridgeProtocol.storeLane {
      guard parts.count == 3, parts[2].hasPrefix(BridgeProtocol.onBehalfOfPrefix) else {
        reply(client, "err malformed handshake '\(line)'")
        return
      }
      let borrowerId = String(parts[2].dropFirst(BridgeProtocol.onBehalfOfPrefix.count))
      let peerSurface = peerPID(client).flatMap { pid in serverPIDs.withLock { $0[pid]?.surface } }
      if let refusal = StoreLane.admit(borrowerId: borrowerId, peerSurface: peerSurface) {
        hostLog(
          StoreLane.surfaces.contains(borrowerId) ? borrowerId : "cupertino", .error,
          "refused a store connection: \(refusal)")
        reply(client, BridgeProtocol.errorPrefix + refusal)
        return
      }
      // Unreachable while every lane surface is in the table, and a refusal
      // rather than a crash if one ever is not.
      guard let borrower = Surface.named(borrowerId) else {
        reply(client, "err unknown server '\(borrowerId)'")
        return
      }
      storeFor = borrower
    }

    // Validate against the closed table. This is the same invariant
    // native/launcher.c held by compiling its paths in: a caller names a
    // surface, never a path, so this can never be turned into a
    // read-anything-with-my-permissions gadget.
    guard let surface = storeFor ?? Surface.named(parts[1]) else {
      reply(client, "err unknown server '\(parts[1])'")
      return
    }

    // ─── the internal channel ────────────────────────────────────────────────
    //
    // `cupertino/1 desktop for=mail` — a node server this app spawned asking to
    // borrow an in-process surface for its OWN application. Mail's composer is
    // the case it exists for: it needs Accessibility, and reaching it through
    // System Events costs a SECOND grant (Automation to System Events) and
    // 47 ms per attribute read against the native driver's 0.2 ms.
    //
    // Three things make this safe to serve, and none of them is the handshake
    // line, which is just a claim by whoever opened the socket:
    //
    //   1. The peer pid must be a server THIS host spawned, and `serverPIDs`
    //      already records which surface each pid is. So the claim is checked
    //      against the process rather than believed: a mail server can only ever
    //      say `for=mail`, and anything else on the machine — including a
    //      genuine MCP client — is not in that map at all. Without this the
    //      channel would be a way for any same-user process to borrow the app's
    //      Accessibility grant, which is the whole thing the app's identity is
    //      supposed to hold on the user's behalf.
    //   2. The gates answered to are the BORROWER's. Mail's composer must not
    //      require somebody to switch on Desktop — the consent that governs
    //      reaching Mail's own window is Mail's — and equally it must not
    //      escape Mail being switched off.
    //   3. The reach is pinned to the borrower's own bundle id, and `.only`
    //      is not widened by `allowAnyApp`. A capability has no bundleID, so it
    //      cannot borrow: there is no app it would be borrowing FOR.
    var lentTo: Surface?
    /// The borrower's pid, once it has been checked against `serverPIDs`.
    var lentPeer: Int32?
    /// Which client's config this connection came from, when it says.
    ///
    /// A claim, and deliberately an unverified one — unlike `for=` below, which
    /// is checked against the peer pid. Nothing is granted on the strength of
    /// it: the only thing it decides is whether the tool listing is fronted,
    /// and a client that lied would get the listing it asked for. There is no
    /// reason to lie and nothing gained by it.
    var wiredClient: String?
    // A store connection's third field is its own `for=`, read above, and is
    // not a lend: both branches below are for the surfaces in the table only.
    if storeFor == nil, parts.count == 3, parts[2] != BridgeProtocol.selfSuffix,
      parts[2].hasPrefix(BridgeProtocol.clientPrefix)
    {
      let claimed = String(parts[2].dropFirst(BridgeProtocol.clientPrefix.count))
      guard BridgeProtocol.isWellFormedClient(claimed) else {
        reply(client, "err malformed handshake '\(line)'")
        return
      }
      wiredClient = claimed
    } else if storeFor == nil, parts.count == 3, parts[2] != BridgeProtocol.selfSuffix {
      guard parts[2].hasPrefix(BridgeProtocol.onBehalfOfPrefix) else {
        reply(client, "err malformed handshake '\(line)'")
        return
      }
      let borrowerId = String(parts[2].dropFirst(BridgeProtocol.onBehalfOfPrefix.count))
      guard surface.runtime == .swift else {
        reply(client, "err '\(surface.id)' is not served in-process and cannot be lent")
        return
      }
      // In-process is necessary and not sufficient. `simulator` is served
      // in-process and pins its own reach, so lending it would hand a node
      // server a driver for an app that is not the borrower's — the exact
      // shape the scope below exists to prevent. Only the generic driver lends.
      guard surface.id == "desktop" else {
        reply(client, "err '\(surface.id)' cannot be lent; only desktop can")
        return
      }
      guard let borrower = Surface.named(borrowerId), borrower.bundleID != nil else {
        reply(client, "err unknown or app-less borrower '\(borrowerId)'")
        return
      }
      guard let peer = peerPID(client), serverPIDs.withLock({ $0[peer]?.surface }) == borrower.id
      else {
        hostLog(
          surface.id, .error,
          "refused a lend to '\(borrowerId)': the caller is not a \(borrowerId) server")
        reply(client, "err this connection is not a \(borrowerId) server")
        return
      }
      lentTo = borrower
      lentPeer = peer
    }

    // ─── the app talking to itself ───────────────────────────────────────────
    //
    // `cupertino/1 mail self` — the Chat pane, reaching a surface by exactly
    // the path an editor reaches it by. The pane could have spawned its own
    // child on a pipe; going through here instead is what makes its calls real
    // ones, subject to the same gates and visible in the same Log.
    //
    // The word is a claim, and the kernel is the check: `peerPID` reads
    // LOCAL_PEERPID, which XNU records from whoever called `connect(2)`, so no
    // other process on this machine can produce this pid. That is the same
    // thing the `for=` channel above rests on.
    //
    // Requiring the word AS WELL AS the pid is deliberate. "Any connection from
    // our own process is exempt" would be a property of the process, and the
    // next thing in this app to open this socket would inherit the exemption
    // with nothing in its diff to show it.
    let isSelf =
      parts.count == 3 && parts[2] == BridgeProtocol.selfSuffix
      && peerPID(client) == getpid()
    if parts.count == 3 && parts[2] == BridgeProtocol.selfSuffix && !isSelf {
      hostLog(surface.id, .error, "refused a 'self' handshake from another process")
      reply(client, "err this connection is not Cupertino")
      return
    }

    // Every gate below answers for the borrower when there is one. `authority`
    // is the surface whose switches govern this connection; `surface` stays the
    // one being served.
    let authority = lentTo ?? surface

    // The backstop for a config entry nothing removed. Switching a surface off
    // takes its entry out of every client already wired — see
    // `ClientWiring.rewireAll` — but not out of a folder's `.mcp.json`, a client
    // wired to another copy of the app, or a Debug build's clients, so a
    // surface switched off here can still be spawned. This is where that ends.
    //
    // Before the licence gate, and deliberately. Enablement is a fact about the
    // user's own configuration rather than about payment, and offering to sell a
    // licence for a surface somebody has just switched off sends them to the
    // wrong screen. It also keeps the trial out of it: the path below logs the
    // remaining window and `run` files the pid into `trialPIDs`, and burning
    // either on a connection that is about to be refused would be wrong.
    //
    // `Surface.named` above is deliberately NOT filtered to the enabled set.
    // Narrowing it would collapse "switched off" into "unknown server", which is
    // a different sentence, logged against a different surface id — namely none.
    guard SurfaceSettings.isEnabled(authority) else {
      hostLog(surface.id, .error, "refused: \(authority.id) is off")
      reply(
        client,
        "err \(authority.displayName) is switched off in Cupertino — turn it back on "
          + "in the app, or remove this server from your client's configuration")
      return
    }

    // The licence gate, and the only one in the app.
    //
    // Here rather than a few lines further down because this is the last point
    // where nothing has been spawned and no `ok` has been sent. Past
    // `reply(client, BridgeProtocol.ok)` the socket belongs to JSON-RPC and
    // there is no channel left to refuse on.
    //
    // What stops is the relay — the brokered Full Disk Access grant, which is
    // the thing actually being sold. Writes are NOT gated and must not be:
    // docs/licensing.md rules that out, because it would make the free tier the
    // safe one and the paid tier the dangerous one.
    //
    // A key or an open trial window, and nothing else is consulted.
    //
    // Refusing here is necessary and nowhere near sufficient for the trial. An
    // MCP host opens one stdio connection when the editor launches and keeps it
    // for the life of that editor, so a gate that only turned away *new*
    // connections would hand out a thirty-minute window that really expired
    // whenever somebody next quit Cursor. `endTrialSessions` closes the ones
    // admitted here; this is the point that records which those are.
    //
    // Logged as well as replied. The bridge relays this sentence to its MCP
    // host, where it lands in a log file nobody opens; the Activity window is
    // where someone will actually look for it.
    //
    // The Chat pane is carved out, and the carve-out is this narrow on purpose.
    // What is sold is the relay — a client using Cupertino to reach a surface
    // it could not reach itself. The pane is not a relay: the frames are the
    // app's own, and refusing to let somebody see their own Mail listed inside
    // the app that is asking them to pay for it would make the licence look
    // like the thing that broke.
    //
    // It also means an expired trial cuts off the user's editors while the pane
    // keeps answering. That asymmetry is intended, and the pane says so.
    //
    // AFTER the enablement check above and before anything is spawned. A chat
    // that could reach a switched-off surface would break the one promise the
    // sidebar makes, and enablement is a fact about configuration rather than
    // about payment — which is the argument that comment already makes.
    //
    // A store connection skips it, and its trial bookkeeping with it. By
    // admission the peer is a server this host spawned, and that server's own
    // connection has already answered the licence question — or was the Chat
    // pane's licence-exempt `self` connection. Asking again would invert the
    // rule above: the pane would read Voice Memos and have every write refused,
    // and on a trial the lane would be shut at the window's end while the
    // pane's server, which is not in `trialPIDs`, went on reading. A trial still
    // ends the writes it admitted: that server is in `trialPIDs`, and
    // `endTrialSessions` signals it, which hangs up its store connection.
    //
    // A lend is the other connection that does not answer to the gate, and
    // `licenceDecision` says why. The peer is the borrower's own server, read
    // from `serverPIDs` above; its trial status is read from `trialPIDs` by the
    // same pid, so a lend made for a trial-admitted server is closed with it.
    var onTrial = false
    if storeFor == nil {
      let borrowerOnTrial = lentPeer.map { peer in trialPIDs.withLock { $0.contains(peer) } }
      switch Self.licenceDecision(
        isSelf: isSelf, lent: lentTo != nil, borrowerOnTrial: borrowerOnTrial ?? false,
        entitlement: Entitlement.current)
      {
      case .admit(let trial):
        onTrial = trial
        if trial { hostLog(surface.id, .info, "trial: \(Trial.remainingText)") }
      case .refuse(let reason):
        hostLog(surface.id, .error, "refused: \(reason)")
        reply(
          client,
          "err \(reason) — open Cupertino to enter a licence key, or to start a "
            + "\(Int(Trial.duration / 60))-minute trial")
        return
      }
    }

    // Before the runtime branch below: the borrower is a node surface, and what
    // is served here is its lane, not the surface.
    if let borrower = storeFor {
      reply(client, BridgeProtocol.ok)
      serveStoreLane(borrower: borrower, client: client)
      return
    }

    // A swift-hosted surface is served here rather than spawned. There is no
    // node package to locate, and there could not be: ScreenCaptureKit is
    // unreachable from node and a server's PATH holds no `screencapture`. The
    // bridge cannot tell — it never parses JSON-RPC — so `--server=screen`
    // arrives by exactly the path `--server=mail` does.
    if surface.runtime == .swift {
      reply(client, BridgeProtocol.ok)
      serveInProcess(
        surface: surface, client: client, onTrial: onTrial, lentTo: lentTo, transport: transport)
      return
    }

    let binaries: ServerBinaries
    do {
      binaries = try (Self.locateOverride ?? ServerLocator.locate)(surface)
    } catch {
      let detail = error.localizedDescription
      hostLog(surface.id, .error, detail)
      reply(client, "err \(detail)")
      return
    }

    reply(client, BridgeProtocol.ok)
    run(
      surface: surface, binaries: binaries, client: client, onTrial: onTrial,
      isSelf: isSelf, wiredClient: wiredClient, transport: transport)
  }

  /// What the licence gate answers for one connection.
  enum LicenceDecision: Equatable {
    /// Admitted; `onTrial` files it for `endTrialSessions`.
    case admit(onTrial: Bool)
    /// Refused, with the reason the bridge relays.
    case refuse(String)
  }

  /// The licence gate's decision, apart from the socket it is replied on, so
  /// `host-check` can pin every case of it.
  ///
  /// Two connections do not answer to the gate, and both for the same reason:
  /// they are not a client reaching a surface through the relay.
  ///
  ///   * `self` — the Chat pane. `serve` gives the argument in full.
  ///   * A lend (`for=<surface>`). The peer pid has already been matched
  ///     against `serverPIDs`, which only `run` fills in, and `run` is
  ///     reached only past this gate or through the `self` exemption. So the
  ///     borrower has already been admitted, and asking again answers a
  ///     different question: whether the app may lend a server it spawned for
  ///     ITSELF. It used to ask anyway, so with an expired trial a Chat → Mail
  ///     reply or forward, or a Chat → Maps write, failed on the lend — and
  ///     reached the model as a missing Accessibility grant or a missing key,
  ///     neither of which was true.
  ///
  /// A lend's trial status is its borrower's, not the Mac's. One made for a
  /// server admitted on the trial must close when that server is reaped; one
  /// made for a server the app spawned for itself must not, or the trial
  /// running out would reach into the pane it exempts.
  static func licenceDecision(
    isSelf: Bool, lent: Bool, borrowerOnTrial: Bool, entitlement: Entitlement
  ) -> LicenceDecision {
    if isSelf { return .admit(onTrial: false) }
    if lent { return .admit(onTrial: borrowerOnTrial) }
    switch entitlement {
    case .licensed: return .admit(onTrial: false)
    case .trial: return .admit(onTrial: true)
    case .refused(let reason): return .refuse(reason)
    }
  }

  /// Close every server started on the trial, when the window closes.
  ///
  /// SIGTERM rather than SIGKILL, and rather than tearing down the socket from
  /// this end: the child gets to exit on its own, `run`'s pumps see EOF, the
  /// session is removed from the Activity window and the exit is logged by the
  /// same path as any other. The MCP host sees its server exit and reports a
  /// dropped connection; reconnecting lands on the refusal above, which is the
  /// sentence that explains why.
  ///
  /// An in-process session has no child to signal, so its socket is shut down
  /// instead: `nextLine` reads end of stream, the loop in `serveInProcess` ends,
  /// and the session closes by its ordinary path — the same outcome by the
  /// route that surface has.
  func endTrialSessions() {
    // A key entered during the window keeps everything running. The half hour
    // bought the answer it was for; taking the servers away from somebody who
    // has just paid because a timer they have already satisfied went off would
    // be indefensible.
    let licensed = LicenseStore.isLicensed
    // A node session admitted on the trial whose server has not started is in
    // neither `trialPIDs` nor `trialClients`. It is closed as an in-process one
    // is, and its client reconnects onto the refusal.
    //
    // Read BEFORE `trialPIDs`, and that order is the guarantee. `startServer`
    // writes the other way round: the pid into `trialPIDs` first, the session
    // out of `deferredSessions` second. So if this read finds the session gone,
    // its pid was already in `trialPIDs`, and the snapshot below, taken later,
    // has it. Reading `trialPIDs` first could miss both: the snapshot taken
    // before the insert, this read after the removal.
    let deferred = licensed ? [] : closeDeferred { _, entry in entry.onTrial }
    let pids = trialPIDs.withLock { live -> Set<Int32> in
      let taken = live
      live.removeAll()
      return taken
    }
    // Shut down under the lock, not after it: once an entry is out of the map
    // `serveInProcess` no longer waits for anything before `serve` closes the
    // descriptor, and a shutdown landing after that close could reach a socket
    // `accept` has since given the same number to.
    let closed = trialClients.withLock { live -> [String] in
      defer { live.removeAll() }
      guard !licensed else { return [] }
      for entry in live.values { shutdown(entry.fd, SHUT_RDWR) }
      return live.values.map(\.surface)
    }
    guard !licensed else { return }
    for pid in pids {
      hostLog("host", .info, "trial ended — stopping server (pid \(pid))")
      kill(pid, SIGTERM)
    }
    for surface in closed {
      hostLog(surface, .info, "trial ended — closing in-process session")
    }
    for (_, surface) in deferred {
      hostLog(surface, .info, "trial ended — closing a session whose server had not started")
    }
  }

  /// Stop every server running for one surface, when it is switched off.
  ///
  /// Without this, "off" is not off until every editor is restarted: an MCP host
  /// opens one stdio connection when it launches and keeps it for the life of
  /// that editor, so refusing new connections alone would leave the tools the
  /// user has just switched off sitting in a session that outlives the decision.
  ///
  /// SIGTERM, and by exactly the reasoning `endTrialSessions` gives: the child
  /// exits on its own, `run`'s pumps see EOF, the session leaves the Activity
  /// window and the exit is logged by the same path as any other.
  func stopSessions(for surface: Surface) {
    let pids = serverPIDs.withLock { live in
      live.filter { $0.value.surface == surface.id }.map(\.key)
    }
    for pid in pids {
      hostLog(surface.id, .info, "switched off — stopping server (pid \(pid))")
      kill(pid, SIGTERM)
    }
    for _ in closeDeferred({ _, entry in entry.surface == surface.id }) {
      hostLog(surface.id, .info, "switched off — closing a session whose server had not started")
    }
    if surface.id == "sound" { enforceRecordingGate() }
  }

  /// Stop every node server holding a setting that has since been switched off.
  ///
  /// The `stopSessions` guarantee, extended from the enable switch to "Allow
  /// writes" and to every gate. A node server reads its settings once at spawn
  /// and registers its tools once, so switching writes off left an editor that
  /// was already connected holding `send_message` until it restarted — while
  /// the in-process surfaces, which read per request, had already stopped. The
  /// only way to tell a node server is to stop it; its MCP host reconnects and
  /// gets a server spawned under the settings as they now are.
  ///
  /// Narrowing only — see `SpawnConfig.exceeds`. Each server is taken out of
  /// `serverPIDs` as it is chosen, so the stream of unrelated defaults writes
  /// that follows does not signal it again while it exits.
  ///
  /// Through the `Process`, not a bare pid, for the reason `endAfterGrace`
  /// gives: by the time this runs the child may have exited and been reaped,
  /// and its number may already be somebody else's.
  ///
  /// A lend has no spawn config of its own and needs none: it is served
  /// in-process and reads its BORROWER's switches per request.
  func settingsChanged() {
    // A session whose server has not started is narrowed by the same rule,
    // against the settings it was given at connect. Decided outside the lock,
    // which only takes out and shuts down what is still there: a session id is
    // never reused, so an entry still present is the one that was judged.
    let waiting = deferredSessions.withLock { $0 }
    let lost = waiting.compactMapValues { entry in
      Surface.named(entry.surface).flatMap { entry.config.narrowing(to: .current($0)) }
    }
    if !lost.isEmpty {
      for (session, surface) in closeDeferred({ session, _ in lost[session] != nil }) {
        hostLog(
          surface, .info,
          "\(lost[session] ?? "a setting switched off") — closing a session whose server had not started"
        )
      }
    }

    let spawned = serverPIDs.withLock { $0 }
    let narrowed = spawned.compactMapValues { config in
      Surface.named(config.surface).flatMap { config.narrowing(to: .current($0)) }
    }
    guard !narrowed.isEmpty else { return }

    // Claimed under the lock, so two observers racing each other — or this and
    // `run`'s own check — signal a server once.
    let claimed = serverPIDs.withLock { live in
      narrowed.compactMap { pid, reason in
        live.removeValue(forKey: pid).map { (pid: pid, surface: $0.surface, reason: reason) }
      }
    }
    for (pid, surface, reason) in claimed {
      guard let process = serverProcesses.withLock({ $0[pid] }), process.isRunning else { continue }
      hostLog(surface, .info, "\(reason) — stopping server (pid \(pid))")
      process.terminate()
    }
  }

  /// End a microphone recording the settings no longer allow.
  ///
  /// The enablement check in `serveInProcess` is per request, which is enough
  /// for a tool that answers and is done, and not for the one that keeps going. A
  /// recording outlives its call by design, so switching Sound or
  /// `allowRecording` off would otherwise leave the microphone live — and
  /// turning the gate off unregisters `stop_recording`, so nothing could end it.
  ///
  /// Reads the settings rather than trusting the caller's word for what
  /// changed, so a caller that only knows "something about Sound moved" can
  /// call it and be right. `stopSessions(for:)` and `GateToggle` are the two.
  func enforceRecordingGate() {
    guard let sound = Surface.named("sound") else { return }
    if !SurfaceSettings.isEnabled(sound) {
      SoundCapture.revoke("Sound was switched off")
    } else if !SurfaceSettings.isGateOn(sound, id: "allowRecording") {
      SoundCapture.revoke("recording was switched off")
    }
  }

  /// `lentTo` non-nil means the internal channel — see `serve`.
  ///
  /// The surface being SERVED and the surface whose switches GOVERN are then
  /// two different things, which is why they are two parameters rather than
  /// one. Everything read per request below reads the governing one.
  private func serveInProcess(
    surface: Surface, client: Int32, onTrial: Bool, lentTo: Surface? = nil, transport: String
  ) {
    let authority = lentTo ?? surface
    // The reach a borrower gets, fixed for the life of the connection because
    // it is a property of WHO is asking rather than of a preference. `.only`
    // is not widened by `allowAnyApp`; a lend that could be widened by flipping
    // a switch on another surface would not be a bound at all.
    let lentScope = lentTo?.bundleID.map { AccessibilityDriver.Scope.only([$0]) }
    let session = UUID()
    let pid = ProcessInfo.processInfo.processIdentifier
    // Filed against the BORROWER, not the surface being served. A lend is work
    // done for Mail; showing it in Activity as a Desktop session would put a
    // live Desktop row in front of somebody who has Desktop switched off, which
    // reads as the gate having failed. The log line below names what was lent,
    // so nothing is hidden by attributing it this way.
    Task(priority: Sessions.priority) { @MainActor in
      Sessions.shared.opened(id: session, surface: authority.id, pid: pid, transport: transport)
    }
    if onTrial { trialClients.withLock { $0[session] = (authority.id, client) } }
    defer {
      // First, and before `serve` closes the descriptor: see `trialClients`.
      if onTrial { _ = trialClients.withLock { $0.removeValue(forKey: session) } }
      // The disconnect `DriveActivity` once said was invisible. A session this
      // connection drove in ends shortly after, and the Mac is handed back.
      DrivingSession.connectionClosed(session)
      // A recording is this connection's as much as a driving session is. One
      // left running after its client went had nobody left to stop it — and if
      // the gate went off too, no tool left to stop it with.
      if surface.id == "sound" { SoundCapture.connectionClosed(session) }
      // A session approval and a cooldown belong to the connection, and end with it.
      if surface.id == "shell" { ShellServer.connectionClosed(session) }
      Task(priority: Sessions.priority) { @MainActor in Sessions.shared.closed(id: session) }
      hostLog(authority.id, .info, "server stopped")
    }

    let gates = SurfaceSettings.enabledGates(authority)
    hostLog(
      authority.id, .info,
      "server started (in-process) allowWrites=\(SurfaceSettings.allowWrites(authority)) "
        + "gates=[\(gates.joined(separator: ","))]"
        + (lentTo.map { _ in
          " — borrowed \(surface.id), scoped to \(authority.bundleID ?? "?")"
        } ?? ""))

    // The same observer `run` gives a Node server, fed one whole frame at a time
    // instead of by pumps. Nothing on this path used to call it, so every
    // Desktop, Simulator, Screen and Sound call was missing from the Activity
    // log and the audit file, and their sessions read zero calls.
    //
    // Not for a lend. Those verbs are how one Mail tool call does its work, and
    // that call is already recorded — by the observer on Mail's own connection,
    // against Mail. Recording its parts as well would count one request from the
    // agent as a dozen, filed under a surface the agent never called.
    let observer = lentTo == nil ? RequestObserver(surface: surface, session: session) : nil

    // Two threads, so a frame that arrives while a call runs is read at once.
    //
    // This one only reads. It used to handle each request before reading the
    // next, and a call can now last minutes (a shell command, a window waiting
    // for somebody), so a client's `notifications/cancelled` (Esc in Claude
    // Code) and its hanging up both went unseen until the call ended. Those two
    // are acted on here, through `InProcessCalls`, the moment they arrive.
    //
    // The worker handles every line in arrival order, exactly as this loop used
    // to, and is the only thread that writes to the client. Ordering is
    // unchanged because nothing but a cancel is acted on early: a second
    // request read mid-call waits in `pending` for the first, as it waited in
    // the socket before, and the client serialises per connection anyway.
    let pending = PendingLines()
    let finished = DispatchSemaphore(value: 0)
    onDedicatedThread("cupertino.session.worker") {
      defer { finished.signal() }
      // Which connection a driving verb arrived on, for `DrivingSession`. Set on
      // the thread that HANDLES calls, because that is where the driver reads
      // it, and a thread-local carries the id without changing a signature
      // between here and there.
      Thread.current.threadDictionary[DrivingSession.connectionKey] = session
      defer { Thread.current.threadDictionary.removeObject(forKey: DrivingSession.connectionKey) }

      // Ending the session from here is two steps where it used to be a return.
      // `pending` stops taking lines, and the socket is shut down so the reader,
      // blocked in `read`, sees end of stream and runs the same teardown a
      // hang-up does. Without the shutdown the reader would sit there for the
      // life of the editor with nobody answering. `serve` has not closed the
      // descriptor yet: it waits for the reader, which waits for this thread.
      func endSession() {
        pending.close()
        shutdown(client, SHUT_RDWR)
      }

      while let line = pending.next() {
        // Switching a surface off has to take effect without restarting every
        // editor. A node server is stopped with SIGTERM by `settingsChanged`; this
        // one has no pid of its own to signal — the app's own pid is in that map
        // for display only, and signalling it would kill Cupertino — so the check
        // lives here, on the request, which is the same guarantee by a different
        // route.
        guard SurfaceSettings.isEnabled(authority) else {
          hostLog(authority.id, .info, "switched off — closing session")
          endSession()
          return
        }

        // After the enablement check, so a request refused by closing is not
        // recorded as a call that was made.
        observer?.saw(Data("\(line)\n".utf8))

        // Read per request, so flipping a toggle takes effect without restarting
        // the editor, in either direction. A node server cannot re-read anything,
        // so its half of this is narrower: `settingsChanged` stops one when a
        // setting it was spawned with is switched OFF, and switching one on
        // reaches it only at the next spawn.
        //
        // WHICH server, and what each one has to be told, is `InProcessServers`'
        // single copy of that fact. It used to be spelled here and a second time
        // in `SurfaceCatalog`, and the second copy handed every swift-hosted
        // surface to `ScreenServer`.
        //
        // Inside a pool of its own. This thread lives as long as the connection,
        // and Foundation's JSON and bridging leave autoreleased objects behind on
        // every request, so without one they pile up until the client hangs up —
        // hours, for an editor session. Measured on a port of the Contacts server:
        // 96 MB after a thousand requests without the pool, 24 MB with it.
        let reply = autoreleasepool {
          InProcessServers.handle(
            line, surface: surface,
            allowWrites: SurfaceSettings.allowWrites(authority),
            gateOn: { SurfaceSettings.isGateOn(authority, id: $0) },
            surfaceEnabled: SurfaceSettings.isEnabled,
            opensApps: SurfaceSettings.opensApps,
            lentScope: lentScope, connection: session)
        }
        switch reply {
        case .message(let response):
          let frame = Data("\(response)\n".utf8)
          observer?.answered(frame)
          _ = writeAll(client, frame)
        case .noReply:
          continue
        case .noServer:
          // Unreachable: `runtime` comes from the closed table and every
          // swift-hosted surface has a case in `InProcessServers`. Logged rather than silent, because that
          // table and the dispatch are two places one fact lives, and a new
          // swift surface that forgets a case would otherwise hang rather than
          // say why.
          hostLog(surface.id, .error, "no in-process server for this surface")
          endSession()
          return
        }
      }
    }

    while let line = InProcessRPC.nextLine(client) {
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      // Acted on before it is queued, which is the point: the call it names is
      // running on the worker right now. Then queued like any other line, so
      // the observer still records it and the surface still sees it.
      //
      // In a pool for the reason the worker's handling is: this thread lives as
      // long as the connection, and the parse leaves autoreleased objects.
      autoreleasepool {
        if let id = InProcessCalls.cancelledRequestId(in: line) {
          InProcessCalls.cancel(connection: session, requestId: id)
        }
      }
      pending.push(line)
    }

    // End of stream: the client hung up, its socket was shut down (a trial that
    // ended, or the worker ending the session), or a read failed. Every call is
    // called off first, so the worker is not left finishing a command nobody
    // will read. That includes the ones that have not registered yet: a request
    // still queued, or one the worker has dequeued and not reached `register`
    // with, meets a closed connection when it does and is cancelled there.
    // Lines already queued are still handled, as they would have been when this
    // was one loop, so a surface that registers nothing behaves as it did.
    //
    // The worker is joined before the `defer` above, so a driving session or a
    // recording is never torn down under a call still using it, and only then
    // is the connection forgotten: nothing on it can register after that.
    InProcessCalls.cancelAll(connection: session)
    pending.close()
    finished.wait()
    InProcessCalls.forget(connection: session)
  }

  /// The store lane past its `ok`: one JSON-RPC reply line per request line,
  /// for `borrower`, whose switches govern every line — see `serve`.
  ///
  /// One thread that reads, handles and writes, where `serveInProcess` splits a
  /// reader from a worker. That split is there so a cancel or a hang-up is seen
  /// while a call runs for minutes. A lane call is one Core Data save, a few
  /// milliseconds, the lane has no cancel, and the node client sends one
  /// request and waits for its reply before the next, so there is nothing to
  /// read mid-call. This is already `serve`'s dedicated session thread.
  ///
  /// Nothing goes to the observer or to `Sessions`: the lane is how one tool
  /// call on the borrower's own connection does its work, and that call and
  /// that session are already recorded there, as for a lend.
  ///
  /// Not in `trialClients`: the lane answers to its server's own admission, and
  /// a trial ends it by signalling that server — see the licence gate in `serve`.
  private func serveStoreLane(borrower: Surface, client: Int32) {
    while let line = InProcessRPC.nextLine(client) {
      if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
      // Per line, as in `serveInProcess`: switching the surface off has to
      // take effect on a connection that is already open. Returning is the
      // close: `serve` closes the descriptor and the client reads end of
      // stream.
      guard SurfaceSettings.isEnabled(borrower) else {
        hostLog(borrower.id, .info, "switched off — closing the store lane")
        return
      }
      // In a pool for the reason `serveInProcess` gives: this thread lives as
      // long as the connection, and the JSON and Core Data work leave
      // autoreleased objects behind on every line.
      let answer = autoreleasepool { () -> String in
        let answer = StoreLane.handle(
          line, borrower: borrower.id, allowWrites: SurfaceSettings.allowWrites(borrower))
        if let outcome = Self.storeLaneOutcome(request: line, reply: answer) {
          hostLog(borrower.id, .info, outcome)
        }
        return answer
      }
      guard writeAll(client, Data("\(answer)\n".utf8)) else { return }
    }
  }

  /// The log line for one write, or nil for anything that is not one.
  ///
  /// The method and what came of it: the names of the attributes it changed,
  /// or the error's `reason`. Never the error's message or a params value,
  /// which is where a title or an id would be. Only the lane's own code
  /// (-32000) is a write that was dispatched: a method the lane does not know
  /// is -32601 and is not logged, so the method named here is one of its own
  /// fixed names. The character check is a backstop for that, not the rule.
  private static func storeLaneOutcome(request: String, reply: String) -> String? {
    guard
      let sent = (try? JSONSerialization.jsonObject(with: Data(request.utf8))) as? [String: Any],
      let method = sent["method"] as? String, !method.hasSuffix(".status"), method.count <= 64,
      method.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == ".") }),
      let answer = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any]
    else { return nil }
    if let result = answer["result"] as? [String: Any] {
      guard let changed = result["changed"] as? [String] else { return nil }
      return "store \(method): ok, changed [\(changed.joined(separator: ", "))]"
    }
    guard let error = answer["error"] as? [String: Any], error["code"] as? Int == -32000,
      let reason = (error["data"] as? [String: Any])?["reason"] as? String
    else { return nil }
    return "store \(method): \(reason)"
  }

  /// One node session, from `ok` to hang-up.
  ///
  /// The settings are read once, here, at connect: the environment the cache
  /// keys on is the one the server is started with, however long the session
  /// waits for it, so the server that starts is the one whose answers the
  /// client already holds. A running server keeps its connect-time settings
  /// the same way; `settingsChanged` is what narrows either.
  ///
  /// With the cache on, nothing is started yet. The deferred phase reads the
  /// client's frames and answers the handshake and the lists from what an
  /// earlier server said under the same key, until the client sends something
  /// only a server can answer. That frame starts the server, which is written
  /// the whole session first, and the relay takes the socket from there. A
  /// client that hangs up before then never costs a process. See
  /// docs/superpowers/specs/2026-11-25-deferred-server-spawn-design.md.
  private func run(
    surface: Surface, binaries: ServerBinaries, client: Int32, onTrial: Bool, isSelf: Bool,
    wiredClient: String?, transport: String
  ) {
    let spawn = spawnEnvironment(surface: surface, isSelf: isSelf, wiredClient: wiredClient)
    hostLog(surface.id, .info, "allowWrites=\(spawn.config.allowWrites)")
    if !surface.gates.isEmpty {
      let gates = surface.gates.filter { spawn.config.gates.contains($0.id) }.map(\.envSuffix)
      hostLog(surface.id, .info, "gates=[\(gates.joined(separator: ","))]")
    }
    if spawn.lazyTools { hostLog(surface.id, .info, "lazyTools=true") }
    if !spawn.lazyTools, !isSelf, SurfaceSettings.lazyTools(surface), let id = wiredClient {
      hostLog(surface.id, .info, "lazyTools skipped — \(id) defers tool schemas itself")
    }

    let session = UUID()
    let observer = RequestObserver(
      surface: surface, session: session, wiredClient: wiredClient, tracesConnect: true)
    func start(_ handoff: Handoff?) {
      startServer(
        surface: surface, binaries: binaries, env: spawn.env, config: spawn.config,
        client: client, onTrial: onTrial, session: session, observer: observer,
        handoff: handoff, transport: transport)
    }

    guard HandshakeCache.isOn(binaries) else {
      start(nil)
      return
    }

    hostLog(surface.id, .info, "session open, server deferred")
    // Connected, so in the Activity window now, with no pid until a call
    // starts a server.
    Task(priority: Sessions.priority) { @MainActor in
      Sessions.shared.opened(id: session, surface: surface.id, pid: nil, transport: transport)
    }
    deferredSessions.withLock {
      $0[session] = DeferredEntry(
        fd: client, surface: surface.id, config: spawn.config, onTrial: onTrial)
    }
    // Out before `serve` closes the descriptor, however this returns.
    // `startServer` has normally taken it out long before; this is the floor.
    defer { _ = deferredSessions.withLock { $0.removeValue(forKey: session) } }
    // A switch turned off between the read at connect and the line above found
    // nothing to close. Asking once more now that there is something closes
    // that window, as `startServer` does for a pid.
    settingsChanged()

    let base = HandshakeBase(
      surface: surface.id,
      build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
      node: binaries.node.path, script: binaries.script.path, env: spawn.env)
    var deferred = DeferredSession(base: base, cache: .shared)
    var lines = LineBuffer()
    let newline = Data("\n".utf8)
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)

    // Only this thread reads or writes the socket until `start`, which hands
    // both directions to the pumps. Nothing read here is lost on the way: what
    // `deferred` has seen is the replay, the lines read with the trigger and
    // the start of an unfinished one follow it, and from the next read on the
    // client→server pump owns the socket.
    reading: while true {
      let n = buffer.withUnsafeMutableBufferPointer { read(client, $0.baseAddress, $0.count) }
      if n < 0 { if errno == EINTR { continue } else { break } }
      if n == 0 { break }
      let complete = lines.append(Data(buffer[0..<n]))
      for (index, line) in complete.enumerated() {
        switch deferred.client(line) {
        case .hold:
          observer.saw(line + newline)
        case .answer(let reply):
          observer.saw(line + newline)
          guard writeAll(client, reply) else { break reading }
        case .spawn:
          // The frames after the trigger in this read are the relay's, so they
          // go through the filter as the pump would put them, before the
          // server can answer any of them.
          var filter = deferred.filter()
          var behind = Data()
          for later in complete[(index + 1)...] {
            filter.client(McpFrame.parse(later))
            behind += later + newline
          }
          let partial = lines.takePending()
          let reason =
            deferred.overflowed
            ? "a transcript over \(DeferredSpawn.transcriptLimit >> 10) KB before any call"
            : "first \(deferred.trigger?.method ?? "frame that is not a request")"
          start(
            Handoff(
              preamble: deferred.replay() + behind + partial, partial: partial, filter: filter,
              unobserved: line + newline + behind + partial, reason: reason))
          return
        }
      }
      // No request the host could answer is this long, so whatever it is, it
      // is the server's, and the bytes go to it as they come rather than being
      // held for a newline.
      if lines.pendingCount > DeferredSpawn.oversized {
        let partial = lines.takePending()
        start(
          Handoff(
            preamble: deferred.replay() + partial, partial: partial, filter: deferred.filter(),
            unobserved: partial,
            reason: "a frame over \(DeferredSpawn.oversized >> 10) KB before any call"))
        return
      }
    }

    // Hung up, or unwritable, before anything needed a server. `serve` closes
    // the socket; there is no process to stop. `closed` logs the connect line,
    // since no call ever ended the connect phase.
    observer.closed()
    Task(priority: Sessions.priority) { @MainActor in Sessions.shared.closed(id: session) }
    hostLog(surface.id, .info, "session closed, no server was started")
  }

  /// What a deferred session hands the server it starts.
  nonisolated private struct Handoff {
    /// Written to the server's stdin before any other client byte: the
    /// transcript with the trigger, the frames read with it, and the start of
    /// one not finished yet.
    let preamble: Data
    /// That unfinished frame, so the relay frames what follows from it.
    let partial: Data
    /// What the server's output goes through until it owes the client nothing.
    let filter: ReplyFilter
    /// The bytes the observer has not seen, fed once the session is open.
    let unobserved: Data
    /// Why the server started, for the log.
    let reason: String
  }

  /// The environment a session's server runs with, and the settings it was
  /// read from, as `settingsChanged` later compares them.
  ///
  /// One read of the settings, and everything follows it: the environment, the
  /// log lines and the record. Read once because three reads could straddle a
  /// toggle and record a server as narrower than it is.
  private func spawnEnvironment(surface: Surface, isSelf: Bool, wiredClient: String?) -> (
    env: [String: String], config: SpawnConfig, lazyTools: Bool
  ) {
    let config = SpawnConfig.current(surface)
    let gates = surface.gates.filter { config.gates.contains($0.id) }.map(\.envSuffix)
    // Never lazy for the Chat pane, and `SurfaceCatalog.probe` gives the reason
    // in full: a lazy server answers `tools/list` with a search tool and a
    // dispatcher, so honouring the setting here would hand the model four tools
    // on every surface and call that the surface's capability. The setting is a
    // cost knob for OTHER clients, whose hosts fetch schemas lazily anyway.
    //
    // The third term is the client. Loading tools on demand is a decision about
    // a surface, and a surface feeds every client wired to it at once — but
    // Claude Code and Claude Desktop already fetch tool schemas only when they
    // need them. Fronting one of those spends the whole cost of the facade to
    // buy back nothing, and worse: the client's own search then indexes the
    // facade's four generic entries instead of the surface's real tools.
    let lazyTools =
      isSelf
      ? false
      : SurfaceSettings.lazyTools(surface) && !ClientFacade.defersSchemas(wiredClient)
    let env = ServerLocator.environment(
      for: surface, allowWrites: config.allowWrites, gates: gates,
      values: config.values, lazyTools: lazyTools, opensApps: SurfaceSettings.opensApps)
    return (env, config, lazyTools)
  }

  /// Start the session's server and relay until either side hangs up.
  ///
  /// `handoff` is nil for a session that was never deferred, and the relay is
  /// then byte for byte what it always was. Otherwise the server is written the
  /// preamble first, and both pumps run the reply filter until it retires.
  private func startServer(
    surface: Surface, binaries: ServerBinaries, env: [String: String], config: SpawnConfig,
    client: Int32, onTrial: Bool, session: UUID, observer: RequestObserver, handoff: Handoff?,
    transport: String
  ) {
    let process = Process()
    process.executableURL = binaries.node
    process.arguments = [binaries.script.path]
    process.environment = env

    let toChild = Pipe()
    let fromChild = Pipe()
    let childErr = Pipe()
    process.standardInput = toChild
    process.standardOutput = fromChild
    process.standardError = childErr

    // The ends this host keeps. `Process` hands the child the opposite end of
    // each pair, so nothing downstream needs these — and a server that inherited
    // another connection's read end would hold that pipe open after its owner
    // exited, leaving the other connection waiting on an EOF that never lands.
    for handle in [
      toChild.fileHandleForWriting, fromChild.fileHandleForReading,
      childErr.fileHandleForReading,
    ] {
      closeOnExec(handle.fileDescriptor)
    }

    do {
      try process.run()
    } catch {
      hostLog(surface.id, .error, "could not start server: \(error.localizedDescription)")
      observer.closed()
      Task(priority: Sessions.priority) { @MainActor in Sessions.shared.closed(id: session) }
      return
    }
    let pid = process.processIdentifier
    if onTrial { _ = trialPIDs.withLock { $0.insert(pid) } }
    // Deferred no longer, and out of that map before the pid is in
    // `serverPIDs`. After the `trialPIDs` insert, because `endTrialSessions`
    // reads the two the other way round, `deferredSessions` first: a trial
    // ending now then finds the session in at least one of them. A narrowing
    // that lands while it is in neither map is the re-check's below.
    _ = deferredSessions.withLock { $0.removeValue(forKey: session) }
    serverProcesses.withLock { $0[pid] = process }
    serverPIDs.withLock { $0[pid] = config }
    // A switch turned off between the read at connect and this line found no
    // pid to stop. Asking once more now that there is one closes that window.
    settingsChanged()
    // A deferred session has had its row since connect, and keeps it.
    let wasDeferred = handoff != nil
    Task(priority: Sessions.priority) { @MainActor in
      if !wasDeferred {
        Sessions.shared.opened(id: session, surface: surface.id, pid: pid, transport: transport)
      } else {
        Sessions.shared.started(id: session, pid: pid)
      }
    }
    let started = handoff.map { "\($0.reason), starting server" } ?? "server started"
    hostLog(
      surface.id, .info,
      "\(started) (pid \(pid))" + (binaries.isDevelopment ? " — development build" : ""))
    // Before the server can read it, so a visible call's notice is up first, as
    // it is for every other call. The session's row has been there since
    // connect, so the call is counted against it.
    if let handoff { observer.saw(handoff.unobserved) }

    let group = DispatchGroup()
    let filter = handoff.map { SharedFilter($0.filter) }

    // Client -> server. Also the only place that sees requests, so it is where
    // tool calls are picked out for the log. On EOF, close the child's stdin so
    // the server shuts down cleanly; nothing else here owns that handle.
    //
    // Closing stdin is a REQUEST to exit, not a guarantee of one, which is why
    // the deadline below exists: a server that ignores EOF — wedged, mid-syscall,
    // or simply not handling it — used to be waited on forever by
    // `waitUntilExit()`, leaking a thread, three pipes and a process per session
    // for the life of the app.
    let childStdin = toChild.fileHandleForWriting
    let requests = filter.map { ClientRelay(filter: $0, partial: handoff?.partial ?? Data()) }
    pump(
      from: client, to: childStdin.fileDescriptor, group: group,
      prefix: handoff?.preamble ?? Data(),
      transform: requests.map { relay in { @Sendable chunk in relay.relay(chunk) } },
      observe: { observer.saw($0) },
      onFinish: {
        try? childStdin.close()
        Self.endAfterGrace(process, surface: surface.id)
      })

    // Server -> client. Half-close only: `serve` owns the socket and closes it
    // exactly once, in its `defer`.
    //
    // Observed too now, for a surface that records results. `observe` was
    // already an optional parameter and simply unused on this call; what is new
    // is that two threads now feed one observer, which is what the lock inside
    // it is for. It sees what reaches the client, not what the filter dropped.
    let traps = DeferredSpawn.assertsOnMismatch(binaries)
    let responses = filter.map { ServerRelay(filter: $0, surface: surface.id, traps: traps) }
    pump(
      from: fromChild.fileHandleForReading.fileDescriptor, to: client, group: group,
      transform: responses.map { relay in { @Sendable chunk in relay.relay(chunk) } },
      observe: { observer.answered($0) },
      onFinish: { shutdown(client, SHUT_WR) })

    // stderr is log output by construction: packages/core/src/cli.ts keeps
    // stdout clear because stdout is the JSON-RPC channel.
    //
    // Deliberately NOT a member of `group`. Logging is not plumbing, and a
    // group member that only ends when the child exits makes every teardown
    // hostage to the child agreeing to go — the group is the two pumps, which
    // is exactly the set of things that must finish before the socket can be
    // closed. `process.waitUntilExit()` below still reaps the child, so the
    // exit status is still reported; the only thing given up is the guarantee
    // that a final stderr line is logged before the "server exited" line.
    onDedicatedThread("cupertino.stderr") {
      var openings = VisibleTools.OpeningReader()
      while true {
        let data = childErr.fileHandleForReading.availableData
        if data.isEmpty { break }
        let chunk = String(decoding: data, as: UTF8.self)
        let text = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ring buffer only, never the stderr mirror. A server's stderr is log
        // output by its own contract, but what it logs is not under this
        // host's control, and this is the one lane `CallCapture`'s redaction
        // never sees: a subject line or a message body logged at any level
        // would have landed outside Cupertino's directory, in a file that
        // outlives the process — the exact thing `hostCall` keeps arguments
        // away from.
        if !text.isEmpty { hostLog(surface.id, .info, text, mirror: false) }
        // The one line that is read as well as kept: the server opened its app.
        if let bundleId = surface.bundleID,
          openings.reportsOpening(chunk, bundleId: bundleId)
        {
          DriveActivity.inform(bundleId, .launching)
        }
      }
    }

    group.wait()
    observer.closed()
    process.waitUntilExit()
    // Whether it was reaped or the client simply went away: a pid is reused by
    // the kernel eventually, and a stale one left here is a signal sent to
    // whatever inherits the number.
    if onTrial { _ = trialPIDs.withLock { $0.remove(pid) } }
    serverPIDs.withLock { $0[pid] = nil }
    serverProcesses.withLock { $0[pid] = nil }
    Task(priority: Sessions.priority) { @MainActor in Sessions.shared.closed(id: session) }
    hostLog(surface.id, .info, "server exited (\(process.terminationStatus))")
  }

  // MARK: - Plumbing

  /// How long a server gets to notice its stdin closed before it is made to.
  ///
  /// Generous on purpose. A server that is mid-write to Mail's index, or waiting
  /// on an Apple Event that is itself waiting on a permission dialog, is not
  /// wedged and must not be killed for being slow — the aim here is only to
  /// bound the case where nothing is ever going to happen again.
  static let childGraceSeconds = 10.0

  /// End a child that did not exit when its stdin closed.
  ///
  /// `waitUntilExit()` in `run` has no deadline of its own, so a server that
  /// ignores EOF held a session thread, three pipes and a process for the life
  /// of the app. Closing stdin is a request; this is what happens when the
  /// request is not answered.
  ///
  /// SIGTERM first, because a server may have a flush or a rollback to do, then
  /// SIGKILL, so an ordinary exit inside the grace window costs nothing and logs
  /// nothing.
  ///
  /// Liveness is asked of the `Process`, NOT of `kill(pid, 0)`. This file's own
  /// teardown comment records why: a pid is reused by the kernel eventually, and
  /// a signal sent to a stale one reaches whatever inherited the number. By the
  /// time this fires the child may have exited and been reaped, which is exactly
  /// when that number becomes somebody else's.
  private static func endAfterGrace(_ process: Process, surface: String) {
    let deadline = DispatchTime.now() + childGraceSeconds
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) {
      guard process.isRunning else { return }
      let pid = process.processIdentifier
      hostLog(
        surface, .info,
        "server \(pid) did not exit \(Int(childGraceSeconds))s after its client hung up; "
          + "asking it to stop")
      process.terminate()
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
        guard process.isRunning else { return }
        hostLog(surface, .error, "server \(pid) ignored SIGTERM; killing it")
        kill(pid, SIGKILL)
      }
    }
  }

  /// Copy bytes until EOF, then run `onFinish`.
  ///
  /// A pump never closes `sink`. It used to, and `serve` closed the client
  /// socket again in its `defer` — a double close. Between the two, `accept`
  /// can hand the same fd number to a new connection, so the stray close tears
  /// down an unrelated client. Two MCP clients at once is the normal case, so
  /// ownership is now explicit: whoever created a descriptor closes it, once.
  ///
  /// `prefix` is written to `sink` first, from this thread rather than before
  /// the pumps start: the other pump is then already draining the server's
  /// output, so a long preamble can never wait on a server blocked writing to
  /// a full stdout pipe. `transform` turns each chunk read into what is
  /// written, and `observe` sees what is written.
  private func pump(
    from source: Int32, to sink: Int32, group: DispatchGroup, prefix: Data = Data(),
    transform: (@Sendable (Data) -> Data)? = nil,
    observe: (@Sendable (Data) -> Void)? = nil,
    onFinish: @escaping @Sendable () -> Void
  ) {
    group.enter()
    onDedicatedThread("cupertino.pump") {
      defer { group.leave() }
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      // A prefix that cannot be written is a server already gone: nothing is
      // read, and `onFinish` tells the other side.
      var open = writeAll(sink, prefix)
      while open {
        let n = buffer.withUnsafeMutableBufferPointer { read(source, $0.baseAddress, $0.count) }
        if n < 0 { if errno == EINTR { continue } else { break } }
        if n == 0 { break }
        // Not `read`: a local of that name shadows the libc `read` called two
        // lines up, which CI's Xcode reports as a circular reference.
        let bytes = Data(buffer[0..<n])
        let chunk = transform?(bytes) ?? bytes
        observe?(chunk)
        open = writeAll(sink, chunk)
      }
      // Let the far side see EOF instead of waiting forever — how, and whether
      // the descriptor is closed at all, is the caller's business.
      onFinish()
    }
  }

  private func reply(_ fd: Int32, _ line: String) {
    _ = writeAll(fd, Data("\(line)\n".utf8))
  }

  /// Why this is not `String?`: a timeout and a hang-up are the same `nil`, and
  /// the handshake needs to tell a client that sent nothing from one that left.
  enum LineRead {
    case line(String)
    case closed
    case timedOut
    case failed(Int32)
    case tooLong
  }

  private func readLine(_ fd: Int32, max limit: Int) -> LineRead {
    var out = [UInt8]()
    while out.count < limit {
      var byte: UInt8 = 0
      let n = read(fd, &byte, 1)
      if n < 0 {
        // Captured before anything else can overwrite it.
        let failure = errno
        if failure == EINTR { continue }
        if failure == EAGAIN || failure == EWOULDBLOCK { return .timedOut }
        return .failed(failure)
      }
      if n == 0 { return .closed }
      if byte == UInt8(ascii: "\n") { return .line(String(decoding: out, as: UTF8.self)) }
      out.append(byte)
    }
    return .tooLong
  }
}

/// The reply filter of one session, shared by its two pumps.
///
/// One filter behind one lock, because each side's call changes what the
/// other must do: a request the client→server pump remembers is a response
/// the server→client pump compares, and the order the two threads take the
/// lock in is the order the server saw them. Nil once retired, which is when
/// both pumps stop calling it.
nonisolated private final class SharedFilter: Sendable {
  private let state: OSAllocatedUnfairLock<ReplyFilter?>

  init(_ filter: ReplyFilter) {
    state = OSAllocatedUnfairLock(initialState: filter.isRetired ? nil : filter)
  }

  var isRetired: Bool { state.withLock { $0 == nil } }

  /// One client line, before any of it reaches the server.
  func client(_ line: Data) {
    state.withLock { filter in
      filter?.client(McpFrame.parse(line))
      if filter?.isRetired == true { filter = nil }
    }
  }

  /// What to do with one line of the server's output; nil once retired.
  func server(_ line: Data) -> ReplyFilter.Verdict? {
    state.withLock { filter in
      guard var live = filter else { return nil }
      let verdict = live.server(line)
      filter = live.isRetired ? nil : live
      return verdict
    }
  }
}

/// The client→server side of a filtered relay: every byte goes through as it
/// came, and each complete line is shown to the filter before its chunk is
/// written, so the server can never answer a request the filter has not seen.
///
/// `@unchecked` because only the pump that owns it calls `relay`, from one thread.
nonisolated private final class ClientRelay: @unchecked Sendable {
  private let filter: SharedFilter
  private var framing = LineBuffer()
  private var retired = false

  /// `partial` is the start of a line the server was already written, which
  /// the next chunk finishes.
  init(filter: SharedFilter, partial: Data) {
    self.filter = filter
    _ = framing.append(partial)
  }

  func relay(_ chunk: Data) -> Data {
    guard !retired else { return chunk }
    if filter.isRetired {
      retired = true
      framing = LineBuffer()
      return chunk
    }
    for line in framing.append(chunk) { filter.client(line) }
    return chunk
  }
}

/// The server→client side of a filtered relay: complete lines only, each
/// passed, dropped or logged as a mismatch, until the filter retires; then
/// what is held and everything after goes through as it comes.
///
/// While the filter is active the output is re-framed, not copied: an empty
/// line is dropped, a `\r` before a newline is stripped, and an unterminated
/// last line is lost if the server exits before finishing it (`LineBuffer`).
/// None of that changes what a client sees from node, whose stdout transport
/// writes one JSON frame per line, each ended by a bare `\n`, and nothing else.
///
/// `@unchecked` for the reason `ClientRelay` gives.
nonisolated private final class ServerRelay: @unchecked Sendable {
  private let filter: SharedFilter
  private let surface: String
  /// Whether a mismatch traps a Debug build; see `DeferredSpawn.assertsOnMismatch`.
  private let traps: Bool
  private var framing = LineBuffer()
  private var retired = false
  private static let newline = Data("\n".utf8)

  init(filter: SharedFilter, surface: String, traps: Bool) {
    self.filter = filter
    self.surface = surface
    self.traps = traps
  }

  func relay(_ chunk: Data) -> Data {
    guard !retired else { return chunk }
    var out = Data()
    for line in framing.append(chunk) {
      switch filter.server(line) {
      case nil, .pass?:
        out += line + Self.newline
      case .drop?:
        continue
      case .mismatch(let method, let forward)?:
        // A replay the host already answered, or a live answer to a key some
        // other session had recorded: the same missing input either way.
        let what =
          forward
          ? "answered differently than recorded; a key input is missing, the client gets "
            + "this server's answer"
          : "answered differently on replay; a key input is missing, the client already has "
            + "the cached answer"
        hostLog(
          surface, .error,
          "handshake cache: \(method) \(what); cache off for \(surface) until restart")
        if traps {
          assertionFailure("handshake cache: \(surface) \(method) answered differently on replay")
        }
        if forward { out += line + Self.newline }
      }
    }
    if filter.isRetired {
      retired = true
      out += framing.takePending()
    }
    return out
  }
}

@discardableResult
nonisolated func writeAll(_ fd: Int32, _ data: Data) -> Bool {
  data.withUnsafeBytes { raw -> Bool in
    guard let base = raw.baseAddress else { return true }
    var offset = 0
    while offset < raw.count {
      let n = write(fd, base + offset, raw.count - offset)
      if n <= 0 {
        if errno == EINTR { continue }
        return false
      }
      offset += n
    }
    return true
  }
}

nonisolated func errnoText() -> String { String(cString: strerror(errno)) }

/// The pid on the other end of a unix domain socket, as the kernel sees it.
///
/// The whole basis of the internal channel's safety, so it is worth saying why
/// this particular question is trustworthy where the handshake line is not. The
/// line is a claim by whoever opened the socket; `LOCAL_PEERPID` is answered by
/// the kernel about the process that actually connected, and cannot be spoofed
/// by the peer. Matching it against `serverPIDs` — which the host filled in
/// itself when it spawned the process — turns "I am the mail server" from an
/// assertion into a check.
///
/// nil rather than a fatal error: a peer that has already exited has no pid to
/// report, and that is a refusal like any other rather than something to crash
/// the host over.
nonisolated func peerPID(_ fd: Int32) -> Int32? {
  var pid: pid_t = 0
  var len = socklen_t(MemoryLayout<pid_t>.size)
  guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &len) == 0 else { return nil }
  return pid
}

/// Run `body` on a thread of its own, off libdispatch's global pools.
///
/// Everything this host does per session blocks: two pumps sit in `read(2)` for
/// the life of a connection, the stderr drain sits in `availableData`, and `run`
/// sits in `group.wait()` until the pumps finish. libdispatch's global queues
/// are a BOUNDED pool — roughly 64 threads per QoS — and a blocked thread is not
/// a free one, so sessions consumed that pool instead of sharing it.
///
/// Past the limit the failure was not slowness, it was silence. Blocks already
/// submitted stayed queued indefinitely, and the block that never ran was
/// `serve(client)` in `acceptLoop`. So `accept` kept succeeding, every new
/// bridge completed its `connect`, wrote its handshake, and then waited on a
/// reply from a function that was never scheduled. Nothing logged an error,
/// because from the host's point of view nothing had failed.
///
/// MEASURED, on a host that had been up three days: 68 threads on
/// com.apple.root.user-initiated-qos, every one of them parked in
/// `_dispatch_group_wait_slow`; `acceptLoop` healthy and blocked in `accept`;
/// 68 server processes still alive because their pumps had never run to hand
/// them the EOF that tells them to quit; and a hand-written probe getting zero
/// bytes back in eight seconds from a socket that had accepted it in two
/// milliseconds.
///
/// A pump is a long-lived blocking task. That is what a thread is for, and
/// precisely what a bounded work queue is not.
nonisolated func onDedicatedThread(_ name: String, _ body: @escaping @Sendable () -> Void) {
  let thread = Thread(block: body)
  thread.name = name
  // The default is 512 KB and these frames are shallow — a 64 KB read buffer
  // and nothing recursive — but it is set explicitly because the whole point of
  // this function is that there may be a great many of these at once.
  thread.stackSize = 512 * 1024
  thread.start()
}

/// The lines an in-process connection has read and not yet handled, in order.
///
/// `serveInProcess`' reader pushes and its worker takes. `close` means no more
/// lines are coming: the worker still drains what is queued, and `next` then
/// returns nil. A push after `close` is dropped.
nonisolated private final class PendingLines: @unchecked Sendable {
  private let condition = NSCondition()
  private var lines: [String] = []
  private var closed = false

  func push(_ line: String) {
    condition.lock()
    defer { condition.unlock() }
    guard !closed else { return }
    lines.append(line)
    condition.signal()
  }

  func close() {
    condition.lock()
    defer { condition.unlock() }
    closed = true
    condition.broadcast()
  }

  /// The next line, waiting for one. nil once closed and drained.
  func next() -> String? {
    condition.lock()
    defer { condition.unlock() }
    while lines.isEmpty && !closed { condition.wait() }
    return lines.isEmpty ? nil : lines.removeFirst()
  }
}

/// Mark `fd` FD_CLOEXEC, so spawned servers do not inherit it.
nonisolated func closeOnExec(_ fd: Int32) {
  let flags = fcntl(fd, F_GETFD)
  if flags >= 0 { _ = fcntl(fd, F_SETFD, flags | FD_CLOEXEC) }
}

/// The settings a node server was spawned with, which are the settings it
/// keeps for the rest of its life.
///
/// A node server reads its environment once and registers its tools once
/// (`packages/*/src/cli.ts`), so nothing that changes in the app afterwards
/// reaches it. The in-process surfaces read their settings per request and
/// need none of this; a node server can only be told by being stopped, and
/// this is what the host remembers per pid so `ServerHost.settingsChanged` can
/// tell which ones to stop.
///
/// `lazyTools` is deliberately not here. It decides how the same tools are
/// presented, not which tools exist, so a server spawned under the other value
/// is not holding anything the user has taken away.
nonisolated struct SpawnConfig: Equatable {
  let surface: String
  /// Always true at spawn — the host refuses a switched-off surface before it
  /// gets that far — and carried so "switched off since" is one comparison
  /// with the rest.
  let enabled: Bool
  let allowWrites: Bool
  /// Gate IDs, as in `gate.<surface>.<id>`.
  let gates: Set<String>
  /// The texts of the gates that are on, by env suffix: `ServerLocator.gateValues`.
  var values: [String: String] = [:]

  /// The settings a server for `surface` would be spawned with now.
  static func current(_ surface: Surface) -> SpawnConfig {
    SpawnConfig(
      surface: surface.id,
      enabled: SurfaceSettings.isEnabled(surface),
      allowWrites: SurfaceSettings.allowWrites(surface),
      gates: Set(surface.gates.filter { SurfaceSettings.isGateOn(surface, $0) }.map(\.id)),
      values: SurfaceSettings.gateValues(surface))
  }

  /// Whether a server spawned with these settings holds something `now` no
  /// longer allows.
  ///
  /// Narrowing only, and that asymmetry is the decision. Turning a setting ON
  /// does not restart a running server: it costs whoever is mid-session their
  /// connection to buy them a tool they did not have a moment ago and can get
  /// by reconnecting. Turning one OFF has to reach the running session, or the
  /// switch is a promise about the next editor launch rather than about now.
  func exceeds(_ now: SpawnConfig) -> Bool { narrowing(to: now) != nil }

  /// What was switched off since spawn, as the log says it; nil when nothing
  /// was.
  func narrowing(to now: SpawnConfig) -> String? {
    if enabled, !now.enabled { return "switched off" }
    if allowWrites, !now.allowWrites { return "writes switched off" }
    if let gate = gates.subtracting(now.gates).sorted().first { return "\(gate) switched off" }
    for (name, text) in values.sorted(by: { $0.key < $1.key })
    where !Self.entries(text).isSubset(of: Self.entries(now.values[name] ?? "")) {
      return "an entry removed from \(name)"
    }
    return nil
  }

  /// A gate's text as the list it is, read as the servers read it.
  private static func entries(_ text: String) -> Set<String> {
    Set(
      text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        .filter { !$0.isEmpty })
  }
}

/// Per-surface user settings.
///
/// Not `Settings`: that name shadows SwiftUI's `Settings` scene, and the
/// collision is invisible until someone writes one and gets "cannot be
/// constructed because it has no accessible initializers" pointing at the
/// wrong file.
nonisolated enum SurfaceSettings {
  static func allowWrites(_ surface: Surface) -> Bool {
    UserDefaults.standard.bool(forKey: "allowWrites.\(surface.id)")
  }

  static func captureKey(_ surface: Surface) -> String { "captureMode.\(surface.id)" }
  static func contentKey(_ surface: Surface) -> String { "captureContent.\(surface.id)" }

  /// How much of a call this surface records.
  ///
  /// Absence means "follow the app-wide default", which is itself absent-means
  /// `CallCapture.defaultMode`. Read as a STRING rather than through a coercion
  /// — see the note on `isEnabled` below: `NSArgumentDomain` stores launch
  /// arguments as strings, so a mode pinned by the screenshot pipeline with
  /// `-captureMode.mail off` reads back correctly here and would not through
  /// `object(forKey:) as? SomeEnum`.
  static func captureMode(_ surface: Surface) -> CallCapture.Mode {
    if let raw = UserDefaults.standard.string(forKey: captureKey(surface)),
      let mode = CallCapture.Mode(rawValue: raw)
    {
      return mode
    }
    return appCaptureMode
  }

  /// The app-wide default, for every surface that has not been told otherwise.
  static var appCaptureMode: CallCapture.Mode {
    guard let raw = UserDefaults.standard.string(forKey: appCaptureKey),
      let mode = CallCapture.Mode(rawValue: raw)
    else { return CallCapture.defaultMode }
    return mode
  }

  static let appCaptureKey = "captureMode"
  static let appContentKey = "captureContent"

  /// Whether this surface records prose as well as structure.
  ///
  /// Written the way `allowWrites` is and NOT the way `isEnabled` is: absence
  /// means OFF. The body of a mail, the text of a message and the content of a
  /// note all arrive as arguments here, so a surface that gains content
  /// recording must gain it because somebody asked, never because a key was
  /// missing.
  static func capturesContent(_ surface: Surface) -> Bool {
    if UserDefaults.standard.object(forKey: contentKey(surface)) != nil {
      return UserDefaults.standard.bool(forKey: contentKey(surface))
    }
    return UserDefaults.standard.bool(forKey: appContentKey)
  }

  static func lazyToolsKey(_ surface: Surface) -> String { "lazyTools.\(surface.id)" }
  static let appLazyToolsKey = "lazyTools"

  /// Whether this surface serves a searchable index and a dispatcher instead of
  /// its tools.
  ///
  /// Written the way `captureMode` is and NOT the way `allowWrites` is: absence
  /// means "follow the app-wide default", which is itself absent-means-off. The
  /// tri-state is the point — "no preference" has to stay distinguishable from
  /// "off", or switching the app-wide default would skip every surface a person
  /// had ever opened the detail pane for.
  ///
  /// A COST knob, not a gate. `allowWrites` decides what a surface can be asked
  /// to do; this decides only how the same set is presented, and the server
  /// still refuses through the facade exactly what it would refuse without it.
  /// It is not free, though, which is why it is off by default: a host's
  /// permission rule stops naming the individual tool and starts naming a
  /// direction. See `packages/core/src/facade.ts`.
  /// Values: `on`, `off`, or absent/empty for "follow the app-wide default".
  ///
  /// A STRING rather than a Bool, for the same reason `captureMode` is one: a
  /// `Picker` needs a concrete tag for the third position, and `bool(forKey:)`
  /// cannot tell "off" from "never set". The app-wide key next to it IS a Bool,
  /// because it has only the two positions and nothing below it to defer to.
  static func lazyTools(_ surface: Surface) -> Bool {
    if let raw = UserDefaults.standard.string(forKey: lazyToolsKey(surface)), !raw.isEmpty {
      return raw == "on"
    }
    return appLazyTools
  }

  /// The app-wide default, for every surface that has not been told otherwise.
  static var appLazyTools: Bool {
    UserDefaults.standard.bool(forKey: appLazyToolsKey)
  }

  static let opensAppsKey = "openAppsWhenNeeded"

  /// Whether a tool may open the app it needs, behind the one in front.
  ///
  /// Absence means ON, unlike the gates: it grants nothing new. Writes already
  /// start the app they write to, and this only spares a read from refusing
  /// because the app behind it is closed.
  static var opensApps: Bool {
    UserDefaults.standard.object(forKey: opensAppsKey) == nil
      || UserDefaults.standard.bool(forKey: opensAppsKey)
  }

  static func gateKey(_ surface: Surface, _ gate: Surface.Gate) -> String {
    "gate.\(surface.id).\(gate.id)"
  }

  /// Whether one extra gate is on.
  ///
  /// Written the way `allowWrites` is and NOT the way `isEnabled` is: absence
  /// means OFF. That is the safe default here and the opposite of the surface
  /// toggle, where absence has to mean enabled so a newly shipped surface turns
  /// itself on. A gate exists precisely because the thing behind it should not
  /// arrive switched on, so a surface that gains one in a later version must
  /// read it as off on every existing Mac.
  static func isGateOn(_ surface: Surface, _ gate: Surface.Gate) -> Bool {
    UserDefaults.standard.bool(forKey: gateKey(surface, gate))
  }

  /// The same read, addressed by gate ID rather than by `Gate` value.
  ///
  /// **A gate by ID, never by position.** `surface.gates.first` was correct
  /// while every surface had at most one gate, and reads one surface's switch
  /// as another's now that `screen` gates capture and `sound` gates recording.
  /// It lives here, next to the read it wraps, rather than private to one
  /// caller: two call sites need it, and the copy that was not the careful one
  /// is the bug — `SurfaceCatalog` had `gates.first` and lit Screen's capture
  /// tool from Sound's microphone switch.
  static func isGateOn(_ surface: Surface, id: String) -> Bool {
    guard let gate = surface.gates.first(where: { $0.id == id }) else { return false }
    return isGateOn(surface, gate)
  }

  /// The env suffixes of every gate currently on, for `ServerLocator`.
  static func enabledGates(_ surface: Surface) -> [String] {
    surface.gates.filter { isGateOn(surface, $0) }.map(\.envSuffix)
  }

  /// Where a gate's text lives, beside its switch's key.
  static func gateValueKey(_ surface: Surface, _ gate: Surface.Gate) -> String {
    "\(gateKey(surface, gate)).value"
  }

  /// The texts of the gates currently on, for `ServerLocator`; see `gateValues` there.
  static func gateValues(_ surface: Surface) -> [String: String] {
    ServerLocator.gateValues(
      for: surface, isOn: { isGateOn(surface, $0) },
      text: { UserDefaults.standard.string(forKey: gateValueKey(surface, $0)) })
  }

  static func enabledKey(_ surface: Surface) -> String { "surfaceEnabled.\(surface.id)" }

  /// Whether this surface is served at all.
  ///
  /// **Absence means `surface.defaultEnabled`**, which is the whole reason this
  /// is not written the way `allowWrites` above is. `bool(forKey:)` alone
  /// returns false for a missing key, so copying that one line would ship every
  /// surface off for every existing install, and the first Update click would
  /// then strip all eight keys out of somebody's `claude_desktop_config.json`.
  /// The fallback is also what carries the NEXT surface: one that ships in a
  /// later version has no key on an existing Mac, reads whatever the manifest
  /// says it should be, and lands in `entries` and `expected` — or stays out of
  /// both — exactly as it would on a fresh install.
  ///
  /// The default is per surface and comes from the manifest, not from a
  /// constant here: Screen and Sound arrive off because their grants reach past
  /// the surface being brokered, and every app surface arrives on.
  ///
  /// The two-step is not redundant either, and `as? Bool` is the trap.
  /// MEASURED, with `-surfaceEnabled.safari NO` on the command line:
  ///
  ///     object=Optional(NO)  type=NSTaggedPointerString  as? Bool=nil  bool(forKey:)=false
  ///
  /// `NSArgumentDomain` stores launch arguments as STRINGS, so
  /// `object(forKey:) as? Bool ?? true` reads a surface pinned off by the
  /// screenshot pipeline as *enabled* — and the golden would silently
  /// photograph the wrong thing. `object(forKey:)` answers only "is this set
  /// anywhere in the search list", and `bool(forKey:)` does the coercion.
  ///
  /// `UserDefaults.register(defaults:)` was the other candidate and is worse:
  /// it has to run before any read, and this is read from `serve`, which can
  /// answer a handshake very early in launch.
  ///
  /// Shell is the exception to all of the above. Its key turns "has a shell"
  /// into "has Full Disk Access", so it counts only with the seal `ShellSeal`
  /// checks, and no launch argument reaches it.
  static func isEnabled(_ surface: Surface) -> Bool {
    if surface.id == "shell" { return ShellSeal.isEnabled(.standard) }
    let key = enabledKey(surface)
    guard UserDefaults.standard.object(forKey: key) != nil else { return surface.defaultEnabled }
    return UserDefaults.standard.bool(forKey: key)
  }

  /// The surfaces this Mac actually serves.
  ///
  /// Deliberately here rather than as `Surface.enabled`. `Surface.all` is a
  /// closed compile-time table and this is one user's preference; the two
  /// sitting side by side in one type is an autocomplete trap in exactly the
  /// file — `ServerHost.serve` — where picking the wrong one turns a refusal
  /// into a hole. Making every call site type `SurfaceSettings` is the
  /// distinction.
  static var enabledSurfaces: [Surface] { Surface.all.filter(isEnabled) }
}
