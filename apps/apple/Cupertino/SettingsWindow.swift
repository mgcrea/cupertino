import AppKit
import Combine
import SupportKit
import SupportKitSettings
import SwiftUI

/// The panes, and the key the selection persists under.
///
/// Persisted rather than held in `@State` because opening Settings *at* a pane
/// is how the first-run licence prompt works: write the selection, then open the
/// window. It is also what makes a deep link land on a window that is already
/// open — `@AppStorage` observes the write, so `SettingsOpener.show(.licence)`
/// moves the sidebar selection whether the window was built a moment ago or has
/// been sitting behind Xcode for an hour.
/// The protocol is qualified because this enum has the same name as it, which
/// is the fleet's convention.
///
/// Three sections, which is what Armada arrived at once the two pairs below
/// outgrew sitting on the end of the configuration list.
///
/// The first is what Cupertino does and what it did: General, Activity,
/// Permissions. Permissions is configuration even though it is the one pane
/// that only hands off to System Settings — what a server is allowed to reach
/// is tuning, and somebody who opens it is in the middle of setting the app up
/// rather than looking something up.
///
/// The second is the fleet's two pairs. What's New and Updates are the version
/// pair: what did this build change, and is there a newer one. Updates sits
/// after it rather than in General, where it was a Section under the version
/// number, on the theory that somebody wondering whether they are current has
/// already looked there — which holds only for the people who scroll.
///
/// About and Help are the identity pair, because both are where somebody goes
/// when something is wrong rather than when they are tuning something. About is
/// here at all because the version and the identity line used to be the first
/// Section of General, which answered "which build is this" on the page about
/// launching at login. Help is a pane rather than rows on About because
/// Cupertino is `LSUIElement`, so the Help menu carrying these same three links
/// only exists while a window happens to be open.
///
/// Licence is last and alone: somebody opens it because of a refusal or a
/// receipt, never to tune something.
enum SettingsPane: String, SupportKitSettings.SettingsPane {
  case general
  case audit
  case permissions
  case whatsNew
  case updates
  case about
  case help
  case licence

  var title: LocalizedStringKey {
    switch self {
    case .general: "General"
    case .audit: "Activity"
    case .permissions: "Permissions"
    case .about: "About"
    case .whatsNew: "What's New"
    case .updates: "Updates"
    case .help: "Help"
    case .licence: "Licence"
    }
  }

  var systemImage: String {
    switch self {
    case .general: "gearshape"
    case .audit: "list.bullet.rectangle"
    case .permissions: "lock.shield"
    case .about: "info.circle"
    case .whatsNew: "sparkles"
    case .updates: "arrow.down.circle"
    case .help: "questionmark.circle"
    case .licence: "key"
    }
  }

  var group: SettingsPaneGroup {
    switch self {
    case .general, .audit, .permissions: .configuration
    case .whatsNew, .updates, .about, .help: .information
    case .licence: .entitlement
    }
  }

  /// Only ever on What's New, and only while something is genuinely unread. The
  /// package draws nothing for 0, so the read case needs no branch of its own.
  var badge: Int { self == .whatsNew && Changelog.hasUnseen ? Changelog.unseen.count : 0 }

  static var defaultPane: SettingsPane { .general }

  /// The pane a screenshot stage asks for — and nil every other time.
  ///
  /// This replaces `openStagedWindow` writing the selection through
  /// `show(_:)`, which persisted it: a capture run left the developer's own
  /// settings pointing at whatever the last screenshot needed. A staged pane
  /// overrides the stored one and drops every selection write, so it must stay
  /// nil outside a capture or the sidebar freezes for real users.
  static var staged: SettingsPane? {
    guard DemoSeed.isEnabled, case .settings(let pane) = DemoSeed.stage.subject else { return nil }
    return pane
  }
}

/// Cupertino's section between the package's pair. Sections draw in ascending
/// `order`, and `.entitlement` sits at 1_000 to leave room for exactly this.
extension SettingsPaneGroup {
  nonisolated static let information = SettingsPaneGroup(order: 500)
}

/// The Settings window.
///
/// See `HostedWindow` for why this is an `NSWindow` rather than a SwiftUI
/// `Settings` scene: the scene opens through an app menu that `LSUIElement`
/// removes, so its button did nothing at all. `MainMenu` puts the ⌘, back by
/// hand.
@MainActor
enum SettingsWindowController {
  /// See `MainWindowController.autosaveName`.
  static let autosaveName = "settings-panes"

  private static let hosted = HostedWindow(
    // Renamed from "settings" deliberately. The old autosaved frame was sized
    // for a 580pt tab view; this window has a sidebar and a minimum a good deal
    // wider, and reopening into a frame smaller than the content can occupy is
    // how a window comes back with its detail column crushed to nothing.
    // A new name is a one-time reset of position and size, and nothing else.
    title: "Cupertino Settings", autosaveName: autosaveName,
    // Screenshot mode opens it at the capture size instead. It has to be *this*
    // number rather than a resize later on: `HostedWindow` pins the frame the
    // window was created with against SwiftUI's own layout pass, and anything
    // set after `show()` loses to that pass. See `DemoSeed.settingsContentSize`.
    contentSize: DemoSeed.isEnabled
      ? DemoSeed.settingsContentSize : NSSize(width: 720, height: 520),
    content: { SettingsView(model: StatusModel.shared) })

  static func show(_ pane: SettingsPane) {
    Support.settings.select(pane)
    hosted.show()
  }

  /// Settings, without naming a pane — ⌘, and the app menu item, where nobody
  /// has said which one they want. The persisted selection stands, so this
  /// reopens on whatever was last being read instead of resetting to General.
  /// Every `show(_:)` caller is a deep link and keeps overriding it.
  static func show() {
    hosted.show()
  }
}

/// The entry point for callers that are not already on the main actor.
enum SettingsOpener {
  static func show(_ pane: SettingsPane) {
    Task { @MainActor in SettingsWindowController.show(pane) }
  }

  static func show() {
    Task { @MainActor in SettingsWindowController.show() }
  }
}

