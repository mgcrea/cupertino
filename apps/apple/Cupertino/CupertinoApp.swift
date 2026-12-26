import SupportKitMenuBar
import SupportKitUI
import SwiftUI

/// Starting the host belongs to the app lifecycle, not to the menu: the
/// servers must be reachable whether or not anyone has opened the menu bar
/// item. `MenuBarExtra` content is built lazily, so this cannot live there.
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    // Screenshot mode never starts the host. Binding the socket would collide
    // with the developer's real Cupertino, spawn four Node servers per launch,
    // and write real log lines into the seeded fixture — and every screen this
    // photographs is one the app can draw without a single connection.
    if DemoSeed.isEnabled {
      DemoSeed.apply()
      DockPresence.observe()
      // Not `MainWindowController.show()`: the `settings` stage photographs a
      // different window, and the main one must not merely be hidden but never
      // opened. See `DemoSeed.openStagedWindow`.
      DemoSeed.openStagedWindow()
      return
    }

    // Whether this build's notes count as read, decided once and never again.
    //
    // Has to happen before any view can ask `Changelog.hasUnseen`, and has to
    // happen on a launch that is NOT a capture — the demo branch returns above.
    // Without it, a fresh install has no seen-version recorded, every release in
    // the pane looks unread, and Cupertino greets somebody who has never run it
    // with an indicator in three places. See `markSeenIfUnset()`.
    Changelog.markSeenIfUnset()

    // Before the first line is logged. Listening is not writing: with the
    // Activity pane untouched `AuditLog` opens no file.
    AuditLog.install()

    let location = InstallLocation.current
    hostLog(
      "cupertino", .info,
      "running from \(location.url.path)"
        + (location.isStable ? "" : " — not a stable location for MCP client configuration"))
    // Before the socket, deliberately. Resolving a character to a key code has
    // to ask Text Input Services which layout is current, TIS asserts the main
    // queue, and every RPC is answered on a session thread — so the map is
    // built here, on the way up, and a session thread only ever reads it. Doing
    // it after `start()` leaves a window where the first client to connect is
    // answered from a cold cache. See `AccessibilityDriver.watchLayout`.
    AccessibilityDriver.watchLayout()

    // Before the socket, so the first Shell request already meets the real window. Until this
    // runs, `ShellServer` answers every request as cancelled and runs nothing.
    ShellServer.consent = ShellConsent.shared
    ShellServer.clientName = { Sessions.clientName($0) ?? ShellConsent.unnamedClient }
    ShellServer.fullDiskAccess = { Permissions.diskAccess() == .granted }
    watchShellSwitch()

    do {
      try ServerHost.shared.start()
    } catch {
      hostLog("cupertino", .error, error.localizedDescription)
    }
    #if DEBUG
      // After the host is listening and before anything opens a window: the
      // conversation dials this app's own socket, so there has to be one.
      // Returns immediately unless `--chat=` is on the command line.
      if CommandLine.arguments.contains(where: { $0.hasPrefix("--chat=") }) {
        Task { @MainActor in await ChatConversation.runHeadless() }
        return
      }
    #endif
    DockPresence.observe()
    LoginItem.healIfNeeded()
    // Every launch, not once behind a flag: a pass that found a surface off
    // cannot add it, and the next launch after it is switched on can. A config
    // already current is read and left alone, so repeating costs a read.
    ClientWiring.endSessions = { ServerHost.shared.endHTTPSessions(of: $0) }
    ClientWiring.httpNotServing = { ServerHost.shared.httpStartupError }
    ClientWiring.rewireAll(because: "launch")
    ClientWiring.watchSurfaceSwitches()
    promptForLicenseIfNeeded()
    UpdateController.shared.startIfConsented()
  }

  /// A click on the Dock icon, or opening the app while it is already running —
  /// which, since Cupertino is started by the first tool call and usually also
  /// by the login item, is what a Finder double-click almost always becomes.
  ///
  /// This is the only path that opens the main window automatically. Doing it
  /// from `applicationDidFinishLaunching` instead needed the app to work out
  /// whether a person or a tool call had started it, and it cannot: an
  /// `.accessory` app never becomes active, so `NSApp.isActive` is false either
  /// way, and "is the login item enabled" suppresses exactly the daily users
  /// most likely to want the window. A cold double-click with the app not
  /// running therefore shows only the menu bar icon; opening it once more gets
  /// the window, and that case is rare precisely because the app is nearly
  /// always already up.
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    guard !hasVisibleWindows else { return true }
    if !Entitlement.current.allowsServers
      && !UserDefaults.standard.bool(forKey: Self.licencePromptShown)
    {
      UserDefaults.standard.set(true, forKey: Self.licencePromptShown)
      SettingsOpener.show(.licence)
    } else {
      MainWindowController.show()
    }
    return true
  }

  static let licencePromptShown = "licencePromptShown"

  private var shellSwitch: NSObjectProtocol?
  private var shellWasOn = false

  /// Switching Shell off closes every window still waiting and stops every run in flight.
  ///
  /// The value is read back through `ShellSeal` on each change, never taken from the raw
  /// preference: a `defaults write` can set the bool, and only the seal says Shell is on.
  /// `stopAll` is idempotent, so the Shell pane's own switch calling it as well costs nothing.
  ///
  /// "Before running" is handed to `ShellServer.beforeObserved` on each change too, so moving
  /// away from "Ask once per session" withdraws every session approval at once, even if the
  /// person moves back before one would have run out.
  private func watchShellSwitch() {
    shellWasOn = ShellSeal.isEnabled(.standard)
    ShellServer.beforeObserved(ShellSeal.effectiveBefore(.standard))
    shellSwitch = NotificationCenter.default.addObserver(
      forName: UserDefaults.didChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let on = ShellSeal.isEnabled(.standard)
        if self.shellWasOn, !on { ShellServer.stopAll() }
        self.shellWasOn = on
        ShellServer.beforeObserved(ShellSeal.effectiveBefore(.standard))
      }
    }
  }

  /// Open the licence pane once, and only when there is nothing to run with.
  ///
  /// Suppressed when the bridge started us. `cupertino-bridge` passes
  /// `--background` because it launches Cupertino with `open -g` while someone
  /// is mid-sentence at an assistant, and a window arriving then is the exact
  /// interruption that flag exists to prevent. They still learn why: the server
  /// refusal reaches the MCP host, the Activity log has it, and the popover
  /// carries the banner. The pane opens the first time a person opens the app.
  private func promptForLicenseIfNeeded() {
    guard !CommandLine.arguments.contains(BridgeProtocol.backgroundFlag) else { return }
    // `Entitlement`, not `LicenseStore`: someone who started a trial two minutes
    // ago has something to run with, and opening the licence pane at them is
    // answering a question they have already answered.
    guard !Entitlement.current.allowsServers,
      !UserDefaults.standard.bool(forKey: Self.licencePromptShown)
    else { return }
    UserDefaults.standard.set(true, forKey: Self.licencePromptShown)
    SettingsOpener.show(.licence)
  }

  func applicationWillTerminate(_ notification: Notification) {
    // Before the host, not after: a running recording is only a file once
    // `stop()` has finalised the container. Quitting mid-recording without this
    // leaves an unfinalised one — survivable in the CAF this surface writes,
    // and a total loss in the m4a it deliberately does not. Cheap insurance
    // either way, and it also drops the microphone indicator promptly rather
    // than at process teardown.
    SoundCapture.shared.finishForTermination()
    // The listener, then the children, in that order: a connection arriving
    // between the two would otherwise spawn a server after the sweep. The
    // children used to be left to notice their stdin close when this process
    // exited, and one that ignored it, or was wedged, outlived the app.
    ServerHost.shared.stop()
    ServerHost.shared.terminateChildren()
  }
}

