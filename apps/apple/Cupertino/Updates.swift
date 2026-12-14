import AppKit
import Observation
import Sparkle
import SwiftUI

/// The update check — the one thing in this app that opens a socket to the
/// internet, and the single documented exception to the claim in
/// docs/licensing.md.
///
/// Everything here is built around one property: **a Cupertino nobody has said
/// yes to has never resolved a name.** That is stronger than "the checkbox is
/// off", and it is why `SPUStandardUpdaterController` is not a stored property
/// built at launch but a `nil` that stays `nil`. Sparkle starts a scheduler the
/// moment it is constructed, so constructing it and then declining to check
/// would leave the claim resting on a flag rather than on the absence of the
/// machinery.
///
/// `scripts/audit-network.sh` asserts the shipped Info.plist agrees — checks
/// off, feed ours, public key present — so "off by default" is something CI
/// refuses to ship without rather than a sentence in a settings pane.
@MainActor
@Observable
final class UpdateController: NSObject {
  static let shared = UpdateController()

  /// The key recording that the user has answered, either way, at the consent
  /// card or in the Updates pane.
  static let choiceMadeKey = "updateChoiceMade"

  private var controller: SPUStandardUpdaterController?

  private(set) var isChecking = false
  private(set) var lastCheck: Date?

  /// Whether automatic checks are on.
  ///
  /// The answer lives in Sparkle's own `UserDefaults` key, and the plist
  /// default (`SUEnableAutomaticChecks`, false) already answers for a fresh
  /// install. A second `@AppStorage` mirror would be one more thing to drift.
  ///
  /// Stored here all the same, and that is not the mirror: it is seeded from
  /// that key and written only by `setAutomatic`, which writes the key in the
  /// same breath, so there is one writer and nothing to drift from. What
  /// storing buys is observation. The consent card and the Updates pane each
  /// seeded an `@State` copy once, in windows that live for the session, so an
  /// answer given in one never reached the other — and the card, still showing,
  /// could reverse a choice already made in Settings.
  private(set) var automatic = UserDefaults.standard.bool(forKey: "SUEnableAutomaticChecks")

  /// Whether the question has been answered, so the card can stop asking the
  /// moment it is — wherever it was answered.
  private(set) var choiceMade = UserDefaults.standard.bool(forKey: choiceMadeKey)

  /// Called from `applicationDidFinishLaunching`. Builds nothing unless the
  /// user has already opted in.
  ///
  /// The two guards mirror `promptForLicenseIfNeeded`, for the same reasons
  /// recorded there: a screenshot is of the product rather than of this
  /// machine's update state, and `--background` means the bridge started us
  /// while somebody is mid-sentence at an assistant.
  func startIfConsented() {
    guard !DemoSeed.isEnabled,
      !CommandLine.arguments.contains(BridgeProtocol.backgroundFlag),
      UserDefaults.standard.bool(forKey: "SUEnableAutomaticChecks")
    else { return }
    start()
  }

  /// An explicit Check Now. This is consent in itself — pressing it is asking —
  /// so it starts the updater even when automatic checks are off, and leaves
  /// them off.
  func checkNow() {
    start()
    // No updater means no callback will ever clear the spinner.
    guard let controller else { return }
    isChecking = true
    lastCheck = Date()
    controller.updater.checkForUpdates()
  }

  /// The answer, from the consent card or the Updates pane — the one path both
  /// take, so each sees the other's.
  ///
  /// Answering in the pane is answering the card too. Leaving it armed would ask
  /// again about a decision already made.
  func answer(_ on: Bool) {
    setAutomatic(on)
    UserDefaults.standard.set(true, forKey: Self.choiceMadeKey)
    choiceMade = true
  }

  private func setAutomatic(_ on: Bool) {
    if on { start() }
    controller?.updater.automaticallyChecksForUpdates = on
    // Written through even when no updater exists, so that a "no" answered at
    // the consent card is durable without constructing one to record it.
    UserDefaults.standard.set(on, forKey: "SUEnableAutomaticChecks")
    automatic = on
  }

  private func start() {
    // A Debug build never updates itself. Sparkle installs the RELEASE over
    // whatever bundle it runs from, so on 2026-10-27 a Debug app in
    // apps/apple/.build became a second notarized Cupertino.app, registering
    // a second copy of the Safari extension, and Safari stopped running the
    // extension until the extra copies were unregistered. The feed is the
    // release's; a Debug build has no business consuming it.
    #if !DEBUG
      guard controller == nil else { return }
      controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
    #endif
  }
}