/// Everything that is configuration rather than status.
///
/// The split is deliberate and it is what the menu bar popover was losing. A
/// menu answers "what is happening right now" at a glance; it had grown four
/// surfaces of permission controls, a client wiring section and five rows of
/// About, none of which is a glance. Those live here, where there is room to
/// explain them, and the popover went back to being a status view with the
/// actions that are genuinely urgent.
///
/// A sidebar rather than the tab strip this used to be. Tabs price every pane
/// at one icon and one word across the top, which was survivable at four and is
/// the reason nothing could be added to it; a source list costs a column and
/// then stays free. It also puts Settings in the same shape as the main window,
/// and it is what every Mac app people already have open does — System Settings
/// and Xcode included.
struct SettingsView: View {
  let model: StatusModel

  var body: some View {
    SettingsScaffold(selection: Support.settings, staged: SettingsPane.staged) { pane in
      switch pane {
      case .general: GeneralPane(model: model)
      case .audit: AuditPane()
      case .permissions: PermissionsPane(model: model)
      case .about: AboutPane()
      case .whatsNew: WhatsNewPane()
      case .updates: UpdatesPane()
      case .help:
        // A replacement intro rather than the package default, which invites
        // bugs, ideas and questions but deliberately stops short of inviting a
        // pull request — true only where the tracker is the source. Cupertino's
        // is: `Support.app.trackerURL` is this project's own repository.
        HelpSettingsPane(
          app: Support.app,
          preferIssueTracker: Support.preferIssueTracker,
          intro: """
            Bugs, ideas and questions are all welcome, and none of them is a bother. \
            Cupertino is built in the open, so an issue or a pull request lands where the \
            code does. The feedback form and the issue template arrive with your version, \
            macOS, Mac model and language already filled in, where you can read them \
            before anything is sent.
            """
        )
      case .licence: LicensePane()
      }
    }
    // Sized for the content, never the window. The minimum is what keeps the
    // widest row in Permissions — an app icon, a name, a status and a control —
    // on one line. 720 wide against the main window's 1120 leaves ~200pt of it
    // showing on each side, so Settings opens in front of the main window
    // rather than over the whole of it.
    .settingsWindowSize(minWidth: 680, idealWidth: 720, minHeight: 440, idealHeight: 520)
    .onAppear { model.refresh() }
    // Readiness is signalled by `PermissionsPane`, not here.
    //
    // It used to be a `.task` on this view, which was correct until the
    // `writes` stage needed the pane SCROLLED before the shutter fired. Two
    // tasks racing would let this one win and report a screen still sitting at
    // the top, filed as the write gate — a real screen, correctly sized,
    // showing the wrong part. Signalling from the pane that does the scrolling
    // makes the order an ordering rather than a race.
  }
}

/// The shared About pane, plus the one row that is Cupertino's own.
///
/// This is new: the version and the identity line used to be the first Section
/// of General. `AboutSettingsPane` brings the app icon, the System and Model
/// rows and the copy button with it, and `showsIdentifier` adds the bundle id —
/// and with it the package's debug-build notice.
///
/// `copySummary` keeps what the old button copied. The package's default is
/// `bugReportSummary`, which documents a rule: the same four facts the feedback
/// URL carries and no more. `AppInfo.buildLine` adds the commit and the signing
/// identity, which are facts about the BUILD rather than about the person
/// running it — worth having in a bug report, and this app's decision to make
/// rather than a rule to widen for the whole fleet.
///
/// `includesSupport: false` because Help is its own pane now; leaving it on
/// would draw Send Feedback, Report an Issue and Cupertino Support in both.
private struct AboutPane: View {
  var body: some View {
    AboutSettingsPane(
      app: Support.app,
      showsIdentifier: true,
      copySummary: AppInfo.buildLine,
      includesSupport: false,
      preferIssueTracker: Support.preferIssueTracker
    ) {
      LabeledContent("Build", value: AppInfo.identityLine)
        .textSelection(.enabled)
    }
  }
}

/// Every pane is a grouped `Form`, which is what draws the inset cards, the
/// hairlines between rows and the trailing-edge controls. Doing it by hand — a
/// `VStack` of `HStack`s, as this file used to — is how four panes end up with
/// four slightly different row heights and three different label widths.
struct GeneralPane: View {
  let model: StatusModel
  /// What the service reports, never what was last clicked. Read back after
  /// every change, on appear, and whenever the app comes to the front — the
  /// registration is changed from System Settings too, and by an update
  /// replacing the bundle under it.
  @State private var launchAtLogin = LoginItem.isEnabled
  @State private var loginNeedsApproval = LoginItem.requiresApproval
  @State private var loginError: String?
  @AppStorage(SurfaceSettings.appLazyToolsKey) private var lazyTools = false
  @AppStorage(SurfaceSettings.opensAppsKey) private var opensApps = true
  /// Written only once the listener is bound there, by `applyPort`: the stored
  /// port is what client entries are judged against, so it must never name a
  /// port nobody serves.
  @AppStorage(HTTPPort.key) private var httpPort = HTTPPort.defaultPort
  /// What is typed, which reaches `httpPort` only through `applyPort`.
  @State private var portDraft: Int?
  /// Why the last port change was refused.
  @State private var portError: String?