@main
struct CupertinoApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  @State private var model = StatusModel.shared

  var body: some Scene {
    // The menu bar is the only surface Cupertino shows uninvited. It is started
    // by a tool call far more often than by a person, and docs/distribution.md's
    // framing — "the signed app that grants them their permissions once instead
    // of once each" — is a broker, not something to look at.
    //
    // It owns two windows all the same, opened only when asked: the main window
    // (status and the log) and Settings. `DockPresence` gives the app a Dock
    // icon for exactly as long as one of them is open, because a titled window
    // with no Dock icon and no app menu is one you cannot get back to.
    // The mark, not an SF Symbol. MenuBarIcon is a template image: pure black
    // plus alpha, so AppKit tints it for light, dark and the highlighted state
    // rather than us drawing three of them.
    MenuBarExtra {
      StatusMenu(model: model)
    } label: {
      MenuBarLabel()
    }
    .menuBarExtraStyle(.window)
    // Settings and its ⌘, declared to SwiftUI rather than inserted into
    // `NSApp.mainMenu` by hand.
    //
    // `MainMenu.installSettingsItem()` did the latter and the item did not
    // survive. MEASURED: the insertion succeeded at launch — no "no app menu
    // found" in the log — and the live app menu was still About / Services /
    // Hide / Quit, with a dead ⌘,. SwiftUI installs its own main menu after the
    // delegate returns and builds another whenever the activation policy flips,
    // and each one discards whatever was in the menu it replaced. Re-asserting
    // the item on `didBecomeActive` and after every policy change did not fix it
    // either: SwiftUI's rebuild lands after those hooks, so the race is not one
    // that can be won by inserting more often.
    //
    // Declared this way the item is part of what SwiftUI rebuilds, so there is
    // nothing left to race.
    .commands {
      // `.appSettings`, not `after: .appInfo`. Both put an item in the app menu,
      // but only this one is the slot AppKit reserves for Settings, so the
      // separators around it are Apple's rather than ours to guess at. Measured
      // with `after: .appInfo`: About / Settings… / separator / Services, which
      // is one separator short of every stock app menu on the system.
      CommandGroup(replacing: .appSettings) {
        Button("Settings…") { SettingsWindowController.show() }
          .keyboardShortcut(",", modifiers: .command)
      }

      // The Help menu, from the shared package the other eight apps already
      // use: Report an Issue, Send Feedback, and the support page, all three
      // built from `Support.app` rather than typed out here.
      //
      // No help closure. Those apps pass one to keep their existing ⌘/ sheet at
      // the top of the group; Cupertino has no help window to open, and
      // `SupportCommands` takes the action as an optional precisely so an app
      // without one is not made to invent a help sheet before it can have a
      // feedback link.
      //
      // Reachable whenever there IS a main menu — which for a `MenuBarExtra`
      // app means while a window is open, since `DockPresence` is what flips the
      // activation policy to `.regular`. That is the same condition the Settings
      // item above already lives under, and the popover's "Open Cupertino"
      // is the route to it. The popover itself does not get a fourth row: the
      // comment on that HStack measured a fourth TEXT button truncating "Open
      // Cupertino" at 320pt, and a feedback link is not worth widening the panel.
      SupportCommands(
        app: Support.app,
        preferIssueTracker: Support.preferIssueTracker
      )
      CommandGroup(after: .help) { CheckForUpdatesCommand() }
    }
  }
}

/// The menu bar glyph, and the only thing in the app that changes on its own
/// without anyone opening a window.
///
/// A separate `View` rather than an `Image` inline in the Scene: `MenuBarExtra`'s
/// `(_:image:)` initialiser takes an asset *name*, resolved once when the Scene
/// is built, so a state change cannot reach it. A label closure gives a real
/// view whose body re-runs when `Sessions.live` changes.
///
/// `.isEmpty` and not a count. This says *whether* anything is connected, which
/// is the question the menu bar can answer in one glyph at 18pt; how many is
/// what the popover is for.
struct MenuBarLabel: View {
  private var sessions = Sessions.shared
  private var driving = DriveActivity.shared

  var body: some View {
    Image(sessions.live.isEmpty && !driving.isActive ? "MenuBarIcon" : "MenuBarIconActive")
      // The asset carries template-rendering-intent, but SwiftUI resolves an
      // Image by name without consulting it, so a plain Image ships black-on-
      // black in a dark menu bar. AppKit does the tinting; this only says it may.
      .renderingMode(.template)
      // NO BADGE HERE, and it is not an omission. A 5pt orange dot lived here
      // and never once appeared: SwiftUI renders a `MenuBarExtra` label as a
      // TEMPLATE image, so colour is discarded and a small overlay is not drawn
      // at all. Measured with three extras side by side — plain, tinted orange,
      // and badged — all three pixel-identical white. `DrivingOverlay` carries
      // the measurement and is where the indicator went.
      //
      // What still works here is the ASSET SWAP above, because a different
      // shape survives template rendering where a different colour does not.
      .accessibilityLabel(accessibilityLabel)
  }

