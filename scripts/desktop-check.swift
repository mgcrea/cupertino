import AppKit
import Foundation
import IOKit.pwr_mgt

/// Asserts that the in-process `desktop` server speaks MCP, and that its write
/// gate holds in both directions.
///
/// ## Why this exists
///
/// The same gate `scripts/verify-servers.sh` cannot be, for the reason
/// `screen-check.swift` gives at length: that script scans a `cli.js` and spawns
/// it under the bundled runtime, and a surface the app serves itself has
/// neither. `make bundle` runs only that script, so without this a broken
/// in-process server would reach a signature.
///
/// Driven directly rather than through the bridge, because the socket is claimed
/// by BUNDLE IDENTIFIER: on a machine with Cupertino installed a bridge
/// handshake tests the installed copy and passes while the artifact is broken.
///
/// ## Nothing here drives anything
///
/// This is the check with the most to be careful about, because the surface it
/// pins can click. Every `tools/call` assertion below is either a REFUSAL path
/// that returns before `AccessibilityDriver` is reached, or a read against this
/// process's own list of running applications. Nothing is pressed, nothing is
/// typed, and no synthetic event is posted — a check that moved the mouse of the
/// machine running CI would be its own incident.
///
/// It also runs with no Accessibility grant, on purpose: the observe half has to
/// answer without one, and `list_apps` is exactly where that is provable.
///
/// Run with `make desktop-check`.
@main
struct DesktopCheck {
  static var failures = 0
  static var checks = 0

  static var skipped = 0