  var body: some View {
    Form {
      Section {
        Toggle(isOn: $lazyTools) {
          Text("Load tools on demand")
          Text(
            "Serve a search tool and a dispatcher instead of listing every tool up front. "
              + "Cuts what a client reads on connect by about four fifths, at the cost of a "
              + "coarser permission prompt: your client asks once per surface for reads and "
              + "once for writes, rather than naming each tool.\n\n"
              + "Two things are skipped automatically. Claude Code and Claude Desktop already "
              + "load tool schemas only when they need them, so they are served the whole "
              + "listing whatever this says. So is any surface too small for the trade to pay "
              + "— Contacts and Messages have too few tools to be worth searching."
          )
        }
      } header: {
        Text("Context")
      } footer: {
        Text("Applies the next time a client connects. Each surface can override this.")
      }

      Section {
        Toggle(isOn: $opensApps) {
          Text("Open an app when a tool needs it")
          Text(
            "When Mail, Notes, Reminders or the Simulator is closed and a tool cannot answer "
              + "without it, Cupertino opens it behind the app you are using. When this is off, "
              + "the tool asks for the app to be opened instead. Writes that already start their "
              + "app still do."
          )
        }
      } header: {
        Text("Closed apps")
      } footer: {
        Text("Applies the next time a client connects.")
      }

      Section {
        NoticeStyleControl()
      } header: {
        Text("On-screen notice")
      } footer: {
        Text(
          "The card Cupertino shows while it is driving an application, or changing what is on "
            + "screen. It always appears, on the display holding that application."
        )
      }

      Section {
        NoticeSoundControl()
      } header: {
        Text("Notice sounds")
      } footer: {
        Text(
          "For when you are not looking at the screen the card is on. The volume is relative to "
            + "the Mac's own output. An agent working through a sequence shows one card rather "
            + "than one per step, so these play twice a session and not twice a keystroke."
        )
      }

      Section {
        // A binding whose setter is the click, rather than `onChange` on the
        // state. Putting the box back to what the service says is a write to
        // that same state, and `onChange` fired again for it: a registration
        // that landed in `.requiresApproval` read back as off, the handler ran
        // with `false`, and the click that asked for launch at login ended in
        // `unregister()` with the intent recorded as not wanted. Here reading
        // back is only a read.
        Toggle(
          isOn: Binding(
            get: { launchAtLogin },
            set: { value in
              loginError = LoginItem.set(value)
              // Trust the service, not the checkbox: a refused registration has
              // to put the box back rather than claim something untrue.
              readLoginItem()
            })
        ) {
          Text("Launch at login")
          Text(
            "Cupertino starts on demand when a client connects. This only removes the wait on the first call."
          )
        }
        .disabled(!model.location.isStable)
        .onAppear(perform: readLoginItem)
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in readLoginItem() }
      } header: {
        Text("Startup")
      } footer: {
        if let loginError {
          Text(loginError).foregroundStyle(.red)
        } else if loginNeedsApproval {
          HStack(alignment: .firstTextBaseline) {
            Text("Waiting for your approval in System Settings › General › Login Items.")
            Button("Open Login Items") { LoginItem.openSettings() }
              .buttonStyle(.link)
          }
        }
      }

      Section {
        LabeledContent {
          HStack {
            TextField("Port", value: $portDraft, format: .number.grouping(.never))
              .labelsHidden()
              .frame(width: 90)
              .onSubmit(applyPort)
            // Applied on Return or here, never per keystroke: each apply
            // restarts the listener, and typing 8840 passes through 8, 88
            // and 884 on the way.
            if let portDraft, portDraft != servedPort {
              Button("Apply", action: applyPort)
            }
          }
          .disabled(DemoSeed.isEnabled)
          .onAppear { portDraft = servedPort }
        } label: {
          Text("Port")
          Text(
            "Clients wired over HTTP reach Cupertino at 127.0.0.1 on this port, from 1024 to "
              + "65535. Nothing outside this Mac can connect."
          )
        }
      } header: {
        Text("HTTP endpoint")
      } footer: {
        // As the window shows a port it could not bind at launch.
        if let portError {
          Label(portError, systemImage: "exclamationmark.triangle")
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
        } else {
          Text(
            "Changing it restarts the listener and ends the HTTP sessions open now. "
              // The promise only where it is kept: a Debug build, a copy
              // outside Applications, a capture and `autoWireClients NO` never
              // rewrite on their own.
              + (ClientWiring.rewiresAutomatically
                ? "Cupertino rewrites the entries of clients wired over HTTP with the new port "
                  + "as soon as it is listening there."
                : "Clients wired over HTTP then read as out of date until you press Update in "
                  + "each one's pane; nothing is rewritten for you.")
          )
        }
      }

      Section {
        LabeledContent {
          if model.location.warning != nil {
            Button("Reveal in Finder") { model.location.revealInFinder() }
          }
        } label: {
          Text("Location")
          // Not about the grant — that follows the signature and survives a
          // move. It is the bridge path written into other apps' configs that
          // breaks.
          if let warning = model.location.warning {
            Text(warning).foregroundStyle(.orange)
          } else {
            Text(
              "Installed where the clients expect it. Moving Cupertino breaks the bridge path written into their configs, not the permission grant."
            )
          }
        }
      }
    }
    .formStyle(.grouped)
  }

  private func readLoginItem() {
    launchAtLogin = LoginItem.isEnabled
    loginNeedsApproval = LoginItem.requiresApproval
  }

  /// The port HTTP entries are written with: the stored one, read through
  /// `HTTPPort` so an unset or invalid value shows the build's default. A
  /// capture shows the fixture's.
  private var servedPort: Int {
    _ = httpPort  // observed, so a write elsewhere redraws the field
    return DemoSeed.isEnabled ? DemoSeed.httpPort : HTTPPort.configured
  }

  /// Moves the listener to the typed port, and stores it only once it is
  /// bound there. A port that cannot be bound leaves the old one served and
  /// stored, and says why.
  private func applyPort() {
    guard let typed = portDraft, (1024...65535).contains(typed) else {
      portError = "Choose a port from 1024 to 65535. Cupertino is still on \(servedPort)."
      portDraft = servedPort
      return
    }
    guard typed != servedPort else {
      portError = nil
      return
    }
    if let error = ServerHost.shared.moveHTTP(to: typed) {
      portError = error
      portDraft = servedPort
    } else {
      httpPort = typed
      portError = nil
      // After the store, so the entries are written with the new port. Only
      // where the automatic rewire runs at all: elsewhere Update does it.
      if ClientWiring.rewiresAutomatically { ClientWiring.rewireAll(because: "port") }
    }
    // The clients' status follows the stored port: HTTP entries naming the
    // old one now read as stale.
    model.refresh()
  }
}

/// Where the driving notice sits, how big it is, and whether it is audible.
///
/// In General rather than beside "Before driving" in the Desktop and Simulator
/// panes, which is where every other decision about driving lives. The split is
/// on scope: that control governs what happens before an agent takes the
/// keyboard, which only those two surfaces do, and this governs a card nine
/// surfaces can light — Safari opening a page and Notes launching draw the same
/// window in the same corner.
///
/// A change applies to the card ON SCREEN, not the next one: `DriveActivity`
/// re-renders twice a second while a notice is up and `DrivingOverlay` compares
/// the style it drew with the one stored, so a corner picked while an agent is
/// working moves the card within half a second.
private struct NoticeStyleControl: View {
  @AppStorage(NoticeStyle.Keys.placement)
  private var placement = NoticeStyle.defaults.placement.rawValue
  @AppStorage(NoticeStyle.Keys.size) private var size = NoticeStyle.defaults.size.rawValue
  @AppStorage(NoticeStyle.Keys.margin) private var margin = NoticeStyle.defaults.margin