  private var accessibilityLabel: String {
    if let name = driving.promptName {
      return "Cupertino — about to drive \(name)"
    }
    if let name = driving.displayName, let kind = driving.kind {
      if kind == .driving {
        return driving.handsOff
          ? "Cupertino — driving \(name), do not use the keyboard or mouse"
          : "Cupertino — using \(name) behind your apps, you can keep working"
      }
      return "Cupertino — \(kind.infoTitle(name))"
    }
    return sessions.live.isEmpty ? "Cupertino" : "Cupertino — a client is connected"
  }
}

@Observable
final class StatusModel {
  /// Shared for the same reason `Sessions` and `LogStore` are: the Settings
  /// window is built by an AppKit controller that has no view hierarchy to
  /// inherit it from, and two StatusModels would disagree about permissions.
  static let shared = StatusModel()

  private(set) var diskAccess: DiskAccessStatus = .denied
  private(set) var automation: [String: AutomationStatus] = [:]
  /// The TCC service each surface's store sits behind, and whether that store
  /// opens. Both per surface, and both gathered in the same detached pass as
  /// `automation` — see `refreshGrants`.
  ///
  /// These exist because a status glyph keyed on `automation` alone was wrong
  /// in both directions: it drew Screen grey and "not needed" while every
  /// capture refused, and it drew Mail green with its store unreadable.
  private(set) var grants: [String: StoreGrant] = [:]
  private(set) var stores: [String: StoreStatus] = [:]
  /// The two grants a Mail composer needs, which nothing else in this window
  /// covers. Both are about the app itself rather than a surface, so neither
  /// fits the per-surface `automation` table.
  private(set) var accessibility: AccessibilityStatus = .denied
  private(set) var systemEvents: AutomationStatus = .notDetermined
  /// Whether Safari is running our extension — the one permission-like fact the
  /// SERVER cannot measure for itself.
  ///
  /// It can see captures on disk, but a disabled extension leaves its last ones
  /// there and simply stops adding more, so the store looks healthy and answers
  /// with an ever-older page. Only Safari knows the switch is off, and only the
  /// containing app may ask it.
  private(set) var safariExtension: SafariExtensionStatus = .unknown
  private(set) var location: InstallLocation = .current
  private(set) var clients: [ClientWiring.Client: ClientWiring.Status] = [:]
  /// The socket never came up. Nothing works in this state, and until now it
  /// was only ever written to stderr.
  private(set) var hostError: String?
  /// The HTTP endpoint is not listening, most often because another process
  /// holds its port. Bridges still work, so this is a warning, not `hostError`.
  private(set) var httpError: String?

  init() { refresh() }

  func refresh() {
    // Every line below reads the capturing Mac: TCC for the automation glyphs,
    // `access(2)` for the Full Disk Access dot, and the file system for which
    // MCP clients are installed. All three are correct facts about the wrong
    // subject — a screenshot is of the product, not of this laptop — so demo
    // mode answers them from a table instead. See `DemoSeed`.
    guard !DemoSeed.isEnabled else {
      location = .current
      hostError = nil
      httpError = nil
      diskAccess = DemoSeed.diskAccess
      accessibility = DemoSeed.accessibility
      systemEvents = DemoSeed.automation
      safariExtension = DemoSeed.safariExtension
      automation = Dictionary(
        uniqueKeysWithValues: Surface.all.map { ($0.id, DemoSeed.automation) })
      // Seeded for the reason every answer in this branch is: the real probes
      // read the capturing Mac, so an honest capture publishes whether whoever
      // built the image had granted Screen Recording — and the same commit
      // produces a green row on one machine and an orange one on another.
      grants = Dictionary(
        uniqueKeysWithValues: Surface.all.map { ($0.id, DemoSeed.storeGrant) })
      stores = Dictionary(
        uniqueKeysWithValues: Surface.all.map { surface in
          (
            surface.id,
            DemoSeed.storePath(for: surface).map { StoreStatus.found(path: $0, readable: true) }
              ?? .missing
          )
        })
      clients = Dictionary(
        uniqueKeysWithValues: ClientWiring.clients.map { ($0, ClientWiring.Status.configured) })
      return
    }
    location = .current
    hostError = ServerHost.shared.startupError
    httpError = ServerHost.shared.httpStartupError
    diskAccess = Permissions.diskAccess()
    // A lookup, not an IPC — safe here, unlike the Automation probes below.
    accessibility = Permissions.accessibility()
    clients = Dictionary(
      uniqueKeysWithValues: ClientWiring.clients.map { ($0, ClientWiring.status(of: $0)) })
    refreshGrants()
    refreshSafariExtension()
  }

  /// Off the main thread, for the same reason the automation glyphs are: this
  /// asks Safari, and a row must never wait on another process to paint.
  ///
  /// Not private: `SurfaceDetail` calls it on every visit to the Safari pane.
  /// `refresh()` only runs from three `.onAppear`s, so the state survived
  /// someone flipping the switch in Safari and coming straight back — the one
  /// row on that pane whose value is expected to change while you are looking
  /// at another window.
  func refreshSafariExtension() {
    Task {
      let state = await Permissions.safariExtension()
      await MainActor.run { self.safariExtension = state }
    }
  }

