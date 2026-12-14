import AppKit
import Carbon
import Foundation

/// Asserts that the in-process `simulator` server speaks MCP, answers in iOS
/// points, and cannot drive with writes off.
///
/// ## Why this exists
///
/// The same gate `scripts/verify-servers.sh` cannot be, for the reason
/// `screen-check.swift` gives: a surface the app serves itself has no `cli.js`
/// to scan and no runtime to spawn it under.
///
/// ## Stricter than desktop-check about what it may touch
///
/// On a developer's Mac the terminal that runs this may hold Accessibility by
/// inheritance — `probe-desktop.swift` records an unsigned script answering
/// trusted for exactly that reason — and a Simulator may be booted with an app
/// on screen. So a driving verb called with writes ON would tap, swipe or type
/// into a real device. Every `tools/call` to a driving verb below runs with
/// writes OFF and is answered by the refusal path before `AccessibilityDriver`
/// is reached. The geometry is pinned on numbers, not on a window.
///
/// The reads it does make — `list_devices`, `diagnostics` — walk a Simulator
/// window when one is open and the grant is held, which reads and never acts.
///
/// Run with `make simulator-check`.
@main
struct SimulatorCheck {
  static var failures = 0
  static var checks = 0

  static func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    checks += 1
    if condition() {
      print("  ok   \(label)")
    } else {
      print("  FAIL \(label)")
      failures += 1
    }
  }

  static var skipped = 0

  /// A check that could not run, counted and named rather than omitted — the
  /// reason desktop-check gives: a check that vanishes when its subject is
  /// absent drops the total while the suite still says "passed".
  static func skip(_ label: String, _ reason: String) {
    checks += 1
    skipped += 1
    print("  SKIP \(label) — \(reason)")
  }

  static let surface = Surface.named("simulator")!

  static func ask(_ method: String, id: Int = 1, params: [String: Any]? = nil, writes: Bool = false)
    -> [String: Any]?
  {
    var message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
    if let params { message["params"] = params }
    let line = String(
      data: try! JSONSerialization.data(withJSONObject: message), encoding: .utf8)!
    guard
      let reply = SimulatorServer.handle(line, surface: surface, writesAllowed: writes),
      let data = reply.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    return object
  }

  static func tools(writes: Bool) -> [[String: Any]] {
    let result = ask("tools/list", writes: writes)?["result"] as? [String: Any]
    return result?["tools"] as? [[String: Any]] ?? []
  }

  static func toolNames(writes: Bool) -> [String] {
    tools(writes: writes).compactMap { $0["name"] as? String }.sorted()
  }

  static func callText(_ name: String, _ args: [String: Any], writes: Bool) -> (String, Bool) {
    let reply = ask("tools/call", params: ["name": name, "arguments": args], writes: writes)
    let result = reply?["result"] as? [String: Any]
    let content = result?["content"] as? [[String: Any]] ?? []
    let text = content.first?["text"] as? String ?? ""
    return (text, result?["isError"] as? Bool ?? false)
  }

  static func json(_ text: String) -> [String: Any]? {
    text.data(using: .utf8).flatMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
  }

  static let driving = [
    "apple_simulator_key", "apple_simulator_press", "apple_simulator_press_button",
    "apple_simulator_swipe", "apple_simulator_tap", "apple_simulator_type",
    "apple_simulator_release", "apple_simulator_set_pose",
  ]

  static let observing = [
    "apple_simulator_diagnostics", "apple_simulator_find_elements",
    "apple_simulator_list_devices", "apple_simulator_ui_tree",
  ]

  static func main() {
    print("\nsimulator server")

    // ─── the table ──────────────────────────────────────────────────────────
    check("the surface is served in-process", surface.runtime == .swift)
    check("the grant is Accessibility", surface.storePermission == .accessibility)
    check("the surface arrives off", !surface.defaultEnabled)
    check("the surface has no gate — nothing widens its reach", surface.gates.isEmpty)
    check("the surface names the Simulator", surface.bundleID == "com.apple.iphonesimulator")
    // Stated as a decision, not left as a side effect: an app surface with a
    // bundle id joins the set desktop and screen read from Surface.all.
    check(
      "Simulator.app is a brokered application for Desktop, by design",
      AccessibilityDriver.inScope("com.apple.iphonesimulator", scope: .brokered))

    // ─── which app hosts the simulator ──────────────────────────────────────
    let sim = "com.apple.iphonesimulator"
    let hub = SimulatorServer.deviceHub
    func pick(running: Set<String>, installed: Set<String>) -> String {
      SimulatorServer.pickHost(simulator: sim, running: running, installed: installed.contains)
    }
    check("a running Simulator.app hosts", pick(running: [sim, hub], installed: []) == sim)
    check("a running DeviceHub hosts", pick(running: [hub], installed: [sim]) == hub)
    // 2026-11-06: Xcode 27, nothing open, and the error named Simulator.app's
    // id, so an agent went looking for an app Xcode 27 does not ship.
    check(
      "with neither running on Xcode 27, the host is DeviceHub",
      pick(running: [], installed: [hub]) == hub)
    check(
      "with neither running, an installed Simulator.app comes first",
      pick(running: [], installed: [sim, hub]) == sim)
    check("with neither installed, the Simulator's id", pick(running: [], installed: []) == sim)
    check(
      "DeviceHub not running says how to open it, and not to quit it",
      SimulatorServer.notRunning(hub).contains("open -b com.apple.dt.Devices")
        && SimulatorServer.notRunning(hub).contains("Quit and Keep Simulators Running"))
    check(
      "Simulator.app not running says how to open it",
      SimulatorServer.notRunning(sim).contains("open -a Simulator"))

    // ─── handshake ──────────────────────────────────────────────────────────
    let initialize = ask("initialize")
    let info = (initialize?["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
    check("initialize answers with serverInfo", info?["name"] as? String == "cupertino-simulator")
    check(
      "negotiates the protocol version the node servers do",
      (initialize?["result"] as? [String: Any])?["protocolVersion"] as? String
        == SimulatorServer.protocolVersion)
    check(
      "a notification draws no reply",
      SimulatorServer.handle(
        #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, surface: surface,
        writesAllowed: false) == nil)
    check(
      "an unknown method is a JSON-RPC error",
      ((ask("nope/list")?["error"] as? [String: Any])?["code"] as? Int) == -32601)

    // ─── the gate is registration, not refusal ──────────────────────────────
    let off = toolNames(writes: false)
    let on = toolNames(writes: true)
    check("with writes off, the observing tools are all registered", off == observing.sorted())
    check("with writes off, NO driving tool appears", driving.allSatisfy { !off.contains($0) })
    check("with writes on, every driving tool appears", driving.allSatisfy { on.contains($0) })
    check(
      "writes on is exactly writes off plus the driving tools", on == (observing + driving).sorted()
    )
    check("the tool list is a pure function of the gate", toolNames(writes: false) == off)

    // There is no way to name another application: no tool takes a bundle id,
    // and the reach is not an argument.
    let schemas = tools(writes: true).compactMap { $0["inputSchema"] as? [String: Any] }
    let properties = schemas.flatMap { ($0["properties"] as? [String: Any])?.keys.map { $0 } ?? [] }
    check("no tool declares a bundleId argument", !properties.contains("bundleId"))
    check("no tool declares a modifiers argument", !properties.contains("modifiers"))

    // Refused BEFORE the driver, which is what makes this safe to run with a
    // device booted and a grant held.
    for name in driving {
      let (text, isError) = callText(
        name,
        [
          "handle": "e1", "x": 1, "y": 1, "fromX": 1, "fromY": 1, "toX": 2, "toY": 2,
          "text": "a", "key": "return", "button": "home", "pose": "open",
        ],
        writes: false)
      check(
        "\(name) is refused when called with writes off",
        isError && text.lowercased().contains("switched off"))
    }
    check("a refused driving verb lights no indicator", DriveActivity.current() == nil)

    // Release reaches no driver, so unlike the verbs above it is safe to call
    // with writes on, and with nothing driven it is an answer rather than an
    // error.
    let (releaseText, releaseFailed) = callText("apple_simulator_release", [:], writes: true)
    check(
      "release with nothing driven is an answer, not an error",
      !releaseFailed && json(releaseText)?["released"] is NSNull)
    // Refused on its argument, before any window is read, so it is safe with
    // writes on.
    let (poseText, poseFailed) = callText(
      "apple_simulator_set_pose", ["pose": "half"], writes: true)
    check(
      "set_pose with an unknown pose is refused, naming the three",
      poseFailed && poseText.contains("closed") && poseText.contains("partially_open"))
    let instructions =
      (ask("initialize", writes: true)?["result"] as? [String: Any])?["instructions"] as? String
      ?? ""
    check(
      "with writes on, the connect-time instructions say to hand the Mac back",
      instructions.contains("apple_simulator_release"))

    // ─── the observe half answers without a grant ───────────────────────────
    let (listText, listError) = callText("apple_simulator_list_devices", [:], writes: false)
    check("list_devices answers", !listError)
    let list = json(listText)
    check(
      "list_devices reports CoreSimulator's devices or says why not",
      list?["devices"] != nil)
    check(
      "list_devices names its coordinate space",
      (list?["coordinateSpace"] as? String)?.contains("iOS points") == true)
    check(
      "list_devices distinguishes 'could not look' from 'no window'",
      list?["windows"] != nil)

    let (diagText, diagError) = callText("apple_simulator_diagnostics", [:], writes: false)
    check("diagnostics answers", !diagError)
    let diag = json(diagText)
    check(
      "diagnostics reports writes as disabled when they are",
      (diag?["writes"] as? String)?.contains("not registered") == true)
    check(
      "diagnostics reports the grant state rather than assuming it",
      ["granted", "not granted"].contains(diag?["accessibility"] as? String ?? ""))
    check(
      "diagnostics pins the reach to the Simulator and DeviceHub and says nothing widens it",
      (diag?["reach"] as? String)
        == "com.apple.iphonesimulator and com.apple.dt.Devices only — no switch widens it")
    check(
      "diagnostics points at the WebDriverAgent lane's own diagnostics",
      (diag?["wda"] as? String)?.contains("ios_simulator_diagnostics") == true)
    check(
      "diagnostics names the duplicate-TCC-row cure",
      diagText.contains("tccutil reset Accessibility"))
    check(
      "diagnostics reports writes as enabled when they are",
      (json(callText("apple_simulator_diagnostics", [:], writes: true).0)?["writes"] as? String)
        == "enabled")

    // ─── arguments are validated before anything is reached ─────────────────
    let (noCriteria, noCriteriaError) = callText(
      "apple_simulator_find_elements", [:], writes: false)
    check(
      "find_elements with no criteria refuses rather than walking",
      noCriteriaError && noCriteria.contains("at least one"))
    let (unknown, unknownError) = callText("apple_simulator_nope", [:], writes: true)
    check("an unknown tool is a readable refusal", unknownError && unknown.contains("unknown tool"))
    let (badKey, badKeyError) = callText("apple_simulator_key", ["key": "q"], writes: true)
    check(
      "a key outside the device allowlist is refused by name before anything is posted",
      badKeyError && badKey.contains("Unknown device key") && DriveActivity.current() == nil)
    let (badButton, badButtonError) = callText(
      "apple_simulator_press_button", ["button": "power"], writes: true)
    check(
      "an unknown button is refused before anything is posted",
      badButtonError && badButton.contains("Unknown button") && DriveActivity.current() == nil)

    // ─── resources ──────────────────────────────────────────────────────────
    let resources =
      (ask("resources/list")?["result"] as? [String: Any])?["resources"] as? [[String: Any]] ?? []
    check(
      "every resource is cupertino://simulator/*",
      !resources.isEmpty
        && resources.allSatisfy {
          ($0["uri"] as? String)?.hasPrefix("cupertino://simulator/") == true
        })
    func guideText(writes: Bool) -> String {
      let reply = ask(
        "resources/read", params: ["uri": "cupertino://simulator/guide"], writes: writes)
      let contents = (reply?["result"] as? [String: Any])?["contents"] as? [[String: Any]] ?? []
      return contents.first?["text"] as? String ?? ""
    }
    check("the guide states the coordinate space", guideText(writes: false).contains("iOS points"))
    check(
      "the guide sends screenshots to simctl rather than promising one",
      guideText(writes: false).contains("ios_simulator_screenshot"))
    check(
      "the guide says the Simulator is brought to the front for synthetic input",
      guideText(writes: false).contains("frontmost"))
    check(
      "the guide says writes are off when they are",
      guideText(writes: false).contains("Writes are OFF"))
    check(
      "the guide says writes are on when they are",
      guideText(writes: true).contains("Writes are ON"))
    check(
      "an unknown resource is a JSON-RPC error",
      ((ask("resources/read", params: ["uri": "cupertino://simulator/nope"])?["error"]
        as? [String: Any])?["code"] as? Int) == -32602)

    // ─── geometry, on numbers ───────────────────────────────────────────────
    //
    // The measured case, docs/simulator.md: iPhone 17 Pro, group 402x874 at
    // (484, 416), profile 1206x2622 at 3x.
    let iphone = CGSize(width: 402, height: 874)
    let pointAccurate = SimulatorGeometry.resolve(
      groupOrigin: CGPoint(x: 484, y: 416), groupSize: CGSize(width: 402, height: 874),
      portraitPoints: iphone)
    check(
      "a point-accurate window resolves at scale 1, portrait",
      pointAccurate?.scale == 1 && pointAccurate?.orientation == "portrait")
    check(
      "the origin is subtracted: (484, 416) on the Mac is (0, 0) on the device",
      pointAccurate?.toDevice(CGPoint(x: 484, y: 416)) == CGPoint(x: 0, y: 0))
    check(
      "General's Mac rect maps to the rect WebDriverAgent reports",
      pointAccurate?.deviceRect([500, 709.3, 370, 52]) == [16, 293.3, 370, 52])

    let scaled = SimulatorGeometry.resolve(
      groupOrigin: .zero, groupSize: CGSize(width: 273.5, height: 594.6), portraitPoints: iphone)
    check(
      "a Fit Screen window resolves to a fractional scale",
      scaled.map { abs($0.scale - 0.6803) < 0.001 } ?? false)
    check(
      "a fractional scale maps a device point to a Mac point and back",
      scaled.map {
        let p = CGPoint(x: 201, y: 320)
        let back = $0.toDevice($0.toScreen(p))
        return abs(back.x - p.x) < 0.01 && abs(back.y - p.y) < 0.01
      } ?? false)

    let ipad = CGSize(width: 834, height: 1210)
    let landscape = SimulatorGeometry.resolve(
      groupOrigin: .zero, groupSize: CGSize(width: 1210, height: 834), portraitPoints: ipad)
    check(
      "a rotated iPad resolves as landscape with the point size swapped",
      landscape?.orientation == "landscape" && landscape?.pointWidth == 1210
        && landscape?.pointHeight == 834)

    check(
      "a group that fits neither orientation is not a device screen",
      SimulatorGeometry.resolve(
        groupOrigin: .zero, groupSize: CGSize(width: 402, height: 900), portraitPoints: iphone)
        == nil)
    check(
      "a toolbar-sized group is not a device screen",
      SimulatorGeometry.resolve(
        groupOrigin: .zero, groupSize: CGSize(width: 456, height: 52), portraitPoints: iphone)
        == nil)
    check(
      "the screen is half-open: (0, 0) is on it and (402, 0) is not",
      pointAccurate?.contains(CGPoint(x: 0, y: 0)) == true
        && pointAccurate?.contains(CGPoint(x: 402, y: 0)) == false
        && pointAccurate?.contains(CGPoint(x: -1, y: 0)) == false
        && pointAccurate?.contains(CGPoint(x: 401.9, y: 873.9)) == true)

    // ─── CoreSimulator's records, on numbers ────────────────────────────────
    check(
      "a runtime identifier becomes the label the window title carries",
      CoreSimulatorCatalog.runtimeLabel("com.apple.CoreSimulator.SimRuntime.iOS-26-5") == "iOS 26.5"
    )
    check(
      "a window title splits on the en dash the Simulator uses",
      CoreSimulatorCatalog.parseWindowTitle("iPhone 17 Pro – iOS 26.5").map {
        $0.name == "iPhone 17 Pro" && $0.runtime == "iOS 26.5"
      } ?? false)
    check(
      "a window title splits on a hyphen too",
      CoreSimulatorCatalog.parseWindowTitle("iPad Pro 13-inch (M4) - iPadOS 26.4").map {
        $0.name == "iPad Pro 13-inch (M4)" && $0.runtime == "iPadOS 26.4"
      } ?? false)
    check(
      "a title with no separator is not a device",
      CoreSimulatorCatalog.parseWindowTitle("Simulator") == nil)
    check(
      "a profile's pixels become points",
      CoreSimulatorCatalog.Profile(pixelWidth: 1206, pixelHeight: 2622, scale: 3).points
        == CGSize(width: 402, height: 874))
    // Xcode 27 moved the screen out of profile.plist for every device type.
    let xcode27 = CoreSimulatorCatalog.screen(
      profile: ["modelIdentifier": "iPhone19,2"],
      capabilities: [
        "capabilities": [
          "ScreenDimensionsCapability": [
            "main-screen-width": 1206, "main-screen-height": 2622, "main-screen-scale": 3,
          ]
        ]
      ])
    check(
      "an Xcode 27 device type's screen comes from capabilities.plist",
      xcode27?.points == CGSize(width: 402, height: 874))
    check(
      "and an older one's still comes from profile.plist",
      CoreSimulatorCatalog.screen(
        profile: ["mainScreenWidth": 1206, "mainScreenHeight": 2622, "mainScreenScale": 3],
        capabilities: nil)?.points == CGSize(width: 402, height: 874))
    check(
      "a device type with neither shape has no screen, rather than a scale of 1",
      CoreSimulatorCatalog.screen(profile: [:], capabilities: [:]) == nil)

    // DeviceHub reaches the same group along two paths, and nests it beside
    // panes of its own; only the iOSContentGroup subrole is a screen.
    func element(_ role: String, _ subrole: String?, _ rect: [Double])
      -> AccessibilityDriver.Element
    {
      AccessibilityDriver.Element(
        reference: .init { "e" }, role: role, subrole: subrole, identifier: nil, name: nil,
        value: nil,
        rect: rect, point: nil, pressable: false, depth: 7)
    }
    let screens = SimulatorServer.deviceHubScreens([
      element("AXGroup", "AXHostingView", [746, 491, 1100, 800]),
      element("AXGroup", "iOSContentGroup", [1127, 571, 297, 647]),
      element("AXGroup", "iOSContentGroup", [1127, 571, 297, 647]),
      element("AXGroup", nil, [1574, 551, 264, 574]),
      element("AXGroup", "iOSContentGroup", [.nan, .nan, 0, 0]),
    ])
    check(
      "DeviceHub's screen is its iOSContentGroup, once, and never a NaN frame",
      screens.count == 1 && screens.first?.rect == [1127, 571, 297, 647])
    check(
      "that group resolves to the device at DeviceHub's zoom",
      SimulatorGeometry.resolve(
        groupOrigin: CGPoint(x: 1127, y: 571), groupSize: CGSize(width: 297, height: 647),
        portraitPoints: CGSize(width: 402, height: 874))?.orientation == "portrait")

    // Finding the screen walks up to 1,500 nodes of a DeviceHub window, and
    // every node the walk keeps is minted a handle. Kept with `.all`, that was
    // every node, on every call — and the store keeps the newest 10,000, so a
    // caller's ui_tree handles were evicted after a dozen simulator calls. The
    // test goes inside the walk, so only a candidate screen earns a handle.
    func candidate(_ role: String, _ subrole: String?) -> AccessibilityDriver.Candidate {
      AccessibilityDriver.Candidate(
        role: role, identifier: nil, name: nil, pressable: false, subrole: { subrole })
    }
    let hubTest = SimulatorServer.screenCandidate(host: SimulatorServer.deviceHub)
    let appTest = SimulatorServer.screenCandidate(host: "com.apple.iphonesimulator")
    check(
      "a DeviceHub walk keeps only iOSContentGroup groups",
      hubTest(candidate("AXGroup", "iOSContentGroup"))
        && !hubTest(candidate("AXGroup", "AXHostingView")) && !hubTest(candidate("AXGroup", nil))
        && !hubTest(candidate("AXButton", nil)))
    check(
      "a Simulator.app walk keeps only groups",
      appTest(candidate("AXGroup", nil)) && !appTest(candidate("AXButton", nil))
        && !appTest(candidate("AXWindow", nil)))

    // The same, live, where there is a window to read: counted by minting a
    // sentinel handle on either side of the call. Reads only.
    func sentinel() -> Int {
      Int(
        AccessibilityDriver.handles.put(
          AXUIElementCreateSystemWide(), bundleId: "com.example.sentinel"
        ).dropFirst()) ?? 0
    }
    let label = "resolving the device screens mints a handful of handles, not one per node"
    if !AccessibilityDriver.isTrusted() {
      skip(label, "Accessibility is not granted")
    } else {
      let before = sentinel()
      let found = (try? SimulatorServer.targets(surface: surface)) ?? []
      let minted = sentinel() - before - 1
      if found.isEmpty {
        skip(label, "no Simulator or DeviceHub window is open")
      } else {
        // Each window is listed once by targets and once per screen walk, and
        // keeps at most a few screen groups (DeviceHub reaches one along two
        // paths); everything above that is a node nobody asked for.
        check(label, minted <= found.count * (found.count + 4))
      }
    }

    // ─── typing resolves the exact character, shift included ────────────────
    // `type` lowercased each character, looked up an unshifted-only map and
    // added shift when the character had changed. On AZERTY, shift is the digit
    // row: É went out as "2", À as "0", and both were counted as typed. On a US
    // layout `@ ! ?` were never typeable. The map is built from two named
    // layouts here rather than the Mac's own, so it holds whatever this Mac
    // types on; TIS is asked on the main thread, which is where main() runs.
    func layoutData(_ id: String) -> Data? {
      let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
      guard
        let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue()
          as? [TISInputSource],
        let source = sources.first,
        let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
      else { return nil }
      return Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    }
    typealias Stroke = AccessibilityDriver.Stroke
    if let french = layoutData("com.apple.keylayout.French").map(AccessibilityDriver.strokes) {
      check(
        "on AZERTY, É has no key, so it is not typed rather than typed as 2", french["É"] == nil)
      check("on AZERTY, é is its own key", french["é"] == Stroke(code: 19, flags: []))
      check("on AZERTY, A is shift on Q's key", french["A"] == Stroke(code: 12, flags: .maskShift))
    } else {
      skip("typing on AZERTY resolves exact characters", "the French layout could not be loaded")
    }
    if let abc = layoutData("com.apple.keylayout.ABC").map(AccessibilityDriver.strokes) {
      check("on ABC, ! is shift-1", abc["!"] == Stroke(code: 18, flags: .maskShift))
    } else {
      skip("typing on ABC resolves exact characters", "the ABC layout could not be loaded")
    }

    check(
      "DeviceHub is not brokered either",
      !AccessibilityDriver.inScope(SimulatorServer.deviceHub, scope: .brokered))

    // iPhone Duo, as Xcode 27.1's capabilities.plist lists it: two panels among
    // a TV-out, a CarPlay screen and a resizable scene.
    func display(_ name: String, _ id: Int, _ w: Int, _ h: Int, _ scale: Double, _ type: String)
      -> [String: Any]
    {
      [
        "displayName": name, "screenID": id, "width": w, "height": h, "scale": scale,
        "displayType": type,
      ]
    }
    let duo = CoreSimulatorCatalog.panels(capabilities: [
      "capabilities": [
        "displays": [
          display("LCD-1", 3, 2007, 2853, 3, "integrated"),
          display("TVOut", 2, 720, 480, 1, "tvOut"),
          display("LCD", 1, 1398, 2034, 3, "integrated"),
          display("Wireless", 4, 720, 480, 1, "carPlay"),
          display("Resizable", 5, 7680, 4320, 3, "scene"),
        ]
      ]
    ])
    check(
      "a Duo's panels are its two integrated displays, outer first",
      duo.map(\.name) == ["LCD", "LCD-1"]
        && duo.map(\.profile.points) == [
          CGSize(width: 466, height: 678), CGSize(width: 669, height: 951),
        ])
    check(
      "a device type that lists no displays has no panels, and falls back to its main screen",
      CoreSimulatorCatalog.panels(capabilities: [:]).isEmpty)
    check(
      "the Duo's inner panel resolves at DeviceHub's zoom, measured 626x890",
      SimulatorGeometry.resolve(
        groupOrigin: .zero, groupSize: CGSize(width: 626, height: 890),
        portraitPoints: duo[1].profile.points) != nil
        && SimulatorGeometry.resolve(
          groupOrigin: .zero, groupSize: CGSize(width: 626, height: 890),
          portraitPoints: duo[0].profile.points) == nil
    )
    let hubWindow: [Double] = [246, 185, 1100, 800]
    check(
      "an iPhone 18 Pro's screen, as measured, is on its window",
      SimulatorGeometry.onWindow(screen: [657.27, 265.73, 297.5, 646.8], window: hubWindow))
    check(
      "the Duo's, as DeviceHub reports it, is not",
      !SimulatorGeometry.onWindow(screen: [-190, 907, 466, 678], window: hubWindow)
        && !SimulatorGeometry.onWindow(screen: [-190, 695, 626, 890], window: hubWindow))
    check(
      "a NaN window is never on-window",
      !SimulatorGeometry.onWindow(screen: [0, 0, 1, 1], window: [.nan, 0, 10, 10]))
    func displays(_ active: [Int: Bool]) -> Data {
      let list = active.keys.sorted().map { ["displayId": $0, "active": active[$0]!] }
      return try! JSONSerialization.data(withJSONObject: [
        "info": ["jsonVersion": 5], "result": ["displays": list],
      ])
    }
    check(
      "devicectl's active panel is read by its displayId",
      CoreSimulatorCatalog.activeScreenID(devicectlJSON: displays([1: false, 3: true])) == 3)
    check(
      "no active panel, or two, is no answer rather than a guess",
      CoreSimulatorCatalog.activeScreenID(devicectlJSON: displays([1: false, 3: false])) == nil
        && CoreSimulatorCatalog.activeScreenID(devicectlJSON: displays([1: true, 3: true])) == nil
        && CoreSimulatorCatalog.activeScreenID(devicectlJSON: Data("{}".utf8)) == nil)
    // Absent and unreadable are different answers. A path that does not exist
    // is the Xcode-less Mac; nothing is created to test it.
    let nowhere = FileManager.default.temporaryDirectory
      .appendingPathComponent("cupertino-simulator-check-\(UUID().uuidString)")
    var absent = false
    if case .absent = CoreSimulatorCatalog.devices(home: nowhere) { absent = true }
    check("a Mac with no CoreSimulator directory reads as absent, not as empty", absent)

    // ─── the notice's two tiers ─────────────────────────────────────────────
    // Last on purpose: `record` lights the indicator for `linger` seconds, and
    // every refusal above asserts that nothing is lit.
    //
    // `current()` is what hover's idle test and both diagnostics read, and it
    // means "synthetic input is being posted". A Safari tab changing is not
    // that, so an info notice must leave it alone or hover would start refusing
    // on the strength of somebody else's page load.
    DriveActivity.inform("com.apple.Safari", .showing(.openingPage))
    check("an info notice is not driving", DriveActivity.current() == nil)
    check(
      "and is reported as what it is",
      DriveActivity.notice()?.target == "com.apple.Safari"
        && DriveActivity.notice()?.kind == .showing(.openingPage))

    DriveActivity.inform("com.apple.mail", .driving)
    check("a driving notice from the table is driving", DriveActivity.current() == "com.apple.mail")

    // The orange card asks for hands off the keyboard. A launch landing in the
    // middle of a sequence must not swap it for one saying "keep working".
    DriveActivity.inform("com.apple.Notes", .launching)
    check(
      "info does not replace a live driving notice",
      DriveActivity.notice()?.kind == .driving
        && DriveActivity.notice()?.target == "com.apple.mail")

    let summary = "\(checks - failures - skipped)/\(checks) passed"
    print("\n" + (skipped > 0 ? "\(summary), \(skipped) skipped" : summary) + "\n")
    if failures > 0 { exit(1) }
  }
}

/// `AppInfo` reaches for screenshot-mode state, and that pulls half the app in
/// behind it. The server only ever asks it for a version string.
enum DemoSeed {
  static let isEnabled = false
  static let version = "0.0.0"
}