  static func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    checks += 1
    if condition() {
      print("  ok   \(label)")
    } else {
      print("  FAIL \(label)")
      failures += 1
    }
  }

  /// A check that could not run, counted and named rather than omitted.
  ///
  /// Its absence is the thing worth reporting: a check wrapped in `if let` does
  /// not fail on a machine where its subject is missing, it disappears, and the
  /// total quietly drops while the suite still says "passed". The count is the
  /// only line most people read.
  static func skip(_ label: String, _ reason: String) {
    checks += 1
    skipped += 1
    print("  SKIP \(label) — \(reason)")
  }

  static let surface = Surface.named("desktop")!

  static func ask(
    _ method: String, id: Int = 1, params: [String: Any]? = nil, writes: Bool = false,
    anyApp: Bool = false
  ) -> [String: Any]? {
    var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
    if let params { message["params"] = params }
    let line = String(
      data: try! JSONSerialization.data(withJSONObject: message), encoding: .utf8)!
    guard
      let reply = DesktopServer.handle(
        line, surface: surface, writesAllowed: writes, scope: anyApp ? .any : .brokered),
      let data = reply.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return object
  }

  static func toolNames(writes: Bool, anyApp: Bool = false) -> [String] {
    let reply = ask("tools/list", writes: writes, anyApp: anyApp)
    let result = reply?["result"] as? [String: Any]
    let tools = result?["tools"] as? [[String: Any]] ?? []
    return tools.compactMap { $0["name"] as? String }.sorted()
  }

  /// The text of a tool result, which is where a refusal explains itself.
  static func callText(
    _ name: String, _ args: [String: Any], writes: Bool, anyApp: Bool = false
  ) -> (String, Bool) {
    let reply = ask(
      "tools/call", params: ["name": name, "arguments": args], writes: writes, anyApp: anyApp)
    let result = reply?["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]] ?? []
    let text = content.first?["text"] as? String ?? ""
    return (text, result?["isError"] as? Bool ?? false)
  }

  /// The verbs that can change the machine. Named once so the two directions of
  /// the gate below are asserted against the same list.
  static let driving = [
    "apple_desktop_activate", "apple_desktop_click", "apple_desktop_focus",
    "apple_desktop_hover", "apple_desktop_key", "apple_desktop_press",
    "apple_desktop_raise_window", "apple_desktop_set_value",
    "apple_desktop_set_window_frame", "apple_desktop_type", "apple_desktop_run",
    "apple_desktop_release", "apple_desktop_press_menu", "apple_desktop_show_menu",
    "apple_desktop_drag", "apple_desktop_select", "apple_desktop_launch",
    "apple_desktop_scroll",
  ]

  static func json(_ text: String) -> [String: Any]? {
    text.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
  }

  static let observing = [
    "apple_desktop_diagnostics", "apple_desktop_expand", "apple_desktop_find_elements",
    "apple_desktop_get_attribute", "apple_desktop_list_apps", "apple_desktop_list_windows",
    "apple_desktop_menu", "apple_desktop_ui_tree", "apple_desktop_user_activity",
    "apple_desktop_wait_for",
  ]

  // Explicit opt-in only. Read the same running app before and after a change,
  // reporting wall time per walk (including setup), never window contents.
  // apps/apple/.build/desktop-check --benchmark com.apple.finder
  static func benchmark(_ bundle: String) throws {
    let miss = AccessibilityDriver.Matcher(identifier: UUID().uuidString)
    for mode in ["miss", "interactive", "all"] {
      for sample in 0...5 {
        let start = ContinuousClock.now
        let tree = try AccessibilityDriver.tree(
          bundleId: bundle, windowIndex: nil, detail: mode == "interactive" ? .interactive : .all,
          bounds: .init(), scope: .any, match: mode == "miss" ? miss.accepts : nil)
        let walked = ContinuousClock.now
        let body = DesktopServer.treeBody(tree)
        let end = ContinuousClock.now
        if sample == 0 { continue }
        print(
          mode, sample, "visited", tree.visited, "matched", tree.elements.count,
          "returned", body["returned"] ?? 0, "stop", tree.stoppedBy ?? "none",
          "walk", start.duration(to: walked), "render", walked.duration(to: end))
      }
    }
  }

  static func main() {
    if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--benchmark" {
      do { try benchmark(CommandLine.arguments[2]) } catch {
        print(error.localizedDescription)
        exit(1)
      }
      return
    }
    print("\ndesktop server")

    // ─── handshake ──────────────────────────────────────────────────────────
    let initialize = ask("initialize")
    let info = (initialize?["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
    check("initialize answers with serverInfo", info?["name"] as? String == "cupertino-desktop")
    check(
      "negotiates the protocol version the node servers do",
      (initialize?["result"] as? [String: Any])?["protocolVersion"] as? String
        == DesktopServer.protocolVersion)
    check(
      "a notification draws no reply",
      DesktopServer.handle(
        #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, surface: surface,
        writesAllowed: false, scope: .brokered) == nil)
    check(
      "an unknown method is a JSON-RPC error",
      ((ask("nope/list")?["error"] as? [String: Any])?["code"] as? Int) == -32601)

    // The session changes a caller's first move — a call that waits, a refusal
    // that means ask rather than retry, a tool to call at the end — and a
    // resource is pull-only, so it has to be in what a client loads on connect.
    let instructionsOn =
      (ask("initialize", writes: true)?["result"] as? [String: Any])?["instructions"] as? String
      ?? ""
    let instructionsOff =
      (ask("initialize", writes: false)?["result"] as? [String: Any])?["instructions"] as? String
      ?? ""
    check(
      "with writes on, the connect-time instructions say to hand the Mac back",
      instructionsOn.contains("apple_desktop_release")
        && instructionsOn.contains("apple_desktop_run"))
    check(
      "with writes off, they name no driving tool",
      !instructionsOff.isEmpty && !instructionsOff.contains("apple_desktop_release"))

    // ─── the gate is registration, not refusal ──────────────────────────────
    //
    // docs/alternatives.md claims this as a differentiator, so it has to hold
    // here more than anywhere: this is the surface where a refused-but-visible
    // tool would invite a model to keep looking for a way to press something.
    let off = toolNames(writes: false)
    let on = toolNames(writes: true)

    check("with writes off, the observing tools are all registered", off == observing.sorted())
    check(
      "with writes off, NO driving tool appears in tools/list",
      driving.allSatisfy { !off.contains($0) })
    check(
      "with writes on, every driving tool appears",
      driving.allSatisfy { on.contains($0) })
    check(
      "writes on is exactly writes off plus the driving tools", on == (observing + driving).sorted()
    )
    check("the tool list is a pure function of the gate", toolNames(writes: false) == off)

    // Defence in depth: a non-compliant client can call a tool it was never
    // shown. The server must refuse rather than trust the listing to have done
    // the work — and it must refuse BEFORE reaching AccessibilityDriver, which
    // is what makes this assertion safe to run at all.
    for name in driving {
      let (text, isError) = callText(
        name, ["handle": "e1", "x": 0, "y": 0, "text": "", "key": "return", "value": ""],
        writes: false)
      check(
        "\(name) is refused when called with writes off",
        isError && text.lowercased().contains("switched off"))
    }

    // Refused means NOTHING happened, including the notice. `click`, `type` and
    // `key` announce before posting — they are the verbs that actually collide
    // with the person at the keyboard, since they land wherever focus is — so
    // this pins that the announcement sits after the gate rather than before it.
    // Runs before anything in this check deliberately lights the indicator.
    check(
      "a refused driving verb lights no indicator",
      DriveActivity.current() == nil)

    // ─── the observe half answers without a grant ───────────────────────────
    //
    // NSWorkspace.runningApplications is not TCC-gated, and the surface's whole
    // claim to being usable without Accessibility rests on that. Measured in
    // docs/desktop.md; pinned here so it cannot regress into a blank failure.
    let (appsText, appsError) = callText("apple_desktop_list_apps", [:], writes: false)
    check("list_apps answers with no Accessibility grant", !appsError)
    // Scoped to the brokered set with the gate off, so this list is legitimately
    // EMPTY on a machine where no Apple app happens to be open — which is every
    // clean CI runner. The assertion here used to be `contains("bundleId")`,
    // which passed on a developer's Mac with Mail running and failed the first
    // time this check ran on a runner. That tested the machine, not the surface.
    // What is invariant is the envelope and the shape of an entry: a listing
    // that stopped naming bundle ids still fails, an empty one does not.
    check(
      "list_apps answers with an apps list, empty or not",
      appsText.contains("\"apps\""))
    check(
      "every application list_apps names carries a bundle id",
      !appsText.contains("\"name\"") || appsText.contains("\"bundleId\""))
    check(
      "list_apps reports the grant state rather than assuming it",
      appsText.contains("granted"))

    let (diagText, diagError) = callText("apple_desktop_diagnostics", [:], writes: false)
    check("diagnostics answers", !diagError)
    check(
      "diagnostics reports writes as disabled when they are",
      diagText.contains("not registered"))
    check(
      "diagnostics names the duplicate-TCC-row cure rather than saying 'grant it again'",
      diagText.contains("tccutil reset Accessibility"))
    let (diagOn, _) = callText("apple_desktop_diagnostics", [:], writes: true)
    check("diagnostics reports writes as enabled when they are", diagOn.contains("enabled"))

    // ─── arguments are validated before anything is reached ─────────────────
    let (noBundle, noBundleError) = callText("apple_desktop_ui_tree", [:], writes: false)
    check(
      "ui_tree without bundleId is a readable refusal",
      noBundleError && noBundle.contains("bundleId"))
    let (noCriteria, noCriteriaError) = callText(
      "apple_desktop_find_elements", ["bundleId": "com.apple.finder"], writes: false)
    check(
      "find_elements with no criteria refuses rather than returning the whole tree",
      noCriteriaError && noCriteria.contains("at least one"))
    let (unknown, unknownError) = callText("apple_desktop_nope", [:], writes: true)
    check("an unknown tool is a readable refusal", unknownError && unknown.contains("unknown tool"))

    // ─── resources ──────────────────────────────────────────────────────────
    let resources =
      (ask("resources/list")?["result"] as? [String: Any])?["resources"]
      as? [[String: Any]] ?? []
    check(
      "every resource is cupertino://desktop/*",
      !resources.isEmpty
        && resources.allSatisfy {
          ($0["uri"] as? String)?.hasPrefix("cupertino://desktop/") == true
        })

    func guideText(writes: Bool, anyApp: Bool = false) -> String {
      let reply = ask(
        "resources/read", params: ["uri": "cupertino://desktop/guide"], writes: writes,
        anyApp: anyApp)
      let contents = (reply?["result"] as? [String: Any])?["contents"] as? [[String: Any]] ?? []
      return contents.first?["text"] as? String ?? ""
    }
    check(
      "the guide tells the model to address by identifier",
      guideText(writes: false).contains("AXIdentifier"))
    check(
      "the guide warns against the role filter that misses most controls",
      guideText(writes: false).contains("AXGenericElement"))
    check(
      "the guide says writes are off when they are",
      guideText(writes: false).contains("Writes are OFF"))
    check(
      "the guide says writes are on when they are",
      guideText(writes: true).contains("Writes are ON"))
    // Simulator.app is a brokered application since the `simulator` surface,
    // so the paragraph about it is true under every scope and must not be
    // gated — a caller on the default reach can address it.
    check(
      "the guide mentions the Simulator under both reaches, now that it is brokered",
      guideText(writes: false, anyApp: true).contains("iOS Simulator")
        && guideText(writes: false, anyApp: false).contains("iOS Simulator"))
    check(
      "the guide sends a caller to the simulator surface for iOS points",
      guideText(writes: false, anyApp: false).contains("`simulator` surface"))
    check(
      "the guide has no hole where a paragraph was",
      !guideText(writes: false, anyApp: false).contains("\n\n\n"))
    check(
      "the writes-on line names every driving verb, focus and activate included",
      guideText(writes: true).contains("focus, activate"))
    check(
      "the Simulator is in reach under the default scope",
      AccessibilityDriver.inScope("com.apple.iphonesimulator", scope: .brokered))
    check(
      "an unknown resource is a JSON-RPC error",
      ((ask("resources/read", params: ["uri": "cupertino://desktop/nope"])?["error"]
        as? [String: Any])?["code"] as? Int) == -32602)

    // ─── the scope gate bounds REACH, independently of writes ───────────────
    //
    // Accessibility does not scope to a target: the grant that reads a Maps
    // place card reads anything. So the bound comes from the closed table or
    // from nowhere, and these assertions are that bound.
    let scopedTools = toolNames(writes: false, anyApp: false)
    let wideTools = toolNames(writes: false, anyApp: true)
    check(
      "the scope gate does not change WHICH tools exist — only what they reach",
      scopedTools == wideTools)

    // Cupertino itself is a brokered app; a code editor is not.
    let (scoped, scopedError) = callText(
      "apple_desktop_list_windows", ["bundleId": "com.microsoft.VSCode"], writes: false,
      anyApp: false)
    check(
      "an unbrokered application is refused when the scope gate is off",
      scopedError && scoped.contains("scoped to those"))
    check(
      "the refusal names the switch rather than just saying no",
      scoped.contains("Reach any application"))

    let (brokered, _) = callText(
      "apple_desktop_list_windows", ["bundleId": "com.apple.Maps"], writes: false, anyApp: false)
    check(
      "a brokered application is NOT refused when the gate is off",
      !brokered.contains("scoped to those"))
    // The reach is read before the driver, which asks for the grant first: so
    // the refusals above and the reach checks below answer the same with or
    // without Accessibility, and never send anyone to System Settings for an
    // application no grant would admit.
    check(
      "an application out of reach is refused for the reach, not the grant",
      !scoped.contains("Accessibility is not granted"))
    // And the reach check is in front of the grant, not instead of it: an
    // application in reach is still refused for a missing grant.
    if AccessibilityDriver.isTrusted() {
      skip(
        "an application in reach still needs the grant",
        "this process holds Accessibility, so the grant refusal cannot be seen")
    } else {
      check(
        "an application in reach still needs the grant",
        brokered.contains("Accessibility is not granted"))
    }

    // A handle minted while the gate was on must not survive it being switched
    // off, or the gate is a suggestion rather than a bound.
    // `activate` is the one driving verb that does not resolve a handle, so its
    // refusal path is separate code and has to be exercised separately.
    check(
      "apple_desktop_activate is refused when called with writes off",
      callText("apple_desktop_activate", ["bundleId": "com.apple.Maps"], writes: false).0
        .contains("switched off"))
    check(
      "apple_desktop_focus is refused when called with writes off",
      callText("apple_desktop_focus", ["handle": "e1"], writes: false).0.contains("switched off"))

    // ─── keys resolve against the layout, not a US table ────────────────────
    //
    // The table shipped letter-free, so command-V could not be expressed. The
    // obvious repair is a US map where `a` is 0 — and it is destructive on any
    // layout that moves the letters. MEASURED on an AZERTY Mac: `a` resolves to
    // 12, which in the US table is `q`, so "select all before pasting" would
    // have sent COMMAND-Q and quit the app with an unsaved composer open.
    //
    // Asserted without naming a layout, because this must hold on all of them:
    // every letter resolves to something, and the position-keyed names keep
    // their fixed codes.
    let alphabet = "abcdefghijklmnopqrstuvwxyz".map(String.init)
    check(
      "every letter resolves to a key on this layout",
      alphabet.allSatisfy { AccessibilityDriver.keyCode(for: $0) != nil })
    check(
      "a key that is a position, not a character, keeps its fixed code",
      AccessibilityDriver.keyCode(for: "return") == 36
        && AccessibilityDriver.keyCode(for: "escape") == 53)
    check(
      "an unknown key name is still unknown",
      AccessibilityDriver.keyCode(for: "zzz") == nil)
    check(
      "the refusal lists the keys this layout actually offers",
      AccessibilityDriver.knownKeys().contains("v")
        && AccessibilityDriver.knownKeys().contains("return"))

    // `matched` answers for what was ASKED FOR, not for what was walked. It
    // reported the whole tree for a filtered search — `returned: 1,
    // matched: 136` — which reads as a truncated answer and is exactly the
    // confusion the field exists to prevent. Checked without a grant by driving
    // a refusal-free path: with Accessibility denied the call fails, so this
    // only asserts when it answered.
    //
    // Asserted unconditionally. The first version of this wrapped the whole
    // check in `if let`, so on a machine where Maps was not running it did not
    // fail — it VANISHED, and the suite went from 51 checks to 50 while still
    // printing "passed". A check that disappears when its subject is absent is
    // worse than no check, because the count is the only thing anyone reads.
    //
    // So the two cases are separated: when the call answered, `matched` must
    // equal `returned`; when it could not (no grant, Maps not running), that is
    // reported as a SKIP with a reason rather than folded into a pass.
    let (findText, _) = callText(
      "apple_desktop_find_elements", ["bundleId": "com.apple.Maps", "id": "AddButton"],
      writes: false)
    let findBody = findText.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    if let findBody, let returned = findBody["returned"] as? Int,
      let matched = findBody["matched"] as? Int
    {
      check(
        "find_elements reports matched for the FILTERED set, not the whole walk",
        matched == returned)
    } else {
      skip(
        "find_elements reports matched for the FILTERED set, not the whole walk",
        "Maps is not running, or Accessibility is not granted")
    }

    // Reads WHEN, never what, and needs no grant — so unlike every other read
    // here it must answer on a machine that has granted nothing.
    let (activityText, _) = callText("apple_desktop_user_activity", [:], writes: false)
    let activity = activityText.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
    check(
      "user activity answers with no Accessibility grant",
      (activity?["secondsSinceInput"] as? Double) != nil)
    check(
      "user activity is a duration, not a flag",
      (activity?["secondsSinceInput"] as? Double).map { $0 >= 0 } ?? false)

    // Announced only once the screen has actually changed. This runs BEFORE the
    // record below, because it asserts on an indicator nothing has lit yet.
    // app(forBundleId:) scans the running applications and never launches, so a
    // bundle id that is not running is a refusal, not a side effect.
    _ = callText(
      "apple_desktop_activate", ["bundleId": "com.example.absent"], writes: true, anyApp: true)
    check(
      "activating an application that is not running does not light the indicator",
      DriveActivity.current() != "com.example.absent")
    let (notRunningText, _) = callText(
      "apple_desktop_activate", ["bundleId": "com.example.absent"], writes: true, anyApp: true)
    check(
      "a verb refused for an application that is not running points at launch",
      notRunningText.contains("apple_desktop_launch starts it"))

    // ─── launch ─────────────────────────────────────────────────────────────
    //
    // Every call here is refused before LaunchServices is asked to open
    // anything, or names Finder, which is already running and so is left alone.
    // Nothing is started on the machine running the check.
    let (launchReach, launchReachError) = callText(
      "apple_desktop_launch", ["bundleId": "com.microsoft.VSCode"], writes: true)
    check(
      "launch outside the brokered set is refused by name and lights nothing",
      launchReachError && launchReach.contains("Reach any application")
        && DriveActivity.notice()?.target != "com.microsoft.VSCode")
    let (launchSelf, launchSelfError) = callText(
      "apple_desktop_launch", ["bundleId": "io.mgcrea.cupertino"], writes: true, anyApp: true)
    check(
      "launch refuses Cupertino itself, whatever the reach",
      launchSelfError && launchSelf.contains("Cupertino itself"))
    let (launchAbsent, launchAbsentError) = callText(
      "apple_desktop_launch", ["bundleId": "com.example.absent"], writes: true, anyApp: true)
    check(
      "launch of an application that is not installed is refused and lights nothing",
      launchAbsentError && launchAbsent.contains("is installed")
        && DriveActivity.notice()?.target != "com.example.absent")
    // By path: the Debug build an App Store app shares its bundle id with.
    let (pathAbsent, pathAbsentError) = callText(
      "apple_desktop_launch", ["path": "/nonexistent/Absent.app"], writes: true, anyApp: true)
    check(
      "launch by a path that holds nothing is refused",
      pathAbsentError && pathAbsent.contains("No application at"))
    let (pathFolder, pathFolderError) = callText(
      "apple_desktop_launch", ["path": "/tmp"], writes: true, anyApp: true)
    check(
      "launch by a path that is not an application is refused",
      pathFolderError && pathFolder.contains("not an application"))
    let (pathMismatch, pathMismatchError) = callText(
      "apple_desktop_launch",
      ["path": "/System/Applications/Calculator.app", "bundleId": "com.apple.TextEdit"],
      writes: true, anyApp: true)
    check(
      "launch by a path whose bundle is not the bundleId given is refused, starting nothing",
      pathMismatchError && pathMismatch.contains("not com.apple.TextEdit")
        && NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit")
          .allSatisfy { !$0.isActive }
    )
    let (pathSelf, pathSelfError) = callText(
      "apple_desktop_launch", ["path": Bundle.main.bundlePath], writes: true, anyApp: true)
    check(
      "launch by a path is held to the same reach as by bundleId",
      pathSelfError || json(pathSelf)?["launched"] as? Bool != true)
    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty {
      skip("launch by path names the copy already running", "Finder is not running here")
    } else {
      let (pathRunning, pathRunningError) = callText(
        "apple_desktop_launch", ["path": "/System/Library/CoreServices/Finder.app"],
        writes: true, anyApp: true)
      let note = json(pathRunning)?["note"] as? String ?? ""
      check(
        "launch by path, with a copy already running, starts no second one and says where it is",
        !pathRunningError && json(pathRunning)?["launched"] as? Bool == false
          && note.contains("already running") && note.contains("Finder.app"))
    }
    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty {
      skip("launch leaves a running application alone", "Finder is not running here")
    } else {
      let (launchRunning, launchRunningError) = callText(
        "apple_desktop_launch", ["bundleId": "com.apple.finder"], writes: true, anyApp: true)
      check(
        "launch leaves a running application alone and lights nothing",
        !launchRunningError && json(launchRunning)?["launched"] as? Bool == false
          && DriveActivity.notice()?.target != "com.apple.finder")
    }
    let (launchRun, _) = callText(
      "apple_desktop_run",
      ["steps": [["tool": "launch", "bundleId": "com.apple.Notes"], ["tool": "nope"]]],
      writes: true)
    check(
      "launch is a step a run can take",
      DesktopServer.runSteps.contains("launch") && launchRun.contains("Step 2")
        && launchRun.contains("Nothing was run"))

    // The quarantine flag, read the way a Mac writes it. MEASURED 2026-10-30:
    // approved applications keep the attribute, with 0x0040 set.
    check(
      "a quarantine flag nobody approved awaits a first open",
      AccessibilityDriver.quarantineAwaitsApproval("0181;6ab63ebd;;67DA8903"))
    check(
      "an approved quarantine flag does not",
      !AccessibilityDriver.quarantineAwaitsApproval("01c1;6ab63ebd;Safari;")
        && !AccessibilityDriver.quarantineAwaitsApproval("03c1;6ab63ebd;;"))
    check(
      "an unreadable quarantine value counts as awaiting approval",
      AccessibilityDriver.quarantineAwaitsApproval("")
        && AccessibilityDriver.quarantineAwaitsApproval("zz;"))
    let bundle = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-check-\(UUID().uuidString).app")
    try? FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    let unflagged = AccessibilityDriver.awaitsFirstOpen(bundle)
    let flag = Array("0181;6ab63ebd;;".utf8)
    let flagged =
      setxattr(bundle.path, "com.apple.quarantine", flag, flag.count, 0, 0) == 0
      && AccessibilityDriver.awaitsFirstOpen(bundle)
    try? FileManager.default.removeItem(at: bundle)
    check(
      "a bundle is read for its quarantine flag, and one without it is not held back",
      !unflagged && flagged)

    // Bringing an application forward for a click, hover, type or key needs the
    // grant: the read-back that decides whether it came is Accessibility. Without
    // one, the verb used to look the application up, open a session (a card, a
    // countdown) and activate it, then blame the application for "not coming to
    // the front". The grant is refused first, so nothing is admitted. Which half
    // asserts depends on the machine; an absent application keeps both from
    // posting or activating anything.
    var forwardFailure: AccessibilityDriver.Failure?
    do {
      _ = try AccessibilityDriver.activateAndWait(bundleId: "com.example.absent", scope: .any)
    } catch let failure as AccessibilityDriver.Failure {
      forwardFailure = failure
    } catch {}
    if AccessibilityDriver.isTrusted() {
      check(
        "with the grant, bringing forward an application that is not running says so",
        { if case .appNotRunning = forwardFailure { return true } else { return false } }())
    } else {
      check(
        "without the grant, bringing an application forward is refused for the grant first",
        { if case .notTrusted = forwardFailure { return true } else { return false } }())
    }

    // The same rule for the session verbs, which name their target now. Each of
    // these is refused BEFORE an event is built — a stale handle, a target that
    // is not running, a target outside the reach — and that is the only reason
    // they are safe to run here: a shell that holds Accessibility would
    // otherwise post them into whatever the person has in front.
    let (staleText, staleError) = callText(
      "apple_desktop_type", ["text": "", "handle": "e999999"], writes: true, anyApp: true)
    check(
      "type naming a stale handle is refused rather than typed into whatever is in front",
      staleError && staleText.contains("no longer exists"))

    // A handle whose application has quit. `expand` used to read its children
    // through the walk's silent read, get nothing, and answer an empty tree
    // that looked complete — no error, no `stoppedBy`. The application here is
    // /usr/bin/true, gone before the handle is minted, so expand reads from a
    // process that no longer exists and nothing on screen is touched.
    if AccessibilityDriver.isTrusted() {
      let gone = Process()
      gone.executableURL = URL(fileURLWithPath: "/usr/bin/true")
      try? gone.run()
      gone.waitUntilExit()
      let deadHandle = AccessibilityDriver.handles.put(
        AXUIElementCreateApplication(gone.processIdentifier), bundleId: "com.example.quit")
      let (expandText, expandError) = callText(
        "apple_desktop_expand", ["handle": deadHandle], writes: false, anyApp: true)
      check(
        "expand on a handle whose application has quit says it quit, not an empty tree",
        expandError && expandText.contains("quit (pid \(gone.processIdentifier))"))
    } else {
      skip(
        "expand on a handle whose application has quit says it quit, not an empty tree",
        "Accessibility is not granted, so expand refuses before it reads anything")
    }
    // A closed window in a live application answers `invalidUIElement`, which
    // expand now reads loudly. The failure names the handle: it used to name
    // the description, "Element 'Pressing 'e5'' no longer exists".
    let closed =
      AccessibilityDriver.failure(
        for: .invalidUIElement, doing: "Expanding 'e5'", handle: "e5")?.errorDescription ?? ""
    check(
      "an element that is gone is named by its handle, not by what was being done",
      closed.contains("Element 'e5' no longer exists") && !closed.contains("'Expanding"))
    let closedUnhandled =
      AccessibilityDriver.failure(
        for: .invalidUIElement, doing: "Pressing 'File > Close'")?.errorDescription ?? ""
    check(
      "and one reached by a menu path, with no handle, says what failed without a handle",
      closedUnhandled.contains("Pressing 'File > Close' failed")
        && !closedUnhandled.contains("Take a fresh ui_tree"))
    let (_, absentError) = callText(
      "apple_desktop_key", ["key": "return", "bundleId": "com.example.absent"], writes: true,
      anyApp: true)
    check(
      "key naming an application that is not running is refused and lights no indicator",
      absentError && DriveActivity.current() != "com.example.absent")
    // A bare key sent in place of a shortcut: "a" typed where select-all was
    // meant. Refused the way an unknown modifier name already is.
    let (modifiersText, modifiersError) = callText(
      "apple_desktop_key",
      ["key": "a", "modifiers": "command", "bundleId": "com.example.absent"], writes: true,
      anyApp: true)
    check(
      "key with modifiers that are not a list of names is refused, not sent bare",
      modifiersError && modifiersText.contains("'modifiers'"))
    let (reachText, reachError) = callText(
      "apple_desktop_click", ["x": 0.0, "y": 0.0, "bundleId": "com.microsoft.VSCode"],
      writes: true, anyApp: false)
    check(
      "click naming an application outside the reach is refused by the switch's name",
      reachError && reachText.contains("Reach any application"))

    // ─── the menu bar ───────────────────────────────────────────────────────
    //
    // Refusals only: each returns before a menu bar is read or an item pressed,
    // so nothing on the machine running the check is chosen.
    let (shortText, shortError) = callText(
      "apple_desktop_press_menu", ["bundleId": "com.apple.Maps", "path": ["View"]],
      writes: true)
    check(
      "press_menu with only a menu, no item, is refused before anything is read",
      shortError && shortText.contains("at least two titles"))
    let (blankText, blankError) = callText(
      "apple_desktop_menu", ["bundleId": "com.apple.Maps", "path": ["View", ""]], writes: false)
    check(
      "menu refuses an empty title rather than matching it against a separator",
      blankError && blankText.contains("none of them empty"))
    let (menuReach, menuReachError) = callText(
      "apple_desktop_menu", ["bundleId": "com.microsoft.VSCode", "path": ["View"]],
      writes: false, anyApp: false)
    check(
      "menu outside the reach is refused by the switch's name",
      menuReachError && menuReach.contains("Reach any application"))
    let (pressReach, pressReachError) = callText(
      "apple_desktop_press_menu",
      ["bundleId": "com.microsoft.VSCode", "path": ["View", "Explorer"]], writes: true,
      anyApp: false)
    check(
      "press_menu outside the reach is refused by the switch's name and lights no indicator",
      pressReachError && pressReach.contains("Reach any application")
        && DriveActivity.current() != "com.microsoft.VSCode")
    let (_, absentMenuError) = callText(
      "apple_desktop_press_menu", ["bundleId": "com.example.absent", "path": ["File", "Open"]],
      writes: true, anyApp: true)
    check(
      "press_menu naming an application that is not running lights no indicator",
      absentMenuError && DriveActivity.current() != "com.example.absent")

    // ─── run: validated whole, then stopped at the first failure ────────────
    //
    // Every refusal below returns before the first step runs. The two runs that
    // execute use only `wait`, a read of a handle nobody minted, and
    // `user_activity`, none of which reaches a driving path.
    func runText(_ steps: [[String: Any]]) -> (String, Bool) {
      callText("apple_desktop_run", ["steps": steps], writes: true)
    }
    let (unknownStep, unknownFailed) = runText([["tool": "wait", "ms": 1], ["tool": "launch"]])
    check(
      "run refuses a step it does not know, before running any",
      unknownFailed && unknownStep.contains("Step 2") && unknownStep.contains("Nothing was run"))
    let (tooMany, tooManyFailed) = runText(
      Array(repeating: ["tool": "wait", "ms": 0], count: DesktopServer.runStepCeiling + 1))
    check(
      "run refuses more steps than its ceiling",
      tooManyFailed && tooMany.contains("\(DesktopServer.runStepCeiling)"))
    let (longWait, longWaitFailed) = runText([
      ["tool": "wait", "ms": DesktopServer.runWaitCeilingMs + 1]
    ])
    check("run refuses a wait above its ceiling", longWaitFailed && longWait.contains("wait takes"))
    let (missingArg, missingFailed) = runText([
      ["tool": "wait", "ms": 0], ["tool": "wait", "ms": 0], ["tool": "type"],
    ])
    check(
      "run names the step and the argument it is missing",
      missingFailed && missingArg.contains("Step 3") && missingArg.contains("'text'"))
    let (nested, nestedFailed) = runText([["tool": "run"]])
    check("a run cannot contain a run", nestedFailed && nested.contains("cannot be a step"))
    let (released, releasedFailed) = runText([["tool": "release"]])
    check(
      "release is not a step, since releaseAfter says it",
      releasedFailed && released.contains("cannot be a step"))
    let (halfPoint, halfPointFailed) = runText([["tool": "hover", "x": 1]])
    check(
      "a hover step needs a handle or a whole point",
      halfPointFailed && halfPoint.contains("'handle', or both 'x' and 'y'"))
    let (stoppedText, stoppedFailed) = runText([
      ["tool": "wait", "ms": 1],
      ["tool": "get_attribute", "handle": "e999999", "attribute": "AXRole"],
      ["tool": "wait", "ms": 1],
    ])
    let stopped = json(stoppedText)
    check(
      "run stops at the first failing step and says which",
      stoppedFailed && stopped?["completed"] as? Int == 1
        && (stopped?["failed"] as? [String: Any])?["step"] as? Int == 2)
    check(
      "and reports the steps that did run before it",
      (stopped?["results"] as? [[String: Any]])?.count == 1)
    let (completeText, completeFailed) = runText([
      ["tool": "wait", "ms": 1], ["tool": "user_activity"],
    ])
    let complete = json(completeText)
    check(
      "a run whose steps all complete answers each one with its own result",
      !completeFailed && complete?["completed"] as? Int == 2
        && ((complete?["results"] as? [[String: Any]])?.last?["result"] as? [String: Any])?[
          "secondsSinceInput"] != nil
    )

    // ─── run: called off part way ───────────────────────────────────────────
    //
    // The flag `cancellable` installs for a client's call, installed here by
    // hand on this thread, which is the one a run executes on. Every run below
    // is stopped before it reaches a driving path; the one that resolves a
    // match does so through the seam, so nothing is read either.
    func withCancelFlag<T>(_ body: (DesktopServer.CancelFlag) -> T) -> T {
      let flag = DesktopServer.CancelFlag()
      Thread.current.threadDictionary[DesktopServer.cancelKey] = flag
      defer { Thread.current.threadDictionary.removeObject(forKey: DesktopServer.cancelKey) }
      return body(flag)
    }
    func directRun(
      _ steps: [[String: Any]], resolve: (([String: Any]) throws -> String)? = nil
    ) -> (String, Bool) {
      let reply = DesktopServer.run(
        ["steps": steps], id: 1, surface: surface, writesAllowed: true, scope: .any,
        resolve: resolve)
      let result = json(reply)?["result"] as? [String: Any]
      let text = (result?["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
      return (text, result?["isError"] as? Bool ?? false)
    }
    let (calledOffText, calledOffFailed) = withCancelFlag { flag in
      flag.raise()
      return runText([["tool": "user_activity"], ["tool": "user_activity"]])
    }
    let calledOff = json(calledOffText)
    check(
      "a run called off before its first step runs none of them",
      calledOffFailed && calledOff?["completed"] as? Int == 0
        && (calledOff?["failed"] as? [String: Any])?["step"] as? Int == 1
        && calledOffText.contains("Called off before step 1"))

    let sleepStarted = Date()
    let (sleptText, sleptFailed) = withCancelFlag { flag in
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { flag.raise() }
      return runText([
        ["tool": "wait", "ms": DesktopServer.runWaitCeilingMs], ["tool": "user_activity"],
      ])
    }
    let sleptFor = Date().timeIntervalSince(sleepStarted)
    let slept = json(sleptText)
    check(
      "a run called off during a wait stops there rather than sitting the wait out",
      sleptFailed && sleptFor < Double(DesktopServer.runWaitCeilingMs) / 2000
        && slept?["completed"] as? Int == 0
        && (slept?["failed"] as? [String: Any])?["tool"] as? String == "wait"
        && sleptText.contains("during step 1's wait"))
    check(
      "and an uncancelled wait of zero still completes",
      DesktopServer.sleepUnlessCancelled(0))

    let (resolvedOffText, resolvedOffFailed) = withCancelFlag { flag in
      directRun(
        [
          ["tool": "wait", "ms": 0],
          [
            "tool": "get_attribute", "match": ["name": "Send"], "bundleId": "com.example.absent",
            "attribute": "AXRole",
          ],
          ["tool": "user_activity"],
        ],
        resolve: { _ in
          // The wait for the element is where Esc lands in practice.
          flag.raise()
          return "e999999"
        })
    }
    let resolvedOff = json(resolvedOffText)
    check(
      "a run called off while its step looked for an element does not act on what it found",
      resolvedOffFailed && (resolvedOff?["results"] as? [[String: Any]])?.count == 1
        && resolvedOff?["completed"] as? Int == 1
        && (resolvedOff?["failed"] as? [String: Any])?["step"] as? Int == 2
        && resolvedOffText.contains("before it acted on it"))
    let (resolvedText, resolvedFailed) = directRun(
      [
        [
          "tool": "get_attribute", "match": ["name": "Send"], "bundleId": "com.example.absent",
          "attribute": "AXRole",
        ]
      ],
      resolve: { _ in "e999999" })
    check(
      "and one that is not called off goes on to act on it",
      resolvedFailed && !resolvedText.contains("Called off")
        && (json(resolvedText)?["failed"] as? [String: Any])?["step"] as? Int == 1)

    // ─── points no display has ──────────────────────────────────────────────
    //
    // Refused before the verb runs: a refusal further on makes the point a whole
    // number to print it, which traps, and the trap takes the whole app with it.
    let far: [String: Any] = ["x": 1e300, "y": 1.0]
    let near: [String: Any] = ["x": 10.0, "y": -20.0]
    let finder = ["bundleId": "com.apple.finder"]
    for (tool, args) in [
      ("click", far), ("hover", far), ("hover", ["from": far].merging(near) { $1 }),
      ("drag", ["from": far, "to": near]), ("drag", ["from": near, "to": far]),
      ("scroll", ["dy": 1.0].merging(far) { $1 }),
    ] as [(String, [String: Any])] {
      let problem = DesktopServer.argumentProblem(tool, args.merging(finder) { $1 })
      check(
        "a \(tool) at a point past any display is refused as an argument",
        problem?.contains("past any display") == true)
    }
    check(
      "a click on a display left of or above the main one is not",
      DesktopServer.argumentProblem("click", near.merging(finder) { $1 }) == nil)

    // ─── match in a step, and wait_for ──────────────────────────────────────
    //
    // Refusals before anything runs, and one run whose match looks in an
    // application nothing is running as: it stops at the step without reaching
    // a driving path, whether or not this process holds a grant.
    let (unmatchable, unmatchableFailed) = runText([
      ["tool": "press_menu", "match": ["id": "x"], "bundleId": "com.example.absent"]
    ])
    check(
      "match is refused on a step that takes no handle, before running any",
      unmatchableFailed && unmatchable.contains("cannot take 'match'")
        && unmatchable.contains("Nothing was run"))
    let (emptyMatch, emptyMatchFailed) = runText([
      ["tool": "press", "match": [String: Any](), "bundleId": "com.example.absent"]
    ])
    check(
      "an empty match is refused",
      emptyMatchFailed && emptyMatch.contains("at least one of id, role, name or value"))
    let (noApp, noAppFailed) = runText([["tool": "press", "match": ["name": "Send"]]])
    check(
      "a match names the application it looks in",
      noAppFailed && noApp.contains("needs 'bundleId'") && noApp.contains("Nothing was run"))
    let (longMatch, longMatchFailed) = runText([
      [
        "tool": "press", "match": ["name": "Send"], "bundleId": "com.example.absent",
        "waitMs": DesktopServer.matchWaitCeilingMs + 1,
      ]
    ])
    check(
      "a match's waitMs is bounded",
      longMatchFailed && longMatch.contains("'waitMs'") && longMatch.contains("Nothing was run"))
    let (lookedText, lookedFailed) = runText([
      ["tool": "wait", "ms": 0],
      ["tool": "press", "match": ["name": "Send"], "bundleId": "com.example.absent", "waitMs": 0],
    ])
    let looked = json(lookedText)
    check(
      "a match stands in for the handle, and a step whose match finds nothing stops the run there",
      lookedFailed && looked?["completed"] as? Int == 1
        && (looked?["failed"] as? [String: Any])?["step"] as? Int == 2)

    let (stepNothing, stepNothingFailed) = runText([
      ["tool": "wait", "ms": 0], ["tool": "wait_for", "bundleId": "com.example.absent"],
    ])
    check(
      "a wait_for step with nothing to match is refused before the run starts",
      stepNothingFailed && stepNothing.contains("Step 2 (wait_for)")
        && stepNothing.contains("Nothing was run"))
    let (waitNothing, waitNothingFailed) = callText(
      "apple_desktop_wait_for", ["bundleId": "com.example.absent"], writes: false)
    check(
      "wait_for needs something to match",
      waitNothingFailed && waitNothing.contains("at least one of id, role, name or value"))
    let (waitState, waitStateFailed) = callText(
      "apple_desktop_wait_for", ["bundleId": "com.example.absent", "id": "x", "state": "gone"],
      writes: false)
    check(
      "wait_for refuses a state it does not know",
      waitStateFailed && waitState.contains("\"present\" or \"absent\""))

    let matcher = AccessibilityDriver.Matcher(role: "AXStaticText", value: "Code Rewind")
    check(
      "a value matches by case-insensitive substring",
      matcher.accepts(
        .init(
          role: "AXStaticText", identifier: nil, name: nil, pressable: false,
          value: "Code rewind successful")))
    check(
      "and an element with no value read does not match one",
      !matcher.accepts(
        .init(role: "AXStaticText", identifier: nil, name: "Code rewind", pressable: false)))

    // A lone match is unique only on a whole read: one element from a walk cut
    // short by its node or time bound may be the first of two.
    typealias Pick = DesktopServer.MatchPick
    check(
      "a lone match on a whole read is the element",
      DesktopServer.pickMatch(count: 1, index: nil, stoppedBy: nil) == Pick.element(0))
    check(
      "a lone match on a read cut short by its node bound is refused",
      DesktopServer.pickMatch(count: 1, index: nil, stoppedBy: "nodes(4000)")
        == Pick.cutShort("nodes(4000)"))
    check(
      "and so is one on a read cut short by its time bound",
      DesktopServer.pickMatch(count: 1, index: nil, stoppedBy: "seconds(2.0)")
        == Pick.cutShort("seconds(2.0)"))
    check(
      "the depth cap is not a truncation, here as everywhere",
      DesktopServer.pickMatch(count: 1, index: nil, stoppedBy: "depth(40)") == Pick.element(0))
    check(
      "an explicit index still picks on a read cut short",
      DesktopServer.pickMatch(count: 1, index: 0, stoppedBy: "seconds(2.0)") == Pick.element(0))
    check(
      "several matches without an index are ambiguous, whole read or not",
      DesktopServer.pickMatch(count: 2, index: nil, stoppedBy: nil) == Pick.ambiguous
        && DesktopServer.pickMatch(count: 2, index: nil, stoppedBy: "nodes(4000)")
          == Pick.ambiguous
    )
    check(
      "an index past the matches is refused",
      DesktopServer.pickMatch(count: 2, index: 2, stoppedBy: nil) == Pick.pastEnd)

    // ─── a write that got no answer ─────────────────────────────────────────
    // A press whose action holds the main thread (a runModal alert) lands and
    // still times out, and a retry queues behind it and lands too: 2 presses
    // for 2 calls, measured 2026-11-01.
    let timedOutWrite =
      AccessibilityDriver.failure(
        for: .cannotComplete, doing: "Pressing 'e1'", wrote: true)?.errorDescription ?? ""
    check(
      "a write that timed out says it may have happened, not retry",
      timedOutWrite.contains("may already have happened") && !timedOutWrite.contains("; retry"))
    let timedOutRead =
      AccessibilityDriver.failure(
        for: .cannotComplete, doing: "Reading Mail windows")?.errorDescription ?? ""
    check("and a read that timed out still says retry", timedOutRead.contains("; retry"))

    // ─── an application that quit ───────────────────────────────────────────
    let reaped = Process()
    reaped.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try? reaped.run()
    reaped.waitUntilExit()
    let quit = AccessibilityDriver.quitFailure(
      pid: reaped.processIdentifier, bundleId: "com.example.Gone")
    check(
      "a process that is gone is named as quit, not busy",
      quit?.errorDescription?.contains("quit (pid \(reaped.processIdentifier))") == true)
    check(
      "and a running one is not",
      AccessibilityDriver.quitFailure(
        pid: ProcessInfo.processInfo.processIdentifier, bundleId: "com.example.Here") == nil)

    let reports = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-check-reports-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: reports) }
    let now = Date()
    for (name, age) in [
      ("Drakar-2026-10-30-135904.ips", 60.0), ("Drakar-2026-10-30-140100.ips", 30.0),
      ("Drakar-Helper-2026-10-30-140200.ips", 5.0), ("Drakar-2026-10-29-090000.ips", 86_400.0),
      ("Drakar-2026-10-30-140300.diag", 1.0),
    ] {
      let url = reports.appendingPathComponent(name)
      FileManager.default.createFile(atPath: url.path, contents: Data())
      try? FileManager.default.setAttributes(
        [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
    }
    check(
      "the crash report named is the newest of that executable's own, not a helper's",
      AccessibilityDriver.recentCrashReport(executable: "Drakar", in: reports, now: now)?
        .hasSuffix("Drakar-2026-10-30-140100.ips") == true)
    check(
      "and one older than ten minutes is not named",
      AccessibilityDriver.recentCrashReport(
        executable: "Drakar", in: reports, now: now.addingTimeInterval(3600)) == nil)

    let runSchema =
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .first { $0["name"] as? String == "apple_desktop_run" }
      .flatMap { $0["inputSchema"] as? [String: Any] }
    let stepTools =
      (((runSchema?["properties"] as? [String: Any])?["steps"] as? [String: Any])?["items"]
      as? [String: Any]).flatMap { ($0["properties"] as? [String: Any])?["tool"] as? [String: Any] }
    check(
      "run's schema lists exactly the steps it accepts",
      (runSchema?["required"] as? [String]) == ["steps"]
        && (stepTools?["enum"] as? [String]) == DesktopServer.runSteps)

    // ─── the driving session ────────────────────────────────────────────────
    //
    // Opened and ended by hand, against bundle ids nothing is running as.
    // Nothing is posted: `admit` is the gate a verb passes BEFORE acting, and
    // handing back happens only when a driven application is the one in front,
    // which a made-up id never is. The main thread never waits on a card, which
    // is what lets most of this run here; the waiting half runs on a thread of
    // its own, the way the app always calls it.
    let quiet = DrivingPolicy.Settings(before: .none, countdown: 3, idleRelease: 45)
    let driven = "com.example.driven"

    let (idleRelease, idleReleaseFailed) = callText("apple_desktop_release", [:], writes: true)
    check(
      "release with nothing driven is an answer, not an error",
      !idleReleaseFailed && json(idleRelease)?["released"] is NSNull)

    // Read back from IOKit, as `pmset -g assertions` reads it, rather than from the
    // token `DrivingSession` holds: the claim is about the Mac, not the variable.
    func keepsDisplayAwake() -> Bool {
      var byProcess: Unmanaged<CFDictionary>?
      guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
        let all = byProcess?.takeRetainedValue() as NSDictionary?,
        let mine = all[NSNumber(value: getpid())] as? [[String: Any]]
      else { return false }
      return mine.contains {
        $0[kIOPMAssertionTypeKey] as? String == kIOPMAssertPreventUserIdleDisplaySleep
          && $0[kIOPMAssertionNameKey] as? String == DrivingSession.awakeReason
      }
    }
    check("with no session the display may sleep", !keepsDisplayAwake())

    try? DrivingSession.admit(driven, settings: quiet)
    check("the first admitted verb opens a session", DrivingSession.target() == driven)
    check("an open session keeps the display awake", keepsDisplayAwake())
    check("an open session is what is being driven", DriveActivity.current() == driven)
    check(
      "diagnostics reports the session rather than a bare id",
      ((json(callText("apple_desktop_diagnostics", [:], writes: false).0)?["driving"])
        as? [String: Any])?["target"] as? String == driven)
    try? DrivingSession.admit(
      "com.example.second",
      settings: DrivingPolicy.Settings(before: .ask, countdown: 3, idleRelease: 45),
      secondsSinceInput: 0)
    check(
      "another application in the same session renames it rather than asking again",
      DrivingSession.target() == "com.example.second")
    let (endedText, endedFailed) = callText("apple_desktop_release", [:], writes: true)
    let ended = json(endedText)
    check(
      "release ends the session and says what it was driving",
      !endedFailed && ended?["released"] as? String == "com.example.second")
    check(
      "nothing is handed back when no driven application is in front",
      ended?["restored"] is NSNull)
    check(
      "after release nothing is being driven",
      DrivingSession.target() == nil && DriveActivity.current() == nil)
    check("and the display may sleep again", !keepsDisplayAwake())

    try? DrivingSession.admit(driven, settings: quiet)
    let opened = Date()
    check(
      "a session with a recent call survives the sweep",
      DrivingSession.sweep(now: opened.addingTimeInterval(10), settings: quiet) == nil
        && DrivingSession.target() == driven)
    check(
      "a session with no call for the idle limit ends on its own",
      DrivingSession.sweep(now: opened.addingTimeInterval(quiet.idleRelease + 1), settings: quiet)?
        .reason == .idle && DrivingSession.target() == nil)
    check("a session ended by idle release lets the display sleep", !keepsDisplayAwake())

    // A call can outlast the idle limit by itself: a wait, a long `type`. The
    // wait here is short and the sweep is asked about a moment past the limit.
    try? DrivingSession.admit(driven, settings: quiet)
    let waited = DispatchSemaphore(value: 0)
    Thread {
      _ = callText("apple_desktop_run", ["steps": [["tool": "wait", "ms": 1_000]]], writes: true)
      waited.signal()
    }.start()
    Thread.sleep(forTimeInterval: 0.3)
    func pastTheLimit() -> DrivingSession.Reason? {
      DrivingSession.sweep(
        now: Date().addingTimeInterval(quiet.idleRelease + 1), settings: quiet)?.reason
    }
    check(
      "a session is not idle while a call is still running",
      pastTheLimit() == nil && DrivingSession.target() == driven)
    check(
      "and is once that call has ended and none has followed",
      waited.wait(timeout: .now() + 5) == .success && pastTheLimit() == .idle)

    let client = UUID()
    Thread.current.threadDictionary[DrivingSession.connectionKey] = client
    try? DrivingSession.admit(driven, settings: quiet)
    Thread.current.threadDictionary.removeObject(forKey: DrivingSession.connectionKey)
    DrivingSession.connectionClosed(UUID())
    check(
      "a connection that never drove cannot end a session",
      DrivingSession.sweep(
        now: Date().addingTimeInterval(DrivingSession.disconnectGrace + 1), settings: quiet) == nil)
    let closedAt = Date()
    DrivingSession.connectionClosed(client, now: closedAt)
    check(
      "a session outlives its client for the grace",
      DrivingSession.sweep(
        now: closedAt.addingTimeInterval(DrivingSession.disconnectGrace - 1), settings: quiet)
        == nil && DrivingSession.target() == driven)
    check(
      "and ends once the grace is over",
      DrivingSession.sweep(
        now: closedAt.addingTimeInterval(DrivingSession.disconnectGrace + 1), settings: quiet)?
        .reason == .disconnected && DrivingSession.target() == nil)

    let before = UUID()
    let after = UUID()
    Thread.current.threadDictionary[DrivingSession.connectionKey] = before
    try? DrivingSession.admit(driven, settings: quiet)
    DrivingSession.connectionClosed(before)
    Thread.current.threadDictionary[DrivingSession.connectionKey] = after
    try? DrivingSession.admit(driven, settings: quiet)
    Thread.current.threadDictionary.removeObject(forKey: DrivingSession.connectionKey)
    check(
      "a verb from a reconnected client inside the grace keeps the session",
      DrivingSession.sweep(
        now: Date().addingTimeInterval(DrivingSession.disconnectGrace + 1), settings: quiet) == nil
        && DrivingSession.target() == driven)
    DrivingSession.release(.agent)

    // Mail's lane ends its own session after a draft, and only its own.
    try? DrivingSession.admit(driven, settings: quiet)
    check(
      "a release for one application leaves a session that drove another",
      DrivingSession.release(.agent, handBack: false, drivenOnly: "com.example.other") == nil
        && DrivingSession.target() == driven)
    check(
      "and ends one that drove only it, handing nothing back",
      DrivingSession.release(.agent, handBack: false, drivenOnly: driven)?.restored == nil
        && DrivingSession.target() == nil)

    // Stop, from the card's cross or the menu bar. It leaves a cooldown like a
    // cancel does, so it is dated 29 s back: the cooldown is live for about a
    // second, long enough to be refused by it, and gone before the half below.
    func refusal(_ body: () throws -> Void) -> String {
      do {
        try body()
        return ""
      } catch {
        return error.localizedDescription
      }
    }
    check(
      "Stop with nothing being driven leaves no cooldown behind",
      DrivingSession.release(.person) == nil
        && refusal { try DrivingSession.admit(driven, settings: quiet) }.isEmpty
        && DrivingSession.target() == driven)
    check(
      "a verb part way through carries on while the session is open",
      refusal { try DrivingSession.checkStillDriving(driven) }.isEmpty)
    check(
      "Stop ends the session as the person's doing",
      DrivingSession.release(
        .person, now: Date().addingTimeInterval(-(DrivingPolicy.declineCooldown - 1)))?.reason
        == .person && DrivingSession.target() == nil)
    check(
      "a verb part way through is cut short once the person stopped it",
      refusal { try DrivingSession.checkStillDriving(driven) }.contains("part of the way through"))
    let stoppedMessage = refusal { try DrivingSession.admit(driven, settings: quiet) }
    check(
      "the next verb is refused saying the person stopped it, not that it never started",
      stoppedMessage.contains("stopped Cupertino driving")
        && !stoppedMessage.contains("turned Cupertino away") && DrivingSession.target() == nil)
    Thread.sleep(forTimeInterval: 1.5)
    check(
      "and once the cooldown is over, a session can open again",
      refusal { try DrivingSession.admit(driven, settings: quiet) }.isEmpty
        && DrivingSession.target() == driven)
    DrivingSession.release(.agent)

    // The half that waits. Last, because a cancel leaves a cooldown behind that
    // refuses every admission for the rest of this process.
    func admitOffMain(_ settings: DrivingPolicy.Settings, background: Bool = false)
      -> (DispatchSemaphore, () -> String)
    {
      let done = DispatchSemaphore(value: 0)
      let box = ResultBox<String>()
      Thread {
        do {
          try DrivingSession.admit(
            driven, background: background, settings: settings, secondsSinceInput: 0)
          box.result = .success("")
        } catch {
          box.result = .success(error.localizedDescription)
        }
        done.signal()
      }.start()
      return (done, { (try? box.result?.get()) ?? "" })
    }

    let (ranOut, _) = admitOffMain(
      DrivingPolicy.Settings(before: .countdown, countdown: 0.2, idleRelease: 45))
    check(
      "a countdown nobody cancels lets the verb through",
      ranOut.wait(timeout: .now() + 5) == .success && DrivingSession.target() == driven)
    DrivingSession.release(.agent)

    let (allowed, _) = admitOffMain(
      DrivingPolicy.Settings(before: .ask, countdown: 3, idleRelease: 45))
    Thread.sleep(forTimeInterval: 0.3)
    check("a question holds the verb back until it is answered", DrivingSession.target() == nil)
    DrivingSession.respond(.go)
    check(
      "Allow lets it through",
      allowed.wait(timeout: .now() + 5) == .success && DrivingSession.target() == driven)
    DrivingSession.release(.agent)

    // A verb that cannot take the focus opens a quiet session: the card, no
    // question. The first verb that does take the front is still asked, or a
    // background type that fell back to the front would skip the countdown.
    let asked = DrivingPolicy.Settings(before: .ask, countdown: 3, idleRelease: 45)
    let (quietly, _) = admitOffMain(asked, background: true)
    check(
      "a background verb opens the session without asking, while somebody types",
      quietly.wait(timeout: .now() + 2) == .success && DrivingSession.target() == driven)
    let (alsoQuiet, _) = admitOffMain(asked, background: true)
    check(
      "and the next background verb goes straight in",
      alsoQuiet.wait(timeout: .now() + 2) == .success)
    let (inFront, _) = admitOffMain(asked)
    check(
      "a verb that takes the front, in a quiet session, is still asked",
      inFront.wait(timeout: .now() + 0.4) == .timedOut)
    DrivingSession.respond(.go)
    check(
      "and goes through once allowed",
      inFront.wait(timeout: .now() + 5) == .success && DrivingSession.target() == driven)
    // The person can move between the quiet session opening and its first
    // front verb, and the app to hand back to is the one in front THEN.
    let quietOpen = DrivingSession.Open(
      target: driven, driven: [driven], since: Date(), lastCall: Date(),
      handsBackTo: "com.apple.Safari", connections: [], orphanedAt: nil, quiet: true)
    let upgraded = quietOpen.admitting(
      driven, connection: nil, front: "com.microsoft.VSCode", at: Date(), background: false)
    check(
      "a quiet session taking the front hands back to the app in front now",
      upgraded.handsBackTo == "com.microsoft.VSCode" && !upgraded.quiet)
    let stillQuiet = quietOpen.admitting(
      driven, connection: nil, front: "com.microsoft.VSCode", at: Date(), background: true)
    check(
      "a background verb leaves the hand-back as it was",
      stillQuiet.handsBackTo == "com.apple.Safari" && stillQuiet.quiet)
    // Two copies of the app in front share its bundle id: the hand-back keeps
    // which process it was.
    check(
      "and the hand-back keeps the copy that was in front",
      quietOpen.admitting(
        driven, connection: nil, front: "com.microsoft.VSCode", frontPid: 4242, at: Date(),
        background: false
      ).handsBackToPid == 4242)
    let (thenFront, _) = admitOffMain(asked)
    check(
      "after which the session is a full one and asks nothing more",
      thenFront.wait(timeout: .now() + 2) == .success)
    DrivingSession.release(.agent)

    // Which card the session shows, from the lane each call took. A pid
    // nothing runs as, and a front read handed in, so nothing here depends on
    // what is on this Mac's screen. Admitted on the main thread with the
    // person typing (`asked`, input 0 s ago): a call that may take the front
    // would be asked, and would never come back here.
    let behindCopy: pid_t = 999_999
    let theirCopy: pid_t = 999_998
    func channelCall() {
      try? DrivingSession.admit(
        driven, pid: behindCopy, background: true, leavesInputAlone: true, settings: asked,
        secondsSinceInput: 0)
      DriveActivity.record(driven, leavesInputAlone: true)
    }
    channelCall()
    check(
      "a channel call behind the person's app opens a session that says keep working",
      DrivingSession.target() == driven && DrivingSession.tier() == .keepWorking)
    check(
      "diagnostics says which card is up",
      DrivingSession.diagnostics()?["notice"] as? String == "keepWorking")
    channelCall()
    DrivingSession.sweep(settings: quiet, frontmost: { theirCopy })
    check(
      "another one, and their own copy in front, leave it blue",
      DrivingSession.tier() == .keepWorking)
    // `announceSessionInput`'s pair: admitted on the session lane, then recorded.
    // The session is quiet, so the call is put to the decision; `quiet` settings
    // open it at once.
    try? DrivingSession.admit(driven, settings: quiet, secondsSinceInput: 0)
    DriveActivity.record(driven)
    check("a session-lane call after it turns it hands off", DrivingSession.tier() == .handsOff)
    channelCall()
    check("and a channel call after that does not turn it back", DrivingSession.tier() == .handsOff)
    check(
      "the release says which card it ended on",
      DrivingSession.release(.agent)?.tier == .handsOff)
    // The incident's last step: a release in a blue session takes the card
    // down like any other. What the main actor then draws is the app's to show.
    channelCall()
    let blueRelease = DrivingSession.release(.agent)
    check(
      "a blue session's release ends it and leaves nothing lit",
      blueRelease?.tier == .keepWorking && DrivingSession.target() == nil
        && DriveActivity.current() == nil && DriveActivity.notice() == nil)
    // A lane that lights the orange card without passing admission (Mail's
    // compose path) cannot be shown under a blue card.
    channelCall()
    DriveActivity.record("com.apple.mail")
    check(
      "a driving notice recorded from elsewhere turns an open blue session orange",
      DrivingSession.tier() == .handsOff)
    DrivingSession.release(.agent)
    // Between calls: the driven copy coming in front.
    channelCall()
    DrivingSession.sweep(settings: quiet, frontmost: { behindCopy })
    check("the driven copy coming in front turns it hands off", DrivingSession.tier() == .handsOff)
    DrivingSession.sweep(settings: quiet, frontmost: { theirCopy })
    check("and going behind again does not turn it back", DrivingSession.tier() == .handsOff)
    DrivingSession.release(.agent)
    // Into the app in front, the same lane contends, and is put to the decision.
    try? DrivingSession.admit(
      driven, pid: behindCopy, background: false, leavesInputAlone: true, settings: quiet,
      secondsSinceInput: 0)
    check(
      "a call that may take the front is never shown as keep working",
      DrivingSession.tier() == .handsOff)
    DrivingSession.release(.agent)
    // An app with no channel: the verb takes the session lane. Every such verb
    // reaches `record` without passing `leavesInputAlone`, so no fallback can
    // leave the card blue.
    check("with nothing open there is no tier", DrivingSession.tier() == nil)

    // Run inside a quiet session: a no to the front verb is a no to the agent,
    // so the quiet session it was asked in closes, and background verbs stop.
    let (opensQuiet, _) = admitOffMain(asked, background: true)
    _ = opensQuiet.wait(timeout: .now() + 2)
    let (cancelled, cancelMessage) = admitOffMain(
      DrivingPolicy.Settings(before: .countdown, countdown: 10, idleRelease: 45))
    Thread.sleep(forTimeInterval: 0.3)
    check(
      "a countdown holds the verb back while it runs",
      cancelled.wait(timeout: .now()) == .timedOut)
    DrivingSession.respond(.stop)
    check(
      "Cancel refuses the verb, saying the person cancelled, and ends the quiet session it was in",
      cancelled.wait(timeout: .now() + 5) == .success && cancelMessage().contains("cancelled")
        && DrivingSession.target() == nil)
    let (afterNo, afterNoMessage) = admitOffMain(asked, background: true)
    check(
      "a background verb after the no is refused too",
      afterNo.wait(timeout: .now() + 2) == .success
        && afterNoMessage().contains("turned Cupertino away") && DrivingSession.target() == nil)
    var retryMessage = ""
    do {
      try DrivingSession.admit(driven, settings: quiet)
    } catch {
      retryMessage = error.localizedDescription
    }
    check(
      "a retry straight after is refused without asking again, whatever the setting",
      retryMessage.contains("turned Cupertino away") && DrivingSession.target() == nil)

    // Outside a session the indicator is still a deadline, which is all a
    // borrowed driver's record ever gets, and it has to lapse on its own.
    DriveActivity.record("com.apple.Maps")
    check("driving is reported while it is happening", DriveActivity.current() == "com.apple.Maps")
    check(
      "diagnostics says what is being driven",
      callText("apple_desktop_diagnostics", [:], writes: false).0.contains("com.apple.Maps"))

    // A session thread serves one caller at a time, so an unbounded budget is
    // not a bigger answer — it is an hour in which this surface answers nothing
    // else. The guide already says to reach further with expand.
    check(
      "a walk bound above the ceiling is clamped, not honoured",
      DesktopServer.bounds(["maxNodes": 1_000_000]).nodes == DesktopServer.maxNodesCeiling
        && DesktopServer.bounds(["budgetSeconds": 3600.0]).seconds
          == DesktopServer.maxSecondsCeiling
    )
    check(
      "a walk bound below the floor is still raised to it",
      DesktopServer.bounds(["maxNodes": 0]).nodes == 1
        && DesktopServer.bounds(["budgetSeconds": 0.0]).seconds == 0.1)

    // Mail closed down to the menu bar has no windows, and list_windows used to
    // refuse rather than say so. The Mail lane read that refusal as a missing
    // Accessibility grant and sent people to System Settings with the grant
    // already on. A listing answers an empty list; only the real refusals stay
    // refusals.
    let none = try? DesktopServer.windowListing {
      throw AccessibilityDriver.Failure.noWindows("Mail")
    }
    check("an app with no windows lists none rather than refusing", none?.isEmpty == true)
    var untrusted = false
    do {
      _ = try DesktopServer.windowListing { throw AccessibilityDriver.Failure.notTrusted }
    } catch AccessibilityDriver.Failure.notTrusted {
      untrusted = true
    } catch {}
    check("a missing Accessibility grant is still a refusal", untrusted)

    // find_elements has always honoured `window`; for a while it did not say so,
    // which is how a caller learns an argument exists by having it ignored.
    let findSchema =
      ((ask("tools/list", writes: false)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .first { $0["name"] as? String == "apple_desktop_find_elements" }
      .flatMap { $0["inputSchema"] as? [String: Any] }
      .flatMap { $0["properties"] as? [String: Any] }
    check(
      "find_elements declares every argument it reads",
      Set(
        [
          "bundleId", "id", "role", "name", "pressableOnly", "window", "maxDepth", "maxNodes",
          "budgetSeconds",
        ]
      ).isSubset(of: Set((findSchema ?? [:]).keys)))

    // hover is the one driving verb that takes EITHER a handle or a point, so
    // the schema has to offer both and its refusal has to name both. A verb that
    // required a handle it never says it accepts is how the click/press split
    // became confusing.
    let hoverSchema =
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .first { $0["name"] as? String == "apple_desktop_hover" }
      .flatMap { $0["inputSchema"] as? [String: Any] }
      .flatMap { $0["properties"] as? [String: Any] }
    check(
      "hover declares every argument it reads",
      Set(["handle", "x", "y", "bundleId", "durationMs", "settleMs"])
        .isSubset(of: Set((hoverSchema ?? [:]).keys)))
    check(
      "hover requires no argument up front, since either form will do",
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
        as? [[String: Any]] ?? [])
        .first { $0["name"] as? String == "apple_desktop_hover" }
        .flatMap { $0["inputSchema"] as? [String: Any] }
        .flatMap { $0["required"] as? [String] } == nil)

    // click, type and key used to take no target at all, which is how a click
    // meant for the application an agent had just opened landed in whatever the
    // person had switched to. The target stays optional — leaving it out is the
    // old behaviour, unchanged — so `required` must not grow.
    let sessionSchemas =
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .reduce(into: [String: [String: Any]]()) { out, tool in
        if let name = tool["name"] as? String, let schema = tool["inputSchema"] as? [String: Any] {
          out[name] = schema
        }
      }
    for (name, declared, required) in [
      ("apple_desktop_click", ["x", "y", "bundleId"], ["x", "y"]),
      ("apple_desktop_type", ["text", "handle", "bundleId"], ["text"]),
      ("apple_desktop_key", ["key", "modifiers", "handle", "bundleId"], ["key"]),
    ] {
      let schema = sessionSchemas[name]
      check(
        "\(name) declares the application it is meant for",
        Set(declared).isSubset(
          of: Set(((schema?["properties"] as? [String: Any]) ?? [:]).keys)))
      check(
        "\(name) requires no more than it did, so naming the application stays optional",
        (schema?["required"] as? [String]) == required)
    }
    // Reached with writes ON and no grant, so it returns before any event is
    // built: this asserts the argument check, not the posting path.
    let (hoverText, hoverError) = callText("apple_desktop_hover", [:], writes: true)
    check(
      "hover with neither a handle nor a point is refused, naming both",
      hoverError && hoverText.contains("handle") && hoverText.contains("'x'"))
    // Each of these is refused before the application is named, let alone
    // brought forward, which is what makes them safe on a machine that HAS a
    // grant — a developer's, where this check is usually run.
    let (buttonText, buttonError) = callText(
      "apple_desktop_click", ["x": 1, "y": 1, "button": "middle"], writes: true)
    check(
      "a click with an unknown button is refused rather than sent as a left click",
      buttonError && buttonText.contains("\"right\""))
    let (dragText, dragError) = callText(
      "apple_desktop_drag", ["from": ["x": 1, "y": 1], "to": [String: Any]()], writes: true)
    check(
      "a drag with an end that is neither a handle nor a point is refused, naming both forms",
      dragError && dragText.contains("'from' and 'to'") && dragText.contains("handle"))
    let (menuText, menuError) = callText(
      "apple_desktop_show_menu", ["handle": "e999999"], writes: true)
    check(
      "show_menu on a handle nobody minted is refused",
      menuError && !menuText.isEmpty)
    let (dragStep, dragStepFailed) = runText([
      ["tool": "wait", "ms": 0], ["tool": "drag", "from": ["handle": "e1"], "to": ["x": 1]],
    ])
    check(
      "a drag step needs both ends whole, and nothing runs when it does not",
      dragStepFailed && dragStep.contains("Step 2") && dragStep.contains("Nothing was run"))
    check(
      "show_menu and drag are steps a run can take",
      DesktopServer.runSteps.contains("show_menu") && DesktopServer.runSteps.contains("drag"))
    let (selectText, selectError) = callText(
      "apple_desktop_select", ["handle": "e999999"], writes: true)
    check(
      "select on a handle nobody minted is refused",
      selectError && !selectText.isEmpty)
    let (selectBare, selectBareError) = callText("apple_desktop_select", [:], writes: true)
    check(
      "select without a handle is refused, naming the argument",
      selectBareError && selectBare.contains("'handle'"))
    check("select is a step a run can take", DesktopServer.runSteps.contains("select"))

    // A step's arguments are checked by the code its tool checks them with,
    // not just for presence. Each of these passed the old presence test, ran
    // step 1 and failed at step 2. Every one is refused before anything is
    // read or pressed, so a Maps that happens to be running is not touched.
    for (label, bad) in [
      (
        "a menu with no item",
        ["tool": "press_menu", "bundleId": "com.apple.Maps", "path": ["View"]]
      ),
      ("a value that is not a string", ["tool": "set_value", "handle": "e999999", "value": 5]),
      ("a search with no criteria", ["tool": "find_elements", "bundleId": "com.apple.Maps"]),
      ("a frame with no component", ["tool": "set_window_frame", "handle": "e999999"]),
      ("a key no layout names", ["tool": "key", "key": "zzz", "bundleId": "com.example.absent"]),
    ] as [(String, [String: Any])] {
      let (text, failed) = runText([["tool": "wait", "ms": 1], bad])
      check(
        "a run with \(label) in step 2 is refused before step 1 runs",
        failed && text.contains("Step 2") && text.contains("Nothing was run")
          && json(text)?["completed"] == nil)
    }
    // And the tool itself refuses an unknown key before it brings anything
    // forward: the application named here is not running, and the refusal is
    // about the key, not about that.
    let (unknownKey, unknownKeyFailed) = callText(
      "apple_desktop_key", ["key": "zzz", "bundleId": "com.example.absent"], writes: true,
      anyApp: true)
    check(
      "key with a key no layout names is refused for the key, before the app is looked up",
      unknownKeyFailed && unknownKey.contains("Unknown key 'zzz'")
        && !unknownKey.contains("not running"))

    // What the tree says about menus, without opening one.
    let menuElement = AccessibilityDriver.Element(
      reference: .init { "e1" }, role: "AXTextField", subrole: nil, identifier: nil, name: nil,
      value: nil,
      rect: nil, point: nil, pressable: false, depth: 0, showsMenu: true)
    check("an element offering AXShowMenu says so", menuElement.json["showsMenu"] as? Bool == true)
    let plainElement = AccessibilityDriver.Element(
      reference: .init { "e2" }, role: "AXButton", subrole: nil, identifier: nil, name: nil,
      value: nil,
      rect: nil, point: nil, pressable: true, depth: 0)
    check("and one that does not carries no key for it", plainElement.json["showsMenu"] == nil)
    let rowElement = AccessibilityDriver.Element(
      reference: .init { "e3" }, role: "AXRow", subrole: "AXOutlineRow", identifier: nil, name: nil,
      value: nil, rect: nil, point: nil, pressable: false, depth: 0, selectable: true)
    check("a row select can choose says so", rowElement.json["selectable"] as? Bool == true)
    check(
      "and an element that is not one carries no key for it",
      plainElement.json["selectable"] == nil)
    var withMenu = AccessibilityDriver.Tree(
      elements: [], visited: 0, seconds: 0, stoppedBy: nil, recovered: 0)
    check(
      "a tree with no menu open says nothing about menus",
      DesktopServer.treeBody(withMenu)["openMenus"] == nil)
    withMenu.menus = 1
    check(
      "a tree read while a menu is open says so, and how to close it",
      DesktopServer.treeBody(withMenu)["openMenus"] as? Int == 1
        && (DesktopServer.treeBody(withMenu)["menuNote"] as? String)?.contains("escape") == true)

    // The byte cap holds for the text that is SENT. Each element used to be
    // measured on its own, at the top level, and then emitted two levels deep
    // inside `"elements": [ ]`, where every line carries four more spaces: a
    // 40,000 cap emitted 52,130 bytes. Synthetic elements, so nothing is walked.
    var issued = 0
    let many = (0..<2000).map { i -> AccessibilityDriver.Element in
      let x = Double(100 + (i * 37) % 1400) + 0.5
      let y = Double(80 + (i * 53) % 800) + 0.25
      return AccessibilityDriver.Element(
        reference: .init {
          issued += 1
          return "e\(10000 + i)"
        }, role: i % 3 == 0 ? "AXButton" : "AXStaticText",
        subrole: i % 5 == 0 ? "AXCloseButton" : nil,
        identifier: i % 2 == 0 ? "toolbar.item.\(i)" : nil, name: "Message from Somebody \(i)",
        value: i % 4 == 0 ? "Value \(i)" : nil, rect: [x, y, 120.5, 22],
        point: [x + 60.25, y + 11], pressable: i % 3 == 0, depth: 3 + i % 6)
    }
    check("building a large tree spends no handles", issued == 0)
    let capped = DesktopServer.treeBody(
      AccessibilityDriver.Tree(
        elements: many, visited: many.count, seconds: 0.5, stoppedBy: nil, recovered: 0),
      extra: ["screen": ["note": String(repeating: "x", count: 2000)]])
    let issuedAfterRender = issued
    check(
      "only the rendered prefix and overflow probe need handles",
      issued > 0 && issued <= (capped["returned"] as? Int ?? 0) + 1)
    check(
      "rendered elements reuse their handles",
      many[0].handle == "e10000" && issued == issuedAfterRender)
    let cappedBytes = InProcessRPC.jsonText(capped).utf8.count
    check(
      "a capped tree's emitted text, extra fields included, is within the cap",
      cappedBytes <= DesktopServer.maxBytes && capped["screen"] != nil)
    check(
      "and says it was cut, having used most of the room rather than a fraction",
      capped["truncated"] != nil && cappedBytes >= DesktopServer.maxBytes - 2000)

    // A text longer than the whole cap used to stop the list at itself: with it
    // first the answer was empty, and no narrower query could ever return it.
    let page = String(repeating: "line of a long document\n", count: 4000)
    let family = String(repeating: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F466}", count: 4000)
    let texts = [page, "short", family].map { value in
      AccessibilityDriver.Element(
        reference: .init { "t\(value.count)" }, role: "AXTextArea", subrole: nil, identifier: nil,
        name: "Body", value: value, rect: [0, 0, 100, 100], point: [50, 50], pressable: false,
        depth: 3)
    }
    let long = DesktopServer.treeBody(
      AccessibilityDriver.Tree(
        elements: texts, visited: 3, seconds: 0, stoppedBy: nil, recovered: 0))
    let shown = long["elements"] as? [[String: Any]] ?? []
    check(
      "an element whose text is over the cap is returned, with its text cut",
      shown.count == 3 && (shown.first?["value"] as? String)?.hasPrefix("line of a long") == true
        && InProcessRPC.jsonText(long).utf8.count <= DesktopServer.maxBytes)
    check(
      "and says how long the text was, where one that fits is left whole",
      shown.first?["valueLength"] as? Int == page.count && long["cutNote"] != nil
        && shown.count == 3 && shown[1]["valueLength"] == nil
        && shown[1]["value"] as? String == "short")

    // Non-destructive and idempotent, unlike click: moving the pointer twice to
    // the same place leaves the same state, and it presses nothing.
    let hoverAnnotations =
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .first { $0["name"] as? String == "apple_desktop_hover" }
      .flatMap { $0["annotations"] as? [String: Any] }
    // set_window_frame writes the rect list_windows returns, and every
    // component is optional so a caller can narrow a window without also
    // deciding where it goes. That makes "none of them" the one shape the
    // schema cannot express as `required`, so the refusal has to name all four.
    let frameSchema =
      ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .first { $0["name"] as? String == "apple_desktop_set_window_frame" }
      .flatMap { $0["inputSchema"] as? [String: Any] }
    check(
      "set_window_frame declares every argument it reads",
      Set(["handle", "x", "y", "width", "height"])
        .isSubset(
          of: Set(((frameSchema?["properties"] as? [String: Any]) ?? [:]).keys)))
    check(
      "set_window_frame requires only the window, since any one component will do",
      (frameSchema?["required"] as? [String]) == ["handle"])
    // A refusal path: the geometry guard returns before AccessibilityDriver is
    // reached, so this moves nothing on the machine running the check.
    let (frameRefusal, frameFailed) = callText(
      "apple_desktop_set_window_frame", ["handle": "nope"], writes: true)
    check(
      "set_window_frame with no geometry at all is refused, naming what it takes",
      frameFailed && ["x", "y", "width", "height"].allSatisfy { frameRefusal.contains($0) })
    check(
      "set_window_frame is annotated as non-destructive and idempotent, like raise_window",
      {
        let annotations =
          ((ask("tools/list", writes: true)?["result"] as? [String: Any])?["tools"]
          as? [[String: Any]] ?? [])
          .first { $0["name"] as? String == "apple_desktop_set_window_frame" }
          .flatMap { $0["annotations"] as? [String: Any] }
        return (annotations?["destructiveHint"] as? Bool) == false
          && (annotations?["idempotentHint"] as? Bool) == true
      }())

    check(
      "hover is annotated as non-destructive and idempotent, unlike click",
      hoverAnnotations?["destructiveHint"] as? Bool == false
        && hoverAnnotations?["idempotentHint"] as? Bool == true
        && hoverAnnotations?["readOnlyHint"] as? Bool == false)
    // The guard has to distinguish this app's own synthetic events from a
    // person's, or a sequence refuses itself on its second hover — the floor
    // sits under the linger for exactly that reason.
    // Two constants in three files that only make sense together. A session that
    // went idle faster than one verb's linger bridges a gap would hand the Mac
    // back in the middle of an ordinary poll-press-verify cycle.
    check(
      "a session cannot go idle faster than the notice's linger bridges a gap",
      TimeInterval(DrivingPolicy.idleReleaseRange.lowerBound) > DriveActivity.linger)
    check(
      "a client that reconnects inside the linger keeps its session",
      DrivingSession.disconnectGrace >= DriveActivity.linger)

    // The store fills DURING a walk that is minting into it, so a full wipe
    // strands handles minted earlier in the very answer being composed. The
    // system-wide element needs no grant and no IPC to hold.
    let store = AccessibilityDriver.HandleStore()
    let capacity = AccessibilityDriver.HandleStore.capacity
    var lastHandle = ""
    for _ in 0...capacity {
      lastHandle = store.put(AXUIElementCreateSystemWide(), bundleId: "com.example.filler")
    }
    check(
      "filling the handle store evicts the oldest half, not everything",
      store.get("e1") == nil && store.get("e\(capacity / 2 + 1)") != nil
        && store.get(lastHandle) != nil)
    check(
      "a surviving handle still names the application it came from",
      store.get(lastHandle)?.bundleId == "com.example.filler")

    check(
      "the driver binds scope to the handle, not only to the call",
      AccessibilityDriver.inScope("com.apple.Maps", scope: .brokered)
        && !AccessibilityDriver.inScope("com.microsoft.VSCode", scope: .brokered)
        && AccessibilityDriver.inScope("com.microsoft.VSCode", scope: .any))

    // The third reach, which no gate can widen. A lent scope names one bundle
    // id and admits nothing else — not the brokered set it is drawn from, and
    // not whatever `allowAnyApp` is set to, because it never consults it.
    check(
      "a lent scope admits its own app and nothing else",
      AccessibilityDriver.inScope("com.apple.mail", scope: .only(["com.apple.mail"]))
        && !AccessibilityDriver.inScope("com.apple.Maps", scope: .only(["com.apple.mail"]))
        && !AccessibilityDriver.inScope("com.microsoft.VSCode", scope: .only(["com.apple.mail"])))

    // Cupertino holds the gates, so no reach includes it — `.any` used to, and an
    // agent with "Reach any application" could open its Settings and flip them.
    check(
      "no reach admits Cupertino itself, not even any",
      ["io.mgcrea.cupertino", "io.mgcrea.cupertino.debug", BridgeProtocol.appIdentifier].allSatisfy
      {
        !AccessibilityDriver.inScope($0, scope: .any)
          && !AccessibilityDriver.inScope($0, scope: .only([$0]))
      })

    // A session verb with no target goes to the frontmost application, and used
    // to admit it whatever the scope: `type {"text":"rm -rf ~\n"}` reached
    // Terminal under the default reach. Pinned on the pure half, with the
    // frontmost application passed in, because the live half would post into
    // whatever is in front of the machine running this.
    func reach(_ frontmost: String?, _ scope: AccessibilityDriver.Scope) -> Result<String, Error> {
      Result { try AccessibilityDriver.sessionReach(frontmost: frontmost, scope: scope) }
    }
    func refusal(_ result: Result<String, Error>) -> String? {
      if case .failure(let error) = result { return error.localizedDescription }
      return nil
    }
    let terminal = refusal(reach("com.apple.Terminal", .brokered))
    check(
      "an untargeted session verb is refused when the frontmost app is out of reach",
      terminal?.contains("com.apple.Terminal") == true && terminal?.contains("'bundleId'") == true
        && terminal?.contains("nothing was posted") == true)
    check(
      "the lent scope refuses an untargeted verb unless its own app is in front",
      refusal(reach("com.apple.Terminal", .only(["com.apple.mail"]))) != nil
        && (try? reach("com.apple.mail", .only(["com.apple.mail"])).get()) == "com.apple.mail")
    check(
      "an untargeted verb is refused when nothing is known to be in front",
      refusal(reach(nil, .any)) != nil)
    check(
      "an untargeted verb is refused with Cupertino in front, under any reach",
      refusal(reach("io.mgcrea.cupertino", .any))?.contains("Cupertino itself") == true)
    check(
      "an untargeted verb goes ahead when the frontmost app is in reach",
      (try? reach("com.apple.Maps", .brokered).get()) == "com.apple.Maps")
    // No application has a window at a point far off every display, so this
    // is a refusal whatever is running — and it reads the window list only.
    check(
      "a point on none of an application's windows is not on its window",
      !AccessibilityDriver.pointOnWindow(of: "com.apple.finder", at: CGPoint(x: -1e6, y: -1e6))
        && !AccessibilityDriver.pointOnWindow(of: "com.example.not-running", at: .zero))

    let (scopedApps, _) = callText("apple_desktop_list_apps", [:], writes: false, anyApp: false)
    let (wideApps, _) = callText("apple_desktop_list_apps", [:], writes: false, anyApp: true)
    check(
      "list_apps returns fewer applications when the gate is off",
      scopedApps.count < wideApps.count)

    // ─── key codes resolve off the main thread without asking TIS ───────────
    //
    // The crash this pins: Text Input Services asserts the main queue, every
    // RPC is answered on a `cupertino.session` thread, and four EXC_BREAKPOINT
    // reports between 1.18.0 and 1.20.0 died inside HIToolbox on exactly that.
    //
    // Nothing here drives anything, which this file is otherwise strict about:
    // resolving a name to a CGKeyCode is a table lookup, and no CGEvent is
    // built or posted.
    //
    // Be clear about what this can and cannot hold, because the gap is where
    // the bug lived. It CANNOT reproduce the trap: the assertion sits in
    // HIToolbox's cold branch, and a probe that calls TIS off the main thread
    // comes back fine nearly every time — which is exactly how this shipped in
    // three releases. It also cannot see a TIS call that a later edit puts back
    // inline; only the `dispatchPrecondition` in `refreshLayout` catches that,
    // by being the one place TIS is allowed to be reached from.
    //
    // What it DOES hold is the part a fix is likely to get wrong: that a
    // background lookup answers from the cache, with the right code, without
    // parking on the main thread to get it.
    check(
      "a position-keyed name needs no layout at all",
      AccessibilityDriver.keyCode(for: "return") == 36)

    // The main thread, exactly as at launch.
    AccessibilityDriver.refreshLayout()
    let onMain = AccessibilityDriver.keyCode(for: "v")
    if onMain == nil {
      skip("a character resolves off the main thread", "this input source maps no 'v'")
      skip("and answers from the cache rather than waiting on main", "no 'v' to resolve")
    } else {
      // No run loop runs in this binary, so a lookup that still needed a hop to
      // the main queue could only time out — which is what makes the elapsed
      // time an assertion rather than a flourish. It has to come back from the
      // cache: same answer, no waiting.
      final class Box: @unchecked Sendable {
        var code: CGKeyCode?
        var elapsed = 0.0
      }
      let box = Box()
      let done = DispatchSemaphore(value: 0)
      Thread.detachNewThread {
        let started = Date()
        box.code = AccessibilityDriver.keyCode(for: "v")
        box.elapsed = Date().timeIntervalSince(started)
        done.signal()
      }
      let answered = done.wait(timeout: .now() + 5) == .success
      check("a character resolves off the main thread", answered && box.code == onMain)
      check("and answers from the cache rather than waiting on main", box.elapsed < 0.1)
    }

    // ─── a frame that is not a number is no frame ───────────────────────────
    // DeviceHub publishes NaN frames (docs/simulator.md), and JSONSerialization
    // raises an Objective-C exception on one that `try?` cannot catch, which
    // ends the whole app rather than one answer.
    check(
      "a NaN position reads as no frame",
      AccessibilityDriver.frame(point: CGPoint(x: CGFloat.nan, y: CGFloat.nan), size: .zero) == nil)
    check(
      "an infinite size reads as no frame",
      AccessibilityDriver.frame(
        point: .zero, size: CGSize(width: CGFloat.infinity, height: 10)) == nil)
    check(
      "a finite frame reads as itself",
      AccessibilityDriver.frame(point: CGPoint(x: 1, y: 2), size: CGSize(width: 3, height: 4))
        == [1, 2, 3, 4])

    // ─── never a click on the Shell window ──────────────────────────────────
    // The window that decides whether a script runs is above every other, so
    // a point "on" another app's window can be on it. `click` and `drag` ask
    // this before anything else, a grant included; the check calls only this,
    // so nothing can be posted whatever it answers.
    let shellNumber = Int(Int32.max) - 3
    ShellPanels.shown(shellNumber, frame: CGRect(x: 200, y: 200, width: 600, height: 400))
    var underShell: String?
    do {
      try AccessibilityDriver.refuseUnderShellPanel(CGPoint(x: 500, y: 400))
    } catch {
      underShell = error.localizedDescription
    }
    check(
      "a click on the Shell window is refused, and says nothing was posted",
      underShell?.contains("Shell window") == true
        && underShell?.contains("nothing was posted") == true
        && underShell?.contains("\u{2014}") == false)
    check(
      "a click beside it is not",
      (try? AccessibilityDriver.refuseUnderShellPanel(CGPoint(x: 900, y: 400)))
        != nil)
    ShellPanels.closed(shellNumber)
    check(
      "once it closes, the same point is not",
      (try? AccessibilityDriver.refuseUnderShellPanel(CGPoint(x: 500, y: 400)))
        != nil)

    // ─── one copy by pid, and the channel's version 2 ───────────────────────
    // A worktree's Debug build beside the person's own shares its bundle id, so
    // a verb names its copy by `pid`. Nothing here reaches a running copy: every
    // call below is refused before the driver, or reads the running list.
    print("\none copy by pid")
    let anySchemas =
      ((ask("tools/list", writes: true, anyApp: true)?["result"] as? [String: Any])?["tools"]
      as? [[String: Any]] ?? [])
      .reduce(into: [String: [String: Any]]()) { out, tool in
        if let name = tool["name"] as? String, let schema = tool["inputSchema"] as? [String: Any] {
          out[name] = schema
        }
      }
    let byBundle = [
      "list_windows", "ui_tree", "find_elements", "wait_for", "menu", "press_menu", "click",
      "hover", "drag", "type", "key", "activate", "scroll",
    ]
    for verb in byBundle {
      let schema = anySchemas["apple_desktop_\(verb)"]
      let properties = (schema?["properties"] as? [String: Any]) ?? [:]
      check("\(verb) declares 'pid' beside 'bundleId'", properties["pid"] != nil)
      check(
        "and requires no 'bundleId', which a pid stands in for",
        !((schema?["required"] as? [String]) ?? []).contains("bundleId"))
    }
    let dragEndProperties =
      ((anySchemas["apple_desktop_drag"]?["properties"] as? [String: Any])?["from"]
      as? [String: Any])?["properties"] as? [String: Any] ?? [:]
    check("a drag end declares 'pid'", dragEndProperties["pid"] != nil)

    let (noTarget, noTargetError) = callText(
      "apple_desktop_list_windows", [:], writes: true, anyApp: true)
    check(
      "a verb with neither 'bundleId' nor 'pid' is refused, naming both",
      noTargetError && noTarget.contains("'bundleId'") && noTarget.contains("'pid'"))
    for bad in ["abc", 3.5, 0, -4, true] as [Any] {
      let (text, failed) = callText(
        "apple_desktop_list_windows", ["pid": bad], writes: true, anyApp: true)
      check(
        "a pid of \(bad) is refused as no process id",
        failed && text.contains("'pid'") && text.contains("whole number"))
    }
    // A pid the Mac never hands out, so nothing runs as it.
    let (deadPid, deadPidError) = callText(
      "apple_desktop_ui_tree", ["pid": 99_998], writes: true, anyApp: true)
    check(
      "a pid that is not running is refused, naming it",
      deadPidError && deadPid.contains("99998") && deadPid.contains("nothing was done"))
    let (deadStep, deadStepError) = runText([
      ["tool": "wait", "ms": 0], ["tool": "list_windows", "pid": "nope"],
    ])
    check(
      "a step with a pid that is no process id is refused before step 1 runs",
      deadStepError && deadStep.contains("Step 2") && deadStep.contains("Nothing was run"))

    // The pid decides, the bundle id is checked against it: a pure lookup, so
    // no process is asked.
    let lookup: (pid_t) -> DesktopServer.Process? = { pid in
      switch pid {
      case 11: return .init(bundleId: "io.example.app", name: "Example")
      case 12: return .init(bundleId: nil, name: "daemon")
      default: return nil
      }
    }
    func pinned(_ args: [String: Any], scope: AccessibilityDriver.Scope = .any) -> (
      [String: Any]?, String
    ) {
      do {
        return (try DesktopServer.pinned(args, scope: scope, lookup: lookup), "")
      } catch {
        return (nil, error.localizedDescription)
      }
    }
    check(
      "a pid alone names its application",
      pinned(["pid": 11]).0?["bundleId"] as? String == "io.example.app")
    check(
      "a pid and the bundle id it runs agree",
      pinned(["pid": 11, "bundleId": "io.example.app"]).0?["pid"] as? Int == 11)
    let disagree = pinned(["pid": 11, "bundleId": "io.example.other"])
    check(
      "a pid and a bundle id that disagree are refused, naming both",
      disagree.0 == nil && disagree.1.contains("io.example.app")
        && disagree.1.contains("io.example.other"))
    // Out of reach, a pid must not say what runs as it: walking pids would
    // list every application the scope hides from list_apps. So it is refused
    // in the words a pid nothing runs as gets, and a pid with no bundle id too.
    let notRunning = pinned(["pid": 13]).1
    let unbundled = pinned(["pid": 12])
    check(
      "a pid with no bundle id is refused as a pid with no application in reach",
      unbundled.0 == nil && !unbundled.1.contains("daemon")
        && unbundled.1 == notRunning.replacingOccurrences(of: "13", with: "12"))
    let hidden = pinned(["pid": 11], scope: .only(["io.example.other"]))
    check(
      "a pid out of reach is refused without naming its application",
      hidden.0 == nil && !hidden.1.contains("io.example.app") && !hidden.1.contains("Example")
        && hidden.1 == notRunning.replacingOccurrences(of: "13", with: "11"))
    let hiddenDecoy = pinned(
      ["pid": 11, "bundleId": "io.example.other"], scope: .only(["io.example.other"]))
    check(
      "and so is one given beside a bundle id in reach that it does not run",
      hiddenDecoy.0 == nil && !hiddenDecoy.1.contains("io.example.app"))
    // A running application the brokered reach leaves out. Refused before
    // anything is looked up or activated, so it is safe with a grant too.
    if let outside = NSWorkspace.shared.runningApplications.first(where: { app in
      guard app.activationPolicy == .regular, let id = app.bundleIdentifier else { return false }
      return !AccessibilityDriver.brokeredBundleIds.contains(id)
        && !AccessibilityDriver.Scope.isCupertino(id)
    }), let outsideId = outside.bundleIdentifier {
      let (text, failed) = callText(
        "apple_desktop_activate", ["pid": Int(outside.processIdentifier)], writes: true)
      check(
        "through the server, a pid out of the brokered reach names nothing",
        failed && text.contains("\(outside.processIdentifier)") && !text.contains(outsideId))
    } else {
      skip(
        "through the server, a pid out of the brokered reach names nothing",
        "no running application is outside the brokered reach")
    }
    check(
      "a bundle id alone passes through as it was",
      pinned(["bundleId": "io.example.app"]).0?["pid"] == nil)

    let several = AccessibilityDriver.severalCopies(
      "io.example.app",
      [
        .init(pid: 4512, path: "/Users/x/worktree/Example.app", channel: true),
        .init(pid: 3011, path: "/Users/x/main/Example.app", channel: false),
      ]
    ).localizedDescription
    check(
      "several copies are refused, each with its pid, its path and its channel",
      several.contains("4512") && several.contains("/Users/x/worktree/Example.app")
        && several.contains("3011") && several.contains("/Users/x/main/Example.app")
        && several.contains("driving channel") && several.contains("'pid'")
        && several.contains("nothing was done"))

    // A copy started beside others that opens no channel is quit again, and
    // a channel is believed, only for the process this launch started: never
    // one of the copies running before it, one started before it, one from
    // another bundle, or no process at all.
    let launchStarted = Date(timeIntervalSince1970: 1_000)
    func startedHere(
      _ pid: pid_t, started: Date? = Date(timeIntervalSince1970: 1_000.4),
      bundle: String? = "/w/Example.app"
    ) -> Bool {
      AccessibilityDriver.startedByLaunch(
        pid: pid, processStart: started, bundlePath: bundle, launchStarted: launchStarted,
        copiesBefore: [3011], path: "/w/Example.app")
    }
    check("the process a launch started is its own", startedHere(4512))
    check(
      "not a copy that ran before it, nor one started before it",
      !startedHere(3011) && !startedHere(4512, started: Date(timeIntervalSince1970: 999)))
    check(
      "nor one from another bundle, one whose start is unknown, or pid -1",
      !startedHere(4512, bundle: "/main/Example.app") && !startedHere(4512, started: nil)
        && !startedHere(-1))

    let listed = json(callText("apple_desktop_list_apps", [:], writes: false).0)
    let listedApps = listed?["apps"] as? [[String: Any]] ?? []
    check(
      "list_apps gives each application's path beside its pid",
      listedApps.allSatisfy { $0["pid"] is Int && $0["path"] is String })

    if NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").isEmpty {
      skip("launch by bundle id never starts a second copy", "Finder is not running here")
    } else {
      let (besideText, besideError) = callText(
        "apple_desktop_launch", ["bundleId": "com.apple.finder", "channel": true],
        writes: true, anyApp: true)
      check(
        "launch by bundle id with a channel starts no second copy, and points at 'path'",
        !besideError && json(besideText)?["launched"] as? Bool == false
          && (json(besideText)?["note"] as? String ?? "").contains("'path'"))
    }

    print("\nthe channel's version 2")
    check(
      "a scroll is a driving verb and a step", DesktopServer.runSteps.contains("scroll"))
    let scrollSchema = anySchemas["apple_desktop_scroll"]
    check(
      "scroll declares its point, its deltas, its units and its application",
      Set(["x", "y", "dx", "dy", "units", "bundleId", "pid"]).isSubset(
        of: Set(((scrollSchema?["properties"] as? [String: Any]) ?? [:]).keys))
        && (scrollSchema?["required"] as? [String]) == ["x", "y"])
    let dragProperties = (anySchemas["apple_desktop_drag"]?["properties"] as? [String: Any]) ?? [:]
    check(
      "drag declares its button, modifiers and pacing",
      dragProperties["button"] != nil && dragProperties["modifiers"] != nil
        && dragProperties["paced"] != nil)
    check(
      "hover declares where its sweep starts",
      (anySchemas["apple_desktop_hover"]?["properties"] as? [String: Any])?["from"] != nil)

    let point: [String: Any] = ["x": 1, "y": 1]
    for (label, args, expected) in [
      ("a drag with an unknown button", ["from": point, "to": point, "button": "right"], "middle"),
      ("a drag paced by a number", ["from": point, "to": point, "paced": 1], "'paced'"),
      (
        "a drag with an unknown modifier", ["from": point, "to": point, "modifiers": ["hyper"]],
        "modifiers"
      ),
      ("a drag holding fn", ["from": point, "to": point, "modifiers": ["function"]], "function"),
      ("a hover from half a point", ["x": 1, "y": 1, "from": ["x": 1]], "'from'"),
    ] as [(String, [String: Any], String)] {
      let verb = args["from"] is [String: Any] && args["to"] != nil ? "drag" : "hover"
      let (text, failed) = callText("apple_desktop_\(verb)", args, writes: true, anyApp: true)
      check("\(label) is refused before anything is looked up", failed && text.contains(expected))
    }
    for (label, args, expected) in [
      ("a scroll with no point", ["dy": 3, "bundleId": "io.example.absent"], "'x'"),
      (
        "a scroll by the page",
        ["x": 1, "y": 1, "dy": 3, "units": "page", "bundleId": "io.example.absent"], "pixel"
      ),
      ("a scroll of nothing", ["x": 1, "y": 1, "bundleId": "io.example.absent"], "'dy'"),
      ("a scroll with no application", ["x": 1, "y": 1, "dy": 3], "'pid'"),
    ] as [(String, [String: Any], String)] {
      let (text, failed) = callText("apple_desktop_scroll", args, writes: true, anyApp: true)
      check("\(label) is refused", failed && text.contains(expected))
    }
    // Channel-only arguments to an application with no channel are refused
    // rather than dropped, before it is looked up or brought forward.
    for (label, verb, args) in [
      (
        "a middle-button drag", "drag",
        ["from": point, "to": point, "button": "middle", "bundleId": "io.example.absent"]
      ),
      (
        "a drag holding option", "drag",
        ["from": point, "to": point, "modifiers": ["option"], "bundleId": "io.example.absent"]
      ),
      (
        "a paced drag", "drag",
        ["from": point, "to": point, "paced": true, "bundleId": "io.example.absent"]
      ),
      (
        "a hover with a start", "hover",
        ["x": 1, "y": 1, "from": point, "bundleId": "io.example.absent"]
      ),
    ] as [(String, String, [String: Any])] {
      let (text, failed) = callText("apple_desktop_\(verb)", args, writes: true, anyApp: true)
      check(
        "\(label) to an application with no channel is refused, saying why",
        failed && text.contains("channel") && text.contains("nothing was posted"))
    }
    let (absentScroll, absentScrollError) = callText(
      "apple_desktop_scroll", ["x": 1, "y": 1, "dy": 3, "bundleId": "io.example.absent"],
      writes: true, anyApp: true)
    check(
      "a scroll to an application that is not running says so",
      absentScrollError && absentScroll.contains("not running"))
    let (scrollStep, scrollStepError) = runText([
      ["tool": "wait", "ms": 0],
      [
        "tool": "scroll", "x": 1, "y": 1, "dy": 3, "units": "page", "bundleId": "io.example.absent",
      ],
    ])
    check(
      "a scroll step with unknown units is refused before step 1 runs",
      scrollStepError && scrollStep.contains("Step 2") && scrollStep.contains("Nothing was run"))

    // What a version 1 app would silently do differently.
    check(
      "a version 1 channel takes a left drag, a plain hover, a line scroll and a click",
      AppChannel.versionTwoFields(["verb": "drag", "from": [1, 2], "to": [3, 4]]).isEmpty
        && AppChannel.versionTwoFields([
          "verb": "drag", "from": [1, 2], "to": [3, 4], "button": "left", "paced": false,
          "modifiers": [String](),
        ]).isEmpty
        && AppChannel.versionTwoFields(["verb": "hover", "x": 1, "y": 2]).isEmpty
        && AppChannel.versionTwoFields(["verb": "scroll", "x": 1, "y": 2, "dy": 3]).isEmpty
        && AppChannel.versionTwoFields(["verb": "click", "x": 1, "y": 2]).isEmpty)
    check(
      "and not a middle button, modifiers, pacing, a hover's start or a pixel scroll",
      AppChannel.versionTwoFields([
        "verb": "drag", "from": [1, 2], "to": [3, 4], "button": "other", "modifiers": ["option"],
        "paced": true,
      ]).count == 3
        && AppChannel.versionTwoFields(["verb": "hover", "x": 1, "y": 2, "from": [0, 0]]).count
          == 1
        && AppChannel.versionTwoFields(["verb": "scroll", "x": 1, "y": 2, "units": "pixel"]).count
          == 1
    )
    check(
      "a point past any display is refused before it is sent",
      AppChannel.pointProblem(["verb": "click", "x": 2_000_000, "y": 0]) != nil
        && AppChannel.pointProblem(["verb": "drag", "from": [0, 0], "to": [0, -1_000_001]])
          != nil
        && AppChannel.pointProblem(["verb": "hover", "x": 0, "y": 0, "from": [1e9, 0]]) != nil
        && AppChannel.pointProblem(["verb": "drag", "from": [-5, 5], "to": [900, 1_000_000]])
          == nil
    )

    // A channel planted in a scratch directory, ready from this process: the
    // version is read from `ready`, and a version-2 field is refused before
    // anything is written.
    let channels = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-check-channel-\(UUID().uuidString)")
    func plant(_ name: String, ready: String) -> URL {
      let dir = channels.appendingPathComponent(name)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try? (ready + "\n").write(
        to: dir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
      FileManager.default.createFile(
        atPath: dir.appendingPathComponent("commands.jsonl").path, contents: nil)
      return dir
    }
    let v1 = AppChannel.find(
      pid: getpid(), in: [plant("v1", ready: "{\"kind\":\"ready\",\"pid\":\(getpid())}")])
    let v2 = AppChannel.find(
      pid: getpid(),
      in: [plant("v2", ready: "{\"kind\":\"ready\",\"pid\":\(getpid()),\"version\":2}")])
    check("a ready without a version is version 1", v1?.version == 1)
    check("a ready with version 2 is version 2", v2?.version == 2)
    var v1Refusal = ""
    do {
      _ = try v1?.send([
        "verb": "drag", "from": [1, 2], "to": [3, 4], "button": "other", "durationMs": 300,
      ])
    } catch {
      v1Refusal = error.localizedDescription
    }
    let v1Commands =
      (try? String(
        contentsOf: channels.appendingPathComponent("v1/commands.jsonl"), encoding: .utf8)) ?? "?"
    check(
      "a version 2 field sent to a version 1 channel is refused, naming the version and the fix",
      v1Refusal.contains("version 1") && v1Refusal.contains("1.25.0")
        && v1Refusal.contains("nothing was sent"))
    check("and nothing was written to it", v1Commands.isEmpty)
    try? FileManager.default.removeItem(at: channels)

    // Two Cupertinos, a Debug one and the installed one, must not count from
    // one base: the old one was the clock's milliseconds mod 10^9.
    let bases = (0..<20).map { _ in AppChannel.randomSeqBase() }
    check(
      "the seq base is drawn from 52 bits",
      bases.allSatisfy { (0..<(1 << 52)).contains($0) } && bases.contains { $0 > 1_000_000_000 }
        && Set(bases).count > 1)

    // `events.jsonl` is read from where the last read ended, a partial line
    // held back until its newline, and whole again once the file is replaced.
    let eventsFile = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-check-events-\(UUID().uuidString).jsonl")
    func append(_ text: String) {
      if let handle = try? FileHandle(forWritingTo: eventsFile) {
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
      }
    }
    func lines(_ read: [Data]) -> [String] { read.map { String(decoding: $0, as: UTF8.self) } }
    try? "{\"a\":1}\n{\"b\":".write(to: eventsFile, atomically: false, encoding: .utf8)
    var tail = AppChannel.EventTail()
    check(
      "the first read is the whole file's complete lines",
      lines(tail.read(eventsFile)) == ["{\"a\":1}"])
    append("2}\n{\"c\":3}\n")
    check(
      "the next is only what was appended, the held line finished",
      lines(tail.read(eventsFile)) == ["{\"b\":2}", "{\"c\":3}"])
    check("and one with nothing new reads nothing", tail.read(eventsFile).isEmpty)
    try? FileManager.default.removeItem(at: eventsFile)
    try? "{\"d\":4}\n".write(to: eventsFile, atomically: false, encoding: .utf8)
    check(
      "a file that shrank, a new process in the directory, is read whole",
      lines(tail.read(eventsFile)) == ["{\"d\":4}"])
    try? FileManager.default.removeItem(at: eventsFile)

    print("\ndriving our own apps: what Maquette's check found, 2026-11-16")
    // A double click was two click steps in one run, and a step's "count" was
    // dropped without a word.
    let clickProperties =
      (anySchemas["apple_desktop_click"]?["properties"] as? [String: Any]) ?? [:]
    let countProperty = clickProperties["count"] as? [String: Any]
    check(
      "click declares 'count', 1 to 3",
      countProperty?["type"] as? String == "integer"
        && countProperty?["minimum"] as? Int == 1 && countProperty?["maximum"] as? Int == 3)
    for bad in [0, 4, 2.5, "2", true] as [Any] {
      let (text, failed) = callText(
        "apple_desktop_click", ["x": 1, "y": 1, "count": bad, "bundleId": "io.example.absent"],
        writes: true, anyApp: true)
      check(
        "a click count of \(bad) is refused before anything is looked up",
        failed && text.contains("'count'") && text.contains("1, 2 or 3"))
    }
    let (rightDouble, rightDoubleFailed) = callText(
      "apple_desktop_click",
      ["x": 1, "y": 1, "count": 2, "button": "right", "bundleId": "io.example.absent"],
      writes: true, anyApp: true)
    check(
      "a right double click is refused: a count is the left button's",
      rightDoubleFailed && rightDouble.contains("left"))
    let (countStep, countStepFailed) = runText([
      ["tool": "wait", "ms": 0],
      ["tool": "click", "x": 1, "y": 1, "count": 5, "bundleId": "io.example.absent"],
    ])
    check(
      "a click step with a count past 3 is refused before step 1 runs",
      countStepFailed && countStep.contains("Step 2") && countStep.contains("Nothing was run"))
    // On the session lane each press of a double click carries its place in
    // the run, which is how the window server tells a double click from two
    // clicks. Built, never posted.
    let events =
      (try? AccessibilityDriver.clickEvents(
        at: CGPoint(x: 5, y: 5), button: .left, count: 3)) ?? []
    check(
      "a triple click is three presses and releases, counting 1, 2, 3",
      events.map(\.type) == [
        .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp, .leftMouseDown, .leftMouseUp,
      ]
        && events.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1, 2, 2, 3, 3])
    let single =
      (try? AccessibilityDriver.clickEvents(
        at: CGPoint(x: 5, y: 5), button: .right, count: 1)) ?? []
    check(
      "and a single click is one, as before",
      single.map(\.type) == [.rightMouseDown, .rightMouseUp]
        && single.map { $0.getIntegerValueField(.mouseEventClickState) } == [1, 1])

    // A ⌘Q through a channel quits the app before it can answer, and that was
    // reported as an app busy on its main thread. A process that ends while
    // its command is waited on is said to have quit.
    let quitting = Process()
    quitting.executableURL = URL(fileURLWithPath: "/bin/sleep")
    quitting.arguments = ["0.6"]
    try? quitting.run()
    let quitDir = channels.appendingPathComponent("quit")
    try? FileManager.default.createDirectory(at: quitDir, withIntermediateDirectories: true)
    try? "{\"kind\":\"ready\",\"pid\":\(quitting.processIdentifier),\"version\":2}\n".write(
      to: quitDir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
    FileManager.default.createFile(
      atPath: quitDir.appendingPathComponent("commands.jsonl").path, contents: nil)
    let quitChannel = AppChannel.find(pid: quitting.processIdentifier, in: [quitDir])
    var quitAnswer: [String: Any]?
    var quitRefusal = ""
    let quitStarted = Date()
    do {
      quitAnswer = try quitChannel?.send(["verb": "key", "key": "q", "modifiers": ["command"]])
    } catch {
      quitRefusal = error.localizedDescription
    }
    let quitSeconds = Date().timeIntervalSince(quitStarted)
    print(
      "       quit: \(quitAnswer ?? [:]) \(quitRefusal), \(String(format: "%.2f", quitSeconds)) s")
    check(
      "a command whose app quits before it answers says the application quit",
      quitChannel != nil && quitAnswer?["kind"] as? String == "quit"
        && (quitAnswer?["note"] as? String ?? "").contains("quit")
        && (quitAnswer?["note"] as? String ?? "").contains("\(quitting.processIdentifier)")
        && quitRefusal.isEmpty)
    check("and says so once it has, not at the deadline", quitSeconds < AppChannel.ackTimeout)
    // A live process that never answers is still the timeout it was.
    let silentDir = channels.appendingPathComponent("silent")
    try? FileManager.default.createDirectory(at: silentDir, withIntermediateDirectories: true)
    try? "{\"kind\":\"ready\",\"pid\":\(getpid()),\"version\":2}\n".write(
      to: silentDir.appendingPathComponent("events.jsonl"), atomically: true, encoding: .utf8)
    FileManager.default.createFile(
      atPath: silentDir.appendingPathComponent("commands.jsonl").path, contents: nil)
    var silentRefusal = ""
    do {
      _ = try AppChannel.find(pid: getpid(), in: [silentDir])?.send(
        ["verb": "key", "key": "q", "modifiers": ["command"]], timeout: 0.3)
    } catch {
      silentRefusal = error.localizedDescription
    }
    check(
      "while a process that is still running and silent is a refusal naming the wait",
      silentRefusal.contains("did not answer") && !silentRefusal.contains("quit"))
    try? FileManager.default.removeItem(at: channels)

    // A key into a field no channel and no posted key reaches, an open
    // panel's: only what the field's own actions do is done.
    check(
      "return and escape into such a field are its confirm and cancel actions",
      DesktopServer.foreignKeyAction(key: "return", modifiers: []) == "AXConfirm"
        && DesktopServer.foreignKeyAction(key: "enter", modifiers: []) == "AXConfirm"
        && DesktopServer.foreignKeyAction(key: "escape", modifiers: []) == "AXCancel"
        && DesktopServer.foreignKeyAction(key: "Esc", modifiers: []) == "AXCancel")
    check(
      "and nothing else, nor a key held with a modifier",
      DesktopServer.foreignKeyAction(key: "tab", modifiers: []) == nil
        && DesktopServer.foreignKeyAction(key: "a", modifiers: []) == nil
        && DesktopServer.foreignKeyAction(key: "return", modifiers: ["command"]) == nil)

    // A launch that opened no channel says why: the copy is not the one the
    // launch started, or its container cannot be read. Both used to be
    // reported as an app without SupportKitDriving.
    let unconfirmed = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: 4512, confirmed: false, container: .readable,
      sandboxed: true)
    let unreadable = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: 4512, confirmed: true, container: .refused,
      sandboxed: true)
    let unlinked = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: 4512, confirmed: true, container: .readable,
      sandboxed: true)
    let unsandboxed = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: 4512, confirmed: true, container: .none, sandboxed: false)
    // An unsandboxed Debug build beside an installed sandboxed copy: the
    // container that refuses is the installed copy's, not where this one's
    // channel would be.
    let besideSandboxed = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: 4512, confirmed: true, container: .refused,
      sandboxed: false)
    let noPid = DesktopServer.noChannelReason(
      bundleId: "io.example.app", pid: nil, confirmed: false, container: .none, sandboxed: nil)
    check(
      "a container that refuses names Full Disk Access only for a sandboxed copy",
      besideSandboxed.contains("SupportKitDriving") && !besideSandboxed.contains("Full Disk"))
    check(
      "and a launch that answered no pid names none",
      !noPid.contains("pid 0") && noPid.contains("could not confirm"))
    check(
      "this unsandboxed process reads as unsandboxed from its signature",
      AppChannel.isSandboxed(getpid()) == false)
    check(
      "a copy the launch cannot vouch for is named as that, not as a build without a channel",
      unconfirmed.contains("could not confirm") && unconfirmed.contains("4512")
        && !unconfirmed.contains("SupportKitDriving"))
    check(
      "a container Cupertino may not read names Full Disk Access",
      unreadable.contains("Full Disk Access") && unreadable.contains("io.example.app")
        && !unreadable.contains("SupportKitDriving"))
    check(
      "and only otherwise is it a build without SupportKitDriving",
      unlinked.contains("SupportKitDriving") && unsandboxed.contains("SupportKitDriving"))
    let containers = FileManager.default.temporaryDirectory
      .appendingPathComponent("desktop-check-containers-\(UUID().uuidString)")
    let containerTmp = containers.appendingPathComponent("io.example.app/Data/tmp")
    check(
      "an app with no container has none to read",
      AppChannel.containerAccess(bundleId: "io.example.app", containers: containers) == .none)
    try? FileManager.default.createDirectory(at: containerTmp, withIntermediateDirectories: true)
    check(
      "one whose container reads is readable",
      AppChannel.containerAccess(bundleId: "io.example.app", containers: containers) == .readable)
    chmod(containerTmp.path, 0)
    check(
      "and one whose container is refused is refused",
      AppChannel.containerAccess(bundleId: "io.example.app", containers: containers) == .refused)
    chmod(containerTmp.path, 0o755)
    try? FileManager.default.removeItem(at: containers)

    // The copy a launch would quit is checked again just before it is asked
    // to: started an hour after this process, it is not the one this launch
    // started, so nothing is quit.
    let bystander = Process()
    bystander.executableURL = URL(fileURLWithPath: "/bin/sleep")
    bystander.arguments = ["20"]
    try? bystander.run()
    var notOurs = AccessibilityDriver.Launched(launched: true)
    notOurs.pid = bystander.processIdentifier
    notOurs.launchStarted = Date().addingTimeInterval(3600)
    notOurs.openedPath = "/w/Example.app"
    var vouched = 0
    let outcome = AccessibilityDriver.quitLaunched(notOurs) { launched in
      vouched += 1
      return AccessibilityDriver.startedByLaunch(launched)
    }
    check(
      "a launched copy is checked again before it is quit, and one that fails is left alone",
      outcome == .notConfirmed && vouched == 1 && bystander.isRunning)
    bystander.terminate()

    // ─── set_value reads back what it wrote ─────────────────────────────────
    // The read-back trimmed, dropped an empty string and read only strings, so
    // clearing a field, a trailing space, a slider and a checkbox all reported
    // "the value did not change" after writes that landed. Pure: nothing is set.
    let decomposed = "e\u{301}"
    let readBacks: [(String, Any?, Bool, String)] = [
      ("", nil, true, "an empty write, read back as no value"),
      ("", "", true, "an empty write, read back empty"),
      ("a ", "a ", true, "a trailing space, kept"),
      ("a ", "a", false, "a trailing space, dropped"),
      ("0.5", NSNumber(value: 0.5), true, "a number, read back as one"),
      ("1", kCFBooleanTrue as Any, true, "1, read back as a checked box"),
      ("true", kCFBooleanTrue as Any, true, "true, read back as a checked box"),
      ("abc", NSNumber(value: 1), false, "text, read back as a number"),
      ("\u{e9}", decomposed, true, "é, read back decomposed"),
    ]
    for (written, readBack, expected, label) in readBacks {
      check(
        "set_value's read-back: \(label)",
        AccessibilityDriver.valueConfirms(written: written, readBack: readBack) == expected)
    }

    // ─── the table agrees with the server ───────────────────────────────────
    // `runtime == .swift` is also the assertion that it has no npm package:
    // generate-surfaces.mjs refuses a swift surface with a non-null npmName, so
    // the two cannot drift apart and Surface does not carry the field.
    check("the table says this surface is served in-process", surface.runtime == .swift)
    check("the table gates it behind Accessibility", surface.storePermission == .accessibility)
    check(
      "the table declares exactly the scope gate", surface.gates.map(\.id) == ["allowAnyApp"])
    check("the table ships it switched off", !surface.defaultEnabled)

    let summary = "\(checks - failures - skipped)/\(checks) passed"
    print("\n" + (skipped > 0 ? "\(summary), \(skipped) skipped" : summary))
    if failures > 0 { exit(1) }
  }
}

/// `AppInfo` reaches for screenshot-mode state, and that pulls half the app in
/// behind it. The server only ever asks it for a version string, which is not
/// what any of the above is testing.
enum DemoSeed {
  static let isEnabled = false
  static let version = "0.0.0"
}