  /// The automation glyphs, gathered off the main thread — and never on it.
  ///
  /// `Permissions.automation(for:)` passes `askUserIfNeeded: false`, and that
  /// was read as making it safe to call while painting a row. It does make it
  /// safe from *prompting*. It does not make it safe from *blocking*:
  /// `AEDeterminePermissionToAutomateTarget` is a synchronous IPC, and it can
  /// park on a semaphore for as long as whatever is on the other end takes.
  ///
  /// MEASURED, 1.2.1 build 192, macOS 26.6: the call was reached through
  /// `NSHostingView.layout()` — SwiftUI running `refresh()` inside a layout
  /// pass — and never returned. Two samples 60 seconds apart showed the same
  /// stack, 2396 of 2396 samples, with 11 seconds of CPU across 11 hours. The
  /// run loop never came back, so the menu bar stopped answering clicks and no
  /// bridge could complete a handshake. The app looked dead because, for every
  /// purpose that reaches the main thread, it was.
  ///
  /// The rule this encodes: a TCC answer is a status glyph, and a status glyph
  /// is never worth the run loop. A stalled reply now leaves the previous value
  /// on screen instead of freezing the app.
  ///
  /// Only the surfaces that actually send an Apple Event. Asking TCC about a
  /// surface that never scripts anything would report it as "not yet asked"
  /// forever, and put an Allow… button on a permission nothing would use.
  private func refreshGrants() {
    // Strings rather than `Surface` values, so what crosses to the detached
    // task is unambiguously Sendable no matter what Surface grows later.
    // Enabled only. Asking TCC about a surface that will never start spends a
    // blocking IPC on a question with no consumer.
    // compactMap, not map: `bundleID` is optional now that a surface need not
    // be an app. Nothing is dropped here in practice — surfaces.json refuses a
    // manifest with `usesAppleEvents` true and no bundle id — so the filter
    // above already guarantees one.
    //
    // `needsAutomation`, not `usesAppleEvents`: Messages and Contacts read
    // through the file lane and script their app only to write, so with writes
    // off they send nothing and this asks TCC nothing. That is two blocking
    // IPCs saved per refresh, and — the reason it was changed — two rows that
    // no longer nag for a grant nothing on the Mac would ever spend.
    let surfaces = SurfaceSettings.enabledSurfaces
    let targets =
      surfaces
      .filter { $0.needsAutomation(allowWrites: SurfaceSettings.allowWrites($0)) }
      .compactMap { surface in surface.bundleID.map { (surface.id, $0) } }
    // System Events goes through the same door and must ride the same detached
    // task. It is not a Surface, so it cannot come from the list above — but it
    // is the identical blocking IPC, and running it on the main thread would
    // reproduce the freeze this whole method exists to avoid.
    let systemEventsID = Permissions.systemEventsBundleID
    // Read on the main actor and carried in, not probed inside the task: this
    // is app-wide, `diskAccess()` walks the surface list to find one store that
    // exists, and nine surfaces asking it nine times pays for one fact nine
    // times.
    let disk = diskAccess
    Task.detached {
      let statuses = targets.map { ($0.0, Permissions.automation(for: $0.1)) }
      let resolved = Dictionary(uniqueKeysWithValues: statuses)
      let events = Permissions.automation(for: systemEventsID)
      // The store probes ride this task for a smaller reason than the freeze
      // above, but the same one: resolving Mail's `V*` glob walks up to
      // nineteen candidate paths, and `refresh()` runs on every menu open.
      let grants = Dictionary(
        uniqueKeysWithValues: surfaces.map {
          ($0.id, Permissions.storeGrant(for: $0, diskAccess: disk))
        })
      let stores = Dictionary(
        uniqueKeysWithValues: surfaces.map { surface -> (String, StoreStatus) in
          guard let path = Permissions.resolveStore(surface) else { return (surface.id, .missing) }
          // `Darwin.access`, spelled out: `@Observable` synthesises an
          // `access(keyPath:)` on this class, and the bare name resolves to it.
          return (surface.id, .found(path: path, readable: Darwin.access(path, R_OK) == 0))
        })
      await MainActor.run {
        self.automation = resolved
        self.systemEvents = events
        self.grants = grants
        self.stores = stores
      }
    }
  }

  /// This surface's verdict, or `nil` until the first probe lands.
  ///
  /// Optional rather than an optimistic default: the alternative is painting
  /// green for the frame before the answer arrives, and a row that flickers
  /// from ready to a warning is worse than one that says it does not know yet.
  /// Callers draw the same `questionmark.circle` they drew for an unknown
  /// `AutomationStatus` before this existed.
  func status(for surface: Surface) -> SurfaceStatus? {
    guard let grant = grants[surface.id] else { return nil }
    return SurfaceStatus(
      surface: surface,
      // nil when nothing will be sent, which is NOT "not yet asked" — there is
      // nothing to ask for. `SurfaceStatus` leans on that distinction.
      automation: surface.needsAutomation(allowWrites: SurfaceSettings.allowWrites(surface))
        ? (automation[surface.id] ?? .notDetermined) : nil,
      grant: grant,
      store: stores[surface.id] ?? .checking)
  }

  /// Off the main thread: the prompt blocks until answered, and so does the
  /// launch below it.
  ///
  /// `.appNotRunning` takes the launching path because TCC cannot answer the
  /// question at all while the target is closed — measured, and spelled out on
  /// `Permissions.launchAndRequestAutomation`. Asking again without opening the
  /// app writes back the state it started in, which is the shape of a button
  /// that does nothing.
  func requestAutomation(_ surface: Surface) {
    // Both conditions hold together by construction: the manifest cannot
    // declare Apple Events without a target to send them to.
    guard surface.usesAppleEvents, let bundleID = surface.bundleID else { return }
    let needsLaunch = automation[surface.id] == .appNotRunning
    Task.detached {
      let result =
        needsLaunch
        ? Permissions.launchAndRequestAutomation(for: bundleID)
        : Permissions.requestAutomation(for: bundleID)
      await MainActor.run { self.automation[surface.id] = result }
    }
  }

  /// Ask for Automation to System Events.
  ///
  /// Detached for the reason in `refreshAutomation`, and doubly so here:
  /// `requestAutomation` blocks until the user answers the consent dialog,
  /// which can be minutes.
  func requestSystemEvents() {
    Task.detached {
      let result = Permissions.requestAutomation(for: Permissions.systemEventsBundleID)
      await MainActor.run { self.systemEvents = result }
    }
  }

  /// Ask for Accessibility, then re-read it.
  ///
  /// The prompt only offers to open System Settings — the switch is flipped by
  /// hand — so the answer arrives whenever the window is next brought forward,
  /// not when this returns. `refresh()` on activation is what actually updates
  /// the row; this just makes sure the app is listed to flip.
  func requestAccessibility() {
    Permissions.requestAccessibility()
    accessibility = Permissions.accessibility()
  }

  /// Raise the microphone prompt and write the answer back.
  ///
  /// Its own method for the reason `requestAutomation` is one: the two call
  /// sites used to fire `Task { _ = await Permissions.requestMicrophone() }`
  /// and drop the result on the floor, so a row that had just been granted
  /// went on saying "Microphone needed" until something else called
  /// `refresh()`.
  ///
  /// The prompt blocks until answered, which can be minutes — but unlike the
  /// Automation ones this is `async` on the main actor rather than detached,
  /// because `AVCaptureDevice.requestAccess` does its waiting off-thread and
  /// hands back a value.
  func requestMicrophone(_ surface: Surface) async {
    _ = await Permissions.requestMicrophone()
    grants[surface.id] = Permissions.storeGrant(for: surface, diskAccess: diskAccess)
  }
}