  var body: some View {
    LabeledContent {
      screen
    } label: {
      Text("Position")
      Text("Which corner or edge of the display the card sits in.")
    }

    Picker("Size", selection: $size) {
      ForEach(NoticeStyle.Size.allCases, id: \.self) { option in
        Text(option.label).tag(option.rawValue)
      }
    }
    .pickerStyle(.segmented)

    // The sample card follows the slider, because a number of points means
    // little until the card is seen that far in. Rounded here rather than with
    // `step:`, which draws a tick for every stop.
    LabeledContent {
      HStack {
        Slider(
          value: Binding(get: { margin }, set: { margin = $0.rounded() }), in: NoticeStyle.margins
        )
        .labelsHidden()
        .accessibilityLabel("Distance from the edge")
        .accessibilityValue("\(Int(margin)) points")
        Text("\(Int(margin)) pt")
          .monospacedDigit()
          .foregroundStyle(.secondary)
          .frame(width: 48, alignment: .trailing)
      }
      .frame(width: 220)
    } label: {
      Text("Distance from the edge")
      Text("How far in from the sides of the display the card sits.")
    }
    .onChange(of: margin) { DrivingOverlay.shared.preview() }

    // The setting is otherwise unanswerable from here: the card only appears
    // while an agent is working, so a corner picked in Settings is a corner
    // found out about later.
    LabeledContent {
      Button("Show the card") { DrivingOverlay.shared.preview() }
    } label: {
      Text("Preview")
      Text("Puts a sample card where the real one would go, for a couple of seconds.")
    }
  }

  /// Six tiles inside the outline of a display.
  ///
  /// A picture rather than a `Picker`, because the answer is a position and a
  /// menu listing "Top left, Top, Top right…" makes somebody read six phrases
  /// to answer a question about geometry. The outline is what makes the two
  /// rows of three read as corners at all — without it they are six rectangles
  /// — and the gap down the middle is the part of the screen this control
  /// cannot put the card in, which is the part somebody is looking at.
  ///
  /// Every tile still carries its written name, in the tooltip and to
  /// VoiceOver, because a picture is not a label.
  private var screen: some View {
    VStack(spacing: 0) {
      row([.topLeft, .top, .topRight])
      Spacer(minLength: 6)
      row([.bottomLeft, .bottom, .bottomRight])
    }
    .padding(5)
    .frame(width: 98, height: 62)
    .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 6))
    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.separator) }
  }

  private func row(_ places: [NoticeStyle.Placement]) -> some View {
    HStack(spacing: 4) {
      ForEach(places, id: \.self) { place in
        let chosen = placement == place.rawValue
        Button {
          placement = place.rawValue
        } label: {
          RoundedRectangle(cornerRadius: 2)
            .fill(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary))
            .frame(width: 26, height: 12)
            .overlay {
              RoundedRectangle(cornerRadius: 2)
                .strokeBorder(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator))
            }
        }
        .buttonStyle(.plain)
        .help(place.label)
        .accessibilityLabel(place.label)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
      }
    }
  }
}

/// Which of the Mac's alert sounds the notice makes, and how loudly.
///
/// Two menus and no switch. A switch beside them would have a fourth state —
/// on, with both set to None — that says nothing the menus do not already say,
/// and somebody who set a sound and heard nothing would have two places to look
/// instead of one. Silence is a row in the list.
///
/// The names are read off `/System/Library/Sounds` rather than written out, so
/// this is whatever this macOS has. See `NoticeSounds`.
private struct NoticeSoundControl: View {
  @AppStorage(NoticeStyle.Keys.arriving) private var arriving = NoticeStyle.defaults.arriving
  @AppStorage(NoticeStyle.Keys.leaving) private var leaving = NoticeStyle.defaults.leaving
  @AppStorage(NoticeStyle.Keys.volume) private var volume = NoticeStyle.defaults.volume

  private var silent: Bool { arriving.isEmpty && leaving.isEmpty }

  var body: some View {
    picker("When the card appears", selection: $arriving)
    picker("When it goes", selection: $leaving)

    // Played when the slider is LET GO rather than on every step, which would
    // stack a few dozen restarts of one file into a buzz.
    Slider(value: $volume, in: 0...1) {
      Text("Volume")
    } minimumValueLabel: {
      Image(systemName: "speaker.fill")
    } maximumValueLabel: {
      Image(systemName: "speaker.wave.3.fill")
    } onEditingChanged: { editing in
      guard !editing else { return }
      NoticeSounds.play(arriving.isEmpty ? leaving : arriving, volume: volume)
    }
    // Nothing to set the volume of. Left visible rather than hidden, so the
    // row does not appear and disappear as the menus above it change.
    .disabled(silent)
    .accessibilityLabel("Volume")
  }

  private func picker(_ title: String, selection: Binding<String>) -> some View {
    Picker(title, selection: selection) {
      Text("None").tag("")
      Divider()
      ForEach(NoticeSounds.names, id: \.self) { name in
        Text(name).tag(name)
      }
    }
    // A sound is chosen by ear, so picking one plays it. Choosing None plays
    // nothing, which is the correct preview of None.
    .onChange(of: selection.wrappedValue) { _, name in
      NoticeSounds.play(name, volume: volume)
    }
  }
}

/// The grants that have no surface.
///
/// Automation and the write toggles used to be here too, as one row per app
/// each. They moved to `SurfaceDetail` — the main window already has one pane
/// per surface, and that pane's own doc comment records these facts having once
/// been "scattered between the popover, the Permissions tab and the log filter"
/// with nothing answering "is Mail working" in one place. Keeping a second copy
/// in Settings was that scattering, still going.
///
/// What is left is the line the split is on: **a grant that cannot be expressed
/// per app.** Full Disk Access says so in its own row comment below — it is
/// indivisible. Accessibility and System Events have exactly one consumer, the
/// Mail composer, but are equally app-wide: granting them "for Mail" is not a
/// thing macOS offers, and a per-app row would imply it was.
struct PermissionsPane: View {
  let model: StatusModel