extension UpdateController: SPUUpdaterDelegate {
  /// Sparkle asks on its own on second launch when `SUEnableAutomaticChecks` is
  /// absent. It is present and false, so this never fires — but the plist is a
  /// build input and this is code, and only one of the two survives somebody
  /// deleting a key they did not recognise.
  nonisolated func updaterShouldPromptForPermissionToCheck(forUpdates updater: SPUUpdater) -> Bool {
    false
  }

  /// Never postpone the relaunch.
  ///
  /// This once held the install until the last MCP session closed, on the
  /// reasoning that a client mid-tool-call gets an EOF and its host reports a
  /// dead server. Both halves of that were wrong. Sparkle calls this the moment
  /// somebody clicks Install and Relaunch, so the only thing it ever deferred
  /// was an explicit request — and `SUAutomaticallyUpdate` is false, so there is
  /// no other path that can reach it. A session is one *connection*, held open
  /// for the lifetime of the client, so `live` is empty only in the seconds
  /// nobody has an assistant running: one Claude Code window is eight of them.
  /// The held block therefore never fired, the panel dismissed with nothing
  /// shown, and the button read as broken.
  ///
  /// The EOF is still real; it is just handled a few milliseconds later and
  /// unconditionally, in `updaterWillRelaunchApplication` below, which SIGTERMs
  /// every Node server so the clients see an ordinary shutdown.
  nonisolated func updater(
    _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
    untilInvokingBlock installHandler: @escaping () -> Void
  ) -> Bool { false }

  /// Servers spawned by the outgoing bundle keep running from its inode after
  /// Sparkle replaces it, so an MCP host would quietly go on talking to the
  /// previous version's code over a socket the new app never bound.
  ///
  /// SIGTERM for the same reasons `endTrialSessions` gives: the child exits on
  /// its own, the pumps see EOF, and the session leaves the Activity window by
  /// the ordinary path. SIGKILL after a short grace for one that does not, since
  /// it would otherwise outlive the relaunch serving the old code.
  ///
  /// The host's own pid map, not `Sessions.shared.live`. Every in-process
  /// session is listed there under Cupertino's own pid, so walking that list
  /// sent SIGTERM to this process mid-loop — see `terminateChildren`.
  ///
  /// The listener first. It used to come second, so a bridge connecting between
  /// the two had a server spawned from the outgoing bundle after the sweep, the
  /// exact orphan this exists to prevent.
  nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
    MainActor.assumeIsolated {
      ServerHost.shared.stop()
      ServerHost.shared.terminateChildren()
    }
  }

  /// Every check ends here, found or not, failed or not. The user-driver
  /// callbacks below only fire when there is something to show, so a check that
  /// failed (no network, a feed that would not parse) or found nothing new left
  /// the button saying "Checking…" until the app quit.
  nonisolated func updater(
    _ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
    error: (any Error)?
  ) {
    Task { @MainActor in isChecking = false }
  }
}

extension UpdateController: SPUStandardUserDriverDelegate {
  /// A scheduled check that finds something posts a notification instead of
  /// stealing focus. Cupertino spends nearly all of its life as an accessory
  /// nobody is looking at, and an alert in front of the window someone *is*
  /// looking at is the wrong way to mention a point release.
  nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

  /// `DockPresence` follows the windows, but it is driven by exactly one
  /// trigger — `NSWindow.willCloseNotification` — because every window this app
  /// owns is opened through `HostedWindow.show()`, which calls `update()`
  /// itself. Sparkle's alert is the first window that arrives from neither
  /// path, and without this it appears with no Dock icon, no app menu and no
  /// ⌘-Tab entry: the exact "reads as broken rather than as restrained" failure
  /// DockPresence was written against.
  ///
  /// The hop mirrors `updateAfterClose`'s: the notification arrives before the
  /// window is on screen, so counting immediately would not yet see it.
  nonisolated func standardUserDriverWillHandleShowingUpdate(
    _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
    state: SPUUserUpdateState
  ) {
    Task { @MainActor in
      isChecking = false
      try? await Task.sleep(for: .milliseconds(50))
      DockPresence.update()
    }
  }

  nonisolated func standardUserDriverWillFinishUpdateSession() {
    Task { @MainActor in
      isChecking = false
      DockPresence.update()
    }
  }
}

/// Help › Check for Updates…, the same explicit check as the Updates pane's Check Now, and
/// so consent in itself. Disabled while a check runs, and in a Debug build, whose `start()`
/// builds no updater. The Help menu exists only while a window is open (`DockPresence`).
struct CheckForUpdatesCommand: View {
  private var updates: UpdateController { .shared }

  var body: some View {
    Divider()
    Button("Check for Updates…") { updates.checkNow() }
      .disabled(Self.isDebugBuild || updates.isChecking)
  }

  private static var isDebugBuild: Bool {
    #if DEBUG
      true
    #else
      false
    #endif
  }
}