/// The summary panel: what is on, what is refused, and the way to whatever
/// needs a decision.
///
/// The chrome around all of that — the header, the footer row, the width, and
/// the body's scroll cap — is `MenuBarPanel` from `SupportKitMenuBar`, shared
/// with every other menu bar app in the fleet. It used to be written out here,
/// and the reasoning that argued for it has moved to the package with it: the
/// fourth *text* button this row measured truncating "Open Cupertino" to "Open
/// Cuperti…" at 320pt is why `MenuBarFooter` documents two glyph routes as its
/// working ceiling. What stays here is what is actually Cupertino's: which rows
/// the body draws.
///
/// Adopting it adds ⌘O and ⌘Q, which this row was missing and its siblings had.
struct StatusMenu: View {
  let model: StatusModel

  var body: some View {
    MenuBarPanel(
      app: Support.app,
      version: AppInfo.shortVersion,
      onOpenApp: { MainWindowController.show() },
      // The version opens About, which is the pane that says what the number
      // means — the build, the machine, the signing identity and the
      // copy-for-a-bug-report button.
      onShowAbout: { SettingsOpener.show(.about) },
      footer: MenuBarFooter(
        // The rule the hand-written row stated and the package now owns: what
        // opens something sits left, what you GO TO sits right. Refresh is
        // still not here — `onAppear` below already refreshes on every open, so
        // it reached no state the panel did not have, and it is what cost the
        // row its fourth spelled button.
        routes: [
          .logs { MainWindowController.show(.log) },
          .settings { SettingsOpener.show() },
        ],
        // A row that appears once after an update and then goes away, rather
        // than a permanent marker on something already on screen. MenuBarExtra
        // builds this content lazily, so the test is re-read each time it opens.
        whatsNew: Changelog.hasUnseen
          ? .init(version: Changelog.marketingVersion) { SettingsOpener.show(.whatsNew) }
          : nil
      )
    ) {
      // Above the entitlement notice, and it is the only thing here that outranks
      // it. That one explains why nothing works; this one is asking the reader
      // to take their hands off the keyboard, and it stops being true a few
      // seconds after they read it.
      DrivingNotice()
      ShellRunsNotice()

      // First otherwise, and in the popover rather than behind a tab. This is
      // the one state where nothing works at all, and whoever is reading it has
      // just been told by their assistant that a server failed to start.
      EntitlementNotice()

      // Not about the grant — that follows the signature and survives a move.
      // It is the bridge path written into other apps' configs that breaks.
      if let warning = model.location.warning {
        VStack(alignment: .leading, spacing: 6) {
          Label(warning, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
          Button("Reveal in Finder") { model.location.revealInFinder() }
            .controlSize(.small)
        }
        Divider()
      }

      // Status at a glance, carrying only the actions that will not wait. The
      // explanations, the writes toggles and the client wiring moved to
      // Settings when a fourth surface made this taller than the thing it is
      // supposed to be a summary of.
      // Through `StatusStyle` like everything else now. This row painted
      // green/`.secondary` while the sidebar footer painted the same fact
      // green/orange — two colours for one grant, neither of them the shared
      // mapping.
      HStack {
        let health: SurfaceHealth = model.diskAccess == .granted ? .ready : .needsSetup
        Label {
          Text("Full Disk Access")
        } icon: {
          Image(systemName: StatusStyle.healthIcon(health))
            .foregroundStyle(StatusStyle.healthTint(health))
        }
        Spacer()
        if model.diskAccess != .granted {
          Button("Grant…") { Permissions.openDiskAccessSettings() }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
      }

      // The one grant that is not a surface's own. It gates six of the rows
      // below, which is why it sits above them and why they no longer repeat
      // it — a rule, not a layout choice: see `SurfaceStatus.grant`.
      //
      // A divider rather than a "Permissions" heading. A heading announces a
      // category, and nothing would ever join this one: Accessibility, System
      // Events and the Safari extension are app-wide too, and `PermissionsPane`
      // records that they were deliberately kept out of this panel. One rule
      // line separates the app-wide fact from the per-surface list for a pixel,
      // on the panel whose own comment above records being trimmed twice.
      Divider()

      // Enabled only, and this is the feature's most visible payoff. The comment
      // above records that the explanations moved to Settings "when a fourth
      // surface made this taller than the thing it is supposed to be a summary
      // of"; there are eight now. It also removes up to eight live "Allow…"
      // buttons that would fire a real TCC consent dialog for a server that
      // cannot start.
      if SurfaceSettings.enabledSurfaces.isEmpty {
        // A bare gap between the disk-access row and the divider otherwise. The
        // vocabulary is the one this file already uses for a resting state.
        Text("No surfaces are on.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
      // One verdict per surface, not one grant. The glyph used to come from
      // `AutomationStatus` alone, which drew Screen grey and "not needed" while
      // every capture on the Mac refused, and drew Mail green with its store
      // unreadable. `SurfaceStatus` weighs every requirement the manifest
      // declares — and the button below now offers the step for whichever one
      // is missing, rather than only ever an Automation prompt.
      ForEach(SurfaceSettings.enabledSurfaces) { surface in
        let status = model.status(for: surface)
        HStack {
          Label {
            Text(surface.displayName)
          } icon: {
            // The probe has not landed yet. Same glyph an unknown
            // `AutomationStatus` drew here before — see `StatusModel.status`.
            Image(
              systemName: status.map { StatusStyle.healthIcon($0.health) } ?? "questionmark.circle"
            )
            .foregroundStyle(status.map { StatusStyle.healthTint($0.health) } ?? Color.secondary)
          }
          Spacer()
          // Ask here, where the dialog is expected, rather than letting the
          // first tool call block on it 30 seconds into a conversation.
          if let action = status?.action {
            Button(action.label) { action.run() }
              .buttonStyle(.glass)
              .controlSize(.small)
          } else if let status {
            Text(status.caption)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }

      Divider()

      ConnectionsSection(model: model)
    }
    // Permission state changes in System Settings, not here, so a menu drawn
    // once at launch is a menu that lies. `Permissions.automation` is the
    // non-prompting variant precisely so this is safe.
    .onAppear { model.refresh() }
  }
}

/// The unlicensed state, said plainly and where it will be seen.
///
/// The reason string is the same sentence `ServerHost` hands the bridge, which
/// hands it to the MCP host, which files it in a log nobody opens. Saying it
/// here as well is the difference between "it broke" and "I know why".
/// Whichever of the three things is worth saying here, and nothing when the
/// answer is "licensed" — a paying customer does not need a status line about
/// it every time they open the popover.
///
/// On a timeline because a trial ends on a clock rather than on an event. A
/// popover left open across the end of the window would otherwise keep offering
/// a countdown that had already run out, which is the same lie as showing a
/// stale "running" glyph for a server that died.
struct EntitlementNotice: View {
  @State private var revision = 0

  var body: some View {
    TimelineView(.periodic(from: .now, by: 15)) { _ in
      VStack(alignment: .leading, spacing: 12) {
        switch Entitlement.current {
        case .licensed:
          EmptyView()
        case .trial:
          TrialBanner()
          Divider()
        case .refused(let reason):
          LicenseBanner(reason: reason) { revision += 1 }
          Divider()
        }
      }
    }
    .id(revision)
  }
}

struct LicenseBanner: View {
  let reason: String
  /// Called after a trial is armed, so the popover redraws now rather than at
  /// the next tick. Pressing a button and watching nothing happen for fifteen
  /// seconds reads as a broken button.
  var onStartTrial: () -> Void = {}

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Unlicensed — servers will not start", systemImage: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
        .font(.caption)
        .fixedSize(horizontal: false, vertical: true)
      Text(reason)
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Text("Permissions, settings and the write controls are unaffected.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        // The trial leads, and only until it has been used. Somebody reading
        // this has just been told a server failed to start; the useful offer is
        // the one that makes it work in the next ten seconds, not the one that
        // opens a checkout.
        if !Trial.hasRun {
          Button("Start a \(Int(Trial.duration / 60))-minute trial") {
            Trial.start()
            onStartTrial()
          }
          .buttonStyle(.glassProminent)
          Button("Enter a key…") { SettingsOpener.show(.licence) }
            .buttonStyle(.glass)
        } else {
          Button("Enter a licence key…") { SettingsOpener.show(.licence) }
            .buttonStyle(.glassProminent)
        }
      }
      .controlSize(.small)
    }
  }
}

/// The trial, while it is running.
///
/// Deliberately not styled as a warning. Nothing is wrong — everything is
/// working, on purpose, and the orange triangle belongs to the state where it
/// is not.
struct TrialBanner: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Trial · \(Trial.remainingText)", systemImage: "clock")
        .foregroundStyle(.blue)
        .font(.caption)
      Text(
        "Every surface is running. When the window closes the servers stop, and your assistant will report the connection dropped."
      )
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      // Gated exactly as `LicensePane` gates the identical button. `isSelling`
      // is compiled in, so a build made while the store is closed would
      // otherwise offer a licence here and not there — two answers to one
      // question, in the same app, on the same launch.
      if LicenseLinks.isSelling {
        Button("Buy a licence…") { NSWorkspace.shared.open(LicenseLinks.buy) }
          .buttonStyle(.glassProminent)
          .controlSize(.small)
      }
    }
  }
}

/// Writes are withheld by not registering the tools at all
/// (`packages/*/src/tools/index.ts`) — and, since prompts shipped, the workflow
/// prompts that end in a mutation too (`packages/*/src/prompts.ts`). So this
/// decides what the assistant can even *see*, not merely whether it is allowed
/// to use it.
///
/// Which is why switching it off has to reach a server that is already
/// running: a node server registered its tools at spawn, so
/// `ServerHost.settingsChanged` stops one spawned with writes on, and its
/// editor reconnects to one spawned without.
///
/// `@AppStorage` rather than a copy cached on the model. The cached version read
/// the defaults once at init and the toggle wrote back from that snapshot, so a
/// value changed from anywhere else was silently overwritten the next time the
/// menu was drawn. That is exactly how `allowWrites.mail` went back to 0 after
/// being set to 1.
struct WritesToggle: View {
  /// Where the toggle is being drawn, which is the only thing that differs
  /// between the two callers. The key stays in one place: two views reading the
  /// same `@AppStorage` key agree by construction, which is exactly what the
  /// cached copy above did not.
  enum Style {
    /// Tucked under the surface it belongs to, in the main window's detail
    /// card. The surface is already named above it, so the toggle names itself.
    case inline
    /// A Settings row, where the surface has to name itself and the switch
    /// belongs at the trailing edge like every other control in that form.
    case row
  }