  var body: some View { form }

  private var form: some View {
    Form {
      Section {
        LabeledContent {
          if model.diskAccess == .granted {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          } else {
            Button("Grant…") { Permissions.openDiskAccessSettings() }
          }
        } label: {
          Text("Full Disk Access")
          // One row, not one per surface: the grant is indivisible, and showing
          // it per surface would imply a containment that does not exist.
          Text(StatusStyle.diskAccessHint(model.diskAccess))
        }
      }

      // Its own section because these two are not per-surface and not
      // interchangeable with the rows above. They gate ONE thing — filling a
      // Mail reply or forward — and they gate it together: the composer is
      // reached through System Events, so both must be granted, and until this
      // section existed neither was visible anywhere in the app.
      //
      // Grouped rather than split across Automation and a lone Accessibility
      // row, because the failure they produce is identical. `prop()` swallows
      // the exception either way, so a missing grant of either kind arrives as
      // the same "no composer window" error — which is exactly how one of them
      // got diagnosed as the other.
      Section {
        LabeledContent {
          if model.accessibility == .granted {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          } else {
            // Two buttons, because the prompt cannot grant it: the first makes
            // the app appear in the list, the second is where the switch is.
            HStack {
              Button("Ask…") { model.requestAccessibility() }
              Button("Open…") { Permissions.openAccessibilitySettings() }
            }
          }
        } label: {
          Text("Accessibility")
          Text(StatusStyle.accessibilityHint(model.accessibility))
        }

        LabeledContent {
          switch model.systemEvents {
          case .granted:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
          case .denied:
            Button("Open…") { Permissions.openAutomationSettings() }
          default:
            Button("Allow…") { model.requestSystemEvents() }
          }
        } label: {
          Text("System Events")
          Text(StatusStyle.caption(model.systemEvents))
        }
      } header: {
        Text("Mail composer")
      } footer: {
        Text(
          "Replying and forwarding fill Mail's compose window directly, which needs both of "
            + "these. Every other tool works without them, so a missing grant here shows up only "
            + "as a reply that will not send.")
      }

      // Not an app-wide grant like the three above, and not a per-surface one
      // either: it is a switch inside Safari. It earns a row because it is the
      // only permission here the SERVER cannot see for itself — a disabled
      // extension leaves its last captures on disk and simply stops adding
      // more, so the store keeps answering with an ever-older page.
      Section {
        LabeledContent {
          HStack(spacing: 8) {
            if model.safariExtension == .enabled {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            // One label per state, or none, from `StatusStyle` — so this row
            // and the Safari pane's cannot drift, and neither can offer a
            // button for a state it cannot act on.
            if let label = StatusStyle.safariExtensionAction(model.safariExtension) {
              Button(label) { Permissions.openSafariExtensionSettings() }
            }
          }
        } label: {
          Text("Safari extension")
          Text(StatusStyle.safariExtensionHint(model.safariExtension, location: model.location))
        }
      } header: {
        Text("Page content")
      } footer: {
        Text(
          "Reading what a page says needs this extension, and Safari grants it one website at a "
            + "time — enabling it is not enough on its own. Everything else Safari can answer "
            + "works without it.")
      }

    }
    .formStyle(.grouped)
  }
}

/// A form row's leading half for one surface: the app's own icon, its name, and
/// whatever this pane has to say about it underneath.
///
/// Spelled out rather than left to `LabeledContent`'s two-`Text` convention,
/// which produces the title-and-description pair only when the label is Text and
/// nothing else — and these rows lead with an icon.
struct SurfaceLabel: View {
  let surface: Surface
  var caption: String?