  private let surface: Surface
  private let style: Style
  /// Optional because the Settings row has no model to hand and does not need
  /// one — that pane is not painting a status glyph.
  private let model: StatusModel?
  @AppStorage private var allowWrites: Bool

  init(surface: Surface, style: Style = .inline, model: StatusModel? = nil) {
    self.surface = surface
    self.style = style
    self.model = model
    _allowWrites = AppStorage(wrappedValue: false, "allowWrites.\(surface.id)")
  }

  var body: some View {
    toggle
      // For a surface whose events are the write lane, this switch decides
      // whether an Automation grant is needed at all — so flipping it changes
      // the row above. Nothing else would re-probe: the popover refreshes on
      // `onAppear` and this pane does not, so the Access card would sit on the
      // previous answer until the window was reopened.
      .onChange(of: allowWrites) {
        guard surface.appleEventsScope == .writes else { return }
        model?.refresh()
      }
  }

  @ViewBuilder private var toggle: some View {
    switch style {
    case .inline:
      Toggle("Allow writes", isOn: $allowWrites)
        .toggleStyle(.checkbox)
        .font(.caption)
        .padding(.leading, 20)
    case .row:
      Toggle(isOn: $allowWrites) {
        SurfaceLabel(surface: surface)
      }
    }
  }
}

/// One extra opt-in switch, for a tool the write gate is the wrong flag for.
///
/// Same one-key-two-views shape as `WritesToggle` above, and the same reason:
/// the key lives in `surfaces.json`, so the toggle, the environment variable
/// the server reads and the capability cache key cannot disagree.
///
/// Drawn once per gate by `SurfaceDetail`, so a surface with none shows none;
/// which surfaces have gates, and which, is `surfaces.json`'s to say rather
/// than a list here to go stale. The description comes from the
/// manifest rather than from here because a switch that turns on a read of
/// authentication codes needs to say so at the point of decision, not in a
/// doc comment.
///
/// Switching a gate off reaches what is already running without anything
/// here: the in-process surfaces read the gate per request, and a node server
/// spawned with it on is stopped by `ServerHost.settingsChanged`, which
/// watches the defaults this writes. The one thing left to this view is the
/// recording, which outlives the request that started it.
struct GateToggle: View {
  private let surface: Surface
  private let gate: Surface.Gate
  @AppStorage private var isOn: Bool