  var body: some View {
    Label {
      VStack(alignment: .leading, spacing: 1) {
        Text(surface.displayName)
        if let caption {
          Text(caption)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    } icon: {
      SurfaceIconView(surface: surface)
    }
  }
}

/// The glyphs and sentences shared by the popover and the Permissions pane.
///
/// Hoisted out of `StatusMenu` when the two grew a second caller: a status icon
/// that disagrees between the menu and Settings is a small bug that reads as a
/// big one.
enum StatusStyle {
  /// A surface with no Apple Events lane has no automation state to report, and
  /// every other caption here would be a lie about it: "not yet asked" implies
  /// something will ask, and a cross implies something is broken. Nothing is
  /// going to ask, because the server never scripts the app — which is a fact
  /// worth showing rather than hiding, since it means one permission fewer.
  static func automationIcon(_ surface: Surface, _ status: AutomationStatus?) -> String {
    surface.usesAppleEvents ? icon(status) : "minus.circle"
  }

  static func automationTint(_ surface: Surface, _ status: AutomationStatus?) -> Color {
    surface.usesAppleEvents ? tint(status) : .secondary
  }

  static func automationCaption(_ surface: Surface, _ status: AutomationStatus?) -> String {
    // Scripted only to write, and writes are off — so nothing will send an
    // event and nothing will ask for the grant. Reporting "not yet asked" here
    // was true and useless: it nagged for a permission that turning one switch
    // on is the only way to ever spend.
    if surface.appleEventsScope == .writes, !SurfaceSettings.allowWrites(surface) {
      return "not needed — writes are off"
    }
    guard !surface.usesAppleEvents else { return caption(status) }
    // A capability has no app behind it, so "reads only" would explain the
    // wrong thing: the grant is not declined here, there is simply nothing to
    // automate.
    if surface.kind == .capability { return "not needed — there is no app to script" }
    // Reading "reads only" off usesAppleEvents held for every surface until Maps,
    // which writes SQL into its Core Data store and still sends no Apple Event.
    // The grant is equally not needed either way — only the reason differs, and
    // the read-only half of it is now false for exactly one surface.
    return surface.supportsWrites
      ? "not needed — this surface never scripts the app"
      : "not needed — this surface reads only"
  }

  /// What the button on an automation row should say, or nil when the row has
  /// nothing left to offer.
  ///
  /// Shared for the same reason the glyphs are: three call sites paint this row
  /// — the popover, the Permissions pane and the surface detail — and a button
  /// that says something different in each is a small bug that reads as a big
  /// one.
  ///
  /// `.appNotRunning` gets "Open…" rather than "Allow…" because opening the app
  /// is literally what the click does. TCC returns `procNotFound` for a closed
  /// target whether or not it is asked to prompt (measured — see
  /// `Permissions.launchAndRequestAutomation`), so consent cannot be requested
  /// until the app is running, and a button promising to allow something would
  /// be describing a step that has to happen first.
  static func actionLabel(_ status: AutomationStatus?) -> String? {
    switch status {
    case .granted: nil
    // A denial cannot be re-prompted; it has to change in Settings.
    case .denied: "Settings…"
    case .appNotRunning: "Open…"
    default: "Allow…"
    }
  }

  /// The aggregate glyph and tint — what the popover, the sidebar row and the
  /// sidebar footer all paint now.
  ///
  /// Here rather than on `SurfaceHealth` itself for the reason this whole enum
  /// exists: one place decides what green means, so the three renderers cannot
  /// drift. `SurfaceHealth` is the verdict; these are how it looks.
  static func healthIcon(_ health: SurfaceHealth) -> String {
    switch health {
    case .ready: "checkmark.circle.fill"
    // A triangle rather than a cross. A cross reads as broken, and this state
    // is "one step left" — the button beside it is the step.
    case .needsSetup: "exclamationmark.triangle.fill"
    case .fault: "xmark.octagon.fill"
    }
  }

  static func healthTint(_ health: SurfaceHealth) -> Color {
    switch health {
    case .ready: .green
    case .needsSetup: .orange
    case .fault: .red
    }
  }

  /// The dot beside a client, in the sidebar and at the top of its pane.
  ///
  /// Here rather than on `ClientWiring` for the reason every other glyph in this
  /// enum is here: one place decides what green, orange and red mean in this
  /// app, and a client that reads amber in the sidebar and red in its own header
  /// is a small bug that reads as a big one.
  ///
  /// `.extra` is amber and not green, which is the one debatable call: nothing is
  /// broken, and the entry only costs an assistant definitions it will never
  /// use. It is amber because it is the state a button can finish, and grey
  /// would file it with "nothing to do here".
  static func clientTint(_ status: ClientWiring.Status) -> Color {
    switch status {
    case .configured: .green
    case .incomplete, .extra, .oldTransport, .notServing: .orange
    case .stale, .unreadable: .red
    // Grey covers two different absences on purpose. Neither is a fault, and
    // neither is something this app can fix without being asked.
    case .notInstalled, .notConfigured: .secondary
    }
  }

  /// The AUTOMATION glyph, which is now one input to the aggregate above rather
  /// than the whole verdict. Still drawn on its own by the Access card, whose
  /// job is the per-grant breakdown.
  static func icon(_ status: AutomationStatus?) -> String {
    switch status {
    case .granted: "checkmark.circle.fill"
    case .appNotRunning: "moon.zzz"
    case .notDetermined, .none: "questionmark.circle"
    default: "xmark.circle.fill"
    }
  }

  static func tint(_ status: AutomationStatus?) -> Color {
    switch status {
    case .granted: .green
    case .denied: .red
    default: .secondary
    }
  }

  static func caption(_ status: AutomationStatus?) -> String {
    switch status {
    case .granted: "automation allowed"
    case .denied: "automation denied"
    case .notDetermined, .none: "not yet asked"
    // Not a verdict — TCC cannot answer while the app is closed, so this is a
    // step that has not happened yet rather than a permission that was refused.
    case .appNotRunning: "not running — open it to check"
    case .failed(let code): "error \(code)"
    }
  }

  /// What the Safari extension row says under its name.
  ///
  /// `notInstalled` gets its own sentence rather than being folded into
  /// "off": on a Debug build the appex is stripped, so that is the correct
  /// answer, and telling someone to enable a thing that is not there is how a
  /// permission row wastes ten minutes.
  ///
  /// It takes the install location because that sentence was only ever true of
  /// a Debug build, and it was shown to everyone. In a RELEASE build the same
  /// state has a different cause and a different fix: Safari will not list an
  /// extension whose container is translocated or living outside
  /// `/Applications`, which `InstallLocation` already knows and no other row
  /// was asking it about.
  static func safariExtensionHint(
    _ status: SafariExtensionStatus, location: InstallLocation
  ) -> String {
    switch status {
    case .enabled:
      "enabled — allow it per website from Safari's toolbar"
    case .disabled:
      "switched off in Safari"
    case .notInstalled:
      #if DEBUG
        "not in this build — a locally built app ships no extension"
      #else
        location.isInApplications
          ? "Safari has no record of it yet. Open Safari, then check Settings ▸ Extensions."
          : "Safari cannot see it from where this app is running — move Cupertino to Applications and open it from there."
      #endif
    case .unknown:
      "could not be read"
    }
  }

  /// The button beside that row, or none.
  ///
  /// Same shape as `actionLabel` above, and for the same reason it was written:
  /// this row used to offer "Open Safari…" for every state that was not
  /// enabled, which made a provably dead button. On a Debug build the appex is
  /// stripped, so `notInstalled` is the normal answer and Safari has nothing to
  /// show; `unknown` means the question failed, which sending someone to Safari
  /// does not answer either.
  ///
  /// `enabled` DOES get one, which is the case that looks least like it needs
  /// it. The switch being on is only half the setup — Safari asks per website —
  /// and the pane that grants that is the pane this opens.
  static func safariExtensionAction(_ status: SafariExtensionStatus) -> String? {
    switch status {
    case .enabled, .disabled: "Open Safari…"
    case .notInstalled, .unknown: nil
    }
  }

  static func accessibilityHint(_ status: AccessibilityStatus) -> String {
    switch status {
    // Deliberately narrower than it was. This checks the app; the composer is
    // what the user cares about, and a green row has been measured beside a
    // composer the servers could not reach — several stale entries under one
    // bundle identifier, each check matching a different one. Promising the
    // composer here is what made that failure so hard to place.
    case .granted:
      "Granted to Cupertino. Replies also need it to reach the servers — check diagnostics."
    // Not "denied": `AXIsProcessTrusted` cannot tell a refusal from a question
    // never asked, so the wording has to cover both without claiming either.
    case .denied: "Not granted. Replies and forwards will fail until it is."
    }
  }

  static func diskAccessHint(_ status: DiskAccessStatus) -> String {
    switch status {
    case .granted:
      // Deliberately blunt. The honest description of what was granted.
      "Search and message bodies are available. This grant covers the whole disk, not just Mail."
    case .denied:
      "Without it, search falls back to Apple Events — usable for Notes, far too slow for Mail."
    case .storeMissing:
      "No Mail or Notes store found on this Mac."
    }
  }
}

/// The update controls.
///
/// A pane rather than the Section in General it used to be — see `SettingsPane`
/// for why. What the version number gave it by being directly above, it now
/// carries itself: the first row says which build this is, from the same
/// `AppInfo.version` General reads, so the pane answers "am I current" without
/// sending anybody back a page.
///
/// Cupertino is the only thing in this app that can reach the internet, so the
/// caption says what the check sends in plain terms rather than leaving it to
/// the privacy policy. See docs/licensing.md.
struct UpdatesPane: View {
  private var updates = UpdateController.shared

  var body: some View {
    Form {
      Section {
        LabeledContent("Version", value: AppInfo.version)

        // The row's whole label is the answer to "am I current", because a row
        // titled the same thing as the button beside it says nothing twice.
        LabeledContent {
          Button("Check Now…") { updates.checkNow() }
            .disabled(updates.isChecking)
        } label: {
          Text(lastCheck)
        }
        // `UpdateController.start` is a no-op in Debug, so the button above does
        // nothing there. Saying so keeps it from reading as broken.
        #if DEBUG
          Text("A Debug build never updates itself.")
            .foregroundStyle(.secondary)
        #endif
      }

      Section {
        // Bound to the controller, not to a copy seeded when the pane was
        // built: Settings lives for the session, and the consent card can
        // answer the same question while it does.
        Toggle(
          isOn: Binding(get: { updates.automatic }, set: { updates.answer($0) })
        ) {
          Text("Check for updates automatically")
        }
      } footer: {
        Text(
          """
          This is the only network connection Cupertino makes, and it makes none \
          at all until you turn this on or press Check Now. It reads one file, \
          cupertino.mgcrea.io/appcast.xml, and sends no identifier with it: not \
          your licence key, not a machine id.
          """
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .formStyle(.grouped)
  }

  /// A sentence either way. The row previously showed nothing at all before the
  /// first check, which reads as a missing value rather than as the answer.
  private var lastCheck: String {
    guard let last = updates.lastCheck else { return "Not checked yet" }
    return "Last checked \(last.formatted(.relative(presentation: .named)))"
  }
}

/// Everything about what Cupertino records.
///
/// A pane of its own because these settings had outgrown a `Section` in
/// General: what the live log keeps, whether any of it survives a quit, and —
/// once it does — how long it is kept, whether it carries the text of your
/// mail, and how it leaves the machine.
///
/// The per-surface override stays on the surface, beside its write gate. This
/// pane is the default; a surface is the exception to it.
private struct AuditPane: View {
  @AppStorage(SurfaceSettings.appCaptureKey) private var capture = CallCapture.defaultMode.rawValue
  @AppStorage(SurfaceSettings.appContentKey) private var content = false
  @AppStorage(AuditLog.enabledKey) private var keepFile = false
  @AppStorage(AuditLog.payloadsKey) private var filePayloads = false
  @AppStorage(AuditLog.contentKey) private var fileContent = false
  @AppStorage(AuditLog.maxDaysKey) private var maxDays = AuditLog.defaultMaxDays
  @AppStorage(AuditLog.maxMegabytesKey) private var maxMegabytes = AuditLog.defaultMaxMegabytes

  @State private var summary: AuditLog.Summary?
  /// While a verification is running. It reads every segment, which takes
  /// seconds on a full log, so it runs off the main thread and says so.
  @State private var verifying = false
  @State private var note: String?
  @State private var fingerprint = AuditSigning.currentFingerprint()
  @State private var copied = false
  /// Bumped on every defaults write, so the contents caption follows switches
  /// this pane does not own — each surface's own content and capture settings
  /// live in its detail pane, and nothing here would otherwise redraw for them.
  @State private var defaultsRevision = 0

  var body: some View {
    Form {
      Section {
        Picker("Record", selection: $capture) {
          ForEach(CallCapture.Mode.allCases, id: \.self) { mode in
            Text(mode.label).tag(mode.rawValue)
          }
        }
        Text(
          "What every surface records unless it says otherwise. The Activity window keeps this in "
            + "memory."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        Toggle(isOn: $content) {
          Text("Include contents")
          // The result half was missing here too. Examples kept, because they
          // ground an abstract sentence — but they are examples of the argument
          // half only, and a surface with no prose in its arguments (Screen)
          // still has its return value withheld.
          Text(
            "Off. What a tool returns is logged as «redacted», and prose in its arguments — a "
              + "mail body, a message, a note's text — is blanked. What is left is the "
              + "structure: which tool, which mailbox, which recipient.")
        }
      } header: {
        Text("What is recorded")
      }

      Section {
        Toggle("Keep an audit log on disk", isOn: $keepFile)
        Text(
          keepFile
            ? "Records survive a quit, in \(AuditLog.directory.path), readable only by you."
            : "Off. The Activity window is a ring in memory and nothing outlives the app."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        Toggle("Include arguments and results in the file", isOn: $filePayloads)
          .disabled(!keepFile)

        // The third act, and the only toggle in this app with a warning on it.
        // Getting somebody's mail onto disk should take three deliberate
        // switches, not one — and the last of them should say what it does.
        //
        // Not gated on the app-wide "Include contents" above. A surface's own
        // override is what wins at runtime, so that gate greyed this out while
        // a surface's contents were going to disk, and kept it from being
        // turned on when the override was the only one set. The caption names
        // the surfaces instead, from the same rule the log applies.
        Toggle(isOn: $fileContent) {
          Text("…including message contents")
          Text(contentCaption)
        }
        .disabled(!keepFile || !filePayloads)

        LabeledContent("Keep for") {
          Stepper("\(maxDays) days", value: $maxDays, in: 1...365)
        }
        LabeledContent("At most") {
          Stepper("\(maxMegabytes) MB", value: $maxMegabytes, in: 5...5000, step: 5)
        }
        Text(
          "Whichever runs out first. The log is written in segments and a whole segment is "
            + "dropped at a time — a chain cannot lose a record from the middle and still verify."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      } header: {
        Text("On disk")
      }

      Section {
        HStack {
          Button(verifying ? "Verifying…" : "Verify") { Task { await verify() } }
            .disabled(verifying)
          Button("Export…") { export() }
          Button("Delete the log") { erase() }
            .disabled((summary?.records ?? 0) == 0)
          Spacer()
        }
        if let summary {
          Text(
            summary.report.isIntact
              ? "\(summary.records) records across \(summary.segments) "
                + "segment\(summary.segments == 1 ? "" : "s"), \(bytes(summary.bytes)). "
                + (summary.startsAtSegment > 1
                  // Retention dropping the oldest segments is the designed
                  // behaviour, not damage — but "the chain verifies" alone
                  // would overclaim, since it verifies only what is left.
                  ? "The chain verifies from segment \(summary.startsAtSegment); retention "
                    + "dropped what came before it."
                  : "The chain verifies.")
              : "\(summary.records) records, and the chain does NOT verify: "
                + describe(summary.report.failures)
          )
          .font(.caption)
          .foregroundStyle(summary.report.isIntact ? Color.secondary : .red)
          .fixedSize(horizontal: false, vertical: true)
        }
        if let note {
          Text(note).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Text(
          "Each record carries a hash of the one before it, so an edited field, a deleted record "
            + "or a truncated file can be detected. That is the whole claim: it catches tampering "
            + "by something that does not know it is a chain. It is not proof against anyone who "
            + "can write the file, because they can recompute it."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      } header: {
        Text("The chain")
      }

      Section {
        if let fingerprint {
          LabeledContent {
            Button {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(
                (try? AuditSigning.publicKey()) ?? "", forType: .string)
              copied = true
            } label: {
              Image(systemName: copied ? "checkmark" : "doc.on.doc")
            }
            .buttonStyle(.borderless)
            .help("Copy the full public key")
            .task(id: copied) {
              guard copied else { return }
              try? await Task.sleep(for: .seconds(2))
              copied = false
            }
          } label: {
            Text(fingerprint).font(.system(.body, design: .monospaced))
            Text("This Mac's export key")
          }
        } else {
          Text("No key yet — one is made the first time you sign an export.")
            .font(.caption).foregroundStyle(.secondary)
        }
        Text(
          "Signing an export proves it came from this Mac and has not been altered since. It "
            + "does not prove the log was not curated before it was signed — you control this "
            + "machine. And it only means anything to someone who already has the key above, "
            + "sent to them some other way: a key that travels only inside the export proves "
            + "nothing, because a forger would include their own."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        Text(
          "A new Mac makes a new key. Exports already signed keep verifying against the old one."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      } header: {
        Text("Signing")
      }
    }
    .formStyle(.grouped)
    .onReceive(
      NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
        .receive(on: DispatchQueue.main)
    ) { _ in defaultsRevision += 1 }
    .task { await verify() }
  }

  private func verify() async {
    verifying = true
    defer { verifying = false }
    summary = await AuditLog.shared.verifyInBackground()
    note = nil
  }

  private func export() {
    guard let outcome = AuditExport.run() else { return }
    note = outcome.note
    if let written = outcome.summary { summary = written }
    fingerprint = AuditSigning.currentFingerprint()
  }

  private func erase() {
    AuditLog.shared.clear()
    // Nothing left to read, so this is instant — but through the same path,
    // so there is one way the pane learns what is on disk.
    Task {
      await verify()
      note = "The log on disk is gone."
    }
  }

  /// The surfaces whose own settings record contents: what this switch puts
  /// in the file, with the two above it on. Asked of `AuditLog`'s rule rather
  /// than re-derived, so the caption and the file cannot disagree.
  private var surfacesRecordingContent: [Surface] {
    _ = defaultsRevision
    return SurfaceSettings.enabledSurfaces.filter {
      AuditLog.contentReachesDisk(
        auditEnabled: true, payloads: true, content: true,
        surfaceCapturesContent: SurfaceSettings.capturesContent($0),
        surfaceMode: SurfaceSettings.captureMode($0))
    }
  }

  /// Names the surfaces, because "message contents" is a promise about all of
  /// them and the switches that decide it are per surface.
  private var contentCaption: String {
    let names = surfacesRecordingContent.map(\.displayName)
    guard !names.isEmpty else {
      return "No surface records contents, so none would reach the file. Contents are "
        + "turned on with Include contents above, or on a surface of its own."
    }
    let list = ListFormatter.localizedString(byJoining: names)
    let record = names.count == 1 ? "records" : "record"
    if keepFile && filePayloads && fileContent {
      return "⚠ What \(list) \(record) — mail bodies, message text, "
        + "what a tool returned — is written to a file on disk, unencrypted. FileVault is what "
        + "protects it at rest."
    }
    if fileContent {
      return
        "Nothing reaches a file until one is kept with arguments and results in it. Then what \(list) "
        + "\(record) goes into it, contents included."
    }
    return
      "Off. The file keeps only the structure of what \(list) \(record). "
      + "Turning this on writes their contents to disk, which is a separate decision from "
      + "showing them on screen."
  }

  private func bytes(_ count: Int) -> String {
    count < 1024 * 1024
      ? "\(count / 1024) KB" : String(format: "%.1f MB", Double(count) / 1024 / 1024)
  }

  /// Say what broke, not just that something did — a verifier that reports
  /// "invalid" and stops is a verifier nobody can act on.
  private func describe(_ failures: [AuditChain.Failure]) -> String {
    guard let first = failures.first else { return "no detail" }
    let rest = failures.count > 1 ? " (and \(failures.count - 1) more)" : ""
    switch first {
    case .unreadable(let line): return "line \(line) is not a record\(rest)"
    case .unknownVersion(let line, let version):
      return "line \(line) is format \(version), which this build cannot check\(rest)"
    case .brokenHash(let seq): return "record \(seq) was edited\(rest)"
    case .brokenLink(let seq): return "a record before \(seq) was removed\(rest)"
    case .outOfOrder(let seq): return "record \(seq) is out of sequence\(rest)"
    }
  }

}