  init(surface: Surface, gate: Surface.Gate) {
    self.surface = surface
    self.gate = gate
    _isOn = AppStorage(wrappedValue: false, SurfaceSettings.gateKey(surface, gate))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Toggle(gate.label, isOn: $isOn)
        .toggleStyle(.checkbox)
        .font(.caption)
        // Off means off for a recording already running, not only for the next
        // one — see `enforceRecordingGate`.
        .onChange(of: isOn) { _, on in
          if !on, surface.id == "sound" { ServerHost.shared.enforceRecordingGate() }
        }
      Text(gate.description)
        .font(.caption2)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 20)
      if let value = gate.value {
        GateValueField(surface: surface, gate: gate, value: value, isOn: isOn)
          .padding(.leading, 20)
          .padding(.top, 4)
      }
    }
    .padding(.leading, 20)
  }
}

/// The text a gate carries, under its switch: Safari's cookie gate's sites.
///
/// Disabled rather than hidden while the switch is off, so what is typed stays
/// visible and nothing is lost by flipping it — and `ServerLocator.gateValues`
/// passes it only while the switch is on, so a disabled field is also an
/// inert one.
///
/// Stored on Return or when the field is left, not on each keystroke: taking an
/// entry out stops the servers started with it (`SpawnConfig.narrowing`), and
/// a site half retyped is a site taken out.
struct GateValueField: View {
  private let value: Surface.Gate.Value
  private let isOn: Bool
  @AppStorage private var stored: String
  @State private var text: String
  @FocusState private var editing: Bool

  init(surface: Surface, gate: Surface.Gate, value: Surface.Gate.Value, isOn: Bool) {
    self.value = value
    self.isOn = isOn
    let key = SurfaceSettings.gateValueKey(surface, gate)
    _stored = AppStorage(wrappedValue: "", key)
    _text = State(initialValue: UserDefaults.standard.string(forKey: key) ?? "")
  }

  private func store() { if stored != text { stored = text } }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      TextField(value.label, text: $text, prompt: Text(value.placeholder))
        .textFieldStyle(.roundedBorder)
        .font(.caption)
        .autocorrectionDisabled()
        .disabled(!isOn)
        .focused($editing)
        .onSubmit(store)
        .onChange(of: editing) { if !editing { store() } }
        .onChange(of: stored) { if !editing { text = stored } }
        .onDisappear(perform: store)
        // Leaving the window or the app, and quitting, finish the edit too, and
        // none of them takes the focus off the field.
        .onReceive(
          NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)
        ) { _ in store() }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in store() }
      if isOn && text.trimmingCharacters(in: .whitespaces).isEmpty {
        Text("No sites listed, so no site's cookies can be read.")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
  }
}

/// Whether Cupertino serves this surface at all.
///
/// Two homes, one key, exactly as `WritesToggle` above: the Settings row is the
/// batch job — first-run pruning is eight decisions at once, which is a list
/// rather than eight navigations — and the detail-pane switch is the in-context
/// one, taken where the evidence for it is already on screen. `SurfaceDetail`'s
/// own doc comment is the argument for the second: those facts were once
/// "scattered between the popover, the Permissions tab and the log filter", and
/// a per-surface preference reachable only from a second window rebuilds exactly
/// that.
///
/// `@AppStorage` and never a cached copy, for the reason `WritesToggle` records
/// — but the stakes are higher here. A stale copy of `allowWrites` reverted a
/// checkbox; a stale copy of this one silently re-enables a surface AND writes
/// its key back into somebody's client config on the next Update.
///
/// `wrappedValue: surface.defaultEnabled` agrees with
/// `SurfaceSettings.isEnabled`'s fallback by construction. Do not change one
/// without the other; the app and the relay would then disagree about which
/// surfaces exist. Not a literal `true`: Screen and Sound default off, and a
/// hardcoded `true` here would draw their switch on while the relay served
/// nothing.
///
/// Shell is the exception, and draws and sets nothing through `@AppStorage`: it
/// reads the sealed value from `ShellSwitch` and hands every flip to it. Off is
/// at once; on opens the Shell pane with the confirming sheet up, which is the
/// only place a seal is made.
struct SurfaceSwitch: View {
  enum Style {
    /// Under the surface it belongs to, in the main window's detail pane.
    case inline
    /// A Settings row, where the surface has to name itself.
    case row
  }

  private let surface: Surface
  private let style: Style
  private let model: StatusModel
  @AppStorage private var enabled: Bool

  init(surface: Surface, style: Style = .inline, model: StatusModel) {
    self.surface = surface
    self.style = style
    self.model = model
    _enabled = AppStorage(wrappedValue: surface.defaultEnabled, SurfaceSettings.enabledKey(surface))
  }

  private var isShell: Bool { surface.id == ShellPane.surfaceID }

  /// The plain preference, or for Shell the sealed value and its one way in.
  private var isOn: Binding<Bool> {
    guard isShell else { return $enabled }
    let shell = ShellSwitch.shared
    return Binding(get: { shell.isOn }, set: { shell.set(on: $0) })
  }

  var body: some View {
    // Read in the body, so Shell's switch redraws when the seal moves, and after a
    // flip that changed nothing because a sheet now waits for the click.
    if isShell {
      let _ = ShellSwitch.shared.isOn
      let _ = ShellSwitch.shared.revision
    }
    control
      .onChange(of: enabled) { _, isOn in
        // Shell's switch does both of these itself, and its raw value is not
        // what is in force.
        guard !isShell else { return }
        // Off means off now, not at the next editor restart. An MCP host opens
        // one stdio connection when it launches and keeps it for the life of
        // that editor, so refusing new connections alone would leave the tools
        // somebody has just switched off sitting in a session that outlives the
        // decision.
        if !isOn { ServerHost.shared.stopSessions(for: surface) }
        // `model.clients` is only recomputed in `refresh()`, which fires on the
        // Settings window's `onAppear`. Without this, flipping a switch here and
        // walking to the Clients pane — same window, no reappearance — shows a
        // verdict computed before the change, for the rest of the session.
        model.refresh()
      }
  }

  @ViewBuilder private var control: some View {
    switch style {
    case .inline:
      Toggle("Enabled", isOn: isOn)
        .toggleStyle(.switch)
        .controlSize(.small)
        .labelsHidden()
    case .row:
      Toggle(isOn: isOn) {
        SurfaceLabel(
          surface: surface,
          caption: isOn.wrappedValue ? nil : "off — not served, and not written to clients")
      }
      .help(
        "Turn this off to stop serving \(surface.displayName). Clients you have already "
          + "configured keep the entry until you update them.")
    }
  }
}

/// What is talking to Cupertino right now.
///
/// The popover could previously say a great deal about permissions and nothing
/// at all about whether any of it was being used.
///
/// One row per client rather than per connection, and never more than `visible`
/// of them. This section lives in a popover with no `ScrollView`, so its height
/// has to be bounded by construction instead of by how many places someone has
/// wired Cupertino into — `Sessions.grouped` has the arithmetic.
struct ConnectionsSection: View {
  let model: StatusModel

  /// Grouping already bounds the list to the number of *kinds* of client
  /// installed. The cap is the backstop that makes that bound provable.
  private static let visible = 4

  var body: some View {
    let groups = Sessions.shared.grouped

    VStack(alignment: .leading, spacing: 6) {
      Text("Connections").font(.subheadline).bold()

      // Above the rows rather than in place of them: the socket still serves,
      // so bridge clients go on connecting while the port is taken.
      if model.hostError == nil, let error = model.httpError {
        Label(error, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.orange)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      }

      if let error = model.hostError {
        Label(error, systemImage: "exclamationmark.triangle.fill")
          .foregroundStyle(.red)
          .font(.caption)
          .fixedSize(horizontal: false, vertical: true)
      } else if groups.isEmpty {
        // Not a fault state. The bridge starts a server when a client connects
        // and the process exits with it, so idle is the normal resting shape.
        Text("No client connected.")
          .font(.caption)
          .foregroundStyle(.secondary)
      } else {
        ForEach(groups.prefix(Self.visible)) { group in
          row(group)
        }
        if groups.count > Self.visible {
          // The overflow is not lost, it is one click away — and the window it
          // opens lists every individual session, not just the hidden groups.
          Button("\(groups.count - Self.visible) more…") { openActivity() }
            .buttonStyle(.link)
            .font(.caption)
        }
      }
    }
  }

  private func row(_ group: Sessions.ClientGroup) -> some View {
    HStack(spacing: 6) {
      Image(systemName: "circle.fill")
        .font(.system(size: 6))
        .foregroundStyle(.green)
      // Free-form, straight off the peer's handshake. This app does not choose
      // the string, so it does not let it set the popover's width either.
      Text(group.displayName)
        .lineLimit(1)
        .truncationMode(.middle)
      if group.sessions > 1 {
        Text("×\(group.sessions)")
          .foregroundStyle(.secondary)
          .monospacedDigit()
      }
      Text(group.surfaces.joined(separator: ", "))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      Spacer(minLength: 6)
      // Last to give way: the count is the part that says anything is happening.
      Text("\(group.calls) call\(group.calls == 1 ? "" : "s")")
        .foregroundStyle(.secondary)
        .monospacedDigit()
        .layoutPriority(1)
    }
    .font(.caption)
  }

  /// Onto Connections specifically, not merely "open the window".
  ///
  /// This link says "N more…" under a list of connections, so the window it
  /// opens has to be showing them. It used to call `show()`, which brought the
  /// window forward on whatever pane it was last left on — and since the main
  /// window opens on the log by default, the common case was a link promising
  /// the connection list and delivering the log.
  private func openActivity() {
    MainWindowController.show(.connections)
  }
}

/// The banner that asks somebody to stop typing.
///
/// Worth stating plainly rather than hinting: this is the only capability in
/// the app that COMPETES with the person using the Mac, and the only one macOS
/// supplies no indicator for. `docs/desktop.md` measured what happens without
/// one — three failures blamed on the application that were somebody at the
/// keyboard, and two blamed on the keyboard that were bugs.
struct DrivingNotice: View {
  private var driving = DriveActivity.shared

  var body: some View {
    if let prompt = driving.prompt, let name = driving.promptName {
      // The same choice the card on screen offers, for somebody who looked here
      // first. Either one answers it.
      VStack(alignment: .leading, spacing: 6) {
        switch prompt {
        case .countdown:
          Label("About to drive \(name)", systemImage: "cursorarrow.rays")
            .foregroundStyle(.orange)
            .font(.callout.weight(.medium))
          Button("Cancel") { DrivingSession.respond(.stop) }
            .controlSize(.small)
        case .asking:
          Label("Cupertino wants to drive \(name)", systemImage: "hand.raised.fill")
            .foregroundStyle(.orange)
            .font(.callout.weight(.medium))
          HStack {
            Button("Allow") { DrivingSession.respond(.go) }
            Button("Don't") { DrivingSession.respond(.stop) }
          }
          .controlSize(.small)
        }
      }
      Divider()
    } else if let name = driving.displayName, let kind = driving.kind {
      VStack(alignment: .leading, spacing: 4) {
        if kind == .driving {
          if driving.handsOff {
            Label("Driving \(name)", systemImage: "cursorarrow.rays")
              .foregroundStyle(.orange)
              .font(.callout.weight(.medium))
            Text("Please don't use the keyboard or mouse until this finishes.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            // A session that has only reached an app behind theirs, through
            // its channel or Accessibility: nothing of theirs is contended.
            Label("Using \(name)", systemImage: "macwindow.on.rectangle")
              .foregroundStyle(.blue)
              .font(.callout.weight(.medium))
            Text("Behind your apps. You can keep working.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          // The same Stop as the card's cross, for somebody who went to the
          // menu bar instead. Both end the session and refuse the agent's next
          // verb for a while, so it cannot simply start another.
          if driving.sessionTarget != nil {
            Button("Stop driving") {
              // Off the main actor: handing back waits up to a second for the
              // previous application to come forward.
              Task.detached { DrivingSession.release(.person) }
            }
            .controlSize(.small)
          }
        } else {
          // The info tier: the screen is changing, the keyboard stays theirs.
          Label(kind.infoTitle(name), systemImage: kind.infoSymbol)
            .foregroundStyle(.blue)
            .font(.callout.weight(.medium))
          Text(kind.infoDetail)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Divider()
    }
  }
}

/// "Stop running commands", while any Shell command is running.
///
/// `ShellRunner.live` is not observable, so it is read once a second while the popover is open,
/// which is the only time anyone can see this.
struct ShellRunsNotice: View {
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { _ in
      if !ShellRunner.live.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Label("Running a command with Cupertino's access", systemImage: "terminal")
            .foregroundStyle(.orange)
            .font(.callout.weight(.medium))
          Button("Stop running commands") { ShellServer.stopAll() }
            .controlSize(.small)
        }
        Divider()
      }
    }
  }
}
